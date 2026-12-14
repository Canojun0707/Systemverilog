//==============================================================================
// 파일 : 2_5_fsm_project.sv
// 주제 : [Lv.2 / 2-5] ★ 중간 과제 풀이 — 교차로 신호등 제어기 (FSM + 타이머 데이터패스)
// 실행 : xrun -sv 2_5_fsm_project.sv -top ex2_5
//------------------------------------------------------------------------------
// 핵심 요약
//   - 설계 순서 : 명세(포트·상태도·타이밍) → 제어기/데이터패스 분리 → RTL → TB 시나리오.
//   - 제어기(FSM) 는 "언제 무엇을" 결정, 데이터패스(타이머) 는 "세기" 만 한다.
//     둘 사이는 load / load_val / done 세 신호로만 대화한다.
//   - 시간 값(녹색·황색 길이)은 parameter. 타이머 폭은 $clog2 로 유도한다.
//   - 공용 타입(색 enum, 출력 struct, 상태 enum)은 package 로 묶어 모든 모듈이 공유한다.
//   - 출력은 state_nx 를 디코드해서 FF 로 받는다 → state 와 같은 사이클, glitch 없음.
//   - TB 는 "불변 조건(안전) + 구간 길이 + 전이 순서" 를 매 사이클 감시하고,
//     시나리오별 지연(latency)을 출력한다.
//==============================================================================
`timescale 1ns/1ps


//------------------------------------------------------------------------------
// 0. 명세
//
//  [동작]
//   - 평소에는 주도로(main) 녹색, 부도로(side) 적색.
//   - 주도로 녹색은 최소 MAIN_G_MIN 사이클 유지 (부도로 차가 계속 와도 보장).
//   - 최소 시간 이후 부도로 차 감지(iCAR_SIDE=1) 또는 보행자 요청이 남아 있으면
//     주도로 황색(YEL) → 다음으로 넘어간다.
//       · 보행자 요청이 있으면 : 보행(WALK, 양쪽 적색 + oLIGHT.walk=1) PED_WALK 사이클
//       · 아니면               : 부도로 녹색 SIDE_G → 부도로 황색 YEL
//     그 뒤 다시 주도로 녹색.
//   - 보행자 버튼(iPED_REQ)은 1 사이클 펄스. 제어기가 ped_pend 에 기억해 둔다.
//     보행 상태로 "들어가는 순간" 지워진다. 그 사이클에 다시 눌린 것은 무시(이미 건널 차례).
//   - 보행자 > 부도로 차 우선순위. 둘 다 있으면 보행 먼저, 부도로는 다음 차례.
//   - 한 번 황색이 시작되면 차가 사라져도 되돌리지 않는다 (명세 단순화).
//
//  [포트]  (tl_top)
//   이름        | 방향 | 폭               | 설명
//   ------------+------+------------------+----------------------------------------
//   iCLK        | in   | 1                | 시스템 클럭
//   iRST_N      | in   | 1                | 비동기 active-low 리셋 (해제는 동기화됐다고 가정)
//   iCAR_SIDE   | in   | 1                | 부도로 차 감지 (레벨)
//   iPED_REQ    | in   | 1                | 보행자 버튼 (1 사이클 펄스)
//   oLIGHT      | out  | light_t (5비트)  | {main_c[1:0], side_c[1:0], walk}
//   oSTATE      | out  | state_t (3비트)  | 디버그용 현재 상태
//
//   ※ CDC : 이 예제는 입력이 iCLK 에 동기라고 가정한다. 실제 센서·버튼은 비동기이므로
//          1비트 2-flop 동기화기 + 디바운스(버튼 채터링 제거) 를 앞단에 둬야 한다.
//
//  [상태도]
//
//      (리셋)
//        |
//        v        done && (car || ped_pend)              done && !ped_pend
//    +--------+ ---------------------------> +--------+ -------------------> +--------+
//    | MAIN_G |                              | MAIN_Y |                      | SIDE_G |
//    +--------+                              +--------+                      +--------+
//      ^    ^                                     |                               |
//      |    |                                     | done && ped_pend              | done
//      |    |               done            +------------+                   +--------+
//      |    +------------------------------ |  PED_WALK  |                   | SIDE_Y |
//      |                                    +------------+                   +--------+
//      |                                                                          |
//      +----------------------------------- done ---------------------------------+
//
//    (그 외 조건에서는 현재 상태 유지. 불법 코드는 다음 에지에 MAIN_G 로 복구)
//
//    상태       | main   | side   | walk | 머무는 시간
//    -----------+--------+--------+------+-------------------------------
//    S_MAIN_G   | GREEN  | RED    | 0    | 최소 MAIN_G_MIN, 요청 없으면 무한
//    S_MAIN_Y   | YELLOW | RED    | 0    | YEL
//    S_SIDE_G   | RED    | GREEN  | 0    | SIDE_G
//    S_SIDE_Y   | RED    | YELLOW | 0    | YEL
//    S_PED_WALK | RED    | RED    | 1    | PED_WALK
//
//  [타이밍] MAIN_G_MIN=6, YEL=2, SIDE_G=4. 주도로 최소 시간이 이미 지난 상태에서 차 도착.
//    사이클    : c0  c1  c2  c3  c4  c5  c6  c7  c8  c9
//    car       :  1   1   1   0   0   0   0   0   0   0
//    state     : MG  MY  MY  SG  SG  SG  SG  SY  SY  MG
//    timer cnt :  0   1   0   3   2   1   0   1   0   5
//    done      :  1   0   1   0   0   0   1   0   1   0
//    load      :  1   0   1   0   0   0   1   0   1   0
//    → 상태에 들어가는 에지에서 (길이-1) 을 load, 0 이 되는 사이클이 그 상태의 마지막.
//      그래서 상태 길이 = 정확히 N 사이클.
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 1. package : 공용 타입과 디코드 함수
//    package 는 사용하는 모듈보다 "먼저" 컴파일돼야 한다 → 파일 맨 위에 둔다.
//------------------------------------------------------------------------------
package tl_pkg;

    // 신호등 색 : 2비트 enum
    typedef enum logic [1:0] {
        RED    = 2'd0,
        YELLOW = 2'd1,
        GREEN  = 2'd2
    } color_t;

    // 출력 묶음 : packed struct → 5비트 벡터처럼 포트 하나로 전달
    //   비트 배치 : [4:3] main_c, [2:1] side_c, [0] walk  (먼저 쓴 필드가 MSB)
    typedef struct packed {
        color_t main_c;
        color_t side_c;
        logic   walk;
    } light_t;

    // 제어기 상태
    typedef enum logic [2:0] {
        S_MAIN_G   = 3'd0,
        S_MAIN_Y   = 3'd1,
        S_SIDE_G   = 3'd2,
        S_SIDE_Y   = 3'd3,
        S_PED_WALK = 3'd4
    } state_t;

    // 상태 → 신호 디코드 (순수 조합 함수, 합성 가능)
    //   기본값을 "모두 RED" 로 두면 불법 상태에서도 가장 안전한 출력이 나온다.
    function automatic light_t light_of(input state_t s);
        light_t l;
        l.main_c = RED;
        l.side_c = RED;
        l.walk   = 1'b0;
        case (s)
            S_MAIN_G:   l.main_c = GREEN;
            S_MAIN_Y:   l.main_c = YELLOW;
            S_SIDE_G:   l.side_c = GREEN;
            S_SIDE_Y:   l.side_c = YELLOW;
            S_PED_WALK: l.walk   = 1'b1;
            default:    ;                   // 모두 RED (fail-safe)
        endcase
        return l;
    endfunction

endpackage


//------------------------------------------------------------------------------
// 2. 데이터패스 : 다운 카운터 타이머
//    - iLOAD=1 이면 iLOAD_VAL 적재, 아니면 0 이 될 때까지 1씩 감소 후 0 에서 정지.
//    - oDONE = (cnt == 0) : 조합 출력. 제어기가 같은 사이클에 보고 전이를 결정한다.
//    - RST_VAL : 리셋 직후 상태(MAIN_G)의 최소 시간도 보장하려고 리셋값을 파라미터로 받는다.
//    타이머는 "상태" 를 모른다. 무엇을 셀지는 제어기가 load 로 알려준다 → 재사용 가능.
//------------------------------------------------------------------------------
module tl_timer #(
    parameter int WIDTH   = 3,
    parameter int RST_VAL = 0
) (
    input  logic             iCLK,
    input  logic             iRST_N,
    input  logic             iLOAD,
    input  logic [WIDTH-1:0] iLOAD_VAL,
    output logic             oDONE
);
    logic [WIDTH-1:0] cnt;

    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N)          cnt <= WIDTH'(RST_VAL);
        else if (iLOAD)       cnt <= iLOAD_VAL;         // load 가 감소보다 우선
        else if (cnt != '0)   cnt <= cnt - 1'b1;        // 0 에서 멈춤 (underflow 방지)
    end

    assign oDONE = (cnt == '0);
endmodule


//------------------------------------------------------------------------------
// 3. 제어기 : FSM (2-process + 보조 레지스터)
//
//    왜 제어기/데이터패스를 나누나?
//      (나쁜 예) 상태마다 카운터를 따로 두거나, FSM 상태로 시간을 센다
//                (MAIN_G_1, MAIN_G_2, ... 처럼 상태를 시간만큼 복제)
//                → 상태 수 폭발, 시간 변경 = FSM 재설계.
//      (좋은 예) 타이머 하나를 공유하고 FSM 은 "load 할 값" 만 고른다
//                → 시간은 parameter 만 바꾸면 되고, FSM 은 5 상태로 고정.
//
//    load 규칙 : 상태가 바뀌는 사이클(state_nx != state)에 다음 상태의 (길이-1) 을 load.
//------------------------------------------------------------------------------
module tl_ctrl #(
    parameter int MAIN_G_MIN = 6,
    parameter int SIDE_G     = 4,
    parameter int YEL        = 2,
    parameter int PED_WALK   = 3,
    parameter int TW         = 3        // 타이머 폭 (상위에서 유도해 내려줌)
) (
    input  logic            iCLK,
    input  logic            iRST_N,
    input  logic            iCAR_SIDE,
    input  logic            iPED_REQ,
    input  logic            iTMR_DONE,
    output logic            oTMR_LOAD,
    output logic [TW-1:0]   oTMR_VAL,
    output tl_pkg::light_t  oLIGHT,
    output tl_pkg::state_t  oSTATE
);
    import tl_pkg::*;

    state_t state, state_nx;
    logic   ped_pend;                   // 보행 요청 기억
    logic   ped_clr;                    // 보행 상태 진입 순간 = 요청 소진

    //--------------------------------------------------------------------------
    // (1) 상태 레지스터
    //--------------------------------------------------------------------------
    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) state <= S_MAIN_G;             // 리셋 상태 : 주도로 녹색
        else         state <= state_nx;
    end

    //--------------------------------------------------------------------------
    // (2) 다음 상태 로직
    //--------------------------------------------------------------------------
    always_comb begin
        state_nx = state;                           // 기본 : 유지
        case (state)
            S_MAIN_G: begin
                if (iTMR_DONE && (iCAR_SIDE || ped_pend)) state_nx = S_MAIN_Y;
            end
            S_MAIN_Y: begin
                if (iTMR_DONE) begin
                    if (ped_pend) state_nx = S_PED_WALK;    // 보행 우선
                    else          state_nx = S_SIDE_G;
                end
            end
            S_SIDE_G: begin
                if (iTMR_DONE) state_nx = S_SIDE_Y;
            end
            S_SIDE_Y: begin
                if (iTMR_DONE) state_nx = S_MAIN_G;
            end
            S_PED_WALK: begin
                if (iTMR_DONE) state_nx = S_MAIN_G;
            end
            default: begin
                state_nx = S_MAIN_G;                // 불법 코드(5,6,7) → 복구
            end
        endcase
    end

    //--------------------------------------------------------------------------
    // (3) 보행 요청 래치 : set = iPED_REQ, clear = 보행 진입. clear 우선.
    //--------------------------------------------------------------------------
    always_comb begin
        ped_clr = (state_nx == S_PED_WALK) && (state != S_PED_WALK);
    end

    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N)       ped_pend <= 1'b0;
        else if (ped_clr)  ped_pend <= 1'b0;
        else if (iPED_REQ) ped_pend <= 1'b1;
    end

    //--------------------------------------------------------------------------
    // (4) 타이머 제어 : 상태가 바뀔 때 다음 상태의 길이-1 을 load
    //--------------------------------------------------------------------------
    always_comb begin
        oTMR_LOAD = (state_nx != state);
        case (state_nx)
            S_MAIN_G:   oTMR_VAL = TW'(MAIN_G_MIN - 1);
            S_MAIN_Y:   oTMR_VAL = TW'(YEL - 1);
            S_SIDE_G:   oTMR_VAL = TW'(SIDE_G - 1);
            S_SIDE_Y:   oTMR_VAL = TW'(YEL - 1);
            S_PED_WALK: oTMR_VAL = TW'(PED_WALK - 1);
            default:    oTMR_VAL = '0;
        endcase
    end

    //--------------------------------------------------------------------------
    // (5) 출력 : state_nx 를 디코드해서 FF 로 받는다 (look-ahead registered output)
    //     - oLIGHT 는 항상 light_of(state) 와 같은 값 → 지연 없음
    //     - FF 에서 바로 나가므로 glitch 없음 (램프 드라이버가 깜빡이지 않음)
    //     - 리셋값도 리셋 상태(S_MAIN_G) 와 일치시킨다
    //     (비교) assign oLIGHT = light_of(state); 도 기능은 같지만 조합 디코드 출력.
    //--------------------------------------------------------------------------
    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) oLIGHT <= light_of(S_MAIN_G);
        else         oLIGHT <= light_of(state_nx);
    end

    assign oSTATE = state;
endmodule


//------------------------------------------------------------------------------
// 4. 최상위 : 제어기 + 타이머 연결, 타이머 폭 유도
//------------------------------------------------------------------------------
module tl_top #(
    parameter int MAIN_G_MIN = 6,       // 모든 시간은 1 이상
    parameter int SIDE_G     = 4,
    parameter int YEL        = 2,
    parameter int PED_WALK   = 3
) (
    input  logic            iCLK,
    input  logic            iRST_N,
    input  logic            iCAR_SIDE,
    input  logic            iPED_REQ,
    output tl_pkg::light_t  oLIGHT,
    output tl_pkg::state_t  oSTATE
);
    // 가장 긴 시간 → load 값 최댓값 = MAX_T-1 → 필요한 폭 = $clog2(MAX_T)
    localparam int MAX_GS = (MAIN_G_MIN > SIDE_G)   ? MAIN_G_MIN : SIDE_G;
    localparam int MAX_YP = (YEL        > PED_WALK) ? YEL        : PED_WALK;
    localparam int MAX_T  = (MAX_GS     > MAX_YP)   ? MAX_GS     : MAX_YP;
    localparam int TW     = (MAX_T > 1) ? $clog2(MAX_T) : 1;

    logic          tmr_load;
    logic [TW-1:0] tmr_val;
    logic          tmr_done;

    tl_ctrl #(
        .MAIN_G_MIN (MAIN_G_MIN),
        .SIDE_G     (SIDE_G    ),
        .YEL        (YEL       ),
        .PED_WALK   (PED_WALK  ),
        .TW         (TW        )
    ) u_ctrl (
    /*  input   */  .iCLK       (iCLK      ),
    /*  input   */  .iRST_N     (iRST_N    ),
    /*  input   */  .iCAR_SIDE  (iCAR_SIDE ),
    /*  input   */  .iPED_REQ   (iPED_REQ  ),
    /*  input   */  .iTMR_DONE  (tmr_done  ),
    /*  output  */  .oTMR_LOAD  (tmr_load  ),
    /*  output  */  .oTMR_VAL   (tmr_val   ),
    /*  output  */  .oLIGHT     (oLIGHT    ),
    /*  output  */  .oSTATE     (oSTATE    )
    );

    tl_timer #(
        .WIDTH      (TW            ),
        .RST_VAL    (MAIN_G_MIN - 1)    // 리셋 직후 MAIN_G 도 최소 시간 보장
    ) u_tmr (
    /*  input   */  .iCLK       (iCLK      ),
    /*  input   */  .iRST_N     (iRST_N    ),
    /*  input   */  .iLOAD      (tmr_load  ),
    /*  input   */  .iLOAD_VAL  (tmr_val   ),
    /*  output  */  .oDONE      (tmr_done  )
    );
endmodule


//------------------------------------------------------------------------------
// 5. TB
//
//  [감시 (매 posedge, 에지 직전 값)]
//   - 안전 : 신호 조합이 5 가지 정상 조합 중 하나여야 한다 (양쪽 동시 비-RED 금지,
//            walk 는 양쪽 RED 일 때만).
//   - 길이 : MAIN_G >= MAIN_G_MIN, 황색 == YEL, SIDE_G == SIDE_G, WALK == PED_WALK.
//   - 순서 : MG→MY, MY→SG|WALK, SG→SY, SY→MG, WALK→MG 만 허용.
//
//  [시나리오]
//   S1 : 요청 없음 30 사이클         → 상태 변화 0 (주도로 녹색 유지)
//   S2 : 부도로 차 도착               → 부도로 녹색까지 지연, 다시 주도로 녹색까지 지연
//   S3 : 보행자 버튼 (주도로 녹색 막 시작) → 최소 녹색 시간을 채운 뒤 보행
//   S4 : 차 + 보행자 동시             → 보행 먼저, 부도로 녹색은 그 다음
//   S5 : 차가 60 사이클 계속 대기     → 주도로 최소 녹색 보장하며 교대 (길이 감시가 확인)
//   S6 : 무작위 400 사이클            → 감시만 (trace 끔)
//------------------------------------------------------------------------------
module ex2_5;
    import tl_pkg::*;

    //==========================================================================
    // 파라미터·신호 선언
    //==========================================================================
    localparam int MAIN_G_MIN = 6;
    localparam int SIDE_G     = 4;
    localparam int YEL        = 2;
    localparam int PED_WALK   = 3;
    localparam int BOUND      = MAIN_G_MIN + 2*YEL + SIDE_G + PED_WALK + 4;  // 대기 한도 21

    // TB 가 쓰는 구간(phase) 번호 : DUT 의 상태와 독립적으로 "출력" 만 보고 판단
    localparam int PH_MG  = 0;
    localparam int PH_MY  = 1;
    localparam int PH_SG  = 2;
    localparam int PH_SY  = 3;
    localparam int PH_WK  = 4;
    localparam int PH_BAD = 5;

    logic   clk = 1'b0;
    logic   rst_n;
    logic   car;
    logic   ped;
    light_t light;
    state_t st;

    // 감시용 (모두 모듈 레벨에 선언)
    logic   mon_on   = 1'b0;
    logic   trace_on = 1'b1;
    logic   len_ok, tr_ok;
    int     cur_ph, prev_ph, run_len;
    int     n_change = 0;
    int     n_sg     = 0;
    int     n_wk     = 0;

    int     lat;
    int     sg_before;
    int     err_cnt = 0;
    int     chk_cnt = 0;

    //==========================================================================
    // DUT 인스턴스
    //==========================================================================
    tl_top #(
        .MAIN_G_MIN (MAIN_G_MIN),
        .SIDE_G     (SIDE_G    ),
        .YEL        (YEL       ),
        .PED_WALK   (PED_WALK  )
    ) dut (
    /*  input   */  .iCLK       (clk       ),
    /*  input   */  .iRST_N     (rst_n     ),
    /*  input   */  .iCAR_SIDE  (car       ),
    /*  input   */  .iPED_REQ   (ped       ),
    /*  output  */  .oLIGHT     (light     ),
    /*  output  */  .oSTATE     (st        )
    );

    //==========================================================================
    // 도우미 함수 / task
    //==========================================================================
    function automatic int phase_of(input light_t l);
        if      (l.main_c == GREEN  && l.side_c == RED    && l.walk == 1'b0) return PH_MG;
        else if (l.main_c == YELLOW && l.side_c == RED    && l.walk == 1'b0) return PH_MY;
        else if (l.main_c == RED    && l.side_c == GREEN  && l.walk == 1'b0) return PH_SG;
        else if (l.main_c == RED    && l.side_c == YELLOW && l.walk == 1'b0) return PH_SY;
        else if (l.main_c == RED    && l.side_c == RED    && l.walk == 1'b1) return PH_WK;
        else                                                                 return PH_BAD;
    endfunction

    function automatic string ph_name(input int ph);
        case (ph)
            PH_MG:   return "MAIN_G";
            PH_MY:   return "MAIN_Y";
            PH_SG:   return "SIDE_G";
            PH_SY:   return "SIDE_Y";
            PH_WK:   return "WALK  ";
            default: return "BAD   ";
        endcase
    endfunction

    // negedge 마다 신호를 보며 원하는 구간이 될 때까지 기다린다. 지연(사이클)을 돌려준다.
    // light 는 posedge 에서만 바뀌는 레지스터 출력 → negedge 에서 읽어도 경쟁 없음.
    task automatic wait_phase(input int ph, output int cycles);
        cycles = 0;
        while (phase_of(light) != ph && cycles < BOUND) begin
            @(negedge clk);
            cycles++;
        end
        chk_cnt++;
        if (phase_of(light) != ph) begin
            err_cnt++;
            $display("t=%0d ERROR %s 를 %0d 사이클 안에 보지 못함 (state=%s)",
                     $time, ph_name(ph), BOUND, st.name());
        end
    endtask

    //==========================================================================
    // ① 클럭
    //==========================================================================
    always #5 clk = ~clk;

    //==========================================================================
    // ④ 감시기 : posedge 에서 에지 직전 값 (race-free)
    //==========================================================================
    always @(posedge clk) begin
        if (rst_n !== 1'b1) begin
            mon_on = 1'b0;
        end else begin
            cur_ph = phase_of(light);
            chk_cnt++;

            // 안전 불변 조건
            if (cur_ph == PH_BAD) begin
                err_cnt++;
                $display("t=%0d ERROR 불법 신호 조합 light=%b state=%s", $time, light, st.name());
            end

            if (!mon_on) begin
                mon_on  = 1'b1;
                prev_ph = cur_ph;
                run_len = 1;
            end else if (cur_ph == prev_ph) begin
                run_len++;
            end else begin
                // 방금 끝난 구간의 길이
                case (prev_ph)
                    PH_MG:        len_ok = (run_len >= MAIN_G_MIN);
                    PH_MY, PH_SY: len_ok = (run_len == YEL);
                    PH_SG:        len_ok = (run_len == SIDE_G);
                    PH_WK:        len_ok = (run_len == PED_WALK);
                    default:      len_ok = 1'b0;
                endcase
                // 전이 순서
                case (prev_ph)
                    PH_MG:   tr_ok = (cur_ph == PH_MY);
                    PH_MY:   tr_ok = (cur_ph == PH_SG) || (cur_ph == PH_WK);
                    PH_SG:   tr_ok = (cur_ph == PH_SY);
                    PH_SY:   tr_ok = (cur_ph == PH_MG);
                    PH_WK:   tr_ok = (cur_ph == PH_MG);
                    default: tr_ok = 1'b0;
                endcase
                if (!len_ok || !tr_ok) begin
                    err_cnt++;
                    $display("t=%0d ERROR %s -> %s len=%0d (len_ok=%b tr_ok=%b)",
                             $time, ph_name(prev_ph), ph_name(cur_ph), run_len, len_ok, tr_ok);
                end
                if (trace_on)
                    $display("t=%0d : %s -> %s (len=%0d)",
                             $time, ph_name(prev_ph), ph_name(cur_ph), run_len);

                n_change++;
                if (cur_ph == PH_SG) n_sg++;
                if (cur_ph == PH_WK) n_wk++;
                prev_ph = cur_ph;
                run_len = 1;
            end
        end
    end

    //==========================================================================
    // ② 자극 : 입력은 negedge 에서만 바꾼다
    //   아래 기대 출력은 trace(감시기) 줄과 시나리오 줄이 시간 순서대로 섞여 나온 것.
    //==========================================================================
    initial begin
        rst_n = 1'b0;
        car   = 1'b0;
        ped   = 1'b0;
        repeat (3) @(posedge clk);
        @(negedge clk) rst_n = 1'b1;                    // t=30

        //----------------------------------------------------------------------
        // S1 : 요청 없음
        //----------------------------------------------------------------------
        repeat (30) @(negedge clk);
        chk_cnt++;
        if (n_change != 0) err_cnt++;
        $display("[S1] 요청 없음 30 사이클 : 상태 변화 = %0d", n_change);
        //  [S1] 요청 없음 30 사이클 : 상태 변화 = 0

        //----------------------------------------------------------------------
        // S2 : 부도로 차 (주도로 최소 시간은 이미 지남 → 바로 황색)
        //   지연 3 = 황색 진입 1 + YEL 2
        //----------------------------------------------------------------------
        car = 1'b1;
        wait_phase(PH_SG, lat);
        $display("[S2] 차 감지 -> SIDE_G 지연 = %0d", lat);
        car = 1'b0;
        wait_phase(PH_MG, lat);
        $display("[S2] SIDE_G -> MAIN_G 지연 = %0d", lat);
        //  t=345 : MAIN_G -> MAIN_Y (len=31)
        //  [S2] 차 감지 -> SIDE_G 지연 = 3
        //  t=365 : MAIN_Y -> SIDE_G (len=2)
        //  t=405 : SIDE_G -> SIDE_Y (len=4)
        //  [S2] SIDE_G -> MAIN_G 지연 = 6              (SIDE_G 4 + SIDE_Y 2)
        //  t=425 : SIDE_Y -> MAIN_G (len=2)

        //----------------------------------------------------------------------
        // S3 : 보행자 버튼 1 사이클 펄스 (주도로 녹색이 막 시작된 시점)
        //   주도로 최소 녹색을 다 채운 뒤에야 황색 → 보행
        //----------------------------------------------------------------------
        ped = 1'b1;
        @(negedge clk);
        ped = 1'b0;
        wait_phase(PH_WK, lat);
        $display("[S3] 보행 요청 -> WALK 지연 = %0d", lat);
        wait_phase(PH_MG, lat);
        $display("[S3] WALK -> MAIN_G 지연 = %0d", lat);
        //  t=485 : MAIN_G -> MAIN_Y (len=6)            ← 최소 녹색 6 을 정확히 지킴
        //  [S3] 보행 요청 -> WALK 지연 = 7
        //  t=505 : MAIN_Y -> WALK   (len=2)
        //  [S3] WALK -> MAIN_G 지연 = 3
        //  t=535 : WALK   -> MAIN_G (len=3)

        //----------------------------------------------------------------------
        // S4 : 차 + 보행자 동시 → 보행이 먼저
        //----------------------------------------------------------------------
        repeat (10) @(negedge clk);
        sg_before = n_sg;
        car = 1'b1;
        ped = 1'b1;
        @(negedge clk);
        ped = 1'b0;
        wait_phase(PH_WK, lat);
        chk_cnt++;
        if (n_sg != sg_before) begin
            err_cnt++;
            $display("t=%0d ERROR 보행보다 부도로 녹색이 먼저 나왔음", $time);
        end
        $display("[S4] 차+보행 -> WALK 지연 = %0d (그 사이 SIDE_G 횟수 = %0d)", lat, n_sg - sg_before);
        wait_phase(PH_SG, lat);
        $display("[S4] WALK -> SIDE_G 지연 = %0d", lat);
        car = 1'b0;
        wait_phase(PH_MG, lat);
        $display("[S4] SIDE_G -> MAIN_G 지연 = %0d", lat);
        //  t=645 : MAIN_G -> MAIN_Y (len=11)
        //  [S4] 차+보행 -> WALK 지연 = 2 (그 사이 SIDE_G 횟수 = 0)
        //  t=665 : MAIN_Y -> WALK   (len=2)
        //  t=695 : WALK   -> MAIN_G (len=3)
        //  t=755 : MAIN_G -> MAIN_Y (len=6)
        //  [S4] WALK -> SIDE_G 지연 = 11               (WALK 3 + MAIN_G 6 + MAIN_Y 2)
        //  t=775 : MAIN_Y -> SIDE_G (len=2)
        //  t=815 : SIDE_G -> SIDE_Y (len=4)
        //  [S4] SIDE_G -> MAIN_G 지연 = 6
        //  t=835 : SIDE_Y -> MAIN_G (len=2)

        //----------------------------------------------------------------------
        // S5 : 차가 계속 대기 (60 사이클) → MG 6 / MY 2 / SG 4 / SY 2 = 14 사이클 주기
        //----------------------------------------------------------------------
        sg_before = n_sg;
        car = 1'b1;
        repeat (60) @(negedge clk);
        car = 1'b0;
        $display("[S5] 60 사이클 동안 SIDE_G 횟수 = %0d", n_sg - sg_before);
        wait_phase(PH_MG, lat);
        //  t=895 : MAIN_G -> MAIN_Y (len=6)
        //  t=915 : MAIN_Y -> SIDE_G (len=2)
        //  t=955 : SIDE_G -> SIDE_Y (len=4)
        //  t=975 : SIDE_Y -> MAIN_G (len=2)
        //  ... (14 사이클 = 140ns 주기로 3 번 더 반복) ...
        //  t=1375 : SIDE_G -> SIDE_Y (len=4)
        //  t=1395 : SIDE_Y -> MAIN_G (len=2)
        //  [S5] 60 사이클 동안 SIDE_G 횟수 = 4

        //----------------------------------------------------------------------
        // S6 : 무작위 — 차는 가끔 토글(1/8), 보행 버튼은 1/16 확률 펄스
        //----------------------------------------------------------------------
        trace_on = 1'b0;
        repeat (400) begin
            @(negedge clk);
            if ($urandom_range(7, 0) == 0) car = ~car;
            ped = ($urandom_range(15, 0) == 0);
        end
        @(negedge clk);
        car = 1'b0;
        ped = 1'b0;
        repeat (30) @(negedge clk);
        $display("[S6] 누적 전이 %0d 회, SIDE_G %0d 회, WALK %0d 회", n_change, n_sg, n_wk);
        //  값은 시드에 따라 다름

        //----------------------------------------------------------------------
        // 결과
        //----------------------------------------------------------------------
        if (err_cnt == 0) $display("[ex2_5] PASS  checks=%0d", chk_cnt);
        else              $display("[ex2_5] FAIL  errors=%0d checks=%0d", err_cnt, chk_cnt);
        $finish;
    end

    initial begin
        $dumpfile("ex2_5.vcd");
        $dumpvars(0, ex2_5);
    end

    initial begin
        #100us;
        $display("[ex2_5] TIMEOUT");
        $finish;
    end

endmodule
