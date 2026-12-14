//==============================================================================
// 파일 : 2_9_synth_pitfalls.sv
// 주제 : [Lv.2 / 2-9] 합성 가능한 코딩 스타일과 흔한 함정 (GOOD / BAD 카탈로그)
// 실행 : xrun -sv 2_9_synth_pitfalls.sv -top ex2_9
//------------------------------------------------------------------------------
// 핵심 요약
//   - "시뮬에서 맞다" 와 "합성 결과가 같다" 는 다른 문제. 둘이 달라지는 코드를 피한다.
//   - 순차는 always_ff + <=, 조합은 always_comb + =, 모든 경로에 값, case 에 default.
//   - 폭과 부호는 툴이 "규칙대로" 정한다. 내 의도와 다르면 조용히 틀린다.
//   - 클럭은 건드리지 않는다 (gating 대신 enable). 리셋 해제는 동기화한다.
//   - x 는 if 에서 "거짓" 으로 숨겨진다 (x-optimism). x 버그를 숨기는 casex 는 금지.
//   - BAD 예 중 컴파일 에러/경고가 나는 것은 주석으로, 시뮬 데모가 가능한 것은 모듈로 둔다.
//==============================================================================
`timescale 1ns/1ps


//------------------------------------------------------------------------------
// 1. 래치 추론
//
//   BAD :  always_comb if (iEN) oY = iD;          // iEN=0 경로에 값 없음 → 래치
//   GOOD : always_comb begin oY = '0; if (iEN) oY = iD; end   // 기본값 먼저
//   GOOD : case 에는 default
//   합성 : 래치는 타이밍 분석이 어렵고 FPGA 에서 비효율. always_comb 는 래치면 경고.
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 2. 불완전한 sensitivity list (시뮬 데모 모듈 sens_demo)
//
//   BAD :  always @(iA) oY = iA & iB;    // iB 가 바뀌어도 블록이 안 깨어남
//          → 시뮬 : 래치처럼 옛 값 유지 / 합성 : 리스트를 무시하고 AND 게이트
//          → 시뮬과 넷리스트 결과가 다르다 (sim-synth mismatch)
//   GOOD : always_comb (리스트를 툴이 자동 계산)
//------------------------------------------------------------------------------
module sens_demo (
    input  logic iA,
    input  logic iB,
    output logic oY_BAD,
    output logic oY_GOOD
);
    always @(iA) oY_BAD = iA & iB;      // 나쁜 예 : 데모용. RTL 에서 쓰지 말 것
    always_comb  oY_GOOD = iA & iB;
endmodule


//------------------------------------------------------------------------------
// 3. FF 안에서 blocking(=), 4. = 와 <= 혼용
//
//   BAD :  always @(posedge clk) begin q1 = d; q2 = q1; end
//          → q2 가 "새" q1 을 받는다 → 2단 시프트가 1단으로 합성
//          → 다른 블록이 q1 을 같은 에지에 읽으면 실행 순서에 따라 결과가 달라짐 (race)
//   BAD :  한 always 블록에서 tmp = a + b; q <= tmp; 처럼 섞기
//          → tmp 가 FF 인지 배선인지 읽는 사람이 헷갈린다. 툴마다 경고.
//   GOOD : 조합 계산은 always_comb 로 분리하고, always_ff 에는 <= 만.
//   (자세한 이유는 [[1_7_blocking_nonblocking]])
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 5. 다중 driver
//
//   BAD :  always_ff @(posedge clk) if (a) q <= 1'b1;
//          always_ff @(posedge clk) if (b) q <= 1'b0;   // q 를 두 블록이 구동
//          → always_ff 는 컴파일 에러로 잡아 준다. always @ 는 시뮬은 돌고 합성에서 에러.
//   BAD :  assign y = a;  assign y = b;  (wire)  → a≠b 인 비트는 시뮬에서 x, 합성 에러
//   GOOD : 한 신호는 한 블록에서만. 우선순위를 if/else if 로 명시.
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 6. RTL 안의 initial, 7. RTL 안의 # delay
//
//   BAD :  initial q = 8'h00;           // ASIC : 무시됨 (파워온 값은 정해지지 않음)
//                                       // FPGA : 비트스트림 초기값으로 쓰이긴 하지만
//                                       //        리셋 동작과 혼동 → 이 폴더 규칙상 금지
//   BAD :  assign #2 y = a & b;         // 합성은 # 을 무시 → 시뮬만 다르게 동작
//          q <= #1 d;                   // 경쟁을 # 으로 "가리는" 코드. 근본 원인이 숨는다
//   GOOD : 초기값은 리셋으로. 지연은 TB 에서만.
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 8. x-optimism (시뮬 데모 모듈 xopt_demo)
//
//   iSEL 이 x 일 때
//     if (iSEL)     : x 는 "참이 아님" → else 로 간다 → oY_IF = iB (x 가 사라짐!)
//     iSEL ? A : B  : 두 값을 비트별로 합친다. 같은 비트만 값, 다른 비트는 x
//     case + default 'x : 어떤 항목도 x 와 일치하지 않음 → default → x 로 드러남
//
//   실제 하드웨어에서 iSEL 이 미초기화면 A 도 B 도 나올 수 있는데,
//   if 는 항상 B 를 보여 주므로 리셋 누락 같은 버그가 시뮬에서 안 보인다.
//   → 제어 신호는 반드시 리셋. 중요 경로는 case + default 'x 또는 assertion 으로 x 검사.
//------------------------------------------------------------------------------
module xopt_demo #(
    parameter int WIDTH = 8
) (
    input  logic             iSEL,
    input  logic [WIDTH-1:0] iA,
    input  logic [WIDTH-1:0] iB,
    output logic [WIDTH-1:0] oY_IF,
    output logic [WIDTH-1:0] oY_TERN,
    output logic [WIDTH-1:0] oY_CASE
);
    always_comb begin
        if (iSEL) oY_IF = iA;
        else      oY_IF = iB;
    end

    assign oY_TERN = iSEL ? iA : iB;

    always_comb begin
        case (iSEL)
            1'b1:    oY_CASE = iA;
            1'b0:    oY_CASE = iB;
            default: oY_CASE = 'x;
        endcase
    end
endmodule


//------------------------------------------------------------------------------
// 9. casex 금지
//
//   BAD :  casex (op) 4'b1xxx: ...      // 입력 op 의 x/z 도 don't care 로 매칭
//          → op 가 미초기화(x) 여도 첫 항목에 "맞아 버려" 버그를 숨긴다
//   GOOD : casez (op) 4'b1???: ...      // ? (z) 만 don't care
//   GOOD : case (op) inside 4'b1???: ... // SV. 입력의 x/z 는 don't care 가 아님 → 가장 안전
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 10. 조합 루프
//
//   BAD :  assign a = b & c;  assign b = a | d;   // a → b → a
//          → 시뮬 : 무한 반복 또는 멈춤 / 합성 : timing loop 경고, STA 불가
//   GOOD : 루프 중간에 반드시 FF 를 둔다. 리뷰 때 "출력이 자기 입력으로 돌아오는가" 확인.
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 11. 의도하지 않은 폭 잘림 (시뮬 데모 모듈 width_demo)
//
//   SV 식의 폭은 "좌변 포함 식 전체에서 가장 큰 폭" (context-determined) 으로 계산된다.
//   그래서 같은 a + b 라도 어디에 쓰였는지에 따라 캐리가 살거나 죽는다.
//
//     oSUM9  = iA + iB;            // 좌변 9비트 → 9비트로 계산 → 캐리 보존 (OK)
//     oSUM8  = iA + iB;            // 좌변 8비트 → 캐리 손실
//     oCAT9  = {iA + iB};          // { } 안은 self-determined 8비트 → 캐리 손실!
//     oAVG_BAD  = (iA + iB) >> 1;  // 좌변 8비트 → 합이 먼저 8비트로 잘린 뒤 시프트
//     oAVG_GOOD = sum9[8:1];       // 9비트 합을 만든 뒤 상위 8비트
//
//   GOOD : 결과 폭을 "명시적으로" 만든다 → 중간 신호 선언 또는 {1'b0, a} 확장.
//   lint (예 : Xcelium -lint, Spyglass, Vivado 의 width 경고) 를 무시하지 않는다.
//------------------------------------------------------------------------------
module width_demo #(
    parameter int WIDTH = 8
) (
    input  logic [WIDTH-1:0] iA,
    input  logic [WIDTH-1:0] iB,
    output logic [WIDTH:0]   oSUM9,
    output logic [WIDTH-1:0] oSUM8,
    output logic [WIDTH:0]   oCAT9,
    output logic [WIDTH-1:0] oAVG_BAD,
    output logic [WIDTH-1:0] oAVG_GOOD
);
    logic [WIDTH:0] sum9;

    assign oSUM9     = iA + iB;
    assign oSUM8     = iA + iB;
    assign oCAT9     = {iA + iB};
    assign oAVG_BAD  = (iA + iB) >> 1;
    assign sum9      = {1'b0, iA} + {1'b0, iB};
    assign oAVG_GOOD = sum9[WIDTH:1];
endmodule


//------------------------------------------------------------------------------
// 12. signed / unsigned 혼용 (시뮬 데모 모듈 sign_demo)
//
//   규칙 : 식의 피연산자 중 "하나라도 unsigned" 면 식 전체가 unsigned 로 계산된다.
//          좌변이 signed 여도 소용없다.
//
//     iS + iU            : iS(-3) 가 0 확장 → 253 + 5 = 258  (기대 : 2)
//     iS + 1'b1          : 1'b1 이 unsigned → 253 + 1 = 254   (기대 : -2)
//     iS + 1             : 1 은 signed int  → -3 + 1 = -2     (OK)
//     iS < iU            : unsigned 비교 → 253 < 5 → 0         (기대 : 1)
//
//   GOOD : unsigned 쪽을 $signed({1'b0, iU}) 로 바꾼다.
//          {1'b0, ...} 를 붙이는 이유 : $signed(iU) 만 하면 iU=200 이 -56 이 된다.
//------------------------------------------------------------------------------
module sign_demo #(
    parameter int WIDTH = 8,
    parameter int OW    = 2 * WIDTH
) (
    input  logic signed [WIDTH-1:0] iS,
    input  logic        [WIDTH-1:0] iU,
    output logic signed [OW-1:0]    oADD_MIX,
    output logic signed [OW-1:0]    oADD_GOOD,
    output logic signed [OW-1:0]    oINC_BAD,
    output logic signed [OW-1:0]    oINC_GOOD,
    output logic                    oLT_MIX,
    output logic                    oLT_GOOD
);
    assign oADD_MIX  = iS + iU;
    assign oADD_GOOD = iS + $signed({1'b0, iU});
    assign oINC_BAD  = iS + 1'b1;
    assign oINC_GOOD = iS + 1;
    assign oLT_MIX   = (iS < iU);
    assign oLT_GOOD  = (iS < $signed({1'b0, iU}));
endmodule


//------------------------------------------------------------------------------
// 13. 게이트 클럭 vs 클럭 enable
//
//   BAD :  assign gclk = iCLK & iEN;            // iEN 이 클럭 High 구간에 바뀌면 glitch
//          always_ff @(posedge gclk) ...        // + 클럭 skew, 새 클럭 도메인 생성
//   GOOD : 클럭은 그대로, D 앞에 MUX (아래 dff_en)
//          → FPGA 는 FF 의 CE 핀으로 바로 매핑, 면적 증가 거의 없음
//   ASIC 저전력 : 손으로 AND 하지 말고 라이브러리 ICG 셀(latch+AND)을 쓰거나
//                 합성 툴의 자동 clock gating 에 맡긴다.
//------------------------------------------------------------------------------
module dff_en #(
    parameter int WIDTH = 8
) (
    input  logic             iCLK,
    input  logic             iRST_N,
    input  logic             iEN,
    input  logic [WIDTH-1:0] iD,
    output logic [WIDTH-1:0] oQ
);
    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N)  oQ <= '0;
        else if (iEN) oQ <= iD;         // iEN=0 이면 유지 → 래치 아님 (FF 의 피드백 MUX)
    end
endmodule


//------------------------------------------------------------------------------
// 14. 비동기 리셋의 해제 동기화 (reset synchronizer)
//
//   문제 : 비동기 리셋이 클럭 에지 근처에서 "풀리면" FF 마다 풀리는 사이클이 달라지고
//          (recovery/removal 위반) metastability 가 생긴다.
//   GOOD : "assert 는 비동기, deassert 는 동기"
//          - iRST_N=0 → 즉시 oRST_N=0 (클럭 없이도 리셋)
//          - iRST_N=1 → STAGES 번째 상승 에지 후 oRST_N=1
//
//   iRST_N  ‾‾\____________/‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾
//   iCLK    _/‾\_/‾\_/‾\_/‾\_/‾\_/‾\_/‾\_/‾\_
//   oRST_N  ‾‾\______________________/‾‾‾‾‾‾‾‾‾   (STAGES=2 : 해제 후 2 번째 에지)
//------------------------------------------------------------------------------
module rst_sync #(
    parameter int STAGES = 2
) (
    input  logic iCLK,
    input  logic iRST_N,        // 비동기 리셋 입력 (보드/PLL locked 등)
    output logic oRST_N         // 이 클럭 도메인용 리셋
);
    if (STAGES < 2) begin : g_chk_stages            // sync_q[STAGES-2:0] 가 성립하려면 2 이상
        $error("rst_sync : STAGES=%0d, 최소 2 이상이어야 함", STAGES);
    end

    (* ASYNC_REG = "TRUE" *) logic [STAGES-1:0] sync_q;

    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) sync_q <= '0;
        else         sync_q <= {sync_q[STAGES-2:0], 1'b1};   // 1 이 한 칸씩 밀려 들어옴
    end

    assign oRST_N = sync_q[STAGES-1];
endmodule


//------------------------------------------------------------------------------
// 15. 거대한 로직으로 펼쳐지는 for 루프, 16. 2^n 이 아닌 나눗셈/나머지
//
//   for 루프는 "반복 실행" 이 아니라 "회로 복사" 다.
//   BAD :  always_comb for (int i = 0; i < 1024; i++) if (mem[i] == key) hit = 1'b1;
//          → 1024 개 비교기 + 1024 입력 OR. 한 사이클에 끝내려다 타이밍 실패.
//   GOOD : 여러 사이클에 나눠 순차 탐색(FSM+카운터) 또는 CAM/해시 구조 검토.
//
//   BAD :  q <= a / 10;  r <= a % 3;    // 큰 조합 나눗셈기 → 면적·지연 폭증
//   GOOD : 2^n 이면 시프트/비트 선택 : a / 8 → a >> 3,  a % 8 → a[2:0]
//          상수 나눗셈은 곱셈 근사 (a * 205) >> 11 ≈ a / 10  (a = 0~1028 에서만 정확, 범위 검증 필수)
//          일반 나눗셈은 다중 사이클 divider IP / 반복형 나눗셈기.
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 17. full_case / parallel_case pragma vs unique / priority
//
//   BAD :  case (sel) // synopsys full_case parallel_case
//          → 합성 툴만 읽는 주석. 시뮬레이터는 무시 → 시뮬과 넷리스트가 달라진다.
//   GOOD : unique case / priority case
//          → 같은 의미를 "언어" 로 표현. 시뮬레이터가 약속 위반을 경고로 알려 준다.
//   그래도 확신이 없으면 그냥 case + default 가 가장 안전 ([[1_5_comb]] 4절).
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 18. datapath 리셋 vs control 리셋
//
//   control (valid, state, 카운터) : 반드시 리셋. 안 하면 x 가 FSM 을 망친다.
//   datapath (data 버스, 메모리)   : valid 로 "자격" 이 정해지면 리셋 없어도 기능은 맞다.
//       실무에서는 수백~수천 비트 data 레지스터의 리셋을 빼서
//       리셋 net fanout, 면적, 라우팅을 줄이기도 한다 (특히 FPGA : SRL/BRAM 추론 가능).
//
//       always_ff @(posedge clk) if (in_valid) data_q <= in_data;    // 리셋 없음
//
//   이 폴더 규칙은 "모든 레지스터에 리셋" (학습 단계에서 x 혼란 방지).
//   리셋을 뺄 때는 팀 규칙에 따르고, x 가 valid 없이 퍼지지 않는지 시뮬로 확인한다.
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// TB : 시뮬레이션으로 함정 5가지를 직접 본다
//   ① sensitivity 누락  ② x-optimism  ③ 폭 잘림  ④ signed 혼용  ⑤ reset synchronizer
//------------------------------------------------------------------------------
module ex2_9;

    //==========================================================================
    // 파라미터·신호 선언
    //==========================================================================
    localparam int W      = 8;
    localparam int OW     = 2 * W;
    localparam int STAGES = 2;

    logic                 clk = 1'b0;
    logic                 rst_n;
    logic                 rst_n_sync;

    logic                 sa, sb, sy_bad, sy_good;

    logic                 xsel;
    logic [W-1:0]         xa, xb, xy_if, xy_tern, xy_case;

    logic [W-1:0]         wa, wb, w_sum8, w_avg_bad, w_avg_good;
    logic [W:0]           w_sum9, w_cat9;

    logic signed [W-1:0]  s_in;
    logic        [W-1:0]  u_in;
    logic signed [OW-1:0] add_mix, add_good, inc_bad, inc_good;
    logic                 lt_mix, lt_good;

    logic                 en;
    logic [W-1:0]         d, q;

    int                   err_cnt = 0;
    int                   chk_cnt = 0;

    //==========================================================================
    // DUT 인스턴스
    //==========================================================================
    sens_demo dut_sens (
    /*  input   */  .iA      (sa     ),
    /*  input   */  .iB      (sb     ),
    /*  output  */  .oY_BAD  (sy_bad ),
    /*  output  */  .oY_GOOD (sy_good)
    );

    xopt_demo #(
        .WIDTH (W)
    ) dut_xopt (
    /*  input   */  .iSEL    (xsel   ),
    /*  input   */  .iA      (xa     ),
    /*  input   */  .iB      (xb     ),
    /*  output  */  .oY_IF   (xy_if  ),
    /*  output  */  .oY_TERN (xy_tern),
    /*  output  */  .oY_CASE (xy_case)
    );

    width_demo #(
        .WIDTH (W)
    ) dut_width (
    /*  input   */  .iA        (wa        ),
    /*  input   */  .iB        (wb        ),
    /*  output  */  .oSUM9     (w_sum9    ),
    /*  output  */  .oSUM8     (w_sum8    ),
    /*  output  */  .oCAT9     (w_cat9    ),
    /*  output  */  .oAVG_BAD  (w_avg_bad ),
    /*  output  */  .oAVG_GOOD (w_avg_good)
    );

    sign_demo #(
        .WIDTH (W ),
        .OW    (OW)
    ) dut_sign (
    /*  input   */  .iS        (s_in    ),
    /*  input   */  .iU        (u_in    ),
    /*  output  */  .oADD_MIX  (add_mix ),
    /*  output  */  .oADD_GOOD (add_good),
    /*  output  */  .oINC_BAD  (inc_bad ),
    /*  output  */  .oINC_GOOD (inc_good),
    /*  output  */  .oLT_MIX   (lt_mix  ),
    /*  output  */  .oLT_GOOD  (lt_good )
    );

    rst_sync #(
        .STAGES (STAGES)
    ) dut_rsync (
    /*  input   */  .iCLK   (clk       ),
    /*  input   */  .iRST_N (rst_n     ),
    /*  output  */  .oRST_N (rst_n_sync)
    );

    dff_en #(                       // 동기화된 리셋을 쓰는 예
        .WIDTH (W)
    ) dut_ff (
    /*  input   */  .iCLK   (clk       ),
    /*  input   */  .iRST_N (rst_n_sync),
    /*  input   */  .iEN    (en        ),
    /*  input   */  .iD     (d         ),
    /*  output  */  .oQ     (q         )
    );

    //==========================================================================
    // 클럭
    //==========================================================================
    always #5 clk = ~clk;

    //==========================================================================
    // 체커 task : signed 로 받아서 signed 결과(-2)와 unsigned 결과를 모두 비교
    //   unsigned 값은 0 확장, signed 값은 부호 확장되어 32비트로 들어온다
    //==========================================================================
    task automatic check(input string tag, input logic signed [31:0] got,
                         input logic signed [31:0] exp);
        chk_cnt++;
        if (got !== exp) begin
            err_cnt++;
            $display("%t ERROR %s got=%h exp=%h", $time, tag, got, exp);
        end
    endtask

    //==========================================================================
    // 자극 + 검사 (조합 데모는 #1 뒤 같은 프로세스에서 검사)
    //==========================================================================
    initial begin
        rst_n = 1'b0;
        en    = 1'b0;
        d     = '0;
        #1;                                         // 시간 0 경쟁 회피 : always @(iA) 가
                                                    // 이벤트 대기 상태에 들어간 뒤 자극 시작

        //----------------------------------------------------------------------
        // ① sensitivity 누락 : iB 만 바꾸면 BAD 출력은 갱신되지 않는다
        //----------------------------------------------------------------------
        sb = 1'b0;                                  // iB 를 먼저 안정시킨다
        #1;                                         // (iA 와 같은 시점에 바꾸면 포트 전파 순서에
                                                    //  따라 BAD 가 1&x=x 를 계산할 수 있음)
        sa = 1'b1;                                  // iA 변화 → BAD 블록 실행 : 1 & 0 = 0
        #1;
        sb = 1'b1;                                  // iA 는 그대로, iB 만 0 → 1
        #1;
        $display("① sens : bad=%b good=%b", sy_bad, sy_good);   // ① sens : bad=0 good=1
        check("sens bad",  sy_bad,  1'b0);          // 하드웨어(AND)라면 1 이어야 함
        check("sens good", sy_good, 1'b1);

        //----------------------------------------------------------------------
        // ② x-optimism : iSEL = x
        //   A=FF, B=0F → 상위 4비트는 다르고(x), 하위 4비트는 같다(1111)
        //----------------------------------------------------------------------
        xa   = 8'hFF;
        xb   = 8'h0F;
        xsel = 1'bx;
        #1;
        $display("② xopt : if=%b tern=%b case=%b", xy_if, xy_tern, xy_case);
                                    // ② xopt : if=00001111 tern=xxxx1111 case=xxxxxxxx
        check("xopt if",   xy_if,   8'b0000_1111);  // x 가 숨겨짐
        check("xopt tern", xy_tern, 8'bxxxx_1111);
        check("xopt case", xy_case, 8'bxxxx_xxxx);  // x 가 드러남

        //----------------------------------------------------------------------
        // ③ 폭 잘림 : 200 + 100 = 300 (9비트 필요)
        //   8비트로 잘리면 300 - 256 = 44,  평균 BAD = 44 >> 1 = 22
        //----------------------------------------------------------------------
        wa = 8'd200;
        wb = 8'd100;
        #1;
        $display("③ width : sum9=%0d sum8=%0d cat9=%0d avg_bad=%0d avg_good=%0d",
                 w_sum9, w_sum8, w_cat9, w_avg_bad, w_avg_good);
                                    // ③ width : sum9=300 sum8=44 cat9=44 avg_bad=22 avg_good=150
        check("sum9",     w_sum9,     300);
        check("sum8",     w_sum8,     44);
        check("cat9",     w_cat9,     44);
        check("avg_bad",  w_avg_bad,  22);
        check("avg_good", w_avg_good, 150);

        //----------------------------------------------------------------------
        // ④ signed 혼용 : iS = -3 (FD), iU = 5
        //----------------------------------------------------------------------
        s_in = -8'sd3;
        u_in = 8'd5;
        #1;
        $display("④ sign : add_mix=%0d add_good=%0d inc_bad=%0d inc_good=%0d lt_mix=%b lt_good=%b",
                 add_mix, add_good, inc_bad, inc_good, lt_mix, lt_good);
                                    // ④ sign : add_mix=258 add_good=2 inc_bad=254 inc_good=-2 lt_mix=0 lt_good=1
        check("add_mix",  add_mix,  258);
        check("add_good", add_good, 2);
        check("inc_bad",  inc_bad,  254);
        check("inc_good", inc_good, -2);
        check("lt_mix",   lt_mix,   1'b0);
        check("lt_good",  lt_good,  1'b1);

        //----------------------------------------------------------------------
        // ⑤ reset synchronizer
        //   negedge 에서 iRST_N 해제 → k 번째 negedge 에서 oRST_N = (k >= STAGES)
        //----------------------------------------------------------------------
        repeat (2) @(posedge clk);
        check("rsync assert", rst_n_sync, 1'b0);
        @(negedge clk) rst_n = 1'b1;
        for (int k = 1; k <= STAGES + 1; k++) begin
            @(negedge clk);
            $display("⑤ rst_sync k=%0d oRST_N=%b", k, rst_n_sync);  // k=1:0  k=2:1  k=3:1
            check("rsync release", rst_n_sync, (k >= STAGES));
        end

        // 동기화된 리셋 아래에서 enable FF 동작
        en = 1'b1;
        d  = 8'hA5;
        @(negedge clk);
        en = 1'b0;
        d  = 8'h3C;                                 // enable 꺼짐 → 무시
        @(negedge clk);
        $display("⑤ dff_en q=%h", q);               // ⑤ dff_en q=a5
        check("dff_en", q, 8'hA5);

        // 리셋 assert 는 클럭과 무관하게 즉시
        #2 rst_n = 1'b0;
        #1;
        $display("⑤ async assert : oRST_N=%b q=%h", rst_n_sync, q);   // oRST_N=0 q=00
        check("rsync async", rst_n_sync, 1'b0);
        check("dff_en rst",  q,          8'h00);

        //----------------------------------------------------------------------
        // 결과
        //----------------------------------------------------------------------
        if (err_cnt == 0) $display("[ex2_9] PASS  checks=%0d", chk_cnt);   // checks=23
        else              $display("[ex2_9] FAIL  errors=%0d checks=%0d", err_cnt, chk_cnt);
        $finish;
    end

    initial begin
        #100us;
        $display("[ex2_9] TIMEOUT");
        $finish;
    end

endmodule
