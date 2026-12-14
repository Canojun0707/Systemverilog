//==============================================================================
// 파일 : 2_4_fsm.sv
// 주제 : [Lv.2 / 2-4] FSM 설계 — Moore / Mealy, 2-process / 3-process, enum, 인코딩
// 실행 : xrun -sv 2_4_fsm.sv -top ex2_4
//------------------------------------------------------------------------------
// 핵심 요약
//   - FSM = 상태 레지스터(always_ff) + 다음 상태 로직(always_comb) + 출력 로직.
//   - Moore : 출력이 "상태" 만의 함수.        → 1 사이클 늦지만 입력 glitch 가 출력에 안 샌다.
//   - Mealy : 출력이 "상태 + 입력" 의 함수.   → 1 사이클 빠르고 상태 수가 적지만 조합 경로가 생긴다.
//   - 상태 타입은 typedef enum 으로. 파형에 이름이 보이고, 잘못된 대입을 컴파일러가 잡는다.
//   - always_comb 첫 줄에 state_nx = state; (기본값 = 현재 상태 유지) → 래치 없음, 코드 짧아짐.
//   - case 에는 반드시 default : state_nx = S_IDLE; → 불법 상태에서 빠져나오는 길.
//   - 리셋 상태는 always_ff 의 if (!iRST_N) 에서 명시한다. 인코딩 0 이 리셋이라고 가정하지 않는다.
//   - 출력 glitch 가 문제면 출력을 레지스터로 한 번 받는다 (registered output).
//==============================================================================
`timescale 1ns/1ps


//------------------------------------------------------------------------------
// 0. 예제 명세 : "1011" 시퀀스 검출기 (overlapping 허용)
//
//    입력 iDIN 으로 매 클럭 1비트가 들어온다. 최근 4비트가 1011 이면 oDET = 1.
//    overlapping : 1011011 처럼 앞 패턴의 꼬리 "1" 이 다음 패턴의 머리가 될 수 있다.
//                  → 1011 검출 후 처음(IDLE)으로 가는 게 아니라 "1" 을 본 상태로 간다.
//
//    상태 의미 = "지금까지 받은 비트 중 패턴 앞부분과 일치하는 가장 긴 접미사"
//
//    Moore 상태도 (5 상태, S_1011 에서 출력 1) — 화살표 위 숫자는 din
//
//             1            0             1              1
//    [IDLE] -----> [S_1] -----> [S_10] -----> [S_101] -----> [S_1011] / oDET=1
//     |  ^          |  ^          |              |              |
//     0  |          1  |          0              0              +-- 1 --> S_1
//     +--+          +--+          +--> IDLE      +--> S_10      +-- 0 --> S_10
//    (자기 루프)   (자기 루프)
//
//    전이표 (Moore)                         전이표 (Mealy, 4 상태)
//    현재      | din=0   | din=1  | 출력     현재   | din=0     | din=1
//    ----------+---------+--------+-----     -------+-----------+-------------------
//    IDLE      | IDLE    | S_1    | 0        IDLE   | IDLE / 0  | S_1  / 0
//    S_1       | S_10    | S_1    | 0        S_1    | S_10 / 0  | S_1  / 0
//    S_10      | IDLE    | S_101  | 0        S_10   | IDLE / 0  | S_101/ 0
//    S_101     | S_10    | S_1011 | 0        S_101  | S_10 / 0  | S_1  / 1  ← 여기서 검출
//    S_1011    | S_10    | S_1    | 1
//
//    Mealy 는 "S_101 에서 1 이 들어오는 순간" 을 전이(화살표)에 출력으로 붙이므로
//    S_1011 상태가 필요 없다 → 상태가 하나 적다.
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 1. Moore 검출기 — 2-process 스타일
//    process 1 : 상태 레지스터          (always_ff)
//    process 2 : 다음 상태 + 출력 로직  (always_comb 하나에 같이)
//
//    인코딩 : binary (3비트로 5상태). 코드 5, 6, 7 은 "불법 상태".
//------------------------------------------------------------------------------
module seq1011_moore (
    input  logic iCLK,
    input  logic iRST_N,
    input  logic iDIN,
    output logic oDET
);
    // enum 에 base type 과 값을 명시 : 파형/합성 결과의 비트 패턴을 내가 안다.
    typedef enum logic [2:0] {
        S_IDLE = 3'd0,
        S_1    = 3'd1,
        S_10   = 3'd2,
        S_101  = 3'd3,
        S_1011 = 3'd4
    } state_t;

    state_t state, state_nx;

    // (1) 상태 레지스터 : 여기에는 리셋과 state <= state_nx 외에는 아무것도 넣지 않는다.
    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) state <= S_IDLE;           // 리셋 상태를 명시
        else         state <= state_nx;
    end

    // (2) 다음 상태 + 출력
    always_comb begin
        state_nx = state;                       // 기본값 : 현재 상태 유지 (래치 방지)
        oDET     = 1'b0;                        // 기본값 : 출력 0
        case (state)
            S_IDLE: begin
                if (iDIN) state_nx = S_1;
            end
            S_1: begin
                if (!iDIN) state_nx = S_10;     // 1 이면 S_1 유지 (기본값)
            end
            S_10: begin
                if (iDIN) state_nx = S_101;
                else      state_nx = S_IDLE;
            end
            S_101: begin
                if (iDIN) state_nx = S_1011;
                else      state_nx = S_10;      // "1010" 의 접미사 "10"
            end
            S_1011: begin
                oDET = 1'b1;                    // Moore : 상태만 보고 출력
                if (iDIN) state_nx = S_1;       // "10111" 의 접미사 "1"
                else      state_nx = S_10;      // "10110" 의 접미사 "10"  (overlap)
            end
            default: begin
                state_nx = S_IDLE;              // 불법 상태(5,6,7) → IDLE 로 복구
            end
        endcase
    end

    // 주의 : oDET 는 state 를 "디코드" 한 조합 출력이다.
    //        state 가 3'd3 → 3'd4 (011 → 100) 로 바뀔 때 3비트가 동시에 바뀌는데,
    //        각 비트의 도착 시간이 달라 잠깐 다른 코드가 보일 수 있다 → oDET 에 glitch.
    //        같은 클럭 도메인의 FF 가 받으면 문제없지만(setup 전에 안정),
    //        다른 도메인/비동기 입력(인터럽트 핀, 리셋, 클럭 게이트)으로 가면 위험.
    //        → 3 번의 registered output 참고.
endmodule


//------------------------------------------------------------------------------
// 2. Mealy 검출기 — 3-process 스타일
//    process 1 : 상태 레지스터
//    process 2 : 다음 상태 로직
//    process 3 : 출력 로직
//
//    2-process vs 3-process : 합성 결과는 같다. 차이는 "읽기/유지보수".
//      - 2-process : 상태별로 전이와 출력이 한 곳에 모여 있어 상태도와 1:1 대응.
//      - 3-process : 출력 식만 따로 보여 출력 조건을 검토하기 쉽다. 출력이 많을 때 유리.
//    (나쁜 예) 1-process : 상태와 출력을 모두 always_ff 안에서 처리
//      → 출력이 자동으로 1 사이클 늦어지고, 상태 전이와 출력 타이밍을 머릿속으로
//        한 칸씩 밀어서 생각해야 해 버그가 잦다. 초보 단계에서는 피한다.
//------------------------------------------------------------------------------
module seq1011_mealy (
    input  logic iCLK,
    input  logic iRST_N,
    input  logic iDIN,
    output logic oDET
);
    typedef enum logic [1:0] {
        S_IDLE = 2'd0,
        S_1    = 2'd1,
        S_10   = 2'd2,
        S_101  = 2'd3
    } state_t;                                  // 4 상태 = 2비트에 꽉 참 → 불법 코드 없음

    state_t state, state_nx;

    // (1) 상태 레지스터
    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) state <= S_IDLE;
        else         state <= state_nx;
    end

    // (2) 다음 상태 로직
    always_comb begin
        state_nx = state;
        case (state)
            S_IDLE: begin
                if (iDIN) state_nx = S_1;
            end
            S_1: begin
                if (!iDIN) state_nx = S_10;
            end
            S_10: begin
                if (iDIN) state_nx = S_101;
                else      state_nx = S_IDLE;
            end
            S_101: begin
                if (iDIN) state_nx = S_1;       // 검출 + 꼬리 "1" 재사용 (overlap)
                else      state_nx = S_10;
            end
            default: begin
                state_nx = S_IDLE;              // 4상태가 꽉 차서 실제로 오지 않지만
            end                                 // 습관적으로 항상 쓴다 (x 입력 대비)
        endcase
    end

    // (3) 출력 로직 : 상태 + 입력 → 입력 iDIN 에서 oDET 까지 조합 경로가 있다.
    always_comb begin
        oDET = (state == S_101) && iDIN;
    end
endmodule


//------------------------------------------------------------------------------
// 3. Mealy + registered output, one-hot 인코딩
//    - 출력 oDET 을 FF 로 받는다 → glitch 없음, 출력이 FF 에서 바로 나와 타이밍 좋음.
//    - 대가 : 1 사이클 지연 → 결과적으로 Moore 와 같은 타이밍이 된다.
//             (Moore 보다 상태 하나 적고, 출력 glitch 없음)
//    - one-hot : 상태마다 비트 하나. 다음 상태 식이 "비트 하나 + 입력" 으로 짧아져 빠르다.
//------------------------------------------------------------------------------
module seq1011_mealy_reg (
    input  logic iCLK,
    input  logic iRST_N,
    input  logic iDIN,
    output logic oDET
);
    typedef enum logic [3:0] {
        S_IDLE = 4'b0001,
        S_1    = 4'b0010,
        S_10   = 4'b0100,
        S_101  = 4'b1000
    } state_t;                                  // 16 코드 중 4개만 합법, 12개가 불법

    state_t state, state_nx;
    logic   det_nx;

    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) state <= S_IDLE;           // one-hot 리셋값은 0 이 아니다! (4'b0001)
        else         state <= state_nx;
    end

    always_comb begin
        state_nx = state;
        case (state)
            S_IDLE: begin
                if (iDIN) state_nx = S_1;
            end
            S_1: begin
                if (!iDIN) state_nx = S_10;
            end
            S_10: begin
                if (iDIN) state_nx = S_101;
                else      state_nx = S_IDLE;
            end
            S_101: begin
                if (iDIN) state_nx = S_1;
                else      state_nx = S_10;
            end
            default: begin
                state_nx = S_IDLE;              // 0000, 0011 같은 불법 코드 → IDLE
            end
        endcase
    end

    always_comb begin
        det_nx = (state == S_101) && iDIN;      // 조합 Mealy 출력
    end

    // 출력 레지스터 : 순차는 always_ff 에서 <= 만
    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) oDET <= 1'b0;
        else         oDET <= det_nx;
    end
endmodule


//------------------------------------------------------------------------------
// 4. Moore vs Mealy 타이밍 비교 (입력 1011 을 c0~c3 에 넣는 경우)
//
//    사이클      :  c0    c1    c2    c3    c4
//    iDIN        :   1     0     1     1     0
//    Mealy oDET  :   0     0     0     1     0     ← 4번째 비트가 "들어와 있는" c3 에 바로 1
//    Moore oDET  :   0     0     0     0     1     ← c3 끝 에지에서 S_1011 이 된 뒤 c4 에 1
//    Mealy_reg   :   0     0     0     0     1     ← Mealy 를 FF 로 받으니 Moore 와 같아짐
//
//    항목              | Moore            | Mealy             | Mealy + 출력 FF
//    ------------------+------------------+-------------------+------------------
//    상태 수 (1011)    | 5                | 4                 | 4 (+ 출력 FF 1개)
//    출력 지연         | 입력 후 1 사이클 | 0 사이클 (조합)   | 1 사이클
//    입력→출력 경로    | 없음             | 있음 (조합)       | 없음
//    출력 glitch       | 상태 디코드 glitch | 입력 glitch 까지 전달 | 없음
//    다음 단 타이밍    | 디코드 지연 포함 | 앞단 입력 경로와 연결돼 길어짐 | FF 출력 → 가장 좋음
//
//    추천 : 모듈 경계를 넘어가는 출력은 FF 로 내보낸다 (Moore 디코드도 FF 로 받으면 더 좋다).
//           같은 모듈 안에서 1 사이클이 아까운 핸드셰이크 신호에만 Mealy 조합 출력을 쓴다.
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 5. 상태 인코딩 선택
//
//    방식     | 5 상태 FF 수 | 다음 상태 로직     | 장점                     | 단점
//    ---------+--------------+--------------------+--------------------------+----------------------
//    binary   | 3 ($clog2 N) | 디코드 필요, 깊음  | FF 최소 (ASIC 면적)      | 여러 비트 동시 변화 → glitch
//    one-hot  | 5 (N)        | 얕고 빠름          | FPGA 에 유리 (FF 많음),   | FF 많음, 불법 코드가 매우 많음
//             |              |                    | 출력 디코드 = 비트 하나   |
//    gray     | 3            | binary 와 비슷     | 순서대로 갈 때 1비트만 변화 | 분기 많은 FSM 에선 이점 적음
//             |              |                    | → 저전력, glitch 감소     |
//
//    enum 값을 직접 정하면 그 인코딩이 "의도" 가 되지만, 합성 툴은 FSM 을 추출해 다시
//    인코딩할 수 있다 (Vivado 기본 fsm_encoding = auto). 툴에 맡길지, 고정할지 정한다.
//      Vivado 예 : (* fsm_encoding = "one_hot" *) state_t state;
//                  (* fsm_encoding = "none" *)    → 쓴 그대로 유지
//
//    gray 예 (순차 4상태) : S0 = 2'b00, S1 = 2'b01, S2 = 2'b11, S3 = 2'b10
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 6. 불법 상태와 safe FSM
//
//    - 시뮬에서 enum state 는 정의된 값만 갖는 것처럼 보이지만, 실제 칩에서는
//      SEU(방사선), 전원 글리치, 리셋 해제 타이밍 위반으로 불법 코드가 될 수 있다.
//    - default : state_nx = S_IDLE; 은 "다음 사이클에 IDLE 로 돌아오라" 는 뜻.
//    - 그러나 합성 툴은 "도달 불가능한 상태" 로 판단하고 default 를 지워버리기도 한다.
//      → 진짜로 복구가 필요하면 툴 옵션/속성으로 safe FSM 을 요청한다.
//         Vivado 예 : (* fsm_safe_state = "reset_state" *) state_t state;
//    - 리셋 해제는 동기화된 리셋(비동기 assert, 동기 deassert)을 써야 FSM 의 각 FF 가
//      같은 에지에서 리셋을 벗어난다. 아니면 일부 FF 만 먼저 움직여 불법 상태가 된다.
//
//    (나쁜 예) default 없음 + 기본값 없음
//      always_comb begin
//          case (state)
//              S_IDLE: if (iDIN) state_nx = S_1;   // iDIN=0 이면 state_nx 값 없음 → 래치
//              ...
//          endcase                                 // default 없음 → 불법 상태에서 갇힘
//      end
//
//    (나쁜 예) 상태 레지스터에 리셋 없음
//      always_ff @(posedge iCLK) state <= state_nx;   // 시뮬 시작 시 x → 영원히 x
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 7. TB — 세 검출기를 참조 모델(최근 4비트 시프트 레지스터)과 비교
//
//    참조 모델 : hist = 지난 에지까지 받은 최근 4비트 (posedge 에서 갱신)
//      Mealy 기대값     = {hist[2:0], din} == 4'b1011   (현재 입력까지 포함)
//      Moore 기대값     = hist == 4'b1011                (지난 에지까지)
//      Mealy_reg 기대값 = hist == 4'b1011                (Moore 와 같음)
//    hist 리셋값 0 : 1011 은 MSB 가 1 이라 리셋 0 이 섞여서는 절대 일치하지 않는다.
//
//    체커는 posedge 에서 에지 직전 값을 비교 (1_8 과 같은 race-free 방식).
//    din 은 negedge 에서만 바뀌므로 posedge 에서는 안정되어 있다.
//------------------------------------------------------------------------------
module ex2_4;

    //==========================================================================
    // 신호 선언
    //==========================================================================
    localparam int             NUM_RAND = 2000;
    localparam logic [0:11]    PAT      = 12'b1011_0111_0110;  // PAT[0] 이 먼저 들어감
    localparam int             PAT_LEN  = $bits(PAT);          // 12 (길이를 패턴에서 유도)
    localparam logic [3:0]     TARGET   = 4'b1011;

    logic       clk = 1'b0;
    logic       rst_n;
    logic       din;
    logic       det_moore, det_mealy, det_mealy_r;

    logic [3:0] hist;
    logic       exp_mealy, exp_moore;

    int         err_cnt = 0;
    int         chk_cnt = 0;
    int         hit_cnt = 0;

    //==========================================================================
    // DUT 인스턴스
    //==========================================================================
    seq1011_moore dut_moore (
    /*  input   */  .iCLK   (clk      ),
    /*  input   */  .iRST_N (rst_n    ),
    /*  input   */  .iDIN   (din      ),
    /*  output  */  .oDET   (det_moore)
    );

    seq1011_mealy dut_mealy (
    /*  input   */  .iCLK   (clk      ),
    /*  input   */  .iRST_N (rst_n    ),
    /*  input   */  .iDIN   (din      ),
    /*  output  */  .oDET   (det_mealy)
    );

    seq1011_mealy_reg dut_mealy_r (
    /*  input   */  .iCLK   (clk        ),
    /*  input   */  .iRST_N (rst_n      ),
    /*  input   */  .iDIN   (din        ),
    /*  output  */  .oDET   (det_mealy_r)
    );

    //==========================================================================
    // ① 클럭
    //==========================================================================
    always #5 clk = ~clk;

    //==========================================================================
    // ③ 참조 모델 : 최근 4비트
    //==========================================================================
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) hist <= '0;
        else        hist <= {hist[2:0], din};
    end

    //==========================================================================
    // ④ 체커 : posedge 에서 에지 직전 값 비교
    //==========================================================================
    always @(posedge clk) begin
        if (rst_n === 1'b1) begin
            exp_mealy = ({hist[2:0], din} == TARGET);
            exp_moore = (hist == TARGET);
            chk_cnt++;
            if (exp_mealy) hit_cnt++;
            if (det_mealy !== exp_mealy || det_moore !== exp_moore || det_mealy_r !== exp_moore) begin
                err_cnt++;
                $display("%t ERROR hist=%b din=%b : mealy=%b(exp %b) moore=%b(exp %b) mealy_r=%b(exp %b)",
                         $time, hist, din, det_mealy, exp_mealy, det_moore, exp_moore, det_mealy_r, exp_moore);
            end
        end
    end

    //==========================================================================
    // ② 자극
    //==========================================================================
    initial begin
        rst_n = 1'b0;
        din   = 1'b0;
        repeat (3) @(posedge clk);
        @(negedge clk) rst_n = 1'b1;

        //----------------------------------------------------------------------
        // (A) 고정 패턴 : 1011 0111 0110 → Moore/Mealy 타이밍 차이를 눈으로 확인
        //     negedge 에서 din 을 바꾸고 1ns 뒤에 출력 (Mealy 는 조합이라 바로 반영)
        //----------------------------------------------------------------------
        $display("--- 고정 패턴 (Mealy 는 같은 줄, Moore/Mealy_reg 는 다음 줄에 1) ---");
        for (int i = 0; i < PAT_LEN; i++) begin
            @(negedge clk);
            din = PAT[i];
            #1;
            $display("i=%2d din=%b | mealy=%b moore=%b mealy_r=%b",
                     i, din, det_mealy, det_moore, det_mealy_r);
        end
        //  기대 출력
        //  i= 0 din=1 | mealy=0 moore=0 mealy_r=0
        //  i= 1 din=0 | mealy=0 moore=0 mealy_r=0
        //  i= 2 din=1 | mealy=0 moore=0 mealy_r=0
        //  i= 3 din=1 | mealy=1 moore=0 mealy_r=0     ← 1011 완성 (Mealy 즉시)
        //  i= 4 din=0 | mealy=0 moore=1 mealy_r=1     ← Moore 는 한 사이클 뒤
        //  i= 5 din=1 | mealy=0 moore=0 mealy_r=0
        //  i= 6 din=1 | mealy=1 moore=0 mealy_r=0     ← overlap : i=3 의 "1" 이 머리
        //  i= 7 din=1 | mealy=0 moore=1 mealy_r=1
        //  i= 8 din=0 | mealy=0 moore=0 mealy_r=0
        //  i= 9 din=1 | mealy=0 moore=0 mealy_r=0
        //  i=10 din=1 | mealy=1 moore=0 mealy_r=0
        //  i=11 din=0 | mealy=0 moore=1 mealy_r=1

        //----------------------------------------------------------------------
        // (B) 무작위 비트열 : 매 사이클 din 변경 (최악 조건), 체커가 매 posedge 비교
        //----------------------------------------------------------------------
        repeat (NUM_RAND) begin
            @(negedge clk);
            din = $urandom_range(1, 0);
        end
        @(negedge clk);
        din = 1'b0;
        repeat (2) @(negedge clk);

        //----------------------------------------------------------------------
        // 결과
        //----------------------------------------------------------------------
        $display("검출 횟수 (Mealy 기준) = %0d", hit_cnt);   // 3 + 무작위 구간 약 2000/16 ≈ 125 (시드에 따라 다름)
        if (err_cnt == 0) $display("[ex2_4] PASS  checks=%0d", chk_cnt);
        else              $display("[ex2_4] FAIL  errors=%0d checks=%0d", err_cnt, chk_cnt);
        $finish;
    end

    initial begin
        $dumpfile("ex2_4.vcd");
        $dumpvars(0, ex2_4);
    end

    initial begin
        #1ms;
        $display("[ex2_4] TIMEOUT");
        $finish;
    end

endmodule
