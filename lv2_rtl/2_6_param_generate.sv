//==============================================================================
// 파일 : 2_6_param_generate.sv
// 주제 : [Lv.2 / 2-6] parameter 와 generate
// 실행 : xrun -sv 2_6_param_generate.sv -top ex2_6
//------------------------------------------------------------------------------
// 핵심 요약
//   - parameter  : 밖에서 바꿀 수 있는 설정값.  localparam : 안에서만 쓰는 유도 상수.
//   - 폭은 parameter 에서 유도한다 : AW = $clog2(DEPTH). 매직 넘버를 쓰지 않는다.
//   - override 는 이름으로 : #(.WIDTH(8)). 위치 지정, defparam 은 쓰지 않는다.
//   - parameter type T : 폭뿐 아니라 "타입" 도 바꿀 수 있다 (struct 도 가능).
//   - generate for  : 같은 회로를 N 개 찍어낸다. genvar + 이름 붙은 블록(begin : g_xxx).
//   - generate if/case : parameter 값에 따라 회로를 "있게/없게" 만든다 (elaboration 시점).
//   - 잘못된 parameter 는 elaboration 단계에서 $error 로 막는다.
//==============================================================================
`timescale 1ns/1ps


//------------------------------------------------------------------------------
// 1. parameter vs localparam, 유도 파라미터
//
//   parameter  : 인스턴스할 때 #(...) 로 바꿀 수 있다. "설정 손잡이".
//   localparam : 바꿀 수 없다. 다른 parameter 로부터 계산되는 값에 쓴다.
//                → 사용자가 AW 를 DEPTH 와 안 맞게 넣는 실수를 원천 차단.
//
//   나쁜 예 :
//       module fifo #(parameter DEPTH = 16, parameter AW = 4) ...
//       // 누군가 DEPTH=32 로 바꾸고 AW 는 그대로 두면 → 주소가 모자라 버그
//
//   좋은 예 : AW 는 localparam 으로 유도 (아래 모듈)
//
//   $clog2(N) : ceil(log2(N)). 1→0, 2→1, 10→4, 16→4, 17→5
//     주의 : $clog2(1) = 0 → [AW-1:0] 이 [-1:0] (역방향 2비트) 가 되므로 1 이하를 따로 막는다.
//
//   참고 : #(...) 헤더가 있는 모듈에서 본문 안에 parameter 라고 쓰면
//          localparam 과 똑같이 취급된다 (밖에서 못 바꿈). 헷갈리니 localparam 으로 쓴다.
//------------------------------------------------------------------------------
module param_info #(
    parameter int DEPTH = 16
) (
    output int oAW
);
    localparam int AW = (DEPTH > 1) ? $clog2(DEPTH) : 1;   // DEPTH 에서 유도

    assign oAW = AW;
endmodule


//------------------------------------------------------------------------------
// 2. generate for — full adder 를 WIDTH 개 이어서 ripple-carry adder 만들기
//
//   for (genvar i = 0; i < WIDTH; i++) begin : g_fa
//       full_adder u_fa (...);
//   end
//
//   - genvar      : elaboration 때만 존재하는 "회로 복사용" 변수. 하드웨어가 아니다.
//   - begin : g_fa : 블록 이름. 생략하면 툴이 genblk1 같은 이름을 지어서
//                   파형/계층 이름을 찾기 어렵다 → 항상 이름을 붙인다.
//   - 만들어지는 계층 이름 : g_fa[0].u_fa, g_fa[1].u_fa, ... g_fa[WIDTH-1].u_fa
//                            TB 에서 dut.g_fa[3].u_fa.oCO 처럼 접근 가능.
//   - generate / endgenerate 키워드는 SV 에서 생략 가능 (써도 됨).
//
//   always_comb 안의 for 루프와 차이 :
//       always_comb for  → "문장" 을 반복 (한 블록 안 로직이 펼쳐짐)
//       generate for     → "모듈 인스턴스, assign, always 블록" 자체를 복사
//
//   wire 를 쓰는 이유 : carry 의 각 비트를 서로 다른 인스턴스 출력 포트가 구동한다.
//       logic(변수) 도 비트가 다르면 합법이지만, 일부 툴이 다중 driver 로 오해하므로
//       "여러 곳에서 연결되는 배선" 은 wire 로 선언하는 편이 안전하다.
//------------------------------------------------------------------------------
module full_adder (
    input  logic iA,
    input  logic iB,
    input  logic iCI,
    output logic oS,
    output logic oCO
);
    assign oS  = iA ^ iB ^ iCI;
    assign oCO = (iA & iB) | (iA & iCI) | (iB & iCI);
endmodule


module rca #(
    parameter int WIDTH = 4
) (
    input  logic [WIDTH-1:0] iA,
    input  logic [WIDTH-1:0] iB,
    input  logic             iCI,
    output logic [WIDTH-1:0] oS,
    output logic             oCO
);
    wire [WIDTH:0]   carry;     // carry[0] = 입력 캐리, carry[WIDTH] = 출력 캐리
    wire [WIDTH-1:0] sum;

    assign carry[0] = iCI;

    for (genvar i = 0; i < WIDTH; i++) begin : g_fa
        full_adder u_fa (
        /*  input   */  .iA  (iA[i]     ),
        /*  input   */  .iB  (iB[i]     ),
        /*  input   */  .iCI (carry[i]  ),
        /*  output  */  .oS  (sum[i]    ),
        /*  output  */  .oCO (carry[i+1])
        );
    end

    assign oS  = sum;
    assign oCO = carry[WIDTH];
endmodule


//------------------------------------------------------------------------------
// 3. generate case / if — 구현 선택, 선택적 출력 레지스터, parameter 검사
//
//   IMPL    = 0 : 위의 ripple-carry (generate for 로 만든 구조)
//             1 : '+' 연산자 (합성 툴이 타이밍에 맞는 가산기를 골라 준다 → 실무 추천)
//   OUT_REG = 1 : 출력에 FF 한 단 (latency 1), 0 : 조합 출력 (latency 0)
//
//   - 조건은 반드시 상수(parameter)여야 한다. 신호로는 generate 분기를 못 고른다.
//   - 선택되지 않은 분기는 "아예 존재하지 않는다" (면적 0, 계층에도 없음).
//   - 분기마다 이름을 붙이면 계층 이름이 dut.g_ripple.u_rca... 처럼 된다.
//
//   parameter 검사 : 지원하지 않는 값이면 elaboration 에서 $error 로 멈춘다.
//     - generate 안의 $error/$warning/$fatal 은 SV-2009 의 elaboration system task.
//       시뮬 시작 전에, 합성 때도 걸러진다 (initial 블록이 필요 없다).
//     - 아주 오래된 툴이 지원하지 않으면 그 줄만 주석 처리해도 동작에는 영향 없다.
//------------------------------------------------------------------------------
module add_top #(
    parameter int WIDTH   = 8,
    parameter int IMPL    = 0,
    parameter bit OUT_REG = 1'b1
) (
    input  logic             iCLK,
    input  logic             iRST_N,
    input  logic [WIDTH-1:0] iA,
    input  logic [WIDTH-1:0] iB,
    output logic [WIDTH:0]   oSUM     // 캐리까지 WIDTH+1 비트
);
    localparam int SW = WIDTH + 1;    // 합 폭은 WIDTH 에서 유도

    wire [SW-1:0] sum_c;              // 조합 합

    //--------------------------------------------------------------------------
    // (a) generate case : 구현 선택
    //--------------------------------------------------------------------------
    case (IMPL)
        0: begin : g_ripple
            rca #(
                .WIDTH (WIDTH)
            ) u_rca (
            /*  input   */  .iA  (iA              ),
            /*  input   */  .iB  (iB              ),
            /*  input   */  .iCI (1'b0            ),
            /*  output  */  .oS  (sum_c[WIDTH-1:0]),
            /*  output  */  .oCO (sum_c[WIDTH]    )
            );
        end
        1: begin : g_behav
            assign sum_c = {1'b0, iA} + {1'b0, iB};   // 한 비트 늘려서 캐리 보존
        end
        default: begin : g_bad_impl
            $error("add_top : IMPL=%0d 는 지원하지 않음 (0 또는 1)", IMPL);
        end
    endcase

    //--------------------------------------------------------------------------
    // (b) generate if : 선택적 출력 레지스터
    //     oSUM 은 둘 중 "실제로 만들어지는" 한 블록에서만 구동되므로 다중 driver 아님
    //--------------------------------------------------------------------------
    if (OUT_REG) begin : g_oreg
        always_ff @(posedge iCLK or negedge iRST_N) begin
            if (!iRST_N) oSUM <= '0;
            else         oSUM <= sum_c;
        end
    end else begin : g_ocomb
        assign oSUM = sum_c;
    end
endmodule


//------------------------------------------------------------------------------
// 4. parameter type — 타입 자체를 파라미터로
//
//   parameter type T = logic [7:0]
//   - 같은 레지스터 코드를 8비트 벡터, 16비트 벡터, packed struct 등에 재사용.
//   - 리셋값 '0 은 packed 타입이면 무엇이든 "모든 비트 0" 이 된다.
//   - 폭이 필요하면 $bits(T) 로 꺼낸다.
//   - 합성 : Vivado, Genus, DC 모두 지원. 단, unpacked 타입(동적 배열 등)은 불가.
//------------------------------------------------------------------------------
module dff_t #(
    parameter type T = logic [7:0]
) (
    input  logic iCLK,
    input  logic iRST_N,
    input  logic iEN,
    input  T     iD,
    output T     oQ
);
    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N)  oQ <= '0;
        else if (iEN) oQ <= iD;
    end
endmodule


//------------------------------------------------------------------------------
// 5. 단수(STAGES)가 파라미터인 동기화기 (CDC 2-flop / 3-flop)
//
//   iD ──▶[stg0]──▶[stg1]──▶ ... ──▶[stg STAGES-1]──▶ oQ
//
//   - STAGES < 2 는 metastability 해소 시간이 부족 → elaboration 에서 에러.
//   - WIDTH > 1 은 "서로 독립인 1비트 신호 묶음" 또는 Gray code 일 때만 허용.
//     일반 멀티비트 버스를 이걸로 넘기면 비트마다 도착 사이클이 달라 깨진 값이 나온다.
//     → 버스는 handshake 또는 async FIFO 로.
//   - (* ASYNC_REG = "TRUE" *) : Vivado 에게 "동기화 FF 이니 가까이 배치하라" 는 힌트.
//     다른 툴은 모르는 attribute 를 무시한다.
//   - 지연 : iD 변화 후 STAGES 번째 상승 에지에서 oQ 에 보인다.
//------------------------------------------------------------------------------
module sync_nff #(
    parameter int STAGES = 2,
    parameter int WIDTH  = 1
) (
    input  logic             iCLK,
    input  logic             iRST_N,
    input  logic [WIDTH-1:0] iD,
    output logic [WIDTH-1:0] oQ
);
    if (STAGES < 2) begin : g_chk_stages
        $error("sync_nff : STAGES=%0d, 최소 2 이상이어야 함", STAGES);
    end

    (* ASYNC_REG = "TRUE" *) logic [WIDTH-1:0] stg [STAGES];

    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) begin
            for (int s = 0; s < STAGES; s++) stg[s] <= '0;
        end else begin
            stg[0] <= iD;
            for (int s = 1; s < STAGES; s++) stg[s] <= stg[s-1];
        end
    end

    assign oQ = stg[STAGES-1];
endmodule


//------------------------------------------------------------------------------
// 6. parameter override 방법 비교
//
//   (O) 이름 지정 (named) — 항상 이걸 쓴다
//       rca #(.WIDTH(8)) u_rca (...);
//
//   (△) 위치 지정 (positional) — 파라미터 순서가 바뀌면 조용히 틀린 값이 들어간다
//       add_top #(8, 1, 1'b0) u_add (...);     // 8 이 WIDTH 인지 IMPL 인지 읽기 어렵다
//
//   (X) defparam — IEEE 1800 에서 deprecated
//       defparam u_rca.WIDTH = 8;
//       - 다른 파일, 다른 계층에서 아무 인스턴스의 파라미터를 몰래 바꿀 수 있어
//         코드만 보고 실제 값을 알 수 없다.
//       - elaboration 순서 문제를 일으키고, 일부 합성 툴은 지원하지 않는다.
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// TB : self-checking
//   ① 유도 파라미터  ② rca 전수 검사  ③ add_top 두 구성(조합/레지스터)
//   ④ 계층 이름 접근  ⑤ sync_nff 지연  ⑥ parameter type (struct)
//------------------------------------------------------------------------------
module ex2_6;

    //==========================================================================
    // 파라미터·신호 선언
    //==========================================================================
    localparam int RW     = 4;      // rca 폭
    localparam int AW8    = 8;      // add_top 폭
    localparam int STAGES = 3;      // 동기화기 단수

    typedef struct packed {
        logic [3:0] a;
        logic       b;
    } pkt_t;                        // 5비트 packed struct

    logic           clk = 1'b0;
    logic           rst_n;

    int             aw_1, aw_10, aw_16, aw_17;

    logic [RW-1:0]  a4, b4, s4;
    logic           ci, co4;

    logic [AW8-1:0] a8, b8;
    logic [AW8:0]   sum_c0, sum_r1;

    logic           sync_d, sync_q;

    logic           d_en;
    logic [7:0]     d8, q8;
    pkt_t           s_d, s_q;

    int             exp_sum;
    int             err_cnt = 0;
    int             chk_cnt = 0;

    //==========================================================================
    // DUT 인스턴스
    //==========================================================================
    param_info #(.DEPTH(1 )) dut_p1  (
    /*  output  */  .oAW (aw_1)
    );
    param_info #(.DEPTH(10)) dut_p10 (
    /*  output  */  .oAW (aw_10)
    );
    param_info #(.DEPTH(16)) dut_p16 (
    /*  output  */  .oAW (aw_16)
    );
    param_info #(.DEPTH(17)) dut_p17 (
    /*  output  */  .oAW (aw_17)
    );

    rca #(
        .WIDTH (RW)
    ) dut_rca (
    /*  input   */  .iA  (a4 ),
    /*  input   */  .iB  (b4 ),
    /*  input   */  .iCI (ci ),
    /*  output  */  .oS  (s4 ),
    /*  output  */  .oCO (co4)
    );

    add_top #(                      // ripple + 조합 출력
        .WIDTH   (AW8 ),
        .IMPL    (0   ),
        .OUT_REG (1'b0)
    ) dut_a0 (
    /*  input   */  .iCLK   (clk   ),
    /*  input   */  .iRST_N (rst_n ),
    /*  input   */  .iA     (a8    ),
    /*  input   */  .iB     (b8    ),
    /*  output  */  .oSUM   (sum_c0)
    );

    add_top #(                      // '+' + 레지스터 출력
        .WIDTH   (AW8 ),
        .IMPL    (1   ),
        .OUT_REG (1'b1)
    ) dut_a1 (
    /*  input   */  .iCLK   (clk   ),
    /*  input   */  .iRST_N (rst_n ),
    /*  input   */  .iA     (a8    ),
    /*  input   */  .iB     (b8    ),
    /*  output  */  .oSUM   (sum_r1)
    );

    sync_nff #(
        .STAGES (STAGES),
        .WIDTH  (1     )
    ) dut_sync (
    /*  input   */  .iCLK   (clk   ),
    /*  input   */  .iRST_N (rst_n ),
    /*  input   */  .iD     (sync_d),
    /*  output  */  .oQ     (sync_q)
    );

    dff_t dut_d8 (                  // T 기본값 logic [7:0]
    /*  input   */  .iCLK   (clk  ),
    /*  input   */  .iRST_N (rst_n),
    /*  input   */  .iEN    (d_en ),
    /*  input   */  .iD     (d8   ),
    /*  output  */  .oQ     (q8   )
    );

    dff_t #(
        .T (pkt_t)                  // 타입을 struct 로 override
    ) dut_ds (
    /*  input   */  .iCLK   (clk  ),
    /*  input   */  .iRST_N (rst_n),
    /*  input   */  .iEN    (d_en ),
    /*  input   */  .iD     (s_d  ),
    /*  output  */  .oQ     (s_q  )
    );

    //==========================================================================
    // 클럭
    //==========================================================================
    always #5 clk = ~clk;

    //==========================================================================
    // 체커 task : 같은 프로세스 안에서 호출하므로 경쟁 없음
    //==========================================================================
    task automatic check(input string tag, input logic [31:0] got, input logic [31:0] exp);
        chk_cnt++;
        if (got !== exp) begin
            err_cnt++;
            $display("%t ERROR %s got=%0h exp=%0h", $time, tag, got, exp);
        end
    endtask

    //==========================================================================
    // 자극 + 검사
    //==========================================================================
    initial begin
        rst_n  = 1'b0;
        a4     = '0;
        b4     = '0;
        ci     = 1'b0;
        a8     = '0;
        b8     = '0;
        sync_d = 1'b0;
        d_en   = 1'b0;
        d8     = '0;
        s_d    = '0;
        repeat (2) @(posedge clk);
        @(negedge clk) rst_n = 1'b1;

        //----------------------------------------------------------------------
        // ① 유도 파라미터
        //----------------------------------------------------------------------
        $display("--- param_info : AW = $clog2(DEPTH) ---");
        $display("DEPTH=1 :%0d  10:%0d  16:%0d  17:%0d", aw_1, aw_10, aw_16, aw_17);
                                                        // DEPTH=1 :1  10:4  16:4  17:5
        check("aw_1",  aw_1,  1);
        check("aw_10", aw_10, 4);
        check("aw_16", aw_16, 4);
        check("aw_17", aw_17, 5);

        //----------------------------------------------------------------------
        // ② rca 4비트 전수 검사 : 16 x 16 x 2 = 512 경우
        //----------------------------------------------------------------------
        for (int x = 0; x < 16; x++) begin
            for (int y = 0; y < 16; y++) begin
                for (int c = 0; c < 2; c++) begin
                    a4 = x[RW-1:0];
                    b4 = y[RW-1:0];
                    ci = c[0];
                    #1;
                    check("rca", {co4, s4}, x + y + c);
                end
            end
        end
        $display("--- rca 전수 검사 512 건 완료 ---");

        //----------------------------------------------------------------------
        // ④ 계층 이름 : generate 블록 안 인스턴스에 직접 접근
        //   F + 1 : 모든 비트에서 캐리 발생
        //----------------------------------------------------------------------
        a4 = 4'hF;
        b4 = 4'h1;
        ci = 1'b0;
        #1;
        $display("F+1 : s=%h co=%b  g_fa[0].co=%b g_fa[3].co=%b", s4, co4,
                 dut_rca.g_fa[0].u_fa.oCO, dut_rca.g_fa[3].u_fa.oCO);
                                                        // F+1 : s=0 co=1  g_fa[0].co=1 g_fa[3].co=1
        check("g_fa[0].oCO", dut_rca.g_fa[0].u_fa.oCO, 1);
        check("g_fa[3].oCO", dut_rca.g_fa[3].u_fa.oCO, 1);

        a8 = 8'd200;
        b8 = 8'd100;
        #1;
        $display("200+100 = %0d  (MSB carry=%b)", sum_c0,
                 dut_a0.g_ripple.u_rca.g_fa[AW8-1].u_fa.oCO);
                                                        // 200+100 = 300  (MSB carry=1)
        check("add 200+100", sum_c0, 300);

        //----------------------------------------------------------------------
        // ③ add_top : 조합(dut_a0) 은 #1 뒤, 레지스터(dut_a1) 는 다음 negedge 에 비교
        //   첫 값은 최악 조건 255+255 (캐리가 끝까지 전파)
        //----------------------------------------------------------------------
        @(negedge clk);
        for (int k = 0; k < 20; k++) begin
            if (k == 0) begin
                a8 = 8'd255;
                b8 = 8'd255;
            end else begin
                a8 = 8'($urandom_range(255, 0));
                b8 = 8'($urandom_range(255, 0));
            end
            #1;
            exp_sum = int'(a8) + int'(b8);
            check("add_comb", sum_c0, exp_sum);
            @(negedge clk);                             // 그 사이 posedge 에서 dut_a1 이 캡처
            check("add_reg", sum_r1, exp_sum);
        end
        $display("--- add_top 20 건 완료 (255+255=%0d) ---", 255 + 255);
                                                        // ... (255+255=510) ---

        //----------------------------------------------------------------------
        // ⑤ sync_nff : STAGES=3 → 세 번째 posedge 후 oQ=1
        //   negedge k=1 : stg0=1          → oQ=0
        //   negedge k=2 : stg0,1=1        → oQ=0
        //   negedge k=3 : stg0,1,2=1      → oQ=1
        //----------------------------------------------------------------------
        sync_d = 1'b1;
        for (int k = 1; k <= STAGES + 1; k++) begin
            @(negedge clk);
            $display("sync k=%0d oQ=%b", k, sync_q);   // k=1:0  k=2:0  k=3:1  k=4:1
            check("sync", sync_q, (k >= STAGES));
        end

        //----------------------------------------------------------------------
        // ⑥ parameter type : 기본 8비트 / struct 둘 다 같은 dff_t 코드
        //----------------------------------------------------------------------
        d_en  = 1'b1;
        d8    = 8'h5A;
        s_d.a = 4'hA;
        s_d.b = 1'b1;
        @(negedge clk);
        d_en  = 1'b0;
        s_d.a = 4'h3;                                   // enable 꺼짐 → 반영되면 안 됨
        @(negedge clk);
        $display("dff_t : q8=%h  s_q=%b (a=%h b=%b)  bits=%0d/%0d",
                 q8, s_q, s_q.a, s_q.b, $bits(q8), $bits(pkt_t));
                                                        // dff_t : q8=5a  s_q=10101 (a=a b=1)  bits=8/5
        check("dff_t 8b",     q8,  8'h5A);
        check("dff_t struct", s_q, 5'b10101);

        //----------------------------------------------------------------------
        // 결과
        //----------------------------------------------------------------------
        if (err_cnt == 0) $display("[ex2_6] PASS  checks=%0d", chk_cnt);   // checks=565
        else              $display("[ex2_6] FAIL  errors=%0d checks=%0d", err_cnt, chk_cnt);
        $finish;
    end

    initial begin
        #100us;
        $display("[ex2_6] TIMEOUT");
        $finish;
    end

endmodule
