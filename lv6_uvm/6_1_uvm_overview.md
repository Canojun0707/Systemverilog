---
aliases:
  - UVM 개요
  - UVM 테스트벤치 아키텍처
tags:
  - systemverilog
  - uvm
  - study/level6
---

# 6-1 UVM 개요와 테스트벤치 아키텍처

| 레벨 | 커리큘럼 모듈 | 다루는 범위 |
|---|---|---|
| Lv.6 UVM 입문 | 6-1 | UVM을 쓰는 이유, 클래스 라이브러리 계층, component 트리, 역할 분담, Lv.4 클래스와의 대응, 실행 방법, 버전 차이 |

실행 예제는 `6_1_uvm_hello.sv` (top `tb_top`, test `hello_test` / `no_objection_test` / `error_test`)에 있다. 다음 단계는 `6_2_component_object_phasing.sv`다.

---

## 1. 왜 UVM인가

Lv.4에서 만든 계층형 테스트벤치(generator → driver → DUT → monitor → scoreboard)도 잘 돌아간다. 문제는 **사람마다, 프로젝트마다 모양이 다르다는 것**이다.

| 문제 (직접 만든 TB) | UVM이 주는 해결책 |
|---|---|
| 클래스 이름, 연결 방식, 종료 조건이 사람마다 다름 | 표준 베이스 클래스(`uvm_driver`, `uvm_monitor` …)와 정해진 phase |
| 다른 테스트를 하려면 env 코드를 고쳐야 함 | **factory override** — 코드 수정 없이 타입 교체 (6-6) |
| 설정값을 생성자 인자로 줄줄이 넘김 | **uvm_config_db** — 계층 경로로 설정 전달 (6-6) |
| mailbox로 직접 연결, 연결 실수 찾기 어려움 | **TLM 포트** — 연결 검사가 elaboration 시점에 됨 (6-7) |
| "언제 끝내지?"를 `#delay`나 이벤트로 처리 | **objection** — 할 일이 남은 component가 종료를 막음 |
| `$display` 로그 — 필터링·집계 불가 | **report 시스템** — verbosity, ID별 개수, summary |
| 자극 순서가 generator 안에 하드코딩 | **sequence** — 자극을 test에서 갈아 끼움 (6-3) |
| 다른 팀 VIP를 붙이기 어려움 | 모두 같은 구조라 agent 단위로 재사용 |

> [!tip] 한 줄 요약
> UVM은 "새로운 검증 기법"이 아니라 Lv.4에서 손으로 만든 구조를 **표준화한 클래스 라이브러리 + 실행 규칙(phasing)** 이다. 문법은 전부 Lv.4의 class, virtual method, mailbox 비슷한 것들이다.

> [!warning] 단점
> - 작은 블록 하나 검증하기엔 코드가 많다 (Hello World도 클래스 + 매크로 + package).
> - 매크로와 factory 때문에 처음에는 "어디서 뭐가 불리는지" 추적이 어렵다.
> - 시뮬레이션이 조금 느려진다 (특히 field 매크로).

---

## 2. 클래스 라이브러리 계층

```
uvm_void
 └─ uvm_object                       ← 데이터 (복사·비교·출력 가능)
     ├─ uvm_transaction
     │   └─ uvm_sequence_item        ← transaction (6-3)
     │       └─ uvm_sequence_base
     │           └─ uvm_sequence     ← 자극 시나리오 (6-3)
     ├─ uvm_phase, uvm_config 객체 …
     └─ uvm_report_object            ← 메시지 출력 능력
         └─ uvm_component            ← 구조물 (트리, phase)
             ├─ uvm_test
             ├─ uvm_env
             ├─ uvm_agent
             ├─ uvm_sequencer
             ├─ uvm_driver
             ├─ uvm_monitor
             └─ uvm_scoreboard
```

라이브러리를 기능별로 보면 다음과 같다.

