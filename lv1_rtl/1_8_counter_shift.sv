//==============================================================================
// 파일 : 1_8_counter_shift.sv
// 주제 : [Lv.1 / 1-8] 카운터와 시프트 레지스터 + self-checking TB 예시
// 실행 : xrun -sv 1_8_counter_shift.sv -top ex1_8
//------------------------------------------------------------------------------
// 핵심 요약
//   - 카운터   : cnt <= cnt + 1'b1. 최댓값 다음 동작(wrap / 0 으로 / 멈춤)을 명세로 정한다.
//   - 시프트   : {q[W-2:0], in} (왼쪽으로) / {in, q[W-1:1]} (오른쪽으로)
//   - 폭은 파라미터에서 유도한다 : WIDTH = $clog2(N)
//   - TB 는 ①클럭·리셋 ②자극 ③기대값 모델 ④체커 로 나눈다.
//==============================================================================
`timescale 1ns/1ps


//------------------------------------------------------------------------------
// 1. modulo-N 카운터 : 0, 1, ..., N-1, 0, 1, ...
//    oTC (terminal count) : 이번 에지에서 0 으로 넘어갈 예정임을 미리 알림 (조합)
//                           → 다음 단 카운터의 enable 로 연결하면 자릿수 올림이 된다
//------------------------------------------------------------------------------
module cnt_mod #(
    parameter int N     = 10,                       // 몇 진 카운터인가
    parameter int WIDTH = (N > 1) ? $clog2(N) : 1   // N 에서 폭을 유도
) (
    input  logic             iCLK,
    input  logic             iRST_N,
    input  logic             iEN,
    output logic [WIDTH-1:0] oCNT,
    output logic             oTC
);
    localparam logic [WIDTH-1:0] MAX = WIDTH'(N - 1);    // 마지막 값 (WIDTH 비트로 캐스팅)

    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N)  oCNT <= '0;
        else if (iEN) begin
            if (oCNT == MAX) oCNT <= '0;            // N-1 다음은 0
            else             oCNT <= oCNT + 1'b1;   // 1'b1 : 폭을 명시한 1
        end
    end

    always_comb begin
        oTC = iEN && (oCNT == MAX);
    end
endmodule

//  (참고) 업/다운 카운터 핵심 부분
//      else if (iEN) oCNT <= iUP ? oCNT + 1'b1 : oCNT - 1'b1;
//  (참고) 2^WIDTH 진 카운터는 MAX 비교 없이 oCNT + 1'b1 만 하면 자동 wrap


//------------------------------------------------------------------------------
// 2. SIPO (Serial In, Parallel Out) : 직렬 비트를 모아 병렬로
//    왼쪽 시프트 : 먼저 들어온 비트가 MSB 쪽으로 밀려 올라간다 (MSB first 수신)
//------------------------------------------------------------------------------
module shift_sipo #(
    parameter int WIDTH = 8
) (
    input  logic             iCLK,
    input  logic             iRST_N,
    input  logic             iEN,
    input  logic             iSER,
    output logic [WIDTH-1:0] oPAR
);
    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N)  oPAR <= '0;
        else if (iEN) oPAR <= {oPAR[WIDTH-2:0], iSER};  // 한 칸 왼쪽 + 새 비트
    end
endmodule


//------------------------------------------------------------------------------
// 3. PISO (Parallel In, Serial Out) : 병렬 값을 로드해서 한 비트씩 내보냄
//    MSB first 송신. 우선순위 : load > shift
//------------------------------------------------------------------------------
module shift_piso #(
    parameter int WIDTH = 8
) (
    input  logic             iCLK,
    input  logic             iRST_N,
    input  logic             iLOAD,
    input  logic             iEN,
    input  logic [WIDTH-1:0] iPAR,
    output logic             oSER
);
    logic [WIDTH-1:0] sreg;

    always_ff @(posedge iCLK or negedge iRST_N) begin
        if      (!iRST_N) sreg <= '0;
        else if (iLOAD)   sreg <= iPAR;
        else if (iEN)     sreg <= {sreg[WIDTH-2:0], 1'b0};  // 왼쪽으로 밀고 0 채움
    end

    assign oSER = sreg[WIDTH-1];        // 항상 MSB 를 내보냄
endmodule


//------------------------------------------------------------------------------
// 4. self-checking TB
//    - cnt_mod      : 기대값 모델로 매 사이클 비교
//    - PISO → SIPO  : 값을 보내고 받은 값이 같은지 비교 (loopback)
//------------------------------------------------------------------------------
module ex1_8;

    //==========================================================================
    // 파라미터·신호 선언
    //==========================================================================
    localparam int N     = 10;
    localparam int CW    = $clog2(N);
    localparam int SW    = 8;

    logic          clk = 1'b0;
    logic          rst_n;

    logic          cnt_en;
    logic [CW-1:0] cnt;
    logic          tc;

    logic          piso_load, sh_en;
    logic [SW-1:0] tx_data, rx_data;
    logic          ser;

    int            err_cnt = 0;
    int            chk_cnt = 0;

    //==========================================================================
    // DUT 인스턴스
    //==========================================================================
    cnt_mod #(
        .N (N)
    ) dut_cnt (
    /*  input   */  .iCLK   (clk   ),
    /*  input   */  .iRST_N (rst_n ),
    /*  input   */  .iEN    (cnt_en),
    /*  output  */  .oCNT   (cnt   ),
    /*  output  */  .oTC    (tc    )
    );

    shift_piso #(
        .WIDTH (SW)
    ) dut_piso (
    /*  input   */  .iCLK   (clk      ),
    /*  input   */  .iRST_N (rst_n    ),
    /*  input   */  .iLOAD  (piso_load),
    /*  input   */  .iEN    (sh_en    ),
    /*  input   */  .iPAR   (tx_data  ),
    /*  output  */  .oSER   (ser      )
    );

    shift_sipo #(
        .WIDTH (SW)
    ) dut_sipo (
    /*  input   */  .iCLK   (clk    ),
    /*  input   */  .iRST_N (rst_n  ),
    /*  input   */  .iEN    (sh_en  ),
    /*  input   */  .iSER   (ser    ),
    /*  output  */  .oPAR   (rx_data)
    );

    //==========================================================================
    // ① 클럭
    //==========================================================================
    always #5 clk = ~clk;

    //==========================================================================
    // ③ 기대값 모델 (카운터) — int 로 계산해서 폭 실수를 피한다
    //==========================================================================
    int exp_cnt;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)      exp_cnt <= 0;
        else if (cnt_en) exp_cnt <= (exp_cnt + 1) % N;
    end

    //==========================================================================
    // ④ 체커 (카운터) — 매 posedge 에서 "에지 직전 값" 을 비교
    //    - posedge 의 Active 단계에서는 cnt, exp_cnt 가 아직 NBA 갱신 전 → 둘 다 옛 값
    //    - cnt_en 은 negedge 에서만 바뀌므로 posedge 에서는 안정
    //    → 실행 순서와 무관하게 결과가 같다 (race-free)
    //    (negedge 에 체커를 두면 자극의 cnt_en 변경과 같은 시점이라 순서 경쟁이 생긴다)
    //==========================================================================
    always @(posedge clk) begin
        if (rst_n === 1'b1) begin
            chk_cnt++;
            if (cnt !== CW'(exp_cnt) || tc !== (cnt_en && exp_cnt == N - 1)) begin
                err_cnt++;
                $display("%t ERROR cnt=%0d exp=%0d tc=%b", $time, cnt, exp_cnt, tc);
            end
        end
    end

    //==========================================================================
    // ② 자극
    //==========================================================================
    initial begin
        rst_n     = 1'b0;
        cnt_en    = 1'b0;
        piso_load = 1'b0;
        sh_en     = 1'b0;
        tx_data   = '0;
        repeat (3) @(posedge clk);
        @(negedge clk) rst_n = 1'b1;

        //----------------------------------------------------------------------
        // 카운터 : 연속 25 사이클 (wrap 두 번) → 무작위 enable 50 사이클
        //----------------------------------------------------------------------
        cnt_en = 1'b1;
        repeat (25) @(negedge clk);
        repeat (50) begin
            cnt_en = $urandom_range(1, 0);
            @(negedge clk);
        end
        cnt_en = 1'b0;

        //----------------------------------------------------------------------
        // PISO → SIPO loopback : 무작위 값 5개
        //   사이클 0      : load=1  (PISO 에 값 적재, SIPO 는 멈춤)
        //   사이클 1..SW  : en=1    (SW 비트 전송)
        //   그 다음       : rx_data == tx_data 확인
        //----------------------------------------------------------------------
        repeat (5) begin
            @(negedge clk);
            tx_data   = $urandom_range(2**SW - 1, 0);
            piso_load = 1'b1;
            @(negedge clk);
            piso_load = 1'b0;
            sh_en     = 1'b1;
            repeat (SW) @(negedge clk);
            sh_en     = 1'b0;
            chk_cnt++;
            if (rx_data !== tx_data) begin
                err_cnt++;
                $display("%t ERROR loopback tx=%h rx=%h", $time, tx_data, rx_data);
            end else begin
                $display("%t loopback tx=%h rx=%h OK", $time, tx_data, rx_data);
            end
        end

        //----------------------------------------------------------------------
        // 결과
        //----------------------------------------------------------------------
        if (err_cnt == 0) $display("[ex1_8] PASS  checks=%0d", chk_cnt);
        else              $display("[ex1_8] FAIL  errors=%0d checks=%0d", err_cnt, chk_cnt);
        $finish;
    end

    initial begin
        $dumpfile("ex1_8.vcd");
        $dumpvars(0, ex1_8);
    end

    initial begin
        #100us;
        $display("[ex1_8] TIMEOUT");
        $finish;
    end

endmodule
