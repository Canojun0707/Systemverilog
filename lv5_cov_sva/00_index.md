---
aliases:
  - Lv.5 문법 정리
tags:
  - systemverilog
  - study/level5
---

# Lv.5 커버리지와 assertion — 문법 정리

[[plan]]의 Lv.5 모듈을 정리했다. 형식은 [[lv1_rtl/00_index|Lv.1]], [[lv2_rtl/00_index|Lv.2]]와 같다. 설명은 코드 주석에 있다.

covergroup 과 SVA 를 다룬다. 5_4 는 4_8 구조에 커버리지와 assertion 을 붙인 버전이다.

| 파일 | 주제 | 실행 |
|---|---|---|
| `5_1_covergroup.sv` | [Lv.5 / 5-1] functional coverage : covergroup, bin, cross | `xrun -sv 5_1_covergroup.sv -top ex5_1` |
| `5_2_sva_basic.sv` | [Lv.5 / 5-2] SVA 1 : immediate assertion 과 기본 concurrent assertion | `xrun -sv 5_2_sva_basic.sv -top ex5_2` |
| `5_3_sva_sequence_property.sv` | [Lv.5 / 5-3] SVA 2 : sequence 와 property | `xrun -sv 5_3_sva_sequence_property.sv -top ex5_3` |
| `5_4_fifo_tb_cov_sva.sv` | [Lv.5 / 5-4] ★ 졸업 과제 : Lv.4 계층형 테스트벤치에 covergroup 과 SVA 추가 | `xrun -sv 5_4_fifo_tb_cov_sva.sv -top ex5_4` |

> [!warning] 컴파일 미확인
> 작성한 PC에 시뮬레이터가 없어 읽기 검증만 했다. 에러가 나거나 출력이 주석과 다르면 로그를 붙여서 알려 줄 것.
