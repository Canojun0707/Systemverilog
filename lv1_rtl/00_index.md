---
aliases:
  - Lv.1 문법 정리
tags:
  - systemverilog
  - study/level1
---

# Lv.1 RTL 입문 — 문법 정리

[[plan]]의 Lv.1 모듈(1-1 ~ 1-8)을 문법별 `.sv` 파일로 정리했다. 설명은 코드 주석에 있다. 파일마다 맨 아래에 예제 TB(`ex1_N` 또는 `tb_*`)가 있어 혼자서도 돌려 볼 수 있다.

| 순서 | 파일 | 커리큘럼 | 내용 | top |
|---|---|---|---|---|
| 1 | `1_1_module_port.sv` | 1-1 | module, 포트, 파라미터, 인스턴스, 연결 방식 5가지 | `ex1_1` |
| 2 | `1_2_data_types.sv` | 1-2 | 타입 표, 4-state, 리터럴, 부분 선택, signed 확장 함정, `$clog2` | `ex1_2` |
| 3 | `1_3_operators.sv` | 1-3 | 우선순위, carry 손실, `==`/`===`/`==?`, `if(x)`, 시프트, concat, `inside` | `ex1_3` |
| 4 | `1_4_tb_basic.sv` | 1-4 | timescale, 클럭·리셋, `@`/`wait`/`repeat`, `$display`/`$strobe`/`$monitor`, self-check 구조 | `tb_simple_reg` |
| 5 | `1_5_comb.sv` | 1-5 | `assign`/`always_comb`, MUX 3가지, `casez`, 루프, `unique`/`priority`, 래치 예 | `ex1_5` |
| 6 | `1_6_seq.sv` | 1-6 | 비동기/동기 리셋, enable, 2-process, 에지 검출, 리셋 동기화기 | `ex1_6` |
| 7 | `1_7_blocking_nonblocking.sv` | 1-7 | 스케줄링 순서, swap, 시프트 레지스터 비교, TB 경쟁 조건 | `ex1_7` |
| 8 | `1_8_counter_shift.sv` | 1-8 | modulo-N 카운터, SIPO, PISO, self-checking TB(loopback) | `ex1_8` |

## 실행

파일마다 따로 컴파일한다. 파일끼리 보조 모듈 이름이 겹칠 수 있다.

```bash
# Xcelium
xrun -sv 1_3_operators.sv -top ex1_3

# Vivado xsim
xvlog -sv 1_3_operators.sv
xelab ex1_3 -s ex1_3 -debug typical
xsim ex1_3 -R
```

> [!tip] 읽는 방법
> 1. 파일 상단 "핵심 요약"을 먼저 읽는다.
> 2. 코드와 주석을 읽으면서 `// 결과` 주석의 값을 예상해 본다.
> 3. 돌려서 출력과 주석의 값이 같은지 확인한다. 다르면 질문거리다.

> [!warning] 컴파일 미확인
> 작성한 PC에 시뮬레이터가 없어서 컴파일하지 않았다. 돌렸을 때 에러가 나거나 출력이 주석과 다르면 로그를 붙여서 알려 줄 것.
