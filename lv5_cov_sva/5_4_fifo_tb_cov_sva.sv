//==============================================================================
// 파일 : 5_4_fifo_tb_cov_sva.sv
// 주제 : [Lv.5 / 5-4] ★ 졸업 과제 : Lv.4 계층형 테스트벤치에 covergroup 과 SVA 추가
// 실행 : xrun -sv 5_4_fifo_tb_cov_sva.sv -top ex5_4
//        xvlog -sv 5_4_fifo_tb_cov_sva.sv ; xelab ex5_4 -s ex5_4 -debug typical ; xsim ex5_4 -R
//        (버그 주입 실험 : xrun -sv +define+BUG_WR_FULL ... / xvlog -sv -d BUG_WR_FULL ...)
//------------------------------------------------------------------------------
// 핵심 요약
//   - 검증 3 축이 서로 다른 질문에 답한다.
//       scoreboard (참조 모델) : "결과 값이 맞는가"            → 데이터/순서
//       SVA (bind checker)     : "매 사이클 규칙을 지키는가"    → 타이밍/불변식, 실패 위치가 정확
//       covergroup             : "충분히 다양한 상황을 봤는가"  → 검증 완료 판단 기준
//   - 계층형 TB : txn → gen → (mailbox) → driver → DUT → monitor → scoreboard + coverage
//   - coverage-driven 루프 : coverage 가 목표(100%) 에 닿거나 최대 txn 수에 닿을 때까지 생성.
//     모드(채우기/비우기/반반) 를 바꿔 가며 자극 분포를 움직인다.
//   - 경쟁 조건 : driver 는 clocking block 출력(#1 skew), monitor 는 clocking block 입력(#1step)
//   - Lv.4 파일이 없어도 이 파일 하나로 컴파일된다 (DUT 와 TB 전부 포함).
//==============================================================================
`timescale 1ns/1ps


//------------------------------------------------------------------------------
// 1. 전체 구조
//
//      ex5_4 (top)
//      ├── fifo_if u_if  ── clocking drv_cb (output #1) / mon_cb (input #1step)
//      ├── sync_fifo dut
//      │     └── fifo_sva u_sva        ← bind 로 삽입 (내부 포인터까지 관찰)
//      └── fifo_env env (class)
//            ├── fifo_gen        : fifo_txn 랜덤 생성, coverage 를 보고 멈춤
//            ├── fifo_driver     : mailbox(1) 에서 꺼내 1 사이클에 1 개 구동
//            ├── fifo_monitor    : 매 사이클 fifo_obs 를 만들어 아래 둘에 전달
//            ├── fifo_scoreboard : 큐 참조 모델, 사이클 단위 비교
//            └── fifo_coverage   : covergroup (op, level, 전이, cross)
//
//    (나쁜 예) monitor 없이 driver 가 보낸 txn 으로 coverage 를 샘플
//      → "보내려고 한 것" 을 세는 것이지 DUT 가 "실제로 겪은 것" 이 아니다.
//        full 상태 같은 DUT 상태는 monitor 가 핀에서 관찰해야 정확하다.
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 2. DUT : lv2_rtl/2_10_sync_fifo.sv 에서 복사
//    (추가) BUG_WR_FULL 매크로 : full 검사를 빼는 실험용 버그. 원본에는 없다.
//------------------------------------------------------------------------------
// DUT : lv2_rtl/2_10_sync_fifo.sv 에서 복사
module sync_fifo #(
    parameter int WIDTH    = 8,
    parameter int DEPTH    = 8,             // 2 의 거듭제곱, 2 이상
    parameter int AF_LEVEL = DEPTH - 2      // count >= AF_LEVEL 이면 almost full
) (
    input  logic                     iCLK,
    input  logic                     iRST_N,
    input  logic                     iWR_EN,
    input  logic [WIDTH-1:0]         iWR_DATA,
    input  logic                     iRD_EN,
    output logic [WIDTH-1:0]         oRD_DATA,
    output logic                     oRD_VALID,
    output logic                     oFULL,
    output logic                     oEMPTY,
    output logic                     oALMOST_FULL,
    output logic [$clog2(DEPTH):0]   oCOUNT,
    output logic                     oOVERFLOW,
    output logic                     oUNDERFLOW
);
    localparam int               AW    = $clog2(DEPTH);
    localparam int               CW    = AW + 1;
    localparam logic [CW-1:0]    AF_TH = CW'(AF_LEVEL);

    logic [WIDTH-1:0] mem [DEPTH];
    logic [AW:0]      wr_ptr, rd_ptr;       // 여분 MSB 포함
    logic [AW-1:0]    wr_addr, rd_addr;
    logic             wr_ok, rd_ok;

    assign wr_addr = wr_ptr[AW-1:0];
    assign rd_addr = rd_ptr[AW-1:0];

    always_comb begin
        oEMPTY       = (wr_ptr == rd_ptr);
        oFULL        = (wr_ptr[AW] != rd_ptr[AW]) && (wr_addr == rd_addr);
        oCOUNT       = wr_ptr - rd_ptr;
        oALMOST_FULL = (oCOUNT >= AF_TH);
`ifdef BUG_WR_FULL
        wr_ok        = iWR_EN;              // ★ 실험용 버그 : full 검사 누락
