//==============================================================================
// 파일 : 4_6_virtual_interface.sv
// 주제 : [Lv.4 / 4-6] virtual interface — 클래스에서 DUT 신호를 만지는 방법
// 실행 : xrun -sv 4_6_virtual_interface.sv -top ex4_6
//        (xsim) xvlog -sv 4_6_virtual_interface.sv && xelab ex4_6 -s ex4_6 && xsim ex4_6 -R
//------------------------------------------------------------------------------
// 핵심 요약
//   - interface 인스턴스는 elaboration 때 만들어지는 "정적 계층" 이고,
//     class 객체는 실행 중 new() 로 생기는 "동적 객체" 다. class 에는 포트가 없다.
//     → class 는 interface 를 가리키는 핸들, 즉 virtual interface 를 멤버로 갖는다.
//   - vif 는 생성자로 넘겨 받는다 (나중에 UVM 에서는 uvm_config_db 로 넘긴다).
//   - 같은 driver 클래스를 vif 만 바꿔 여러 interface 인스턴스에 붙일 수 있다 (재사용).
//   - 구동/샘플은 vif.cb (clocking block) 로 한다 → TB/DUT 경쟁 조건이 사라진다.
//       vif.drv_cb.wr_en <= 1;   @(vif.drv_cb);   x = vif.mon_cb.rd_data;
//   - virtual fifo_if.drv vif : modport 로 타입을 좁히면 driver 가 쓸 수 있는 것만 보인다.
//   - vif 가 null 인 채로 접근하면 실행 중 fatal → 쓰기 전에 null 검사.
//   - class / virtual interface 는 TB 전용. 합성 대상 아님.
//==============================================================================
`timescale 1ns/1ps


//------------------------------------------------------------------------------
// 1. 왜 virtual interface 인가
//
//   (a) class 안에서 계층 경로로 직접 접근 (나쁜 예)
//         class bad_driver;
//             task drive(); ex4_6.u_if_a.wr_en = 1; endtask    // 경로 하드코딩
//         endclass
//       → 항상 u_if_a 만 만진다. u_if_b 용 driver 를 만들려면 클래스를 복사해야 한다.
//       → package 안의 class 는 모듈 계층을 참조할 수 없다 (컴파일 에러).
//
//   (b) virtual interface (좋은 예)
//         class fifo_driver;
//             virtual fifo_if.drv vif;                          // "어느 interface 든" 가리킬 핸들
//             function new(..., virtual fifo_if.drv vif); this.vif = vif; endfunction
//         endclass
//         drv_a = new("drv_a", u_if_a);   drv_b = new("drv_b", u_if_b);
//       → 클래스 하나, 연결은 실행 중에 결정.
//
//   비유 : interface 인스턴스 = 실제 보드의 커넥터, vif = 커넥터에 꽂는 케이블.
//
//   제약 (LRM 25.9)
//     - vif 가 가리키는 interface 안에 바깥 계층을 참조하는 코드가 있으면 안 된다.
//     - 모듈/interface 의 포트 타입으로는 virtual interface 를 쓸 수 없다 (class 와 TB 변수용).
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 2. 공통 설정 package
//   interface 를 parameter 화하면 vif 타입에도 같은 파라미터를 적어야 한다.
//     virtual fifo_if #(.WIDTH(16)).drv vif;   ← class 도 #(WIDTH) 로 파라미터화해야 함
//   입문 단계에서는 폭을 package 상수로 고정해 vif 타입을 단순하게 유지한다.
//------------------------------------------------------------------------------
package fifo_cfg_pkg;
    localparam int WIDTH = 8;
    localparam int DEPTH = 8;
    localparam int CW    = $clog2(DEPTH) + 1;   // count 폭 (0 ~ DEPTH)
endpackage


//------------------------------------------------------------------------------
// 3. interface + clocking block + modport
//
//   drv_cb : driver 용. output skew #1 → posedge 1ns 뒤에 입력을 바꾼다.
//            input skew #1step → posedge 직전 값을 읽는다.
//   mon_cb : monitor 용. 전부 input (관찰만).
//
//   타이밍 (clk 주기 10ns, posedge = E)
//     시각        E0        E0+1            E1
//     drv_cb 구동  drive 실행  wr_en 변함 ──────▶ DUT 가 E1 에서 샘플
//     mon_cb 샘플                               E1 직전 값(#1step) = DUT 가 본 값과 동일
//   → 구동은 에지 뒤, 샘플은 에지 앞. 같은 에지에서 쓰고 읽는 경쟁이 없다.
//
//   modport 에는 clocking block 만 노출 → driver 가 vif.wr_en = 1 처럼
//   clocking 을 우회해 직접 쓰면 컴파일 에러 (실수 방지).
//------------------------------------------------------------------------------
interface fifo_if (
    input logic iCLK,
    input logic iRST_N
);
    import fifo_cfg_pkg::*;

    logic             wr_en;
    logic [WIDTH-1:0] wr_data;
    logic             rd_en;
    logic [WIDTH-1:0] rd_data;
    logic             rd_valid;
    logic             full;
    logic             empty;
    logic             almost_full;
    logic [CW-1:0]    count;
    logic             ovf;
    logic             udf;

    clocking drv_cb @(posedge iCLK);
        default input #1step output #1;
        output wr_en, wr_data, rd_en;
        input  full, empty, count;
    endclocking

    clocking mon_cb @(posedge iCLK);
        default input #1step;
        input  wr_en, wr_data, rd_en, rd_data, rd_valid, full, empty, count, ovf, udf;
    endclocking

    modport drv (clocking drv_cb, input iRST_N);
    modport mon (clocking mon_cb, input iRST_N);
endinterface


//------------------------------------------------------------------------------
// 4. DUT : lv2_rtl/2_10_sync_fifo.sv 에서 복사 (설명 주석은 원본 참고)
//   - 포인터에 여분 MSB, full 에서 write / empty 에서 read 는 무시 + 에러 펄스
//   - 읽기 데이터는 레지스터 출력 (iRD_EN 다음 사이클에 oRD_VALID)
//------------------------------------------------------------------------------
module sync_fifo #(
    parameter int WIDTH    = 8,
    parameter int DEPTH    = 8,             // 2 의 거듭제곱, 2 이상
    parameter int AF_LEVEL = DEPTH - 2      // count >= AF_LEVEL 이면 almost full
) (
    input  logic                     iCLK,
    input  logic                     iRST_N,
    input  logic                     iWR_EN,
    input  logic [WIDTH-1:0]         iWR_DATA,
    input  logic                     iRD_EN,
    output logic [WIDTH-1:0]         oRD_DATA,
    output logic                     oRD_VALID,
    output logic                     oFULL,
    output logic                     oEMPTY,
    output logic                     oALMOST_FULL,
    output logic [$clog2(DEPTH):0]   oCOUNT,
    output logic                     oOVERFLOW,
    output logic                     oUNDERFLOW
);
    localparam int               AW    = $clog2(DEPTH);
    localparam int               CW    = AW + 1;
    localparam logic [CW-1:0]    AF_TH = CW'(AF_LEVEL);

    logic [WIDTH-1:0] mem [DEPTH];
    logic [AW:0]      wr_ptr, rd_ptr;
    logic [AW-1:0]    wr_addr, rd_addr;
    logic             wr_ok, rd_ok;

    assign wr_addr = wr_ptr[AW-1:0];
    assign rd_addr = rd_ptr[AW-1:0];

    always_comb begin
        oEMPTY       = (wr_ptr == rd_ptr);
        oFULL        = (wr_ptr[AW] != rd_ptr[AW]) && (wr_addr == rd_addr);
        oCOUNT       = wr_ptr - rd_ptr;
        oALMOST_FULL = (oCOUNT >= AF_TH);
        wr_ok        = iWR_EN && !oFULL;
        rd_ok        = iRD_EN && !oEMPTY;
    end

    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) begin
            wr_ptr <= '0;
            rd_ptr <= '0;
        end else begin
            if (wr_ok) wr_ptr <= wr_ptr + 1'b1;
            if (rd_ok) rd_ptr <= rd_ptr + 1'b1;
        end
    end

    always_ff @(posedge iCLK) begin
        if (wr_ok) mem[wr_addr] <= iWR_DATA;
    end

    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) begin
            oRD_DATA   <= '0;
            oRD_VALID  <= 1'b0;
            oOVERFLOW  <= 1'b0;
            oUNDERFLOW <= 1'b0;
        end else begin
            if (rd_ok) oRD_DATA <= mem[rd_addr];
            oRD_VALID  <= rd_ok;
            oOVERFLOW  <= iWR_EN && oFULL;
            oUNDERFLOW <= iRD_EN && oEMPTY;
        end
    end
endmodule


//------------------------------------------------------------------------------
// 5. TB 클래스 package
//   package 안의 class 는 모듈 계층을 볼 수 없다 → vif 로만 신호에 닿는다.
//   (virtual interface "타입" 은 package 에서 써도 된다. interface 정의가 먼저 컴파일되어 있으면 됨)
//------------------------------------------------------------------------------
package fifo_tb_pkg;
    import fifo_cfg_pkg::*;

    //--------------------------------------------------------------------------
    // 5-1. driver : modport drv 로 타입을 좁힌 vif
    //
    //   drive() 한 번 = 정확히 1 사이클
    //     ① vif.drv_cb.x <= 값  : 지금이 clocking 이벤트 시점이면 이번 에지 + 1ns 에 반영
    //     ② @(vif.drv_cb)       : 다음 posedge 까지 대기 → DUT 가 그 에지에서 값을 샘플
    //   그래서 첫 drive 전에 반드시 @(vif.drv_cb) 로 에지에 "맞춰" 둔다 (wait_reset_done).
    //
    //   나쁜 예 : vif.wr_en = 1;  @(posedge vif.iCLK);
    //     → blocking 으로 에지와 같은 시각에 바꾸면 DUT 가 새 값/옛 값 중 무엇을 볼지 경쟁.
    //       (이 modport 에는 wr_en 이 직접 노출되지 않아 애초에 컴파일이 안 된다)
    //--------------------------------------------------------------------------
    class fifo_driver;
        string               name;
        virtual fifo_if.drv  vif;

        function new(string name, virtual fifo_if.drv vif);
            this.name = name;
            this.vif  = vif;
            if (vif == null)
                $display("[%s] 경고 : vif 가 null — run 전에 연결 필요 (실무에서는 $fatal)", name);
        endfunction

        // null 검사 : null vif 의 멤버를 읽는 순간 시뮬레이터가 fatal 로 멈춘다
        function bit has_vif();
            return (vif != null);
        endfunction

        // 리셋 중 입력을 0 으로 (다음 posedge + 1ns 에 반영)
        task reset_inputs();
            vif.drv_cb.wr_en   <= 1'b0;
            vif.drv_cb.rd_en   <= 1'b0;
            vif.drv_cb.wr_data <= '0;
        endtask

        // 리셋 해제를 기다린 뒤 clocking 이벤트에 정렬
        task wait_reset_done();
            wait (vif.iRST_N === 1'b1);
            @(vif.drv_cb);
        endtask

        task drive(input bit wr, input bit rd, input logic [WIDTH-1:0] data);
            vif.drv_cb.wr_en   <= wr;
            vif.drv_cb.rd_en   <= rd;
            vif.drv_cb.wr_data <= data;
            @(vif.drv_cb);
        endtask

        task write(input logic [WIDTH-1:0] data);
            drive(1'b1, 1'b0, data);
        endtask

        task read();
            drive(1'b0, 1'b1, '0);
        endtask

        task idle(input int n);
            repeat (n) drive(1'b0, 1'b0, '0);
        endtask

        // DUT 상태 읽기 : clocking input = "방금 지난 에지 직전" 의 값
        function int sampled_count();
            return int'(vif.drv_cb.count);
        endfunction
    endclass

    //--------------------------------------------------------------------------
    // 5-2. monitor : modport mon 으로 타입을 좁힌 vif. 관찰만 한다.
    //
    //   매 posedge 에 mon_cb 로 "에지 직전" 값을 읽는다 = DUT 가 그 에지에서 본 값.
    //     - wr_en && !full  → 이번 에지에서 받아들여진 write (DUT 정책과 같은 판정)
    //     - rd_valid        → 이전 에지의 read 결과가 rd_data 에 나와 있음
    //     - ovf / udf       → 에러 펄스 개수
    //   결과는 큐에 모으고, 비교는 TB(scoreboard 역할) 가 한다. (4-7 에서 scoreboard 로 분리)
    //--------------------------------------------------------------------------
    class fifo_monitor;
        string               name;
        virtual fifo_if.mon  vif;
        logic [WIDTH-1:0]    wr_q[$];
        logic [WIDTH-1:0]    rd_q[$];
        int                  ovf_cnt;
        int                  udf_cnt;

        function new(string name, virtual fifo_if.mon vif);
            this.name    = name;
            this.vif     = vif;
            this.ovf_cnt = 0;
            this.udf_cnt = 0;
        endfunction

        task run();
            if (vif == null) begin
                $display("[%s] 에러 : vif 가 null → run 중단", name);
                return;
            end
            forever begin
                @(vif.mon_cb);
                if (vif.iRST_N !== 1'b1) continue;      // 리셋 중에는 무시
                if (vif.mon_cb.wr_en === 1'b1 && vif.mon_cb.full === 1'b0)
                    wr_q.push_back(vif.mon_cb.wr_data);
                if (vif.mon_cb.rd_valid === 1'b1)
                    rd_q.push_back(vif.mon_cb.rd_data);
                if (vif.mon_cb.ovf === 1'b1) ovf_cnt++;
                if (vif.mon_cb.udf === 1'b1) udf_cnt++;
            end
        endtask
    endclass

endpackage


//------------------------------------------------------------------------------
// 6. TB
//   FIFO 두 개 (dut_a, dut_b) 에 interface 두 개 (u_if_a, u_if_b)
//   → 같은 fifo_driver / fifo_monitor 클래스를 vif 만 바꿔 두 벌씩 만든다.
//
//      drv_a ──vif──▶ u_if_a ──▶ dut_a      mon_a ◀──vif── u_if_a
//      drv_b ──vif──▶ u_if_b ──▶ dut_b      mon_b ◀──vif── u_if_b
//
//   시나리오 (두 FIFO 동시 진행, fork-join)
//     A : write A0~A4 (5 개) → idle 1 → count 확인 → read 5 → idle 3
//         기대 rd = A0~A4, ovf 0, udf 0, 샘플한 count = 5
//     B : write B0~B9 (10 개, 깊이 8) → read 10 → idle 3  (최악 조건 : 넘치게 쓰고 넘치게 읽기)
//         기대 받아들인 write = B0~B7, rd = B0~B7, ovf 2, udf 2
//
//   count 확인에 idle 1 을 넣는 이유
//     5 번째 write 의 drive() 는 그 write 가 샘플되는 에지 E5 에서 돌아온다.
//     이때 drv_cb.count 는 E5 "직전" 값 = 4. 한 사이클 더 지나 E6 에서 읽어야 5.
//------------------------------------------------------------------------------
module ex4_6;
    import fifo_cfg_pkg::*;
    import fifo_tb_pkg::*;

    //==========================================================================
    // 신호 · 객체 선언
    //==========================================================================
    logic        clk = 1'b0;
    logic        rst_n;

    fifo_driver  drv_a;
    fifo_driver  drv_b;
    fifo_driver  drv_null;
    fifo_monitor mon_a;
    fifo_monitor mon_b;

    int          cnt_a;
    int          err_cnt = 0;
    int          chk_cnt = 0;

    //==========================================================================
    // interface 인스턴스 (정적) — 클럭/리셋만 포트로
    //==========================================================================
    fifo_if u_if_a (
    /*  input   */  .iCLK   (clk  ),
    /*  input   */  .iRST_N (rst_n)
    );
    fifo_if u_if_b (
    /*  input   */  .iCLK   (clk  ),
    /*  input   */  .iRST_N (rst_n)
    );

    //==========================================================================
    // DUT 인스턴스 : DUT 는 평범한 포트 → interface 신호를 하나씩 연결
    //==========================================================================
    sync_fifo #(
        .WIDTH    (WIDTH    ),
        .DEPTH    (DEPTH    ),
        .AF_LEVEL (DEPTH - 2)
    ) dut_a (
    /*  input   */  .iCLK         (clk               ),
    /*  input   */  .iRST_N       (rst_n             ),
    /*  input   */  .iWR_EN       (u_if_a.wr_en      ),
    /*  input   */  .iWR_DATA     (u_if_a.wr_data    ),
    /*  input   */  .iRD_EN       (u_if_a.rd_en      ),
    /*  output  */  .oRD_DATA     (u_if_a.rd_data    ),
    /*  output  */  .oRD_VALID    (u_if_a.rd_valid   ),
    /*  output  */  .oFULL        (u_if_a.full       ),
    /*  output  */  .oEMPTY       (u_if_a.empty      ),
    /*  output  */  .oALMOST_FULL (u_if_a.almost_full),
    /*  output  */  .oCOUNT       (u_if_a.count      ),
    /*  output  */  .oOVERFLOW    (u_if_a.ovf        ),
    /*  output  */  .oUNDERFLOW   (u_if_a.udf        )
    );

    sync_fifo #(
        .WIDTH    (WIDTH    ),
        .DEPTH    (DEPTH    ),
        .AF_LEVEL (DEPTH - 2)
    ) dut_b (
    /*  input   */  .iCLK         (clk               ),
    /*  input   */  .iRST_N       (rst_n             ),
    /*  input   */  .iWR_EN       (u_if_b.wr_en      ),
    /*  input   */  .iWR_DATA     (u_if_b.wr_data    ),
    /*  input   */  .iRD_EN       (u_if_b.rd_en      ),
    /*  output  */  .oRD_DATA     (u_if_b.rd_data    ),
    /*  output  */  .oRD_VALID    (u_if_b.rd_valid   ),
    /*  output  */  .oFULL        (u_if_b.full       ),
    /*  output  */  .oEMPTY       (u_if_b.empty      ),
    /*  output  */  .oALMOST_FULL (u_if_b.almost_full),
    /*  output  */  .oCOUNT       (u_if_b.count      ),
    /*  output  */  .oOVERFLOW    (u_if_b.ovf        ),
    /*  output  */  .oUNDERFLOW   (u_if_b.udf        )
    );

    //==========================================================================
    // 클럭 (posedge 5, 15, 25, ...)
    //==========================================================================
    always #5 clk = ~clk;

    function automatic void check(input string tag, input int got, input int exp);
        chk_cnt++;
        if (got != exp) begin
            err_cnt++;
            $display("%0d ERROR %s got=%0d exp=%0d", $time, tag, got, exp);
        end
    endfunction

    //==========================================================================
    // 메인
    //==========================================================================
    initial begin
        rst_n = 1'b0;

        //----------------------------------------------------------------------
        // ① 객체 생성 + vif 연결 : 생성자 인자로 interface 인스턴스를 넘긴다
        //    u_if_a (인스턴스) → virtual fifo_if.drv (modport 타입 vif) 로 대입된다.
        //    (툴에 따라 u_if_a.drv 처럼 modport 를 적어 넘기는 방식도 쓴다)
        //----------------------------------------------------------------------
        drv_a    = new("drv_a", u_if_a);
        drv_b    = new("drv_b", u_if_b);
        mon_a    = new("mon_a", u_if_a);
        mon_b    = new("mon_b", u_if_b);
        drv_null = new("drv_null", null);   // [drv_null] 경고 : vif 가 null — ...

        check("null vif 검출",  drv_null.has_vif(), 0);
        check("drv_a vif 연결", drv_a.has_vif(),    1);
        // drv_null.reset_inputs();  ← 이렇게 부르면 null vif 접근으로 시뮬 fatal

        //----------------------------------------------------------------------
        // ② 리셋 중 입력 초기화 + monitor 시작 (forever → join_none)
        //----------------------------------------------------------------------
        drv_a.reset_inputs();
        drv_b.reset_inputs();
        fork
            mon_a.run();
            mon_b.run();
        join_none

        repeat (3) @(posedge clk);
        @(negedge clk) rst_n = 1'b1;        // t=30 에 해제

        //----------------------------------------------------------------------
        // ③ 두 driver 를 동시에 (같은 클래스, 다른 vif)
        //----------------------------------------------------------------------
        fork
            begin : seq_a
                drv_a.wait_reset_done();                         // t=35 에지에 정렬
                for (int i = 0; i < 5; i++) drv_a.write(WIDTH'(8'hA0 + i));
                drv_a.idle(1);
                cnt_a = drv_a.sampled_count();                   // 5
                for (int i = 0; i < 5; i++) drv_a.read();
                drv_a.idle(3);
            end
            begin : seq_b
                drv_b.wait_reset_done();
                for (int i = 0; i < DEPTH + 2; i++) drv_b.write(WIDTH'(8'hB0 + i));
                for (int i = 0; i < DEPTH + 2; i++) drv_b.read();
                drv_b.idle(3);
            end
        join

        //----------------------------------------------------------------------
        // ④ 결과 비교 (scoreboard 역할)
        //----------------------------------------------------------------------
        $display("A : wr=%0d rd=%0d ovf=%0d udf=%0d count(sampled)=%0d",
                 mon_a.wr_q.size(), mon_a.rd_q.size(), mon_a.ovf_cnt, mon_a.udf_cnt, cnt_a);
                                                    // A : wr=5 rd=5 ovf=0 udf=0 count(sampled)=5
        check("A wr 개수", mon_a.wr_q.size(), 5);
        check("A rd 개수", mon_a.rd_q.size(), 5);
        for (int i = 0; i < 5; i++)
            check("A rd 데이터", int'(mon_a.rd_q[i]), 'hA0 + i);
        check("A ovf", mon_a.ovf_cnt, 0);
        check("A udf", mon_a.udf_cnt, 0);
        check("A count", cnt_a, 5);

        $display("B : wr=%0d rd=%0d ovf=%0d udf=%0d",
                 mon_b.wr_q.size(), mon_b.rd_q.size(), mon_b.ovf_cnt, mon_b.udf_cnt);
                                                    // B : wr=8 rd=8 ovf=2 udf=2
        check("B wr 개수", mon_b.wr_q.size(), DEPTH);
        check("B rd 개수", mon_b.rd_q.size(), DEPTH);
        for (int i = 0; i < DEPTH; i++)
            check("B rd 데이터", int'(mon_b.rd_q[i]), 'hB0 + i);
        check("B ovf", mon_b.ovf_cnt, 2);
        check("B udf", mon_b.udf_cnt, 2);

        //----------------------------------------------------------------------
        // 결과 : 2 + (2 + 5 + 3) + (2 + 8 + 2) = 24
        //----------------------------------------------------------------------
        if (err_cnt == 0) $display("[ex4_6] PASS  checks=%0d", chk_cnt);   // [ex4_6] PASS  checks=24
        else              $display("[ex4_6] FAIL  errors=%0d checks=%0d", err_cnt, chk_cnt);
        $finish;
    end

    initial begin
        $dumpfile("ex4_6.vcd");
        $dumpvars(0, ex4_6);
    end

    initial begin
        #100us;
        $display("[ex4_6] TIMEOUT");
        $finish;
    end

endmodule


//------------------------------------------------------------------------------
// 7. 정리 · 자주 하는 실수
//
//   | 실수                                   | 증상                               | 해결                          |
//   |----------------------------------------|------------------------------------|-------------------------------|
//   | vif 를 연결하지 않음 (null)              | 첫 접근에서 "null virtual interface" | 생성자/build 에서 null 검사      |
//   | vif.wr_en = 1 (clocking 우회, blocking)  | 에지에서 DUT 와 경쟁, 툴마다 결과 다름 | vif.cb.wr_en <= 1              |
//   | 첫 drive 전에 @(vif.cb) 정렬 안 함        | 첫 값이 한 사이클 늦거나 겹침         | wait_reset_done 처럼 먼저 정렬   |
//   | cb input 을 "지금 값" 으로 착각           | count 가 하나 적게 보임 (6 절 설명)   | input = 에지 직전 값임을 기억     |
//   | 파라미터 interface 와 vif 타입 불일치     | 대입 시 타입 에러                    | vif 에도 같은 #(...) 를 적는다    |
//   | 여러 클래스가 같은 신호를 동시에 구동      | X 또는 마지막 쓴 값                  | 신호마다 driver 는 하나          |
//
//   다음 단계
//     - 4-7 : generator → mailbox → driver, monitor → scoreboard 로 분리 (이 파일의 ④ 를 클래스로)
//     - 6-x : UVM 에서는 vif 를 uvm_config_db#(virtual fifo_if)::set/get 으로 넘긴다.
//------------------------------------------------------------------------------
