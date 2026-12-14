---
aliases:
  - FIFO 검증 계획
  - Lv.3 졸업 과제 검증 계획
tags:
  - systemverilog
  - study/level3
  - verification
---

# 3-9 FIFO 검증 계획 (verification plan)

[[plan]]의 Lv.3 졸업 과제. 대상 DUT는 [[lv2_rtl/2_10_sync_fifo.sv|2-10 sync_fifo]]이고, TB 코드는 `3_9_fifo_tb_graduation.sv`(top `ex3_9`)에 있다.
코드보다 이 표를 먼저 쓴다. "무엇을 확인하면 끝났다고 말할 수 있는가"를 정하는 문서다.

> [!info] 대상 설정
> `WIDTH=8`, `DEPTH=8`, `AF_LEVEL=6`, 읽기 데이터는 레지스터 출력(1사이클 지연), full/empty일 때 들어온 요청은 무시하고 `oOVERFLOW`/`oUNDERFLOW`를 1사이클 펄스로 낸다.

## 1. 기능 → 테스트 → 체크

| ID | 기능 (feature) | 테스트 (`+TEST=`) | 체크 방법 | 커버리지 카운터 |
|---|---|---|---|---|
| F1 | 리셋 후 empty=1, count=0, 출력 0 | 모든 테스트, `reset_mid` | SB 매 사이클 비교, `expect_state` | - |
| F2 | 쓴 순서대로 읽힘 (FIFO 순서) | `smoke`, `random` | SB: `rd_data` vs 모델 `pop_front` | `CV_WR_OK`, `CV_RD_OK` |
| F3 | full / count=DEPTH | `fill_drain`, `afull` | SB: `full == (size==DEPTH)` | `CV_FULL_ENTER` (≥2), bin[8] |
| F4 | full에서 write 무시 + `oOVERFLOW` 1clk | `fill_drain`, `full_simul` | SB: `ovf`, 기존 데이터 손상 없음 | `CV_OVF` |
| F5 | empty에서 read 무시 + `oUNDERFLOW` 1clk | `fill_drain`, `empty_simul` | SB: `udf`, `rd_valid=0` | `CV_UDF` |
| F6 | 중간 상태 동시 read+write | `wrap`, `random` | SB: count 유지, 데이터 순서 | `CV_SIMUL_MID` |
| F7 | full에서 동시 rd/wr → read만 | `full_simul` | SB: count D→D-1, ovf=1 | `CV_SIMUL_FULL` |
| F8 | empty에서 동시 rd/wr → write만 | `empty_simul` | SB: count 0→1, udf=1 | `CV_SIMUL_EMPTY` |
| F9 | almost_full 임계 (count ≥ AF_LEVEL) | `afull` | SB: `afull`, `expect_state` | `CV_AFULL_ENTER`, `CV_AFULL_EXIT` |
| F10 | 포인터 wrap-around | `wrap`, `random` | SB: wrap 후에도 데이터 일치 | `CV_WR_WRAP` (≥2) |
| F11 | read가 없을 때 `rd_data` 유지 | 모든 테스트 (idle 구간) | SB: `rd_data`를 매 사이클 비교 | - |
| F12 | 동작 중 리셋 → 내용 버림, 정상 재개 | `reset_mid` | SB: 모델 flush, 리셋 후 재비교 | `CV_RST_NONEMPTY` |
| F13 | 모든 count 값(0~DEPTH) 경험 | `fill_drain`, `random` | - | `cnt_bin[0..8]` |

> [!tip] 체크와 커버리지는 다르다
> - **체크**: 일어난 일이 맞았는가 (스코어보드, 에러 수).
> - **커버리지**: 확인하고 싶었던 상황이 실제로 일어났는가 (카운터, HOLE 수).
> 에러 0이어도 커버리지에 HOLE이 있으면 "그 상황은 검사하지 않았다"는 뜻이다.

## 2. 테스트 목록

| `+TEST=` | 하는 일 | 기대 상태 (`expect_state`) |
|---|---|---|
| `smoke` | 11, 22, 33 write → 3 read | count 3 → 0 |
| `fill_drain` | DEPTH+2 write (overflow 2) → DEPTH+2 read (underflow 2) | full, afull → empty |
| `full_simul` | full로 채운 뒤 동시 rd/wr 3번 | count 8 → 7 |
| `empty_simul` | empty에서 동시 rd/wr 3번 | count 0 → 1 |
| `afull` | 5 → 6 → 5 → 8 → 6 → 5 로 임계 왕복 | afull 0/1/0/1/1/0 |
| `wrap` | count 3을 유지하며 동시 rd/wr 32번 | count 3, 주소 4바퀴 |
| `reset_mid` | 5개 쓴 뒤 리셋 → 77, 88 write/read | 리셋 후 옛 데이터(C0..)가 나오면 안 됨 |
| `random` | write 위주 / read 위주 / 반반 / 버스트, `+N=` 사이클 (기본 2000) | 모델이 판단 (seed 의존) |
| `all` (기본) | 위 전부 순서대로, 사이사이 `bfm_drain` | 커버리지 100% |

