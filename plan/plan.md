# SystemVerilog 다단계 커리큘럼 (개요, 2차안)

세부 레슨 내용은 아직 없는 뼈대 문서다. 레벨마다 진입 조건이 있어, 조건을 충족하면 중간 레벨부터 시작할 수 있다. ★ 표시는 중간 과제 또는 졸업 과제다.

2차안은 가상 학습자 시뮬레이션 검토 결과를 반영했다(문서 끝 "변경 이력" 참고).

## 진행 규칙

- 이 PC에는 시뮬레이터가 없다. 학습자가 다른 환경(Xcelium `xrun -sv` 등)에서 시뮬레이션을 돌린다.
- 스텝마다 개념 설명 → 과제 → 제출 → 리뷰 순서로 진행한다. 통과하면 다음 스텝으로 넘어간다.
- 스텝 이름은 `levelL_N` 형식이다. `L`은 커리큘럼 레벨(Lv.1 → 1), `N`은 그 레벨 안의 순번(0부터). 커리큘럼 모듈 번호(1-2, 1-5 …)와는 별개다.
- 레슨 파일은 `levelL_N/levelL_N_<주제>.md`, 과제 코드는 같은 `levelL_N/` 폴더에 둔다.
- 과제 코드 파일은 `levelL_N_<모듈명>.sv`로 짓는다. **`levelL_N_` 뒤의 이름이 곧 모듈 이름이다.**
  - 예: `level1_0_counter.sv` → `module counter`, `level1_0_tb_counter.sv` → `module tb_counter`
  - 레슨의 과제 안내에는 파일 이름과 모듈 이름을 표로 함께 적는다.
- DUT 포트는 **포트 / 방향(input·output·inout) / 폭 / 설명** 표로 명시한다.
- DUT 과제에는 **동작 명세**를 반드시 넣는다: 리셋 동작, 조건별 우선순위 표, 조합 출력 정의, 사이클 단위 타이밍 예시 표.
- 과제는 **제3자가 이 문서만 보고 설계·검증할 수 있는 명세서**로 쓴다. 다음 절을 모두 채운다:
  1. 개요(블록도) 2. 산출물(파일/모듈) 3. 파라미터 4. 인터페이스 5. 클럭·리셋 6. 기능 7. 타이밍
  8. 설계 제약 9. TB 요구사항(구조, 구동 규칙, 기대값 모델·체크 시점, 시나리오 표, 종료·출력 형식) 10. 실행 명령 11. 완료 기준
- 기준 예시: [[level1_0_logic_always]]의 "과제 1 — 명세서"
- 레슨 상단에 **레벨 / 커리큘럼 모듈 / 다루는 범위** 매핑 표를 넣는다.
- 포트 이름 규칙 (이 학습 폴더 전용):

| 방향 | 접두어 | 본체 | 예 |
|---|---|---|---|
| input | `i` | 대문자 | `clk` → `iCLK`, `en` → `iEN` |
| output | `o` | 대문자 | `cnt` → `oCNT`, `tc` → `oTC` |
| inout | `b` | 대문자 | `data` → `bDATA` |

  - active-low는 `_N` 접미어를 붙인다: `rst_n` → `iRST_N`
  - 내부 신호(`logic` 변수, 파라미터가 아닌 것)는 소문자 snake_case 그대로 둔다. 파라미터는 대문자(`WIDTH`).
  - TB에서 DUT 포트에 연결하는 신호는 접두어를 빼고 소문자로 쓴다: `.iCLK(clk)`, `.oCNT(cnt)`
- **모든 스텝 레슨과 과제 안내는 끝에 아래 제출 안내를 반드시 넣는다.**

> [!important] 제출할 것
> 1. 작성한 **코드 전체** (DUT + TB)
> 2. **시뮬레이션 로그** (컴파일 메시지부터 `PASS`/`FAIL` 출력까지)
> 3. 보너스 질문 답변
>
> 코드와 로그를 함께 붙여 줘야 리뷰가 시작된다. 로그 없이 코드만 보내면 "컴파일 미확인" 상태로 리뷰한다.

## 스텝 진행 현황

