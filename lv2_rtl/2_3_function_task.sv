//==============================================================================
// 파일 : 2_3_function_task.sv
// 주제 : [Lv.2 / 2-3] function 과 task — 합성 관점에서
// 실행 : xrun -sv 2_3_function_task.sv -top ex2_3
//------------------------------------------------------------------------------
// 핵심 요약
//   - function : 시간이 흐르지 않는다 (#, @, wait 금지). 값을 하나 돌려준다(또는 void).
//                RTL 에서는 "조합 회로 조각" 이다. 호출할 때마다 회로가 복사된다.
//   - task     : 시간이 흐를 수 있다 (@(negedge clk), #10). 리턴 값 없음, output 인자로 돌려준다.
//                타이밍이 있는 task 는 합성되지 않는다 → TB 자극 구동용.
//   - automatic : 호출마다 지역 변수를 새로 만든다 (재귀, fork 동시 호출에 필수).
//                 static(모듈 안 기본값) : 지역 변수를 모든 호출이 공유한다.
//                 → package / class / TB 의 function·task 는 automatic 을 기본으로 쓴다.
//   - constant function : 상수 인자로 부르면 컴파일 시간에 계산 → parameter 계산에 쓸 수 있다.
//==============================================================================
`timescale 1ns/1ps


//------------------------------------------------------------------------------
// 1. package 함수 — constant function 과 default 인자
//
//    clog2_f 는 $clog2 를 직접 구현한 것. Verilog-2001 시절에는 $clog2 가 없어서
//    이런 함수를 만들어 parameter 계산에 썼다. 지금도 "상수 함수" 의 좋은 예시다.
//
//    constant function 조건 (요약)
//      - 인자가 모두 상수(parameter, 리터럴)일 것
//      - 함수 밖의 변수를 읽거나 쓰지 않을 것, 시스템 태스크($display 등) 없음
//      → 그러면 parameter / localparam 초기값에서 호출할 수 있다.
//------------------------------------------------------------------------------
package util_pkg;

    function automatic int clog2_f(input int n);
        int r;                          // 선언과 대입을 나눈다 (아래 4 절 "static 초기화 함정")
        r = 0;
        while ((1 << r) < n) r++;
        return r;                       // n=1 → 0, n=8 → 3, n=9 → 4 ($clog2 와 같다)
    endfunction

    // default 인자 : 호출 시 생략하면 이 값이 쓰인다
    function automatic int max_f(input int a, input int b = 1);
        return (a > b) ? a : b;
    endfunction

endpackage


//------------------------------------------------------------------------------
// 2. always_comb 안에서 function 쓰기 — 비트 유틸리티 묶음
//
//    function 을 모듈 "안" 에 두면 모듈 파라미터(WIDTH)를 그대로 쓸 수 있다.
//    (package 함수는 파라미터를 모르므로 폭이 고정된다. 폭을 바꾸고 싶으면 모듈 안에 둔다)
//
//    합성 결과
//      - parity_f   : WIDTH 입력 XOR 트리
//      - popcnt_f   : 루프가 펼쳐져 WIDTH 개의 덧셈 "체인" 이 된다
//                     (합성 툴이 보통 덧셈 트리로 재구성하지만, 코드 모양 그대로면 직렬 경로)
//      - bin2gray_f : XOR WIDTH-1 개
//      - gray2bin_f : XOR 체인 (MSB → LSB 로 길어지는 경로, WIDTH 가 크면 타이밍 주의)
//      - oh2idx_f   : 출력 비트마다 OR 게이트 (one-hot 이 보장될 때 가장 작은 구조)
//      function 하나를 두 번 호출하면 회로도 두 벌 만들어진다.
//------------------------------------------------------------------------------
module bit_utils #(
    parameter int WIDTH = 8,
    parameter int BW    = util_pkg::max_f(util_pkg::clog2_f(WIDTH)),   // one-hot 인덱스 폭 (최소 1)
    parameter int CW    = util_pkg::clog2_f(WIDTH + 1)                 // 0..WIDTH 를 셀 폭
) (
    input  logic [WIDTH-1:0] iDATA,
    input  logic [WIDTH-1:0] iGRAY,
    input  logic [WIDTH-1:0] iOH,
    output logic             oPARITY,       // even parity : 1 의 개수가 홀수면 1
    output logic [CW-1:0]    oPOPCNT,       // 1 의 개수
    output logic [WIDTH-1:0] oGRAY,         // iDATA → gray
    output logic [WIDTH-1:0] oBIN,          // iGRAY → binary
    output logic [BW-1:0]    oOH_IDX,       // iOH 의 1 위치
    output logic             oOH_ERR        // iOH 가 one-hot 이 아님 (0개 또는 2개 이상)
);
    //--------------------------------------------------------------------------
    // 2-1. 값 하나를 돌려주는 function
    //      리턴 타입을 명시한다. return 문 또는 "함수 이름 = 값" 으로 돌려준다 (return 권장).
    //--------------------------------------------------------------------------
    function automatic logic parity_f(input logic [WIDTH-1:0] d);
        logic p;
        p = 1'b0;
        for (int i = 0; i < WIDTH; i++)
            p = p ^ d[i];               // 결과는 ^d (축약 연산자)와 같다
        return p;
    endfunction

    function automatic logic [CW-1:0] popcnt_f(input logic [WIDTH-1:0] d);
        logic [CW-1:0] c;
        c = '0;
        for (int i = 0; i < WIDTH; i++)
            c = c + CW'(d[i]);          // 1비트를 CW 비트로 늘려서 더한다 (폭 명시)
        return c;
    endfunction

    function automatic logic [WIDTH-1:0] bin2gray_f(input logic [WIDTH-1:0] b);
        return b ^ (b >> 1);            // 인접한 값끼리 한 비트만 다르다 → CDC 카운터에 쓰인다
    endfunction

    function automatic logic [WIDTH-1:0] gray2bin_f(input logic [WIDTH-1:0] g);
        logic [WIDTH-1:0] b;
        b[WIDTH-1] = g[WIDTH-1];
        for (int i = WIDTH - 2; i >= 0; i--)
            b[i] = b[i+1] ^ g[i];       // 위 비트 결과를 이어 받는다 → 직렬 XOR 체인
        return b;
    endfunction

    //--------------------------------------------------------------------------
    // 2-2. void function + output 인자 : 결과가 두 개 이상일 때
    //      (packed struct 를 리턴하는 방법도 있다 — 2-1 참고)
    //--------------------------------------------------------------------------
    function automatic void oh2idx_f(input  logic [WIDTH-1:0] oh,
                                     output logic [BW-1:0]    idx,
                                     output logic             err);
        idx = '0;
        for (int i = 0; i < WIDTH; i++)
            if (oh[i]) idx = idx | BW'(i);  // 1 인 비트의 번호를 OR → one-hot 이면 정확한 번호
        err = (popcnt_f(oh) != CW'(1));     // function 안에서 다른 function 호출 가능
    endfunction

    //--------------------------------------------------------------------------
    // 2-3. 사용 : always_comb 안에서 호출
    //      function 은 인자만 읽고 밖의 신호를 직접 읽지 않게 만든다.
    //      (밖의 신호를 읽으면 always_comb 감도 목록과 어긋나 시뮬/합성 불일치 위험)
    //--------------------------------------------------------------------------
    always_comb begin
        oPARITY = parity_f(iDATA);
        oPOPCNT = popcnt_f(iDATA);
        oGRAY   = bin2gray_f(iDATA);
        oBIN    = gray2bin_f(iGRAY);
        oh2idx_f(iOH, oOH_IDX, oOH_ERR);    // void function 은 문장으로 호출
    end
endmodule


//------------------------------------------------------------------------------
// 3. TB 의 task 가 구동할 간단한 레지스터 뱅크
//    쓰기 : 동기 (iWE=1 → posedge 에 regs[iADDR] <= iWDATA)
//    읽기 : 조합 (oRDATA = regs[iADDR])
//------------------------------------------------------------------------------
module reg_bank #(
    parameter int NREG = 4,
    parameter int DW   = 8,
    parameter int AW   = util_pkg::max_f(util_pkg::clog2_f(NREG))     // NREG=1 이어도 1비트
) (
    input  logic          iCLK,
    input  logic          iRST_N,
    input  logic          iWE,
    input  logic [AW-1:0] iADDR,
    input  logic [DW-1:0] iWDATA,
    output logic [DW-1:0] oRDATA
);
    logic [DW-1:0] regs [NREG];

    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) begin
            for (int i = 0; i < NREG; i++)
                regs[i] <= '0;
        end else if (iWE) begin
            regs[iADDR] <= iWDATA;
        end
    end

    always_comb begin
        oRDATA = regs[iADDR];
    end
endmodule


//------------------------------------------------------------------------------
// 4. 합성 관점 정리와 함정 (주석)
//
//   | 구분                          | function        | task (타이밍 없음) | task (타이밍 있음) |
//   |-------------------------------|-----------------|--------------------|--------------------|
//   | #, @, wait                    | 불가            | 없음               | 있음               |
//   | 리턴 값                       | 있음 / void     | 없음 (output 인자) | 없음 (output 인자) |
//   | 합성                          | 가능 (조합)     | 가능 (조합)        | 불가               |
//   | 주 용도                       | RTL 조합 계산   | 거의 안 씀         | TB 자극·BFM        |
//   → RTL 에서는 function 만 쓴다고 생각해도 된다.
//
//   (a) static 함수의 지역 변수는 호출 사이에 값이 남는다
//         function int f_static(input int x);     // 모듈 안 기본값 = static
//             int acc;                            // 모든 호출이 같은 acc 를 공유
//             acc = acc + x;  return acc;
//         endfunction
//         f_static(1) → 1,  f_static(2) → 3   (앞 호출의 값이 남아 있음)
//       RTL 의 always_comb 에서 이런 함수를 부르면 "기억" 이 생겨 시뮬/합성이 어긋난다.
//
//   (b) static 초기화 함정 : 선언과 동시에 초기값을 주면 "한 번만" 실행된다
//         function int bad_f(input int x);
//             int acc = 0;                        // static 이면 시뮬 시작 때 한 번만 0
//             ...
//       → 선언과 대입을 나눈다 :  int acc;  acc = 0;
//
//   (c) 재귀, fork 안 동시 호출 → automatic 이 아니면 인자·지역 변수가 덮어써진다.
//
//   (d) function 안에서 #, @ 를 쓰면 컴파일 에러. 타이밍이 필요하면 task.
//
//   (e) task 의 output 인자는 task 가 "끝날 때" 복사된다.
//       task 실행 중에 바깥 신호를 바꾸려면 output 인자가 아니라 모듈 신호를 직접 구동한다.
//       (아래 TB 의 bus_write 가 we, addr 를 직접 구동하는 이유)
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// TB
//------------------------------------------------------------------------------
module ex2_3;

    //==========================================================================
    // 파라미터
    //==========================================================================
    localparam int BU_W    = 8;
    localparam int BU_BW   = $clog2(BU_W);
    localparam int BU_CW   = $clog2(BU_W + 1);

    localparam int RB_NREG = 4;
    localparam int RB_DW   = 8;
    localparam int RB_AW   = util_pkg::clog2_f(RB_NREG);   // constant function → 2

    //==========================================================================
    // 신호 선언 (초기값은 모듈 레벨에서만)
    //==========================================================================
    logic               clk = 1'b0;
    logic               rst_n;

    logic [BU_W-1:0]    data, gray_in, oh;
    logic               parity;
    logic [BU_CW-1:0]   popcnt;
    logic [BU_W-1:0]    gray_out, bin_out;
    logic [BU_BW-1:0]   oh_idx;
    logic               oh_err;

    logic               we;
    logic [RB_AW-1:0]   addr;
    logic [RB_DW-1:0]   wdata, rdata;
    logic [RB_DW-1:0]   rd_val;

    int                 x, y;
    string              order;

    int                 err_cnt = 0;
    int                 chk_cnt = 0;

    //==========================================================================
    // DUT 인스턴스
    //==========================================================================
    bit_utils #(
        .WIDTH (BU_W)
    ) dut_bu (
    /*  input   */  .iDATA   (data    ),
    /*  input   */  .iGRAY   (gray_in ),
    /*  input   */  .iOH     (oh      ),
    /*  output  */  .oPARITY (parity  ),
    /*  output  */  .oPOPCNT (popcnt  ),
    /*  output  */  .oGRAY   (gray_out),
    /*  output  */  .oBIN    (bin_out ),
    /*  output  */  .oOH_IDX (oh_idx  ),
    /*  output  */  .oOH_ERR (oh_err  )
    );

    reg_bank #(
        .NREG (RB_NREG),
        .DW   (RB_DW  )
    ) dut_rb (
    /*  input   */  .iCLK   (clk  ),
    /*  input   */  .iRST_N (rst_n),
    /*  input   */  .iWE    (we   ),
    /*  input   */  .iADDR  (addr ),
    /*  input   */  .iWDATA (wdata),
    /*  output  */  .oRDATA (rdata)
    );

    //==========================================================================
    // 클럭
    //==========================================================================
    always #5 clk = ~clk;

    //==========================================================================
    // TB 용 function 예시
    //==========================================================================
    // static (모듈 안 기본값) vs automatic
    function int f_static(input int v);
        int acc;                        // 호출 사이에 값이 남는다
        acc = acc + v;
        return acc;
    endfunction

    function automatic int f_auto(input int v);
        int acc;                        // 호출마다 새로 생기고 0 으로 시작
        acc = acc + v;
        return acc;
    endfunction

    // 재귀 : automatic 필수
    function automatic int fact(input int n);
        if (n <= 1) return 1;
        return n * fact(n - 1);
    endfunction

    // default 인자
    function automatic int add3(input int a, input int b = 10, input int c = 100);
        return a + b + c;
    endfunction

    // ref 인자 : 복사하지 않고 호출한 쪽 변수를 직접 다룬다 (automatic 필수)
    function automatic void swap_f(ref int a, ref int b);
        int t;
        t = a;
        a = b;
        b = t;
    endfunction

    //==========================================================================
    // 체크 도우미
    //==========================================================================
    task automatic check(input logic cond, input string msg);
        chk_cnt++;
        if (cond !== 1'b1) begin
            err_cnt++;
            $display("%t ERROR %s", $time, msg);
        end
    endtask

    //==========================================================================
    // 버스 task (TB 전용 : @ 가 있으므로 합성 불가)
    //   - negedge 에서 구동 → posedge 에서 DUT 가 샘플 → 다음 negedge 에서 정리
    //   - 모듈 신호 we / addr / wdata 를 직접 구동한다 (output 인자 아님, 4-(e) 참고)
    //==========================================================================
    task automatic bus_write(input logic [RB_AW-1:0] a, input logic [RB_DW-1:0] d);
        @(negedge clk);
        we    = 1'b1;
        addr  = a;
        wdata = d;
        @(negedge clk);                 // 그 사이 posedge 에서 쓰기 완료
        we    = 1'b0;
        $display("  write [%0d] = %h", a, d);
    endtask

    // 읽은 값은 output 인자로 돌려준다 (task 가 끝날 때 복사)
    task automatic bus_read(input logic [RB_AW-1:0] a, output logic [RB_DW-1:0] d);
        @(negedge clk);
        addr = a;
        #1;                             // 조합 읽기가 안정될 시간
        d = rdata;
    endtask

    // return 으로 task 를 일찍 끝내기
    task automatic bus_read_check(input int a, input logic [RB_DW-1:0] exp_d);
        logic [RB_DW-1:0] got;
        if (a >= RB_NREG) begin
            $display("  skip  [%0d] : out of range", a);
            return;                     // 여기서 task 종료
        end
        bus_read(RB_AW'(a), got);       // task 안에서 다른 task 호출 가능
        chk_cnt++;
        if (got !== exp_d) begin
            err_cnt++;
            $display("%t ERROR read [%0d] = %h exp %h", $time, a, got, exp_d);
        end else begin
            $display("  read  [%0d] = %h OK", a, got);
        end
    endtask

    // fork 로 동시에 부를 task : automatic 이어야 인자가 섞이지 않는다
    task automatic delayed_tag(input string tag, input int dly);
        #(dly);
        order = {order, tag};
    endtask

    //==========================================================================
    // 자극
    //==========================================================================
    initial begin
        rst_n   = 1'b0;
        we      = 1'b0;
        addr    = '0;
        wdata   = '0;
        data    = '0;
        gray_in = '0;
        oh      = '0;

        //----------------------------------------------------------------------
        // (1) function 문법
        //----------------------------------------------------------------------
        $display("--- function ---");
        $display("clog2_f : %0d %0d %0d %0d", util_pkg::clog2_f(1), util_pkg::clog2_f(2),
                 util_pkg::clog2_f(8), util_pkg::clog2_f(9));         // 0 1 3 4
        check(RB_AW == $clog2(RB_NREG), "constant function in localparam");

        $display("max_f(0)=%0d max_f(5)=%0d max_f(5,7)=%0d",
                 util_pkg::max_f(0), util_pkg::max_f(5), util_pkg::max_f(5, 7));  // 1 5 7
        check(util_pkg::max_f(0) == 1, "default arg b=1");

        $display("add3(1)=%0d add3(1,2)=%0d add3(1,2,3)=%0d",
                 add3(1), add3(1, 2), add3(1, 2, 3));                 // 111 103 6
        check(add3(1) == 111 && add3(1, 2) == 103 && add3(1, 2, 3) == 6, "default args");

        x = f_static(1);
        y = f_static(2);
        $display("f_static : %0d %0d", x, y);                         // 1 3  (값이 남음)
        check(x == 1 && y == 3, "static function keeps local");

        x = f_auto(1);
        y = f_auto(2);
        $display("f_auto   : %0d %0d", x, y);                         // 1 2  (매번 새로)
        check(x == 1 && y == 2, "automatic function fresh local");

        $display("fact(5)=%0d", fact(5));                             // 120
        check(fact(5) == 120, "recursive automatic");

        x = 3;
        y = 9;
        swap_f(x, y);
        $display("swap : x=%0d y=%0d", x, y);                         // x=9 y=3
        check(x == 9 && y == 3, "ref args");

        void'(f_auto(5));               // 리턴 값을 버릴 때는 void' 로 의도를 밝힌다

        //----------------------------------------------------------------------
        // (2) bit_utils : 대표 값 하나
        //     0xB4 = 1011_0100 → 1 이 4 개 → parity 0, gray = B4 ^ 5A = EE
        //----------------------------------------------------------------------
        $display("--- bit_utils ---");
        data    = 8'hB4;
        gray_in = 8'hEE;
        #1;
        $display("data=%h parity=%b popcnt=%0d gray=%h | gray_in=%h bin=%h",
                 data, parity, popcnt, gray_out, gray_in, bin_out);
                                        // data=b4 parity=0 popcnt=4 gray=ee | gray_in=ee bin=b4

        // 전수 검사 : 256 개 값 전부 (기대값은 다른 방법 — 축약 연산자, $countones — 로 계산)
        for (int v = 0; v < 2**BU_W; v++) begin
            data    = BU_W'(v);
            gray_in = BU_W'(v) ^ (BU_W'(v) >> 1);       // v 의 gray 를 넣으면 v 가 나와야 함
            #1;
            check(parity   == ^data,                      "parity");
            check(popcnt   == BU_CW'($countones(data)),   "popcount");
            check(gray_out == gray_in,                    "bin2gray");
            check(bin_out  == BU_W'(v),                   "gray2bin");
        end

        // one-hot → index
        for (int k = 0; k < BU_W; k++) begin
            oh = BU_W'(1) << k;
            #1;
            check(oh_idx == BU_BW'(k) && !oh_err, "oh2idx valid");
        end
        oh = '0;
        #1;
        $display("oh=%b idx=%0d err=%b", oh, oh_idx, oh_err);   // oh=00000000 idx=0 err=1
        check(oh_err, "oh2idx zero");
        oh = 8'b0001_0100;
        #1;
        $display("oh=%b idx=%0d err=%b", oh, oh_idx, oh_err);   // oh=00010100 idx=6 err=1 (4|2 = 쓰레기 값)
        check(oh_err && oh_idx == BU_BW'(6), "oh2idx multi-hot");

        //----------------------------------------------------------------------
        // (3) 버스 task 로 reg_bank 구동
        //----------------------------------------------------------------------
        $display("--- bus task ---");
        repeat (2) @(posedge clk);
        @(negedge clk) rst_n = 1'b1;

        bus_read_check(0, 8'h00);       // 리셋 값
        bus_write(0, 8'h11);
        bus_write(1, 8'h22);
        bus_write(2, 8'h33);
        bus_write(3, 8'hA5);
        bus_read_check(0, 8'h11);
        bus_read_check(1, 8'h22);
        bus_read_check(2, 8'h33);
        bus_read_check(3, 8'hA5);
        bus_read_check(5, 8'h00);       // skip (return 동작)
        bus_write(2, 8'h3C);            // 덮어쓰기
        bus_read(2, rd_val);            // output 인자로 받기
        $display("  bus_read(2) -> %h", rd_val);    // 3c
        check(rd_val == 8'h3C, "overwrite");
        //   write [0] = 11
        //   write [1] = 22
        //   write [2] = 33
        //   write [3] = a5
        //   read  [0] = 11 OK ... read [3] = a5 OK
        //   skip  [5] : out of range

        //----------------------------------------------------------------------
        // (4) automatic task 의 동시 호출 (fork ... join)
        //     세 호출이 동시에 시작 → 지연이 짧은 순서대로 끝난다 : B(10) C(15) A(20)
        //     static task 였다면 인자 tag/dly 를 세 호출이 공유한다.
        //     #(dly) 는 각 호출이 멈출 때 이미 계산되어 지연(20/10/15)은 맞지만,
        //     깨어난 뒤 읽는 tag 는 마지막 호출이 덮어쓴 "C" → "CCC" 같은 엉뚱한 결과
        //----------------------------------------------------------------------
        $display("--- fork + automatic task ---");
        order = "";
        fork
            delayed_tag("A", 20);
            delayed_tag("B", 10);
            delayed_tag("C", 15);
        join
        $display("order=%s", order);    // order=BCA
        check(order == "BCA", "automatic task in fork");

        //----------------------------------------------------------------------
        // 결과
        //----------------------------------------------------------------------
        if (err_cnt == 0) $display("[ex2_3] PASS  checks=%0d", chk_cnt);
        else              $display("[ex2_3] FAIL  errors=%0d checks=%0d", err_cnt, chk_cnt);
        $finish;
    end

    initial begin
        #100us;
        $display("[ex2_3] TIMEOUT");
        $finish;
    end

endmodule
