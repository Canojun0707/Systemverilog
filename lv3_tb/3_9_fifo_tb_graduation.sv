//==============================================================================
// 파일 : 3_9_fifo_tb_graduation.sv
// 주제 : [Lv.3 / 3-9] ★ 졸업 과제 : FIFO용 self-checking 테스트벤치 (클래스 없이)
// 실행 : xrun -sv 3_9_fifo_tb_graduation.sv -top ex3_9 +TEST=all
//        (xsim) xvlog -sv 3_9_fifo_tb_graduation.sv ; xelab ex3_9 -s ex3_9 ; xsim ex3_9 -R --testplusarg TEST=all
//        옵션 : +TEST=<이름> +SEED=<정수> +N=<랜덤 사이클 수> +DUMP
//        버그 주입 : xrun ... -define INJECT_BUG_OVF   /  xvlog ... -d INJECT_BUG_HOLD
//------------------------------------------------------------------------------
// 핵심 요약
//   - Lv.3 에서 배운 것을 전부 한 TB 에 모은다 : interface + clocking block(3-6),
//     BFM task(3-7), queue 참조 모델(3-3/3-4), 시스템 태스크·plusargs(3-8).
//   - 구조 : 테스트 → BFM → drv_cb → DUT → mon_cb → 모니터 → 참조 모델 → 스코어보드
//                                                           → 커버리지 카운터 → 최종 리포트
//   - 자극과 검사를 완전히 분리한다. 테스트는 "무엇을 넣을지" 만 정하고,
//     맞는지 판단은 모니터/스코어보드가 매 사이클 자동으로 한다.
//   - +TEST= 로 directed/random 테스트를 고른다. 기본은 all (전부 순서대로).
//   - covergroup 없이 카운터로 기능 커버리지를 잰다. 에러 0 + 커버리지 100% 여야 진짜 PASS.
//   - 리포트는 final 블록에서 찍는다 → $finish 가 어디서 불려도(TIMEOUT 포함) 항상 나온다.
//==============================================================================
`timescale 1ns/1ps


//------------------------------------------------------------------------------
// 1. 검증 계획 (verification plan) — feature → test → check
//    "무엇을 확인해야 끝났다고 말할 수 있나" 를 코드보다 먼저 쓴다.
//    (같은 표를 3_9_fifo_verif_plan.md 에 노트로 정리했다)
//
//  | ID  | 기능 (feature)                         | 테스트                  | 체크 방법                             | 커버리지 카운터         |
//  |-----|----------------------------------------|-------------------------|---------------------------------------|-------------------------|
//  | F1  | 리셋 후 empty=1, count=0, 출력 0       | 모든 테스트, reset_mid  | SB 매 사이클 비교, expect_state       | -                       |
//  | F2  | 쓴 순서대로 읽힘 (FIFO 순서)           | smoke, random           | SB : rd_data vs model pop             | CV_WR_OK, CV_RD_OK      |
//  | F3  | full / count=DEPTH                     | fill_drain, afull       | SB : full == (size==DEPTH)            | CV_FULL_ENTER, bin[8]   |
//  | F4  | full 에서 write 무시 + oOVERFLOW 1clk  | fill_drain, full_simul  | SB : ovf, 데이터 미손상               | CV_OVF                  |
//  | F5  | empty 에서 read 무시 + oUNDERFLOW 1clk | fill_drain, empty_simul | SB : udf, rd_valid=0                  | CV_UDF                  |
//  | F6  | 중간 상태 동시 read+write              | wrap, random            | SB : count 유지, 데이터 순서          | CV_SIMUL_MID            |
//  | F7  | full 에서 동시 rd/wr → read 만         | full_simul              | SB : count D→D-1, ovf=1               | CV_SIMUL_FULL           |
//  | F8  | empty 에서 동시 rd/wr → write 만       | empty_simul             | SB : count 0→1, udf=1                 | CV_SIMUL_EMPTY          |
//  | F9  | almost_full 임계 (count >= AF_LEVEL)   | afull                   | SB : afull, expect_state              | CV_AFULL_ENTER/EXIT     |
//  | F10 | 포인터 wrap-around                     | wrap, random            | SB : wrap 후에도 데이터 일치          | CV_WR_WRAP (>=2)        |
//  | F11 | read 없을 때 rd_data 유지              | 모든 테스트 (idle 구간) | SB : rd_data 를 매 사이클 비교        | -                       |
//  | F12 | 동작 중 리셋 → 내용 버림, 정상 재개    | reset_mid               | SB : 모델 flush, 리셋 후 재비교       | CV_RST_NONEMPTY         |
//  | F13 | 모든 count 값 (0 ~ DEPTH) 경험         | fill_drain, random      | -                                     | cnt_bin[0..8]           |
//
//    빠진 것 (다음 레벨) : DEPTH/WIDTH 파라미터 스윕, X 주입, SVA(Lv.5), covergroup(Lv.4~5)
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 2. TB 구조
//
//   +------------------------------- ex3_9 ---------------------------------+
//   |  main(+TEST=) → run_test → t_xxx → bfm_xxx ──drv_cb──┐                |
//   |                                                       ▼                |
//   |                                   fifo_if u_if ──── sync_fifo dut     |
//   |                                                       │                |
//   |  always @(mon_cb) 모니터 ◀──────mon_cb────────────────┘                |
//   |     ├─ sb_check()     : 에지 직전 DUT 출력 vs 모델 현재 상태           |
//   |     ├─ cov_sample()   : 이벤트 카운터                                  |
//   |     └─ model_update() : 이번 사이클 입력으로 모델(queue) 한 걸음 진행 |
//   |  final → report()     : scoreboard/coverage 표 + PASS/FAIL            |
//   +-----------------------------------------------------------------------+
//
//   나쁜 예 : 테스트 task 안에서 "write 했으니 count 가 3 이겠지" 하고 직접 비교만 하는 TB
//     → 테스트를 추가할 때마다 기대값을 손으로 계산해야 하고, 랜덤 테스트는 검사할 방법이 없다.
//     → 참조 모델이 매 사이클 판단하게 하면 자극이 무엇이든 자동으로 검사된다.
//     (이 파일의 expect_state 는 "계획한 상태에 도달했는지" 를 보는 보조 체크일 뿐)
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 3. 패키지 : TB 전역 파라미터, 스냅샷 타입, 커버리지 항목
//------------------------------------------------------------------------------
package fifo_tb_pkg;
    localparam int WIDTH    = 8;
    localparam int DEPTH    = 8;                // 2 의 거듭제곱
    localparam int AF_LEVEL = DEPTH - 2;        // 6
    localparam int CW       = $clog2(DEPTH) + 1;    // count 폭 4

    typedef logic [WIDTH-1:0] data_t;
    typedef logic [CW-1:0]    cnt_t;

    // 모니터가 매 에지 잡아 오는 한 사이클의 "사진"
    typedef struct {
        logic  rst_n;
        logic  wr_en;
        data_t wr_data;
        logic  rd_en;
        data_t rd_data;
        logic  rd_valid;
        logic  full;
        logic  empty;
        logic  afull;
        cnt_t  count;
        logic  ovf;
        logic  udf;
    } fifo_snap_t;

    // 커버리지 항목 : enum 이라 name() 으로 리포트에 이름을 바로 찍을 수 있다
    typedef enum int {
        CV_WR_OK,           // write 수락
        CV_RD_OK,           // read 수락
        CV_FULL_ENTER,      // not full → full
        CV_EMPTY_ENTER,     // not empty → empty
        CV_AFULL_ENTER,     // afull 0 → 1
        CV_AFULL_EXIT,      // afull 1 → 0
        CV_OVF,             // full 에서 write 시도
        CV_UDF,             // empty 에서 read 시도
        CV_SIMUL_MID,       // 중간 상태 동시 rd/wr
        CV_SIMUL_FULL,      // full 에서 동시 rd/wr
        CV_SIMUL_EMPTY,     // empty 에서 동시 rd/wr
        CV_WR_WRAP,         // 쓰기 주소 DEPTH-1 → 0
        CV_RST_NONEMPTY,    // 데이터가 남은 상태에서 리셋
        CV_NUM              // 항목 개수 (배열 크기용, 항목 아님)
    } cov_e;

    function automatic int cov_goal(input cov_e c);
        case (c)
            CV_FULL_ENTER, CV_EMPTY_ENTER, CV_WR_WRAP : return 2;   // 한 번은 우연일 수 있다
            default                                   : return 1;
        endcase
    endfunction
endpackage


//------------------------------------------------------------------------------
// 4. DUT : lv2_rtl/2_10_sync_fifo.sv 에서 복사
//    (설명 주석은 원본 참고. 버그 주입용 `ifdef 두 곳만 추가했다)
//      INJECT_BUG_OVF  : full 이어도 write 를 받아 버림 → count 9, 데이터 덮어쓰기
//      INJECT_BUG_HOLD : read 가 없어도 oRD_DATA 가 매 사이클 바뀜
//    "TB 가 버그를 잡는가" 를 확인하는 것도 TB 검증의 일부다 (mutation test).
//------------------------------------------------------------------------------
module sync_fifo #(
    parameter int WIDTH    = 8,
    parameter int DEPTH    = 8,
    parameter int AF_LEVEL = DEPTH - 2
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
    logic [AW:0]      wr_ptr, rd_ptr;
    logic [AW-1:0]    wr_addr, rd_addr;
    logic             wr_ok, rd_ok;

    assign wr_addr = wr_ptr[AW-1:0];
    assign rd_addr = rd_ptr[AW-1:0];

    always_comb begin
        oEMPTY       = (wr_ptr == rd_ptr);
        oFULL        = (wr_ptr[AW] != rd_ptr[AW]) && (wr_addr == rd_addr);
        oCOUNT       = wr_ptr - rd_ptr;
        oALMOST_FULL = (oCOUNT >= AF_TH);
