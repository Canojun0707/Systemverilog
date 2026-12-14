---
aliases:
  - 커버리지 클로저
  - UART 디버깅
  - coverage closure
tags:
  - systemverilog
  - study/level7
  - uart
  - verification
  - coverage
---

# 7-4 커버리지 클로저와 디버깅

[[7_3_uart_uvm_env.sv]]를 여러 test와 seed로 돌린 뒤 **"무엇이 아직 확인되지 않았나"**를 찾아 채우고(클로저), 실패가 나면 원인을 좁히는(디버깅) 방법을 정리한다. 기준 문서는 [[7_1_uart_verif_plan]] 4~5 절이다.

> [!summary] 한 줄 요약
> 커버리지는 **여러 test를 병합한 결과**로 본다. 빈 bin마다 "도달 가능한가?"를 먼저 묻고, 가능하면 방향성 시퀀스로 채우고, 불가능하면 근거와 함께 제외한다. 디버깅은 **첫 번째 에러 → 시각 → 파형 → 최소 재현** 순서로 한다.

> [!warning] 툴 명령에 대해
> 아래 xrun/imc, xsim/xcrg 명령은 흔히 쓰는 형태를 적은 **예시**다. 옵션 이름과 지원 범위는 툴 버전마다 다르므로 실제로 쓰기 전에 각 툴 문서(Cadence Xcelium/IMC 사용자 가이드, Xilinx UG900)를 확인한다. 이 PC에는 시뮬레이터가 없어서 직접 돌려 보지 못했다.

---

## 1. 커버리지 두 종류

| 종류 | 무엇을 재나 | 누가 정하나 | UART 예 | 100 %의 의미 |
|---|---|---|---|---|
| 코드 커버리지 | 실행된 줄(block), 분기(branch), 조건(expression), FSM 상태/전이, 토글 | 툴이 RTL에서 자동 추출 | `R_STOP → R_BREAK` 전이가 일어났나 | RTL의 모든 코드가 **한 번은 실행됨** |
| 기능 커버리지 | covergroup bin, cover property | 검증 엔지니어가 스펙에서 | `cp_baud_scale × cp_edge_data` 20 bin | 계획한 **상황이 모두 일어남** |

> [!info] 둘 다 필요한 이유
> - 코드 100 %인데 기능이 비는 경우: RX가 `0x55`, `0xAA`만 받아도 모든 줄은 실행된다. 하지만 ±3 % 보오나 framing error 뒤 복구는 확인하지 않았다.
> - 기능 100 %인데 코드가 비는 경우: 계획에 없던 기능이 RTL에 있다(예: `default:` 복구 분기). 스펙에 없는 코드이거나 계획이 빠뜨린 것이다.
> - 그리고 **둘 다 100 %여도 체커가 틀리면 소용없다.** 커버리지는 "일어났다"만 말한다. "맞았다"는 scoreboard와 SVA가 말한다.

---

## 2. 커버리지 수집과 리포트

### 2-1. Xcelium (xrun) + IMC

```bash
# test 별로 실행. -covtest 로 이름을 붙여 두면 병합할 때 구분된다 (예시)
xrun -sv -uvm 7_3_uart_uvm_env.sv -top tb_top \
     -coverage all -covdut uart_top -covoverwrite \
     -covtest basic_s1 +UVM_TESTNAME=uart_basic_test -svseed 1

xrun ... -covtest random_s7 +UVM_TESTNAME=uart_random_test -svseed 7
xrun ... -covtest ferr_s3   +UVM_TESTNAME=uart_ferr_test   -svseed 3
```

- `-coverage all`: block/expression/FSM/toggle/functional 전부. 가볍게 하려면 `-coverage b:f:u`(block, FSM, functional)처럼 고른다.
- `-covdut uart_top`: 코드 커버리지를 DUT 아래로 한정한다. TB 클래스 코드가 섞이면 숫자가 의미 없어진다.
- 결과는 `cov_work/scope/<covtest>/`에 쌓인다.

```bash
# 병합 후 리포트 (IMC 배치 모드, 예시)
imc -execcmd "merge cov_work/scope/* -out all_tests; \
              load -run cov_work/scope/all_tests; \
              report -summary; \
              report -detail -metrics covergroup -out cg_detail.txt"
imc &        # GUI : 계층 트리에서 uart_top / covergroup 별 % 와 빈 bin 확인
```

