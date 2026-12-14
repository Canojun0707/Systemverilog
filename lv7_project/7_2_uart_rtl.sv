//==============================================================================
// 파일 : 7_2_uart_rtl.sv
// 주제 : [Lv.7 / 7-2] ★ RTL 설계 : 소형 UART IP (8N1, 16x 오버샘플링, loopback)
// 실행 : xrun -sv 7_2_uart_rtl.sv -top ex7_2
//        (xsim) xvlog -sv 7_2_uart_rtl.sv ; xelab ex7_2 -s ex7_2 ; xsim ex7_2 -R
//------------------------------------------------------------------------------
// 핵심 요약
//   - 스펙은 7_1_uart_spec.md, 검증 계획은 7_1_uart_verif_plan.md. 이 파일은 그 스펙의 구현이다.
//   - 구성 : uart_baud_gen(16x tick) → uart_tx(THR+TSR 시프트) / uart_rx(2-flop 동기화 + 16x 샘플)
//            → uart_top(loopback 먹스). 모두 단일 클럭 iCLK, 비동기 active-low 리셋 iRST_N.
//   - 시스템 쪽은 valid/ready (2-8 규칙 그대로). 라인 쪽은 idle=1, start=0, LSB 먼저, stop=1.
//   - iRXD 는 "다른 클럭(상대 장치)" 에서 온 비동기 신호 → 반드시 2-flop 동기화기를 거친다.
//     1 비트 신호이고 16x 로 다시 샘플하므로 2-flop 으로 충분하다 (멀티비트가 아님).
//   - RX 는 start 비트 중앙(8 tick)에서 한 번 더 확인 → 짧은 글리치는 false start 로 버린다.
//     이후 16 tick 마다 비트 중앙을 샘플. stop 이 0 이면 oRX_FERR=1 로 바이트와 함께 전달.
//   - 허용 보오 오차(이 구현, 계산값) : 상대 장치가 -4.4% ~ +5.6% 범위면 stop 비트까지 맞게 샘플.
//   - TB ex7_2 : loopback / TX 라인 디코드 / RX 라인 주입(±3%, framing error) / overrun / 글리치.
//==============================================================================
`timescale 1ns/1ps


//------------------------------------------------------------------------------
// 1. 블록도와 신호 흐름
//
//                 uart_top
//   ┌───────────────────────────────────────────────────────────────────┐
//   │  uart_baud_gen ── tick (OS_DIV 클럭마다 1 클럭 펄스) ──┬──────┐     │
//   │                                                     ▼      ▼     │
//   │  iTX_VALID/iTX_DATA ─▶ [THR]─▶[TSR] uart_tx ─ tx_line ─┬─▶ 먹스 ─▶ oTXD
//   │  oTX_READY ◀─ !THR_full                                │          │
//   │                                                        │(loopback)│
//   │  iRXD ─────────────────────────────▶ 먹스 ─ rx_line ─▶ uart_rx     │
//   │                                       ▲                 │ 2-flop  │
//   │                                       └─ tx_line ◀──────┘ sync    │
//   │  oRX_VALID/oRX_DATA/oRX_FERR ◀─ [출력 레지스터] ◀─ 16x 샘플 FSM     │
//   │  iRX_READY ─▶                    oRX_OVR (덮어쓰기 대신 버림, 1 클럭 펄스) │
//   └───────────────────────────────────────────────────────────────────┘
//
//   왜 tick 을 TX/RX 가 공유하나 : 분주기는 카운터 하나면 된다 (16550 계열도 같은 구조).
//   TX 는 tick 16 개 = 1 비트, RX 는 tick 16 개 = 1 비트 + 중앙 샘플 위치 계산에 같은 tick 사용.
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 2. 보오 분주 계산 (OS_RATE = 16)
//
//   OS_DIV = round(CLK_HZ / (16 * BAUD))      ← 정수 나눗셈 반올림 : (a + b/2) / b
//   실제 보오 = CLK_HZ / (16 * OS_DIV),  오차 = (실제 - 목표) / 목표
//
//   | CLK_HZ  | BAUD      | 이상적 분주 | OS_DIV | 실제 보오   | 오차    |
//   |---------|-----------|------------|--------|-------------|---------|
//   | 50 MHz  | 115200    | 27.127     | 27     | 115740.7    | +0.47 % |
//   | 100 MHz | 115200    | 54.253     | 54     | 115740.7    | +0.47 % |
//   | 48 MHz  | 115200    | 26.042     | 26     | 115384.6    | +0.16 % |
//   | 16 MHz  | 9600      | 104.167    | 104    | 9615.4      | +0.16 % |
//   | 100 MHz | 1562500   | 4.000      | 4      | 1562500.0   |  0.00 % |  ← TB 설정
//
//   - 양쪽 장치의 오차가 "합쳐져서" 아래 허용 범위(5 절)를 넘으면 안 된다.
//     보통 장치 하나당 ±2% 이내를 목표로 잡는다.
//   - TB 는 100 MHz / 1.5625 Mbaud 로 OS_DIV=4 → 1 비트 = 64 클럭 = 640 ns, 1 프레임 = 6.4 us.
//     실제 보오(115200)로 시뮬하면 1 프레임이 수만 클럭이라 느리다. 검증은 작은 분주로 한다.
//   - OS_DIV < 1 (BAUD 가 너무 큼) 은 파라미터 오류. RTL 에 initial/$error 를 넣지 않고
//     TB 에서 검사한다 (CLAUDE.md : 합성 파일에 시뮬 전용 구문 금지).
//------------------------------------------------------------------------------
module uart_baud_gen #(
    parameter int OS_DIV = 4                    // 1 이상 : tick 주기 (클럭 수)
) (
    input  logic iCLK,
    input  logic iRST_N,
    output logic oTICK                          // OS_DIV 클럭마다 1 클럭 high
);
    // OS_DIV=1 이면 $clog2(1)=0 → 0 비트 레지스터가 되므로 최소 1 비트로 막는다
    localparam int DW = (OS_DIV > 1) ? $clog2(OS_DIV) : 1;

    logic [DW-1:0] div_cnt;

    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) begin
            div_cnt <= '0;
            oTICK   <= 1'b0;
        end else if (div_cnt == DW'(OS_DIV - 1)) begin
            div_cnt <= '0;
            oTICK   <= 1'b1;                    // 레지스터 출력 → 글리치 없는 펄스
        end else begin
            div_cnt <= div_cnt + 1'b1;
            oTICK   <= 1'b0;
        end
    end
endmodule
//  (참고) tick 은 "클럭 인에이블" 이다. tick 으로 새 클럭을 만들지 않는다 (클럭 게이팅/분주
//         클럭은 STA·CDC 를 복잡하게 만든다). 모든 플롭은 iCLK 하나로 돌고 tick 일 때만 진행.


//------------------------------------------------------------------------------
// 3. uart_tx : THR(holding) + TSR(shift) 2 단 구조
//
//   왜 2 단인가
//     - TSR 하나만 있으면 프레임 전송 중 내내 oREADY=0 → 다음 바이트는 stop 이 끝난 뒤에야
//       받을 수 있고, 받은 뒤 tick 을 기다리느라 프레임 사이에 빈틈이 생긴다.
//     - THR 이 있으면 전송 중에도 다음 바이트를 미리 받아 둔다. stop 의 마지막 tick 에서
//       바로 TSR 로 옮겨 start 를 시작 → 연속 전송(back-to-back) 시 프레임 간 간격 0.
//
//   oREADY = !thr_full   (valid 와 무관 → 2-8 규칙 1 을 지킴, 플롭 출력 → 타이밍 깨끗)
//
//   상태와 라인 값 (모든 상태 전이는 tick 에서만, 1 비트 = tick 16 개)
//     T_IDLE  : 라인 1. thr_full 이고 tick 이면 TSR ← THR, T_START
//     T_START : 라인 0 (16 tick)
//     T_DATA  : 라인 tsr[0] (비트마다 16 tick, 끝나면 tsr >> 1)  × DATA_W 비트
//     T_STOP  : 라인 1 (16 tick). 끝에서 thr_full 이면 바로 T_START, 아니면 T_IDLE
//
//   oTXD 는 레지스터 출력이다 (상태를 보고 다음 클럭에 갱신 → 1 클럭 늦음).
//     조합 출력이면 상태 디코딩 중 글리치가 라인에 나가 상대 RX 가 false start 를 볼 수 있다.
//     모든 비트가 똑같이 1 클럭 늦으므로 비트 폭은 정확히 16*OS_DIV 클럭.
//
//   타이밍 (OS_DIV=4, 바이트 8'h55 = 0101_0101, LSB 먼저 → 1,0,1,0,1,0,1,0)
//     clk     : e0   e1  ...  e65  ...  e129 ...            e577 ... e641
//     state   : IDLE→START    DATA(b0)  DATA(b1)            STOP     IDLE
//     oTXD    : 1    0   ...  1    ...  0    ... (64 클럭마다) 1   ...  1
//     → oTXD 의 에지 간격이 모두 64 클럭 = 640 ns (TB 시나리오 B 에서 검사)
//------------------------------------------------------------------------------
module uart_tx #(
    parameter int DATA_W  = 8,
    parameter int OS_RATE = 16
) (
    input  logic              iCLK,
    input  logic              iRST_N,
    input  logic              iTICK,
    // 시스템 쪽 (valid/ready)
    input  logic              iVALID,
    input  logic [DATA_W-1:0] iDATA,
    output logic              oREADY,
    output logic              oBUSY,        // THR 에 데이터가 있거나 전송 중
    // 라인 쪽
    output logic              oTXD
);
    localparam int TW = $clog2(OS_RATE);
    localparam int BW = (DATA_W > 1) ? $clog2(DATA_W) : 1;

    typedef enum logic [1:0] {
        T_IDLE  = 2'd0,
        T_START = 2'd1,
        T_DATA  = 2'd2,
        T_STOP  = 2'd3
    } tx_state_t;                           // 4 상태를 2 비트에 꽉 채움 → 도달 불가 인코딩 없음

    tx_state_t         state;
    logic [TW-1:0]     tick_cnt;
    logic [BW-1:0]     bit_cnt;
    logic [DATA_W-1:0] thr, tsr;
    logic              thr_full;
    logic              fire, bit_end, load;

    //==========================================================================
    // 조합 : 핸드셰이크와 진행 조건
    //   fire    : 시스템이 바이트를 넘겨줌 (THR 이 비어 있을 때만)
    //   bit_end : 현재 비트의 16 번째 tick
    //   load    : THR → TSR 이동 (IDLE 에서 tick, 또는 STOP 의 마지막 tick)
    //   fire 는 !thr_full, load 는 thr_full 이 조건 → 같은 클럭에 둘 다 일어날 수 없다.
    //==========================================================================
    assign oREADY  = !thr_full;
    assign fire    = iVALID && !thr_full;
    assign bit_end = iTICK && (tick_cnt == TW'(OS_RATE - 1));
    assign load    = thr_full && (((state == T_IDLE) && iTICK) ||
                                  ((state == T_STOP) && bit_end));
    assign oBUSY   = thr_full || (state != T_IDLE);

    //==========================================================================
    // THR (holding register)
    //==========================================================================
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

    //==========================================================================
    // 송신 FSM + TSR
    //==========================================================================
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
                        tsr      <= tsr >> 1;           // 다음 비트를 tsr[0] 으로
                        if (bit_cnt == BW'(DATA_W - 1)) state   <= T_STOP;
                        else                            bit_cnt <= bit_cnt + 1'b1;
                    end else if (iTICK) begin
                        tick_cnt <= tick_cnt + 1'b1;
                    end
                end
                T_STOP: begin
                    if (bit_end) begin
                        tick_cnt <= '0;
                        if (load) begin                 // 다음 바이트가 대기 중 → 간격 0
                            tsr   <= thr;
                            state <= T_START;
                        end else begin
                            state <= T_IDLE;
                        end
                    end else if (iTICK) begin
                        tick_cnt <= tick_cnt + 1'b1;
                    end
                end
                default: state <= T_IDLE;              // 2 비트 꽉 찬 enum 이지만 습관적으로 둔다
            endcase
        end
    end

    //==========================================================================
    // 라인 출력 레지스터 : 리셋 값 1 (idle = mark). 0 으로 리셋하면 상대 RX 가
    //   리셋 동안 "긴 start 비트(break)" 로 본다.
    //==========================================================================
    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) begin
            oTXD <= 1'b1;
        end else begin
            case (state)
                T_START: oTXD <= 1'b0;
                T_DATA : oTXD <= tsr[0];
                default: oTXD <= 1'b1;                 // T_IDLE, T_STOP
            endcase
        end
    end
endmodule


//------------------------------------------------------------------------------
// 4. CDC : iRXD 2-flop 동기화기
//
//   iRXD 는 상대 장치의 클럭으로 만들어진 신호다. 우리 iCLK 와 위상 관계가 없으므로
//   setup/hold 창 안에서 바뀔 수 있다 → 첫 플롭이 메타스테이블(0 도 1 도 아닌 상태)이 될 수 있다.
//
//     iRXD ──▶ [rxd_meta] ──▶ [rxd_sync] ──▶ FSM
//               ↑ 메타 가능       ↑ 한 클럭 동안 안정될 시간을 줌
//
//   - 첫 플롭이 메타가 되어도 한 클럭 주기(10 ns) 안에 0/1 로 정착할 확률이 매우 높다.
//     MTBF = e^(t_r / τ) / (T_0 · f_clk · f_data)   (t_r : 정착 가능 시간 ≈ 1 클럭 - setup)
//     τ, T_0 는 공정/라이브러리 값이라 벤더 문서를 본다. 플롭 하나 더 → t_r 이 1 클럭 늘어
//     MTBF 가 지수적으로 커진다.
//   - 1 비트 신호라서 2-flop 으로 충분하다. 멀티비트 버스를 이렇게 넘기면 비트마다 정착 시점이
//     달라 엉뚱한 값이 잡힌다 → 핸드셰이크 / async FIFO (7-6 선택 주제 참고).
//   - 동기화 지연 2~3 클럭은 문제 없다 : 1 tick = OS_DIV 클럭이고, start 검출과 비트 샘플이
//     "같은 지연" 을 겪으므로 샘플 위치는 상대적으로 그대로다 (5 절).
//   - 리셋 값은 1 (idle). 0 으로 리셋하면 리셋 해제 직후 FSM 이 start 비트로 착각한다.
//   - (* ASYNC_REG = "TRUE" *) : Vivado 에게 "동기화기 플롭" 임을 알려 두 플롭을 가까이 배치하고
//     타이밍/CDC 리포트에서 인식하게 한다. 다른 툴은 모르는 attribute 를 무시한다.
//   - 동기화기 앞에 조합 논리를 두지 않는 것이 원칙 (글리치가 메타 확률을 키운다).
//     uart_top 의 loopback 먹스가 이 원칙의 예외인데, 이유는 6 절에서 설명.
//
//   나쁜 예 : FSM 이 iRXD 를 바로 본다
//     if (iTICK && !iRXD) state <= R_START;
//     → iRXD 가 setup 창에서 바뀌면 state 의 비트 일부만 바뀌어 정의되지 않은 상태로 갈 수 있다.
//       시뮬에서는 절대 재현되지 않는다 (시뮬은 메타스테이블을 모델링하지 않음).
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 5. uart_rx : 16x 오버샘플링 수신기
//
//   샘플 위치 (tick 단위, E = 라인이 실제로 떨어진 시각)
//     T0 : IDLE 에서 tick 마다 rxd_sync 를 보다가 처음 0 을 본 tick. E ≤ T0 < E + 1 tick
//     T0 +   8 : start 중앙 확인. 여전히 0 이면 진짜 start, 1 이면 글리치 → IDLE
//     T0 +  24 : bit0 중앙         (bit k : T0 + 24 + 16k)
//     T0 + 152 : stop 중앙. 1 이면 정상, 0 이면 framing error
//
//     라인(송신측 기준)  |start  |b0     |b1  ...  |b7     |stop   |
//     tick (E 기준)      0      16      32        128     144     160
//     샘플 (T0 기준)         8      24     40 ...      136     152
//     → 샘플은 비트 중앙 + 0 ~ 1 tick (T0 가 E 보다 최대 1 tick 늦으므로)
//
//   허용 보오 오차 (상대 송신기 비트 길이 = 16·(1+e) tick 이라고 할 때)
//     stop 샘플 시각 s ∈ [152, 153) tick 이 stop 구간 [144(1+e), 160(1+e)) 안에 있어야 함
//       빠른 송신기 (e<0) : 153 ≤ 160(1+e) → e ≥ -4.375 %
//       느린 송신기 (e>0) : 144(1+e) ≤ 152 → e ≤ +5.556 %
//     동기화기 지연은 검출과 샘플에 똑같이 들어가 상쇄된다 (±1 클럭 지터만 남음).
//     → TB 에서 ±3% 로 확인 (예 : e=+3% 이면 stop 시작 148.3 < 152, e=-3% 이면 끝 155.2 > 153)
//
//   stop 샘플 뒤 바로 IDLE 로 간다 (stop 비트 끝까지 기다리지 않음).
//     → 빠른 송신기가 stop 직후 바로 다음 start 를 보내도 놓치지 않는다.
//
//   framing error 뒤 R_BREAK : 라인이 계속 0 (break 조건) 이면 IDLE 로 가자마자 또 start 로
//     보고 0x00 + FERR 를 무한히 만든다. 라인이 1 로 돌아올 때까지 기다린다.
//
//   출력 레지스터 (valid/ready)
//     - 프레임 완료 시 출력이 비었거나(!oVALID) 이번 에지에 소비되면(iREADY) 새 바이트 저장
//     - 아직 안 가져갔으면 새 바이트를 버리고 oOVR 1 클럭 펄스 (먼저 받은 바이트 보존 정책)
//     - oVALID 는 소비될 때까지 유지, oDATA/oFERR 도 그동안 안 바뀜 (2-8 규칙 2)
//------------------------------------------------------------------------------
module uart_rx #(
    parameter int DATA_W  = 8,
    parameter int OS_RATE = 16              // 짝수
) (
    input  logic              iCLK,
    input  logic              iRST_N,
    input  logic              iTICK,
    // 라인 쪽 (비동기)
    input  logic              iRXD,
    // 시스템 쪽 (valid/ready)
    output logic              oVALID,
    output logic [DATA_W-1:0] oDATA,
    output logic              oFERR,        // oVALID 와 함께 유효 : 이 바이트의 stop 이 0 이었음
    input  logic              iREADY,
    output logic              oOVR          // 1 클럭 펄스 : 새 바이트를 버렸음
);
    localparam int TW = $clog2(OS_RATE);
    localparam int BW = (DATA_W > 1) ? $clog2(DATA_W) : 1;

    typedef enum logic [2:0] {
        R_IDLE  = 3'd0,
        R_START = 3'd1,
        R_DATA  = 3'd2,
        R_STOP  = 3'd3,
        R_BREAK = 3'd4                      // 5~7 은 도달 불가 → default 로 IDLE 복귀
    } rx_state_t;

    (* ASYNC_REG = "TRUE" *) logic rxd_meta;
    (* ASYNC_REG = "TRUE" *) logic rxd_sync;

    rx_state_t         state;
    logic [TW-1:0]     tick_cnt;
    logic [BW-1:0]     bit_cnt;
    logic [DATA_W-1:0] shreg;
    logic              stop_sample;

    //==========================================================================
    // 2-flop 동기화기 (4 절)
    //==========================================================================
    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) begin
            rxd_meta <= 1'b1;                   // idle 레벨로 리셋
            rxd_sync <= 1'b1;
        end else begin
            rxd_meta <= iRXD;
            rxd_sync <= rxd_meta;
        end
    end

    //==========================================================================
    // stop 비트 중앙 샘플 순간 (프레임 완료)
    //==========================================================================
    assign stop_sample = (state == R_STOP) && iTICK && (tick_cnt == TW'(OS_RATE - 1));

    //==========================================================================
    // 수신 FSM
    //==========================================================================
    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) begin
            state    <= R_IDLE;
            tick_cnt <= '0;
            bit_cnt  <= '0;
            shreg    <= '0;
        end else begin
            case (state)
                R_IDLE: begin
                    if (iTICK && !rxd_sync) begin       // T0
                        tick_cnt <= '0;
                        state    <= R_START;
                    end
                end
                R_START: begin
                    if (iTICK) begin
                        if (tick_cnt == TW'(OS_RATE/2 - 1)) begin   // T0 + 8 : start 중앙
                            tick_cnt <= '0;
                            bit_cnt  <= '0;
                            if (rxd_sync) state <= R_IDLE;          // 1 이면 글리치 → 버림
                            else          state <= R_DATA;
                        end else begin
                            tick_cnt <= tick_cnt + 1'b1;
                        end
                    end
                end
                R_DATA: begin
                    if (iTICK) begin
                        if (tick_cnt == TW'(OS_RATE - 1)) begin     // 비트 중앙
                            tick_cnt <= '0;
                            shreg    <= {rxd_sync, shreg[DATA_W-1:1]};  // LSB 먼저 → 오른쪽 시프트
                            if (bit_cnt == BW'(DATA_W - 1)) state   <= R_STOP;
                            else                            bit_cnt <= bit_cnt + 1'b1;
                        end else begin
                            tick_cnt <= tick_cnt + 1'b1;
                        end
                    end
                end
                R_STOP: begin
                    if (iTICK) begin
                        if (tick_cnt == TW'(OS_RATE - 1)) begin     // stop 중앙 = stop_sample
                            tick_cnt <= '0;
                            if (rxd_sync) state <= R_IDLE;
                            else          state <= R_BREAK;         // framing error
                        end else begin
                            tick_cnt <= tick_cnt + 1'b1;
                        end
                    end
                end
                R_BREAK: begin
                    if (rxd_sync) state <= R_IDLE;     // 라인이 idle 로 돌아올 때까지
                end
                default: state <= R_IDLE;               // 5~7 (도달 불가) 에서 복구
            endcase
        end
    end

    //==========================================================================
    // 출력 레지스터 (valid/ready)
    //   같은 always 안에서 oVALID 에 두 번 <= 할 수 있다 : 나중 것이 이긴다.
    //   → "소비되면 내림" 을 먼저 쓰고 "새 바이트면 올림" 을 뒤에 써서 동시 발생 시 올림이 이김.
    //==========================================================================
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
                    oOVR   <= 1'b1;                     // 앞 바이트를 안 가져감 → 새 바이트 버림
                end
            end
        end
    end
endmodule


//------------------------------------------------------------------------------
// 6. uart_top : 분주기 + TX + RX + loopback
//
//   iLOOPBACK = 1 : rx_line ← tx_line (내부 연결), oTXD 는 1 (idle) 로 고정
//                   → 외부 라인에 아무것도 내보내지 않고 자기 자신을 시험 (16550 의 loopback 과 같은 개념)
//   iLOOPBACK = 0 : rx_line ← iRXD, oTXD ← tx_line
//
//   CDC 관점에서 loopback 먹스
//     - 먹스가 동기화기 "앞" 에 있다 → 원칙(앞에 조합 논리 금지) 위반처럼 보인다.
//     - 허용 근거 : 선택 신호 iLOOPBACK 은 준정적(quasi-static) 설정이고, 바꿀 때는 TX/RX 가
//       idle 이어야 한다(스펙). 선택이 고정되면 먹스는 그냥 배선 → 글리치 원천이 아님.
//       CDC 툴(Conformal CDC, Spyglass 등)은 경고를 낼 수 있고 waiver 사유로 위 내용을 적는다.
//     - 대안 : iRXD 를 먼저 동기화하고 그 뒤에서 먹스 → 경고가 없다. 대신 동기화기를 top 으로
//       빼야 해서 uart_rx 단독 재사용성이 떨어진다. 이 설계는 uart_rx 가 동기화기를 품는 쪽을 택함.
//     - tx_line 은 같은 iCLK 플롭 출력이라 동기화가 필요 없지만, 먹스 뒤라 같이 2 클럭 늦는다 (무해).
//
//   iLOOPBACK 을 프레임 도중 바꾸면 rx_line 이 중간에 끊겨 false start/깨진 바이트가 생긴다.
//   → 스펙 : oTX_BUSY=0 이고 RX 가 idle 일 때만 바꾼다. (검증 계획에서 "규칙 위반 시 동작 미정의")
//------------------------------------------------------------------------------
module uart_top #(
    parameter int CLK_HZ = 100_000_000,
    parameter int BAUD   = 1_562_500,
    parameter int DATA_W = 8
) (
    input  logic              iCLK,
    input  logic              iRST_N,
    input  logic              iLOOPBACK,
    // TX 시스템 쪽
    input  logic              iTX_VALID,
    input  logic [DATA_W-1:0] iTX_DATA,
    output logic              oTX_READY,
    output logic              oTX_BUSY,
    // RX 시스템 쪽
    output logic              oRX_VALID,
    output logic [DATA_W-1:0] oRX_DATA,
    output logic              oRX_FERR,
    output logic              oRX_OVR,
    input  logic              iRX_READY,
    // 라인
    output logic              oTXD,
    input  logic              iRXD
);
    localparam int OS_RATE = 16;
    localparam int OS_DIV  = (CLK_HZ + (OS_RATE * BAUD) / 2) / (OS_RATE * BAUD);  // 반올림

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
// 7. 셀프 리뷰 (CLAUDE.md "반드시 지적할 것" 7 항목)
//
//   | 항목        | 이 설계                                                              |
//   |-------------|---------------------------------------------------------------------|
//   | CDC         | iRXD 1 비트 → 2-flop(ASYNC_REG). loopback 먹스는 준정적 선택이라 waiver |
//   | 리셋        | 단일 비동기 리셋. 리셋 해제 동기화(rst_sync, 2-9 참고)는 상위에서 한다고 가정 |
//   | 래치        | always_comb 없음. 조합은 assign 뿐 → 래치 불가                          |
//   | 합성 불가   | RTL 에 initial/#지연/$display 없음 (TB 에만)                             |
//   | 비트폭      | TW/BW/DW 전부 파라미터에서 유도, 비교 상수는 TW'() 캐스트로 폭 맞춤        |
//   | FSM         | TX 2 비트(꽉 참), RX 3 비트(5 상태, 3 개 미사용 → default 복귀), 리셋 상태 IDLE |
//   | 타이밍 여유 | 모든 경로가 iCLK 한 클럭 안. 가장 긴 경로는 tick_cnt 비교 → 상태 갱신 정도  |
//   |             | RX 샘플 여유 : 비트 중앙 + 0~1 tick, 허용 보오 오차 -4.4 % ~ +5.6 %       |
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 8. self-checking TB : ex7_2
//    - 자극 : 시스템 쪽은 negedge 에서 구동 (sys_send), 라인 쪽 iRXD 는 클럭과 무관한 시각에
//             #지연으로 구동 (line_send) → 실제처럼 비동기. 동기화기가 이 때문에 필요하다.
//    - 관측 : posedge 에서 에지 직전 값을 읽는다 (rx 수집기, TX 라인 모니터) → race-free
//    - 시나리오
//        A. loopback : 방향성 6 바이트 + 랜덤 8 바이트 연속 전송, 수신 비교 + 연속 전송 시간 검사
//        B. TX 라인  : oTXD 를 TB 모니터가 디코드. 8'h55 로 에지 간격 = 정확히 640 ns 확인
//        C. RX 라인  : 정상 / +3% 느림 / -3% 빠름 / stop=0 (framing error) / 에러 뒤 복구
//        D. overrun  : iRX_READY=0 에서 2 바이트 → 두 번째 버림, oRX_OVR 1 번
//        E. 글리치   : 1/4 비트짜리 0 펄스 → false start 로 버려야 함 (출력 없음)
//------------------------------------------------------------------------------
module ex7_2;

    //==========================================================================
    // 파라미터 : 명세에서 다시 계산 (RTL 의 localparam 을 계층 참조로 베끼지 않는다)
    //==========================================================================
    localparam int  CLK_HZ  = 100_000_000;
    localparam int  BAUD    = 1_562_500;
    localparam real CLK_NS  = 10.0;
    localparam int  OS_RATE = 16;
    localparam int  OS_DIV  = (CLK_HZ + (OS_RATE * BAUD) / 2) / (OS_RATE * BAUD);  // 4
    localparam int  BIT_CLK = OS_RATE * OS_DIV;                                     // 64
    localparam real BIT_NS  = BIT_CLK * CLK_NS;                                     // 640.0
    localparam int  N_RAND  = 8;

    //==========================================================================
    // 신호 선언
    //==========================================================================
    logic       clk = 1'b0;
    logic       rst_n;
    logic       loopback;
    logic       tx_valid;
    logic [7:0] tx_data;
    logic       tx_ready;
    logic       tx_busy;
    logic       rx_valid;
    logic [7:0] rx_data;
    logic       rx_ferr;
    logic       rx_ovr;
    logic       rx_ready;
    logic       txd;
    logic       rxd;

    // 기대값/관측값 큐 : {ferr(또는 stop 에러), data}
    logic [8:0] exp_rx_q [$];
    logic [8:0] got_rx_q [$];
    logic [8:0] exp_tx_q [$];
    logic [8:0] got_tx_q [$];

    // TX 라인 모니터 작업 변수
    logic [7:0] mon_b;
    logic       mon_start;
    logic       mon_stop;

    // 에지 시각 기록 (시나리오 B)
    realtime    edge_t [$];
    bit         edge_rec = 1'b0;

    realtime    t0, t1;
    int         dur_clk;
    logic [7:0] rnd;
    int         ovr_cnt = 0;
    int         err_cnt = 0;
    int         chk_cnt = 0;

    //==========================================================================
    // DUT
    //==========================================================================
    uart_top #(
        .CLK_HZ (CLK_HZ),
        .BAUD   (BAUD  ),
        .DATA_W (8     )
    ) dut (
    /*  input   */  .iCLK      (clk     ),
    /*  input   */  .iRST_N    (rst_n   ),
    /*  input   */  .iLOOPBACK (loopback),
    /*  input   */  .iTX_VALID (tx_valid),
    /*  input   */  .iTX_DATA  (tx_data ),
    /*  output  */  .oTX_READY (tx_ready),
    /*  output  */  .oTX_BUSY  (tx_busy ),
    /*  output  */  .oRX_VALID (rx_valid),
    /*  output  */  .oRX_DATA  (rx_data ),
    /*  output  */  .oRX_FERR  (rx_ferr ),
    /*  output  */  .oRX_OVR   (rx_ovr  ),
    /*  input   */  .iRX_READY (rx_ready),
    /*  output  */  .oTXD      (txd     ),
    /*  input   */  .iRXD      (rxd     )
    );

    //==========================================================================
    // ① 클럭 (100 MHz)
    //==========================================================================
    always #(CLK_NS / 2.0) clk = ~clk;

    //==========================================================================
    // ④ 체커 1 : RX 시스템 쪽 수집기 (posedge, 에지 직전 값 = 이번 에지의 전송)
    //==========================================================================
    always @(posedge clk) begin
        if (rst_n === 1'b1) begin
            if (rx_valid && rx_ready) got_rx_q.push_back({rx_ferr, rx_data});
            if (rx_ovr)               ovr_cnt++;
        end
    end

    //==========================================================================
    // ④ 체커 2 : TX 라인 모니터 (상대 장치 RX 역할, 클럭 단위로 정확히 비트 중앙 샘플)
    //   oTXD 는 posedge 직후(NBA) 에 바뀐다. 하강 에지 뒤 posedge 를 BIT_CLK/2 번 세면
    //   start 비트 중앙, 그 뒤 BIT_CLK 번마다 각 비트 중앙. posedge 에서 읽으므로 직전 값.
    //==========================================================================
    initial begin : tx_line_mon
        wait (rst_n === 1'b1);
        forever begin
            @(negedge txd);
            repeat (BIT_CLK / 2) @(posedge clk);
            mon_start = txd;
            for (int i = 0; i < 8; i++) begin
                repeat (BIT_CLK) @(posedge clk);
                mon_b[i] = txd;
            end
            repeat (BIT_CLK) @(posedge clk);
            mon_stop = txd;
            if (mon_start !== 1'b0) begin
                err_cnt++;
                $display("%t ERROR TX 모니터 : start 중앙이 0 이 아님 (%b)", $realtime, mon_start);
            end
            got_tx_q.push_back({~mon_stop, mon_b});    // stop 이 1 이면 상위 비트 0
        end
    end

    // 에지 시각 기록기
    always @(txd) begin
        if (edge_rec) edge_t.push_back($realtime);
    end

    //==========================================================================
    // ② 자극 task
    //==========================================================================
    // 시스템 쪽 1 바이트 전송. 호출 시점은 negedge 여야 한다.
    //   posedge 에서 tx_ready 를 읽으면 에지 직전 값 → valid && ready 면 이번 에지에 전송됨.
    task automatic sys_send(input logic [7:0] b);
        tx_valid = 1'b1;
        tx_data  = b;
        do @(posedge clk); while (tx_ready !== 1'b1);
        @(negedge clk);
        tx_valid = 1'b0;
    endtask

    // 라인 쪽 1 프레임 (iRXD). scale : 비트 길이 배율 (1.03 = 3% 느린 송신기)
    task automatic line_send(input logic [7:0] b, input real scale, input logic stop_val);
        real bt;
        bt  = BIT_NS * scale;
        rxd = 1'b0;                     #(bt);
        for (int i = 0; i < 8; i++) begin
            rxd = b[i];                 #(bt);
        end
        rxd = stop_val;                 #(bt);
        rxd = 1'b1;
    endtask

    task automatic wait_tx_idle();
        do @(posedge clk); while (tx_busy !== 1'b0);
        repeat (BIT_CLK) @(posedge clk);       // 라인 모니터/RX 가 마지막 프레임을 마칠 시간
        @(negedge clk);
    endtask

    task automatic line_idle(input int bits);
        #(BIT_NS * bits);
        @(negedge clk);
    endtask

    //==========================================================================
    // ④ 체커 3 : 큐 비교 (크기 1 번 + 원소마다 1 번)
    //==========================================================================
    task automatic check_rx(input string tag);
        chk_cnt++;
        if (got_rx_q.size() != exp_rx_q.size()) begin
            err_cnt++;
            $display("%t ERROR %s : RX 개수 exp=%0d got=%0d", $realtime, tag, exp_rx_q.size(), got_rx_q.size());
        end
        foreach (exp_rx_q[i]) begin
            if (i < got_rx_q.size()) begin
                chk_cnt++;
                if (got_rx_q[i] !== exp_rx_q[i]) begin
                    err_cnt++;
                    $display("%t ERROR %s : RX[%0d] exp={ferr=%b,%h} got={ferr=%b,%h}", $realtime, tag, i,
                             exp_rx_q[i][8], exp_rx_q[i][7:0], got_rx_q[i][8], got_rx_q[i][7:0]);
                end
            end
        end
        $display("[ex7_2] %s : RX exp=%0d got=%0d", tag, exp_rx_q.size(), got_rx_q.size());
        exp_rx_q.delete();
        got_rx_q.delete();
    endtask

    task automatic check_tx(input string tag);
        chk_cnt++;
        if (got_tx_q.size() != exp_tx_q.size()) begin
            err_cnt++;
            $display("%t ERROR %s : TX 개수 exp=%0d got=%0d", $realtime, tag, exp_tx_q.size(), got_tx_q.size());
        end
        foreach (exp_tx_q[i]) begin
            if (i < got_tx_q.size()) begin
                chk_cnt++;
                if (got_tx_q[i] !== exp_tx_q[i]) begin
                    err_cnt++;
                    $display("%t ERROR %s : TX[%0d] exp=%h got=%h (bit8=stop 에러)", $realtime, tag, i,
                             exp_tx_q[i], got_tx_q[i]);
                end
            end
        end
        $display("[ex7_2] %s : TX exp=%0d got=%0d", tag, exp_tx_q.size(), got_tx_q.size());
        exp_tx_q.delete();
        got_tx_q.delete();
    endtask

    //==========================================================================
    // ① 리셋 + ② 시나리오
    //==========================================================================
    initial begin
        $timeformat(-9, 1, " ns", 12);

        if (OS_DIV < 1) begin
            $display("[ex7_2] 파라미터 오류 : OS_DIV=%0d (BAUD 가 너무 큼)", OS_DIV);
            $finish;
        end

        rst_n    = 1'b0;
        loopback = 1'b0;
        tx_valid = 1'b0;
        tx_data  = '0;
        rx_ready = 1'b1;
        rxd      = 1'b1;                    // 라인 idle
        repeat (5) @(posedge clk);
        @(negedge clk) rst_n = 1'b1;
        repeat (4) @(negedge clk);

        //----------------------------------------------------------------------
        // A. loopback : 14 바이트 연속. THR 덕분에 프레임 사이 간격 0
        //    첫 전송 에지 F 부터 busy 하강까지 = 14 × 640 클럭 + (첫 tick 까지 1~OS_DIV 클럭)
        //----------------------------------------------------------------------
        loopback = 1'b1;
        @(negedge clk);
        sys_send(8'h55);
        t0 = $realtime - CLK_NS / 2.0;      // sys_send 는 전송 에지 반 클럭 뒤 negedge 에서 끝남
        exp_rx_q.push_back({1'b0, 8'h55});
        sys_send(8'hAA);  exp_rx_q.push_back({1'b0, 8'hAA});
        sys_send(8'h00);  exp_rx_q.push_back({1'b0, 8'h00});
        sys_send(8'hFF);  exp_rx_q.push_back({1'b0, 8'hFF});
        sys_send(8'h01);  exp_rx_q.push_back({1'b0, 8'h01});
        sys_send(8'h80);  exp_rx_q.push_back({1'b0, 8'h80});
        repeat (N_RAND) begin
            rnd = 8'($urandom);
            sys_send(rnd);
            exp_rx_q.push_back({1'b0, rnd});
        end
        @(negedge tx_busy);
        t1      = $realtime;
        dur_clk = int'((t1 - t0) / CLK_NS);
        chk_cnt++;
        if (dur_clk < 14 * 10 * BIT_CLK + 1 || dur_clk > 14 * 10 * BIT_CLK + OS_DIV) begin
            err_cnt++;
            $display("%t ERROR A : 연속 전송 시간 %0d 클럭 (기대 %0d ~ %0d)", $realtime, dur_clk,
                     14 * 10 * BIT_CLK + 1, 14 * 10 * BIT_CLK + OS_DIV);
        end
        $display("[ex7_2] A duration   : %0d clk", dur_clk);     // 8961 ~ 8964 중 하나 (tick 위상에 따라)
        repeat (BIT_CLK) @(posedge clk);
        @(negedge clk);
        check_rx("A loopback");                                  // RX exp=14 got=14

        //----------------------------------------------------------------------
        // B. TX 라인 : loopback 해제 (둘 다 idle=1 이라 전환 글리치 없음)
        //----------------------------------------------------------------------
        loopback = 1'b0;
        line_idle(2);

        edge_rec = 1'b1;
        sys_send(8'h55);  exp_tx_q.push_back({1'b0, 8'h55});
        wait_tx_idle();
        edge_rec = 1'b0;

        // 8'h55 : start0, 1,0,1,0,1,0,1,0, stop1 → 에지 10 개, 간격 9 개 모두 BIT_NS
        chk_cnt++;
        if (edge_t.size() != 10) begin
            err_cnt++;
            $display("%t ERROR B : 에지 수 %0d (기대 10)", $realtime, edge_t.size());
        end
        for (int i = 1; i < edge_t.size(); i++) begin
            chk_cnt++;
            if ((edge_t[i] - edge_t[i-1] > BIT_NS + 0.001) || (edge_t[i] - edge_t[i-1] < BIT_NS - 0.001)) begin
                err_cnt++;
                $display("%t ERROR B : 에지 간격[%0d] = %0.3f ns (기대 %0.3f)", $realtime, i,
                         edge_t[i] - edge_t[i-1], BIT_NS);
            end
        end
        $display("[ex7_2] B edges      : %0d edges, bit=%0.1f ns", edge_t.size(), BIT_NS);  // 10 edges, bit=640.0 ns
        edge_t.delete();

        sys_send(8'hA5);  exp_tx_q.push_back({1'b0, 8'hA5});
        sys_send(8'h3C);  exp_tx_q.push_back({1'b0, 8'h3C});
        wait_tx_idle();
        check_tx("B tx line");                                   // TX exp=3 got=3
        check_rx("B rx quiet");                                  // RX exp=0 got=0 (RX 는 조용해야 함)

        //----------------------------------------------------------------------
        // C. RX 라인 : 클럭과 무관한 시각에서 시작 (#3.3 ns 어긋남)
        //----------------------------------------------------------------------
        #3.3;
        line_send(8'h5A, 1.00, 1'b1);  exp_rx_q.push_back({1'b0, 8'h5A});  line_idle(2);
        line_send(8'hC3, 1.03, 1'b1);  exp_rx_q.push_back({1'b0, 8'hC3});  line_idle(2);
        line_send(8'h3C, 0.97, 1'b1);  exp_rx_q.push_back({1'b0, 8'h3C});  line_idle(2);
        line_send(8'hA5, 1.00, 1'b0);  exp_rx_q.push_back({1'b1, 8'hA5});  line_idle(2);  // framing error
        line_send(8'h96, 1.00, 1'b1);  exp_rx_q.push_back({1'b0, 8'h96});  line_idle(2);  // 복구 확인
        check_rx("C rx line");                                   // RX exp=5 got=5

        //----------------------------------------------------------------------
        // D. overrun : rx_ready=0 → 첫 바이트는 출력 레지스터에 대기, 두 번째는 버려짐
        //----------------------------------------------------------------------
        rx_ready = 1'b0;
        line_send(8'h11, 1.00, 1'b1);  line_idle(2);
        line_send(8'h22, 1.00, 1'b1);  line_idle(2);

        chk_cnt++;
        if (rx_valid !== 1'b1 || rx_data !== 8'h11) begin
            err_cnt++;
            $display("%t ERROR D : 대기 중 출력 valid=%b data=%h (기대 1, 11)", $realtime, rx_valid, rx_data);
        end
        chk_cnt++;
        if (ovr_cnt != 1) begin
            err_cnt++;
            $display("%t ERROR D : overrun 횟수 %0d (기대 1)", $realtime, ovr_cnt);
        end
        rx_ready = 1'b1;
        repeat (3) @(negedge clk);
        exp_rx_q.push_back({1'b0, 8'h11});
        check_rx("D overrun");                                   // RX exp=1 got=1

        //----------------------------------------------------------------------
        // E. 글리치 : 1/4 비트(4 tick) 짜리 0 → start 중앙(8 tick)에서 1 이므로 버림
        //----------------------------------------------------------------------
        #1.7;
        rxd = 1'b0;  #(BIT_NS / 4.0);
        rxd = 1'b1;
        line_idle(3);
        check_rx("E glitch");                                    // RX exp=0 got=0

        //----------------------------------------------------------------------
        // 결과 : A 16 + B 15 + C 6 + D 4 + E 1 = 42
        //----------------------------------------------------------------------
        if (err_cnt == 0) $display("[ex7_2] PASS  checks=%0d", chk_cnt);   // [ex7_2] PASS  checks=42
        else              $display("[ex7_2] FAIL  errors=%0d checks=%0d", err_cnt, chk_cnt);
        $finish;
    end

    //==========================================================================
    // 파형 덤프
    //==========================================================================
    initial begin
        $dumpfile("ex7_2.vcd");
        $dumpvars(0, ex7_2);
    end

    //==========================================================================
    // 타임아웃 (전체 약 200 us 예상)
    //==========================================================================
    initial begin
        #2ms;
        $display("[ex7_2] TIMEOUT");
        $finish;
    end

endmodule
