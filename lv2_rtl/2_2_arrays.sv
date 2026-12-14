//==============================================================================
// 파일 : 2_2_arrays.sv
// 주제 : [Lv.2 / 2-2] 배열 — packed 와 unpacked, 메모리(레지스터 파일) 패턴
// 실행 : xrun -sv 2_2_arrays.sv -top ex2_2
//------------------------------------------------------------------------------
// 핵심 요약
//   - packed   : 이름 "앞" 의 차원. logic [3:0][7:0] w; → 연속된 32비트 벡터.
//                벡터 연산(+, ==, 슬라이스, 연결)이 통째로 된다.
//   - unpacked : 이름 "뒤" 의 차원. logic [7:0] m [0:3]; → 8비트 원소 4개의 묶음.
//                메모리 / 레지스터 파일 표현. 통째 벡터 연산은 안 된다 (복사·비교는 됨).
//   - [4] 는 [0:3] 의 C 스타일 축약 (unpacked 에서만).
//   - 레지스터 파일 : always_ff 에서 mem[waddr] <= wdata, 읽기는 mem[raddr].
//   - 동적 배열 / queue / 연관 배열은 TB 전용 → Lv.3 에서 다룬다.
//==============================================================================
`timescale 1ns/1ps


//------------------------------------------------------------------------------
// 1. 선언 형태 정리 (읽는 순서)
//
//   logic [3:0][7:0] w;          packed 2차원 : 32비트. w[0] 은 [7:0] 바이트, w[3] 은 MSB 바이트
//                                 w[3][7] = 비트 31, w[0][0] = 비트 0
//
//   logic [7:0] ua [0:3];        unpacked 1차원 : 원소 4개, 원소 하나는 8비트
//   logic [7:0] ub [4];          위와 같다 ([4] == [0:3])
//
//   logic [1:0][7:0] mx [3];     혼합 : 16비트(2바이트) 원소 3개
//                                 mx[2]       : 16비트 원소
//                                 mx[2][1]    : 그 원소의 상위 바이트
//                                 mx[2][1][0] : 그 바이트의 비트 0
//
//   인덱스 순서 규칙 : unpacked(이름 뒤) 차원 먼저, 그 다음 packed(이름 앞) 차원.
//                      각 그룹 안에서는 왼쪽부터.
//
//   언제 무엇을 쓰나
//   | 용도                               | 선택                          |
//   |------------------------------------|-------------------------------|
//   | 바이트 단위로 쪼개 쓰는 버스·레지스터 | packed  [NBYTE-1:0][7:0]      |
//   | 메모리, 레지스터 파일, FIFO 저장소    | unpacked mem [DEPTH]          |
//   | 채널별 카운터 N 개                    | unpacked cnt [NCH]            |
//   | 통째로 비교/더하기/시프트 할 값       | packed                         |
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 2. packed 배열 활용 — byte enable 쓰기 + 바이트 순서 뒤집기(endian swap)
//
//    iWDATA[b] 처럼 바이트 단위 인덱스가 되므로 비트 계산 (b*8+7 : b*8) 이 필요 없다.
//    Verilog-2001 이었다면 : oREG[b*BYTE_W +: BYTE_W] <= iWDATA[b*BYTE_W +: BYTE_W];
//------------------------------------------------------------------------------
module byte_lane #(
    parameter int NBYTE  = 4,
    parameter int BYTE_W = 8
) (
    input  logic                         iCLK,
    input  logic                         iRST_N,
    input  logic [NBYTE-1:0]             iBE,        // 바이트별 쓰기 허가
    input  logic [NBYTE-1:0][BYTE_W-1:0] iWDATA,
    output logic [NBYTE-1:0][BYTE_W-1:0] oREG,
    output logic [NBYTE-1:0][BYTE_W-1:0] oSWAP       // oREG 의 바이트 순서 반대 (조합)
);
    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) begin
            oREG <= '0;                                 // packed 는 '0 한 번으로 전체 초기화
        end else begin
            for (int b = 0; b < NBYTE; b++) begin
                if (iBE[b])
                    oREG[b] <= iWDATA[b];               // iBE[b]=0 인 바이트는 유지
            end
        end
    end

    always_comb begin
        for (int b = 0; b < NBYTE; b++)
            oSWAP[b] = oREG[NBYTE-1-b];                 // 모든 b 에 대입 → 래치 없음
    end
endmodule


//------------------------------------------------------------------------------
// 3. unpacked 배열 활용 — 1W2R 레지스터 파일 (FF 기반)
//
//    구조
//      - 저장소   : logic [WIDTH-1:0] mem [DEPTH]  (DEPTH × WIDTH 개 FF)
//      - 쓰기     : 동기. iWE=1 이면 posedge 에 mem[iWADDR] <= iWDATA
//      - 읽기     : 비동기(조합) 2포트. 주소가 바뀌면 같은 사이클에 데이터가 나온다.
//
//    같은 사이클에 같은 주소를 쓰고 읽으면?
//      읽기는 조합이고, 쓰기는 posedge 에 반영된다 → 이번 사이클에는 "옛 값" 이 나온다.
//
//        cycle         :  N          N+1
//        iWE/iWADDR    :  1 / 3      0
//        iWDATA        :  5A5A       -
//        iRADDR0       :  3          3
//        oRDATA0       :  (옛 값)    5A5A
//
//      새 값이 바로 필요하면 bypass 를 추가한다 :
//        oRDATA0 = (iWE && iWADDR == iRADDR0) ? iWDATA : mem[iRADDR0];
//
//    리셋
//      - FF 로 만드는 작은 레지스터 파일은 for 루프로 전부 리셋한다.
//      - 큰 메모리(SRAM/BRAM)는 리셋이 없다 → 아래 4 절 참고.
//
//    DEPTH 가 2의 거듭제곱이 아니면 (예 6) 주소 6, 7 은 배열 밖이다.
//      4-state 배열 밖 읽기는 x, 쓰기는 무시된다. 설계에서는 주소 범위를 보장해야 한다.
//------------------------------------------------------------------------------
module regfile_1w2r #(
    parameter int DEPTH = 8,
    parameter int WIDTH = 16,
    parameter int AW    = (DEPTH > 1) ? $clog2(DEPTH) : 1
) (
    input  logic             iCLK,
    input  logic             iRST_N,
    input  logic             iWE,
    input  logic [AW-1:0]    iWADDR,
    input  logic [WIDTH-1:0] iWDATA,
    input  logic [AW-1:0]    iRADDR0,
    input  logic [AW-1:0]    iRADDR1,
    output logic [WIDTH-1:0] oRDATA0,
    output logic [WIDTH-1:0] oRDATA1
);
    logic [WIDTH-1:0] mem [DEPTH];      // [DEPTH] == [0:DEPTH-1]

    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) begin
            for (int i = 0; i < DEPTH; i++)
                mem[i] <= '0;           // 원소별 리셋
        end else if (iWE) begin
            mem[iWADDR] <= iWDATA;      // 변수 인덱스 쓰기 → 주소 디코더 + 원소별 enable
        end
    end

    always_comb begin
        oRDATA0 = mem[iRADDR0];         // 변수 인덱스 읽기 → DEPTH:1 MUX
        oRDATA1 = mem[iRADDR1];
    end
endmodule


//------------------------------------------------------------------------------
// 4. (참고) RAM 추론 패턴 — FPGA BRAM / ASIC SRAM 으로 바뀌게 하려면
//
//    module ram_sp #(parameter int DEPTH = 1024, parameter int WIDTH = 32,
//                    parameter int AW = $clog2(DEPTH)) (
//        input  logic             iCLK,
//        input  logic             iWE,
//        input  logic [AW-1:0]    iADDR,
//        input  logic [WIDTH-1:0] iWDATA,
//        output logic [WIDTH-1:0] oRDATA
//    );
//        logic [WIDTH-1:0] mem [DEPTH];
//        always_ff @(posedge iCLK) begin       // 리셋 없음 (메모리 셀은 리셋 핀이 없다)
//            if (iWE) mem[iADDR] <= iWDATA;
//            oRDATA <= mem[iADDR];             // 동기 읽기 → 1 사이클 지연
//        end
//    endmodule
//
//    - "모든 레지스터에 리셋" 규칙의 예외다. mem 에 리셋을 넣으면 BRAM 대신
//      DEPTH × WIDTH 개 FF 로 합성된다 (1024 × 32 = 32768 FF !).
//    - 읽기를 조합(비동기)으로 쓰면 FPGA 에서는 BRAM 이 아니라 분산 RAM(LUT) 이 된다.
//    - 리셋 후 메모리 내용이 x 라는 것을 TB / 상위 로직이 감안해야 한다.
//    - ASIC 에서는 보통 메모리 컴파일러가 만든 매크로를 인스턴스한다.
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 5. 자주 하는 실수 (나쁜 예 — 주석)
//
//   logic [7:0] ua [4];
//   ua = 32'h1020_3040;          // 에러 : unpacked 배열은 벡터가 아니다 → '{...} 로 대입
//   if (ua == 0) ...             // 에러 : 같은 모양의 배열끼리만 비교 가능
//   ua <<= 1;                    // 에러 : 시프트는 packed 에만
//
//   logic [7:0] mem [0:255];
//   always_comb rd = mem[addr];  // OK. 그러나 mem 이 크면 256:1 MUX — 면적·타이밍 주의
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// TB
//------------------------------------------------------------------------------
module ex2_2;

    //==========================================================================
    // 파라미터
    //==========================================================================
    localparam int RF_DEPTH = 8;
    localparam int RF_W     = 16;
    localparam int RF_AW    = $clog2(RF_DEPTH);
    localparam logic [RF_W-1:0] WR_BASE = 16'hA000;

    localparam int BL_N     = 4;
    localparam int BL_W     = 8;

    //==========================================================================
    // 문법 데모용 배열 (모듈 레벨에서 선언)
    //==========================================================================
    logic [3:0][7:0] w;                 // packed 2D : 32비트
    logic [7:0]      ua [0:3];          // unpacked
    logic [7:0]      ub [4];            // unpacked, C 스타일
    logic [7:0]      us [2];            // 슬라이스 받는 용도
    logic [1:0][7:0] mx [3];            // 혼합
    int              sum;

    //==========================================================================
    // DUT 신호
    //==========================================================================
    logic                 clk = 1'b0;
    logic                 rst_n;

    logic                 we;
    logic [RF_AW-1:0]     waddr, raddr0, raddr1;
    logic [RF_W-1:0]      wdata, rdata0, rdata1;
    logic [RF_W-1:0]      model [RF_DEPTH];     // 기대값 모델도 unpacked 배열

    logic [BL_N-1:0]            be;
    logic [BL_N-1:0][BL_W-1:0]  bwdata, breg, bswap;

    int                   err_cnt = 0;
    int                   chk_cnt = 0;

    //==========================================================================
    // DUT 인스턴스
    //==========================================================================
    regfile_1w2r #(
        .DEPTH (RF_DEPTH),
        .WIDTH (RF_W    )
    ) dut_rf (
    /*  input   */  .iCLK    (clk   ),
    /*  input   */  .iRST_N  (rst_n ),
    /*  input   */  .iWE     (we    ),
    /*  input   */  .iWADDR  (waddr ),
    /*  input   */  .iWDATA  (wdata ),
    /*  input   */  .iRADDR0 (raddr0),
    /*  input   */  .iRADDR1 (raddr1),
    /*  output  */  .oRDATA0 (rdata0),
    /*  output  */  .oRDATA1 (rdata1)
    );

    byte_lane #(
        .NBYTE  (BL_N),
        .BYTE_W (BL_W)
    ) dut_bl (
    /*  input   */  .iCLK   (clk   ),
    /*  input   */  .iRST_N (rst_n ),
    /*  input   */  .iBE    (be    ),
    /*  input   */  .iWDATA (bwdata),
    /*  output  */  .oREG   (breg  ),
    /*  output  */  .oSWAP  (bswap )
    );

    //==========================================================================
    // 클럭
    //==========================================================================
    always #5 clk = ~clk;

    //==========================================================================
    // 레지스터 파일 한 사이클 (task 는 2-3 에서 자세히)
    //   negedge 에서 구동 → #1 뒤 조합 읽기 값을 모델과 비교 (같은 프로세스, race 없음)
    //   → 모델 갱신 (DUT 는 다음 posedge 에 갱신되므로 순서가 맞는다)
    //==========================================================================
    task automatic rf_cycle(input logic             w_en,
                            input logic [RF_AW-1:0] wa,
                            input logic [RF_W-1:0]  wd,
                            input logic [RF_AW-1:0] ra0,
                            input logic [RF_AW-1:0] ra1);
        @(negedge clk);
        we     = w_en;
        waddr  = wa;
        wdata  = wd;
        raddr0 = ra0;
        raddr1 = ra1;
        #1;
        chk_cnt++;
        if (rdata0 !== model[ra0] || rdata1 !== model[ra1]) begin
            err_cnt++;
            $display("%t ERROR rf ra0=%0d rd0=%h exp=%h / ra1=%0d rd1=%h exp=%h",
                     $time, ra0, rdata0, model[ra0], ra1, rdata1, model[ra1]);
        end
        if (w_en) model[wa] = wd;
    endtask

    //==========================================================================
    // byte_lane : 다음 negedge 에서 결과 비교
    //==========================================================================
    task automatic bl_check(input logic [BL_N*BL_W-1:0] exp_reg,
                            input logic [BL_N*BL_W-1:0] exp_swap);
        chk_cnt++;
        $display("  be=%b wdata=%h -> reg=%h swap=%h", be, bwdata, breg, bswap);
        if (breg !== exp_reg || bswap !== exp_swap) begin
            err_cnt++;
            $display("%t ERROR byte_lane exp reg=%h swap=%h", $time, exp_reg, exp_swap);
        end
    endtask

    //==========================================================================
    // 자극
    //==========================================================================
    initial begin
        //----------------------------------------------------------------------
        // (A) 문법 데모 (시간 0, 클럭과 무관)
        //----------------------------------------------------------------------
        $display("--- packed ---");
        w = 32'hDDCC_BBAA;
        $display("w[0]=%h w[3]=%h w[1][3:0]=%h w[3][7]=%b w[2:1]=%h",
                 w[0], w[3], w[1][3:0], w[3][7], w[2:1]);
                                        // w[0]=aa w[3]=dd w[1][3:0]=b w[3][7]=1 w[2:1]=ccbb
        $display("$bits=%0d $dimensions=%0d $size=%0d $size(w,2)=%0d $left=%0d $right=%0d",
                 $bits(w), $dimensions(w), $size(w), $size(w, 2), $left(w), $right(w));
                                        // $bits=32 $dimensions=2 $size=4 $size(w,2)=8 $left=3 $right=0
        if (w[2:1] !== 16'hCCBB) begin err_cnt++; $display("ERROR packed slice"); end
        chk_cnt++;

        w = {8'h44, 8'h33, 8'h22, 8'h11};               // packed 는 연결 { } 로 대입
        w[0] = w[0] + 8'h01;                            // 원소 하나에 산술
        $display("w=%h", w);                            // w=44332212
        if (w !== 32'h4433_2212) begin err_cnt++; $display("ERROR packed elem"); end
        chk_cnt++;

        $display("--- unpacked ---");
        ua = '{8'h10, 8'h20, 8'h30, 8'h40};             // 배열 리터럴 : 순서대로 ua[0], ua[1], ...
        $display("ua[0]=%h ua[3]=%h $size=%0d $left=%0d $right=%0d $dimensions=%0d",
                 ua[0], ua[3], $size(ua), $left(ua), $right(ua), $dimensions(ua));
                                        // ua[0]=10 ua[3]=40 $size=4 $left=0 $right=3 $dimensions=2

        sum = 0;
        foreach (ua[i]) sum += ua[i];                   // foreach : 인덱스 범위를 알아서 돈다
        $display("sum=%0d", sum);                       // sum=160 (0x10+0x20+0x30+0x40)
        if (sum != 160) begin err_cnt++; $display("ERROR foreach sum"); end
        chk_cnt++;

        ub = ua;                                        // 같은 모양이면 통째 복사 가능
        $display("ub==ua : %b", ub == ua);              // 1
        if (ub != ua) begin err_cnt++; $display("ERROR array copy"); end
        chk_cnt++;

        ub[1] = 8'h99;
        $display("ub[1]=99, ub==ua : %b", ub == ua);    // 0
        if (ub == ua) begin err_cnt++; $display("ERROR array compare"); end
        chk_cnt++;

        us = ua[1:2];                                   // unpacked 슬라이스 → 원소 2개
        $display("us = %h %h", us[0], us[1]);           // us = 20 30
        if (us[0] !== 8'h20 || us[1] !== 8'h30) begin err_cnt++; $display("ERROR slice"); end
        chk_cnt++;

        ub = '{default: 8'hFF};                         // 모든 원소를 같은 값으로
        $display("default : %h %h %h %h", ub[0], ub[1], ub[2], ub[3]);    // ff ff ff ff
        ub = '{4{8'h55}};                               // 반복 패턴
        $display("replicate : %h %h %h %h", ub[0], ub[1], ub[2], ub[3]);  // 55 55 55 55

        for (int i = 0; i < $size(ub); i++)             // for + $size : 크기를 하드코딩하지 않는다
            ub[i] = 8'(i * 3);
        $display("for : %0d %0d %0d %0d", ub[0], ub[1], ub[2], ub[3]);    // 0 3 6 9

        $display("--- mixed ---");
        mx = '{default: '0};
        mx[2] = 16'hBEEF;                               // 원소 하나 = 16비트 packed
        $display("mx[2]=%h mx[2][1]=%h mx[2][0][3:0]=%h $dimensions=%0d $size=%0d $size(mx,2)=%0d $size(mx,3)=%0d",
                 mx[2], mx[2][1], mx[2][0][3:0], $dimensions(mx), $size(mx), $size(mx, 2), $size(mx, 3));
                                        // mx[2]=beef mx[2][1]=be mx[2][0][3:0]=f $dimensions=3 $size=3 $size(mx,2)=2 $size(mx,3)=8
        if (mx[2][1] !== 8'hBE) begin err_cnt++; $display("ERROR mixed index"); end
        chk_cnt++;

        //----------------------------------------------------------------------
        // (B) 리셋
        //----------------------------------------------------------------------
        rst_n  = 1'b0;
        we     = 1'b0;
        waddr  = '0;
        wdata  = '0;
        raddr0 = '0;
        raddr1 = '0;
        be     = '0;
        bwdata = '0;
        model  = '{default: '0};                        // 모델도 리셋 값으로
        repeat (2) @(posedge clk);
        @(negedge clk) rst_n = 1'b1;

        //----------------------------------------------------------------------
        // (C) 레지스터 파일
        //----------------------------------------------------------------------
        $display("--- regfile ---");
        // C-1 리셋 직후 전부 0
        for (int i = 0; i < RF_DEPTH; i++)
            rf_cycle(1'b0, '0, '0, RF_AW'(i), RF_AW'(RF_DEPTH - 1 - i));

        // C-2 전 주소 쓰기 (A000 | i). 쓰는 주소를 같은 사이클에 읽으면 옛 값(0) → 모델과 일치
        for (int i = 0; i < RF_DEPTH; i++)
            rf_cycle(1'b1, RF_AW'(i), WR_BASE | RF_W'(i), RF_AW'(i), '0);

        // C-3 전 주소 읽기
        for (int i = 0; i < RF_DEPTH; i++)
            rf_cycle(1'b0, '0, '0, RF_AW'(i), RF_AW'((i + 1) % RF_DEPTH));
        $display("after write : mem[0]=%h mem[7]=%h", model[0], model[RF_DEPTH-1]);
                                        // mem[0]=a000 mem[7]=a007

        // C-4 같은 사이클 쓰기·읽기 (read-before-write 확인)
        rf_cycle(1'b1, RF_AW'(3), 16'h5A5A, RF_AW'(3), RF_AW'(3));
        $display("write 5a5a @3, same cycle read : %h", rdata0);  // a003 (옛 값)
        rf_cycle(1'b0, '0, '0, RF_AW'(3), RF_AW'(3));
        $display("next cycle read               : %h", rdata0);  // 5a5a

        // C-5 무작위 40 사이클 (매 사이클 쓰기/읽기 주소 변경 → 최악 조건)
        repeat (40)
            rf_cycle($urandom_range(1, 0), RF_AW'($urandom), RF_W'($urandom),
                     RF_AW'($urandom), RF_AW'($urandom));
        @(negedge clk) we = 1'b0;

        //----------------------------------------------------------------------
        // (D) byte_lane : negedge 에서 구동 → 다음 negedge 에서 확인
        //----------------------------------------------------------------------
        $display("--- byte_lane ---");
        bl_check(32'h0000_0000, 32'h0000_0000);          // 리셋 값

        be = 4'b0101; bwdata = 32'h4433_2211;
        @(negedge clk);
        bl_check(32'h0033_0011, 32'h1100_3300);          // 바이트 0, 2 만 씀
                                        // be=0101 wdata=44332211 -> reg=00330011 swap=11003300
        be = 4'b1000; bwdata = 32'hDDCC_BBAA;
        @(negedge clk);
        bl_check(32'hDD33_0011, 32'h1100_33DD);          // 바이트 3 만 씀
                                        // be=1000 wdata=ddccbbaa -> reg=dd330011 swap=110033dd
        be = 4'b1111; bwdata = 32'h1234_5678;
        @(negedge clk);
        bl_check(32'h1234_5678, 32'h7856_3412);          // 전체 쓰기
                                        // be=1111 wdata=12345678 -> reg=12345678 swap=78563412
        be = 4'b0000; bwdata = 32'hFFFF_FFFF;
        @(negedge clk);
        bl_check(32'h1234_5678, 32'h7856_3412);          // be=0 → 유지
                                        // be=0000 wdata=ffffffff -> reg=12345678 swap=78563412

        //----------------------------------------------------------------------
        // 결과
        //----------------------------------------------------------------------
        if (err_cnt == 0) $display("[ex2_2] PASS  checks=%0d", chk_cnt);
        else              $display("[ex2_2] FAIL  errors=%0d checks=%0d", err_cnt, chk_cnt);
        $finish;
    end

    initial begin
        #100us;
        $display("[ex2_2] TIMEOUT");
        $finish;
    end

endmodule