### 2-2. Vivado xsim + xcrg

- **기능 커버리지**(covergroup)는 xsim이 기본으로 모아 `xsim.covdb/`에 저장한다.
- **코드 커버리지**는 xelab에 옵션을 줘야 한다(지원 버전과 옵션 이름은 UG900에서 확인).

```bash
xvlog -sv -L uvm 7_3_uart_uvm_env.sv
xelab tb_top -L uvm -s tb_top -cc_type sbct -cc_db uart_db -cc_dir ./cc_run     # s=statement b=branch c=condition t=toggle (예시)
xsim  tb_top -R --testplusarg UVM_TESTNAME=uart_random_test -sv_seed 7

# 리포트 (예시)
xcrg -report_format html -dir xsim.covdb -report_dir fcov_report                  # 기능 커버리지
xcrg -cc_dir ./cc_run -cc_db uart_db -cc_report ccov_report                       # 코드 커버리지
```

### 2-3. 로그 한 줄로 먼저 보기

[[7_3_uart_uvm_env.sv]]의 `uart_coverage::report_phase`가 test마다 아래처럼 찍는다. 툴 리포트를 열기 전에 이것부터 본다.

```
UVM_INFO ... [COV] cg_tx=75.0% cg_rx=66.7% cg_line=40.0% cg_gap=66.7%
```

> [!note] get_coverage()의 숫자
> covergroup 전체 %는 coverpoint/cross별 %의 가중 평균이다. 가중 방식(`option.weight`)과 cross 계산 방식이 툴마다 조금 달라 **소수점이 다를 수 있다.** 판정은 % 하나가 아니라 **빈 bin 목록**으로 한다.

---

## 3. 리포트 읽는 법 — UART 예

test 하나씩은 계획을 다 채우지 못한다. 어떤 test가 어떤 bin을 채우는지 미리 표로 만들어 두면 빈칸의 원인을 바로 찾을 수 있다.

| covergroup / bin | basic | random | b2b | ferr | baud_var | overrun |
|---|---|---|---|---|---|---|
| `cp_tx_data` 경계 4 + 구간 4 | 경계 4, 구간 3 (r3 빔) | 대부분 (seed) | 일부 (seed) | — | — | — |
| `cp_loopback` 0 / 1 | ● / ● | ● / ● | ● / ● | — | — | — |
| `cp_rx_data` | 경계 4 + 구간 3 | 대부분 (seed) | 일부 | 일부 | ● 전부 | 일부 |
| `cp_rx_ferr` 1 | — | ● (10 %) | — | ● | — | — |
| `cp_rx_wait` w0 | ● | — | ● | — | ● | ● (해제 뒤 44) |
| `cp_rx_wait` w_short / w_long | — | ● / ● | — | ● / (seed) | — | — / ● |
| `cp_rx_wait` ovr | — | — | — | — | — | ● |
| `x_scale_data` 20 bin | 1.00 × 4 | 일부 (seed) | 일부 (seed) | 1.00 × 00 + seed | ● 전부 | — (11~44 는 경계값 아님) |
| `cp_tx_gap` b2b / short / long | ● / — / ● | ● / ● / ● | ● / — / ● | — | — | — |

(● = 그 test가 결정적으로 채움. "seed"는 seed마다 다름. 표는 [[7_3_uart_uvm_env.sv]]의 시나리오를 읽고 손으로 만든 **예상**이며 실측이 아니다.)

> [!tip] 이 표에서 바로 보이는 것
> - `cp_rx_wait`의 `w0`(ready를 미리 올려 둔 경우)은 `rx_wait_max=0`인 test에서만 나온다. random test만 돌리면 영원히 0 %다 → **자극 knob이 bin을 막는 구조**.
> - 측정되는 대기 클럭은 드라이버가 고른 값보다 1 크다(1~31). ferr test는 0~20을 고르므로 `w_long`(16 이상)은 15~20을 뽑았을 때만 나온다 → seed에 따라 빌 수 있다.
> - `cp_tx_gap`의 `short`은 random test의 간격 분포(`[700:1200]` 클럭 구간)에 기대고 있다. 분포를 바꾸면 사라질 수 있다.

---

## 4. 빈 bin 채우기 (hole closing)

### 4-1. 순서

