//==============================================================================
// 파일 : 1_5_comb.sv
// 주제 : [Lv.1 / 1-5] 조합논리 — assign, always_comb, if / case, 래치 방지
// 실행 : xrun -sv 1_5_comb.sv -top ex1_5
//------------------------------------------------------------------------------
// 핵심 요약
//   - 조합논리 작성법은 두 가지 : assign (한 줄짜리), always_comb (분기가 있을 때)
//   - always_comb 안에서는 blocking '=' 만 쓴다.
//   - 모든 경로에서 모든 출력에 값을 넣는다. 안 넣으면 래치가 생긴다.
//       방법 A : 블록 첫 줄에 기본값   (추천, 출력이 여러 개일 때 특히 편함)
//       방법 B : if 는 else, case 는 default 를 반드시
//   - always @(*) 대신 always_comb 를 쓴다 (시간 0 실행, 다중 driver 검사, 래치 경고).
//==============================================================================


//------------------------------------------------------------------------------
// 1. 4:1 MUX — 같은 회로를 세 가지로
//------------------------------------------------------------------------------
module mux4 #(
    parameter int WIDTH = 8
) (
    input  logic [WIDTH-1:0] iD0,
    input  logic [WIDTH-1:0] iD1,
    input  logic [WIDTH-1:0] iD2,
    input  logic [WIDTH-1:0] iD3,
    input  logic [1:0]       iSEL,
    output logic [WIDTH-1:0] oY_CASE,
    output logic [WIDTH-1:0] oY_IF,
    output logic [WIDTH-1:0] oY_ASSIGN
);
    // (a) case : 선택 신호 하나로 고를 때 가장 읽기 좋다
    always_comb begin
        case (iSEL)
            2'd0:    oY_CASE = iD0;
            2'd1:    oY_CASE = iD1;
            2'd2:    oY_CASE = iD2;
            2'd3:    oY_CASE = iD3;
            default: oY_CASE = 'x;      // iSEL 이 x/z 일 때만 온다.
                                        // 'x 를 넣으면 시뮬에서 x 가 퍼져 버그가 보이고,
                                        // 합성에서는 don't care 로 최적화된다.
        endcase
    end

    // (b) if / else if : 우선순위가 있는 구조로 합성될 수 있다 (MUX 체인)
    always_comb begin
        if      (iSEL == 2'd0) oY_IF = iD0;
        else if (iSEL == 2'd1) oY_IF = iD1;
        else if (iSEL == 2'd2) oY_IF = iD2;
        else                   oY_IF = iD3;     // else 가 있어서 래치 없음
    end

    // (c) assign + 조건 연산자 : 짧을 때만. 중첩이 깊어지면 읽기 어렵다
    assign oY_ASSIGN = iSEL[1] ? (iSEL[0] ? iD3 : iD2)
                               : (iSEL[0] ? iD1 : iD0);
endmodule


//------------------------------------------------------------------------------
// 2. 2:4 디코더 — "기본값 먼저, 필요한 비트만 덮어쓰기" 패턴
//------------------------------------------------------------------------------
module dec2to4 (
    input  logic       iEN,
    input  logic [1:0] iA,
    output logic [3:0] oY
);
    always_comb begin
        oY = '0;                // 기본값 : 이 줄 덕분에 래치가 생길 수 없다
        if (iEN)
            oY[iA] = 1'b1;      // 변수 인덱스로 한 비트만 1
    end
endmodule


//------------------------------------------------------------------------------
// 3. 우선순위 인코더 — casez 와 for 루프 두 가지
//    iREQ 중 1 인 가장 높은 비트 번호를 낸다.
//------------------------------------------------------------------------------
module prienc4 (
    input  logic [3:0] iREQ,
    output logic [1:0] oIDX_CASEZ,
    output logic       oVALID_CASEZ,
    output logic [1:0] oIDX_LOOP,
    output logic       oVALID_LOOP
);
    // (a) casez : ? 자리는 don't care. 위에서부터 먼저 맞는 항목이 선택된다.
    //     casex 는 입력의 x 까지 don't care 로 봐서 x 버그를 숨긴다 → 쓰지 않는다.
    always_comb begin
        oIDX_CASEZ   = '0;
        oVALID_CASEZ = 1'b0;
        casez (iREQ)
            4'b1???: begin oIDX_CASEZ = 2'd3; oVALID_CASEZ = 1'b1; end
            4'b01??: begin oIDX_CASEZ = 2'd2; oVALID_CASEZ = 1'b1; end
            4'b001?: begin oIDX_CASEZ = 2'd1; oVALID_CASEZ = 1'b1; end
            4'b0001: begin oIDX_CASEZ = 2'd0; oVALID_CASEZ = 1'b1; end
            default: ;          // 4'b0000 : 위의 기본값 유지
        endcase
    end

    // (b) for 루프 : 폭이 파라미터일 때 유리. 루프는 하드웨어로 "펼쳐진다".
    //     LSB 부터 올라가며 덮어쓰므로 마지막(가장 높은) 1 이 남는다.
    always_comb begin
        oIDX_LOOP   = '0;
        oVALID_LOOP = 1'b0;
        for (int i = 0; i < 4; i++) begin
            if (iREQ[i]) begin
                oIDX_LOOP   = i[1:0];
                oVALID_LOOP = 1'b1;
            end
        end
    end
endmodule


//------------------------------------------------------------------------------
// 4. unique / priority 수식어
//
//    unique case    : "항목 중 정확히 하나만 맞는다" 고 약속
//                     → 시뮬 : 아무것도 안 맞거나 두 개 이상 맞으면 경고
//                     → 합성 : 우선순위 로직 없이 병렬 MUX 로 만든다
//    unique0 case   : unique 와 같지만 "아무것도 안 맞아도 됨"
//    priority case  : "위에서부터 우선순위, 하나는 반드시 맞는다"
//                     → 시뮬 : 아무것도 안 맞으면 경고
//    unique if / priority if 도 같은 의미로 쓸 수 있다.
//
//    주의 : 약속이 틀리면 시뮬과 합성 결과가 달라질 수 있다.
//           경고를 무시하지 말 것. 확신이 없으면 그냥 case + default 를 쓴다.
//------------------------------------------------------------------------------
module alu4 (
    input  logic [1:0] iOP,
    input  logic [7:0] iA,
    input  logic [7:0] iB,
    output logic [7:0] oY
);
    always_comb begin
        oY = '0;
        unique case (iOP)       // 2비트 4가지를 모두 나열 → 항상 정확히 하나 일치
            2'b00: oY = iA + iB;
            2'b01: oY = iA - iB;
            2'b10: oY = iA & iB;
            2'b11: oY = iA | iB;
        endcase
    end
endmodule


//------------------------------------------------------------------------------
// 5. 래치가 생기는 코드 (나쁜 예 — 컴파일되지 않도록 주석 처리)
//
//   always_comb begin
//       if (iEN) oY = iD;          // iEN=0 일 때 oY 에 값이 없음
//   end                            // → "이전 값 기억" 필요 → 래치
//
//   always_comb begin
//       case (iSEL)
//           2'd0: oY = iD0;
//           2'd1: oY = iD1;        // 2, 3 이 없고 default 도 없음 → 래치
//       endcase
//   end
//
//   always_comb begin
//       oA = 1'b0;                 // oA 는 기본값 있음
//       if (iEN) begin
//           oA = 1'b1;
//           oB = 1'b1;             // oB 는 else 경로에 값이 없음 → oB 만 래치
//       end
//   end
//
//   always_comb 안에서 래치가 추론되면 툴이 경고/에러를 낸다.
//   래치를 "일부러" 만들 때는 always_latch 를 써서 의도를 밝힌다 (거의 안 씀).
//
//   always_latch begin
//       if (iEN) oQ = iD;
//   end
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 6. 조합 루프 (나쁜 예) : 출력이 자기 자신의 입력이 되면 발진/무한 루프
//
//   assign y = ~y;                 // 시뮬이 멈추거나, 합성에서 timing loop 경고
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// TB
//------------------------------------------------------------------------------
module ex1_5;

    logic [7:0] d0, d1, d2, d3;
    logic [1:0] sel;
    logic [7:0] y_case, y_if, y_assign;

    logic       en;
    logic [1:0] a;
    logic [3:0] dec;

    logic [3:0] req;
    logic [1:0] idx_z, idx_l;
    logic       vld_z, vld_l;

    logic [1:0] op = 2'b00;     // x 로 두면 시간 0 에 unique case 경고가 난다
    logic [7:0] alu_y;

    mux4 #(
        .WIDTH (8)
    ) u_mux (
    /*  input   */  .iD0       (d0      ),
    /*  input   */  .iD1       (d1      ),
    /*  input   */  .iD2       (d2      ),
    /*  input   */  .iD3       (d3      ),
    /*  input   */  .iSEL      (sel     ),
    /*  output  */  .oY_CASE   (y_case  ),
    /*  output  */  .oY_IF     (y_if    ),
    /*  output  */  .oY_ASSIGN (y_assign)
    );

    dec2to4 u_dec (
    /*  input   */  .iEN (en ),
    /*  input   */  .iA  (a  ),
    /*  output  */  .oY  (dec)
    );

    prienc4 u_pe (
    /*  input   */  .iREQ         (req  ),
    /*  output  */  .oIDX_CASEZ   (idx_z),
    /*  output  */  .oVALID_CASEZ (vld_z),
    /*  output  */  .oIDX_LOOP    (idx_l),
    /*  output  */  .oVALID_LOOP  (vld_l)
    );

    alu4 u_alu (
    /*  input   */  .iOP (op   ),
    /*  input   */  .iA  (d0   ),
    /*  input   */  .iB  (d1   ),
    /*  output  */  .oY  (alu_y)
    );

    initial begin
        d0 = 8'h10;
        d1 = 8'h21;
        d2 = 8'h32;
        d3 = 8'h43;

        $display("--- MUX (case / if / assign 세 출력이 같아야 함) ---");
        for (int i = 0; i < 4; i++) begin
            sel = i[1:0];
            #1;
            $display("sel=%0d : %h %h %h", sel, y_case, y_if, y_assign);
        end
        sel = 2'bxx;
        #1;
        $display("sel=x : %h %h %h  (case 는 x, if 는 else 로 가서 d3)", y_case, y_if, y_assign);

        $display("--- 디코더 ---");
        en = 1'b1;
        for (int i = 0; i < 4; i++) begin
            a = i[1:0];
            #1;
            $display("a=%0d : %b", a, dec);
        end
        en = 1'b0;
        #1;
        $display("en=0 : %b", dec);

        $display("--- 우선순위 인코더 (casez / loop 같아야 함) ---");
        for (int i = 0; i < 16; i++) begin
            req = i[3:0];
            #1;
            $display("req=%b : idx=%0d/%0d valid=%b/%b", req, idx_z, idx_l, vld_z, vld_l);
        end

        $display("--- ALU (d0=10, d1=21) ---");
        for (int i = 0; i < 4; i++) begin
            op = i[1:0];
            #1;
            $display("op=%b : %h", op, alu_y);
        end

        $finish;
    end

endmodule
