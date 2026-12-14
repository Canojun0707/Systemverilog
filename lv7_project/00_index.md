---
aliases:
  - Lv.7 문법 정리
tags:
  - systemverilog
  - study/level7
---

# Lv.7 종합 프로젝트 (UART) — 문법 정리

[[plan]]의 Lv.7 모듈을 정리했다. 형식은 [[lv1_rtl/00_index|Lv.1]], [[lv2_rtl/00_index|Lv.2]]와 같다. 설명은 코드 주석에 있다.

스펙 → 검증 계획 → RTL → UVM 환경 → 커버리지·디버깅 → 리뷰 순서. 선택 주제(DPI, CDC, formal)는 7_6.

| 파일 | 주제 | 실행 |
|---|---|---|
| [[7_1_uart_spec]] | 7-1 UART IP 스펙 (uart_top) | – |
| [[7_1_uart_verif_plan]] | 7-1 UART 검증 계획 | – |
| `7_2_uart_rtl.sv` | [Lv.7 / 7-2] ★ RTL 설계 : 소형 UART IP (8N1, 16x 오버샘플링, loopback) | `xrun -sv 7_2_uart_rtl.sv -top ex7_2` |
| `7_3_uart_uvm_env.sv` | [Lv.7 / 7-3] 검증 환경 구축 : uart_top 용 UVM 환경 (agent 2 개 + scoreboard + coverage + SVA) | `xrun -sv -uvm 7_3_uart_uvm_env.sv -top tb_top +UVM_TESTNAME=uart_random_test -svseed random` |
| [[7_4_coverage_debug]] | 7-4 커버리지 클로저와 디버깅 | – |
| [[7_5_review_checklist]] | 7-5 ★ 코드 리뷰와 회고 | – |
| `7_6_dpi_model.c` |  | – |
| `7_6_optional_dpi_cdc_formal.sv` | [Lv.7 / 선택] DPI-C, CDC 구조 4 종(2-flop / pulse / handshake / async FIFO), formal 개요 | `xrun -sv 7_6_optional_dpi_cdc_formal.sv 7_6_dpi_model.c -top ex7_6` |

> [!warning] 컴파일 미확인
> 작성한 PC에 시뮬레이터가 없어 읽기 검증만 했다. 에러가 나거나 출력이 주석과 다르면 로그를 붙여서 알려 줄 것.