`else
        wr_ok        = iWR_EN && !oFULL;
`endif
        rd_ok        = iRD_EN && !oEMPTY;
    end

    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) begin
            wr_ptr <= '0;
            rd_ptr <= '0;
        end else begin
            if (wr_ok) wr_ptr <= wr_ptr + 1'b1;
            if (rd_ok) rd_ptr <= rd_ptr + 1'b1;
        end
    end

    always_ff @(posedge iCLK) begin
        if (wr_ok) mem[wr_addr] <= iWR_DATA;
    end

    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) begin
            oRD_DATA   <= '0;
            oRD_VALID  <= 1'b0;
            oOVERFLOW  <= 1'b0;
            oUNDERFLOW <= 1'b0;
        end else begin
            if (rd_ok) oRD_DATA <= mem[rd_addr];
            oRD_VALID  <= rd_ok;
            oOVERFLOW  <= iWR_EN && oFULL;
            oUNDERFLOW <= iRD_EN && oEMPTY;
        end
    end
endmodule


//------------------------------------------------------------------------------
// 3. SVA checker (5-2 의 fifo_sva 를 확장 : 포인터, local variable, named sequence)
//
//   | 분류          | assertion            | 규칙                                         |
//   |---------------|----------------------|----------------------------------------------|
//   | 불변식        | a_cnt_bound          | count <= DEPTH                               |
//   |               | a_flag_excl          | full 과 empty 동시 1 금지                     |
//   |               | a_empty_def/full_def | empty ⇔ count==0, full ⇔ count==DEPTH        |
//   |               | a_no_x               | 상태 출력에 X 없음                            |
//   | full/empty    | a_full_no_push       | full 에서 write 만 → count 불변               |
//   |               | a_full_wptr          | full 에서 write → wr_ptr 불변                 |
//   |               | a_empty_rptr         | empty 에서 read → rd_ptr 불변                 |
//   | 포인터        | a_wptr_step/hold     | 유효 write 면 +1 (wrap 포함), 아니면 유지     |
//   |               | a_rptr_step/hold     | 유효 read 면 +1, 아니면 유지                  |
//   | count         | a_cnt_inc/dec/hold   | wr_ok/rd_ok 조합에 따른 ±1/유지               |
//   | 읽기 타이밍   | a_rd_valid/novalid   | 유효 read 다음 사이클에만 rd_valid            |
//   |               | a_rd_known           | rd_valid 일 때 rd_data 에 X 없음              |
//   | 에러 펄스     | a_ovf / a_udf        | 다음 사이클 overflow/underflow ⇔ 직전 조건    |
//   | 데이터        | a_passthru           | empty 에 쓴 값을 바로 읽으면 그 값 (local var) |
//
//   wr_ok/rd_ok 를 DUT 내부 신호에서 가져오지 않고 포트에서 "다시 계산" 하는 이유
//     → DUT 의 wr_ok 가 틀리면(BUG_WR_FULL) 그걸 그대로 믿는 checker 도 같이 틀린다.
//       명세(포트) 에서 독립적으로 만든 기대값과 비교해야 버그가 보인다.
//     포인터는 내부 신호를 bind 로 직접 연결했다 (white-box) — 외부 포트로는 안 보이는 정보.
//------------------------------------------------------------------------------
module fifo_sva #(
    parameter int WIDTH = 8,
    parameter int DEPTH = 8
) (
    input  logic                     iCLK,
    input  logic                     iRST_N,
    input  logic                     iWR_EN,
    input  logic [WIDTH-1:0]         iWR_DATA,
    input  logic                     iRD_EN,
    input  logic [WIDTH-1:0]         iRD_DATA,
    input  logic                     iRD_VALID,
    input  logic                     iFULL,
    input  logic                     iEMPTY,
    input  logic [$clog2(DEPTH):0]   iCOUNT,
    input  logic                     iOVERFLOW,
    input  logic                     iUNDERFLOW,
    input  logic [$clog2(DEPTH):0]   iWR_PTR,       // DUT 내부 (white-box)
    input  logic [$clog2(DEPTH):0]   iRD_PTR
);
    localparam int CW = $clog2(DEPTH) + 1;

    int n_fail       = 0;
    int n_c_full     = 0;
    int n_c_empty    = 0;
    int n_c_full_rw  = 0;
    int n_c_wrap     = 0;
    int n_c_passthru = 0;

    logic wr_ok_c;
    logic rd_ok_c;
    assign wr_ok_c = iWR_EN && !iFULL;      // 명세에서 다시 계산
    assign rd_ok_c = iRD_EN && !iEMPTY;

    //--------------------------------------------------------------------------
    // 3-1. 불변식 : 매 사이클 성립해야 하는 boolean
    //--------------------------------------------------------------------------
    a_cnt_bound : assert property (@(posedge iCLK) disable iff (!iRST_N) iCOUNT <= DEPTH)
        else begin n_fail++; $error("[a_cnt_bound] count=%0d", iCOUNT); end
    a_flag_excl : assert property (@(posedge iCLK) disable iff (!iRST_N) !(iFULL && iEMPTY))
        else begin n_fail++; $error("[a_flag_excl]"); end
    a_empty_def : assert property (@(posedge iCLK) disable iff (!iRST_N) iEMPTY == (iCOUNT == 0))
        else begin n_fail++; $error("[a_empty_def] empty=%b count=%0d", iEMPTY, iCOUNT); end
    a_full_def  : assert property (@(posedge iCLK) disable iff (!iRST_N) iFULL == (iCOUNT == DEPTH))
        else begin n_fail++; $error("[a_full_def] full=%b count=%0d", iFULL, iCOUNT); end
    a_no_x      : assert property (@(posedge iCLK) disable iff (!iRST_N)
                      !$isunknown({iFULL, iEMPTY, iCOUNT, iRD_VALID, iOVERFLOW, iUNDERFLOW}))
        else begin n_fail++; $error("[a_no_x]"); end

    //--------------------------------------------------------------------------
    // 3-2. full / empty 에서의 동작 : "꽉 찬 FIFO 에 push 해도 아무것도 안 바뀐다"
    //--------------------------------------------------------------------------
    a_full_no_push : assert property (@(posedge iCLK) disable iff (!iRST_N)
                         (iWR_EN && iFULL && !iRD_EN) |=> $stable(iCOUNT))
        else begin n_fail++; $error("[a_full_no_push] count=%0d", iCOUNT); end
    a_full_wptr    : assert property (@(posedge iCLK) disable iff (!iRST_N)
                         (iWR_EN && iFULL) |=> $stable(iWR_PTR))
        else begin n_fail++; $error("[a_full_wptr] full 인데 wr_ptr 이동"); end
    a_empty_rptr   : assert property (@(posedge iCLK) disable iff (!iRST_N)
                         (iRD_EN && iEMPTY) |=> $stable(iRD_PTR))
        else begin n_fail++; $error("[a_empty_rptr] empty 인데 rd_ptr 이동"); end

    //--------------------------------------------------------------------------
    // 3-3. 포인터 : 정확히 +1 (wrap 포함) 또는 유지
    //   ★ 폭 함정 : iWR_PTR == $past(iWR_PTR) + 1
    //       → 1 은 32 비트 int. 비교식 전체가 32 비트로 확장되어 계산되므로
    //         ptr = 4'b1111 일 때 우변 = 16, 좌변 = 0 → wrap 에서 가짜 실패.
    //     해결 : 1'b1 을 쓰거나, CW'(...) 로 잘라서 비교 (아래는 둘 다 적용).
    //--------------------------------------------------------------------------
    a_wptr_step : assert property (@(posedge iCLK) disable iff (!iRST_N)
                      wr_ok_c |=> (iWR_PTR == CW'($past(iWR_PTR) + 1'b1)))
        else begin n_fail++; $error("[a_wptr_step] wr_ptr=%h", iWR_PTR); end
    a_wptr_hold : assert property (@(posedge iCLK) disable iff (!iRST_N)
                      !wr_ok_c |=> $stable(iWR_PTR))
        else begin n_fail++; $error("[a_wptr_hold] wr_ptr=%h", iWR_PTR); end
    a_rptr_step : assert property (@(posedge iCLK) disable iff (!iRST_N)
                      rd_ok_c |=> (iRD_PTR == CW'($past(iRD_PTR) + 1'b1)))
        else begin n_fail++; $error("[a_rptr_step] rd_ptr=%h", iRD_PTR); end
    a_rptr_hold : assert property (@(posedge iCLK) disable iff (!iRST_N)
                      !rd_ok_c |=> $stable(iRD_PTR))
        else begin n_fail++; $error("[a_rptr_hold] rd_ptr=%h", iRD_PTR); end

    //--------------------------------------------------------------------------
    // 3-4. count 변화
    //--------------------------------------------------------------------------
    a_cnt_inc  : assert property (@(posedge iCLK) disable iff (!iRST_N)
                     (wr_ok_c && !rd_ok_c) |=> (iCOUNT == CW'($past(iCOUNT) + 1'b1)))
        else begin n_fail++; $error("[a_cnt_inc] count=%0d", iCOUNT); end
    a_cnt_dec  : assert property (@(posedge iCLK) disable iff (!iRST_N)
                     (!wr_ok_c && rd_ok_c) |=> (iCOUNT == CW'($past(iCOUNT) - 1'b1)))
        else begin n_fail++; $error("[a_cnt_dec] count=%0d", iCOUNT); end
    a_cnt_hold : assert property (@(posedge iCLK) disable iff (!iRST_N)
                     (wr_ok_c == rd_ok_c) |=> $stable(iCOUNT))
        else begin n_fail++; $error("[a_cnt_hold] count=%0d", iCOUNT); end

    //--------------------------------------------------------------------------
    // 3-5. 읽기 타이밍과 에러 펄스 : 양방향(⇒, ⇐) 을 다 적어야 "정확히 그때만" 이 된다
    //--------------------------------------------------------------------------
    a_rd_valid   : assert property (@(posedge iCLK) disable iff (!iRST_N)  rd_ok_c |=>  iRD_VALID)
        else begin n_fail++; $error("[a_rd_valid]"); end
    a_rd_novalid : assert property (@(posedge iCLK) disable iff (!iRST_N) !rd_ok_c |=> !iRD_VALID)
        else begin n_fail++; $error("[a_rd_novalid]"); end
    a_rd_known   : assert property (@(posedge iCLK) disable iff (!iRST_N)
                       iRD_VALID |-> !$isunknown(iRD_DATA))
        else begin n_fail++; $error("[a_rd_known] rd_data=%h", iRD_DATA); end
    a_ovf        : assert property (@(posedge iCLK) disable iff (!iRST_N)
                       (iWR_EN && iFULL) |=> iOVERFLOW)
        else begin n_fail++; $error("[a_ovf]"); end
    a_no_ovf     : assert property (@(posedge iCLK) disable iff (!iRST_N)
                       !(iWR_EN && iFULL) |=> !iOVERFLOW)
        else begin n_fail++; $error("[a_no_ovf]"); end
    a_udf        : assert property (@(posedge iCLK) disable iff (!iRST_N)
                       (iRD_EN && iEMPTY) |=> iUNDERFLOW)
        else begin n_fail++; $error("[a_udf]"); end
    a_no_udf     : assert property (@(posedge iCLK) disable iff (!iRST_N)
                       !(iRD_EN && iEMPTY) |=> !iUNDERFLOW)
        else begin n_fail++; $error("[a_no_udf]"); end

    //--------------------------------------------------------------------------
    // 3-6. 데이터 : local variable + named sequence
    //   "비어 있는 FIFO 에 v 를 쓰고 다음 사이클에 읽으면, 그 다음 사이클 rd_data == v"
    //     cycle   :  k (empty, wr v)   k+1 (count=1, rd)   k+2
    //     rd_data :                                        v, rd_valid=1
    //   FIFO 전체 순서 검사는 scoreboard 가 한다. assertion 은 "짧고 국소적인" 규칙에 쓴다.
    //   (나쁜 예) assertion 안에서 큐 모델 전체를 흉내 → 느리고 디버그가 어렵다.
    //--------------------------------------------------------------------------
    sequence s_empty_wr_then_rd;
        (iEMPTY && iWR_EN) ##1 iRD_EN;
    endsequence

    property p_passthru;
        logic [WIDTH-1:0] v;
        @(posedge iCLK) disable iff (!iRST_N)
        ((iEMPTY && iWR_EN), v = iWR_DATA) ##1 iRD_EN |=> (iRD_VALID && iRD_DATA == v);
    endproperty

    a_passthru : assert property (p_passthru)
        else begin n_fail++; $error("[a_passthru] rd_data=%h", iRD_DATA); end

    //--------------------------------------------------------------------------
    // 3-7. cover property : 위 assertion 들이 의미 있게 "시험받았다" 는 증거
    //--------------------------------------------------------------------------
    c_full     : cover property (@(posedge iCLK) disable iff (!iRST_N) $rose(iFULL))
                     n_c_full++;
    c_empty    : cover property (@(posedge iCLK) disable iff (!iRST_N) $rose(iEMPTY))
                     n_c_empty++;
    c_full_rw  : cover property (@(posedge iCLK) disable iff (!iRST_N) iFULL && iWR_EN && iRD_EN)
                     n_c_full_rw++;
    c_wrap     : cover property (@(posedge iCLK) disable iff (!iRST_N)
                     wr_ok_c && (iWR_PTR[CW-2:0] == {(CW-1){1'b1}}))     // 마지막 주소에 write
                     n_c_wrap++;
    c_passthru : cover property (@(posedge iCLK) disable iff (!iRST_N) s_empty_wr_then_rd)
                     n_c_passthru++;
endmodule

// bind : 파라미터와 포트 연결식은 sync_fifo 안의 이름으로 해석된다 (WIDTH, DEPTH, wr_ptr ...)
bind sync_fifo fifo_sva #(
    .WIDTH (WIDTH),
    .DEPTH (DEPTH)
) u_sva (
/*  input   */  .iCLK       (iCLK      ),
/*  input   */  .iRST_N     (iRST_N    ),
/*  input   */  .iWR_EN     (iWR_EN    ),
/*  input   */  .iWR_DATA   (iWR_DATA  ),
/*  input   */  .iRD_EN     (iRD_EN    ),
/*  input   */  .iRD_DATA   (oRD_DATA  ),
/*  input   */  .iRD_VALID  (oRD_VALID ),
/*  input   */  .iFULL      (oFULL     ),
/*  input   */  .iEMPTY     (oEMPTY    ),
/*  input   */  .iCOUNT     (oCOUNT    ),
/*  input   */  .iOVERFLOW  (oOVERFLOW ),
/*  input   */  .iUNDERFLOW (oUNDERFLOW),
/*  input   */  .iWR_PTR    (wr_ptr    ),
/*  input   */  .iRD_PTR    (rd_ptr    )
);


//------------------------------------------------------------------------------
// 4. 설정 package 와 interface
//    interface 를 파라미터 없이 만들고 폭은 package 에서 가져온다
//      → class 안에서 "virtual fifo_if" 한 가지 타입만 쓰면 된다
//        (파라미터 interface 는 virtual interface 타입에도 같은 파라미터를 적어야 해서 번거롭다)
//------------------------------------------------------------------------------
package fifo_cfg_pkg;
    localparam int WIDTH = 8;
    localparam int DEPTH = 8;
    localparam int CW    = $clog2(DEPTH) + 1;
endpackage

interface fifo_if (input logic iCLK);
    import fifo_cfg_pkg::*;

    logic             rst_n;
    logic             wr_en;
    logic [WIDTH-1:0] wr_data;
    logic             rd_en;
    logic [WIDTH-1:0] rd_data;
    logic             rd_valid;
    logic             full;
    logic             empty;
    logic             afull;
    logic [CW-1:0]    count;
    logic             ovf;
    logic             udf;

    // driver : posedge 후 1ns 에 구동 → DUT 는 다음 posedge 에 안정된 값을 본다
    clocking drv_cb @(posedge iCLK);
        default input #1step output #1;
        output wr_en, wr_data, rd_en;
        input  full, empty;
    endclocking

    // monitor : posedge 직전(#1step) 값 → DUT 의 NBA 갱신과 race 없음
    clocking mon_cb @(posedge iCLK);
        default input #1step;
        input rst_n, wr_en, wr_data, rd_en, rd_data, rd_valid;
        input full, empty, afull, count, ovf, udf;
    endclocking

    modport DRV (clocking drv_cb, input rst_n);
    modport MON (clocking mon_cb);
endinterface


//------------------------------------------------------------------------------
// 5. 검증 class 모음
//------------------------------------------------------------------------------
package fifo_tb_pkg;
    import fifo_cfg_pkg::*;

    typedef enum bit [1:0] {ST_EMPTY, ST_PART, ST_FULL} fifo_state_e;

    //==========================================================================
    // 5-1. 자극 transaction : 1 개 = 1 사이클의 (wr, rd, data)
    //   wr_pct / rd_pct 는 rand 가 아닌 "손잡이(knob)". generator 가 모드에 따라 바꾼다.
    //   dist 의 가중치에 변수를 쓸 수 있다 → 같은 class 로 분포만 바꿔 재사용.
    //==========================================================================
    class fifo_txn;
        rand bit             wr;
        rand bit             rd;
        rand bit [WIDTH-1:0] data;

        int unsigned wr_pct = 50;
        int unsigned rd_pct = 50;

        constraint c_op {
            wr dist {1'b1 := wr_pct, 1'b0 := (100 - wr_pct)};
            rd dist {1'b1 := rd_pct, 1'b0 := (100 - rd_pct)};
        }
    endclass

    //==========================================================================
    // 5-2. 관찰 값 : monitor 가 매 사이클 핀에서 읽은 값 (logic → X 도 그대로 보존)
    //==========================================================================
    class fifo_obs;
        logic             wr;
        logic             rd;
        logic [WIDTH-1:0] wr_data;
        logic [WIDTH-1:0] rd_data;
        logic             rd_valid;
        logic             full;
        logic             empty;
        logic [CW-1:0]    count;
        logic             ovf;
        logic             udf;
    endclass

    //==========================================================================
    // 5-3. coverage : covergroup 1 개 = coverpoint 8 + cross 1 (총 9 항목 평균)
    //
    //   | 항목         | bin 수 | 의미                                        |
    //   |--------------|--------|---------------------------------------------|
    //   | cp_op        | 4      | idle / rd / wr / both                       |
    //   | cp_count     | 9      | count 0 ~ DEPTH 각각                        |
    //   | cp_level     | 4      | empty / low(1~3) / high(4~7) / full         |
    //   | cp_state     | 3      | enum 자동 bin                               |
    //   | cp_full_tr   | 2      | full 0→1, 1→0 (전이 bin)                    |
    //   | cp_empty_tr  | 2      | empty 0→1, 1→0                              |
    //   | cp_ovf/udf   | 1 + 1  | overflow / underflow 펄스 관찰              |
    //   | x_op_state   | 12     | 4 op × 3 state : "full 에서 동시 rd/wr" 등   |
    //
    //   x_op_state 12 개는 전부 도달 가능하다 (empty 에서 rd = underflow, full 에서 wr = overflow).
    //   도달 불가능한 조합이 있으면 ignore_bins 로 빼야 100% 가 가능하다.
    //   (나쁜 예) 도달 불가 bin 을 그대로 두고 "coverage 98% 에서 안 올라감" 으로 시간 낭비.
    //==========================================================================
    class fifo_coverage;
        bit          wr;
        bit          rd;
        bit          full;
        bit          empty;
        bit          ovf;
        bit          udf;
        int unsigned count;
        fifo_state_e st;

        covergroup cg;
            cp_op : coverpoint {wr, rd} {
                bins idle    = {2'b00};
                bins rd_only = {2'b01};
                bins wr_only = {2'b10};
                bins both    = {2'b11};
            }
            cp_count : coverpoint count {
                bins val[] = {[0:DEPTH]};
            }
            cp_level : coverpoint count {
                bins lv_empty = {0};
                bins lv_low   = {[1:DEPTH/2-1]};
                bins lv_high  = {[DEPTH/2:DEPTH-1]};
                bins lv_full  = {DEPTH};
            }
            cp_state : coverpoint st;
            cp_full_tr : coverpoint full {
                bins rise = (1'b0 => 1'b1);
                bins fall = (1'b1 => 1'b0);
            }
            cp_empty_tr : coverpoint empty {
                bins rise = (1'b0 => 1'b1);
                bins fall = (1'b1 => 1'b0);
            }
            cp_ovf : coverpoint ovf { bins hit = {1'b1}; }
            cp_udf : coverpoint udf { bins hit = {1'b1}; }
            x_op_state : cross cp_op, cp_state;
        endgroup

        function new();
            cg = new();                     // embedded covergroup 은 생성자에서 new
        endfunction

        function void sample(fifo_obs o);
            wr    = o.wr;
            rd    = o.rd;
            full  = o.full;
            empty = o.empty;
            ovf   = o.ovf;
            udf   = o.udf;
            count = o.count;
            if (o.full)       st = ST_FULL;
            else if (o.empty) st = ST_EMPTY;
            else              st = ST_PART;
            cg.sample();
        endfunction

        function real total();
            return cg.get_coverage();
        endfunction

        function void report();
            $display("  cp_op       : %5.1f %%", cg.cp_op.get_coverage());
            $display("  cp_count    : %5.1f %%", cg.cp_count.get_coverage());
            $display("  cp_level    : %5.1f %%", cg.cp_level.get_coverage());
            $display("  cp_state    : %5.1f %%", cg.cp_state.get_coverage());
            $display("  cp_full_tr  : %5.1f %%", cg.cp_full_tr.get_coverage());
            $display("  cp_empty_tr : %5.1f %%", cg.cp_empty_tr.get_coverage());
            $display("  cp_ovf      : %5.1f %%", cg.cp_ovf.get_coverage());
            $display("  cp_udf      : %5.1f %%", cg.cp_udf.get_coverage());
            $display("  x_op_state  : %5.1f %%", cg.x_op_state.get_coverage());
            $display("  TOTAL       : %5.1f %%", cg.get_coverage());
        endfunction
    endclass

    //==========================================================================
    // 5-4. scoreboard : 2_10 의 참조 모델을 class 로 옮긴 것
    //   매 사이클 (1) 직전 예측과 이번 관찰 비교 → (2) 이번 입력으로 다음 예측 갱신
    //   관찰 값은 전부 "에지 직전" 값이므로 count/full/empty 는 모델의 현재 크기와 같아야 한다.
    //==========================================================================
    class fifo_scoreboard;
        logic [WIDTH-1:0] model_q [$];
        logic [WIDTH-1:0] exp_rd_data  = '0;
        bit               exp_rd_valid = 1'b0;
        bit               exp_ovf      = 1'b0;
        bit               exp_udf      = 1'b0;
        int unsigned      n_chk        = 0;
        int unsigned      n_rd         = 0;
        int unsigned      n_err        = 0;

        function void log_err(string what, fifo_obs o);
            n_err++;
            if (n_err <= 10)                // 로그 폭주 방지
                $display("[sb] ERROR %s : rd_valid=%b(exp %b) rd_data=%h(exp %h) ovf=%b udf=%b count=%0d(model %0d)",
                         what, o.rd_valid, exp_rd_valid, o.rd_data, exp_rd_data,
                         o.ovf, o.udf, o.count, model_q.size());
        endfunction

        function void check(fifo_obs o);
            bit m_wr_ok;
            bit m_rd_ok;

            // (1) 비교
            n_chk++;
            if (o.rd_valid !== exp_rd_valid || o.ovf !== exp_ovf || o.udf !== exp_udf)
                log_err("control", o);
            if (exp_rd_valid) begin
                n_rd++;
                if (o.rd_data !== exp_rd_data) log_err("data", o);
            end
            if (o.count !== CW'(model_q.size()) ||
                o.full  !== (model_q.size() == DEPTH) ||
                o.empty !== (model_q.size() == 0))
                log_err("status", o);

            // (2) 예측 갱신 : 2_10 의 정책 그대로 (wr_ok = wr && !full, rd_ok = rd && !empty)
            m_wr_ok      = o.wr && (model_q.size() != DEPTH);
            m_rd_ok      = o.rd && (model_q.size() != 0);
            exp_ovf      = o.wr && !m_wr_ok;
            exp_udf      = o.rd && !m_rd_ok;
            exp_rd_valid = m_rd_ok;
            if (m_rd_ok) exp_rd_data = model_q.pop_front();
            if (m_wr_ok) model_q.push_back(o.wr_data);
        endfunction
    endclass

    //==========================================================================
    // 5-5. driver : mailbox 에서 txn 을 꺼내 1 사이클에 1 개 구동
    //   mailbox 가 비면 idle(wr=rd=0) 을 구동 → 같은 명령이 두 번 들어가는 사고 방지.
    //   (나쁜 예) mbx.get() 으로 막혀 있는 동안 이전 wr_en=1 이 그대로 남아 write 가 중복된다.
    //==========================================================================
    class fifo_driver;
        virtual fifo_if     vif;
        mailbox #(fifo_txn) mbx;
        int unsigned        n_drv = 0;

        function new(virtual fifo_if vif, mailbox #(fifo_txn) mbx);
            this.vif = vif;
            this.mbx = mbx;
        endfunction

        task run();
            fifo_txn t;
            wait (vif.rst_n === 1'b1);
            forever begin
                @(vif.drv_cb);
                if (mbx.try_get(t)) begin
                    vif.drv_cb.wr_en   <= t.wr;
                    vif.drv_cb.rd_en   <= t.rd;
                    vif.drv_cb.wr_data <= t.data;
                    n_drv++;
                end else begin
                    vif.drv_cb.wr_en   <= 1'b0;
                    vif.drv_cb.rd_en   <= 1'b0;
                end
            end
        endtask
    endclass

    //==========================================================================
    // 5-6. monitor : 매 사이클 핀 값을 fifo_obs 로 만들어 scoreboard 와 coverage 에 전달
    //   리셋 중에는 보내지 않는다 (리셋 중 값으로 coverage 가 부풀거나 모델이 틀어짐)
    //==========================================================================
    class fifo_monitor;
        virtual fifo_if vif;
        fifo_scoreboard sb;
        fifo_coverage   cov;
        int unsigned    n_obs = 0;

        function new(virtual fifo_if vif, fifo_scoreboard sb, fifo_coverage cov);
            this.vif = vif;
            this.sb  = sb;
            this.cov = cov;
        endfunction

        task run();
            fifo_obs o;
            forever begin
                @(vif.mon_cb);
                if (vif.mon_cb.rst_n !== 1'b1) continue;
                o          = new();
                o.wr       = vif.mon_cb.wr_en;
                o.rd       = vif.mon_cb.rd_en;
                o.wr_data  = vif.mon_cb.wr_data;
                o.rd_data  = vif.mon_cb.rd_data;
                o.rd_valid = vif.mon_cb.rd_valid;
                o.full     = vif.mon_cb.full;
                o.empty    = vif.mon_cb.empty;
                o.count    = vif.mon_cb.count;
                o.ovf      = vif.mon_cb.ovf;
                o.udf      = vif.mon_cb.udf;
                sb.check(o);
                cov.sample(o);
                n_obs++;
            end
        endtask
    endclass

    //==========================================================================
    // 5-7. generator : coverage-driven 루프
    //
    //   while (coverage < 목표 && txn < 최대) {
    //       SEG 개마다 모드 변경 : 0 채우기(wr 80 / rd 20) → 1 비우기(20 / 80) → 2 반반(50 / 50)
    //       txn 랜덤화 → mailbox → coverage 확인
    //   }
    //   이후 비우기 txn (DEPTH + 2 개, read 만) 은 coverage 와 상관없이 항상 보낸다
    //   → 끝에 scoreboard 모델이 비어 있는지로 "남은 데이터까지 다 맞았다" 를 확인.
    //
    //   한 가지 분포(50/50) 만 쓰면 full 근처에 거의 못 간다 (랜덤 워크가 중앙에 머묾).
    //   → 분포를 움직이는 것이 coverage closure 의 핵심. 실무에서는 hole(빈 bin) 을 보고
    //     어떤 모드를 더 돌릴지 정한다 (여기선 단순 round-robin).
    //
    //   coverage 는 monitor 가 샘플한 뒤에야 오르므로 2~3 txn 늦게 반영된다 (문제 없음).
    //==========================================================================
    class fifo_gen;
        mailbox #(fifo_txn) mbx;
        fifo_coverage       cov;
        int unsigned        max_txn   = 3000;
        int unsigned        seg       = 32;
        real                goal      = 100.0;
        int unsigned        n_sent    = 0;
        int unsigned        n_cov_txn = 0;  // 목표 도달까지 쓴 txn 수
        bit                 goal_met  = 1'b0;

        function new(mailbox #(fifo_txn) mbx, fifo_coverage cov);
            this.mbx = mbx;
            this.cov = cov;
        endfunction

        function void set_mode(fifo_txn t, int unsigned mode);
            case (mode)
                0:       begin t.wr_pct = 80; t.rd_pct = 20; end   // 채우기
                1:       begin t.wr_pct = 20; t.rd_pct = 80; end   // 비우기
                default: begin t.wr_pct = 50; t.rd_pct = 50; end   // 반반
            endcase
        endfunction

        task run();
            fifo_txn     t;
            int unsigned mode;
            mode = 0;
            while (n_sent < max_txn && !goal_met) begin
                if (n_sent % seg == 0) begin
                    mode = (n_sent / seg) % 3;
                    $display("[gen] txn=%0d mode=%0d coverage=%5.1f %%", n_sent, mode, cov.total());
                end
                t = new();
                set_mode(t, mode);
                if (!t.randomize()) $fatal(1, "[gen] randomize 실패");
                mbx.put(t);                 // mailbox(1) : driver 가 꺼낼 때까지 막힘 = 사이클 동기
                n_sent++;
                // 실수 비교는 == 대신 여유를 둔다 (평균 계산의 반올림 오차 대비)
                if (cov.total() >= goal - 0.001) goal_met = 1'b1;
            end
            n_cov_txn = n_sent;
            $display("[gen] 생성 종료 txn=%0d coverage=%5.1f %% goal_met=%0b", n_sent, cov.total(), goal_met);

            // 비우기
            repeat (DEPTH + 2) begin
                t = new();
                t.wr_pct = 0;
                t.rd_pct = 100;
                if (!t.randomize()) $fatal(1, "[gen] randomize 실패 (drain)");
                mbx.put(t);
                n_sent++;
            end
        endtask
    endclass

    //==========================================================================
    // 5-8. environment : 조립과 실행 순서
    //==========================================================================
    class fifo_env;
        virtual fifo_if     vif;
        mailbox #(fifo_txn) g2d;
        fifo_gen            gen;
        fifo_driver         drv;
        fifo_monitor        mon;
        fifo_scoreboard     sb;
        fifo_coverage       cov;

        function new(virtual fifo_if vif);
            this.vif = vif;
            g2d = new(1);                   // 크기 1 : generator 가 driver 보다 앞서가지 않게
            sb  = new();
            cov = new();
            gen = new(g2d, cov);
            drv = new(vif, g2d);
            mon = new(vif, sb, cov);
        endfunction

        task run();
            fork
                drv.run();
                mon.run();
            join_none
            gen.run();
            // driver 가 마지막 txn 까지 구동할 때까지 대기 (class 변수는 폴링으로 확인)
            while (drv.n_drv != gen.n_sent) @(vif.mon_cb);
            // 마지막 read 결과(rd_valid/rd_data) 가 monitor 에 잡힐 때까지 몇 사이클 더
            repeat (4) @(vif.mon_cb);
        endtask
    endclass

endpackage


//------------------------------------------------------------------------------
// 6. top : 클럭/리셋, interface, DUT, env 생성, 최종 리포트
//
//   예상 출력 (txn 수와 cover 횟수는 seed 에 따라 다름)
//     [gen] txn=0 mode=0 coverage=  0.0 %
//     [gen] txn=32 mode=1 coverage= xx.x %
//     ...
//     [gen] 생성 종료 txn=(보통 수백) coverage=100.0 % goal_met=1
//     ---- functional coverage ----   (각 항목 100.0 %)
//     ---- scoreboard ----            errors=0, model 비어 있음
//     ---- SVA ----                   fail=0, cover 각각 1 이상
//     [ex5_4] PASS  ...
//
//   BUG_WR_FULL 로 돌리면 : full 에서 write 가 포인터를 밀어 버린다
//     full && wr (rd 없음) 인 에지 k 에서 wr_ptr 이동 → 다음 에지 k+1 에서
//       a_full_wptr, a_wptr_hold, a_full_no_push, a_cnt_hold 실패 (|=> 이므로 1 사이클 뒤 판정)
//       count = 9 (> DEPTH) 가 되므로 같은 k+1 에서 a_cnt_bound 도 실패 (불변식, 샘플 값 9)
//       (a_flag_excl 은 실패하지 않는다 : full 은 주소 같음, empty 는 포인터 전체 같음 → 동시 1 불가)
//     scoreboard 도 k+1 에서 "status" ERROR (count 9 vs model 8) 를 내지만
//       "무엇이 틀렸다" 만 알 뿐 "어떤 규칙(full 에서 포인터 이동)" 인지는 assertion 이름이 알려 준다.
//       data ERROR 는 덮어쓴 칸을 읽는 몇 사이클 뒤에야 나온다.
//       (= assertion 이 "원인 위치" 를, scoreboard 가 "결과" 를 잡는다)
//------------------------------------------------------------------------------
module ex5_4;
    import fifo_cfg_pkg::*;
    import fifo_tb_pkg::*;

    logic clk = 1'b0;
    always #5 clk = ~clk;

    fifo_if u_if (
    /*  input   */  .iCLK (clk)
    );

    sync_fifo #(
        .WIDTH (WIDTH),
        .DEPTH (DEPTH)
    ) dut (
    /*  input   */  .iCLK         (clk         ),
    /*  input   */  .iRST_N       (u_if.rst_n  ),
    /*  input   */  .iWR_EN       (u_if.wr_en  ),
    /*  input   */  .iWR_DATA     (u_if.wr_data),
    /*  input   */  .iRD_EN       (u_if.rd_en  ),
    /*  output  */  .oRD_DATA     (u_if.rd_data),
    /*  output  */  .oRD_VALID    (u_if.rd_valid),
    /*  output  */  .oFULL        (u_if.full   ),
    /*  output  */  .oEMPTY       (u_if.empty  ),
    /*  output  */  .oALMOST_FULL (u_if.afull  ),
    /*  output  */  .oCOUNT       (u_if.count  ),
    /*  output  */  .oOVERFLOW    (u_if.ovf    ),
    /*  output  */  .oUNDERFLOW   (u_if.udf    )
    );

    fifo_env env;
    int      err_cnt = 0;

    initial begin
        // 시간 0 : 입력을 확정 값으로 (clocking 구동이 시작되기 전 X 방지)
        u_if.rst_n   = 1'b0;
        u_if.wr_en   = 1'b0;
        u_if.rd_en   = 1'b0;
        u_if.wr_data = '0;

        env = new(u_if);

        repeat (3) @(posedge clk);
        @(negedge clk) u_if.rst_n = 1'b1;

        env.run();

        //----------------------------------------------------------------------
        // 리포트
        //----------------------------------------------------------------------
        $display("---- functional coverage (txn %0d 개로 도달) ----", env.gen.n_cov_txn);
        env.cov.report();
        if (!env.gen.goal_met) begin
            err_cnt++;
            $display("[ex5_4] coverage 목표 미달 (max_txn=%0d)", env.gen.max_txn);
        end

        $display("---- scoreboard : cycles=%0d reads=%0d errors=%0d left=%0d ----",
                 env.sb.n_chk, env.sb.n_rd, env.sb.n_err, env.sb.model_q.size());
        if (env.sb.n_err != 0 || env.sb.model_q.size() != 0) err_cnt++;

        $display("---- SVA : fail=%0d / cover full=%0d empty=%0d full_rw=%0d wrap=%0d passthru=%0d ----",
                 dut.u_sva.n_fail, dut.u_sva.n_c_full, dut.u_sva.n_c_empty,
                 dut.u_sva.n_c_full_rw, dut.u_sva.n_c_wrap, dut.u_sva.n_c_passthru);
        if (dut.u_sva.n_fail != 0) err_cnt++;
        // cover 가 0 이면 해당 assertion 들이 공허하게 통과했을 수 있다 → 실패로 본다
        if (dut.u_sva.n_c_full == 0 || dut.u_sva.n_c_empty == 0 || dut.u_sva.n_c_full_rw == 0 ||
            dut.u_sva.n_c_wrap == 0 || dut.u_sva.n_c_passthru == 0) begin
            err_cnt++;
            $display("[ex5_4] SVA cover 중 0 인 항목 있음");
        end

        if (err_cnt == 0)
            $display("[ex5_4] PASS  txns=%0d cycles=%0d coverage=%5.1f %%",
                     env.gen.n_sent, env.sb.n_chk, env.cov.total());
        else
            $display("[ex5_4] FAIL  errors=%0d", err_cnt);
        $finish;
    end

    initial begin
        $dumpfile("ex5_4.vcd");
        $dumpvars(0, ex5_4);
    end

    initial begin
        #1ms;
        $display("[ex5_4] TIMEOUT");
        $finish;
    end

endmodule

//------------------------------------------------------------------------------
// (정리) 졸업 과제 체크리스트
//   [ ] 모든 assertion 에 disable iff 와 짝이 되는 cover 가 있는가
//   [ ] coverage 100% 가 "도달 가능한 bin" 으로만 정의되어 있는가 (ignore/illegal 정리)
//   [ ] coverage 는 monitor(관찰) 기준으로 샘플하는가 (driver 기준 X)
//   [ ] 버그를 일부러 넣었을 때 assertion 과 scoreboard 가 각각 잡는가 (BUG_WR_FULL)
//   [ ] 시드를 바꿔 여러 번 돌려도 PASS 인가 (xrun -svseed random / xsim -sv_seed N)
//   다음 단계 (Lv.6) : 이 구조를 그대로 uvm_sequence_item / uvm_driver / uvm_monitor /
//                      uvm_scoreboard / uvm_subscriber(coverage) 로 옮긴다.
//------------------------------------------------------------------------------
