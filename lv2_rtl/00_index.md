---
aliases:
  - Lv.2 문법 정리
tags:
  - systemverilog
  - study/level2
---

# Lv.2 RTL 실전 — 문법 정리

[[plan]]의 Lv.2 모듈(2-1 ~ 2-10)을 문법별 `.sv` 파일로 정리했다. 형식은 [[lv1_rtl/00_index|Lv.1]]과 같다. 설명은 코드 주석에 있고, 파일마다 맨 아래에 예제 TB `ex2_N`이 있다.

| 순서 | 파일 | 커리큘럼 | 내용 | 주요 모듈 |
|---|---|---|---|---|
| 1 | `2_1_typedef_enum_struct_package.sv` | 2-1 | typedef, enum 메서드와 캐스팅 함정, packed/unpacked struct, packed union, package와 import | `bus_pkg`, `cmd_decoder`, `cmd_pipe` |
| 2 | `2_2_arrays.sv` | 2-2 | packed 다차원, unpacked, 배열 리터럴, `foreach`, `$size` 계열, 1W2R 레지스터 파일 | `byte_lane`, `regfile_1w2r` |
| 3 | `2_3_function_task.sv` | 2-3 | function(automatic/static, ref, default 인자, constant function), always_comb 안의 함수, TB용 버스 task, fork 안의 automatic task | `util_pkg`, `bit_utils`, `reg_bank` |
| 4 | `2_4_fsm.sv` | 2-4 | Moore/Mealy 1011 검출기, 2-process/3-process, 인코딩 비교, safe FSM | `seq1011_moore`, `seq1011_mealy`, `seq1011_mealy_reg` |
| 5 | `2_5_fsm_project.sv` | 2-5 ★ | 신호등 제어기: 명세 → 제어부/데이터패스 분리 → 시나리오 TB | `tl_pkg`, `tl_timer`, `tl_ctrl`, `tl_top` |
| 6 | `2_6_param_generate.sv` | 2-6 | parameter, type parameter, generate for/if/case, 계층 이름, 파라미터 범위 검사 | `rca`, `add_top`, `dff_t`, `sync_nff` |
| 7 | `2_7_interface_modport.sv` | 2-7 | interface, modport, interface 안의 task/function, 합성 시 주의점 | `simple_bus_if`, `bus_producer`, `bus_consumer` |
| 8 | `2_8_pipeline_valid_ready.sv` | 2-8 | valid/ready 규칙, backpressure 없는/있는 파이프라인, skid buffer, 랜덤 ready TB | `pipe_nobp`, `pipe_stage`, `skid_buffer`, `pipe2` |
| 9 | `2_9_synth_pitfalls.sv` | 2-9 | 합성 함정 모음(좋은 예/나쁜 예 짝), x-optimism, 폭·부호 함정 시뮬 데모 | `xopt_demo`, `width_demo`, `sign_demo`, `rst_sync` |
| 10 | `2_10_sync_fifo.sv` | 2-10 ★ | 동기 FIFO(포인터 MSB 방식, count, almost_full, overflow/underflow), 참조 큐 TB | `sync_fifo` |

## 실행

파일마다 따로 컴파일한다.

```bash
xrun -sv 2_8_pipeline_valid_ready.sv -top ex2_8
```

> [!tip] 추천 순서
> 1 → 2 → 3 → 4 → 5 → 6 → 7 → 9 → 8 → 10.
> 8(valid/ready)이 가장 어렵다. 9의 함정 모음을 먼저 보고 8로 가면 편하다. 10(FIFO)은 앞 내용을 모두 쓰는 정리 문제다.

> [!warning] 컴파일 미확인 — 돌릴 때 먼저 볼 곳
> 작성한 PC에 시뮬레이터가 없어 읽기 검증만 했다. 툴에 따라 지원이 갈릴 수 있는 곳:
> - `2_2`: unpacked 배열 `==` 비교, 슬라이스 `ua[1:2]`
> - `2_3`: parameter 기본값에서 package 함수 호출, always_comb 안 void 함수의 output 인자
> - `2_6`, `2_9`: generate 블록 안의 elaboration `$error` (옛 xsim)
> - `2_7`: modport `import` 가 function/task 선언보다 앞에 있음
> - `2_8`, `2_10`: `$dumpvars` 가 queue 를 덤프하지 못한다는 경고 (무해)
>
> 에러가 나면 로그를 붙여서 알려 줄 것.