```mermaid
flowchart TD
    A[빈 bin 발견] --> B{스펙상 도달 가능한가?}
    B -- 아니오 --> C[ignore_bins / illegal_bins 또는 waiver<br/>근거를 문서에 기록]
    B -- 예 --> D{랜덤 seed 를 늘리면 채워지나?}
    D -- 예, 확률이 낮을 뿐 --> E[constraint 분포 조정<br/>예: dist 가중치]
    D -- 아니오, 구조적으로 막힘 --> F[방향성 시퀀스 / 새 test 추가]
    E --> G[회귀에 넣고 병합 리포트 재확인]
    F --> G
    C --> G
```

> [!warning] 하지 말 것
> - **bin을 지워서 100 %를 만드는 것.** "안 나와서 뺐다"가 아니라 "스펙상 불가능해서 뺐다"여야 한다.
> - **체커 없이 커버리지만 채우는 것.** 새 시퀀스를 넣으면 그 상황의 결과를 scoreboard/SVA가 **실제로 검사하는지** 같이 확인한다(검증 계획 5 절 "버그 주입").

### 4-2. UART에서 구조적으로 막히는 hole과 대응

| hole | 원인 | 대응 |
|---|---|---|
| `cp_rx_wait.w0`가 random에서 0 | ready 드라이버가 valid를 본 뒤에만 ready를 올림 | 기존 basic/b2b/baud_var(항상 ready)를 회귀에 포함. 또는 random test에 "ready 미리 올림" 모드를 섞음 |
| `cp_tx_gap.short_gap`가 가끔 0 | 시스템 간격이 라인 간격으로 바로 대응하지 않음(THR) | 아래 `uart_gap_seq` 같은 방향성 시퀀스: TX가 idle이 된 뒤 k 비트 기다렸다 보냄 |
| `x_scale_data` 일부 빔 | 랜덤 데이터가 경계값 4개에 걸릴 확률이 1/64 | baud_var test(5 배율 × 경계 4개 방향성)로 결정적으로 채움 |
| `cp_rx_ferr=1` + `scale=0.97` 조합(계획에 없음) | 계획에 cross가 없음 | 계획을 먼저 고칠지 판단. 필요하면 cross 추가 → 그다음 자극 |

라인 간격 1~9 비트를 확실히 만드는 시퀀스 예(7-3 파일에는 없음, 연습용 스케치):