`ifdef INJECT_BUG_OVF
        wr_ok        = iWR_EN;              // [버그] full 검사 빠짐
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
`ifdef INJECT_BUG_HOLD
            oRD_DATA   <= mem[rd_addr];     // [버그] rd_ok 조건 빠짐
`else
            if (rd_ok) oRD_DATA <= mem[rd_addr];
`endif
            oRD_VALID  <= rd_ok;
            oOVERFLOW  <= iWR_EN && oFULL;
            oUNDERFLOW <= iRD_EN && oEMPTY;
        end
    end
endmodule


//------------------------------------------------------------------------------
// 5. interface + clocking block
//
//    drv_cb : 자극용. output skew #1 → 에지 1ns 뒤에 바꾼다 (DUT hold 걱정 없음).
//             input count/full/empty/afull 은 directed 체크(expect_state)용.
//    mon_cb : 관찰용. input skew #1step → 에지 "직전" 값 = DUT 가 그 에지에서 본 값.
//
//      clk          : __/‾‾‾‾\____/‾‾‾‾\____/‾‾‾‾\____
//      edge         :   T0          T1          T2
//      drv_cb 출력  :    +1ns wr_en=1    +1ns wr_en=0
//      DUT          :               wr 수락(T1)
//      mon_cb @T1   :  wr_en=1, count=n (T1 직전)  → SB 비교 후 모델 size n → n+1
//      mon_cb @T2   :  count=n+1 이어야 함        → SB 비교
//
//    왜 clocking block 인가 (3-6 복습)
//      나쁜 예 : @(posedge clk) wr_en = 1;      ← DUT always_ff 와 같은 active region
//               → DUT 가 옛 값을 볼지 새 값을 볼지 스케줄러 순서에 달림 (race)
//      clocking block 은 "언제 샘플/언제 구동" 을 선언으로 못박아 순서 문제를 없앤다.
//
//    포트 이름 규칙 : interface 포트는 RTL 규칙대로 iCLK. 내부 신호는 lower snake_case.
//    rst_n/wr_en/wr_data/rd_en 은 선언 초기화 (시간 0 의 값). DUT 출력 쪽 신호는
//    포트로 연속 구동되므로 초기화하면 안 된다 (다중 구동 에러).
//------------------------------------------------------------------------------
interface fifo_if #(
    parameter int WIDTH = 8,
    parameter int DEPTH = 8
) (
    input logic iCLK
);
    localparam int CW = $clog2(DEPTH) + 1;

    logic             rst_n   = 1'b0;   // 시간 0 부터 리셋 상태
    logic             wr_en   = 1'b0;
    logic [WIDTH-1:0] wr_data = '0;
    logic             rd_en   = 1'b0;
    logic [WIDTH-1:0] rd_data;
    logic             rd_valid;
    logic             full;
    logic             empty;
    logic             afull;
    logic [CW-1:0]    count;
    logic             ovf;
    logic             udf;

    clocking drv_cb @(posedge iCLK);
        default input #1step output #1;
        output rst_n, wr_en, wr_data, rd_en;
        input  count, full, empty, afull;
    endclocking

    clocking mon_cb @(posedge iCLK);
        default input #1step;
        input  rst_n, wr_en, wr_data, rd_en;
        input  rd_data, rd_valid, full, empty, afull, count, ovf, udf;
    endclocking

    // 이 파일은 ex3_9 안에서 u_if 를 직접 쓰므로 modport 를 쓰지 않는다.
    // TB 를 여러 모듈로 쪼개 포트로 넘길 때 fifo_if.tb_mp 로 선언한다.
    modport tb_mp (input iCLK, clocking drv_cb, clocking mon_cb);
