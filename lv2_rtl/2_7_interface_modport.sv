//==============================================================================
// 파일 : 2_7_interface_modport.sv
// 주제 : [Lv.2 / 2-7] interface 와 modport
// 실행 : xrun -sv 2_7_interface_modport.sv -top ex2_7
//------------------------------------------------------------------------------
// 핵심 요약
//   - interface : 여러 신호를 "버스 하나" 로 묶은 것. 포트 목록이 짧아지고 연결 실수가 준다.
//   - modport   : 같은 버스를 누가 어느 방향으로 쓰는지 정한다 (master / slave / monitor).
//   - 모듈 포트에 simple_bus_if.master bus 처럼 "인터페이스.modport" 로 선언한다.
//   - interface 도 parameter 를 가질 수 있다 (#(.DW(16))).
//   - interface 안에 function/task 를 둘 수 있다 (RTL 은 function, TB 는 task 위주).
//   - 합성하면 interface 는 사라지고 개별 신호로 펼쳐진다 (flatten).
//   - clocking block 은 Lv.3 (검증) 에서 다룬다.
//==============================================================================
`timescale 1ns/1ps


//------------------------------------------------------------------------------
// 1. interface 선언
//
//   interface 이름 #(파라미터) (포트);   ← 포트에는 보통 클럭/리셋만 둔다
//       신호 선언                         ← 버스를 이루는 신호들
//       modport ...                       ← 방향 정의
//       function / task                   ← 버스 관련 동작
//   endinterface
//
//   왜 쓰나 : 포트가 20개인 버스를 모듈 5개에 연결한다고 하면
//     - 인터페이스 없이 : 20 x 5 = 100 줄 연결, 신호 하나 추가 시 5 곳 수정
//     - 인터페이스 사용 : 모듈마다 한 줄, 신호 추가는 interface 한 곳만 수정
//
//   valid/ready 규칙 (이 파일의 버스)
//     - 전송(fire)은 상승 에지에서 valid && ready 일 때 일어난다.
//     - master 는 valid 를 올리면 fire 될 때까지 valid, data 를 유지한다.
//     - (자세한 핸드셰이크 규칙은 2-8 에서)
//------------------------------------------------------------------------------
interface simple_bus_if #(
    parameter int DW = 8
) (
    input logic iCLK,
    input logic iRST_N
);
    logic          valid;
    logic          ready;
    logic [DW-1:0] data;

    //--------------------------------------------------------------------------
    // 2. modport : 방향은 "그 modport 를 쓰는 모듈 입장" 에서 적는다
    //
    //   master  : valid, data 를 내보내고 ready 를 받는다
    //   slave   : valid, data 를 받고 ready 를 내보낸다
    //   monitor : 전부 입력 (관찰만) → TB 의 모니터, 커버리지 수집용
    //
    //   modport 로 선언한 방향과 다르게 쓰면 컴파일 에러
    //   → 예 : slave 모듈이 bus.valid <= 1 하면 "input 에 쓰기" 에러.
    //   import fire : 이 modport 를 쓰는 모듈이 fire() 함수를 부를 수 있게 한다.
    //--------------------------------------------------------------------------
    modport master  (input  iCLK, iRST_N, ready,
                     output valid, data,
                     import fire);

    modport slave   (input  iCLK, iRST_N, valid, data,
                     output ready,
                     import fire);

    modport monitor (input  iCLK, iRST_N, valid, ready, data,
                     import fire, wait_fire);

    //--------------------------------------------------------------------------
    // 3. interface 안의 function / task
    //
    //   fire()      : 순수 조합 판단. RTL 에서도 써도 합성된다.
    //   wait_fire() : @(posedge) 를 기다리는 task → TB 전용 (합성 불가).
    //                 posedge 시점에 읽는 valid/ready/data 는 에지 "직전" 값
    //                 (FF 는 NBA 에서 갱신되므로) → 경쟁 없이 전송된 값을 얻는다.
    //
    //   주의 : interface 안에 신호를 "구동" 하는 task(예 : send)를 넣는 것도 흔하지만,
    //          같은 인스턴스의 신호를 RTL 의 always_ff 가 이미 구동하고 있으면
    //          "always_ff 변수를 다른 프로세스가 씀" 에러가 될 수 있다.
    //          이 파일에서는 interface 에는 읽기 전용만 두고,
    //          구동 task 는 TB 모듈에 둔다. (Lv.3 에서 virtual interface + 드라이버로 정리)
    //--------------------------------------------------------------------------
    function automatic logic fire();
        return valid && ready;
    endfunction

    task automatic wait_fire(output logic [DW-1:0] d);
        @(posedge iCLK);
        while (!(valid === 1'b1 && ready === 1'b1)) @(posedge iCLK);
        d = data;
    endtask

endinterface


//------------------------------------------------------------------------------
// 4. producer (master) : 1, 2, ..., NUM 을 차례로 보낸다
//
//   - 포트에 simple_bus_if.master bus → 클럭/리셋도 bus.iCLK, bus.iRST_N 로 받는다.
//   - DW 는 연결되는 interface 의 DW 와 같게 줘야 한다 (다르면 폭 불일치 경고/에러).
//
//   다음 데이터를 올리는 조건 : !valid || ready
//     - 버스가 비어 있거나 (valid=0)
//     - 이번 에지에서 현재 데이터가 전송된다 (valid=1 && ready=1)
//     → back-to-back 전송 가능, ready=0 이면 valid/data 유지
//
//   사이클 예 (NUM=3, ready 가 한 번 0)
//     cycle   : 0   1   2   3   4   5
//     valid   : 0   1   1   1   1   0
//     data    : -   1   2   2   3   -
//     ready   : 1   1   0   1   1   1
//     fire    :     O   .   O   O
//------------------------------------------------------------------------------
module bus_producer #(
    parameter int DW  = 8,
    parameter int NUM = 8
) (
    simple_bus_if.master bus,
    input  logic         iEN,
    output logic         oDONE
);
    localparam int CW = $clog2(NUM + 1);        // 0..NUM 을 셀 폭

    logic [CW-1:0] issue_cnt;                   // 버스에 올린 개수

    always_ff @(posedge bus.iCLK or negedge bus.iRST_N) begin
        if (!bus.iRST_N) begin
            bus.valid <= 1'b0;
            bus.data  <= '0;
            issue_cnt <= '0;
        end else if (!bus.valid || bus.ready) begin
            if (iEN && (issue_cnt < CW'(NUM))) begin
                bus.valid <= 1'b1;
                bus.data  <= DW'(issue_cnt) + 1'b1;   // 1, 2, 3, ...
                issue_cnt <= issue_cnt + 1'b1;
            end else begin
                bus.valid <= 1'b0;
            end
        end
    end

    assign oDONE = (issue_cnt == CW'(NUM)) && !bus.valid;
endmodule


//------------------------------------------------------------------------------
// 5. consumer (slave) : 받은 값의 합, 개수, 마지막 값을 기록
//
//   - iSTALL=1 이면 다음 사이클 ready=0 (ready 를 FF 로 내므로 1 사이클 늦게 반영)
//   - bus.fire() : modport 에서 import 한 interface 함수 호출
//   - SW : 합 폭. DW 보다 커야 overflow 없이 누적 가능 (SW'(...) 로 확장해서 더함)
//------------------------------------------------------------------------------
module bus_consumer #(
    parameter int DW = 8,
    parameter int SW = 16,
    parameter int CW = 8
) (
    simple_bus_if.slave    bus,
    input  logic           iSTALL,
    output logic [SW-1:0]  oSUM,
    output logic [CW-1:0]  oCNT,
    output logic [DW-1:0]  oLAST
);
    always_ff @(posedge bus.iCLK or negedge bus.iRST_N) begin
        if (!bus.iRST_N) begin
            bus.ready <= 1'b0;
            oSUM      <= '0;
            oCNT      <= '0;
            oLAST     <= '0;
        end else begin
            bus.ready <= !iSTALL;
            if (bus.fire()) begin
                oSUM  <= oSUM + SW'(bus.data);
                oCNT  <= oCNT + 1'b1;
                oLAST <= bus.data;
            end
        end
    end
endmodule


//------------------------------------------------------------------------------
// 6. monitor (TB 전용, 합성 안 함) : monitor modport 로 관찰만 한다
//------------------------------------------------------------------------------
module bus_monitor (
    simple_bus_if.monitor bus
);
    int fire_cnt = 0;

    always @(posedge bus.iCLK) begin
        if (bus.iRST_N === 1'b1 && bus.fire() === 1'b1) begin
            fire_cnt++;
        end
    end
endmodule


//------------------------------------------------------------------------------
// 7. 합성 관점 메모
//
//   - interface 는 합성 후 사라진다. bus.valid → bus_valid 같은 개별 net 으로 펼쳐진다.
//   - modport 방향은 합성 툴이 포트 방향을 정하는 근거가 된다.
//   - 칩/FPGA "최상위" 포트에 interface 를 쓰지 않는다.
//       → 핀 배치(XDC), 게이트 넷리스트 시뮬, 다른 언어(VHDL) 래퍼와 연결이 불편하다.
//       → 최상위는 평범한 포트로 두고, 그 아래 내부 블록끼리만 interface 로 연결.
//   - interface 안 function 은 합성 가능, @ 나 # 가 있는 task 는 TB 전용.
//   - generic interface 포트 (interface bus 처럼 타입 없이) 도 있지만
//     툴마다 지원이 달라 RTL 에서는 이름 있는 interface 를 쓴다.
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// TB
//   A 버스 (DW=8)  : RTL producer ──u_bus_a──▶ RTL consumer  (+ monitor)
//   B 버스 (DW=16) : TB task       ──u_bus_b──▶ RTL consumer
//   두 consumer 모두 무작위 stall(back-pressure) 을 받는다.
//------------------------------------------------------------------------------
module ex2_7;

    //==========================================================================
    // 파라미터·신호 선언
    //==========================================================================
    localparam int DW_A  = 8;
    localparam int NUM_A = 8;
    localparam int SW_A  = 16;
    localparam int DW_B  = 16;
    localparam int SW_B  = 20;
    localparam int CW    = 8;

    logic            clk = 1'b0;
    logic            rst_n;

    logic            prod_en;
    logic            prod_done;
    logic            stall_a = 1'b0;
    logic            stall_b = 1'b0;

    logic [SW_A-1:0] sum_a;
    logic [CW-1:0]   cnt_a;
    logic [DW_A-1:0] last_a;
    logic [DW_A-1:0] first_a;

    logic [SW_B-1:0] sum_b;
    logic [CW-1:0]   cnt_b;
    logic [DW_B-1:0] last_b;

    int              err_cnt = 0;
    int              chk_cnt = 0;

    //==========================================================================
    // interface 인스턴스 : 클럭/리셋만 포트로 연결
    //==========================================================================
    simple_bus_if #(.DW(DW_A)) u_bus_a (
    /*  input   */  .iCLK   (clk  ),
    /*  input   */  .iRST_N (rst_n)
    );
    simple_bus_if #(.DW(DW_B)) u_bus_b (
    /*  input   */  .iCLK   (clk  ),
    /*  input   */  .iRST_N (rst_n)
    );

    //==========================================================================
    // DUT 인스턴스 : interface 인스턴스를 포트에 그대로 연결
    //==========================================================================
    bus_producer #(
        .DW  (DW_A ),
        .NUM (NUM_A)
    ) dut_prod (
    /*  intf    */  .bus   (u_bus_a  ),
    /*  input   */  .iEN   (prod_en  ),
    /*  output  */  .oDONE (prod_done)
    );

    bus_consumer #(
        .DW (DW_A),
        .SW (SW_A),
        .CW (CW  )
    ) dut_cons_a (
    /*  intf    */  .bus    (u_bus_a),
    /*  input   */  .iSTALL (stall_a),
    /*  output  */  .oSUM   (sum_a  ),
    /*  output  */  .oCNT   (cnt_a  ),
    /*  output  */  .oLAST  (last_a )
    );

    bus_monitor u_mon_a (
    /*  intf    */  .bus (u_bus_a)
    );

    bus_consumer #(
        .DW (DW_B),
        .SW (SW_B),
        .CW (CW  )
    ) dut_cons_b (
    /*  intf    */  .bus    (u_bus_b),
    /*  input   */  .iSTALL (stall_b),
    /*  output  */  .oSUM   (sum_b  ),
    /*  output  */  .oCNT   (cnt_b  ),
    /*  output  */  .oLAST  (last_b )
    );

    //==========================================================================
    // 클럭
    //==========================================================================
    always #5 clk = ~clk;

    //==========================================================================
    // back-pressure : negedge 에서 무작위 stall (입력 구동만, 검사는 안 함)
    //==========================================================================
    always @(negedge clk) begin
        stall_a = 1'($urandom_range(1, 0));
        stall_b = 1'($urandom_range(1, 0));
    end

    //==========================================================================
    // B 버스 master 역할 task (TB 측 드라이버)
    //   호출 시점 : negedge.  valid/data 를 올리고 fire 된 posedge 를 기다린 뒤
    //               다음 negedge 에서 valid 를 내린다.
    //   posedge 에서 읽는 ready 는 consumer FF 의 에지 직전 값 → 경쟁 없음
    //==========================================================================
    task automatic bfm_send(input logic [DW_B-1:0] d);
        u_bus_b.valid = 1'b1;
        u_bus_b.data  = d;
        @(posedge clk);
        while (u_bus_b.ready !== 1'b1) @(posedge clk);
        @(negedge clk);
        u_bus_b.valid = 1'b0;
    endtask

    task automatic check(input string tag, input logic [31:0] got, input logic [31:0] exp);
        chk_cnt++;
        if (got !== exp) begin
            err_cnt++;
            $display("%t ERROR %s got=%0h exp=%0h", $time, tag, got, exp);
        end
    endtask

    //==========================================================================
    // A 버스 첫 전송 값을 interface task 로 잡는다 (monitor 용 task 사용 예)
    //==========================================================================
    initial begin
        u_bus_a.wait_fire(first_a);
        $display("%t A 버스 첫 전송 data=%0d", $time, first_a);   // data=1
    end

    //==========================================================================
    // 자극 + 검사
    //==========================================================================
    initial begin
        rst_n         = 1'b0;
        prod_en       = 1'b0;
        u_bus_b.valid = 1'b0;
        u_bus_b.data  = '0;
        repeat (3) @(posedge clk);
        @(negedge clk) rst_n = 1'b1;

        //----------------------------------------------------------------------
        // A 버스 : producer 가 1..8 을 보냄. stall 이 무작위라도 결과는 같아야 한다
        //   합 = 1+2+...+8 = 36, 개수 = 8, 마지막 = 8
        //----------------------------------------------------------------------
        @(negedge clk) prod_en = 1'b1;
        wait (prod_done === 1'b1);
        @(negedge clk);
        $display("A : sum=%0d cnt=%0d last=%0d mon=%0d", sum_a, cnt_a, last_a, u_mon_a.fire_cnt);
                                                    // A : sum=36 cnt=8 last=8 mon=8
        check("A sum",  sum_a,  36);
        check("A cnt",  cnt_a,  NUM_A);
        check("A last", last_a, NUM_A);
        check("A mon",  u_mon_a.fire_cnt, NUM_A);
        check("A first", first_a, 1);

        //----------------------------------------------------------------------
        // B 버스 : TB task 가 16비트 값 4개 전송
        //   1000 + 2000 + F000 + 0001 = 12001 (h) → 17비트 필요, SW_B=20 이라 안전
        //----------------------------------------------------------------------
        bfm_send(16'h1000);
        bfm_send(16'h2000);
        bfm_send(16'hF000);
        bfm_send(16'h0001);
        $display("B : sum=%h cnt=%0d last=%h", sum_b, cnt_b, last_b);
                                                    // B : sum=12001 cnt=4 last=0001
        check("B sum",  sum_b,  20'h12001);
        check("B cnt",  cnt_b,  4);
        check("B last", last_b, 16'h0001);

        //----------------------------------------------------------------------
        // 결과
        //----------------------------------------------------------------------
        if (err_cnt == 0) $display("[ex2_7] PASS  checks=%0d", chk_cnt);   // checks=8
        else              $display("[ex2_7] FAIL  errors=%0d checks=%0d", err_cnt, chk_cnt);
        $finish;
    end

    initial begin
        $dumpfile("ex2_7.vcd");
        $dumpvars(0, ex2_7);
    end

    initial begin
        #100us;
        $display("[ex2_7] TIMEOUT");
        $finish;
    end

endmodule
