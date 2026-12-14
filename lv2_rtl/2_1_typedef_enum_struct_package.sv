//==============================================================================
// 파일 : 2_1_typedef_enum_struct_package.sv
// 주제 : [Lv.2 / 2-1] 사용자 정의 타입 — typedef, enum, struct, union, package
// 실행 : xrun -sv 2_1_typedef_enum_struct_package.sv -top ex2_1
//------------------------------------------------------------------------------
// 핵심 요약
//   - typedef  : 자주 쓰는 타입에 이름을 붙인다. 폭을 한 곳에서만 바꾸면 된다.
//   - enum     : 상태·opcode 처럼 "값의 목록" 에 이름을 붙인다. base type 을 명시한다.
//                int → enum 대입은 캐스팅이 필요하고, 정적 캐스팅은 범위 검사를 안 한다.
//   - struct packed   : 비트 필드 맵 (레지스터, 버스 명령). 통째로 벡터처럼 다룬다.
//     struct unpacked : 필드 묶음(레코드). 주로 TB 용.
//     union packed    : 같은 비트를 두 가지 이름으로 본다 (raw ↔ 필드).
//   - package  : typedef / localparam / function 을 여러 모듈이 공유하는 곳.
//                사용하는 모듈보다 "먼저" 컴파일되어야 한다.
//==============================================================================
`timescale 1ns/1ps


//------------------------------------------------------------------------------
// 1. package — 공유 타입·상수·함수를 한 곳에
//
//    왜 package 인가
//      - 같은 typedef 를 모듈마다 복사하면, 한 곳만 고치는 실수가 생긴다.
//      - `define 매크로는 전역이라 이름 충돌이 나고 타입 검사가 없다.
//      - package 는 이름 공간(namespace)을 가진다 : bus_pkg::cmd_t
//
//    컴파일 순서
//      - package 는 그것을 쓰는 모듈보다 먼저 컴파일되어야 한다.
//        이 파일에서는 맨 위에 두었다.
//      - 파일을 나누면 파일 리스트에서 pkg 파일을 맨 앞에 둔다.
//          xrun -sv bus_pkg.sv cmd_decoder.sv tb.sv
//        순서가 바뀌면 "bus_pkg is not declared / unknown package" 에러.
//
//    package 안에 넣지 않는 것 : always, assign, 인스턴스 (하드웨어가 아님)
//------------------------------------------------------------------------------
package bus_pkg;

    //--------------------------------------------------------------------------
    // 1-1. 폭 상수 : localparam 으로 둔다 (package 안의 parameter 도 localparam 처럼 동작)
    //--------------------------------------------------------------------------
    localparam int ADDR_W = 8;
    localparam int DATA_W = 16;
    localparam int ID_W   = 4;
    localparam int RSVD_W = 2;
    localparam int LEN_W  = 8;

    //--------------------------------------------------------------------------
    // 1-2. typedef : 벡터 타입에 이름 붙이기
    //      addr_t 를 쓰는 모든 곳의 폭이 ADDR_W 한 줄로 결정된다.
    //--------------------------------------------------------------------------
    typedef logic [ADDR_W-1:0] addr_t;
    typedef logic [DATA_W-1:0] data_t;
    typedef logic [LEN_W-1:0]  len_t;

    //--------------------------------------------------------------------------
    // 1-3. enum : base type 과 값을 명시
    //      - base type 을 생략하면 int (32비트, 2-state). RTL 에서는 logic [N:0] 를 명시한다.
    //      - 값을 생략하면 0, 1, 2, ... 순서. 버스 인코딩처럼 값이 스펙에 정해져 있으면 명시한다.
    //      - 2'b10 은 일부러 비워 둔 "정의되지 않은 opcode" (뒤에서 함정 예시로 쓴다)
    //--------------------------------------------------------------------------
    typedef enum logic [1:0] {
        OP_READ  = 2'b00,
        OP_WRITE = 2'b01,
        OP_NOP   = 2'b11
    } op_e;

    //--------------------------------------------------------------------------
    // 1-4. one-hot 인코딩 enum
    //      상태 하나당 FF 하나. 디코딩이 "비트 하나 보기" 라 빠르다 (FPGA 에서 흔함).
    //      FSM 에서의 사용은 2-4 에서 다룬다.
    //--------------------------------------------------------------------------
    typedef enum logic [2:0] {
        ST_IDLE = 3'b001,
        ST_BUSY = 3'b010,
        ST_DONE = 3'b100
    } st_oh_e;

    //--------------------------------------------------------------------------
    // 1-5. struct packed : 16비트 명령어 필드 맵
    //      먼저 쓴 필드가 MSB 쪽이다.
    //
    //        15   12 11 10 9  8 7            0
    //       +-------+-----+----+--------------+
    //       |  id   | op  |rsvd|     len      |
    //       +-------+-----+----+--------------+
    //
    //      packed 이므로 통째로 16비트 벡터처럼 대입·비교·FF 저장이 된다.
    //--------------------------------------------------------------------------
    typedef struct packed {
        logic [ID_W-1:0]   id;      // [15:12]
        op_e               op;      // [11:10]
        logic [RSVD_W-1:0] rsvd;    // [9:8]
        len_t              len;     // [7:0]
    } cmd_t;

    localparam int CMD_W = $bits(cmd_t);    // 16 : 필드에서 폭을 유도 (매직 넘버 없음)

    //--------------------------------------------------------------------------
    // 1-6. union packed : 같은 16비트를 raw 벡터로도, 필드로도 본다
    //      packed union 의 모든 멤버는 폭이 같아야 한다.
    //      용도 : 버스에서 받은 raw 값을 필드로 해석할 때.
    //      (packed struct 자체도 벡터 대입이 되므로, 실무에서는 struct 하나로 충분한 경우가 많다)
    //--------------------------------------------------------------------------
    typedef union packed {
        logic [CMD_W-1:0] raw;
        cmd_t             cmd;
    } cmd_u;

    //--------------------------------------------------------------------------
    // 1-7. 타입이 있는 상수 : struct 리셋 값
    //      named assignment pattern '{필드: 값} 으로 쓰면 순서 실수가 없다.
    //      CMD_RST = id 0, op NOP, len 0 → 16'h0C00
    //--------------------------------------------------------------------------
    localparam cmd_t CMD_RST = '{id: '0, op: OP_NOP, rsvd: '0, len: '0};

    //--------------------------------------------------------------------------
    // 1-8. package 함수 : 타입과 관련된 작은 판단 로직을 같이 둔다
    //      package 함수는 automatic 으로 선언한다 (이유는 2-3).
    //--------------------------------------------------------------------------
    function automatic logic is_access(input op_e op);
        return (op == OP_READ) || (op == OP_WRITE);
    endfunction

