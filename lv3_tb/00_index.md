---
aliases:
  - Lv.3 문법 정리
tags:
  - systemverilog
  - study/level3
---

# Lv.3 테스트벤치 기초 — 문법 정리

[[plan]]의 Lv.3 모듈을 정리했다. 형식은 [[lv1_rtl/00_index|Lv.1]], [[lv2_rtl/00_index|Lv.2]]와 같다. 설명은 코드 주석에 있다.

Lv.2 의 `sync_fifo`(2_10) 를 DUT 로 복사해 쓴다. 클래스 없이 module·task·interface 만으로 TB를 만든다.

| 파일 | 주제 | 실행 |
|---|---|---|
| `3_1_tb_structure.sv` | [Lv.3 / 3-1] 테스트벤치 구조 — 한 모듈 안에서 역할(층) 나누기 | `xrun -sv 3_1_tb_structure.sv -top ex3_1 +TEST=all +SEED=1` |
| `3_2_task_stimulus.sv` | [Lv.3 / 3-2] task / function 으로 자극 만들기 | `xrun -sv 3_2_task_stimulus.sv -top ex3_2 +SEED=1` |
| `3_3_dyn_queue_assoc.sv` | [Lv.3 / 3-3] 동적 배열, queue, 연관 배열 + 배열 메서드 + streaming operator | `xrun -sv 3_3_dyn_queue_assoc.sv -top ex3_3` |
| `3_4_self_checking.sv` | [Lv.3 / 3-4] ★ self-checking : 기준 모델과 자동 비교 | `xrun -sv 3_4_self_checking.sv -top ex3_4` |
| `3_5_event_scheduling.sv` | [Lv.3 / 3-5] 시뮬레이션 시간과 이벤트 스케줄링 | `xrun -sv 3_5_event_scheduling.sv -top ex3_5` |
| `3_6_clocking_program.sv` | [Lv.3 / 3-6] clocking block 과 program, 경쟁 조건(race) 피하기 | `xrun -sv 3_6_clocking_program.sv -top ex3_6` |
| `3_7_bfm.sv` | [Lv.3 / 3-7] BFM (bus-functional model) | `xrun -sv 3_7_bfm.sv -top ex3_7` |
| `3_8_file_io_systasks.sv` | [Lv.3 / 3-8] 파일 입출력과 시스템 태스크 | `xrun -sv 3_8_file_io_systasks.sv -top ex3_8 +SEED=7 +TEST=smoke +VERBOSE` |
| `3_9_fifo_tb_graduation.sv` | [Lv.3 / 3-9] ★ 졸업 과제 : FIFO용 self-checking 테스트벤치 (클래스 없이) | `xrun -sv 3_9_fifo_tb_graduation.sv -top ex3_9 +TEST=all` |
| [[3_9_fifo_verif_plan]] | 3-9 FIFO 검증 계획 (verification plan) | – |

> [!warning] 컴파일 미확인
> 작성한 PC에 시뮬레이터가 없어 읽기 검증만 했다. 에러가 나거나 출력이 주석과 다르면 로그를 붙여서 알려 줄 것.
