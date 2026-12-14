---
aliases:
  - UART 검증 계획
  - uart verification plan
tags:
  - systemverilog
  - study/level7
  - uart
  - verification
---

# 7-1 UART 검증 계획

[[7_1_uart_spec]]을 근거로 "무엇을 확인하면 끝인가"를 정한다. 흐름은 **기능 → 테스트 → 체크 → 커버리지 → 사인오프**다. 구현은 두 단계로 나눈다.

| 단계 | 파일 | 방식 |
|---|---|---|
| 방향성(directed) | [[7_2_uart_rtl.sv]]의 `ex7_2` | 큐 비교, 시나리오 A~E. RTL을 만들면서 바로 돌린다 |
| 랜덤 + 커버리지 | `7_3_uart_uvm_env.sv` (7-3) | UVM agent, scoreboard, covergroup, 테스트 5종 이상 |

> [!info] 검증 계획을 RTL보다 먼저 쓰는 이유
> 계획이 없으면 "테스트가 다 통과했다"가 끝이 된다. 계획이 있으면 "계획한 기능이 모두 **관찰되었고**, 체커가 그것을 **검사했다**"가 끝이 된다. 커버리지 100 %는 체커가 맞다는 뜻이 아니고, 체커 PASS는 그 상황이 일어났다는 뜻이 아니다. 둘 다 필요하다.

## 1. 기능 목록 (Feature)

| ID | 기능 | 스펙 절 |
|---|---|---|
| F1 | TX 프레임 형식: start=0, LSB 먼저 8 비트, stop=1 | 5 |
| F2 | TX 비트 폭 = 16·OS_DIV 클럭 (모든 비트) | 5 |
| F3 | TX 연속 전송: 1 바이트 버퍼, 프레임 간 간격 0 | 4 |
| F4 | TX valid/ready: 전송 1회당 바이트 1개, 중복/누락 없음 | 4 |
| F5 | RX 정상 수신 (모든 바이트 값) | 5 |
| F6 | RX 보오 허용 오차 ±3 % | 5 |
| F7 | RX framing error: 데이터 + FERR, break 뒤 복구 | 6 |
| F8 | RX 글리치(짧은 0 펄스) 무시 | 6 |
| F9 | RX overrun: 새 바이트 버림, 기존 유지, OVR 펄스 1회 | 6 |
| F10 | RX valid/ready: 소비 전까지 data/FERR 유지 | 4 |
| F11 | loopback: TX→RX 내부 연결, oTXD=1 고정 | 7 |
| F12 | 리셋 값, 프레임 도중 리셋 후 정상 동작 | 6, 8 |

## 2. 테스트 목록

| 테스트 | 대상 기능 | 자극 | ex7_2 | 7-3 UVM |
|---|---|---|---|---|
| `uart_basic_test` | F1, F4, F5, F11 | 방향성 바이트 0x00, 0xFF, 0x55, 0xAA, 0x01, 0x80 | A, B | ○ |
| `uart_random_test` | F1, F4, F5, F10 | 랜덤 바이트 백여 개(7-3 : TX 60 + RX 60 + loopback 30), 랜덤 간격, 랜덤 `iRX_READY` | — | ○ |
| `uart_b2b_test` | F3 | valid를 내리지 않고 연속 전송 | A (시간 검사) | ○ |
| `uart_ferr_test` | F7 | stop=0 프레임, 긴 break 후 정상 프레임 | C | ○ |
| `uart_baud_var_test` | F6 | 라인 비트 길이 ×0.97, ×0.98, ×1.00, ×1.02, ×1.03 | C (±3 %) | ○ |
| `uart_overrun_test` | F9, F10 | `iRX_READY=0` 상태로 2 프레임 이상 | D | ○ |
| `uart_glitch_test` | F8 | 1/4 비트 이하 0 펄스 | E | △ (7-3 은 `uart_ferr_test` 안에 1 건 포함) |
| `uart_reset_test` | F12 | TX/RX 프레임 도중 리셋 | — | ✕ (7-3 미구현, 선택 과제) |

> [!note] 범위 밖
> 허용 오차를 **넘는** 보오(예: ±6 %)는 동작이 정의되지 않으므로 PASS/FAIL을 판정하지 않는다. 실험용으로 돌려 "어디서부터 깨지는가"를 관찰만 한다. 프레임 도중 `iLOOPBACK` 변경도 같은 이유로 제외.

## 3. 체크 (무엇을 어떻게 판정하나)

