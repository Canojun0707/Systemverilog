//==============================================================================
// 파일 : 3_4_self_checking.sv
// 주제 : [Lv.3 / 3-4] ★ self-checking : 기준 모델과 자동 비교
// 실행 : xrun -sv 3_4_self_checking.sv -top ex3_4
//        (xsim) xvlog -sv 3_4_self_checking.sv; xelab ex3_4 -s ex3_4; xsim ex3_4 -R
//------------------------------------------------------------------------------
// 핵심 요약
//   - self-checking TB = 자극 + 기준 모델(reference model) + 비교기(checker/scoreboard) + 보고.
//     사람이 파형을 보지 않아도 PASS/FAIL 이 나와야 회귀(regression) 에 넣을 수 있다.
//   - 기준 모델 두 가지
//       (a) cycle-accurate 모델 : 매 사이클 DUT 출력 "전부" 를 예측해서 비교 (타이밍까지 검사)
//       (b) transaction-level 모델 : "무엇이 들어가서 무엇이 나와야 하는가" 만 queue 로 비교
//   - 비교는 반드시 !== / === . != 는 x 가 섞이면 결과가 x → if 거짓 → 오류를 놓친다.
//     x 자체는 $isunknown() 으로 따로 잡는다.
//   - 테스트 끝 검사(end-of-test) : 스코어보드 queue 가 비었는가, 넣은 수 == 나온 수 인가.
//   - 체커를 믿으려면 "일부러 버그를 넣어서 잡히는지" 확인한다 (bug injection / mutation).
//     이 파일은 파라미터 BUG 로 3 가지 버그를 넣고, 각각 어느 체커가 잡는지 보여 준다.
//==============================================================================
`timescale 1ns/1ps


//------------------------------------------------------------------------------
// 1. self-checking TB 의 구성
//
//            ┌──────────┐  wr_en/wr_data/rd_en   ┌─────────┐
//   자극 ───▶│  driver  │───────────────────────▶│   DUT   │──┐ 출력
//            └──────────┘           │            └─────────┘  │
//                                   ▼ (입력 관찰)              ▼ (출력 관찰)
//                             ┌───────────┐  기대값   ┌────────────┐
//                             │ 기준 모델  │─────────▶│ 비교기      │──▶ err_cnt, 로그
//                             └───────────┘          │(scoreboard)│
//                                                    └────────────┘
//
//   기준 모델 작성 규칙
//     - RTL 을 복사하지 말고 "명세" 를 보고 쓴다. 복사하면 같은 버그도 복사된다.
//     - RTL 보다 "높은 추상화" 로 쓴다 (FIFO → SV queue). 짧고 명백해야 모델 자체를 믿을 수 있다.
//     - 가능하면 RTL 설계자와 다른 사람이 쓴다 (같은 사람이 쓰면 같은 오해가 양쪽에 들어간다).
//
//   두 모델 스타일 비교
//
//     | 항목            | (a) cycle-accurate 모델            | (b) transaction-level 모델(TLM)    |
//     |-----------------|------------------------------------|------------------------------------|
//     | 비교 대상       | 매 사이클 모든 출력(플래그 포함)   | 데이터의 "순서와 값" 만            |
//     | 잡는 버그       | 기능 + 지연(latency) + 플래그      | 기능(데이터 손실/변조/순서) 만     |
//     | 모델 작성 비용  | 큼 (DUT 의 타이밍 정책을 다 알아야) | 작음 (FIFO 면 queue 하나)          |
//     | 설계 변경 내성  | 약함 (파이프 1단 추가 → 모델 수정) | 강함 (지연이 바뀌어도 그대로)      |
//     | 디버그          | 어느 사이클이 틀렸는지 바로 보임   | 어느 데이터가 틀렸는지 보임        |
//     | UVM 대응        | (보통 쓰지 않음)                   | scoreboard + monitor (Lv.5)        |
//
//   추천 : 데이터 경로는 (b) TLM 스코어보드로, 타이밍/플래그는 (a) 또는 assertion(Lv.5) 으로.
//          작은 블록(FIFO, 카운터)에서는 (a) 하나로 다 해도 된다.
//          → 이 파일은 둘을 같은 DUT 에 동시에 붙여서 차이를 직접 보여 준다.
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 2. DUT : lv2_rtl/2_10_sync_fifo.sv 에서 복사 (주석은 줄임, 동작은 동일)
//    - 동시 rd/wr 정책 : wr_ok = iWR_EN && !full, rd_ok = iRD_EN && !empty
//    - 레지스터 읽기 : iRD_EN 다음 사이클에 oRD_VALID/oRD_DATA
//------------------------------------------------------------------------------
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
        wr_ok        = iWR_EN && !oFULL;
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
// 3. 버그 주입 래퍼 (TB 전용, 합성 대상 아님)
//    DUT 원본은 건드리지 않고 "출력만 망가뜨리는" 껍데기를 씌운다.
//      BUG = 0 : 정상 (그대로 통과)
//      BUG = 1 : BUG_IDX 번째(0 부터) read 데이터의 bit0 반전      → 데이터 변조
//      BUG = 2 : BUG_IDX 번째 read 데이터를 x 로                   → x 전파 (!= 로는 못 잡음)
//      BUG = 3 : oRD_VALID/oRD_DATA 를 1 사이클 늦게 냄            → 지연(latency) 버그
//
//    왜 래퍼인가 : RTL 에 `ifdef BUG 를 넣으면 실수로 버그가 켜진 채 합성될 위험이 있다.
//    실무에서는 force/release 나 별도 mutation 툴을 쓰기도 한다. 원리는 같다.
//------------------------------------------------------------------------------
module fifo_bug_wrap #(
    parameter int WIDTH   = 8,
    parameter int DEPTH   = 4,
    parameter int BUG     = 0,
    parameter int BUG_IDX = 2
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
    logic [WIDTH-1:0] raw_rd_data;
    logic             raw_rd_valid;
    logic [WIDTH-1:0] dly_rd_data;
    logic             dly_rd_valid;
    logic [31:0]      rd_cnt;           // 지금까지 나온 read 개수
    logic             bug_hit;

    sync_fifo #(
        .WIDTH        (WIDTH       ),
        .DEPTH        (DEPTH       )
    ) u_fifo (
    /*  input   */  .iCLK         (iCLK        ),
    /*  input   */  .iRST_N       (iRST_N      ),
    /*  input   */  .iWR_EN       (iWR_EN      ),
    /*  input   */  .iWR_DATA     (iWR_DATA    ),
    /*  input   */  .iRD_EN       (iRD_EN      ),
    /*  output  */  .oRD_DATA     (raw_rd_data ),
    /*  output  */  .oRD_VALID    (raw_rd_valid),
    /*  output  */  .oFULL        (oFULL       ),
    /*  output  */  .oEMPTY       (oEMPTY      ),
    /*  output  */  .oALMOST_FULL (oALMOST_FULL),
    /*  output  */  .oCOUNT       (oCOUNT      ),
    /*  output  */  .oOVERFLOW    (oOVERFLOW   ),
    /*  output  */  .oUNDERFLOW   (oUNDERFLOW  )
    );

    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) begin
            rd_cnt       <= '0;
            dly_rd_valid <= 1'b0;
            dly_rd_data  <= '0;
        end else begin
            if (raw_rd_valid) rd_cnt <= rd_cnt + 1'b1;
            dly_rd_valid <= raw_rd_valid;
            dly_rd_data  <= raw_rd_data;
        end
    end

    // rd_cnt 는 "이번 valid 가 몇 번째인가" (0 부터). valid 사이클 동안만 bug_hit = 1
    assign bug_hit = raw_rd_valid && (rd_cnt == BUG_IDX);

    always_comb begin
        oRD_VALID = raw_rd_valid;
        oRD_DATA  = raw_rd_data;
        case (BUG)
            1:       if (bug_hit) oRD_DATA = raw_rd_data ^ WIDTH'(1);
            2:       if (bug_hit) oRD_DATA = 'x;
            3: begin
                     oRD_VALID = dly_rd_valid;
                     oRD_DATA  = dly_rd_data;
               end
            default: ;
        endcase
    end