```systemverilog
// TX 가 idle 이 된 뒤 gap_bits 만큼 기다렸다가 다음 바이트를 보낸다
class uart_gap_seq extends uvm_sequence #(uart_sys_item);
    `uvm_object_utils(uart_gap_seq)
    virtual uart_sys_if vif;          // test 가 넣어 줌 (cfg.sys_vif)
    function new(string name = "uart_gap_seq");
        super.new(name);
    endfunction
    virtual task body();
        uart_sys_item item;
        for (int gap_bits = 1; gap_bits <= 9; gap_bits++) begin
            do @(vif.mon_cb); while (vif.mon_cb.tx_busy !== 1'b0);   // 직전 프레임 끝
            item = uart_sys_item::type_id::create("item");
            start_item(item);
            item.kind    = SYS_TX;
            item.data    = 8'(gap_bits);
            item.gap_cyc = gap_bits * UART_BIT_CLK;                   // 라인 간격 ≈ gap_bits 비트 (+tick 정렬 0~3 클럭)
            finish_item(item);
        end
    endtask
endclass
```

### 4-3. 코드 커버리지 hole과 waiver

| 항목 | 정상 시뮬에서 실행되나 | 처리 |
|---|---|---|
| `uart_tx` `default: state <= T_IDLE` | 아니오 (2 비트 enum이 꽉 참) | waiver: "도달 불가, 방어 코드" |
| `uart_rx` `default: state <= R_IDLE` | 아니오 (인코딩 5~7 미사용) | waiver + FSM 커버리지에서 5~7 제외 |
| `R_START → R_IDLE` (글리치 버림) | ferr test의 글리치 항목에서만 | 회귀에 ferr test 필수 |
| `R_STOP → R_BREAK`, `R_BREAK → R_IDLE` | ferr test, random(10 %) | — |
| `T_STOP → T_START` (THR 대기 중) | b2b, basic | — |
| `oRX_OVR <= 1` 분기 | overrun test만 | 회귀에 overrun test 필수 |
| `iTX_DATA` 토글 | random이면 8 비트 모두 0↔1 | — |
| `iLOOPBACK` 0→1→0 토글 | basic, random, b2b | — |

> [!info] waiver를 쓰는 형식
> "항목 / 위치(파일:줄) / 왜 도달 불가인가 / 누가 언제 승인" 4 가지를 남긴다. 사인오프 때 waiver 목록이 [[7_1_uart_verif_plan]] 5 절 체크리스트의 첨부물이 된다.

---

## 5. 디버깅 흐름

### 5-1. 순서

1. **로그 맨 끝**: `UVM Report Summary`에서 `UVM_ERROR`/`UVM_FATAL` 개수와 ID(`[SCB]`, `[SVA]`, `[TXMON]`)를 본다.
2. **첫 번째 에러**를 찾는다. 뒤의 에러는 대개 첫 에러의 여파다(큐가 한 칸 밀리면 이후 비교가 전부 틀린다).
3. 그 에러의 **시각**을 적는다. scoreboard 에러는 "비교한 시각"이라 원인보다 늦다. RX라면 약 1 프레임(6.4 us) 앞부터 본다.
4. **파형**으로 그 구간을 본다: `iRXD` → `rxd_sync` → `state` → `tick_cnt` → `shreg` → `oRX_DATA`.
5. **최소 재현**: 같은 seed로 다시 돌리고, 가능하면 그 프레임 하나만 보내는 방향성 test로 줄인다(CLAUDE.md: 버그 발견 시 재현 TB 먼저).
6. 고친 뒤 **같은 seed + 회귀 전체**를 다시 돌린다.

### 5-2. 로그 조절 (UVM 표준 plusarg)

| plusarg | 용도 |
|---|---|
| `+UVM_TESTNAME=uart_ferr_test` | test 선택 |
| `+UVM_VERBOSITY=UVM_HIGH` | 전체 verbosity. scoreboard의 `MATCH` 로그가 보인다 |
| `+uvm_set_verbosity=uvm_test_top.env.scb,SCB,UVM_HIGH,run` | 특정 컴포넌트·ID만 올림 (로그 폭주 방지) |
| `+UVM_MAX_QUIT_COUNT=1` | 첫 `UVM_ERROR`에서 바로 종료 → 첫 에러 시각에서 파형이 끝남 |
| `+UVM_OBJECTION_TRACE` | 시뮬이 안 끝날 때(TIMEOUT) 누가 objection을 들고 있는지 |
| `+UVM_PHASE_TRACE` | phase 진행 확인 |
| `+UVM_CONFIG_DB_TRACE` | `NOCFG`/`NOVIF` fatal 원인 (set 경로와 get 경로가 다른지) |

seed 지정: xrun은 `-svseed 7`(로그에 seed가 찍힘), xsim은 `-sv_seed 7`. **실패한 seed는 반드시 기록**한다.

### 5-3. 파형

- xrun: `-access +rwc`로 신호 접근을 열고, SHM 데이터베이스에 probe 후 SimVision(`-gui`)으로 본다. 7-3 파일은 `+DUMP`를 주면 VCD를 남긴다(느리고 크다. 긴 random test에는 쓰지 않는다).
- xsim: `xelab ... -debug typical` 후 `xsim tb_top -gui`, 또는 Tcl 배치에서 `log_wave -r /`로 기록해 두고 나중에 연다.
- 보는 신호 묶음(UART):
  - 시스템 TX: `iTX_VALID`, `iTX_DATA`, `oTX_READY`, `u_tx.thr_full`, `u_tx.state`
  - 라인: `oTXD`, `iRXD`, `u_rx.rxd_sync`, `u_baud.oTICK`
  - RX 내부: `u_rx.state`, `u_rx.tick_cnt`, `u_rx.bit_cnt`, `u_rx.shreg`, `u_rx.stop_sample`
  - 시스템 RX: `oRX_VALID`, `oRX_DATA`, `oRX_FERR`, `oRX_OVR`, `iRX_READY`

### 5-4. 트랜잭션 기록

UVM item을 파형 옆에 막대로 보여 주는 기능이다. 사이클 단위 신호보다 "몇 번째 바이트에서 틀렸나"를 찾기 쉽다.

- 툴마다 켜는 방법이 다르다(Cadence는 SimVision 트랜잭션 스트림, Vivado는 지원 범위가 제한적). 정확한 옵션은 툴 문서를 확인한다.
- 대안으로 가장 확실한 방법은 **monitor의 `convert2string()` 로그**다. 7-3의 모든 item은 `convert2string()`이 있으니 `UVM_HIGH`로 올리면 시간순 트랜잭션 목록이 로그에 남는다.

---

## 6. 흔한 UART 버그와 증상

| 버그 | 어디서 보이나 | 증상 |
|---|---|---|
| 비트 순서 반대 (MSB 먼저) | `[SCB] RX/TX MISMATCH` | `0x01 ↔ 0x80`, `0x55 ↔ 0xAA`가 서로 바뀜. **`0x00`, `0xFF`, `0x81` 같은 대칭 값은 통과** → 경계값만으로는 부족한 이유 |
| 샘플 위치가 중앙이 아님 (예: start 확인을 4 tick 당김) | baud_var test | 1.00·0.97에서는 PASS. stop 샘플이 148~149 tick으로 당겨져 1.03(stop 시작 148.3 tick)에서만 **확률적으로** FERR 오판. 허용 오차의 느린 쪽이 +5.6 % → 약 +2.8 %로 좁아짐 |
| 데이터 비트 수 off-by-one (7 또는 9) | 모든 RX | stop 샘플이 데이터 비트로 밀려 FERR이 데이터 MSB에 따라 들쭉날쭉, 값이 1 비트 시프트 |
| 분주 반올림 대신 버림 | `[TXMON] 비트 폭` | 기본 파라미터(OS_DIV=4.0)에서는 안 보임. CLK_HZ/BAUD를 바꾼 회귀에서만 드러남 → 파라미터 조합 회귀 필요 |
| `oTXD` 리셋 값 0 | `[SVA] a_rst_val` | 상대 장치가 리셋 동안 break로 봄 |
| framing error 뒤 R_BREAK 없음 | ferr test의 break 항목 | `{ferr=1, 00}`이 여러 개 쏟아짐 → `기대값 없는 RX 출력` |
| 글리치 필터 없음 (start 중앙 재확인 생략) | ferr test의 글리치 항목 | 글리치 뒤 가짜 바이트 1개 → `기대값 없는 RX 출력`, 이어서 다음 프레임 MISMATCH |
| overrun 시 덮어쓰기 | overrun test | `[OVR] 붙잡힌 출력` 에러 + `RX MISMATCH`(11 대신 33) |
| ready를 기다리지 않고 valid를 내림 | `[SVA] a_rx_hold` | 바이트 누락 → check_phase `나오지 않은 RX 바이트` |
| THR 이동 시점이 늦음 (stop 끝이 아니라 idle 다음 tick) | b2b test | `[B2B] 연속 TX 프레임 0 개` (gap이 1~4 클럭) |
| 동기화기 없음 (`iRXD`를 FSM이 바로 봄) | **시뮬레이션에서는 안 보인다** | 실리콘/FPGA에서 드물게 깨진 바이트. CDC 툴(`report_cdc` 등)과 리뷰([[7_5_review_checklist]])로만 잡는다 |

> [!example] 디버깅 예: "RX MISMATCH exp={0,c3} act={0,e1}" (0.97 배율)
> 1. `c3 = 1100_0011`, `e1 = 1110_0001`. LSB 먼저 수신 순서로 쓰면 `1100_0011` vs `1000_0111` → 한 비트씩 **앞으로 밀림**. 샘플 시점이 늦어지고 있다.
> 2. 빠른 송신기(0.97, 비트가 짧음)에서만 나면 "샘플 위치가 비트 중앙보다 늦다" 쪽을 의심한다(늦은 샘플이 다음 비트에 걸림). 느린 송신기(1.03)에서만 난다면 반대로 "이르다". 1.00에서도 난다면 보오와 무관한 off-by-one이다. 파형에서 T0 이후 `tick_cnt`가 7(8 번째 tick)이 아니라 더 늦게 start를 확인하는지 본다.
> 3. 재현 TB: `lseq.add(8'hC3, 1'b1, 970, 2)` 한 개만 보내는 test를 만든다.
> 4. RTL을 고치고 같은 seed + 회귀 전체를 다시 돌린다.

---

## 관련 노트

- 앞: [[7_3_uart_uvm_env.sv]] · 계획: [[7_1_uart_verif_plan]] · 스펙: [[7_1_uart_spec]]
- 다음: [[7_5_review_checklist]]
- 참고: [[6_9_regression]] (회귀 스크립트), [[6_10_fifo_uvm_env.sv]]
