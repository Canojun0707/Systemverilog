//==============================================================================
// 파일 : 7_3_uart_uvm_env.sv
// 주제 : [Lv.7 / 7-3] 검증 환경 구축 : uart_top 용 UVM 환경 (agent 2 개 + scoreboard + coverage + SVA)
// 실행 : xrun -sv -uvm 7_3_uart_uvm_env.sv -top tb_top +UVM_TESTNAME=uart_random_test -svseed random
//        (xsim) xvlog -sv -L uvm 7_3_uart_uvm_env.sv
//               xelab tb_top -L uvm -s tb_top -debug typical   (UVM 관련 에러가 나면 -relax 추가)
//               xsim tb_top -R --testplusarg UVM_TESTNAME=uart_random_test -sv_seed 7
//        테스트 : uart_basic_test(기본값) / uart_random_test / uart_b2b_test / uart_ferr_test
//                 / uart_baud_var_test / uart_overrun_test        (+DUMP 를 주면 VCD 덤프)
//------------------------------------------------------------------------------
// 핵심 요약
//   - 7_1_uart_verif_plan.md 의 "기능 → 테스트 → 체크 → 커버리지" 를 그대로 클래스로 옮긴 파일.
//   - DUT 는 7_2_uart_rtl.sv 의 uart_top (복사본, 동작 동일). 이 파일 하나로 컴파일된다.
//   - agent 2 개 : (1) 시스템 쪽 valid/ready agent  : TX 바이트 구동 + RX ready 구동 + 두 방향 모니터
//                  (2) 직렬 라인 agent              : iRXD 에 프레임 주입(보오 오차/framing error/break/글리치)
//                                                     + oTXD 를 클럭 단위로 디코드하는 모니터
//   - scoreboard : TX(시스템→라인), RX(라인→시스템), loopback(시스템→시스템) 세 경로를 큐로 순서 비교.
//                  overrun 은 "몇 번 났는가" 를 테스트가 독립적으로 예측(cfg.exp_ovr)해서 비교한다.
//   - coverage   : 검증 계획 4 절의 covergroup (data, ferr, baud scale × 경계값, gap, ready wait, loopback).
//   - SVA        : bind 로 uart_top 에 부착 (C4 valid 유지, C6 리셋 값, C7 loopback 중 oTXD=1).
//   - 라인 드라이버는 클럭과 무관한 #지연으로 iRXD 를 바꾼다 → 실제처럼 비동기 (2-flop 동기화기의 존재 이유).
//==============================================================================
`timescale 1ns/1ps
`include "uvm_macros.svh"


//------------------------------------------------------------------------------
// 0. 환경 구조
//
//   tb_top
//   ├─ uart_sys_if ─────────┐                     ┌──────── uart_line_if
//   │                       ▼                     ▼
//   │              dut (uart_top) + u_sva (bind SVA)
//   │
//   └─ uvm_test_top (uart_*_test)
//       └─ env (uart_env)
//           ├─ sys_agt  (uart_sys_agent)
//           │   ├─ sqr / drv : TX valid·data 구동, RX ready 구동(cfg 로 대기 사이클 랜덤)
//           │   └─ mon       : ap_tx (TX 핸드셰이크), ap_rx (RX 핸드셰이크 / overrun 펄스)
//           ├─ line_agt (uart_line_agent)
//           │   ├─ sqr / drv : iRXD 에 프레임 주입. 주입 "시작" 시 ap_rx_line 으로 기대값 발행
//           │   └─ mon       : oTXD 디코드 → ap_tx_line (비트 폭도 검사 : C3)
//           ├─ scb (uart_scoreboard)  : 4 개 스트림을 받아 순서 비교 (C1, C2, C5, C8)
//           └─ cov (uart_coverage)    : 같은 4 개 스트림으로 covergroup sample
//
//   데이터 흐름 (TLM)
//     sys_agt.ap_tx      ──▶ scb.tx_sys_imp  : loopback=0 → exp_tx_q, loopback=1 → exp_rx_q
//     line_agt.ap_tx_line──▶ scb.tx_line_imp : exp_tx_q 와 비교
//     line_agt.ap_rx_line──▶ scb.rx_line_imp : exp_rx_q 에 {ferr 기대, data} 추가
//     sys_agt.ap_rx      ──▶ scb.rx_sys_imp  : exp_rx_q 와 비교 (OVR 이면 버려진 바이트 제거)
//     (모든 ap 는 cov 에도 연결)
//
//   왜 기대값을 "주입 시작" 에 발행하나
//     DUT 는 stop 비트 중앙(9.5 비트)에서 바이트를 내놓는다. 라인 드라이버가 프레임을 끝까지(10 비트)
//     보내고 나서 발행하면, ready 가 항상 1 인 경우 실제값이 기대값보다 먼저 scoreboard 에 도착한다.
//     시작 시점에 발행하면 "기대값이 항상 먼저" 가 보장되어 scoreboard 가 단순해진다.
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 1. DUT : lv7_project/7_2_uart_rtl.sv 에서 복사 (주석 축약, 동작 동일)
//    구조 설명, CDC 근거, 타이밍 표는 원본 파일 2~6 절을 본다.
//------------------------------------------------------------------------------
module uart_baud_gen #(
    parameter int OS_DIV = 4
) (
    input  logic iCLK,
    input  logic iRST_N,
    output logic oTICK
);
    localparam int DW = (OS_DIV > 1) ? $clog2(OS_DIV) : 1;

    logic [DW-1:0] div_cnt;

    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) begin
            div_cnt <= '0;
            oTICK   <= 1'b0;
        end else if (div_cnt == DW'(OS_DIV - 1)) begin
            div_cnt <= '0;
            oTICK   <= 1'b1;
        end else begin
            div_cnt <= div_cnt + 1'b1;
            oTICK   <= 1'b0;
        end
    end
endmodule

module uart_tx #(
    parameter int DATA_W  = 8,
    parameter int OS_RATE = 16
) (
    input  logic              iCLK,
    input  logic              iRST_N,
    input  logic              iTICK,
    input  logic              iVALID,
    input  logic [DATA_W-1:0] iDATA,
    output logic              oREADY,
    output logic              oBUSY,
    output logic              oTXD
);
    localparam int TW = $clog2(OS_RATE);
    localparam int BW = (DATA_W > 1) ? $clog2(DATA_W) : 1;

    typedef enum logic [1:0] {
        T_IDLE  = 2'd0,
        T_START = 2'd1,
        T_DATA  = 2'd2,
        T_STOP  = 2'd3
    } tx_state_t;

    tx_state_t         state;
    logic [TW-1:0]     tick_cnt;
    logic [BW-1:0]     bit_cnt;
    logic [DATA_W-1:0] thr, tsr;
    logic              thr_full;
    logic              fire, bit_end, load;

    assign oREADY  = !thr_full;
    assign fire    = iVALID && !thr_full;
    assign bit_end = iTICK && (tick_cnt == TW'(OS_RATE - 1));
    assign load    = thr_full && (((state == T_IDLE) && iTICK) ||
                                  ((state == T_STOP) && bit_end));
    assign oBUSY   = thr_full || (state != T_IDLE);

    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) begin
            thr      <= '0;
            thr_full <= 1'b0;
        end else if (fire) begin
            thr      <= iDATA;
            thr_full <= 1'b1;
        end else if (load) begin
            thr_full <= 1'b0;
        end
    end

    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) begin
            state    <= T_IDLE;
            tick_cnt <= '0;
            bit_cnt  <= '0;
            tsr      <= '0;
        end else begin
            case (state)
                T_IDLE: begin
                    if (load) begin
                        tsr      <= thr;
                        tick_cnt <= '0;
                        state    <= T_START;
                    end
                end
                T_START: begin
                    if (bit_end) begin
                        tick_cnt <= '0;
                        bit_cnt  <= '0;
                        state    <= T_DATA;
                    end else if (iTICK) begin
                        tick_cnt <= tick_cnt + 1'b1;
                    end
                end
                T_DATA: begin
                    if (bit_end) begin
                        tick_cnt <= '0;
                        tsr      <= tsr >> 1;
                        if (bit_cnt == BW'(DATA_W - 1)) state   <= T_STOP;
                        else                            bit_cnt <= bit_cnt + 1'b1;
                    end else if (iTICK) begin
                        tick_cnt <= tick_cnt + 1'b1;
                    end
                end
                T_STOP: begin
                    if (bit_end) begin
                        tick_cnt <= '0;
                        if (load) begin
                            tsr   <= thr;
                            state <= T_START;
                        end else begin
                            state <= T_IDLE;
                        end
                    end else if (iTICK) begin
                        tick_cnt <= tick_cnt + 1'b1;
                    end
                end
                default: state <= T_IDLE;
            endcase
        end
    end

    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) begin
            oTXD <= 1'b1;
        end else begin
            case (state)
                T_START: oTXD <= 1'b0;
                T_DATA : oTXD <= tsr[0];
                default: oTXD <= 1'b1;
            endcase
        end
    end
endmodule

