---
aliases:
  - Lv.4 문법 정리
tags:
  - systemverilog
  - study/level4
---

# Lv.4 클래스 기반 검증 — 문법 정리

[[plan]]의 Lv.4 모듈을 정리했다. 형식은 [[lv1_rtl/00_index|Lv.1]], [[lv2_rtl/00_index|Lv.2]]와 같다. 설명은 코드 주석에 있다.

Lv.3 TB의 역할(자극·모니터·모델·체커)을 class 로 나눈다. 4_8 이 Lv.5·6의 출발점이다.

| 파일 | 주제 | 실행 |
|---|---|---|
| `4_1_class_basics.sv` | [Lv.4 / 4-1] class 기초 — 객체, 핸들, 생성자 | `xrun -sv 4_1_class_basics.sv -top ex4_1` |
| `4_2_inheritance_polymorphism.sv` | [Lv.4 / 4-2] 상속, 다형성, virtual 메서드 | `xrun -sv 4_2_inheritance_polymorphism.sv -top ex4_2` |
| `4_3_randomization.sv` | [Lv.4 / 4-3] 랜덤화와 constraint | `xrun -sv 4_3_randomization.sv -top ex4_3 -svseed 1` |
| `4_4_random_txn_generator.sv` | [Lv.4 / 4-4] ★ 중간 과제 : 랜덤 transaction 생성기 (FIFO 용) | `xrun -sv 4_4_random_txn_generator.sv -top ex4_4 -svseed 1` |
| `4_5_process_comm.sv` | [Lv.4 / 4-5] 프로세스와 통신 — fork-join, mailbox, semaphore, event | `xrun -sv 4_5_process_comm.sv -top ex4_5` |
| `4_6_virtual_interface.sv` | [Lv.4 / 4-6] virtual interface — 클래스에서 DUT 신호를 만지는 방법 | `xrun -sv 4_6_virtual_interface.sv -top ex4_6` |
| `4_7_layered_tb.sv` | [Lv.4 / 4-7] 계층형 테스트벤치 — transaction, generator, driver, monitor, | `xrun -sv 4_7_layered_tb.sv -top ex4_7` |
| `4_8_layered_tb_fifo.sv` | [Lv.4 / 4-8] ★ 졸업 과제 : sync_fifo 용 class 기반 계층형 테스트벤치 | `xrun -sv 4_8_layered_tb_fifo.sv -top ex4_8 +TEST=fifo_test_random` |

> [!warning] 컴파일 미확인
> 작성한 PC에 시뮬레이터가 없어 읽기 검증만 했다. 에러가 나거나 출력이 주석과 다르면 로그를 붙여서 알려 줄 것.