endpackage


//------------------------------------------------------------------------------
// 2. package 타입을 포트에 쓰기 (1) — scope resolution pkg::name
//
//    bus_pkg::cmd_t 처럼 매번 package 이름을 붙인다.
//    장점 : 어느 package 의 타입인지 코드만 봐도 분명하다. 이름 충돌이 없다.
//    단점 : 길다.
//
//    포트 타입을 package 로 공유하면, 연결하는 양쪽의 필드 정의가 항상 같다.
//------------------------------------------------------------------------------
module cmd_decoder (
    input  bus_pkg::cmd_t iCMD,
    output logic          oRD,
    output logic          oWR,
    output logic          oERR,     // 정의되지 않은 opcode
    output bus_pkg::len_t oLEN
);
    always_comb begin
        // 기본값 먼저 (래치 방지)
        oRD  = 1'b0;
        oWR  = 1'b0;
        oERR = 1'b0;
        oLEN = iCMD.len;                // 필드는 '.' 으로 접근

        case (iCMD.op)
            bus_pkg::OP_READ:  oRD  = 1'b1;
            bus_pkg::OP_WRITE: oWR  = 1'b1;
            bus_pkg::OP_NOP:   ;        // 아무것도 안 함 (기본값 유지)
            default:           oERR = 1'b1;
            // default 가 필요한 이유 :
            //   iCMD 가 버스에서 raw 비트로 들어오면 op 필드에 2'b10 이 올 수 있다.
            //   enum 타입이라도 하드웨어 비트는 2'b10 을 막지 못한다.
        endcase
    end