endmodule


//------------------------------------------------------------------------------
// 4. self-checking 하네스 : DUT(래퍼) 1 개 + 자극 + 체커 3 종
//      CA  : cycle-accurate 모델 (ex2_10 과 같은 방식)
//      TLM : transaction-level 스코어보드 (queue, in-order)
//      X   : x/z 검사 ($isunknown)
//
//    자극은 결정적(deterministic) 패턴 — 결과 숫자를 손으로/파이썬으로 미리 계산할 수 있게.
//      구간 1 (i =  0..31) : wr = (i%4 != 3), rd = (i%3 == 0)   → write 위주, full 자주
//      구간 2 (i = 32..63) : wr = (i%3 == 0), rd = (i%4 != 3)   → read 위주, empty 자주
//      구간 3 (i = 64..69) : read 만 DEPTH+2 번                  → 남은 데이터 다 빼기
//      구간 4 (i = 70..71) : idle 2 번                           → 마지막 read 결과 확인
//      wr_data = 8'h20 + i  (사이클마다 다른 값 → 순서가 틀리면 바로 드러남)
//
//    DEPTH=4 기준 결과 (파이썬 모델로 계산)
//      accepted write 24, read 24, overflow 11 번, underflow 17 번, full 사이클 15, empty 사이클 24
//      read 데이터 순서 : 20 21 22 24 25 28 ...  (3 번째 = 8'h22 → BUG 1/2 가 건드리는 값)
//------------------------------------------------------------------------------
module sc_harness #(
    parameter int BUG       = 0,
    parameter int WIDTH     = 8,
    parameter int DEPTH     = 4,
    parameter int MAX_PRINT = 5            // 하네스당 오류 메시지 최대 출력 수
) (
    input  logic iCLK,
    input  logic iRST_N,
    output logic oDONE,
    output int   oERR_CA,
    output int   oERR_TLM,
    output int   oERR_X,
    output int   oCHK_CA,
    output int   oCHK_TLM
);
    //==========================================================================
    // 상수 (매직 넘버 대신)
    //==========================================================================
    localparam int               CW        = $clog2(DEPTH) + 1;
    localparam int               AF        = DEPTH - 2;
    localparam int               PH1_END   = 32;
    localparam int               PH2_END   = 64;
    localparam int               PH3_END   = PH2_END + DEPTH + 2;
    localparam int               N_CYC     = PH3_END + 2;          // 72
    localparam logic [WIDTH-1:0] DATA_BASE = WIDTH'(8'h20);

    //==========================================================================
    // DUT 신호
    //==========================================================================
    logic             wr_en   = 1'b0;
    logic             rd_en   = 1'b0;
    logic [WIDTH-1:0] wr_data = '0;
    logic [WIDTH-1:0] rd_data;
    logic             rd_valid;
    logic             full, empty, afull;
    logic [CW-1:0]    count;
    logic             ovf, udf;

    bit               running = 1'b0;      // 자극이 도는 동안만 1 (사이클 체크 수를 고정)
    bit               done    = 1'b0;
    bit               p_wr, p_rd;

    // 오류/체크 카운터
    int               err_ca  = 0;
    int               err_tlm = 0;
    int               err_x   = 0;
    int               chk_ca  = 0;
    int               chk_tlm = 0;
    int               n_print = 0;

    assign oDONE    = done;
    assign oERR_CA  = err_ca;
    assign oERR_TLM = err_tlm;
    assign oERR_X   = err_x;
    assign oCHK_CA  = chk_ca;
    assign oCHK_TLM = chk_tlm;

    //==========================================================================
    // DUT (버그 주입 래퍼)
    //==========================================================================
    fifo_bug_wrap #(
        .WIDTH        (WIDTH   ),
        .DEPTH        (DEPTH   ),
        .BUG          (BUG     ),
        .BUG_IDX      (2       )
    ) dut (
    /*  input   */  .iCLK         (iCLK    ),
    /*  input   */  .iRST_N       (iRST_N  ),
    /*  input   */  .iWR_EN       (wr_en   ),
    /*  input   */  .iWR_DATA     (wr_data ),
    /*  input   */  .iRD_EN       (rd_en   ),
    /*  output  */  .oRD_DATA     (rd_data ),
    /*  output  */  .oRD_VALID    (rd_valid),
    /*  output  */  .oFULL        (full    ),
    /*  output  */  .oEMPTY       (empty   ),
    /*  output  */  .oALMOST_FULL (afull   ),
    /*  output  */  .oCOUNT       (count   ),
    /*  output  */  .oOVERFLOW    (ovf     ),
    /*  output  */  .oUNDERFLOW   (udf     )
    );

    //==========================================================================
    // 오류 보고 : 개수는 전부 세고, 출력은 MAX_PRINT 개까지만
    //   - 버그 하나가 수천 줄 로그를 만들면 첫 오류(원인)가 묻힌다. 첫 몇 개만 보면 충분.
    //   - $error 를 쓰면 시뮬레이터의 오류 카운트에도 잡히고 심각도 표시가 붙는다.
    //     여기서는 버그를 "일부러" 넣었으므로 $display 로 찍고 최종 판정은 top 이 한다.
    //==========================================================================
    task automatic log_err(input string msg);
        if (n_print < MAX_PRINT)
            $display("[BUG%0d] %t ERROR %s", BUG, $time, msg);
        else if (n_print == MAX_PRINT)
            $display("[BUG%0d] ... 이후 오류 메시지는 생략 (개수는 계속 센다)", BUG);
        n_print++;
    endtask

    //==========================================================================
    // (a) cycle-accurate 모델 + 체커
    //   posedge 에서 "에지 직전" DUT 출력과 모델 상태를 비교 → 모델 갱신.
    //   DUT 출력은 NBA 에서 바뀌므로 posedge 의 Active 영역에서 읽으면 직전 값이다 (3-5 참고).
    //   입력은 negedge 에서만 바뀌므로 posedge 시점에 안정.
    //==========================================================================
    logic [WIDTH-1:0] model_q [$];
    logic [WIDTH-1:0] exp_rd_data  = '0;
    bit               exp_rd_valid = 1'b0;
    bit               exp_ovf      = 1'b0;
    bit               exp_udf      = 1'b0;
    bit               m_wr_ok, m_rd_ok;

    always @(posedge iCLK) begin
        if (running) begin
            chk_ca++;
            // 비교 : 하나라도 틀리면 그 사이클을 오류 1 개로 센다
            if (full     !== (model_q.size() == DEPTH)     ||
                empty    !== (model_q.size() == 0)         ||
                count    !== CW'(model_q.size())           ||
                afull    !== (model_q.size() >= AF)        ||
                rd_valid !== exp_rd_valid                  ||
                ovf      !== exp_ovf                       ||
                udf      !== exp_udf                       ||
                (exp_rd_valid && rd_data !== exp_rd_data)) begin
                err_ca++;
                log_err($sformatf("CA  : rv=%b rd=%h full=%b empty=%b cnt=%0d | exp rv=%b rd=%h size=%0d",
                                  rd_valid, rd_data, full, empty, count,
                                  exp_rd_valid, exp_rd_data, model_q.size()));
            end

            // 갱신 : 판정은 갱신 "전" 크기로 (DUT 정책과 같게)
            m_wr_ok      = wr_en && (model_q.size() != DEPTH);
            m_rd_ok      = rd_en && (model_q.size() != 0);
            exp_ovf      = wr_en && !m_wr_ok;
            exp_udf      = rd_en && !m_rd_ok;
            exp_rd_valid = m_rd_ok;
            if (m_rd_ok) exp_rd_data = model_q.pop_front();
            if (m_wr_ok) model_q.push_back(wr_data);
        end
    end

    //==========================================================================
    // (b) transaction-level 스코어보드 (in-order)
    //   - 입력 모니터 : posedge 에 wr_en && !full 이면 "받아진 write" → sb_q 에 push
    //   - 출력 모니터 : posedge 에 rd_valid 이면 "나온 read" → sb_q 앞에서 pop 해서 비교
    //   - 언제 나오는지(지연) 는 보지 않는다. 오직 "순서와 값".
    //   - 한 에지에서 출력 비교를 먼저, 입력 push 를 나중에 한다.
    //     (이번 에지의 write 는 이번 에지의 read 결과에 나올 수 없으므로 순서가 맞다)
    //
    //   주의 1 : "받아졌는가" 를 DUT 의 full 로 판단 → full 이 틀리면 스코어보드도 속는다.
    //            그래서 full/empty 자체는 (a) 나 assertion 으로 따로 검사해야 한다.
    //   주의 2 : 출력 순서가 바뀌는 DUT(out-of-order, ID 있는 버스)는 queue 대신
    //            연관 배열 [id] 로 찾아서 비교한다 (3-3, Lv.5).
    //==========================================================================
    logic [WIDTH-1:0] sb_q [$];
    logic [WIDTH-1:0] sb_exp;
    int               n_wr_tlm = 0;
    int               n_rd_tlm = 0;

    always @(posedge iCLK) begin
        if (iRST_N === 1'b1) begin
            // 1) 출력 관찰
            if (rd_valid === 1'b1) begin
                chk_tlm++;
                n_rd_tlm++;
                if (sb_q.size() == 0) begin
                    err_tlm++;
                    log_err($sformatf("TLM : 기대값 없는 read rd=%h", rd_data));
                end else begin
                    sb_exp = sb_q.pop_front();
                    if (rd_data !== sb_exp) begin
                        err_tlm++;
                        log_err($sformatf("TLM : read #%0d rd=%h exp=%h", n_rd_tlm - 1, rd_data, sb_exp));
                        // != 로 비교했다면? x 가 있으면 (rd != exp) 는 1'bx → if 는 거짓 → 놓친다
                        if ((rd_data != sb_exp) !== 1'b1)
                            log_err("TLM : (위) 이 오류는 != 로 비교했다면 놓쳤다 (결과가 x)");
                    end
                end
            end
            // 2) 입력 관찰
            if (wr_en === 1'b1 && full === 1'b0) begin
                sb_q.push_back(wr_data);
                n_wr_tlm++;
            end
        end
    end

    //==========================================================================
    // (c) x 검사
    //   - 제어 신호는 리셋 후 항상 0/1 이어야 한다. x 면 리셋 누락/미구동/다중 구동.
    //   - 데이터는 valid 일 때만 검사 (valid=0 일 때 데이터가 x 인 것은 정상일 수 있음)
    //   - $isunknown(v) : v 에 x 나 z 비트가 하나라도 있으면 1
    //
    //   나쁜 예 : if (rd_data == 8'hxx) ...   → == 로 x 와 비교하면 결과가 항상 x (거짓)
    //   좋은 예 : if ($isunknown(rd_data))   또는  if (rd_data === 'x) (모든 비트가 x 일 때만)
    //==========================================================================
    always @(posedge iCLK) begin
        if (running) begin
            if ($isunknown({full, empty, afull, count, rd_valid, ovf, udf})) begin
                err_x++;
                log_err("X   : 제어/상태 출력에 x/z");
            end
            if (rd_valid === 1'b1 && $isunknown(rd_data)) begin
                err_x++;
                log_err($sformatf("X   : valid 인데 rd_data=%h", rd_data));
            end
        end
    end

    //==========================================================================
    // 자극 : negedge 에서 입력 변경 → 다음 negedge 까지 = 정확히 posedge 1 번
    //==========================================================================
    function automatic void get_pattern(input int i, output bit wr, output bit rd);
        if (i < PH1_END) begin
            wr = (i % 4 != 3);
            rd = (i % 3 == 0);
        end else if (i < PH2_END) begin
            wr = (i % 3 == 0);
            rd = (i % 4 != 3);
        end else if (i < PH3_END) begin
            wr = 1'b0;
            rd = 1'b1;
        end else begin
            wr = 1'b0;
            rd = 1'b0;
        end
    endfunction

    task automatic drive(input bit wr, input bit rd, input logic [WIDTH-1:0] data);
        wr_en   = wr;
        rd_en   = rd;
        wr_data = data;
        @(negedge iCLK);
    endtask

    initial begin
        // top 은 negedge 에서 리셋을 푼다 → 여기서 깨는 시점도 그 negedge
        wait (iRST_N === 1'b1);
        running = 1'b1;
        for (int i = 0; i < N_CYC; i++) begin
            get_pattern(i, p_wr, p_rd);
            drive(p_wr, p_rd, DATA_BASE + WIDTH'(i));
        end
        running = 1'b0;

        //----------------------------------------------------------------------
        // end-of-test 검사 : "끝났는데 아직 안 나온 데이터" 가 있으면 데이터 손실이다.
        //   사이클 비교만 하면, DUT 가 마지막 몇 개를 영영 안 내놓는 버그를 놓친다.
        //----------------------------------------------------------------------
        chk_ca++;
        if (model_q.size() != 0 || empty !== 1'b1) begin
            err_ca++;
            log_err($sformatf("CA  : 종료 시 model size=%0d empty=%b", model_q.size(), empty));
        end

        chk_tlm++;
        if (sb_q.size() != 0 || n_wr_tlm != n_rd_tlm) begin
            err_tlm++;
            log_err($sformatf("TLM : 종료 시 남은 기대값=%0d write=%0d read=%0d",
                              sb_q.size(), n_wr_tlm, n_rd_tlm));
        end

        done = 1'b1;
    end

endmodule


//------------------------------------------------------------------------------
// 5. top : 버그 0~3 하네스 4 개를 동시에 돌리고 "체커가 버그를 잡는가" 를 판정
//
//    기대 결과 (DEPTH=4, 파이썬으로 계산)
//      | BUG | 내용                 | CA err | TLM err | X err | 해설                                  |
//      |-----|----------------------|--------|---------|-------|---------------------------------------|
//      | 0   | 정상                 | 0      | 0       | 0     | 정상 DUT 에서 오류 0 (거짓 경보 없음)  |
//      | 1   | 3 번째 read bit 반전 | 1      | 1       | 0     | 22 → 23, 두 체커 모두 잡음            |
//      | 2   | 3 번째 read 가 x     | 1      | 1       | 1     | !== 와 $isunknown 이 잡음, != 는 놓침  |
//      | 3   | read 1 사이클 지연   | 45     | 0       | 0     | TLM 은 지연을 못 본다 ← 핵심 교훈      |
//
//    BUG3 의 CA 오류 45 : 지연된 valid/data 가 기대와 다른 사이클 수.
//      (read 가 있는 사이클 24 + valid 가 막 내려간 사이클 21)
//    체크 수 : CA = 72 사이클 + 종료 1 = 73,  TLM = read 24 + 종료 1 = 25
//
//    판정 규칙 : BUG0 은 오류 0 이어야 하고, BUG1~3 은 어느 체커든 하나는 잡아야 한다.
//      → 이게 "체커의 체커" 다. 버그를 넣었는데 PASS 가 나오면 TB 가 무용지물이라는 뜻.
//------------------------------------------------------------------------------
module ex3_4;

    localparam int N_BUG = 4;

    logic clk = 1'b0;
    logic rst_n;

    logic done [N_BUG];
    int   ca   [N_BUG];
    int   tlm  [N_BUG];
    int   xe   [N_BUG];
    int   cca  [N_BUG];
    int   ctlm [N_BUG];

    int   n_caught;
    bit   clean_ok;

    //==========================================================================
    // 하네스 4 개 (BUG 0..3). 각 하네스 안의 DUT 인스턴스 이름은 dut.
    //==========================================================================
    sc_harness #(.BUG(0)) u_h0 (
    /*  input   */  .iCLK     (clk    ),
    /*  input   */  .iRST_N   (rst_n  ),
    /*  output  */  .oDONE    (done[0]),
    /*  output  */  .oERR_CA  (ca[0]  ),
    /*  output  */  .oERR_TLM (tlm[0] ),
    /*  output  */  .oERR_X   (xe[0]  ),
    /*  output  */  .oCHK_CA  (cca[0] ),
    /*  output  */  .oCHK_TLM (ctlm[0])
    );

    sc_harness #(.BUG(1)) u_h1 (
    /*  input   */  .iCLK     (clk    ),
    /*  input   */  .iRST_N   (rst_n  ),
    /*  output  */  .oDONE    (done[1]),
    /*  output  */  .oERR_CA  (ca[1]  ),
    /*  output  */  .oERR_TLM (tlm[1] ),
    /*  output  */  .oERR_X   (xe[1]  ),
    /*  output  */  .oCHK_CA  (cca[1] ),
    /*  output  */  .oCHK_TLM (ctlm[1])
    );

    sc_harness #(.BUG(2)) u_h2 (
    /*  input   */  .iCLK     (clk    ),
    /*  input   */  .iRST_N   (rst_n  ),
    /*  output  */  .oDONE    (done[2]),
    /*  output  */  .oERR_CA  (ca[2]  ),
    /*  output  */  .oERR_TLM (tlm[2] ),
    /*  output  */  .oERR_X   (xe[2]  ),
    /*  output  */  .oCHK_CA  (cca[2] ),
    /*  output  */  .oCHK_TLM (ctlm[2])
    );

    sc_harness #(.BUG(3)) u_h3 (
    /*  input   */  .iCLK     (clk    ),
    /*  input   */  .iRST_N   (rst_n  ),
    /*  output  */  .oDONE    (done[3]),
    /*  output  */  .oERR_CA  (ca[3]  ),
    /*  output  */  .oERR_TLM (tlm[3] ),
    /*  output  */  .oERR_X   (xe[3]  ),
    /*  output  */  .oCHK_CA  (cca[3] ),
    /*  output  */  .oCHK_TLM (ctlm[3])
    );

    //==========================================================================
    // ① 클럭 (주기 10ns)
    //==========================================================================
    always #5 clk = ~clk;

    //==========================================================================
    // ② 리셋 → 완료 대기 → 결과 표 → 판정
    //==========================================================================
    initial begin
        $timeformat(-9, 0, " ns", 8);
        rst_n = 1'b0;
        repeat (3) @(posedge clk);
        @(negedge clk) rst_n = 1'b1;        // t = 30ns

        wait (done[0] && done[1] && done[2] && done[3]);
        @(negedge clk);

        $display("");
        $display("[ex3_4] BUG | CA err | TLM err | X err | CA chk | TLM chk");
        for (int b = 0; b < N_BUG; b++)
            $display("[ex3_4]  %0d  | %6d | %7d | %5d | %6d | %7d",
                     b, ca[b], tlm[b], xe[b], cca[b], ctlm[b]);
        //  BUG 0 :  0 /  0 / 0 / 73 / 25
        //  BUG 1 :  1 /  1 / 0 / 73 / 25
        //  BUG 2 :  1 /  1 / 1 / 73 / 25
        //  BUG 3 : 45 /  0 / 0 / 73 / 25

        if (tlm[3] == 0 && ca[3] != 0)
            $display("[ex3_4] 교훈 : BUG3(지연) 은 TLM 스코어보드로는 안 보인다. 타이밍은 CA 모델/assertion 몫.");

        //----------------------------------------------------------------------
        // 판정 : 정상 DUT 는 깨끗해야 하고, 주입한 버그는 전부 잡혀야 한다
        //----------------------------------------------------------------------
        clean_ok = (ca[0] == 0) && (tlm[0] == 0) && (xe[0] == 0);
        n_caught = 0;
        for (int b = 1; b < N_BUG; b++)
            if (ca[b] + tlm[b] + xe[b] > 0) n_caught++;

        if (clean_ok && n_caught == N_BUG - 1)
            $display("[ex3_4] PASS  정상 DUT 오류 0, 주입한 버그 %0d/%0d 검출", n_caught, N_BUG - 1);
            // [ex3_4] PASS  정상 DUT 오류 0, 주입한 버그 3/3 검출
        else
            $display("[ex3_4] FAIL  clean_ok=%0b, 주입한 버그 %0d/%0d 검출", clean_ok, n_caught, N_BUG - 1);
        $finish;
    end

    initial begin
        $dumpfile("ex3_4.vcd");
        $dumpvars(0, ex3_4);
    end

    //==========================================================================
    // 타임아웃 : 자극은 72 사이클(약 0.8us) 이면 끝난다
    //==========================================================================
    initial begin
        #100us;
        $display("[ex3_4] TIMEOUT");
        $finish;
    end

endmodule
