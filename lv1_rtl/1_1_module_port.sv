//==============================================================================
// 파일 : 1_1_module_port.sv
// 주제 : [Lv.1 / 1-1] module, port, 인스턴스화
// 실행 : xrun -sv 1_1_module_port.sv -top ex1_1
//        xvlog -sv 1_1_module_port.sv ; xelab ex1_1 -s ex1_1 ; xsim ex1_1 -R
//------------------------------------------------------------------------------
// 핵심 요약
//   - module ... endmodule 이 하드웨어 블록 하나. 모듈 안에 모듈을 "선언"할 수는
//     없고, "인스턴스(복사본)"만 만들 수 있다.
//   - 포트 방향 : input / output / inout
//   - 포트 연결 : named(.port(sig)) 를 쓴다. positional(순서) 은 쓰지 않는다.
//   - parameter 는 인스턴스할 때 바꿀 수 있는 상수, localparam 은 못 바꾸는 상수.
//==============================================================================

module half_adder (
    input  logic iA,
    input  logic iB,
    output logic oSUM,
    output logic oCARRY
);
    assign oSUM   = iA ^ iB;    
    assign oCARRY = iA & iB;
endmodule

module adder #(
    parameter int WIDTH = 8                     
) (
    input  logic [WIDTH-1:0] iA,
    input  logic [WIDTH-1:0] iB,
    output logic [WIDTH:0]   oSUM               
);

    assign oSUM = iA + iB;
endmodule

module full_adder (
    input  logic iA,
    input  logic iB,
    input  logic iCIN,
    output logic oSUM,
    output logic oCOUT
);
    logic s1;           
    logic c1;           
    logic c2;           

    half_adder      u_ha0 (
    /*  input   */  .iA     (iA  ),
    /*  input   */  .iB     (iB  ),
    /*  output  */  .oSUM   (s1  ),
    /*  output  */  .oCARRY (c1  ));

    half_adder u_ha1 (
    /*  input   */  .iA     (s1  ),
    /*  input   */  .iB     (iCIN),
    /*  output  */  .oSUM   (oSUM),
    /*  output  */  .oCARRY (c2  )
    );

    assign oCOUT = c1 | c2;
endmodule


//--------------------------------------------------------------------------
//  TESTBENCH
//--------------------------------------------------------------------------
module ex1_1;

    logic       a, b, cin;
    logic       sum, cout;
    logic [3:0] x, y;
    logic [4:0] xy_sum;

    full_adder u_fa (
    /*  input   */  .iA    (a   ),
    /*  input   */  .iB    (b   ),
    /*  input   */  .iCIN  (cin ),
    /*  output  */  .oSUM  (sum ),
    /*  output  */  .oCOUT (cout)
    );

    adder #(
        .WIDTH (4)
    ) u_add4 (
    /*  input   */  .iA   (x     ),
    /*  input   */  .iB   (y     ),
    /*  output  */  .oSUM (xy_sum)
    );

    logic s_pos, c_pos;
    half_adder  u_ha_pos (
    /*  input   */  a,          // 1 번째 포트 iA
    /*  input   */  b,          // 2 번째 포트 iB
    /*  output  */  s_pos,      // 3 번째 포트 oSUM
    /*  output  */  c_pos       // 4 번째 포트 oCARRY
    );

    //--------------------------------------------------------------------------
    // (4) .* (wildcard) — 이름이 같은 신호를 자동 연결 (SV 전용)
    //     TB 에서 가끔 쓰지만, 무엇이 연결됐는지 안 보여서 RTL 에서는 비추천.
    //     아래는 현재 scope 의 iA, iB, oSUM, oCARRY 가 같은 이름 포트에 붙는다.
    //--------------------------------------------------------------------------
    logic iA, iB, oSUM, oCARRY;
    half_adder u_ha_star (.*);

    //--------------------------------------------------------------------------
    // (5) .name (implicit) — .iA 는 .iA(iA) 의 줄임 (SV 전용)
    //     ( ) 를 비워 두면 "연결 안 함". 출력 포트를 안 쓸 때 명시적으로 표시.
    //--------------------------------------------------------------------------
    half_adder u_ha_dot (
    /*  input   */  .iA,
    /*  input   */  .iB,
    /*  output  */  .oSUM   (),         // 미연결 출력
    /*  output  */  .oCARRY ()
    );

    //--------------------------------------------------------------------------
    //  Main
    //--------------------------------------------------------------------------
    initial begin
        // 전가산기 진리표 8가지
        for (int i = 0; i < 8; i++) begin
            {a, b, cin} = i[2:0];       // 3비트를 한 번에 나눠 넣기 (concat 좌변)
            #1;                          // 조합 논리가 반영될 시간
            $display("a=%b b=%b cin=%b -> cout=%b sum=%b", a, b, cin, cout, sum);
        end

        // 계층 참조 : 인스턴스이름.내부신호 로 안쪽 신호를 볼 수 있다 (TB 전용)
        $display("u_fa 내부 s1 = %b", u_fa.s1);

        // 파라미터 오버라이드 결과
        x = 4'hF;
        y = 4'h1;
        #1;
        $display("4'hF + 4'h1 = 5'h%h (carry 보존)", xy_sum);   // 10

        // .* 연결 확인
        iA = 1'b1;
        iB = 1'b1;
        #1;
        $display(".* : oSUM=%b oCARRY=%b", oSUM, oCARRY);       // 0 1

        $finish;
    end
endmodule
