//==============================================================================
// 파일 : 1_6_seq.sv
// 주제 : [Lv.1 / 1-6] 순차논리 1 — always_ff 와 리셋
// 실행 : xrun -sv 1_6_seq.sv -top ex1_6
//------------------------------------------------------------------------------
// 핵심 요약
//   - 플립플롭은 always_ff 로 쓰고, 안에서는 non-blocking '<=' 만 쓴다.
//   - 비동기 리셋 : 민감도 목록에 negedge iRST_N, 블록의 "첫 if" 에서 처리.
//   - 동기 리셋   : 민감도 목록은 posedge iCLK 만, 리셋도 클럭 에지에서 반영.
//   - always_ff 에서 else 가 없으면 "값 유지" (정상). 조합 블록의 래치와 다르다.
//   - 한 변수는 한 always_ff 에서만 대입한다.
//==============================================================================
`timescale 1ns/1ps


//------------------------------------------------------------------------------
// 1. 비동기 리셋 D 플립플롭 (가장 많이 쓰는 형태)
//    iRST_N 이 0 이 되는 "즉시" oQ = 0. 클럭을 기다리지 않는다.
//------------------------------------------------------------------------------
module dff_async #(
    parameter int WIDTH = 8
) (
    input  logic             iCLK,
    input  logic             iRST_N,
    input  logic [WIDTH-1:0] iD,
    output logic [WIDTH-1:0] oQ
);
    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) oQ <= '0;      // ← 반드시 첫 if. 형태가 다르면 합성 툴이
        else         oQ <= iD;      //   비동기 리셋 FF 로 인식하지 못한다.
    end
endmodule


//------------------------------------------------------------------------------
// 2. 동기 리셋 D 플립플롭
//    iRST_N 이 0 이어도 다음 상승 에지가 와야 oQ = 0.
//    하드웨어로는 "D 입력 앞의 AND/MUX" 다. (리셋 핀 없는 FF 사용)
//------------------------------------------------------------------------------
module dff_sync #(
    parameter int WIDTH = 8
) (
    input  logic             iCLK,
    input  logic             iRST_N,
    input  logic [WIDTH-1:0] iD,
    output logic [WIDTH-1:0] oQ
);
    always_ff @(posedge iCLK) begin     // 민감도에 리셋 없음
        if (!iRST_N) oQ <= '0;
        else         oQ <= iD;
    end
endmodule


//------------------------------------------------------------------------------
// 3. enable / load 가 있는 레지스터 — if 순서 = 우선순위
//------------------------------------------------------------------------------
module reg_en #(
    parameter int WIDTH = 8
) (
    input  logic             iCLK,
    input  logic             iRST_N,
    input  logic             iCLR,      // 동기 클리어
    input  logic             iEN,
    input  logic [WIDTH-1:0] iD,
    output logic [WIDTH-1:0] oQ
);
    always_ff @(posedge iCLK or negedge iRST_N) begin
        if      (!iRST_N) oQ <= '0;     // 1순위 : 비동기 리셋
        else if (iCLR)    oQ <= '0;     // 2순위 : 동기 클리어
        else if (iEN)     oQ <= iD;     // 3순위 : 로드
        // else 없음 → oQ 유지. (FF + 피드백 MUX 또는 clock-enable FF 로 합성)
    end
endmodule


//------------------------------------------------------------------------------
// 4. 2-process 스타일 : 다음 값 계산(조합) + 저장(순차) 를 분리
//    로직이 복잡해질수록 읽기 좋다. FSM 에서 주로 쓴다 (Lv.2).
//------------------------------------------------------------------------------
module reg_en_2p #(
    parameter int WIDTH = 8
) (
    input  logic             iCLK,
    input  logic             iRST_N,
    input  logic             iCLR,
    input  logic             iEN,
    input  logic [WIDTH-1:0] iD,
    output logic [WIDTH-1:0] oQ
);
    logic [WIDTH-1:0] q_nxt;            // 다음 값 (조합)

    always_comb begin
        q_nxt = oQ;                     // 기본 : 유지
        if      (iCLR) q_nxt = '0;
        else if (iEN)  q_nxt = iD;
    end

    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) oQ <= '0;
        else         oQ <= q_nxt;
    end
endmodule


//------------------------------------------------------------------------------
// 5. 상승 에지 검출 : 입력이 0→1 로 바뀐 사이클에 1 클럭 펄스
//    주의 : iD 가 이 클럭 도메인 신호여야 한다.
//           다른 클럭/비동기 입력이면 먼저 2-FF 동기화기를 거쳐야 한다 (CDC).
//------------------------------------------------------------------------------
module edge_det (
    input  logic iCLK,
    input  logic iRST_N,
    input  logic iD,
    output logic oRISE
);
    logic d_q;                          // 한 클럭 전 iD

    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) d_q <= 1'b0;
        else         d_q <= iD;
    end

    assign oRISE = iD & ~d_q;           // 지금 1, 직전 0
endmodule


//------------------------------------------------------------------------------
// 6. 리셋 동기화기 (async assert, sync deassert)
//    - 리셋 "걸기" 는 즉시 (비동기)
//    - 리셋 "풀기" 는 클럭에 맞춰 2 클럭 뒤 (동기)
//    리셋 해제가 클럭 에지 근처에서 일어나면 FF 마다 해제 시점이 달라져
//    (recovery/removal 위반) 일부만 리셋이 풀리는 문제가 생긴다. 이를 막는다.
//
//    iRST_N   ‾‾‾‾\______________/‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾
//    meta     ‾‾‾‾\________________________/‾‾‾‾‾‾‾‾‾‾  (첫 에지에서 1)
//    oRST_N   ‾‾‾‾\__________________________________/‾  (둘째 에지에서 1)
//------------------------------------------------------------------------------
module rst_sync (
    input  logic iCLK,
    input  logic iRST_N,                // 비동기 원본 리셋
    output logic oRST_N                 // 이 클럭 도메인에서 쓸 리셋
);
    logic meta;

    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) begin
            meta   <= 1'b0;
            oRST_N <= 1'b0;
        end else begin
            meta   <= 1'b1;
            oRST_N <= meta;
        end
    end
endmodule


//------------------------------------------------------------------------------
// 7. 하지 말 것
//
//   (a) 리셋 값 없는 제어 레지스터 : 시뮬에서 x, 실제 칩에서는 랜덤 값
//       → 데이터 경로(파이프라인 데이터)는 리셋 생략 가능, 제어 신호(valid, state)는 필수
//
//   (b) 같은 변수를 두 always_ff 에서 대입 : 다중 driver → 컴파일 에러
//
//   (c) always_ff 안에서 blocking '=' : 1-7 에서 이유를 다룬다
//
//   (d) 클럭으로 데이터 신호를 쓰기 : always_ff @(posedge some_data)
//       → 클럭 트리가 아닌 신호가 클럭이 됨, 타이밍 분석 불가
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// TB : 비동기 리셋 vs 동기 리셋 차이, enable 동작, 에지 검출, 리셋 동기화기
//------------------------------------------------------------------------------
module ex1_6;

    logic       clk = 1'b0;
    logic       rst_n;
    logic       clr, en, din;
    logic [7:0] d;
    logic [7:0] q_async, q_sync, q_en, q_en2p;
    logic       rise, rst_n_sync;

    always #5 clk = ~clk;

    dff_async u_async (
    /*  input   */  .iCLK   (clk    ),
    /*  input   */  .iRST_N (rst_n  ),
    /*  input   */  .iD     (d      ),
    /*  output  */  .oQ     (q_async)
    );
    dff_sync  u_sync  (
    /*  input   */  .iCLK   (clk   ),
    /*  input   */  .iRST_N (rst_n ),
    /*  input   */  .iD     (d     ),
    /*  output  */  .oQ     (q_sync)
    );

    reg_en u_en (
    /*  input   */  .iCLK   (clk  ),
    /*  input   */  .iRST_N (rst_n),
    /*  input   */  .iCLR   (clr  ),
    /*  input   */  .iEN    (en   ),
    /*  input   */  .iD     (d    ),
    /*  output  */  .oQ     (q_en )
    );

    reg_en_2p u_en2p (
    /*  input   */  .iCLK   (clk   ),
    /*  input   */  .iRST_N (rst_n ),
    /*  input   */  .iCLR   (clr   ),
    /*  input   */  .iEN    (en    ),
    /*  input   */  .iD     (d     ),
    /*  output  */  .oQ     (q_en2p)
    );

    edge_det u_edge (
    /*  input   */  .iCLK   (clk  ),
    /*  input   */  .iRST_N (rst_n),
    /*  input   */  .iD     (din  ),
    /*  output  */  .oRISE  (rise )
    );

    rst_sync u_rsync (
    /*  input   */  .iCLK   (clk       ),
    /*  input   */  .iRST_N (rst_n     ),
    /*  output  */  .oRST_N (rst_n_sync)
    );

    // 매 하강 에지마다 상태 출력
    always @(negedge clk)
        $display("%5t | rst_n=%b clr=%b en=%b d=%h din=%b | async=%h sync=%h en=%h en2p=%h rise=%b rst_sync=%b",
                 $time, rst_n, clr, en, d, din, q_async, q_sync, q_en, q_en2p, rise, rst_n_sync);

    initial begin
        rst_n = 1'b0;
        clr   = 1'b0;
        en    = 1'b0;
        din   = 1'b0;
        d     = 8'h00;
        repeat (2) @(negedge clk);
        rst_n = 1'b1;                       // 리셋 해제 → rst_sync 는 2클럭 뒤 1

        // 데이터 넣기
        @(negedge clk) d = 8'hA1; en = 1'b1;
        @(negedge clk) d = 8'hB2;
        @(negedge clk) d = 8'hC3; en = 1'b0;    // en=0 → q_en 유지(B2)
        @(negedge clk) clr = 1'b1;              // 동기 클리어
        @(negedge clk) clr = 1'b0; din = 1'b1;  // din 0→1 → 다음 사이클 rise=1
        @(negedge clk);
        @(negedge clk) din = 1'b0;

        // 비동기 리셋을 사이클 중간에 건다
        @(negedge clk);
        #2 rst_n = 1'b0;
        #1;
        $display("%5t | 리셋 직후 : async=%h (즉시 0)  sync=%h (아직 유지, 다음 에지에 0)",
                 $time, q_async, q_sync);
        @(negedge clk);
        rst_n = 1'b1;
        repeat (3) @(negedge clk);

        $finish;
    end

endmodule