| 층 | 내용 | 대표 클래스/기능 |
|---|---|---|
| 기반 | 객체, 리포트, factory | `uvm_object`, `uvm_factory`, `` `uvm_info `` |
| 구조 | component 트리, phasing | `uvm_component`, `uvm_phase`, objection |
| 설정 | 계층 경로 기반 설정 DB | `uvm_config_db`, `uvm_resource_db` |
| 통신 | TLM 1.0 포트/익스포트, FIFO | `uvm_analysis_port`, `uvm_tlm_fifo`, `uvm_seq_item_pull_port` |
| 자극 | sequence, sequencer | `uvm_sequence`, `uvm_sequencer` |
| 레지스터 | RAL (레지스터 모델) | `uvm_reg_block`, `uvm_reg` — PeakRDL로 생성 가능 (`6_11_ral.sv` 보충) |

`uvm_object`와 `uvm_component`의 차이는 `6_2_component_object_phasing.sv` 1절에 표로 정리했다.

---

## 3. component 트리 (전형적인 UVM 테스트벤치)

```
tb_top (module)
 ├─ dut (sync_fifo)                      ← RTL
 ├─ u_if (fifo_if)                       ← interface 인스턴스
 └─ initial run_test()
      │   uvm_config_db 로 virtual interface 전달
      ▼