| 스텝 | 레벨 | 커리큘럼 모듈 | 주제 | 상태 |
|---|---|---|---|---|
| level1_0 | Lv.1 | 1-2, 1-4, 1-5, 1-6, 1-8(카운터) | logic, always_ff/always_comb, 카운터 | 진행 중 |
| level1_1 | Lv.1 | 1-7, 1-8(시프트 레지스터) | blocking vs non-blocking, 시프트 레지스터 → Lv.1 졸업 | 예정 |
| level2_0 | Lv.2 | 2-1 | typedef, enum, struct, package | 예정 |

## 레벨 구조

| 레벨 | 이름 | 진입 조건 | 졸업 과제 | 예상 시간 |
|---|---|---|---|---|
| Lv.0 | 준비 | 없음 | 시뮬레이터로 Hello World 실행, 파형 확인 | 5.5h |
| Lv.1 | RTL 입문 | 게이트, 플립플롭, 2진수를 설명할 수 있음 | 카운터와 시프트 레지스터 작성 | 19h |
| Lv.2 | RTL 실전 | always_comb / always_ff로 간단한 회로를 작성할 수 있음 | 파라미터화된 동기 FIFO 설계(테스트벤치 제공) | 32h |
| Lv.3 | 테스트벤치 기초 | 모듈을 읽고 FSM을 작성할 수 있음 | FIFO용 self-checking 테스트벤치 | 28.5h |
| Lv.4 | 클래스 기반 검증 | task와 interface로 테스트벤치를 작성할 수 있음 | 랜덤 자극을 쓰는 계층형 테스트벤치 | 31h |
| Lv.5 | 커버리지와 assertion | 계층형 테스트벤치를 작성할 수 있음 | Lv.4 테스트벤치에 covergroup과 SVA 추가 | 14.5h |
| Lv.6 | UVM 입문 | class, 랜덤화, 커버리지를 쓸 수 있음 | Lv.4~5 테스트벤치를 UVM 환경으로 이식 | 39h |
| Lv.7 | 종합 프로젝트 | 설계 경로: Lv.3 수료 / 검증 경로: Lv.5 수료 | 소형 IP(예: UART) 설계와 검증 환경 완성 | 29h |

예상 시간은 모듈을 한 번에 통과한다고 볼 때의 값이며, 실측이 아니라 추정치다.

## 레벨별 모듈

### Lv.0 준비
- 0-1 디지털 논리 진단: 2진수, 게이트, 플립플롭, 클럭
- 0-2 HDL이란: 소프트웨어 코드와 회로 기술의 차이, 시뮬레이션과 합성
- 0-3 ★ 실습 환경: 시뮬레이터 실행, 파형 보기

### Lv.1 RTL 입문
- 1-1 module, port, 인스턴스화
- 1-2 logic과 기본 데이터 타입, 숫자 리터럴, 4-state 값
- 1-3 연산자
- 1-4 최소 테스트벤치: initial, 클럭 생성, $display
- 1-5 ★ 조합논리: assign, always_comb, if / case, 래치 방지
- 1-6 순차논리 1: always_ff와 리셋
- 1-7 순차논리 2: blocking과 non-blocking
- 1-8 ★ 졸업 과제: 카운터와 시프트 레지스터

### Lv.2 RTL 실전
- 2-1 사용자 정의 타입: typedef, enum, struct, package
- 2-2 배열: packed와 unpacked
- 2-3 function과 task (합성 관점)
- 2-4 FSM 설계
- 2-5 ★ 중간 과제: FSM 미니 프로젝트
- 2-6 parameter와 generate
- 2-7 interface와 modport
- 2-8 파이프라인과 valid/ready 핸드셰이크 (가장 어려운 모듈, 세부 설계 시 2~3개 레슨으로 분할)
- 2-9 합성 가능한 코딩 스타일과 흔한 함정
- 2-10 ★ 졸업 과제: 동기 FIFO (테스트벤치 제공)

### Lv.3 테스트벤치 기초
- 3-1 테스트벤치 구조
- 3-2 task / function으로 자극 만들기
- 3-3 동적 배열, queue, 연관 배열
- 3-4 ★ self-checking: 기준 모델과 자동 비교
- 3-5 시뮬레이션 시간과 이벤트 스케줄링
- 3-6 clocking block과 program, 경쟁 조건(race) 피하기
- 3-7 BFM(bus-functional model)
- 3-8 파일 입출력과 시스템 태스크
- 3-9 ★ 졸업 과제: FIFO용 self-checking 테스트벤치