## 3. TB 구조와 타이밍

```
main(+TEST=) → run_test → t_xxx → bfm_xxx ──drv_cb──▶ fifo_if ──▶ sync_fifo dut
always @(mon_cb) ◀──mon_cb── fifo_if ◀── dut
   ├─ sb_check()     에지 직전 DUT 출력 vs 모델 현재 상태
   ├─ cov_sample()   이벤트 카운터
   └─ model_update() 이번 사이클 입력으로 queue 모델 한 걸음
final → report()     scoreboard/coverage 표 + PASS/FAIL
```

| 시점 | drv_cb (output #1) | DUT | mon_cb (input #1step) |
|---|---|---|---|
| T0 + 1ns | `wr_en=1` 구동 | - | - |
| T1 | - | write 수락 | `wr_en=1`, `count=n` 샘플 → 비교 → 모델 size n+1 |
| T1 + 1ns | `wr_en=0` 구동 | - | - |
| T2 | - | - | `count=n+1` 이어야 함 → 비교 |

- 구동은 에지 + 1ns, 샘플은 에지 직전. TB와 DUT가 같은 에지에서 같은 신호를 두고 경쟁하지 않는다 ([[3_6_clocking_program.sv|3-6]]).
- 순서가 중요하다: **비교 → 커버리지 → 모델 갱신**. 모델을 먼저 갱신하면 한 사이클 어긋난다.

## 4. PASS 조건

> [!success] 모두 만족해야 PASS
> 1. 스코어보드 불일치 0, directed 체크 불일치 0
> 2. 테스트가 끝까지 실행됨 (`test_done`), TIMEOUT 없음, 알 수 없는 TEST 이름 아님
> 3. 모델에 남은 데이터 0
> 4. 보존 법칙: `write 수락 = read 수락 + 리셋으로 버린 수`
> 5. 비교를 1번 이상 했음 (`n_cycle > 0`) — 체커가 안 돌아서 생기는 가짜 PASS 방지
>
> 커버리지가 100%가 아니면 PASS 줄 끝에 `holes=N`을 붙인다. 단일 테스트에서는 정상, `all`에서는 0이어야 한다.

## 5. TB 자체 검증 (버그 주입)

TB가 버그를 실제로 잡는지도 확인한다. DUT 복사본에 `ifdef`로 버그 두 개를 넣어 두었다.

| define | 버그 | 잡는 체크 | 실행 |
|---|---|---|---|
| `INJECT_BUG_OVF` | full이어도 write를 받음 | 9번째 write 다음 사이클 `full : dut=0 model=1`, `count : dut=9 model=8` | `xrun ... -define INJECT_BUG_OVF +TEST=fill_drain` |
| `INJECT_BUG_HOLD` | read가 없어도 `oRD_DATA` 갱신 | 리셋 직후부터 `rd_data : dut=xx model=0` | `xvlog -sv -d INJECT_BUG_HOLD ...` 후 `--testplusarg TEST=smoke` |

> [!warning] 나쁜 예
> `rd_valid=1`일 때만 `rd_data`를 비교하는 TB는 `INJECT_BUG_HOLD`를 놓친다. 스펙이 "유지"라고 하면 유지도 체크 대상이다.

## 6. 범위 밖 (다음 레벨)

- DEPTH/WIDTH 파라미터 스윕 (DEPTH=2 같은 경계)
- X 주입 (`wr_en=X`일 때의 동작)
- SVA로 같은 규칙을 assertion으로 쓰기 (Lv.5)
- covergroup/cross로 카운터 대체 (Lv.4~5), 클래스 기반 환경 (Lv.4~6)

## 실행

```bash
xrun -sv 3_9_fifo_tb_graduation.sv -top ex3_9 +TEST=all +SEED=1
```

```bash
xvlog -sv 3_9_fifo_tb_graduation.sv
xelab ex3_9 -s ex3_9
xsim ex3_9 -R --testplusarg TEST=all --testplusarg SEED=1
```

> [!warning] 컴파일 미확인
> 작성한 PC에 시뮬레이터가 없어 읽기 검증만 했다. 툴에 따라 볼 곳: interface 안 clocking block 출력이 선언 초기화된 변수를 구동, 포트 연결에 interface 신호 계층 참조(`u_if.rd_data`), `final` 블록 안의 함수 호출.