endmodule


//------------------------------------------------------------------------------
// 3. package 타입을 포트에 쓰기 (2) — 모듈 헤더 import
//
//    module 이름 뒤, 파라미터/포트 목록 앞에 import 를 쓰면
//    포트 선언에서부터 cmd_t 를 바로 쓸 수 있다.
//
//    import 방식 비교
//      import bus_pkg::*;        : 와일드카드. 실제로 "쓰는" 이름만 가져온다.
//                                  로컬에 같은 이름이 있으면 로컬이 이긴다.
//                                  두 package 를 * 로 가져와 같은 이름을 쓰면 에러.
//      import bus_pkg::cmd_t;    : 명시적. 한 이름만 가져온다. 충돌을 빨리 발견한다.
//      bus_pkg::cmd_t            : import 없이 매번 전체 경로.
//
//    나쁜 예 : 모듈 밖(파일 맨 위, $unit 영역)에 import bus_pkg::*; 를 두면
//             그 뒤에 컴파일되는 모든 파일에 퍼진다. 파일 순서에 따라 결과가 달라진다.
//------------------------------------------------------------------------------
module cmd_pipe
    import bus_pkg::*;
(
    input  logic iCLK,
    input  logic iRST_N,
    input  logic iVALID,
    input  cmd_t iCMD,
    output logic oVALID,
    output cmd_t oCMD
);
    // packed struct 는 FF 에 통째로 저장된다. 리셋 값도 struct 상수로.
    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) begin
            oVALID <= 1'b0;
            oCMD   <= CMD_RST;          // 16'h0C00
        end else begin
            oVALID <= iVALID;
            if (iVALID)
                oCMD <= iCMD;           // valid 일 때만 갱신, 아니면 유지
        end
    end
endmodule


