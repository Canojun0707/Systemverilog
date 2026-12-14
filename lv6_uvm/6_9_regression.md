---
aliases:
  - UVM 회귀 실행
  - regression 스크립트
tags:
  - systemverilog
  - uvm
  - study/level6
---

# 6-9 테스트 구성과 회귀(regression) 실행

코드는 [[6_9_tests_regression.sv]]에 있다. 이 노트는 그 파일을 **여러 test × 여러 seed**로 돌리고 결과를 모으는 방법을 정리한다. 앞 단계는 [[6_8_scoreboard_coverage.sv|6-8 scoreboard와 coverage]], 전체 흐름은 [[plan]].

> [!summary] 한 줄 요약
> 컴파일은 **한 번만** 하고, 실행할 때 `+UVM_TESTNAME`과 seed만 바꾼다. 결과는 로그 끝 **UVM Report Summary의 `UVM_ERROR`/`UVM_FATAL` 개수**로 판정한다.

---

## 1. test 계층 구조

```
uvm_test
└── fifo_base_test            cfg 생성, env 생성, timeout, catcher, seq 실행, 판정
    ├── fifo_smoke_test       base 그대로 (k 쓰고 k 읽기, 경계 침범 없음)
    ├── fifo_rand_test        seq → fifo_rand_seq (factory override), 경계 에러 강등
    │   └── fifo_wr_heavy_test   wr 80% / rd 20%
    ├── fifo_fill_drain_test  seq → fifo_fill_drain_seq, 결과가 seed와 무관
    └── fifo_timeout_demo_test   timeout 1us → 일부러 UVM_FATAL
```

| test | 바꾸는 것 | 기대 결과 |
|---|---|---|
| `fifo_smoke_test` | 없음 | `mismatch=0 ovf=0 udf=0`, PASS |
| `fifo_rand_test` | override + `demote_boundary` | `mismatch=0`, ovf/udf 수는 seed마다 다름, PASS |
| `fifo_wr_heavy_test` | `wr_pct=80 rd_pct=20` | ovf가 많다(대략 85~140번, seed 의존), PASS |
| `fifo_fill_drain_test` | override + `num_rounds=3` | `wr=24 rd=24 match=24 ovf=6 udf=6`, demoted 12, PASS |
| `fifo_timeout_demo_test` | `timeout=1us` | `UVM_FATAL : 1` (PH_TIMEOUT), **FAIL이 정답** |

> [!tip] 파생 test는 "차이"만 적는다
> `configure_test()` hook 하나만 덮어쓴다. env 생성 순서, objection, drain, 판정 코드는 base에만 있으므로 test가 50개로 늘어도 고칠 곳은 한 군데다.
> 값 우선순위는 **base 기본값 < 파생 test < 명령행 plusarg** (`+NUM_ITEMS=500`, `+WR_PCT=70`).

---

## 2. 실행 명령 한 줄씩

### Xcelium

```bash
# 컴파일 + 실행 한 번에
xrun -uvm 6_9_tests_regression.sv -top tb_top +UVM_TESTNAME=fifo_rand_test -svseed 1234

# 회귀용 : 컴파일/elaborate 한 번 → 스냅샷만 여러 번 실행
xrun -uvm 6_9_tests_regression.sv -top tb_top -elaborate
xrun -R +UVM_TESTNAME=fifo_rand_test -svseed 1234 -l logs/fifo_rand_test_1234.log
xrun -R +UVM_TESTNAME=fifo_rand_test -svseed random -l logs/fifo_rand_test_rnd.log
```

### Vivado xsim

```bash
xvlog -sv -L uvm 6_9_tests_regression.sv
xelab tb_top -L uvm -s tb6_9 -timescale 1ns/1ps        # UVM 관련 에러면 -relax 추가
xsim tb6_9 -R -sv_seed 1234 -testplusarg UVM_TESTNAME=fifo_rand_test -log logs/fifo_rand_test_1234.log
```

> [!warning] Windows Git Bash에서 Vivado
> `xvlog`, `xelab`, `xsim`은 `.bat`이다. Git Bash에서 이름만으로 안 잡히면 `xvlog.bat`처럼 확장자를 붙이거나 Vivado 설치 폴더의 `settings64.bat`를 실행한 cmd 창에서 돌린다. 자세한 설정은 `RTL/07_FPGA/setting64/command.md`.

### seed

| 툴 | 고정 seed | 랜덤 seed | 실제 seed 확인 |
|---|---|---|---|
| xrun | `-svseed 1234` | `-svseed random` | 로그에 seed 값이 찍힌다 (`grep -i seed`) |
| xsim | `-sv_seed 1234` | 스크립트에서 `$RANDOM`으로 만들어 넘긴다 | 넘긴 값을 파일 이름에 남긴다 |