module uart_rx #(
    parameter int DATA_W  = 8,
    parameter int OS_RATE = 16
) (
    input  logic              iCLK,
    input  logic              iRST_N,
    input  logic              iTICK,
    input  logic              iRXD,
    output logic              oVALID,
    output logic [DATA_W-1:0] oDATA,
    output logic              oFERR,
    input  logic              iREADY,
    output logic              oOVR
);
    localparam int TW = $clog2(OS_RATE);
    localparam int BW = (DATA_W > 1) ? $clog2(DATA_W) : 1;

    typedef enum logic [2:0] {
        R_IDLE  = 3'd0,
        R_START = 3'd1,
        R_DATA  = 3'd2,
        R_STOP  = 3'd3,
        R_BREAK = 3'd4
    } rx_state_t;

    (* ASYNC_REG = "TRUE" *) logic rxd_meta;
    (* ASYNC_REG = "TRUE" *) logic rxd_sync;

    rx_state_t         state;
    logic [TW-1:0]     tick_cnt;
    logic [BW-1:0]     bit_cnt;
    logic [DATA_W-1:0] shreg;
    logic              stop_sample;

    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) begin
            rxd_meta <= 1'b1;
            rxd_sync <= 1'b1;
        end else begin
            rxd_meta <= iRXD;
            rxd_sync <= rxd_meta;
        end
    end

    assign stop_sample = (state == R_STOP) && iTICK && (tick_cnt == TW'(OS_RATE - 1));

    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) begin
            state    <= R_IDLE;
            tick_cnt <= '0;
            bit_cnt  <= '0;
            shreg    <= '0;
        end else begin
            case (state)
                R_IDLE: begin
                    if (iTICK && !rxd_sync) begin
                        tick_cnt <= '0;
                        state    <= R_START;
                    end
                end
                R_START: begin
                    if (iTICK) begin
                        if (tick_cnt == TW'(OS_RATE/2 - 1)) begin
                            tick_cnt <= '0;
                            bit_cnt  <= '0;
                            if (rxd_sync) state <= R_IDLE;
                            else          state <= R_DATA;
                        end else begin
                            tick_cnt <= tick_cnt + 1'b1;
                        end
                    end
                end
                R_DATA: begin
                    if (iTICK) begin
                        if (tick_cnt == TW'(OS_RATE - 1)) begin
                            tick_cnt <= '0;
                            shreg    <= {rxd_sync, shreg[DATA_W-1:1]};
                            if (bit_cnt == BW'(DATA_W - 1)) state   <= R_STOP;
                            else                            bit_cnt <= bit_cnt + 1'b1;
                        end else begin
                            tick_cnt <= tick_cnt + 1'b1;
                        end
                    end
                end
                R_STOP: begin
                    if (iTICK) begin
                        if (tick_cnt == TW'(OS_RATE - 1)) begin
                            tick_cnt <= '0;
                            if (rxd_sync) state <= R_IDLE;
                            else          state <= R_BREAK;
                        end else begin
                            tick_cnt <= tick_cnt + 1'b1;
                        end
                    end
                end
                R_BREAK: begin
                    if (rxd_sync) state <= R_IDLE;
                end
                default: state <= R_IDLE;
            endcase
        end
    end

    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) begin
            oVALID <= 1'b0;
            oDATA  <= '0;
            oFERR  <= 1'b0;
            oOVR   <= 1'b0;
        end else begin
            oOVR <= 1'b0;
            if (oVALID && iREADY) oVALID <= 1'b0;
            if (stop_sample) begin
                if (!oVALID || iREADY) begin
                    oVALID <= 1'b1;
                    oDATA  <= shreg;
                    oFERR  <= !rxd_sync;
                end else begin
                    oOVR   <= 1'b1;
                end
            end
        end
    end
endmodule

module uart_top #(
    parameter int CLK_HZ = 100_000_000,
    parameter int BAUD   = 1_562_500,
    parameter int DATA_W = 8
) (
    input  logic              iCLK,
    input  logic              iRST_N,
    input  logic              iLOOPBACK,
    input  logic              iTX_VALID,
    input  logic [DATA_W-1:0] iTX_DATA,
    output logic              oTX_READY,
    output logic              oTX_BUSY,
    output logic              oRX_VALID,
    output logic [DATA_W-1:0] oRX_DATA,
    output logic              oRX_FERR,
    output logic              oRX_OVR,
    input  logic              iRX_READY,
    output logic              oTXD,
    input  logic              iRXD
);
    localparam int OS_RATE = 16;
    localparam int OS_DIV  = (CLK_HZ + (OS_RATE * BAUD) / 2) / (OS_RATE * BAUD);

    logic tick;
    logic tx_line;
    logic rx_line;

    uart_baud_gen #(
        .OS_DIV (OS_DIV)
    ) u_baud (
    /*  input   */  .iCLK   (iCLK  ),
    /*  input   */  .iRST_N (iRST_N),
    /*  output  */  .oTICK  (tick  )
    );

    uart_tx #(
        .DATA_W  (DATA_W ),
        .OS_RATE (OS_RATE)
    ) u_tx (
    /*  input   */  .iCLK    (iCLK     ),
    /*  input   */  .iRST_N  (iRST_N   ),
    /*  input   */  .iTICK   (tick     ),
    /*  input   */  .iVALID  (iTX_VALID),
    /*  input   */  .iDATA   (iTX_DATA ),
    /*  output  */  .oREADY  (oTX_READY),
    /*  output  */  .oBUSY   (oTX_BUSY ),
    /*  output  */  .oTXD    (tx_line  )
    );

    assign rx_line = iLOOPBACK ? tx_line : iRXD;
    assign oTXD    = iLOOPBACK ? 1'b1    : tx_line;

    uart_rx #(
        .DATA_W  (DATA_W ),
        .OS_RATE (OS_RATE)
    ) u_rx (
    /*  input   */  .iCLK    (iCLK     ),
    /*  input   */  .iRST_N  (iRST_N   ),
    /*  input   */  .iTICK   (tick     ),
    /*  input   */  .iRXD    (rx_line  ),
    /*  output  */  .oVALID  (oRX_VALID),
    /*  output  */  .oDATA   (oRX_DATA ),
    /*  output  */  .oFERR   (oRX_FERR ),
    /*  input   */  .iREADY  (iRX_READY),
    /*  output  */  .oOVR    (oRX_OVR  )
    );
endmodule


//------------------------------------------------------------------------------
// 2. 파라미터 package
//    - TB 는 명세에서 값을 다시 계산한다 (dut.OS_DIV 를 계층 참조로 베끼지 않음 : 7_2 와 같은 원칙).
//      RTL 의 분주 공식이 틀렸다면 TB 의 비트 폭 검사(C3)가 그것을 잡아야 하기 때문이다.
//    - 이름을 UART_ 로 시작 : uvm_pkg::* 와 함께 wildcard import 해도 충돌 없음.
//------------------------------------------------------------------------------
package uart_params_pkg;
    localparam int  UART_CLK_HZ     = 100_000_000;
    localparam int  UART_BAUD       = 1_562_500;
    localparam real UART_CLK_NS     = 10.0;
    localparam int  UART_DATA_W     = 8;
    localparam int  UART_OS_RATE    = 16;
    localparam int  UART_OS_DIV     = (UART_CLK_HZ + (UART_OS_RATE * UART_BAUD) / 2) /
                                      (UART_OS_RATE * UART_BAUD);              // 4
    localparam int  UART_BIT_CLK    = UART_OS_RATE * UART_OS_DIV;              // 64 클럭
    localparam real UART_BIT_NS     = UART_BIT_CLK * UART_CLK_NS;              // 640.0 ns
    localparam int  UART_FRAME_BITS = UART_DATA_W + 2;                         // start + 8 + stop
endpackage


//------------------------------------------------------------------------------
// 3. interface 두 개
//
//   uart_sys_if : 시스템 쪽 (iCLK 동기). clocking block 으로 구동/샘플 → race 없음
//     drv_cb : output skew #1 → posedge 1ns 뒤 신호 변경. DUT 는 다음 posedge 에 본다.
//              input #1step   → posedge 직전 값 (tx_ready 를 이 값으로 봐야 "이번 에지의 전송" 판정이 맞다)
//     mon_cb : 전부 input #1step
//     loopback 은 준정적 설정 핀이라 clocking 출력에 넣지 않고 test 가 negedge 에 직접 쓴다.
//
//   uart_line_if : 직렬 라인
//     rxd : 라인 드라이버가 "클럭과 무관한 시각" 에 블로킹 대입으로 바꾼다 (비동기 입력 모델).
//           clocking block 으로 구동하면 항상 posedge+1ns 에만 바뀌어 동기 신호가 되어 버린다.
//     txd : DUT 의 레지스터 출력 → 모니터는 mon_cb 로 클럭마다 샘플 (정확한 비트 폭 검사 가능).
//------------------------------------------------------------------------------
interface uart_sys_if (
    input logic iCLK,
    input logic iRST_N
);
    import uart_params_pkg::*;

    // TB → DUT (리셋 중 X 를 막으려고 초기값)
    logic                   loopback = 1'b0;
    logic                   tx_valid = 1'b0;
    logic [UART_DATA_W-1:0] tx_data  = '0;
    logic                   rx_ready = 1'b0;
    // DUT → TB
    logic                   tx_ready;
    logic                   tx_busy;
    logic                   rx_valid;
    logic [UART_DATA_W-1:0] rx_data;
    logic                   rx_ferr;
    logic                   rx_ovr;

    clocking drv_cb @(posedge iCLK);
        default input #1step output #1;
        output tx_valid, tx_data, rx_ready;
        input  tx_ready, rx_valid;
    endclocking

    clocking mon_cb @(posedge iCLK);
        default input #1step;
        input iRST_N, loopback, tx_valid, tx_data, tx_ready, tx_busy;
        input rx_valid, rx_data, rx_ferr, rx_ovr, rx_ready;
    endclocking

    modport drv_mp (clocking drv_cb, input iRST_N);
    modport mon_mp (clocking mon_cb);
endinterface

interface uart_line_if (
    input logic iCLK,
    input logic iRST_N
);
    logic txd;                  // DUT oTXD
    logic rxd = 1'b1;           // DUT iRXD (idle = 1)

    clocking mon_cb @(posedge iCLK);
        default input #1step;
        input iRST_N, txd;
    endclocking
endinterface