uvm_test_top  (fifo_test : uvm_test)          ← run_test 가 만든 고정 이름
 └─ env  (fifo_env : uvm_env)
     ├─ wr_agt  (fifo_agent : uvm_agent)       ← active agent
     │   ├─ sqr  (uvm_sequencer #(fifo_txn))
     │   ├─ drv  (fifo_driver : uvm_driver)    ── vif ──▶ DUT 입력 구동
     │   └─ mon  (fifo_monitor : uvm_monitor)  ◀── vif ── DUT 관찰
     ├─ rd_agt  (passive 일 수도 있음 : mon 만)
     └─ scb  (fifo_scoreboard : uvm_scoreboard)
             ▲ analysis port (mon.ap → scb.imp)

     sequence (uvm_object, component 아님)
       └─ test 가 seq.start(env.wr_agt.sqr) 로 sequencer 에 붙여 실행
```

데이터 흐름:

```
 sequence ──item──▶ sequencer ──get_next_item──▶ driver ──pin──▶ DUT
                                                                  │
 scoreboard ◀──write(txn)── analysis port ◀── monitor ◀──pin─────┘
```

> [!note] 이름 규칙
> - `uvm_test_top` 은 `run_test()` 가 test 인스턴스에 붙이는 고정 이름이다. 메시지의 계층 이름이 모두 여기서 시작한다.
> - component의 "이름"은 `create("env", this)` 의 첫 인자다. 변수명과 같게 쓰는 것이 관례다.
> - DUT 인스턴스 이름은 `dut`, RTL 포트 규칙(`iXXX`/`oXXX`/`_N`)은 Lv.2와 같다. 클래스 이름은 소문자 snake_case (`fifo_txn`, `fifo_driver`).

---

## 4. 역할 분담

| component | 하는 일 | 하지 않는 일 |
|---|---|---|
| **test** | env 생성, 설정(config_db), factory override, 어떤 sequence를 돌릴지 결정, objection 관리 | 핀 구동, 비교 |
| **env** | agent·scoreboard·coverage 생성, TLM 연결 | 자극 결정 |
| **agent** | sequencer/driver/monitor 묶음. `is_active`로 active/passive 선택 | 비교 |
| **sequencer** | sequence가 만든 item을 driver에 중재(arbitration)해 넘김 | 핀 구동 |
| **driver** | item을 받아 virtual interface로 핀 레벨 신호 구동 (clocking block 사용) | 결과 판정 |
| **monitor** | 핀을 관찰해 transaction으로 복원, analysis port로 방송 | 핀 구동, 판정 |
| **scoreboard** | 기대값 모델과 실제값 비교, 남은 큐 점검(check_phase) | 핀 접근 |
| **sequence** (object) | item을 만들어 순서대로 보냄. 랜덤 제약 | 시간·핀 직접 제어 (driver 몫) |

> [!important] monitor는 driver를 믿지 않는다
> monitor는 driver가 무엇을 보냈는지 모른다는 전제로 **핀만 보고** transaction을 만든다. 그래야 passive agent(다른 IP가 구동하는 버스 관찰)로 재사용할 수 있다.

---

## 5. Lv.4 클래스 → UVM 클래스 대응

| Lv.4 (직접 만든 TB) | UVM | 바뀌는 점 |
|---|---|---|
| `class transaction` | `uvm_sequence_item` | `` `uvm_object_utils ``, do_copy/do_compare/convert2string |
| `class generator` + `mailbox` | `uvm_sequence` + `uvm_sequencer` | `start_item`/`finish_item`, sequencer가 중재 |
| `class driver` (mailbox.get) | `uvm_driver #(T)` | `seq_item_port.get_next_item()` / `item_done()` |
| `class monitor` (mailbox.put) | `uvm_monitor` + `uvm_analysis_port` | `ap.write(txn)` — 여러 구독자에게 방송 |
| `class scoreboard` | `uvm_scoreboard` + `uvm_analysis_imp` | `write()` 콜백, check_phase에서 잔여 점검 |
| `class environment` | `uvm_env` | build_phase에서 create, connect_phase에서 연결 |
| `program test` / `initial` 블록 | `uvm_test` + `run_test()` | `+UVM_TESTNAME`으로 선택 |
| 생성자 인자로 `virtual interface` 전달 | `uvm_config_db#(virtual fifo_if)::set/get` | 계층 경로로 전달 |
| `new()` | `T::type_id::create()` | factory override 가능 |
| `fork ... join_any` + `#timeout` 종료 | objection raise/drop | 종료 조건이 component별로 분산 |
| `covergroup` in class | `uvm_subscriber` 안의 covergroup | analysis port로 transaction 수신 |
| `$display("ERROR")` + 카운터 | `` `uvm_error `` + report server | 자동 집계, summary |

---

## 6. 실행 방법

### Cadence Xcelium

```bash
# UVM 1.2 (툴 내장 기본)
xrun -uvm 6_1_uvm_hello.sv -top tb_top +UVM_TESTNAME=hello_test

# 다른 UVM 라이브러리 (예 : IEEE 1800.2-2020 레퍼런스 구현)
xrun -uvm -uvmhome <UVM_HOME 경로> 6_1_uvm_hello.sv -top tb_top +UVM_TESTNAME=hello_test

# verbosity 올리기, 다른 test 선택
xrun -uvm 6_1_uvm_hello.sv -top tb_top +UVM_TESTNAME=error_test +UVM_VERBOSITY=UVM_HIGH
```

### Vivado xsim

```bash
xvlog -sv -L uvm 6_1_uvm_hello.sv
xelab tb_top -L uvm -s tb_top
xsim  tb_top -R --testplusarg UVM_TESTNAME=hello_test
xsim  tb_top -R --testplusarg UVM_TESTNAME=hello_test --testplusarg UVM_VERBOSITY=UVM_HIGH
```

- Vivado 내장 UVM은 **1.2**다. `-L uvm`이 라이브러리와 `uvm_macros.svh` 경로를 함께 잡는다.
- xsim의 plusarg는 `--testplusarg` 뒤에 `+` 없이 쓴다.

### 자주 쓰는 plusarg

| plusarg | 의미 |
|---|---|
| `+UVM_TESTNAME=<test>` | 실행할 test 클래스 (run_test 인자보다 우선) |
| `+UVM_VERBOSITY=UVM_HIGH` | 전체 verbosity |
| `+UVM_TIMEOUT=<time>,NO` | 전역 타임아웃 |
| `+UVM_MAX_QUIT_COUNT=<N>` | 에러 N개에서 중단 |
| `+UVM_OBJECTION_TRACE` | objection raise/drop 추적 (종료 안 될 때) |
| `+UVM_PHASE_TRACE` | phase 진행 추적 |
| `+UVM_CONFIG_DB_TRACE` | config_db set/get 추적 (6-6) |

> [!tip] 시뮬레이션이 안 끝나거나 바로 끝날 때
> - 0ns에 바로 끝남 → run_phase에서 `raise_objection`을 안 했다 (`no_objection_test` 참고).
> - 영원히 안 끝남 → 누군가 `drop_objection`을 안 했다. `+UVM_OBJECTION_TRACE`로 범인을 찾는다.

---

## 7. UVM 버전: 1.2 vs IEEE 1800.2-2020

| 항목 | UVM 1.2 (Accellera, 2014) | IEEE 1800.2-2020 (레퍼런스 구현 2020.3.x) |
|---|---|---|
| 지위 | Accellera 표준 | IEEE 표준 (1800.2-2017 → 2020 개정) |
| 툴 내장 | Xcelium, xsim, VCS, Questa 모두 기본 제공 | 라이브러리를 받아 `-uvmhome` 등으로 지정 |
| 버전 확인 | 시작 배너 `UVM-1.2` | 배너 `IEEE 1800.2-2020` 계열 |
| `starting_phase` 멤버 | 직접 접근 가능하지만 deprecated (1.2 에서 get/set 메서드 추가) | 제거 → `get_starting_phase()` / `set_starting_phase()` |
| `set_config_int` 등 | deprecated | 제거 → `uvm_config_db` 만 |
| `uvm_top` 전역 | 사용 가능 | `uvm_root::get()` 권장 |
| field 매크로 | 기존 구현 | 내부 재구현 (do_execute_op 기반). 사용법은 같음 |
| deprecated API | 기본 활성 | `UVM_ENABLE_DEPRECATED_API` 정의 시에만 일부 사용 가능 |

> [!important] 이 폴더의 코드 원칙
> 프로젝트에는 **1800.2-2020.3.1** 라이브러리가 있고, xsim은 **1.2**만 내장한다. 그래서 Lv.6 예제는 **두 버전에서 모두 도는 API만** 쓴다.
> - objection은 sequence가 아니라 **test의 run_phase**에서 raise/drop
> - `uvm_top` 대신 `uvm_root::get()`
> - 설정은 `uvm_config_db`만
> - `starting_phase`, `set_config_*`, `phase_done` 직접 접근 금지

버전 차이 항목 중 위 표의 세부(제거 시점, 매크로 내부 구현)는 각 라이브러리 릴리스 노트로 확인하지 않은 부분이 있다. 프로젝트에서 실제 라이브러리를 열어 확인할 것.

---

## 8. Hello World 해부 (`6_1_uvm_hello.sv`)

```systemverilog
`include "uvm_macros.svh"        // 매크로 (전처리)
package hello_pkg;
    import uvm_pkg::*;           // 클래스 (uvm_test, uvm_phase …)
    class hello_test extends uvm_test;
        `uvm_component_utils(hello_test)              // factory 등록
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
        virtual task run_phase(uvm_phase phase);
            phase.raise_objection(this);              // 끝내지 마
            `uvm_info("HELLO", "Hello, UVM!", UVM_LOW)
            #10ns;
            phase.drop_objection(this);               // 이제 끝내도 됨
        endtask
    endclass
endpackage

module tb_top;
    import uvm_pkg::*;
    import hello_pkg::*;
    initial run_test("hello_test");                   // 생성 → phasing → summary → $finish
endmodule
```

실행 순서:

| 시각 | 일어나는 일 |
|---|---|
| 0 | `run_test` → factory가 `hello_test`를 `uvm_test_top`으로 생성 |
| 0 | build → connect → end_of_elaboration → start_of_simulation (시간 소모 없음) |
| 0 | run_phase 시작, objection 1 |
| 10 / 20 | 메시지, drop → objection 0 |
| 20 | extract → check → report (PASS 출력) → final |
| 20 | UVM Report Summary 출력, `$finish` |

> [!example] 해 볼 것
> 1. `+UVM_TESTNAME=no_objection_test` — 0ns에 끝나는 것 확인
> 2. `+UVM_TESTNAME=error_test` — summary의 `UVM_ERROR : 1` 확인
> 3. `+UVM_VERBOSITY=UVM_HIGH` / `UVM_LOW` — 메시지 수 변화 확인
> 4. `run_test()`로 인자를 지우고 plusarg 없이 실행 — `UVM_FATAL [NOCOMP] No components instantiated ...` 확인 (문구는 라이브러리마다 조금 다름)

---

## 관련 노트

- [[plan]] — 커리큘럼 (Lv.6)
- [[lv2_rtl/00_index|Lv.2 문법 정리]] — DUT `sync_fifo` (2-10)
- 다음: `6_2_component_object_phasing.sv` — object vs component, phase 순서, objection, verbosity

> [!warning] 컴파일 미확인
> 작성한 PC에 시뮬레이터가 없어 읽기 검증만 했다. 에러가 나면 로그를 붙여서 알려 줄 것.