| ID | 체크 | 방법 | 위치 |
|---|---|---|---|
| C1 | TX로 들어간 바이트 = 라인에서 디코드된 바이트 (순서 포함) | 시스템 TX 모니터 → 큐 → 라인 모니터와 비교 | scoreboard |
| C2 | 라인으로 넣은 바이트(+FERR) = 시스템 RX로 나온 바이트 | 라인 드라이버 기록 → 큐 → RX 모니터와 비교 | scoreboard |
| C3 | TX 비트 폭 = 16·OS_DIV 클럭, stop = 1 | 라인 모니터가 비트마다 64 샘플이 모두 같은지 검사 (ex7_2 는 에지 간격) | 라인 모니터 |
| C4 | valid가 받아지기 전 내려가거나 data가 바뀌지 않음 | SVA: `valid && !ready \|=> valid && $stable(data)` | SVA 모듈 (bind) |
| C5 | `oRX_OVR` 횟수 = 예측한 overrun 횟수 | test 가 스펙으로 예측한 횟수(`cfg.exp_ovr`)와 비교 | scoreboard |
| C6 | 리셋 중 `oTXD==1`, `oRX_VALID==0`, `oRX_OVR==0` | SVA (리셋 구간) | SVA 모듈 (bind) |
| C7 | loopback 중 `oTXD==1` | SVA | SVA 모듈 (bind) |
| C8 | 테스트 끝에 기대 큐가 비었음 (누락 없음) | `check_phase`/`report_phase` | scoreboard |

> [!tip] 참조 모델은 스펙으로 만든다
> RX overrun 예측(C5)은 "출력 레지스터에 바이트가 있는가"만 따지면 된다(7-3 에서는 test 가 자극으로부터 횟수를 예측). RTL의 FSM 상태를 계층 참조로 읽어 오지 않는다. 읽어 오면 RTL 버그를 모델이 그대로 따라간다.

## 4. 커버리지 계획

| covergroup / 항목 | bins | 목표 | 관련 기능 |
|---|---|---|---|
| `cp_tx_data` | `{0x00}`, `{0xFF}`, `{0x55}`, `{0xAA}`, 나머지 4 구간 | 100 % | F1 |
| `cp_rx_data` | 같은 구성 | 100 % | F5 |
| `cp_rx_ferr` | 0, 1 | 100 % | F7 |
| `cp_scale` | 0.97, 0.98, 1.00, 1.02, 1.03 | 100 % | F6 |
| `x_scale_data` = `cp_scale` × 라인 데이터 경계값(`cp_edge_data`) | 5 × 4 | 100 % | F6 |
| `cp_tx_gap` | 0 (연속), 1 클럭 ~ 10 비트 미만, 10 비트 이상 | 100 % | F3 |
| `cp_rx_wait` | 0 클럭, 1~15 클럭, 16 클럭 이상, overrun 발생 | 100 % | F9, F10 |
| `cp_loopback` | 0, 1 | 100 % | F11 |
| 코드 커버리지 (line/branch/FSM) | RTL 전체 | line·branch 100 %, FSM 상태·전이 100 % (예외는 waiver) | 전체 |

> [!warning] 코드 커버리지 예외 후보
> - `default: state <= R_IDLE` / `T_IDLE` : 도달 불가 상태 복구용. 정상 시뮬에서는 실행되지 않는다 → waiver 사유를 적는다.
> - RX FSM 미사용 인코딩 5~7 : FSM 커버리지에서 제외.

## 5. 사인오프 기준

- [ ] 2 절의 필수 테스트 5종(basic, random, b2b, ferr, baud_var)이 **시드 10개 이상**에서 모두 PASS
- [ ] UVM_ERROR = 0, UVM_FATAL = 0, scoreboard 미매칭 0, 종료 시 기대 큐 비어 있음
- [ ] 4 절 기능 커버리지 100 % (예외는 근거와 함께 기록)
- [ ] 코드 커버리지 line/branch 100 %, FSM 100 % (waiver 목록 첨부)
- [ ] SVA 위반 0 (C4, C6, C7)
- [ ] 버그 주입 확인: RX 샘플 위치를 4 tick 당기거나(1 tick 정도는 ±3 % test 로 안 잡힌다 — 그것도 기록할 결과) stop 검사를 빼는 등 버그를 일부러 넣었을 때 **어떤 체커가 잡는지** 기록 (체커가 살아 있는지 확인)
- [ ] 리뷰 체크리스트([[7_5_review_checklist]]) 통과

## 6. 일정과 순서 (예상)

1. [[7_2_uart_rtl.sv]] RTL + `ex7_2` 방향성 TB로 기본 동작 확인
2. 7-3 UVM 환경: agent → scoreboard → basic_test → random/b2b → ferr/baud_var
3. 7-4 커버리지 리포트를 보고 빈 bin을 방향성 시퀀스로 채움 ([[7_4_coverage_debug]])
4. 7-5 코드 리뷰와 회고 ([[7_5_review_checklist]])

## 관련 노트

- 스펙: [[7_1_uart_spec]]
- 참고: [[3_9_fifo_tb_graduation.sv]] (Lv.3 방식 TB), [[6_10_fifo_uvm_env.sv]] (UVM 방식)