//------------------------------------------------------------------------------
// 4. SVA (검증 계획 C4, C6, C7) — tb_top 의 bind 로 uart_top 에 부착
//    - a_tx_hold 는 "TB 가 프로토콜을 지키는가" 를 본다 (드라이버 버그 검출용). DUT 쪽 규칙이 아니다.
//    - a_rx_hold 는 DUT 가 2-8 규칙 2 (소비 전까지 유지) 를 지키는가.
//    - a_rst_val 에는 disable iff 를 쓰지 않는다 : 리셋 "중" 의 값을 보는 것이 목적이다.
//    - 실패는 `uvm_error → UVM report 의 에러 개수에 포함되어 test PASS/FAIL 판정에 자동 반영.
//------------------------------------------------------------------------------
module uart_sva #(
    parameter int DATA_W = 8
) (
    input logic              iCLK,
    input logic              iRST_N,
    input logic              iLOOPBACK,
    input logic              iTX_VALID,
    input logic [DATA_W-1:0] iTX_DATA,
    input logic              iTX_READY,
    input logic              iRX_VALID,
    input logic [DATA_W-1:0] iRX_DATA,
    input logic              iRX_FERR,
    input logic              iRX_READY,
    input logic              iRX_OVR,
    input logic              iTXD
);
    import uvm_pkg::*;

    // C4 (TX, TB 의무) : 받아지기 전 valid 를 내리거나 data 를 바꾸지 않는다
    a_tx_hold : assert property (@(posedge iCLK) disable iff (!iRST_N)
                                 (iTX_VALID && !iTX_READY) |=> (iTX_VALID && $stable(iTX_DATA)))
        else `uvm_error("SVA", "TX : 받아지기 전에 valid 하강 또는 data 변경 (드라이버 버그)")

    // C4 (RX, DUT 의무) : 소비 전까지 valid/data/ferr 유지
    a_rx_hold : assert property (@(posedge iCLK) disable iff (!iRST_N)
                                 (iRX_VALID && !iRX_READY) |=>
                                 (iRX_VALID && $stable(iRX_DATA) && $stable(iRX_FERR)))
        else `uvm_error("SVA", "RX : 소비 전에 valid/data/ferr 가 바뀜")

    // C6 : 리셋 중 출력 값 (=== 로 X 도 실패시킴)
    a_rst_val : assert property (@(posedge iCLK)
                                 !iRST_N |-> (iTXD === 1'b1) && (iRX_VALID === 1'b0) && (iRX_OVR === 1'b0))
        else `uvm_error("SVA", "리셋 중 oTXD/oRX_VALID/oRX_OVR 값이 스펙과 다름")

    // C7 : loopback 중 외부 라인은 idle
    a_lb_txd : assert property (@(posedge iCLK) disable iff (!iRST_N)
                                iLOOPBACK |-> iTXD)
        else `uvm_error("SVA", "loopback 중 oTXD 가 0")

    // 추가 : overrun 은 1 클럭 펄스, 그리고 출력 레지스터가 차 있을 때만 생긴다
    a_ovr_pulse : assert property (@(posedge iCLK) disable iff (!iRST_N)
                                   iRX_OVR |=> !iRX_OVR)
        else `uvm_error("SVA", "oRX_OVR 가 2 클럭 이상 high")

    a_ovr_valid : assert property (@(posedge iCLK) disable iff (!iRST_N)
                                   iRX_OVR |-> iRX_VALID)
        else `uvm_error("SVA", "oRX_OVR 인데 oRX_VALID=0 (버릴 이유가 없음)")

    // cover : 시나리오가 실제로 일어났는가 (fail 이 아니라 도달 확인)
    c_ovr      : cover property (@(posedge iCLK) disable iff (!iRST_N) iRX_OVR);
    c_ferr     : cover property (@(posedge iCLK) disable iff (!iRST_N) iRX_VALID && iRX_READY && iRX_FERR);
    c_tx_stall : cover property (@(posedge iCLK) disable iff (!iRST_N) (iTX_VALID && !iTX_READY) [*8]);
endmodule


//------------------------------------------------------------------------------
// 5. UVM package — 선언 순서 = 사용 순서
//    item → cfg → sequences → sequencers → drivers → monitors → agents
//    → scoreboard → coverage → env → tests
//------------------------------------------------------------------------------
package uart_uvm_pkg;
    import uvm_pkg::*;
    import uart_params_pkg::*;

    typedef enum bit [1:0] {SYS_TX, SYS_RX, SYS_OVR} uart_sys_kind_e;

    //==========================================================================
    // 5-1. 시스템 쪽 item
    //   자극 : data, gap_cyc (valid 를 올리기 전 쉬는 클럭 수)
    //   관찰 : kind (TX 핸드셰이크 / RX 핸드셰이크 / overrun 펄스), ferr, loopback, wait_cyc
    //   wait_cyc : RX 에서 valid 가 1 인데 ready 가 0 이었던 클럭 수. overrun 이면 -1.
    //==========================================================================
    class uart_sys_item extends uvm_sequence_item;
        `uvm_object_utils(uart_sys_item)

        rand bit [UART_DATA_W-1:0] data;
        rand int unsigned          gap_cyc;
        uart_sys_kind_e            kind;
        bit                        ferr;
        bit                        loopback;
        int                        wait_cyc;

        constraint c_gap { gap_cyc <= 5000; }

        function new(string name = "uart_sys_item");
            super.new(name);
            kind = SYS_TX;
        endfunction

        virtual function string convert2string();
            return $sformatf("%s data=%h ferr=%b lb=%b gap=%0d wait=%0d",
                             kind.name(), data, ferr, loopback, gap_cyc, wait_cyc);
        endfunction
    endclass

    //==========================================================================
    // 5-2. 라인 쪽 item
    //   scale_pm   : 상대 송신기 비트 길이 배율 (‰). 1030 = 3% 느림, 970 = 3% 빠름
    //   stop_val   : 0 이면 framing error 프레임
    //   break_bits : stop 뒤에도 라인을 0 으로 더 붙잡는 비트 수 (break 조건)
    //   glitch     : 1 이면 프레임 대신 1/4 비트짜리 0 펄스만 (출력이 없어야 함)
    //   phase_ps   : 프레임 앞에 넣는 0 ~ 10 ns 어긋남 (클럭과 위상 관계를 매번 다르게)
    //   gap_clk    : (모니터 전용) 이 프레임 앞의 idle 클럭 수
    //
    //   c_err_idle 가 중요하다 : framing error/break/글리치 뒤 라인이 바로 다음 start 로 이어지면
    //   라인이 1 로 돌아오는 순간이 없다 → RX 는 R_BREAK 에서 못 빠져나온다 (스펙 6 절 : "라인이 1
    //   로 돌아올 때까지 새 start 를 찾지 않는다"). 이건 DUT 버그가 아니라 자극이 스펙을 어긴 것.
    //==========================================================================
    class uart_line_item extends uvm_sequence_item;
        `uvm_object_utils(uart_line_item)

        rand bit [UART_DATA_W-1:0] data;
        rand bit                   stop_val;
        rand int unsigned          scale_pm;
        rand int unsigned          idle_bits;
        rand int unsigned          break_bits;
        rand bit                   glitch;
        rand int unsigned          phase_ps;
        int unsigned               gap_clk;

        constraint c_scale    { scale_pm inside {970, 980, 1000, 1020, 1030}; }
        constraint c_range    { idle_bits <= 16; break_bits <= 40; phase_ps < 10000; }
        constraint c_break    { (break_bits != 0) -> (stop_val == 1'b0); }
        constraint c_err_idle { (!stop_val || (break_bits != 0) || glitch) -> (idle_bits >= 1); }

        function new(string name = "uart_line_item");
            super.new(name);
            stop_val  = 1'b1;
            scale_pm  = 1000;
            idle_bits = 2;
        endfunction

        virtual function void do_copy(uvm_object rhs);
            uart_line_item rhs_;
            if (!$cast(rhs_, rhs)) `uvm_fatal("COPY", "uart_line_item 이 아닌 객체를 copy")
            super.do_copy(rhs);
            data       = rhs_.data;
            stop_val   = rhs_.stop_val;
            scale_pm   = rhs_.scale_pm;
            idle_bits  = rhs_.idle_bits;
            break_bits = rhs_.break_bits;
            glitch     = rhs_.glitch;
            phase_ps   = rhs_.phase_ps;
            gap_clk    = rhs_.gap_clk;
        endfunction

        virtual function string convert2string();
            if (glitch) return $sformatf("GLITCH idle=%0d", idle_bits);
            return $sformatf("data=%h stop=%b scale=%0d brk=%0d idle=%0d gap_clk=%0d",
                             data, stop_val, scale_pm, break_bits, idle_bits, gap_clk);
        endfunction
    endclass

    //==========================================================================
    // 5-3. env config : test 가 만들고 config_db 로 env 아래 전체에 배포
    //   rx_wait_min/max : RX ready 를 valid 뒤 몇 클럭 늦게 줄지. max=0 이면 ready 를 항상 1
    //   rx_hold         : 1 이면 ready 를 계속 0 (overrun 유도)
    //   exp_ovr         : 테스트가 예측한 overrun 횟수. -1 이면 검사 안 함 (C5)
    //   런타임에 test 가 값을 바꾸면 driver/scoreboard 가 같은 객체를 보므로 즉시 반영된다.
    //==========================================================================
    class uart_env_cfg extends uvm_object;
        `uvm_object_utils(uart_env_cfg)

        virtual uart_sys_if  sys_vif;
        virtual uart_line_if line_vif;
        bit                  has_scb;
        bit                  has_cov;
        int unsigned         rx_wait_min;
        int unsigned         rx_wait_max;
        bit                  rx_hold;
        int                  exp_ovr;

        function new(string name = "uart_env_cfg");
            super.new(name);
            has_scb     = 1'b1;
            has_cov     = 1'b1;
            rx_wait_min = 0;
            rx_wait_max = 0;
            rx_hold     = 1'b0;
            exp_ovr     = 0;
        endfunction
    endclass

    //==========================================================================
    // 5-4. sequences
    //   item 은 반드시 type_id::create (factory override 가능). `uvm_do 계열은 쓰지 않는다.
    //   방향성 시퀀스는 randomize 없이 필드를 직접 채운다 (결과가 seed 와 무관).
    //==========================================================================
    // 시스템 TX : 정해진 바이트 목록
    class uart_sys_list_seq extends uvm_sequence #(uart_sys_item);
        `uvm_object_utils(uart_sys_list_seq)
        bit [UART_DATA_W-1:0] data_q [$];
        int unsigned          gap_cyc;

        function new(string name = "uart_sys_list_seq");
            super.new(name);
            gap_cyc = 0;
        endfunction

        virtual task body();
            uart_sys_item item;
            foreach (data_q[i]) begin
                item = uart_sys_item::type_id::create($sformatf("tx%0d", i));
                start_item(item);
                item.kind    = SYS_TX;
                item.data    = data_q[i];
                item.gap_cyc = gap_cyc;
                finish_item(item);
            end
        endtask
    endclass

    // 시스템 TX : 랜덤 바이트 + 랜덤 간격
    //   간격 분포는 cp_tx_gap 의 세 bin(연속 / 1~9 비트 / 10 비트 이상)이 다 나오도록 고른 값.
    //   대략 : 시스템 간격 < 1 프레임(640 클럭) 이면 THR 덕분에 라인에서는 간격 0 이 된다.
    //   b2b=1 이면 간격 0 고정. (dist 를 implication 안에 넣는 대신 if 로 나눔 : 툴 호환성)
    //   :/ 는 "구간 전체에" 가중치 → 0 : 40 %, [1:600] : 20 %, [700:1200] : 30 %, [1300:4000] : 10 %.
    //   나쁜 예 : := 로 쓰면 "값 하나마다" 가중치 → [1300:4000] 이 2701 × 1 로 전체의 절반,
    //             gap 0 은 4 / 5408 ≈ 0.07 % 로 거의 안 나온다.
    class uart_sys_rand_seq extends uvm_sequence #(uart_sys_item);
        `uvm_object_utils(uart_sys_rand_seq)
        int unsigned n_items;
        bit          b2b;

        function new(string name = "uart_sys_rand_seq");
            super.new(name);
            n_items = 20;
            b2b     = 1'b0;
        endfunction

        virtual task body();
            uart_sys_item item;
            bit           ok;
            repeat (n_items) begin
                item = uart_sys_item::type_id::create("item");
                start_item(item);
                if (b2b) ok = item.randomize() with { gap_cyc == 0; };
                else     ok = item.randomize() with { gap_cyc dist {0           :/ 4,
                                                                    [1:600]     :/ 2,
                                                                    [700:1200]  :/ 3,
                                                                    [1300:4000] :/ 1}; };
                if (!ok) `uvm_error("RAND", "uart_sys_item randomize 실패")
                item.kind = SYS_TX;
                finish_item(item);
            end
        endtask
    endclass

    // 라인 : 정해진 프레임 목록. add() 로 채운다
    class uart_line_list_seq extends uvm_sequence #(uart_line_item);
        `uvm_object_utils(uart_line_list_seq)
        uart_line_item item_q [$];

        function new(string name = "uart_line_list_seq");
            super.new(name);
        endfunction

        function void add(bit [UART_DATA_W-1:0] d,
                          bit                   stop  = 1'b1,
                          int unsigned          scale = 1000,
                          int unsigned          idle  = 2,
                          int unsigned          brk   = 0,
                          bit                   gl    = 1'b0,
                          int unsigned          ph    = 3300);
            uart_line_item it;
            it            = uart_line_item::type_id::create($sformatf("f%0d", item_q.size()));
            it.data       = d;
            it.stop_val   = stop;
            it.scale_pm   = scale;
            it.idle_bits  = idle;
            it.break_bits = brk;
            it.glitch     = gl;
            it.phase_ps   = ph;
            item_q.push_back(it);
        endfunction

        virtual task body();
            foreach (item_q[i]) begin
                start_item(item_q[i]);
                finish_item(item_q[i]);
            end
        endtask
    endclass

    // 라인 : 랜덤 프레임. ferr_pct % 확률로 stop=0. fix_scale=1 이면 scale_val 고정
    //   주의 : 클래스 constraint 에 soft stop_val==1 같은 걸 두면, 아래 dist 가 있어도 solver 가
    //          soft 를 만족시키려고 항상 1 을 고른다 → framing error 가 한 번도 안 나온다.
    class uart_line_rand_seq extends uvm_sequence #(uart_line_item);
        `uvm_object_utils(uart_line_rand_seq)
        int unsigned n_items;
        int unsigned ferr_pct;
        int unsigned max_idle;
        bit          fix_scale;
        int unsigned scale_val;

        function new(string name = "uart_line_rand_seq");
            super.new(name);
            n_items   = 20;
            ferr_pct  = 0;
            max_idle  = 4;
            fix_scale = 1'b0;
            scale_val = 1000;
        endfunction

        virtual task body();
            uart_line_item item;
            repeat (n_items) begin
                item = uart_line_item::type_id::create("item");
                start_item(item);
                if (!item.randomize() with { glitch     == 1'b0;
                                             break_bits == 0;
                                             idle_bits  <= max_idle;
                                             stop_val dist {1'b1 := (100 - ferr_pct), 1'b0 := ferr_pct};
                                             fix_scale -> (scale_pm == scale_val); })
                    `uvm_error("RAND", "uart_line_item randomize 실패")
                finish_item(item);
            end
        endtask
    endclass

    //==========================================================================
    // 5-5. sequencers (기능 추가 없음. 이름 있는 클래스 → override/디버그 편의)
    //==========================================================================
    class uart_sys_sequencer extends uvm_sequencer #(uart_sys_item);
        `uvm_component_utils(uart_sys_sequencer)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
    endclass

    class uart_line_sequencer extends uvm_sequencer #(uart_line_item);
        `uvm_component_utils(uart_line_sequencer)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
    endclass

    //==========================================================================
    // 5-6. 시스템 쪽 driver : 두 스레드
    //   (a) tx_loop : item 하나 = 바이트 하나. 에지마다 tx_valid 를 "정확히 한 번" 구동한다.
    //       같은 타임스텝에 같은 clocking 출력에 두 번 구동하면 충돌(LRM : X 또는 경고)이 날 수 있어서
    //       루프 구조를 "구동 → @(drv_cb)" 한 쌍으로 맞췄다.
    //         clk      : _|‾|_|‾|_|‾|_|‾|_
    //         edge     :  e0  e1  e2  e3
    //         drive    :  v=1                         (e0 에서 <=, e0+1ns 에 반영)
    //         tx_ready :  1   0   0   1               (THR 상태, 에지 직전 값)
    //         판정     :      e1 : ready(직전)=1 → 전송 완료 → item_done
    //       try_next_item 이 null 이면 valid=0 으로 한 클럭 쉰다. 시스템 쪽 한 클럭이 늦어져도
    //       THR 이 프레임(640 클럭) 동안 기다려 주므로 라인의 back-to-back 은 깨지지 않는다.
    //   (b) rx_ready_loop : cfg 에 따라 ready 를 구동 (항상 1 / valid 뒤 N 클럭 늦게 1 클럭 펄스 / 계속 0)
    //==========================================================================
    class uart_sys_driver extends uvm_driver #(uart_sys_item);
        `uvm_component_utils(uart_sys_driver)
        virtual uart_sys_if vif;
        uart_env_cfg        cfg;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual task run_phase(uvm_phase phase);
            wait (vif.iRST_N === 1'b1);
            @(vif.drv_cb);
            fork
                tx_loop();
                rx_ready_loop();
            join
        endtask

        protected task tx_loop();
            forever begin
                seq_item_port.try_next_item(req);
                if (req == null) begin
                    vif.drv_cb.tx_valid <= 1'b0;
                    @(vif.drv_cb);
                end else begin
                    repeat (req.gap_cyc) begin
                        vif.drv_cb.tx_valid <= 1'b0;
                        @(vif.drv_cb);
                    end
                    vif.drv_cb.tx_valid <= 1'b1;
                    vif.drv_cb.tx_data  <= req.data;
                    do @(vif.drv_cb); while (vif.drv_cb.tx_ready !== 1'b1);
                    seq_item_port.item_done();
                end
            end
        endtask

        // ready 대기 사이클과 모니터가 재는 wait_cyc 의 관계
        //   valid 를 처음 본 에지 eA 에서 cnt=c 를 뽑으면 ready 는 eA+c 에 구동, 전송은 eA+c+1
        //   → wait_cyc = c + 1 (1 이상). wait_cyc = 0 은 "ready 를 미리 올려 둔" 경우(max=0)에만 나온다.
        protected task rx_ready_loop();
            bit          rdy;
            bit          armed;
            int unsigned cnt;
            rdy   = 1'b0;
            armed = 1'b0;
            cnt   = 0;
            forever begin
                if (cfg.rx_hold) begin
                    rdy   = 1'b0;
                    armed = 1'b0;
                end else if (cfg.rx_wait_max == 0) begin
                    rdy   = 1'b1;
                    armed = 1'b0;
                end else if (rdy) begin                 // 지난 에지에 올린 1 클럭 펄스 → 이번 에지에 전송됨
                    rdy   = 1'b0;
                    armed = 1'b0;
                end else if (!armed) begin
                    if (vif.drv_cb.rx_valid === 1'b1) begin
                        armed = 1'b1;
                        cnt   = $urandom_range(cfg.rx_wait_max, cfg.rx_wait_min);
                        if (cnt == 0) rdy = 1'b1;
                    end
                end else begin
                    cnt--;
                    if (cnt == 0) rdy = 1'b1;
                end
                vif.drv_cb.rx_ready <= rdy;
                @(vif.drv_cb);
            end
        endtask
    endclass

    //==========================================================================
    // 5-7. 라인 driver : iRXD 를 #지연으로 구동 (클럭과 무관)
    //   - 프레임 시작 "전에" 기대값을 ap 로 발행 (0 절 설명). 글리치는 출력이 없으므로 발행 안 함.
    //   - 비트 길이 bt = 640 ns × scale_pm / 1000. 1.03 이면 659.2 ns.
    //   - 나쁜 예 : @(posedge clk) 로 비트 경계를 맞추면 rxd 가 항상 클럭 직후에 바뀐다 → 동기화기의
    //     메타스테이블 창이나 "T0 가 E 보다 0~1 tick 늦음" 의 분포를 전혀 시험하지 못한다.
    //==========================================================================
    class uart_line_driver extends uvm_driver #(uart_line_item);
        `uvm_component_utils(uart_line_driver)
        virtual uart_line_if                vif;
        uvm_analysis_port #(uart_line_item) ap;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            ap = new("ap", this);
        endfunction

        virtual task run_phase(uvm_phase phase);
            vif.rxd = 1'b1;
            wait (vif.iRST_N === 1'b1);
            forever begin
                seq_item_port.get_next_item(req);
                drive_frame(req);
                seq_item_port.item_done();
            end
        endtask

        protected task drive_frame(uart_line_item t);
            real           bt;
            uart_line_item e;
            bt = UART_BIT_NS * real'(t.scale_pm) / 1000.0;
            if (t.phase_ps != 0) #(t.phase_ps * 1ps);
            if (t.glitch) begin
                vif.rxd = 1'b0;  #(bt / 4.0 * 1ns);     // 4 tick 짜리 0 : start 중앙(8 tick)에서는 1
                vif.rxd = 1'b1;
            end else begin
                e = uart_line_item::type_id::create("e");
                e.copy(t);
                ap.write(e);
                vif.rxd = 1'b0;  #(bt * 1ns);           // start
                for (int i = 0; i < UART_DATA_W; i++) begin
                    vif.rxd = t.data[i];  #(bt * 1ns);  // LSB 먼저
                end
                vif.rxd = t.stop_val;  #(bt * 1ns);     // stop (0 이면 framing error)
                if (t.break_bits != 0) begin
                    vif.rxd = 1'b0;  #(bt * t.break_bits * 1ns);
                end
                vif.rxd = 1'b1;
            end
            if (t.idle_bits != 0) #(bt * t.idle_bits * 1ns);
        endtask
    endclass

    //==========================================================================
    // 5-8. 시스템 쪽 monitor : mon_cb(#1step) 로 에지 직전 값 → 경쟁 없음
    //   같은 에지에 OVR 과 RX 전송이 함께 보이면 OVR 을 "먼저" 발행한다.
    //     이유 : scoreboard 는 OVR 을 받으면 exp_rx_q[0](출력에 붙잡힌 바이트) 다음인 [1] 을 지운다.
    //            RX 를 먼저 보내면 [0] 이 pop 된 뒤라 엉뚱한 바이트가 지워진다.
    //   item 은 매번 새로 만든다 (같은 핸들을 재사용하면 구독자가 저장한 값이 덮어써짐).
    //==========================================================================
    class uart_sys_monitor extends uvm_monitor;
        `uvm_component_utils(uart_sys_monitor)
        virtual uart_sys_if                vif;
        uvm_analysis_port #(uart_sys_item) ap_tx;
        uvm_analysis_port #(uart_sys_item) ap_rx;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            ap_tx = new("ap_tx", this);
            ap_rx = new("ap_rx", this);
        endfunction

        virtual task run_phase(uvm_phase phase);
            uart_sys_item t;
            int           wait_cnt;
            wait_cnt = 0;
            forever begin
                @(vif.mon_cb);
                if (vif.mon_cb.iRST_N !== 1'b1) begin
                    wait_cnt = 0;
                    continue;
                end
                // TX 핸드셰이크
                if (vif.mon_cb.tx_valid === 1'b1 && vif.mon_cb.tx_ready === 1'b1) begin
                    if ($isunknown(vif.mon_cb.tx_data))
                        `uvm_error("SYSMON", "TX 전송 중 tx_data 에 X/Z")
                    t          = uart_sys_item::type_id::create("t_tx");
                    t.kind     = SYS_TX;
                    t.data     = vif.mon_cb.tx_data;
                    t.loopback = vif.mon_cb.loopback;
                    ap_tx.write(t);
                end
                // overrun (RX 보다 먼저)
                if (vif.mon_cb.rx_ovr === 1'b1) begin
                    t          = uart_sys_item::type_id::create("t_ovr");
                    t.kind     = SYS_OVR;
                    t.wait_cyc = -1;
                    ap_rx.write(t);
                end
                // RX 핸드셰이크 / 대기 사이클 계산
                if (vif.mon_cb.rx_valid === 1'b1) begin
                    if (vif.mon_cb.rx_ready === 1'b1) begin
                        t          = uart_sys_item::type_id::create("t_rx");
                        t.kind     = SYS_RX;
                        t.data     = vif.mon_cb.rx_data;
                        t.ferr     = vif.mon_cb.rx_ferr;
                        t.wait_cyc = wait_cnt;
                        ap_rx.write(t);
                        wait_cnt   = 0;
                    end else begin
                        wait_cnt++;
                    end
                end
            end
        endtask
    endclass

    //==========================================================================
    // 5-9. 라인 monitor : oTXD 를 클럭마다 샘플해 프레임 디코드 (C3)
    //   첫 0 샘플 = start 비트의 0 번째 샘플. 이후 비트마다 정확히 UART_BIT_CLK(64) 개 샘플을 보고
    //   "64 개가 모두 같은 값" 인지 검사한다 → 비트 경계가 정확히 64 클럭마다 있다는 뜻.
    //     예) 비트 k 가 65 클럭이면 비트 k+1 창의 0 번째 샘플이 이전 값 → 나머지 63 개와 달라서 검출.
    //     한계 : 같은 값이 이어지는 비트 사이의 경계는 보이지 않는다 (값이 바뀌는 곳에서 결국 드러남).
    //   loopback 중엔 oTXD=1 이라 아무것도 디코드하지 않는다 (idle 로 셈).
    //   gap_clk : 직전 프레임의 stop 창이 끝난 뒤부터 이번 start 까지 1 인 샘플 수 (0 = back-to-back)
    //==========================================================================
    class uart_line_monitor extends uvm_monitor;
        `uvm_component_utils(uart_line_monitor)
        virtual uart_line_if                vif;
        uvm_analysis_port #(uart_line_item) ap;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            ap = new("ap", this);
        endfunction

        virtual task run_phase(uvm_phase phase);
            uart_line_item              t;
            bit [UART_FRAME_BITS-1:0]   bits;
            int unsigned                idle_cnt;
            int                         bad_bit;
            wait (vif.iRST_N === 1'b1);
            idle_cnt = 0;
            forever begin
                @(vif.mon_cb);
                if (vif.mon_cb.iRST_N !== 1'b1) begin
                    idle_cnt = 0;
                    continue;
                end
                if ($isunknown(vif.mon_cb.txd)) begin
                    `uvm_error("TXMON", "oTXD 가 X/Z")
                    continue;
                end
                if (vif.mon_cb.txd == 1'b1) begin
                    idle_cnt++;
                    continue;
                end
                // 여기서부터 프레임 : 지금 샘플이 start 의 0 번째 샘플
                bad_bit = -1;
                for (int b = 0; b < UART_FRAME_BITS; b++) begin
                    for (int s = 0; s < UART_BIT_CLK; s++) begin
                        if (b != 0 || s != 0) @(vif.mon_cb);
                        if (s == 0)
                            bits[b] = vif.mon_cb.txd;
                        else if ((vif.mon_cb.txd !== bits[b]) && (bad_bit < 0))
                            bad_bit = b;
                    end
                end
                if (bad_bit >= 0)
                    `uvm_error("TXMON", $sformatf("비트 %0d 의 폭이 %0d 클럭이 아님 (중간에 값이 바뀜)",
                                                  bad_bit, UART_BIT_CLK))
                t          = uart_line_item::type_id::create("t_txline");
                t.data     = bits[UART_DATA_W:1];
                t.stop_val = bits[UART_FRAME_BITS-1];
                t.gap_clk  = idle_cnt;
                idle_cnt   = 0;
                ap.write(t);
            end
        endtask
    endclass

    //==========================================================================
    // 5-10. agents
    //   ap_* 는 내부 monitor/driver 포트의 별명 → env 는 agent 내부 구조를 몰라도 된다.
    //   (간소화) 두 agent 모두 항상 active. passive 재사용이 필요하면 6_10 처럼 is_active 로 분기.
    //==========================================================================
    class uart_sys_agent extends uvm_agent;
        `uvm_component_utils(uart_sys_agent)
        uart_env_cfg                       cfg;
        uart_sys_sequencer                 sqr;
        uart_sys_driver                    drv;
        uart_sys_monitor                   mon;
        uvm_analysis_port #(uart_sys_item) ap_tx;
        uvm_analysis_port #(uart_sys_item) ap_rx;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db #(uart_env_cfg)::get(this, "", "cfg", cfg))
                `uvm_fatal("NOCFG", "uart_env_cfg 를 config_db 에서 못 찾음")
            sqr = uart_sys_sequencer::type_id::create("sqr", this);
            drv = uart_sys_driver::type_id::create("drv", this);
            mon = uart_sys_monitor::type_id::create("mon", this);
        endfunction

        virtual function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            drv.vif = cfg.sys_vif;
            drv.cfg = cfg;
            mon.vif = cfg.sys_vif;
            drv.seq_item_port.connect(sqr.seq_item_export);
            ap_tx   = mon.ap_tx;
            ap_rx   = mon.ap_rx;
        endfunction
    endclass

    class uart_line_agent extends uvm_agent;
        `uvm_component_utils(uart_line_agent)
        uart_env_cfg                        cfg;
        uart_line_sequencer                 sqr;
        uart_line_driver                    drv;
        uart_line_monitor                   mon;
        uvm_analysis_port #(uart_line_item) ap_tx_line;     // oTXD 디코드 결과
        uvm_analysis_port #(uart_line_item) ap_rx_line;     // iRXD 로 보낸 프레임 (기대값)

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db #(uart_env_cfg)::get(this, "", "cfg", cfg))
                `uvm_fatal("NOCFG", "uart_env_cfg 를 config_db 에서 못 찾음")
            sqr = uart_line_sequencer::type_id::create("sqr", this);
            drv = uart_line_driver::type_id::create("drv", this);
            mon = uart_line_monitor::type_id::create("mon", this);
        endfunction

        virtual function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            drv.vif    = cfg.line_vif;
            mon.vif    = cfg.line_vif;
            drv.seq_item_port.connect(sqr.seq_item_export);
            ap_tx_line = mon.ap;
            ap_rx_line = drv.ap;
        endfunction
    endclass

    //==========================================================================
    // 5-11. analysis imp 선언 (입력이 4 개 → write_tx_sys / write_rx_sys / write_tx_line / write_rx_line)
    //   imp_decl 이 만드는 클래스는 #(T, IMP) 로 파라미터화돼 있어서 scoreboard 와 coverage 가 같이 쓴다.
    //==========================================================================
    `uvm_analysis_imp_decl(_tx_sys)
    `uvm_analysis_imp_decl(_rx_sys)
    `uvm_analysis_imp_decl(_tx_line)
    `uvm_analysis_imp_decl(_rx_line)

    //==========================================================================
    // 5-12. scoreboard (참조 모델 포함)
    //   exp_tx_q : 시스템 TX 로 들어간 바이트 (loopback=0)        → 라인 디코드와 비교 (C1)
    //   exp_rx_q : {ferr 기대, data}. 라인으로 넣은 프레임 또는 loopback TX → 시스템 RX 와 비교 (C2)
    //   OVR      : 출력에 붙잡힌 바이트 = exp_rx_q[0], 방금 끝난 프레임 = exp_rx_q[1] → [1] 삭제
    //              "어느 바이트가 버려졌나" 는 OVR 관찰에 의존하지만, "몇 번 버려져야 하나" 는
    //              test 가 독립적으로 예측해 cfg.exp_ovr 로 준다 (C5). 둘을 check_phase 에서 비교.
    //   check_phase : 남은 기대값 = 누락 (C8)
    //   RTL 내부(FSM 상태 등)를 계층 참조로 읽지 않는다 : 읽으면 RTL 버그를 모델이 따라간다.
    //==========================================================================
    class uart_scoreboard extends uvm_scoreboard;
        `uvm_component_utils(uart_scoreboard)

        uvm_analysis_imp_tx_sys  #(uart_sys_item,  uart_scoreboard) tx_sys_imp;
        uvm_analysis_imp_rx_sys  #(uart_sys_item,  uart_scoreboard) rx_sys_imp;
        uvm_analysis_imp_tx_line #(uart_line_item, uart_scoreboard) tx_line_imp;
        uvm_analysis_imp_rx_line #(uart_line_item, uart_scoreboard) rx_line_imp;

        uart_env_cfg            cfg;
        bit [UART_DATA_W-1:0]   exp_tx_q [$];
        bit [UART_DATA_W:0]     exp_rx_q [$];       // [8] = ferr
        int unsigned            n_tx_match;
        int unsigned            n_rx_match;
        int unsigned            n_mismatch;
        int unsigned            n_ovr;
        int unsigned            n_tx_b2b;           // gap 0 으로 붙어 나간 TX 프레임 수

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            tx_sys_imp  = new("tx_sys_imp",  this);
            rx_sys_imp  = new("rx_sys_imp",  this);
            tx_line_imp = new("tx_line_imp", this);
            rx_line_imp = new("rx_line_imp", this);
            if (!uvm_config_db #(uart_env_cfg)::get(this, "", "cfg", cfg))
                `uvm_fatal("NOCFG", "uart_env_cfg 를 config_db 에서 못 찾음")
        endfunction

        virtual function void write_tx_sys(uart_sys_item t);
            if (t.loopback) exp_rx_q.push_back({1'b0, t.data});
            else            exp_tx_q.push_back(t.data);
        endfunction

        virtual function void write_rx_line(uart_line_item t);
            exp_rx_q.push_back({~t.stop_val, t.data});
        endfunction

        virtual function void write_tx_line(uart_line_item t);
            bit [UART_DATA_W-1:0] e;
            if (t.gap_clk == 0) n_tx_b2b++;
            if (t.stop_val !== 1'b1) begin
                n_mismatch++;
                `uvm_error("SCB", {"TX 라인 stop 비트가 0 : ", t.convert2string()})
            end
            if (exp_tx_q.size() == 0) begin
                n_mismatch++;
                `uvm_error("SCB", {"기대값 없는 TX 라인 프레임 : ", t.convert2string()})
                return;
            end
            e = exp_tx_q.pop_front();
            if (e === t.data) begin
                n_tx_match++;
                `uvm_info("SCB", $sformatf("TX MATCH %h (gap_clk=%0d)", e, t.gap_clk), UVM_HIGH)
            end else begin
                n_mismatch++;
                `uvm_error("SCB", $sformatf("TX MISMATCH exp=%h act=%h", e, t.data))
            end
        endfunction

        virtual function void write_rx_sys(uart_sys_item t);
            bit [UART_DATA_W:0] e;
            if (t.kind == SYS_OVR) begin
                n_ovr++;
                if (exp_rx_q.size() < 2) begin
                    n_mismatch++;
                    `uvm_error("SCB", $sformatf("overrun 인데 대기 중 기대값이 %0d 개 (2 개 이상이어야 함)",
                                                exp_rx_q.size()))
                end else begin
                    `uvm_info("SCB", $sformatf("OVR : 바이트 %h 가 버려짐 (보존 : %h)",
                                               exp_rx_q[1][UART_DATA_W-1:0],
                                               exp_rx_q[0][UART_DATA_W-1:0]), UVM_MEDIUM)
                    exp_rx_q.delete(1);
                end
                return;
            end
            if (exp_rx_q.size() == 0) begin
                n_mismatch++;
                `uvm_error("SCB", {"기대값 없는 RX 출력 : ", t.convert2string()})
                return;
            end
            e = exp_rx_q.pop_front();
            if (e === {t.ferr, t.data}) begin
                n_rx_match++;
                `uvm_info("SCB", $sformatf("RX MATCH %h ferr=%b wait=%0d", t.data, t.ferr, t.wait_cyc), UVM_HIGH)
            end else begin
                n_mismatch++;
                `uvm_error("SCB", $sformatf("RX MISMATCH exp={ferr=%b,%h} act={ferr=%b,%h}",
                                            e[UART_DATA_W], e[UART_DATA_W-1:0], t.ferr, t.data))
            end
        endfunction

        virtual function void check_phase(uvm_phase phase);
            super.check_phase(phase);
            if (exp_tx_q.size() != 0)
                `uvm_error("SCB", $sformatf("라인에 나오지 않은 TX 바이트 %0d 개", exp_tx_q.size()))
            if (exp_rx_q.size() != 0)
                `uvm_error("SCB", $sformatf("시스템으로 나오지 않은 RX 바이트 %0d 개", exp_rx_q.size()))
            if (cfg.exp_ovr >= 0 && n_ovr != cfg.exp_ovr)
                `uvm_error("SCB", $sformatf("overrun 횟수 exp=%0d act=%0d", cfg.exp_ovr, n_ovr))
        endfunction

        virtual function void report_phase(uvm_phase phase);
            `uvm_info("SCB", $sformatf("tx_match=%0d rx_match=%0d mismatch=%0d ovr=%0d tx_b2b=%0d pending tx/rx=%0d/%0d",
                                       n_tx_match, n_rx_match, n_mismatch, n_ovr, n_tx_b2b,
                                       exp_tx_q.size(), exp_rx_q.size()), UVM_LOW)
        endfunction
    endclass

    //==========================================================================
    // 5-13. coverage (검증 계획 4 절)
    //   covergroup 4 개 : 스트림마다 하나. 멤버 변수 방식 + 생성자에서 new (6_10 과 같은 이유).
    //   데이터 bin 은 경계값 4 개 + 나머지 4 구간. 구간 bin 은 경계값과 겹쳐도 된다 (값 하나가 여러
    //   bin 에 들어가는 것은 합법). 목적은 "모든 영역을 한 번은 지났는가".
    //==========================================================================
    class uart_coverage extends uvm_component;
        `uvm_component_utils(uart_coverage)

        uvm_analysis_imp_tx_sys  #(uart_sys_item,  uart_coverage) tx_sys_imp;
        uvm_analysis_imp_rx_sys  #(uart_sys_item,  uart_coverage) rx_sys_imp;
        uvm_analysis_imp_tx_line #(uart_line_item, uart_coverage) tx_line_imp;
        uvm_analysis_imp_rx_line #(uart_line_item, uart_coverage) rx_line_imp;

        bit [UART_DATA_W-1:0] cov_tx_data;
        bit                   cov_lb;
        bit [UART_DATA_W-1:0] cov_rx_data;
        bit                   cov_ferr;
        int                   cov_wait;
        bit                   cov_is_ovr;
        int unsigned          cov_scale;
        bit [UART_DATA_W-1:0] cov_line_data;
        int unsigned          cov_gap;

        covergroup cg_tx;
            cp_tx_data : coverpoint cov_tx_data {
                bins zero  = {8'h00};
                bins ones  = {8'hFF};
                bins a55   = {8'h55};
                bins aAA   = {8'hAA};
                bins r0    = {[8'h01:8'h3F]};
                bins r1    = {[8'h40:8'h7F]};
                bins r2    = {[8'h80:8'hBF]};
                bins r3    = {[8'hC0:8'hFE]};
            }
            cp_loopback : coverpoint cov_lb;                    // 자동 bin 0, 1
        endgroup

        covergroup cg_rx;
            cp_rx_data : coverpoint cov_rx_data iff (!cov_is_ovr) {
                bins zero  = {8'h00};
                bins ones  = {8'hFF};
                bins a55   = {8'h55};
                bins aAA   = {8'hAA};
                bins r0    = {[8'h01:8'h3F]};
                bins r1    = {[8'h40:8'h7F]};
                bins r2    = {[8'h80:8'hBF]};
                bins r3    = {[8'hC0:8'hFE]};
            }
            cp_rx_ferr : coverpoint cov_ferr iff (!cov_is_ovr);
            cp_rx_wait : coverpoint cov_wait {
                bins ovr      = {-1};
                bins w0       = {0};
                bins w_short  = {[1:15]};
                bins w_long   = {[16:$]};
            }
        endgroup

        covergroup cg_line;
            cp_scale : coverpoint cov_scale {
                bins s097 = {970};
                bins s098 = {980};
                bins s100 = {1000};
                bins s102 = {1020};
                bins s103 = {1030};
            }
            cp_edge_data : coverpoint cov_line_data {          // 경계값만 → cross 대상
                bins zero = {8'h00};
                bins ones = {8'hFF};
                bins a55  = {8'h55};
                bins aAA  = {8'hAA};
            }
            x_scale_data : cross cp_scale, cp_edge_data;       // 5 × 4 = 20 bin
        endgroup

        covergroup cg_gap;
            cp_tx_gap : coverpoint cov_gap {
                bins b2b       = {0};
                bins short_gap = {[1 : UART_FRAME_BITS * UART_BIT_CLK - 1]};     // 1 클럭 ~ 10 비트 미만
                bins long_gap  = {[UART_FRAME_BITS * UART_BIT_CLK : $]};         // 10 비트 이상
            }
        endgroup

        function new(string name, uvm_component parent);
            super.new(name, parent);
            cg_tx   = new();
            cg_rx   = new();
            cg_line = new();
            cg_gap  = new();
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            tx_sys_imp  = new("tx_sys_imp",  this);
            rx_sys_imp  = new("rx_sys_imp",  this);
            tx_line_imp = new("tx_line_imp", this);
            rx_line_imp = new("rx_line_imp", this);
        endfunction

        virtual function void write_tx_sys(uart_sys_item t);
            cov_tx_data = t.data;
            cov_lb      = t.loopback;
            cg_tx.sample();
        endfunction

        virtual function void write_rx_sys(uart_sys_item t);
            cov_is_ovr  = (t.kind == SYS_OVR);
            cov_rx_data = t.data;
            cov_ferr    = t.ferr;
            cov_wait    = t.wait_cyc;
            cg_rx.sample();
        endfunction

        virtual function void write_rx_line(uart_line_item t);
            cov_scale     = t.scale_pm;
            cov_line_data = t.data;
            cg_line.sample();
        endfunction

        virtual function void write_tx_line(uart_line_item t);
            cov_gap = t.gap_clk;
            cg_gap.sample();
        endfunction

        virtual function void report_phase(uvm_phase phase);
            `uvm_info("COV", $sformatf("cg_tx=%0.1f%% cg_rx=%0.1f%% cg_line=%0.1f%% cg_gap=%0.1f%%",
                                       cg_tx.get_coverage(), cg_rx.get_coverage(),
                                       cg_line.get_coverage(), cg_gap.get_coverage()), UVM_LOW)
        endfunction
    endclass

    //==========================================================================
    // 5-14. env
    //==========================================================================
    class uart_env extends uvm_env;
        `uvm_component_utils(uart_env)
        uart_env_cfg    cfg;
        uart_sys_agent  sys_agt;
        uart_line_agent line_agt;
        uart_scoreboard scb;
        uart_coverage   cov;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db #(uart_env_cfg)::get(this, "", "cfg", cfg))
                `uvm_fatal("NOCFG", "uart_env_cfg 를 config_db 에서 못 찾음")
            sys_agt  = uart_sys_agent::type_id::create("sys_agt",  this);
            line_agt = uart_line_agent::type_id::create("line_agt", this);
            if (cfg.has_scb) scb = uart_scoreboard::type_id::create("scb", this);
            if (cfg.has_cov) cov = uart_coverage::type_id::create("cov", this);
        endfunction

        virtual function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            if (cfg.has_scb) begin
                sys_agt.ap_tx.connect(scb.tx_sys_imp);
                sys_agt.ap_rx.connect(scb.rx_sys_imp);
                line_agt.ap_tx_line.connect(scb.tx_line_imp);
                line_agt.ap_rx_line.connect(scb.rx_line_imp);
            end
            if (cfg.has_cov) begin
                sys_agt.ap_tx.connect(cov.tx_sys_imp);
                sys_agt.ap_rx.connect(cov.rx_sys_imp);
                line_agt.ap_tx_line.connect(cov.tx_line_imp);
                line_agt.ap_rx_line.connect(cov.rx_line_imp);
            end
        endfunction
    endclass

    //==========================================================================
    // 5-15. tests
    //   base_test : cfg 생성·배포, env 생성, objection, wait_quiet, loopback 전환, PASS/FAIL 판정
    //   objection 은 test 에서만 (sequence 의 starting_phase 는 1800.2 에서 제거됨).
    //==========================================================================
    class uart_base_test extends uvm_test;
        `uvm_component_utils(uart_base_test)
        uart_env     env;
        uart_env_cfg cfg;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void configure_cfg();          // 파생 test 의 훅
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            cfg = uart_env_cfg::type_id::create("cfg");
            if (!uvm_config_db #(virtual uart_sys_if)::get(this, "", "sys_vif", cfg.sys_vif))
                `uvm_fatal("NOVIF", "tb_top 에서 sys_vif 를 set 하지 않음")
            if (!uvm_config_db #(virtual uart_line_if)::get(this, "", "line_vif", cfg.line_vif))
                `uvm_fatal("NOVIF", "tb_top 에서 line_vif 를 set 하지 않음")
            configure_cfg();
            uvm_config_db #(uart_env_cfg)::set(this, "env*", "cfg", cfg);
            env = uart_env::type_id::create("env", this);
        endfunction

        virtual function void end_of_elaboration_phase(uvm_phase phase);
            uvm_root top;
            top = uvm_root::get();
            top.print_topology();
        endfunction

        // TX 가 끝나고(oTX_BUSY=0) 마지막 RX 출력이 나와 소비될 시간(2 프레임)까지 기다린다
        virtual task wait_quiet();
            do @(cfg.sys_vif.mon_cb); while (cfg.sys_vif.mon_cb.tx_busy !== 1'b0);
            repeat (2 * UART_FRAME_BITS * UART_BIT_CLK) @(cfg.sys_vif.mon_cb);
        endtask

        // loopback 은 준정적 : TX/RX 가 조용할 때 negedge 에서 바꾼다 (스펙 3 절)
        virtual task set_loopback(bit v);
            wait_quiet();
            @(negedge cfg.sys_vif.iCLK);
            cfg.sys_vif.loopback = v;
            `uvm_info("TEST", $sformatf("loopback = %0b", v), UVM_LOW)
        endtask

        virtual task run_seq();
            `uvm_warning("TEST", "base_test 는 시나리오가 없다. 파생 test 를 UVM_TESTNAME 으로 지정")
        endtask

        virtual task run_phase(uvm_phase phase);
            phase.raise_objection(this);
            wait (cfg.sys_vif.iRST_N === 1'b1);
            repeat (5) @(cfg.sys_vif.mon_cb);
            run_seq();
            wait_quiet();
            phase.drop_objection(this);
        endtask

        virtual function void report_phase(uvm_phase phase);
            uvm_report_server svr;
            int unsigned      n_err;
            svr   = uvm_report_server::get_server();
            n_err = svr.get_severity_count(UVM_ERROR) + svr.get_severity_count(UVM_FATAL);
            if (n_err == 0) `uvm_info("RESULT", $sformatf("[tb_top] PASS  test=%s", get_type_name()), UVM_NONE)
            else            `uvm_info("RESULT", $sformatf("[tb_top] FAIL  test=%s errors=%0d", get_type_name(), n_err), UVM_NONE)
        endfunction
    endclass

    // (1) basic : 방향성. loopback 6 바이트 → 외부 라인 TX 6 + RX 6 동시
    //   예상 : [SCB] tx_match=6 rx_match=12 mismatch=0 ovr=0 tx_b2b=5   (seed 무관)
    //          tx_b2b=5 : 두 번째 단계의 첫 프레임만 앞이 길게 비고 나머지 5 개는 붙어 나감
    class uart_basic_test extends uart_base_test;
        `uvm_component_utils(uart_basic_test)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual task run_seq();
            uart_sys_list_seq  sseq;
            uart_line_list_seq lseq;
            set_loopback(1'b1);
            sseq        = uart_sys_list_seq::type_id::create("sseq_lb");
            sseq.data_q = '{8'h00, 8'hFF, 8'h55, 8'hAA, 8'h01, 8'h80};
            sseq.start(env.sys_agt.sqr);

            set_loopback(1'b0);
            sseq        = uart_sys_list_seq::type_id::create("sseq_tx");
            sseq.data_q = '{8'h00, 8'hFF, 8'h55, 8'hAA, 8'h01, 8'h80};
            lseq        = uart_line_list_seq::type_id::create("lseq");
            lseq.add(8'h00);  lseq.add(8'hFF);  lseq.add(8'h55);
            lseq.add(8'hAA);  lseq.add(8'h01);  lseq.add(8'h80);
            fork
                sseq.start(env.sys_agt.sqr);
                lseq.start(env.line_agt.sqr);
            join
        endtask
    endclass

    // (2) random : TX 60 + RX 60 (보오 랜덤, framing error 10 %) 동시 → loopback 30
    //   ready 대기 0~30 클럭 : 프레임 간격(≥ 600 클럭)보다 훨씬 짧으므로 overrun 은 0 이어야 함.
    //   예상 : tx_match=60 rx_match=90 mismatch=0 ovr=0 (tx_b2b 와 coverage % 는 seed 에 따라 다름)
    class uart_random_test extends uart_base_test;
        `uvm_component_utils(uart_random_test)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void configure_cfg();
            cfg.rx_wait_min = 0;
            cfg.rx_wait_max = 30;
        endfunction

        virtual task run_seq();
            uart_sys_rand_seq  sseq;
            uart_line_rand_seq lseq;
            set_loopback(1'b0);
            sseq          = uart_sys_rand_seq::type_id::create("sseq");
            sseq.n_items  = 60;
            lseq          = uart_line_rand_seq::type_id::create("lseq");
            lseq.n_items  = 60;
            lseq.ferr_pct = 10;
            fork
                sseq.start(env.sys_agt.sqr);
                lseq.start(env.line_agt.sqr);
            join

            set_loopback(1'b1);
            sseq          = uart_sys_rand_seq::type_id::create("sseq_lb");
            sseq.n_items  = 30;
            sseq.start(env.sys_agt.sqr);
        endtask
    endclass

    // (3) back-to-back : TX 16 바이트 간격 0, RX 라인 16 프레임 idle 0 (1.00 × 8, 0.97 × 8), loopback 16
    //   예상 : tx_match=16 rx_match=32 mismatch=0 ovr=0 tx_b2b=15   (seed 무관한 수치만)
    //   F3 의 판정 : 라인 모니터가 잰 gap_clk==0 프레임이 정확히 15 개 (첫 프레임만 앞에 idle)
    class uart_b2b_test extends uart_base_test;
        `uvm_component_utils(uart_b2b_test)
        localparam int N_B2B = 16;
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual task run_seq();
            uart_sys_rand_seq  sseq;
            uart_line_list_seq lseq;
            set_loopback(1'b0);
            sseq         = uart_sys_rand_seq::type_id::create("sseq");
            sseq.n_items = N_B2B;
            sseq.b2b     = 1'b1;
            lseq         = uart_line_list_seq::type_id::create("lseq");
            for (int i = 0; i < N_B2B; i++)
                lseq.add(UART_DATA_W'($urandom), 1'b1, (i < N_B2B/2) ? 1000 : 970, 0, 0, 1'b0, 0);
            fork
                sseq.start(env.sys_agt.sqr);
                lseq.start(env.line_agt.sqr);
            join

            set_loopback(1'b1);
            sseq         = uart_sys_rand_seq::type_id::create("sseq_lb");
            sseq.n_items = N_B2B;
            sseq.b2b     = 1'b1;
            sseq.start(env.sys_agt.sqr);
        endtask

        virtual function void check_phase(uvm_phase phase);
            super.check_phase(phase);
            if (env.scb.n_tx_b2b != N_B2B - 1)
                `uvm_error("B2B", $sformatf("연속 TX 프레임 %0d 개 (기대 %0d)", env.scb.n_tx_b2b, N_B2B - 1))
        endfunction
    endclass

    // (4) framing error 주입 : stop=0, break(20 비트), 글리치, 각각 뒤에 정상 프레임으로 복구 확인
    //   + 랜덤 20 프레임 (ferr 30 %, 보오 랜덤). ready 대기 0~20.
    //   예상 : rx_match=25 mismatch=0 ovr=0  (방향성 5 개 중 ferr=1 은 A5, 00 두 개)
    class uart_ferr_test extends uart_base_test;
        `uvm_component_utils(uart_ferr_test)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void configure_cfg();
            cfg.rx_wait_min = 0;
            cfg.rx_wait_max = 20;
        endfunction

        virtual task run_seq();
            uart_line_list_seq lseq;
            uart_line_rand_seq rseq;
            set_loopback(1'b0);
            lseq = uart_line_list_seq::type_id::create("lseq");
            //        data   stop  scale idle brk gl
            lseq.add(8'hA5, 1'b0, 1000, 2,   0,  1'b0);        // framing error → {1, A5}
            lseq.add(8'h96, 1'b1, 1000, 2,   0,  1'b0);        // 복구 → {0, 96}
            lseq.add(8'h00, 1'b0, 1000, 2,   20, 1'b0);        // break → {1, 00} 한 번만
            lseq.add(8'h3C, 1'b1, 1000, 2,   0,  1'b0);        // break 뒤 복구 → {0, 3C}
            lseq.add(8'h00, 1'b1, 1000, 2,   0,  1'b1);        // 글리치 → 출력 없음
            lseq.add(8'h5A, 1'b1, 1000, 2,   0,  1'b0);        // 글리치 뒤 정상 → {0, 5A}
            lseq.start(env.line_agt.sqr);

            rseq          = uart_line_rand_seq::type_id::create("rseq");
            rseq.n_items  = 20;
            rseq.ferr_pct = 30;
            rseq.start(env.line_agt.sqr);
        endtask
    endclass

    // (5) 보오 변동 : 5 가지 배율 × (경계값 4 + 랜덤 4) = 40 프레임 → x_scale_data 20 bin 100 %
    //   ±3 % 는 스펙 허용 범위(-4.375 % ~ +5.556 %) 안 → 전부 정상 수신이어야 함.
    //   예상 : rx_match=40 mismatch=0, [COV] cg_line=100.0%
    class uart_baud_var_test extends uart_base_test;
        `uvm_component_utils(uart_baud_var_test)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual task run_seq();
            uart_line_list_seq lseq;
            int unsigned       scales [5];
            scales = '{970, 980, 1000, 1020, 1030};
            set_loopback(1'b0);
            lseq = uart_line_list_seq::type_id::create("lseq");
            foreach (scales[s]) begin
                lseq.add(8'h00, 1'b1, scales[s], 1);
                lseq.add(8'hFF, 1'b1, scales[s], 1);
                lseq.add(8'h55, 1'b1, scales[s], 1);
                lseq.add(8'hAA, 1'b1, scales[s], 1);
                repeat (4) lseq.add(UART_DATA_W'($urandom), 1'b1, scales[s], 1, 0, 1'b0, $urandom_range(9999, 0));
            end
            lseq.start(env.line_agt.sqr);
        endtask
    endclass

    // (6) overrun : ready 를 붙잡은 채 3 프레임 → 2 번 overrun, 첫 바이트 보존. 풀고 1 프레임 더.
    //   예상 : rx_match=2 (11, 44) mismatch=0 ovr=2, [SCB] OVR 로그 2 줄 (22, 33 버려짐)
    class uart_overrun_test extends uart_base_test;
        `uvm_component_utils(uart_overrun_test)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual task run_seq();
            uart_line_list_seq lseq;
            set_loopback(1'b0);
            cfg.exp_ovr = 2;
            cfg.rx_hold = 1'b1;
            lseq = uart_line_list_seq::type_id::create("lseq");
            lseq.add(8'h11);  lseq.add(8'h22);  lseq.add(8'h33);
            lseq.start(env.line_agt.sqr);

            @(negedge cfg.sys_vif.iCLK);
            if (cfg.sys_vif.rx_valid !== 1'b1 || cfg.sys_vif.rx_data !== 8'h11)
                `uvm_error("OVR", $sformatf("붙잡힌 출력 valid=%b data=%h (기대 1, 11)",
                                            cfg.sys_vif.rx_valid, cfg.sys_vif.rx_data))
            cfg.rx_hold = 1'b0;

            lseq = uart_line_list_seq::type_id::create("lseq2");
            lseq.add(8'h44);
            lseq.start(env.line_agt.sqr);
        endtask
    endclass

endpackage


//------------------------------------------------------------------------------
// 6. tb_top
//   리셋 : rst_n 을 X 로 시작해 1 ns 에 0 으로 내린다.
//     - X→0 은 negedge → DUT 비동기 리셋이 확실히 걸린다 (time 0 에 0 을 대입하면 always_ff 가
//       아직 이벤트를 기다리기 전일 수 있어 첫 posedge 까지 X 가 남고, a_rst_val 이 X 로 실패한다).
//     - 컴포넌트들은 wait (iRST_N === 1) 로 기다린다. X 동안은 통과하지 않는다.
//     - 해제는 negedge 에서 → 첫 유효 posedge 와 경쟁 없음.
//------------------------------------------------------------------------------
module tb_top;
    import uvm_pkg::*;
    import uart_params_pkg::*;
    import uart_uvm_pkg::*;

    logic clk = 1'b0;
    logic rst_n;

    //==========================================================================
    // ① 클럭 (100 MHz) / 리셋
    //==========================================================================
    always #(UART_CLK_NS / 2.0) clk = ~clk;

    initial begin
        #1 rst_n = 1'b0;
        repeat (5) @(posedge clk);
        @(negedge clk) rst_n = 1'b1;
    end

    //==========================================================================
    // ② interface + DUT
    //==========================================================================
    uart_sys_if u_sys_if (
    /*  input   */  .iCLK   (clk  ),
    /*  input   */  .iRST_N (rst_n)
    );

    uart_line_if u_line_if (
    /*  input   */  .iCLK   (clk  ),
    /*  input   */  .iRST_N (rst_n)
    );

    uart_top #(
        .CLK_HZ (UART_CLK_HZ),
        .BAUD   (UART_BAUD  ),
        .DATA_W (UART_DATA_W)
    ) dut (
    /*  input   */  .iCLK      (clk               ),
    /*  input   */  .iRST_N    (rst_n             ),
    /*  input   */  .iLOOPBACK (u_sys_if.loopback ),
    /*  input   */  .iTX_VALID (u_sys_if.tx_valid ),
    /*  input   */  .iTX_DATA  (u_sys_if.tx_data  ),
    /*  output  */  .oTX_READY (u_sys_if.tx_ready ),
    /*  output  */  .oTX_BUSY  (u_sys_if.tx_busy  ),
    /*  output  */  .oRX_VALID (u_sys_if.rx_valid ),
    /*  output  */  .oRX_DATA  (u_sys_if.rx_data  ),
    /*  output  */  .oRX_FERR  (u_sys_if.rx_ferr  ),
    /*  output  */  .oRX_OVR   (u_sys_if.rx_ovr   ),
    /*  input   */  .iRX_READY (u_sys_if.rx_ready ),
    /*  output  */  .oTXD      (u_line_if.txd     ),
    /*  input   */  .iRXD      (u_line_if.rxd     )
    );

    //==========================================================================
    // ③ SVA bind : 연결식은 uart_top 스코프에서 해석 (DATA_W, oTX_READY 등은 uart_top 의 이름)
    //==========================================================================
    bind uart_top uart_sva #(
        .DATA_W (DATA_W)
    ) u_sva (
    /*  input   */  .iCLK      (iCLK     ),
    /*  input   */  .iRST_N    (iRST_N   ),
    /*  input   */  .iLOOPBACK (iLOOPBACK),
    /*  input   */  .iTX_VALID (iTX_VALID),
    /*  input   */  .iTX_DATA  (iTX_DATA ),
    /*  input   */  .iTX_READY (oTX_READY),
    /*  input   */  .iRX_VALID (oRX_VALID),
    /*  input   */  .iRX_DATA  (oRX_DATA ),
    /*  input   */  .iRX_FERR  (oRX_FERR ),
    /*  input   */  .iRX_READY (iRX_READY),
    /*  input   */  .iRX_OVR   (oRX_OVR  ),
    /*  input   */  .iTXD      (oTXD     )
    );

    //==========================================================================
    // ④ UVM 시작
    //==========================================================================
    initial begin
        uvm_config_db #(virtual uart_sys_if)::set(null, "uvm_test_top", "sys_vif", u_sys_if);
        uvm_config_db #(virtual uart_line_if)::set(null, "uvm_test_top", "line_vif", u_line_if);
        run_test("uart_basic_test");
    end

    initial begin
        if ($test$plusargs("DUMP")) begin
            $dumpfile("tb_top.vcd");
            $dumpvars(0, tb_top);
        end
    end

    // TIMEOUT : random_test 도 보통 2 ms 안쪽 (간격 분포 평균 기준 추정). 여유를 크게 둔다.
    initial begin
        #50ms;
        `uvm_fatal("TIMEOUT", "[tb_top] TIMEOUT : objection 이 내려가지 않음")
    end
endmodule


//------------------------------------------------------------------------------
// 7. 실행 결과 읽는 법
//   | test               | [SCB] 예상 (seed 무관 값)                              | 비고                         |
//   |--------------------|-------------------------------------------------------|------------------------------|
//   | uart_basic_test    | tx_match=6  rx_match=12 mismatch=0 ovr=0 tx_b2b=5      | cg_gap short_gap 0 hit        |
//   | uart_random_test   | tx_match=60 rx_match=90 mismatch=0 ovr=0               | tx_b2b, coverage 는 seed 의존 |
//   | uart_b2b_test      | tx_match=16 rx_match=32 mismatch=0 ovr=0 tx_b2b=15     |                              |
//   | uart_ferr_test     | tx_match=0  rx_match=25 mismatch=0 ovr=0               | cp_rx_ferr 두 bin            |
//   | uart_baud_var_test | tx_match=0  rx_match=40 mismatch=0 ovr=0               | cg_line=100.0%               |
//   | uart_overrun_test  | tx_match=0  rx_match=2  mismatch=0 ovr=2               | cp_rx_wait ovr bin           |
//   마지막 줄 : UVM_INFO ... [RESULT] [tb_top] PASS  test=<이름>, Report Summary 의 UVM_ERROR : 0
//
//   한 테스트로 모든 covergroup 이 100 % 가 되지는 않는다 (예 : basic 은 short_gap, ferr=1 이 비어 있음).
//   여러 테스트의 커버리지를 병합해서 본다 → 7_4_coverage_debug.md.
//
//   버그 주입 연습 (검증 계획 5 절 "체커가 살아 있는지")
//     (a) uart_rx 의 start 확인을 TW'(OS_RATE/2 - 1) → TW'(OS_RATE/2 - 5) 로 (샘플을 4 tick 당김)
//         → stop 샘플이 148~149 tick : 1.03(stop 시작 148.3 tick) 프레임에서만 "확률적으로" ferr 오판.
//           0.97/1.00 은 통과. baud_var_test 의 1.03 프레임 8 개가 모두 통과할 확률도 수 % 있다
//           → seed 여러 개로 돌려야 잡힌다 (체커가 살아 있어도 자극이 약하면 놓친다는 예)
//     (b) oFERR <= !rxd_sync 를 1'b0 으로 → ferr_test 의 RX MISMATCH (exp ferr=1, act 0)
//     (c) uart_tx 의 bit_end 를 tick_cnt == OS_RATE-2 로 → TXMON "비트 폭" 에러 (C3)
//     (d) RX 출력 정책을 "덮어쓰기" 로 → overrun_test 의 [OVR] 붙잡힌 출력 에러 + RX MISMATCH
//   +UVM_VERBOSITY=UVM_HIGH 로 MATCH 로그를 한 줄씩 볼 수 있다.
//------------------------------------------------------------------------------