endinterface


//------------------------------------------------------------------------------
// 6. 테스트벤치 top
//------------------------------------------------------------------------------
module ex3_9;
    import fifo_tb_pkg::*;

    localparam int CLK_PERIOD    = 10;
    localparam int MAX_ERR_PRINT = 10;  // 에러 로그 폭주 방지
    localparam int N_CV          = CV_NUM;  // 배열 크기는 int 상수로 (enum 그대로 써도 되지만 툴 호환용)

    //==========================================================================
    // 6-1. 선언 (static 블록 안에서 초기화 선언을 하지 않도록 전부 모듈 레벨)
    //==========================================================================
    logic       clk = 1'b0;

    string      test_name;
    int         seed;
    int         n_rand;
    bit         test_done = 1'b0;
    bit         timed_out = 1'b0;
    bit         bad_test  = 1'b0;

    // 참조 모델 상태
    data_t      model_q [$];            // FIFO 내용
    data_t      exp_rd_data;            // 지금 oRD_DATA 가 가져야 할 값
    logic       exp_rd_valid;
    logic       exp_ovf;
    logic       exp_udf;
    int         wr_addr_m;              // 모델 쪽 쓰기 주소 (wrap 커버리지용)
    bit         in_reset = 1'b1;

    // 스코어보드 통계
    int         err_cnt;                // 불일치 사이클 수
    int         n_cycle;                // 비교한 사이클 수
    int         n_data;                 // rd_valid=1 데이터 비교 수
    int         n_wr_acc;               // 수락된 write
    int         n_rd_acc;               // 수락된 read
    int         n_flushed;              // 리셋으로 버려진 데이터
    int         dir_chk;                // expect_state 횟수
    int         dir_err;

    // 커버리지 카운터
    int         cov_hit [N_CV];
    int         cnt_bin [DEPTH+1];      // count 값 0..DEPTH 각각 몇 사이클
    logic       prev_full, prev_empty, prev_afull;

    fifo_snap_t s;

    //==========================================================================
    // 6-2. interface, DUT, 클럭, watchdog
    //==========================================================================
    fifo_if #(.WIDTH(WIDTH), .DEPTH(DEPTH)) u_if (
    /*  input   */  .iCLK (clk)
    );

    sync_fifo #(
        .WIDTH    (WIDTH   ),
        .DEPTH    (DEPTH   ),
        .AF_LEVEL (AF_LEVEL)
    ) dut (
    /*  input   */  .iCLK         (clk           ),
    /*  input   */  .iRST_N       (u_if.rst_n    ),
    /*  input   */  .iWR_EN       (u_if.wr_en    ),
    /*  input   */  .iWR_DATA     (u_if.wr_data  ),
    /*  input   */  .iRD_EN       (u_if.rd_en    ),
    /*  output  */  .oRD_DATA     (u_if.rd_data  ),
    /*  output  */  .oRD_VALID    (u_if.rd_valid ),
    /*  output  */  .oFULL        (u_if.full     ),
    /*  output  */  .oEMPTY       (u_if.empty    ),
    /*  output  */  .oALMOST_FULL (u_if.afull    ),
    /*  output  */  .oCOUNT       (u_if.count    ),
    /*  output  */  .oOVERFLOW    (u_if.ovf      ),
    /*  output  */  .oUNDERFLOW   (u_if.udf      )
    );

    always #(CLK_PERIOD / 2) clk = ~clk;

    // +N 을 아주 크게 주면 (예 : 100 만) 이 시간을 늘릴 것
    initial begin
        #10ms;
        timed_out = 1'b1;
        $display("[ex3_9] TIMEOUT");
        $finish;
    end

    //==========================================================================
    // 6-3. BFM task — 자극 전용. 검사는 하지 않는다.
    //   규칙 : 모든 BFM 은 "클럭 이벤트 시점에 호출되어, 다음 클럭 이벤트에서 리턴" 한다.
    //          → 한 사이클에 clockvar 하나를 한 번만 구동 (같은 시점 이중 구동 없음)
    //   bfm_cycle 하나가 핵심이고 나머지는 이름만 붙인 것.
    //==========================================================================
    task automatic bfm_cycle(input logic wr, input logic rd, input data_t data);
        u_if.drv_cb.wr_en   <= wr;
        u_if.drv_cb.rd_en   <= rd;
        u_if.drv_cb.wr_data <= data;
        @(u_if.drv_cb);                 // 이 에지에서 DUT 가 위 값을 샘플
    endtask

    task automatic bfm_write(input data_t data);      bfm_cycle(1'b1, 1'b0, data); endtask
    task automatic bfm_read();                         bfm_cycle(1'b0, 1'b1, '0);   endtask
    task automatic bfm_write_read(input data_t data); bfm_cycle(1'b1, 1'b1, data); endtask

    task automatic bfm_idle(input int n);
        repeat (n) bfm_cycle(1'b0, 1'b0, '0);
    endtask

    // 리셋 : 에지 +1ns 에서 assert/release → release 후 다음 에지까지 9ns recovery 여유
    task automatic bfm_reset(input int n);
        u_if.drv_cb.rst_n   <= 1'b0;
        u_if.drv_cb.wr_en   <= 1'b0;
        u_if.drv_cb.rd_en   <= 1'b0;
        u_if.drv_cb.wr_data <= '0;
        repeat (n) @(u_if.drv_cb);
        u_if.drv_cb.rst_n   <= 1'b1;
        @(u_if.drv_cb);
    endtask

    // 남은 데이터를 정확히 비운다 (underflow 없이)
    //   idle 1 사이클 후의 drv_cb.count = 지금까지 모든 동작이 반영된 값
    //   나쁜 예 : while (!u_if.drv_cb.empty) bfm_read();
    //     → 샘플 값이 1 사이클 늦어서 항상 read 하나가 넘친다 (underflow 1 회)
    task automatic bfm_drain();
        int n;
        bfm_idle(1);
        n = u_if.drv_cb.count;
        repeat (n) bfm_read();
        bfm_idle(1);
    endtask

    // directed 보조 체크 : 계획한 상태에 도달했는가
    //   idle 1 사이클을 먼저 넣는 이유 : drv_cb 입력은 에지 "직전" 샘플이라
    //   바로 앞 동작의 결과는 그 다음 에지에서야 보인다.
    task automatic expect_state(input string tag, input int e_cnt,
                                input logic e_full, input logic e_empty, input logic e_afull);
        bfm_idle(1);
        dir_chk++;
        if (u_if.drv_cb.count !== cnt_t'(e_cnt) || u_if.drv_cb.full  !== e_full ||
            u_if.drv_cb.empty !== e_empty       || u_if.drv_cb.afull !== e_afull) begin
            dir_err++;
            $display("  [dir] %s : count=%0d full=%b empty=%b afull=%b  MISMATCH (exp %0d %b %b %b)",
                     tag, u_if.drv_cb.count, u_if.drv_cb.full, u_if.drv_cb.empty, u_if.drv_cb.afull,
                     e_cnt, e_full, e_empty, e_afull);
        end else begin
            $display("  [dir] %s : count=%0d full=%b empty=%b afull=%b  OK",
                     tag, u_if.drv_cb.count, u_if.drv_cb.full, u_if.drv_cb.empty, u_if.drv_cb.afull);
        end
    endtask

    //==========================================================================
    // 6-4. 참조 모델 (queue) — DUT 와 같은 정책을 "알고리즘" 수준으로 다시 쓴 것
    //   판정은 반드시 갱신 "전" 크기로 한다 (DUT 도 에지 직전 full/empty 로 판정)
    //==========================================================================
    function automatic void model_reset();
        if (!in_reset) begin                    // 동작 중 → 리셋 진입 (첫 사이클만)
            if (model_q.size() > 0) cov_hit[CV_RST_NONEMPTY]++;
            n_flushed += model_q.size();
        end
        in_reset     = 1'b1;
        model_q.delete();
        exp_rd_data  = '0;
        exp_rd_valid = 1'b0;
        exp_ovf      = 1'b0;
        exp_udf      = 1'b0;
        wr_addr_m    = 0;
        prev_full    = 1'b0;
        prev_empty   = 1'b1;                    // 리셋 직후 empty 는 "진입" 으로 안 셈
        prev_afull   = 1'b0;
    endfunction

    function automatic void model_update(input fifo_snap_t snap);
        logic m_wr_ok, m_rd_ok;
        m_wr_ok      = snap.wr_en && (model_q.size() != DEPTH);
        m_rd_ok      = snap.rd_en && (model_q.size() != 0);
        exp_ovf      = snap.wr_en && !m_wr_ok;
        exp_udf      = snap.rd_en && !m_rd_ok;
        exp_rd_valid = m_rd_ok;
        if (m_rd_ok) begin                      // pop 먼저 : 동시 rd/wr 는 size 1..D-1 에서만
            exp_rd_data = model_q.pop_front();
            n_rd_acc++;
        end
        if (m_wr_ok) begin
            model_q.push_back(snap.wr_data);
            n_wr_acc++;
            if (wr_addr_m == DEPTH - 1) begin
                wr_addr_m = 0;
                cov_hit[CV_WR_WRAP]++;
            end else begin
                wr_addr_m++;
            end
        end
    endfunction

    //==========================================================================
    // 6-5. 스코어보드 — 매 사이클 모든 출력을 비교
    //   나쁜 예 1 : rd_valid=1 일 때만 rd_data 비교 → "유지" 버그(INJECT_BUG_HOLD) 를 놓친다.
    //              여기서는 rd_data 를 매 사이클 비교한다 (모델이 마지막 read 값을 기억).
    //   나쁜 예 2 : 모델을 먼저 갱신하고 비교 → 한 사이클 어긋나서 전부 틀리거나,
    //              더 나쁘게는 우연히 맞아 버린다.
    //==========================================================================
    function automatic bit field_ok(input string name, input logic [31:0] got, input logic [31:0] want);
        if (got === want) return 1'b1;
        if (err_cnt < MAX_ERR_PRINT)
            $display("%t [SB] ERROR %s : dut=%0h model=%0h (model size=%0d)",
                     $time, name, got, want, model_q.size());
        return 1'b0;
    endfunction

    function automatic void sb_check(input fifo_snap_t snap);
        int sz;
        bit bad;
        sz  = model_q.size();
        bad = 1'b0;
        n_cycle++;
        if (!field_ok("full",     snap.full,     (sz == DEPTH)))    bad = 1'b1;
        if (!field_ok("empty",    snap.empty,    (sz == 0)))        bad = 1'b1;
        if (!field_ok("count",    snap.count,    sz))               bad = 1'b1;
        if (!field_ok("afull",    snap.afull,    (sz >= AF_LEVEL))) bad = 1'b1;
        if (!field_ok("rd_valid", snap.rd_valid, exp_rd_valid))     bad = 1'b1;
        if (!field_ok("rd_data",  snap.rd_data,  exp_rd_data))      bad = 1'b1;
        if (!field_ok("ovf",      snap.ovf,      exp_ovf))          bad = 1'b1;
        if (!field_ok("udf",      snap.udf,      exp_udf))          bad = 1'b1;
        if (exp_rd_valid) n_data++;
        if (bad) begin
            err_cnt++;
            if (err_cnt == MAX_ERR_PRINT)
                $display("%t [SB] 에러 %0d 개 — 이후 상세 출력 생략", $time, MAX_ERR_PRINT);
        end
    endfunction

    //==========================================================================
    // 6-6. 기능 커버리지 (카운터) — covergroup 의 손 버전
    //   코드 커버리지(라인/토글) 는 "코드가 실행됐나", 기능 커버리지는 "계획한 상황이 일어났나".
    //   DUT 출력을 샘플하지만, 같은 사이클에 SB 가 이미 모델과 일치함을 확인했다.
    //==========================================================================
    function automatic void cov_sample(input fifo_snap_t snap);
        if (snap.count <= DEPTH) cnt_bin[snap.count]++;
        if (snap.wr_en && !snap.full)  cov_hit[CV_WR_OK]++;
        if (snap.rd_en && !snap.empty) cov_hit[CV_RD_OK]++;
        if (snap.wr_en &&  snap.full)  cov_hit[CV_OVF]++;
        if (snap.rd_en &&  snap.empty) cov_hit[CV_UDF]++;
        if (snap.wr_en && snap.rd_en) begin
            if      (snap.full)  cov_hit[CV_SIMUL_FULL]++;
            else if (snap.empty) cov_hit[CV_SIMUL_EMPTY]++;
            else                 cov_hit[CV_SIMUL_MID]++;
        end
        if ( snap.full  && !prev_full)  cov_hit[CV_FULL_ENTER]++;
        if ( snap.empty && !prev_empty) cov_hit[CV_EMPTY_ENTER]++;
        if ( snap.afull && !prev_afull) cov_hit[CV_AFULL_ENTER]++;
        if (!snap.afull &&  prev_afull) cov_hit[CV_AFULL_EXIT]++;
        prev_full  = snap.full;
        prev_empty = snap.empty;
        prev_afull = snap.afull;
    endfunction

    //==========================================================================
    // 6-7. 모니터 — mon_cb 이벤트마다 스냅샷 → 비교 → 커버리지 → 모델 진행
    //   @(u_if.mon_cb) 로 깨어나면 mon_cb.* 는 이미 이번 에지 직전 값으로 갱신돼 있다.
    //   (LRM : clocking block 은 샘플을 끝낸 뒤 자기 이벤트를 트리거한다)
    //==========================================================================
    always @(u_if.mon_cb) begin
        s.rst_n    = u_if.mon_cb.rst_n;
        s.wr_en    = u_if.mon_cb.wr_en;
        s.wr_data  = u_if.mon_cb.wr_data;
        s.rd_en    = u_if.mon_cb.rd_en;
        s.rd_data  = u_if.mon_cb.rd_data;
        s.rd_valid = u_if.mon_cb.rd_valid;
        s.full     = u_if.mon_cb.full;
        s.empty    = u_if.mon_cb.empty;
        s.afull    = u_if.mon_cb.afull;
        s.count    = u_if.mon_cb.count;
        s.ovf      = u_if.mon_cb.ovf;
        s.udf      = u_if.mon_cb.udf;

        if (s.rst_n !== 1'b1) begin
            model_reset();
        end else begin
            in_reset = 1'b0;
            sb_check(s);                // 1) 비교 (모델 갱신 전)
            cov_sample(s);              // 2) 커버리지
            model_update(s);            // 3) 이번 사이클 입력 반영
        end
    end

    //==========================================================================
    // 6-8. 테스트 목록 (DEPTH=8, AF_LEVEL=6 기준 기대 출력)
    //   모든 테스트는 empty 에서 시작한다고 가정 (all 에서는 사이사이 bfm_drain)
    //==========================================================================
    task automatic t_smoke();
        $display("[ex3_9] --- smoke ---");
        bfm_write(8'h11);
        bfm_write(8'h22);
        bfm_write(8'h33);
        expect_state("smoke wr3", 3, 1'b0, 1'b0, 1'b0);    // count=3 full=0 empty=0 afull=0  OK
        repeat (3) bfm_read();                             // 11, 22, 33 순서 → SB 가 확인
        expect_state("smoke rd3", 0, 1'b0, 1'b1, 1'b0);    // count=0 full=0 empty=1 afull=0  OK
    endtask

    task automatic t_fill_drain();
        $display("[ex3_9] --- fill_drain ---");
        for (int i = 0; i < DEPTH + 2; i++) bfm_write(data_t'(8'hA0 + i));    // A8, A9 는 overflow
        expect_state("fill", DEPTH, 1'b1, 1'b0, 1'b1);     // count=8 full=1 empty=0 afull=1  OK
        for (int i = 0; i < DEPTH + 2; i++) bfm_read();    // 마지막 2 번 underflow
        expect_state("drain", 0, 1'b0, 1'b1, 1'b0);        // count=0 full=0 empty=1 afull=0  OK
    endtask

    task automatic t_full_simul();
        $display("[ex3_9] --- full_simul ---");
        for (int i = 0; i < DEPTH; i++) bfm_write(data_t'(8'hA0 + i));
        expect_state("fill", DEPTH, 1'b1, 1'b0, 1'b1);     // count=8 full=1 empty=0 afull=1  OK
        // 1 번째 : full → B0 버려짐(ovf), A0 읽힘 / 2, 3 번째 : 7 에서 둘 다 → 7 유지
        for (int i = 0; i < 3; i++) bfm_write_read(data_t'(8'hB0 + i));
        expect_state("full rw", DEPTH - 1, 1'b0, 1'b0, 1'b1);   // count=7 full=0 empty=0 afull=1  OK
    endtask

    task automatic t_empty_simul();
        $display("[ex3_9] --- empty_simul ---");
        // 1 번째 : empty → D0 만 write (udf) / 2, 3 번째 : 1 에서 둘 다 → 1 유지
        for (int i = 0; i < 3; i++) bfm_write_read(data_t'(8'hD0 + i));
        expect_state("empty rw", 1, 1'b0, 1'b0, 1'b0);     // count=1 full=0 empty=0 afull=0  OK
    endtask

    task automatic t_afull();
        $display("[ex3_9] --- afull ---");
        for (int i = 0; i < AF_LEVEL - 1; i++) bfm_write(data_t'(8'hE0 + i));
        expect_state("af-1",  AF_LEVEL - 1, 1'b0, 1'b0, 1'b0); // count=5 ... afull=0  OK
        bfm_write(8'hE5);
        expect_state("af",    AF_LEVEL,     1'b0, 1'b0, 1'b1); // count=6 ... afull=1  OK (>= 이므로)
        bfm_read();
        expect_state("af rd", AF_LEVEL - 1, 1'b0, 1'b0, 1'b0); // count=5 ... afull=0  OK
        repeat (3) bfm_write(8'hEE);
        expect_state("full",  DEPTH,        1'b1, 1'b0, 1'b1); // count=8 full=1 ... afull=1  OK
        repeat (2) bfm_read();
        expect_state("rd2",   AF_LEVEL,     1'b0, 1'b0, 1'b1); // count=6 ... afull=1  OK
        bfm_read();
        expect_state("rd1",   AF_LEVEL - 1, 1'b0, 1'b0, 1'b0); // count=5 ... afull=0  OK
    endtask

    task automatic t_wrap();
        $display("[ex3_9] --- wrap ---");
        repeat (3) bfm_write(8'h5A);
        // count 3 을 유지하며 4*DEPTH 번 동시 rd/wr → 쓰기/읽기 주소 모두 4 바퀴
        for (int i = 0; i < 4 * DEPTH; i++) bfm_write_read(data_t'(i));
        expect_state("wrap", 3, 1'b0, 1'b0, 1'b0);         // count=3 full=0 empty=0 afull=0  OK
    endtask

    task automatic t_reset_mid();
        $display("[ex3_9] --- reset_mid ---");
        for (int i = 0; i < 5; i++) bfm_write(data_t'(8'hC0 + i));
        expect_state("before rst", 5, 1'b0, 1'b0, 1'b0);   // count=5 full=0 empty=0 afull=0  OK
        bfm_reset(2);                                      // 데이터 5 개 버려짐 → n_flushed=5
        expect_state("after rst",  0, 1'b0, 1'b1, 1'b0);   // count=0 full=0 empty=1 afull=0  OK
        bfm_write(8'h77);
        bfm_write(8'h88);
        repeat (2) bfm_read();                             // 77, 88 (C0.. 가 나오면 안 됨)
        expect_state("post rst",   0, 1'b0, 1'b1, 1'b0);   // count=0 full=0 empty=1 afull=0  OK
    endtask

    // 랜덤 : 4 단계 (write 위주 / read 위주 / 반반 / 버스트). 결과 수치는 seed 에 따라 다르다.
    task automatic t_random(input int n);
        int   ph;
        int   k;
        int   len;
        logic wr;
        ph = n / 4;
        $display("[ex3_9] --- random (N=%0d) ---", n);
        repeat (ph) bfm_cycle(($urandom_range(99, 0) < 70), ($urandom_range(99, 0) < 30), data_t'($urandom));
        repeat (ph) bfm_cycle(($urandom_range(99, 0) < 30), ($urandom_range(99, 0) < 70), data_t'($urandom));
        repeat (ph) bfm_cycle(($urandom_range(99, 0) < 50), ($urandom_range(99, 0) < 50), data_t'($urandom));
        k = 0;
        while (k < ph) begin                            // 버스트 : full/empty 를 끝까지 밀어붙임
            len = $urandom_range(DEPTH + 2, 1);
            wr  = ($urandom_range(1, 0) == 1);
            repeat (len) bfm_cycle(wr, !wr, data_t'($urandom));
            k += len;
        end
    endtask

    task automatic run_test(input string name);
        if      (name == "smoke")       t_smoke();
        else if (name == "fill_drain")  t_fill_drain();
        else if (name == "full_simul")  t_full_simul();
        else if (name == "empty_simul") t_empty_simul();
        else if (name == "afull")       t_afull();
        else if (name == "wrap")        t_wrap();
        else if (name == "reset_mid")   t_reset_mid();
        else if (name == "random")      t_random(n_rand);
        else if (name == "all") begin
            t_smoke();       bfm_drain();
            t_fill_drain();  bfm_drain();
            t_full_simul();  bfm_drain();
            t_empty_simul(); bfm_drain();
            t_afull();       bfm_drain();
            t_wrap();        bfm_drain();
            t_reset_mid();   bfm_drain();
            t_random(n_rand);
        end else begin
            bad_test = 1'b1;
            $display("[ex3_9] 알 수 없는 TEST=%s (smoke fill_drain full_simul empty_simul afull wrap reset_mid random all)", name);
        end
    endtask

    //==========================================================================
    // 6-9. main : plusargs → 리셋 → 테스트 → drain → 종료
    //==========================================================================
    initial begin
        if (!$value$plusargs("TEST=%s", test_name)) test_name = "all";
        if (!$value$plusargs("N=%d", n_rand))       n_rand    = 2000;
        if ( $value$plusargs("SEED=%d", seed))      void'($urandom(seed));   // 이 스레드 RNG 시드
        if ( $test$plusargs("DUMP")) begin
            $dumpfile("ex3_9.vcd");
            $dumpvars(0, ex3_9);
        end
        $display("[ex3_9] TEST=%s SEED=%0d N=%0d DEPTH=%0d WIDTH=%0d AF_LEVEL=%0d",
                 test_name, seed, n_rand, DEPTH, WIDTH, AF_LEVEL);

        if ((1 << $clog2(DEPTH)) != DEPTH) begin
            $display("[ex3_9] FAIL DEPTH=%0d 는 2 의 거듭제곱이 아님", DEPTH);
            $finish;
        end

        @(u_if.drv_cb);                 // 클럭 이벤트에 정렬 (BFM 규칙)
        bfm_reset(3);
        run_test(test_name);
        bfm_drain();
        bfm_idle(2);
        test_done = 1'b1;
        @(negedge clk);                 // 같은 에지의 모니터가 끝난 뒤 종료
        $finish;
    end

    //==========================================================================
    // 6-10. 최종 리포트 — final 블록 (시간 소비 불가, $display 만)
    //   PASS 조건 : 에러 0, directed 에러 0, 정상 종료, 모델 비었음,
    //               보존 법칙 (write 수락 = read 수락 + 리셋 버림), 최소 1 사이클 비교
    //   나쁜 예 : err_cnt==0 만 보고 PASS → 체커가 한 번도 안 돌았어도(n_cycle=0) PASS 가 된다
    //==========================================================================
    function automatic void report();
        int    n_hit;
        int    n_item;
        int    left;
        bit    ok;
        cov_e  c;
        string line;
        n_hit  = 0;
        n_item = 0;
        left   = model_q.size();
        line   = "";

        $display("");
        $display("==================== [ex3_9] END-OF-TEST REPORT ====================");
        $display(" test=%s  seed=%0d  end time=%0t", test_name, seed, $time);
        $display("---- scoreboard ----");
        $display("  cycles checked      : %0d", n_cycle);
        $display("  data compared       : %0d", n_data);
        $display("  writes accepted     : %0d", n_wr_acc);
        $display("  reads  accepted     : %0d", n_rd_acc);
        $display("  flushed by reset    : %0d", n_flushed);
        $display("  left in model       : %0d", left);
        $display("  directed checks     : %0d (err %0d)", dir_chk, dir_err);
        $display("  mismatch cycles     : %0d", err_cnt);
        $display("---- functional coverage (counter) ----");
        for (int i = 0; i < N_CV; i++) begin
            c = cov_e'(i);
            n_item++;
            if (cov_hit[i] >= cov_goal(c)) n_hit++;
            // 나쁜 예 : 인자에 (cond) ? "ok" : "HOLE" → 폭이 다른 문자열 리터럴이 0 으로 채워져
            //          툴에 따라 앞에 공백/널 문자가 찍힌다. 분기해서 찍는 편이 안전.
            if (cov_hit[i] >= cov_goal(c))
                $display("  %s : hit=%0d goal=%0d ok",   c.name(), cov_hit[i], cov_goal(c));
            else
                $display("  %s : hit=%0d goal=%0d HOLE", c.name(), cov_hit[i], cov_goal(c));
        end
        for (int b = 0; b <= DEPTH; b++) begin
            n_item++;
            if (cnt_bin[b] > 0) n_hit++;
            line = {line, $sformatf(" %0d:%0d", b, cnt_bin[b])};
        end
        $display("  count bins (값:사이클) :%s", line);
        $display("  coverage            : %0d / %0d = %0d%%", n_hit, n_item, (n_hit * 100) / n_item);

        ok = (err_cnt == 0) && (dir_err == 0) && test_done && !timed_out && !bad_test &&
             (left == 0) && (n_wr_acc == n_rd_acc + n_flushed) && (n_cycle > 0);
        if (!ok)
            $display("[ex3_9] FAIL test=%s errors=%0d dir_err=%0d left=%0d done=%b timeout=%b",
                     test_name, err_cnt, dir_err, left, test_done, timed_out);
        else if (n_hit == n_item)
            $display("[ex3_9] PASS test=%s checks=%0d coverage=100%%", test_name, n_cycle + dir_chk);
        else
            $display("[ex3_9] PASS test=%s checks=%0d coverage=%0d%% (holes=%0d : 단일 테스트면 정상, all 에서는 0 이어야 함)",
                     test_name, n_cycle + dir_chk, (n_hit * 100) / n_item, n_item - n_hit);
        $display("=====================================================================");
    endfunction

    final report();

    // 기대 결과
    //   +TEST=all          → 모든 [dir] 줄 OK, 마지막 줄 "[ex3_9] PASS test=all checks=... coverage=100%"
    //                        (checks 수와 random 구간 카운터 값은 seed 에 따라 다름)
    //   +TEST=fill_drain   → PASS, coverage 100% 아님 (SIMUL_*, WR_WRAP 2회, RST_NONEMPTY 등 HOLE)
    //   -define INJECT_BUG_OVF  + TEST=fill_drain
    //                      → 9 번째 write 다음 사이클에 "[SB] ERROR full : dut=0 model=1",
    //                        "count : dut=9 model=8" ... 마지막 줄 FAIL
    //   -define INJECT_BUG_HOLD + TEST=smoke
    //                      → 리셋 해제 직후부터 read 가 없는데 oRD_DATA 가 mem[0] 값(아직 안 쓴 X)으로
    //                        바뀌어 "[SB] ERROR rd_data : dut=xx model=0" → 마지막 줄 FAIL
    //                        (field_ok 가 32 비트로 0 확장해서 받으므로 8 비트 X 는 %0h 로 "xx")
    //                        (rd_valid=1 일 때만 비교하는 TB 였다면 이 버그를 놓친다)

endmodule