- **같은 코드 + 같은 seed = 같은 결과**(random stability). FAIL이 나면 그 seed로 다시 돌려 재현한다.
- 코드(특히 객체 생성 순서, `randomize()` 호출 순서)를 바꾸면 같은 seed라도 다른 자극이 나온다. 버그를 고친 뒤 "그 seed로 PASS"만으로 끝내지 말고 원래 문제 상황이 실제로 다시 나왔는지 로그로 확인한다.
- SV 표준에는 현재 seed를 읽는 함수가 없다. 그래서 seed는 **스크립트가 정해서 넘기고 파일 이름에 남기는** 편이 툴과 무관하게 확실하다.

---

## 3. timeout

```systemverilog
if (!$test$plusargs("UVM_TIMEOUT"))
    uvm_root::get().set_timeout(cfg.timeout, 1);
```

- run phase가 `cfg.timeout`을 넘으면 `UVM_FATAL [PH_TIMEOUT]`. 기본값은 사실상 무한(9200s)이라 hang 하나가 회귀 전체를 멈춘다.
- 명령행 `+UVM_TIMEOUT=100000,YES`는 `uvm_root`의 build_phase에서 먼저 처리된다. test에서 무조건 `set_timeout`을 부르면 명령행 값을 덮어쓰므로 plusarg가 없을 때만 부른다.
- `+UVM_TIMEOUT`의 숫자는 정수로만 읽혀 **UVM 패키지의 시간 단위**(xrun/xsim 기본 UVM은 보통 1ns)로 해석된다. `100us`처럼 단위를 붙이면 `100`만 읽혀 100ns가 된다.
- `cfg.timeout = 1ms` 같은 `time` 값도 timescale 경계를 넘을 때 다시 환산되지 않는다. 내 파일 단위(1ns)와 uvm_pkg 단위가 다르면 timeout이 1000배 어긋난다.
- 스크립트 쪽에도 벽시계 제한(`timeout 600 xrun ...`)을 두면 시뮬레이터 자체가 멈춘 경우까지 막는다.

---

## 4. report catcher

> [!danger] 예상된 에러만, 좁게
> `fifo_rand_test`는 경계를 일부러 치므로 `FIFO_OVF`/`FIFO_UDF` UVM_ERROR가 나는 게 정상이다. catcher가 **이 두 ID의 UVM_ERROR만** UVM_INFO로 바꾼다. 바뀐 메시지는 report server 집계에서도 빠진다.
> "모든 에러를 INFO로" 같은 catcher는 회귀를 무의미하게 만든다. ID와 severity를 함께 확인하고, 강등한 개수를 report_phase에서 찍는다(`CATCHER demoted N`).
> `catch()`의 반환값은 `THROW`(고친 메시지를 계속 넘김) 또는 `CATCH`(삼켜서 출력·집계 모두 안 함)이다.

---

## 5. PASS/FAIL 판정

로그 끝의 UVM Report Summary 모양(UVM 1.2 / 1800.2 공통, 공백 개수는 버전마다 다르다):

```
--- UVM Report Summary ---

** Report counts by severity
UVM_INFO :   35
UVM_WARNING :    0
UVM_ERROR :    0
UVM_FATAL :    0
```

판정 규칙:

| 조건 | 판정 |
|---|---|
| Summary가 있고 `UVM_ERROR : 0`, `UVM_FATAL : 0` | PASS |
| `UVM_ERROR` 또는 `UVM_FATAL`이 0이 아님 | FAIL |
| Summary 줄이 아예 없음 | FAIL (컴파일 에러, 툴 크래시, 벽시계 timeout) |

> [!warning] "TEST PASSED" 문자열만 grep 하면 안 되는 이유
> UVM_FATAL이 나면 그 자리에서 `die()` → Summary 출력 → `$finish`. **report_phase가 실행되지 않아** `** TEST PASSED/FAILED **` 줄이 아예 없다. FAIL 줄만 찾는 스크립트는 이걸 PASS로 오판한다. 반드시 Summary 숫자를 본다.
> `^UVM_ERROR *:` 처럼 줄 맨 앞 + 콜론으로 찾는다. 일반 에러 메시지는 `UVM_ERROR <파일>(<줄>) @ ...` 모양이라 섞이지 않는다.

---

## 6. 회귀 스크립트 (bash)

`run_regress.sh` — `6_9_tests_regression.sv`와 같은 폴더에서 실행한다.

