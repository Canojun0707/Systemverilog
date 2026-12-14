---
aliases:
  - Lv.6 문법 정리
tags:
  - systemverilog
  - study/level6
---

# Lv.6 UVM 입문 — 문법 정리

[[plan]]의 Lv.6 모듈을 정리했다. 형식은 [[lv1_rtl/00_index|Lv.1]], [[lv2_rtl/00_index|Lv.2]]와 같다. 설명은 코드 주석에 있다.

실행에 UVM 라이브러리가 필요하다: `xrun -sv -uvm <file> +UVM_TESTNAME=<test>` / xsim 은 `-L uvm`. UVM 1.2 와 IEEE 1800.2-2020 양쪽에서 돌도록 썼다. [[6_1_uvm_overview]] 부터 읽는다.

| 파일 | 주제 | 실행 |
|---|---|---|
| `6_1_uvm_hello.sv` | [Lv.6 / 6-1] UVM Hello World — uvm_test, `uvm_info, run_test, objection | `xrun -uvm 6_1_uvm_hello.sv -top tb_top +UVM_TESTNAME=hello_test` |
| [[6_1_uvm_overview]] | 6-1 UVM 개요와 테스트벤치 아키텍처 | – |
| `6_2_component_object_phasing.sv` | [Lv.6 / 6-2] uvm_object 와 uvm_component, utils/field 매크로, phasing, objection, verbosity | `xrun -uvm 6_2_component_object_phasing.sv -top tb_top +UVM_TESTNAME=phase_test` |
| `6_3_seq_item_sequence.sv` | [Lv.6 / 6-3] transaction(sequence item)과 sequence | `xrun -uvm 6_3_seq_item_sequence.sv -top tb_top +UVM_TESTNAME=seq_demo_test` |
| `6_4_driver_monitor_agent.sv` | [Lv.6 / 6-4] driver, monitor, agent | `xrun -uvm 6_4_driver_monitor_agent.sv -top tb_top +UVM_TESTNAME=vr_test` |
| `6_5_single_agent_dut.sv` | [Lv.6 / 6-5] ★ 중간 과제 : agent 하나로 DUT 구동 (sync_fifo) | `xrun -uvm 6_5_single_agent_dut.sv -top tb_top +UVM_TESTNAME=fifo_basic_test` |
| `6_6_config_factory.sv` | [Lv.6 / 6-6] configuration 과 factory — uvm_config_db, config object, override | `xrun -uvm 6_6_config_factory.sv -top tb_top +UVM_TESTNAME=fifo_base_test` |
| `6_7_tlm.sv` | [Lv.6 / 6-7] TLM 통신 — analysis port/export/imp, imp_decl, analysis fifo, put/get | `xrun -uvm 6_7_tlm.sv -top tb_top +UVM_TESTNAME=tlm_test` |
| `6_8_scoreboard_coverage.sv` | [Lv.6 / 6-8] scoreboard 와 coverage (predictor, in-order/out-of-order 비교, subscriber) | `xrun -uvm 6_8_scoreboard_coverage.sv -top tb_top +UVM_TESTNAME=sb_inorder_test` |
| [[6_9_regression]] | 6-9 테스트 구성과 회귀(regression) 실행 | – |
| `6_9_tests_regression.sv` | [Lv.6 / 6-9] 테스트 구성과 회귀(regression) 실행 | `xrun -uvm 6_9_tests_regression.sv -top tb_top +UVM_TESTNAME=fifo_smoke_test -svseed random` |
| `6_10_fifo_uvm_env.sv` | [Lv.6 / 6-10] ★ 졸업 과제 : sync_fifo 검증 환경을 UVM 으로 이식 | `xrun -sv -uvm 6_10_fifo_uvm_env.sv -top tb_top +UVM_TESTNAME=fifo_random_test` |
| `6_11_ral.sv` | [Lv.6 / 보충] UVM 레지스터 모델(RAL) — uvm_reg, uvm_reg_block, adapter, predictor, frontdoor/backdoor | `xrun -uvm -access +rw 6_11_ral.sv -top tb_top +UVM_TESTNAME=ral_test` |
| `6_12_vseq_arb_event_cb.sv` | [Lv.6 / 보충] virtual sequence, 중재(arbitration)·lock/grab, uvm_event, uvm_callback | `xrun -uvm 6_12_vseq_arb_event_cb.sv -top tb_top +UVM_TESTNAME=vs_test` |

> [!warning] 컴파일 미확인
> 작성한 PC에 시뮬레이터가 없어 읽기 검증만 했다. 에러가 나거나 출력이 주석과 다르면 로그를 붙여서 알려 줄 것.