### Lv.4 클래스 기반 검증
- 4-1 class 기초: 객체, 핸들, 생성자
- 4-2 상속, 다형성, virtual 메서드
- 4-3 랜덤화와 constraint
- 4-4 ★ 중간 과제: 랜덤 transaction 생성기
- 4-5 프로세스와 통신: fork-join, mailbox, semaphore, event
- 4-6 virtual interface
- 4-7 계층형 테스트벤치: transaction, generator, driver, monitor, scoreboard, environment
- 4-8 ★ 졸업 과제: 계층형 테스트벤치

### Lv.5 커버리지와 assertion
- 5-1 functional coverage: covergroup, bin, cross
- 5-2 SVA 1: immediate assertion과 기본 concurrent assertion
- 5-3 SVA 2: sequence와 property
- 5-4 ★ 졸업 과제: Lv.4 테스트벤치에 covergroup과 SVA 추가

### Lv.6 UVM 입문
- 6-1 UVM 개요와 테스트벤치 아키텍처
- 6-2 component와 object, phasing
- 6-3 transaction(sequence item)과 sequence
- 6-4 driver, monitor, agent
- 6-5 ★ 중간 과제: agent 하나로 DUT 구동
- 6-6 configuration과 factory
- 6-7 TLM 통신
- 6-8 scoreboard와 coverage
- 6-9 테스트 구성과 회귀(regression) 실행
- 6-10 ★ 졸업 과제: UVM 환경으로 이식

### Lv.7 종합 프로젝트
- 7-1 스펙 읽기와 검증 계획 작성
- 7-2 ★ RTL 설계
- 7-3 검증 환경 구축 (설계 경로는 Lv.3 방식, 검증 경로는 Lv.4~6 방식)
- 7-4 커버리지 클로저와 디버깅
- 7-5 ★ 코드 리뷰와 회고
- 선택 주제: DPI, 저전력/CDC 개요, 형식 검증(formal) 개요

## 진행 경로와 예상 총 학습 시간

| 경로 | 순서 | 한 번에 통과 시 | 재시도 포함(시뮬레이션 중앙값) |
|---|---|---|---|
| 설계 중심 | Lv.0 → 1 → 2 → 3 → 7 | 약 114h | 약 130h |
| 검증 중심 | Lv.0 → 1 → 2(2-6, 2-9 생략) → 3 → 4 → 5 → 6 → 7 | 약 193h | 약 220h |
| 전체 | Lv.0 → 7 순서대로 | 약 199h | 약 225h |

주 5시간 기준으로 설계 중심은 약 6개월, 전체는 약 10~11개월이다.

## 변경 이력

1차안 대비 2차안 변경점(가상 학습자 100명 × 100회 시뮬레이션 검토 결과):
- Lv.1: 최소 테스트벤치를 조합논리 앞으로 이동, 순차논리를 두 모듈로 분할
- Lv.2, 4, 6: 레벨 중간에 과제 추가. Lv.2 FIFO 졸업 과제는 테스트벤치 제공
- Lv.3: 이벤트 스케줄링을 첫 모듈에서 clocking block 직전으로 이동, self-checking을 앞당김
- 기존 Lv.4를 클래스 기반 검증(Lv.4)과 커버리지·assertion(Lv.5)으로 분리, 이후 레벨 번호 한 칸씩 이동
- 검증 경로에 valid/ready 핸드셰이크 포함
- 종합 프로젝트 진입 조건을 경로별로 분리(설계 경로는 Lv.3 수료)

시뮬레이션은 가정에 기반한 모델이므로 수치는 상대 비교용이다.

## 참고한 강의 구성
- Coursera "SystemVerilog Tutorials: Hardware Design & Verification": 기초 → 자료구조와 타입 → 순차논리와 FSM, 프로젝트를 누적해 가는 구성
- Doulos "Introduction to SystemVerilog": Verilog 선수 → interface, RTL, clocking block, 배열과 queue, BFM, 랜덤화, 커버리지, DPI 순서
- Udemy "SV pre-UVM" 계열: UVM 전에 transaction, 채널, 랜덤 생성, driver BFM, environment를 먼저 익히는 구성
- 인프런 "UVM 테스트벤치 기초": OOP 복습 → 구조 → phasing → transaction → sequence → configuration/factory → TLM → scoreboard/coverage