//------------------------------------------------------------------------------
// 4. enum 의 함정 모음 (나쁜 예 — 컴파일되지 않거나 위험한 코드는 주석으로)
//
//   (a) int → enum 직접 대입은 컴파일 에러
//         op_e op;
//         op = 1;                  // 에러 : enum 에는 같은 enum 값만 대입 가능
//         op = op_e'(1);           // OK  : 정적 캐스팅 → OP_WRITE
//
//   (b) 정적 캐스팅은 범위 검사를 하지 않는다
//         op = op_e'(2);           // 컴파일 OK. 그러나 2'b10 은 목록에 없는 값
//                                  // op.name() 은 빈 문자열 "" 을 돌려준다
//       → 값이 목록에 있는지 확인하려면 $cast (TB 전용, 실행 시 검사)
//         if (!$cast(op, val)) $display("잘못된 opcode");
//
//   (c) enum 산술의 결과는 int
//         op = op + 1;             // 에러 : 우변이 int
//         op = op_e'(op + 1);      // OK. 그러나 OP_WRITE + 1 = 2 → 목록에 없음!
//         op = op.next();          // 목록 순서상 다음 (TB 용. 합성 지원은 툴마다 다름)
//
//   (d) base type 생략
//         typedef enum {A, B, C} abc_e;   // int (32비트) — 포트에 쓰면 32비트 포트가 된다
//
//   (e) 4-state base 의 enum 은 x 를 가질 수 있다 (리셋 전). 2-state(bit) base 는
//       x 를 0 으로 바꿔 버려서 리셋 버그를 숨긴다 → RTL 에서는 logic base 를 쓴다.
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 5. struct packed vs unpacked 정리
//
//   | 구분           | packed                       | unpacked                    |
//   |----------------|------------------------------|-----------------------------|
//   | 메모리 배치     | 연속 비트 벡터                | 필드별로 따로 (툴이 정함)     |
//   | 벡터처럼 연산   | 가능 (==, 대입, 슬라이스)      | 불가 (필드별로 다뤄야 함)     |
//   | 멤버 타입       | packed 타입만 (logic, enum..) | 아무거나 (int, string, 배열) |
//   | 포트 / 합성     | 합성 OK, 포트로 자주 씀       | 합성은 툴마다, 주로 TB        |
//   | 쓰는 곳         | 레지스터 맵, 버스 명령, 헤더   | TB 레코드, 기대값 묶음        |
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// TB
//------------------------------------------------------------------------------
module ex2_1;
    import bus_pkg::*;                  // TB 에서는 와일드카드 import 가 편하다

    //==========================================================================
    // 로컬 타입 (이 모듈 안에서만 보임)
    //==========================================================================
    typedef enum {RED, GREEN, BLUE} color_e;    // base 생략 → int, 값 0, 1, 2

    typedef struct {                    // unpacked struct : string 같은 TB 타입도 담을 수 있다
        string name;
        int    value;
    } rec_t;

    //==========================================================================
    // 신호 선언 (초기화가 필요한 변수는 모듈 레벨에서)
    //==========================================================================
    logic    clk = 1'b0;
    logic    rst_n;

    op_e     op;
    color_e  color;
    st_oh_e  st;
    cmd_t    cmd;
    cmd_u    cu;
    rec_t    rec;
    int      cast_ok;

    cmd_t    dec_cmd;
    logic    dec_rd, dec_wr, dec_err;
    len_t    dec_len;

    logic    pipe_vld_in, pipe_vld_out;
    cmd_t    pipe_cmd_in, pipe_cmd_out;

    int      err_cnt = 0;
    int      chk_cnt = 0;

    //==========================================================================
    // DUT 인스턴스
    //==========================================================================
    cmd_decoder dut_dec (
    /*  input   */  .iCMD (dec_cmd),
    /*  output  */  .oRD  (dec_rd ),
    /*  output  */  .oWR  (dec_wr ),
    /*  output  */  .oERR (dec_err),
    /*  output  */  .oLEN (dec_len)
    );

    cmd_pipe dut_pipe (
    /*  input   */  .iCLK   (clk         ),
    /*  input   */  .iRST_N (rst_n       ),
    /*  input   */  .iVALID (pipe_vld_in ),
    /*  input   */  .iCMD   (pipe_cmd_in ),
    /*  output  */  .oVALID (pipe_vld_out),
    /*  output  */  .oCMD   (pipe_cmd_out)
    );

    //==========================================================================
    // 클럭
    //==========================================================================
    always #5 clk = ~clk;

    //==========================================================================
    // 체크 도우미 (task 는 2-3 에서 자세히. 여기서는 반복을 줄이는 용도)
    //==========================================================================
    task automatic check(input logic cond, input string msg);
        chk_cnt++;
        if (cond !== 1'b1) begin
            err_cnt++;
            $display("%t ERROR %s", $time, msg);
        end
    endtask

    //==========================================================================
    // 자극 + 체크
    //==========================================================================
    initial begin
        rst_n       = 1'b0;
        pipe_vld_in = 1'b0;
        pipe_cmd_in = CMD_RST;
        dec_cmd     = CMD_RST;

        //----------------------------------------------------------------------
        // (1) typedef 폭
        //----------------------------------------------------------------------
        $display("--- typedef ---");
        $display("addr_t=%0d data_t=%0d cmd_t=%0d op_e=%0d color_e=%0d",
                 $bits(addr_t), $bits(data_t), $bits(cmd_t), $bits(op_e), $bits(color_e));
                                                    // addr_t=8 data_t=16 cmd_t=16 op_e=2 color_e=32
        check($bits(cmd_t) == ID_W + $bits(op_e) + RSVD_W + LEN_W, "cmd_t width");

        //----------------------------------------------------------------------
        // (2) enum 메서드 : first / last / next / prev / num / name
        //     메서드는 "변수" 에 대해 호출한다 (op.first()).
        //----------------------------------------------------------------------
        $display("--- enum methods ---");
        op = op.first();
        for (int i = 0; i < op.num(); i++) begin
            $display("  %0d : %s = %b", i, op.name(), op);
            op = op.next();                         // 마지막 다음은 처음으로 돌아온다
        end
        //   0 : OP_READ = 00
        //   1 : OP_WRITE = 01
        //   2 : OP_NOP = 11
        check(op == OP_READ,         "next() wrap to first");
        check(op.num() == 3,         "num()");
        check(op.last() == OP_NOP,   "last()");
        op = OP_READ;
        check(op.prev() == OP_NOP,   "prev() wrap to last");
        op = OP_WRITE;
        check(op.next() == OP_NOP,   "next() skips 2'b10");     // 값이 아니라 목록 순서
        check(op.name() == "OP_WRITE", "name()");

        //----------------------------------------------------------------------
        // (3) 캐스팅과 함정
        //----------------------------------------------------------------------
        $display("--- enum cast ---");
        op = op_e'(1);
        $display("op_e'(1) : %b name='%s'", op, op.name());     // 01 name='OP_WRITE'
        check(op == OP_WRITE, "static cast 1");

        op = op_e'(2);                                          // 검사 없음 → 목록 밖 값
        $display("op_e'(2) : %b name='%s'", op, op.name());     // 10 name=''
        check(op.name() == "", "static cast out of range has empty name");

        op      = OP_WRITE;
        cast_ok = $cast(op, 2);                                 // 실행 시 검사 → 실패
        $display("$cast(op,2) = %0d, op=%s", cast_ok, op.name());   // 0, op=OP_WRITE (안 바뀜)
        check(cast_ok == 0 && op == OP_WRITE, "$cast fail keeps old value");

        cast_ok = $cast(op, 3);
        $display("$cast(op,3) = %0d, op=%s", cast_ok, op.name());   // 1, op=OP_NOP
        check(cast_ok == 1 && op == OP_NOP, "$cast success");

        color = BLUE;
        $display("color=%s int=%0d", color.name(), int'(color));    // color=BLUE int=2
        check(int'(color) == 2, "default enum value");

        //----------------------------------------------------------------------
        // (4) one-hot enum
        //----------------------------------------------------------------------
        $display("--- one-hot enum ---");
        st = st.first();
        for (int i = 0; i < st.num(); i++) begin
            $display("  %s = %b", st.name(), st);
            check($countones(st) == 1, "one-hot has exactly one 1");
            st = st.next();
        end
        //   ST_IDLE = 001
        //   ST_BUSY = 010
        //   ST_DONE = 100

        //----------------------------------------------------------------------
        // (5) packed struct
        //----------------------------------------------------------------------
        $display("--- packed struct ---");
        cmd = cmd_t'(16'h3405);                 // 벡터 → struct : 비트 그대로 나눠 담긴다
        $display("raw=%h id=%h op=%s rsvd=%b len=%h",
                 cmd, cmd.id, cmd.op.name(), cmd.rsvd, cmd.len);
                                                // raw=3405 id=3 op=OP_WRITE rsvd=00 len=05
        check(cmd.id == 4'h3 && cmd.op == OP_WRITE && cmd.len == 8'h05, "struct from vector");

        cmd = '{id: 4'hA, op: OP_READ, rsvd: '0, len: 8'h10};     // named 패턴
        $display("pattern -> %h", cmd);                            // a010
        check(cmd == 16'hA010, "struct pattern");

        cmd.op = OP_NOP;                        // 필드 하나만 수정 → [11:10] = 11
        $display("op=NOP  -> %h", cmd);         // ac10
        check(cmd == 16'hAC10, "field write");

        cmd = '0;                               // packed struct 전체 0 : '0 가 가장 간단
        check(cmd == 16'h0000, "clear struct");
        $display("CMD_RST = %h", CMD_RST);      // 0c00
        check(CMD_RST == 16'h0C00, "CMD_RST value");

        //----------------------------------------------------------------------
        // (6) unpacked struct (TB 레코드)
        //----------------------------------------------------------------------
        $display("--- unpacked struct ---");
        rec = '{name: "len", value: 5};
        $display("rec = %p", rec);              // '{name:"len", value:5}  (형식은 툴마다 조금 다름)
        rec.value++;
        check(rec.value == 6, "unpacked struct field");

        //----------------------------------------------------------------------
        // (7) packed union : raw 로 쓰고 필드로 읽기
        //----------------------------------------------------------------------
        $display("--- packed union ---");
        cu.raw = 16'h3405;
        $display("raw=%h -> len=%h op=%s", cu.raw, cu.cmd.len, cu.cmd.op.name());
                                                // raw=3405 -> len=05 op=OP_WRITE
        check(cu.cmd.len == 8'h05, "union read field");
        cu.cmd.id = 4'hF;                       // 필드로 쓰고 raw 로 읽기
        $display("id=F -> raw=%h", cu.raw);     // f405
        check(cu.raw == 16'hF405, "union write field");

        //----------------------------------------------------------------------
        // (8) package 함수
        //----------------------------------------------------------------------
        check(is_access(OP_READ) && is_access(OP_WRITE) && !is_access(OP_NOP), "is_access");

        //----------------------------------------------------------------------
        // (9) cmd_decoder (조합) : 입력 바꾸고 #1 뒤 같은 프로세스에서 확인
        //----------------------------------------------------------------------
        $display("--- cmd_decoder ---");
        dec_cmd = '{id: 4'h1, op: OP_READ, rsvd: '0, len: 8'h20};
        #1;
        $display("READ  : rd=%b wr=%b err=%b len=%h", dec_rd, dec_wr, dec_err, dec_len);
                                                // rd=1 wr=0 err=0 len=20
        check(dec_rd && !dec_wr && !dec_err && dec_len == 8'h20, "dec READ");

        dec_cmd.op = OP_WRITE;
        #1;
        $display("WRITE : rd=%b wr=%b err=%b", dec_rd, dec_wr, dec_err);    // rd=0 wr=1 err=0
        check(!dec_rd && dec_wr && !dec_err, "dec WRITE");

        dec_cmd.op = OP_NOP;
        #1;
        $display("NOP   : rd=%b wr=%b err=%b", dec_rd, dec_wr, dec_err);    // rd=0 wr=0 err=0
        check(!dec_rd && !dec_wr && !dec_err, "dec NOP");

        dec_cmd = cmd_t'(16'h0800);             // [11:10] = 2'b10 : 정의 안 된 opcode
        #1;
        $display("2'b10 : rd=%b wr=%b err=%b", dec_rd, dec_wr, dec_err);    // rd=0 wr=0 err=1
        check(!dec_rd && !dec_wr && dec_err, "dec illegal op");

        //----------------------------------------------------------------------
        // (10) cmd_pipe (순차) : negedge 에서 구동, 다음 negedge 에서 확인
        //----------------------------------------------------------------------
        $display("--- cmd_pipe ---");
        repeat (2) @(posedge clk);
        @(negedge clk);
        check(pipe_vld_out == 1'b0 && pipe_cmd_out == CMD_RST, "pipe reset value");
        $display("reset  : vld=%b cmd=%h", pipe_vld_out, pipe_cmd_out);     // vld=0 cmd=0c00
        rst_n       = 1'b1;
        pipe_cmd_in = cmd_t'(16'h3405);
        pipe_vld_in = 1'b1;

        @(negedge clk);
        $display("load   : vld=%b cmd=%h", pipe_vld_out, pipe_cmd_out);     // vld=1 cmd=3405
        check(pipe_vld_out == 1'b1 && pipe_cmd_out == 16'h3405, "pipe load");
        pipe_cmd_in = cmd_t'(16'hFFFF);
        pipe_vld_in = 1'b0;                     // valid=0 → 값 유지되어야 함

        @(negedge clk);
        $display("hold   : vld=%b cmd=%h", pipe_vld_out, pipe_cmd_out);     // vld=0 cmd=3405
        check(pipe_vld_out == 1'b0 && pipe_cmd_out == 16'h3405, "pipe hold");

        //----------------------------------------------------------------------
        // 결과
        //----------------------------------------------------------------------
        if (err_cnt == 0) $display("[ex2_1] PASS  checks=%0d", chk_cnt);
        else              $display("[ex2_1] FAIL  errors=%0d checks=%0d", err_cnt, chk_cnt);
        $finish;
    end

    initial begin
        #10us;
        $display("[ex2_1] TIMEOUT");
        $finish;
    end

endmodule