```bash
#!/usr/bin/env bash
# 사용법 : ./run_regress.sh xrun   또는   ./run_regress.sh xsim
set -u
TOOL=${1:-xrun}
SRC=6_9_tests_regression.sv
TESTS="fifo_smoke_test fifo_rand_test fifo_wr_heavy_test fifo_fill_drain_test"
EXPECT_FAIL="fifo_timeout_demo_test"    # 일부러 실패하는 test (negative test)
NSEEDS=3
LOGDIR=logs
mkdir -p "$LOGDIR"

#---------------------------------------------------------------- 1. 컴파일 (한 번)
if [ "$TOOL" = "xrun" ]; then
    xrun -uvm "$SRC" -top tb_top -elaborate -l "$LOGDIR/compile.log" || { echo "COMPILE FAIL"; exit 1; }
else
    xvlog -sv -L uvm "$SRC"                                -log "$LOGDIR/xvlog.log" || { echo "COMPILE FAIL"; exit 1; }
    xelab tb_top -L uvm -s tb6_9 -timescale 1ns/1ps        -log "$LOGDIR/xelab.log" || { echo "ELAB FAIL"; exit 1; }
fi

#---------------------------------------------------------------- 2. 한 번 실행
run_one () {   # $1=test $2=seed $3=log
    if [ "$TOOL" = "xrun" ]; then
        timeout 600 xrun -R +UVM_TESTNAME="$1" -svseed "$2" -l "$3" > /dev/null 2>&1
    else
        timeout 600 xsim tb6_9 -R -sv_seed "$2" -testplusarg UVM_TESTNAME="$1" -log "$3" > /dev/null 2>&1
    fi
}

#---------------------------------------------------------------- 3. 로그 판정
#   echo "PASS|FAIL <n_err> <n_fatal>"
judge () {     # $1=log
    local e f
    e=$(grep -E '^UVM_ERROR *: *[0-9]+' "$1" 2>/dev/null | tail -1 | sed -E 's/.*: *//')
    f=$(grep -E '^UVM_FATAL *: *[0-9]+' "$1" 2>/dev/null | tail -1 | sed -E 's/.*: *//')
    if [ -z "$e" ] || [ -z "$f" ]; then echo "FAIL - -"; return; fi   # Summary 없음
    if [ "$e" -eq 0 ] && [ "$f" -eq 0 ]; then echo "PASS $e $f"; else echo "FAIL $e $f"; fi
}

#---------------------------------------------------------------- 4. 루프
npass=0; nfail=0
printf "%-26s %-10s %-6s %-5s %-5s\n" TEST SEED RESULT ERR FATAL | tee "$LOGDIR/summary.txt"
for t in $TESTS $EXPECT_FAIL; do
    for i in $(seq 1 $NSEEDS); do
        seed=$(( (RANDOM << 15) | RANDOM ))         # 0 ~ 2^30-1, 파일 이름에 남긴다
        log="$LOGDIR/${t}_${seed}.log"
        run_one "$t" "$seed" "$log"
        read -r res e f <<< "$(judge "$log")"
        # negative test 는 결과를 뒤집는다 : FATAL/ERROR 가 나야 정상
        case " $EXPECT_FAIL " in *" $t "*)
            if [ "$res" = "FAIL" ] && [ "$f" != "-" ]; then res="PASS(xf)"; else res="FAIL(xf)"; fi ;;
        esac
        case "$res" in PASS*) npass=$((npass+1)) ;; *) nfail=$((nfail+1)) ;; esac
        printf "%-26s %-10s %-6s %-5s %-5s\n" "$t" "$seed" "$res" "$e" "$f" | tee -a "$LOGDIR/summary.txt"
    done
done

echo "----"                                     | tee -a "$LOGDIR/summary.txt"
echo "TOTAL pass=$npass fail=$nfail"            | tee -a "$LOGDIR/summary.txt"
[ "$nfail" -eq 0 ]                              # 종료 코드 : 0 = 전부 통과 (CI 에서 사용)
```

출력 예 (seed 값은 매번 다르다):

```
TEST                       SEED       RESULT ERR   FATAL
fifo_smoke_test            48213377   PASS   0     0
fifo_rand_test             912004551  PASS   0     0
...
fifo_fill_drain_test       77120934   PASS   0     0
fifo_timeout_demo_test     5560112    PASS(xf) 0     1
----
TOTAL pass=15 fail=0
```

> [!tip] FAIL 재현
> `summary.txt`에서 FAIL 줄의 test와 seed를 그대로 복사한다.
> `xrun -R +UVM_TESTNAME=fifo_rand_test -svseed 912004551 +UVM_VERBOSITY=UVM_HIGH -access +r`
> 재현용 실행에서만 verbosity를 올리고 파형을 켠다. 회귀 전체에 켜면 로그와 시간이 폭증한다.

> [!note] 스크립트 확인 상태
> 작성한 PC에 시뮬레이터가 없어 스크립트와 `.sv` 모두 **컴파일·실행 미확인**이다. 처음 돌릴 때 `logs/compile.log`(또는 `xvlog.log`, `xelab.log`)부터 본다. xsim 버전에 따라 `-testplusarg` 대신 `--testplusarg`가 필요할 수 있다.

---

## 7. 정리

- [ ] base test 하나에 공통 로직, 파생 test는 `configure_test()`와 override만
- [ ] test 선택은 `+UVM_TESTNAME`, 값 조정은 plusarg → 재컴파일 없음
- [ ] seed는 스크립트가 정하고 로그 파일 이름에 남긴다
- [ ] `set_timeout`으로 hang 방지, 명령행 `+UVM_TIMEOUT` 우선
- [ ] catcher는 ID와 severity를 좁게, 강등 개수를 출력
- [ ] 판정은 Report Summary 숫자로. Summary가 없으면 FAIL
- [ ] 일부러 실패하는 test는 따로 목록을 두고 결과를 뒤집어 본다
