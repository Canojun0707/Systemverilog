//==============================================================================
// 파일 : 6_9_tests_regression.sv
// 주제 : [Lv.6 / 6-9] 테스트 구성과 회귀(regression) 실행
// 실행 : xrun -uvm 6_9_tests_regression.sv -top tb_top +UVM_TESTNAME=fifo_smoke_test -svseed random
//        (xsim) xvlog -sv -L uvm 6_9_tests_regression.sv
//               xelab tb_top -L uvm -s tb6_9 -timescale 1ns/1ps
//               xsim tb6_9 -R -sv_seed 7 -testplusarg UVM_TESTNAME=fifo_smoke_test
//        테스트 : fifo_smoke_test(기본) / fifo_rand_test / fifo_wr_heavy_test /
//                 fifo_fill_drain_test / fifo_timeout_demo_test(일부러 FATAL)
//        회귀 스크립트 : 6_9_regression.md
//------------------------------------------------------------------------------
// 핵심 요약
//   - base_test 가 공통 일을 전부 한다 : cfg 생성, env 생성, timeout, report catcher,
//     sequence 실행, drain, 최종 판정. 파생 test 는 configure_test() 와 override 만 바꾼다.
//   - 어떤 test 를 돌릴지는 재컴파일 없이 +UVM_TESTNAME=<클래스 이름> 으로 고른다.
//   - 같은 test 를 seed 만 바꿔 여러 번 돌리는 것이 랜덤 검증의 기본 (xrun -svseed / xsim -sv_seed).
//   - 무한 대기 방지 : uvm_root::get().set_timeout() (명령행 +UVM_TIMEOUT 이 있으면 그쪽 우선)
//   - report catcher : "예상된 에러" 를 INFO 로 낮춘다. 남용하면 진짜 버그를 숨긴다.
//   - PASS/FAIL 판정 기준 = 로그 끝의 UVM Report Summary 의 UVM_ERROR / UVM_FATAL 개수.
//     "TEST PASSED" 문구만 grep 하면 FATAL 로 죽은 경우(report_phase 미실행) 를 놓친다.
//==============================================================================
`timescale 1ns/1ps
`include "uvm_macros.svh"


//------------------------------------------------------------------------------
// 1. 공통 파라미터
//------------------------------------------------------------------------------
package ex6_9_param_pkg;
    localparam int DW    = 8;
    localparam int DEPTH = 8;
    localparam int CW    = $clog2(DEPTH) + 1;   // count 폭
endpackage


//------------------------------------------------------------------------------
// 2. interface
//    TB 가 구동하는 신호(wr_en, rd_en, wr_data) 와 DUT 가 구동하는 신호가 확실히 나뉘므로
//    drv_cb 에 output 을 둔다 (6_8 과 달리 다중 구동자 문제가 없다).
//      drv_cb : output #1 → 에지 1ns 뒤에 바뀜 → DUT 는 다음 에지에서 본다
//      mon_cb : input #1step → 에지 직전 값
//------------------------------------------------------------------------------
interface fifo_if (input logic iCLK, input logic iRST_N);
    import ex6_9_param_pkg::*;

    logic          wr_en;
    logic          rd_en;
    logic [DW-1:0] wr_data;
    logic [DW-1:0] rd_data;
    logic          rd_valid;
    logic          full;
    logic          empty;
    logic          almost_full;
    logic [CW-1:0] count;
    logic          ovf;
    logic          udf;

    clocking drv_cb @(posedge iCLK);
        default input #1step output #1;
        output wr_en, rd_en, wr_data;
        input  full, empty;
    endclocking

    clocking mon_cb @(posedge iCLK);
        default input #1step;
        input wr_en, rd_en, wr_data, rd_data, rd_valid, full, empty, ovf, udf;
    endclocking
endinterface


//------------------------------------------------------------------------------
// 3. DUT : lv2_rtl/2_10_sync_fifo.sv 에서 복사 (설명 주석은 원본 참고)
//------------------------------------------------------------------------------
module sync_fifo #(
    parameter int WIDTH    = 8,
    parameter int DEPTH    = 8,             // 2 의 거듭제곱, 2 이상
    parameter int AF_LEVEL = DEPTH - 2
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
// 4. UVM package
//------------------------------------------------------------------------------
package ex6_9_pkg;
    import uvm_pkg::*;
    import ex6_9_param_pkg::*;

    //--------------------------------------------------------------------------
    // 4-1. transaction : 자극(STIM) 과 관찰(WR/RD/OVF/UDF) 을 kind 로 구분
    //   wr_pct/rd_pct 는 rand 가 아닌 "상태 변수" → dist 가중치로 쓸 수 있다.
    //--------------------------------------------------------------------------
    typedef enum {KIND_STIM, KIND_WR, KIND_RD, KIND_OVF, KIND_UDF} fifo_kind_e;

    class fifo_txn extends uvm_sequence_item;
        `uvm_object_utils(fifo_txn)

        rand bit          wr_en;
        rand bit          rd_en;
        rand bit [DW-1:0] data;
        fifo_kind_e       kind   = KIND_STIM;
        int unsigned      wr_pct = 50;
        int unsigned      rd_pct = 50;

        constraint c_pct {
            wr_en dist {1'b1 := wr_pct, 1'b0 := 100 - wr_pct};
            rd_en dist {1'b1 := rd_pct, 1'b0 := 100 - rd_pct};
        }

        function new(string name = "fifo_txn");
            super.new(name);
        endfunction

        function string convert2string();
            return $sformatf("%s wr=%b rd=%b data=0x%02h", kind.name(), wr_en, rd_en, data);
        endfunction
    endclass

    //--------------------------------------------------------------------------
    // 4-2. 공통 설정 객체 : test 가 만들고 config_db 로 env 에 내려준다
    //   "test 마다 다른 값" 은 전부 여기에 모은다 → 파생 test 는 이 값만 고치면 된다.
    //--------------------------------------------------------------------------
    class fifo_env_cfg extends uvm_object;
        `uvm_object_utils(fifo_env_cfg)

        int unsigned num_items       = 200;     // 자극 개수 (대략)
        int unsigned wr_pct          = 50;
        int unsigned rd_pct          = 50;
        int unsigned num_rounds      = 3;       // fill/drain 반복
        int unsigned drain_cycles    = 20;      // sequence 끝난 뒤 기다릴 사이클
        time         timeout         = 1ms;     // test 수준 timeout
        bit          demote_boundary = 1'b0;    // FIFO_OVF/UDF 를 "예상된 에러" 로 볼지

        function new(string name = "fifo_env_cfg");
            super.new(name);
        endfunction

        function string convert2string();
            return $sformatf("num_items=%0d wr_pct=%0d rd_pct=%0d rounds=%0d timeout=%0t demote=%0b",
                             num_items, wr_pct, rd_pct, num_rounds, timeout, demote_boundary);
        endfunction
    endclass

    //--------------------------------------------------------------------------
    // 4-3. driver : item 1 개 = 정확히 1 사이클
    //   try_next_item 이 null 이면 (sequence 가 아직/더 이상 안 줌) idle 한 사이클.
    //   나쁜 예 : get_next_item 만 쓰면 sequence 가 끝난 뒤 마지막 wr_en=1 이 계속 유지되어
    //            drain 동안 쓰기가 반복된다.
    //--------------------------------------------------------------------------
    class fifo_driver extends uvm_driver #(fifo_txn);
        `uvm_component_utils(fifo_driver)
        virtual fifo_if vif;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual fifo_if)::get(this, "", "vif", vif))
                `uvm_fatal("NOVIF", "vif not set")
        endfunction

        task run_phase(uvm_phase phase);
            vif.drv_cb.wr_en   <= 1'b0;
            vif.drv_cb.rd_en   <= 1'b0;
            vif.drv_cb.wr_data <= '0;
            wait (vif.iRST_N === 1'b1);
            @(vif.drv_cb);
            forever begin
                seq_item_port.try_next_item(req);
                if (req == null) begin
                    vif.drv_cb.wr_en <= 1'b0;
                    vif.drv_cb.rd_en <= 1'b0;
                    @(vif.drv_cb);
                end else begin
                    vif.drv_cb.wr_en   <= req.wr_en;
                    vif.drv_cb.rd_en   <= req.rd_en;
                    vif.drv_cb.wr_data <= req.data;
                    @(vif.drv_cb);
                    seq_item_port.item_done();
                end
            end
        endtask
    endclass

    //--------------------------------------------------------------------------
    // 4-4. monitor : 에지마다 일어난 일을 kind 별 txn 으로 방송
    //   WR  : wr_en && !full (에지 직전 값) → 이번 에지에서 쓰기 성립
    //   RD  : rd_valid → 지난 에지에서 성립한 읽기의 데이터
    //   OVF / UDF : DUT 의 에러 펄스
    //   한 에지에서 RD 를 WR 보다 먼저 보낸다 (읽힌 데이터는 항상 더 예전에 쓰인 것).
    //--------------------------------------------------------------------------
    class fifo_monitor extends uvm_monitor;
        `uvm_component_utils(fifo_monitor)
        virtual fifo_if               vif;
        uvm_analysis_port #(fifo_txn) ap;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            ap = new("ap", this);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual fifo_if)::get(this, "", "vif", vif))
                `uvm_fatal("NOVIF", "vif not set")
        endfunction

        function void send(fifo_kind_e k, bit [DW-1:0] d);
            fifo_txn t;
            t      = fifo_txn::type_id::create("obs");
            t.kind = k;
            t.data = d;
            ap.write(t);
        endfunction

        task run_phase(uvm_phase phase);
            forever begin
                @(vif.mon_cb);
                if (vif.iRST_N === 1'b1) begin
                    if (vif.mon_cb.rd_valid === 1'b1)                         send(KIND_RD,  vif.mon_cb.rd_data);
                    if (vif.mon_cb.wr_en === 1'b1 && vif.mon_cb.full === 1'b0) send(KIND_WR,  vif.mon_cb.wr_data);
                    if (vif.mon_cb.ovf === 1'b1)                              send(KIND_OVF, '0);
                    if (vif.mon_cb.udf === 1'b1)                              send(KIND_UDF, '0);
                end
            end
        endtask
    endclass

    typedef uvm_sequencer #(fifo_txn) fifo_sequencer;

    class fifo_agent extends uvm_agent;
        `uvm_component_utils(fifo_agent)
        fifo_sequencer sqr;
        fifo_driver    drv;
        fifo_monitor   mon;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            sqr = fifo_sequencer::type_id::create("sqr", this);
            drv = fifo_driver::type_id::create("drv", this);
            mon = fifo_monitor::type_id::create("mon", this);
        endfunction

        function void connect_phase(uvm_phase phase);
            drv.seq_item_port.connect(sqr.seq_item_export);
        endfunction
    endclass

    //--------------------------------------------------------------------------
    // 4-5. scoreboard : 큐 참조 모델 (6-8 의 in-order 방식, imp 하나)
    //   FIFO_OVF / FIFO_UDF 를 UVM_ERROR 로 낸다 = "기본은 경계 침범 금지".
    //   경계를 일부러 치는 test 만 catcher 로 INFO 로 낮춘다 (4-8 절).
    //--------------------------------------------------------------------------
    class fifo_scoreboard extends uvm_scoreboard;
        `uvm_component_utils(fifo_scoreboard)
        uvm_analysis_imp #(fifo_txn, fifo_scoreboard) imp;

        bit [DW-1:0] model_q[$];
        int unsigned n_wr, n_rd, n_match, n_mismatch, n_ovf, n_udf;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            imp = new("imp", this);
        endfunction

        function void write(fifo_txn t);
            bit [DW-1:0] exp;
            case (t.kind)
                KIND_WR : begin
                    n_wr++;
                    model_q.push_back(t.data);
                end
                KIND_RD : begin
                    n_rd++;
                    if (model_q.size() == 0) begin
                        `uvm_error("SB_UNEXP", $sformatf("read data 0x%02h but model is empty", t.data))
                    end else begin
                        exp = model_q.pop_front();
                        if (exp == t.data) n_match++;
                        else begin
                            n_mismatch++;
                            `uvm_error("SB_MISMATCH", $sformatf("exp=0x%02h act=0x%02h", exp, t.data))
                        end
                    end
                end
                KIND_OVF : begin
                    n_ovf++;
                    `uvm_error("FIFO_OVF", "write while full (overflow pulse)")
                end
                KIND_UDF : begin
                    n_udf++;
                    `uvm_error("FIFO_UDF", "read while empty (underflow pulse)")
                end
                default : ;
            endcase
        endfunction

        // FIFO 는 데이터가 남아 있어도 정상일 수 있다 (drain 안 한 랜덤 test) → INFO
        function void check_phase(uvm_phase phase);
            super.check_phase(phase);
            if (model_q.size() != 0)
                `uvm_info("SB_LEFT", $sformatf("%0d entries left in FIFO (not an error)", model_q.size()), UVM_LOW)
        endfunction

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            `uvm_info("SB_REPORT", $sformatf("wr=%0d rd=%0d match=%0d mismatch=%0d ovf=%0d udf=%0d",
                      n_wr, n_rd, n_match, n_mismatch, n_ovf, n_udf), UVM_NONE)
        endfunction
    endclass

    class fifo_env extends uvm_env;
        `uvm_component_utils(fifo_env)
        fifo_env_cfg    cfg;
        fifo_agent      agt;
        fifo_scoreboard sb;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(fifo_env_cfg)::get(this, "", "cfg", cfg))
                `uvm_fatal("NOCFG", "fifo_env_cfg not set by test")
            agt = fifo_agent::type_id::create("agt", this);
            sb  = fifo_scoreboard::type_id::create("sb", this);
        endfunction

        function void connect_phase(uvm_phase phase);
            agt.mon.ap.connect(sb.imp);
        endfunction
    endclass

    //--------------------------------------------------------------------------
    // 4-6. sequences : base 를 상속해서 body 만 바꾼다
    //   test 는 항상 fifo_base_seq::type_id::create() 로 만든다 → factory override 로 교체.
    //   knob(num_items 등) 은 base 에 두어 어느 파생이 와도 test 가 같은 코드로 설정한다.
    //--------------------------------------------------------------------------
    class fifo_base_seq extends uvm_sequence #(fifo_txn);
        `uvm_object_utils(fifo_base_seq)
        int unsigned num_items  = 200;
        int unsigned wr_pct     = 50;
        int unsigned rd_pct     = 50;
        int unsigned num_rounds = 3;

        function new(string name = "fifo_base_seq");
            super.new(name);
        endfunction

        // 1 사이클 짜리 자극 하나. wr_v/rd_v 는 txn 멤버와 이름이 달라야 with{} 안에서 헷갈리지 않는다.
        task send_op(bit wr_v, bit rd_v);
            fifo_txn t;
            t = fifo_txn::type_id::create("t");
            start_item(t);
            if (!t.randomize() with { wr_en == wr_v; rd_en == rd_v; })
                `uvm_error("RAND", "randomize failed")
            finish_item(t);
        endtask

        // 기본(smoke) : k 개 쓰고 k 개 읽기 반복 (1 <= k <= DEPTH) → overflow/underflow 가 절대 없다
        task body();
            int unsigned done_ops;
            int unsigned k;
            done_ops = 0;
            while (done_ops < num_items) begin
                k = $urandom_range(DEPTH, 1);
                repeat (k) send_op(1'b1, 1'b0);
                repeat (k) send_op(1'b0, 1'b1);
                done_ops += 2 * k;
            end
        endtask
    endclass

    // 랜덤 : 사이클마다 wr/rd 를 확률로 (경계 침범 가능)
    class fifo_rand_seq extends fifo_base_seq;
        `uvm_object_utils(fifo_rand_seq)
        function new(string name = "fifo_rand_seq");
            super.new(name);
        endfunction
        task body();
            fifo_txn t;
            repeat (num_items) begin
                t = fifo_txn::type_id::create("t");
                start_item(t);
                t.wr_pct = wr_pct;
                t.rd_pct = rd_pct;
                if (!t.randomize()) `uvm_error("RAND", "randomize failed")
                finish_item(t);
            end
        endtask
    endclass

    // 경계 : DEPTH+2 번 쓰고 DEPTH+2 번 읽기 x num_rounds (round 당 OVF 2, UDF 2)
    class fifo_fill_drain_seq extends fifo_base_seq;
        `uvm_object_utils(fifo_fill_drain_seq)
        function new(string name = "fifo_fill_drain_seq");
            super.new(name);
        endfunction
        task body();
            repeat (num_rounds) begin
                repeat (DEPTH + 2) send_op(1'b1, 1'b0);
                repeat (DEPTH + 2) send_op(1'b0, 1'b1);
            end
        endtask
    endclass

    //--------------------------------------------------------------------------
    // 4-7. report catcher : 특정 ID 의 UVM_ERROR 를 UVM_INFO 로 낮춘다
    //   catch() 는 메시지가 report server 에 가기 "전" 에 불린다 → 개수 집계에서도 빠진다.
    //   반환값 (uvm_report_catcher::action_e)
    //     THROW : (고친 뒤) 다음 catcher / report server 로 넘김,  CATCH : 삼켜서 아예 안 찍음
    //   주의 : ID 와 severity 를 좁게 고른다. "모든 ERROR 를 INFO 로" 는 회귀를 무의미하게 만든다.
    //--------------------------------------------------------------------------
    class expected_err_catcher extends uvm_report_catcher;
        `uvm_object_utils(expected_err_catcher)
        int unsigned n_demoted = 0;

        function new(string name = "expected_err_catcher");
            super.new(name);
        endfunction

        function action_e catch();
            if (get_severity() == UVM_ERROR &&
                (get_id() == "FIFO_OVF" || get_id() == "FIFO_UDF")) begin
                set_severity(UVM_INFO);
                set_message({"[EXPECTED] ", get_message()});
                n_demoted++;
            end
            return THROW;
        endfunction
    endclass

    //--------------------------------------------------------------------------
    // 4-8. base test
    //
    //   build_phase 순서
    //     ① cfg 생성(기본값) → ② configure_test() : 파생 test 의 차이 → ③ 명령행 plusarg
    //     → ④ config_db 로 env 에 전달 → ⑤ env 생성 → ⑥ timeout → ⑦ catcher
    //   우선순위 : 기본값 < 파생 test < 명령행. 회귀 스크립트가 재컴파일 없이 값을 바꿀 수 있다.
    //
    //   timeout
    //     uvm_root::get().set_timeout(t, overridable) : run phase 가 t 를 넘으면 UVM_FATAL [PH_TIMEOUT]
    //     기본값은 UVM 라이브러리 값(9200s) 이라 사실상 무한 → test 에서 꼭 정한다.
    //     uvm_root 의 build_phase(test 보다 먼저) 가 +UVM_TIMEOUT 을 처리하므로,
    //     여기서 무조건 set_timeout 하면 명령행 값을 덮어쓴다 → plusarg 가 없을 때만 설정.
    //     (uvm_top.set_timeout 도 같은 것이지만 uvm_top 전역은 1800.2 에서 권장하지 않음)
    //     +UVM_TIMEOUT=<숫자>,<YES|NO> 의 숫자는 atoi 로 읽어 "UVM 패키지의 시간 단위" 로 쓴다.
    //       단위 문자를 붙이면 안 된다 : "+UVM_TIMEOUT=100us" → atoi = 100 → 100ns(단위 1ns 일 때).
    //       예 : +UVM_TIMEOUT=100000,YES  (UVM 단위가 1ns 면 100us)
    //     주의 : time 값은 timescale 경계를 넘을 때 다시 환산되지 않는다. cfg.timeout(1ms) 은
    //       이 파일 단위(1ns) 로 1_000_000 이 되고, uvm_pkg 안의 #delay 는 uvm_pkg 단위로 해석한다.
    //       xrun/xsim 의 기본 UVM 은 보통 1ns 라 일치하지만, 다르면 timeout 이 1000 배 어긋난다.
    //--------------------------------------------------------------------------
    class fifo_base_test extends uvm_test;
        `uvm_component_utils(fifo_base_test)
        fifo_env             env;
        fifo_env_cfg         cfg;
        virtual fifo_if      vif;
        expected_err_catcher catcher;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        // 파생 test 가 덮어쓰는 hook. base 는 아무것도 안 바꿈 (= smoke 설정)
        virtual function void configure_test();
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            cfg = fifo_env_cfg::type_id::create("cfg");                         // ①
            configure_test();                                                   // ②
            void'($value$plusargs("NUM_ITEMS=%d", cfg.num_items));              // ③
            void'($value$plusargs("WR_PCT=%d",    cfg.wr_pct));
            void'($value$plusargs("RD_PCT=%d",    cfg.rd_pct));
            if (!uvm_config_db#(virtual fifo_if)::get(this, "", "vif", vif))
                `uvm_fatal("NOVIF", "vif not set")
            uvm_config_db#(fifo_env_cfg)::set(this, "env", "cfg", cfg);          // ④
            env = fifo_env::type_id::create("env", this);                       // ⑤
            if (!$test$plusargs("UVM_TIMEOUT"))                                 // ⑥
                uvm_root::get().set_timeout(cfg.timeout, 1);
            if (cfg.demote_boundary) begin                                      // ⑦
                catcher = expected_err_catcher::type_id::create("catcher");
                uvm_report_cb::add(null, catcher);      // null = 모든 report object 에 적용
            end
            `uvm_info("CFG", cfg.convert2string(), UVM_LOW)
        endfunction

        task run_phase(uvm_phase phase);
            fifo_base_seq seq;
            phase.raise_objection(this);
            seq = fifo_base_seq::type_id::create("seq");    // override 가 있으면 파생 seq 가 나온다
            seq.num_items  = cfg.num_items;
            seq.wr_pct     = cfg.wr_pct;
            seq.rd_pct     = cfg.rd_pct;
            seq.num_rounds = cfg.num_rounds;
            `uvm_info("SEQ", $sformatf("running %s", seq.get_type_name()), UVM_LOW)
            seq.start(env.agt.sqr);
            repeat (cfg.drain_cycles) @(vif.mon_cb);        // 마지막 읽기 데이터가 나올 시간
            phase.drop_objection(this);
        endtask

        //----------------------------------------------------------------------
        // 최종 판정 : report server 의 개수로
        //   UVM_FATAL 이면 그 자리에서 종료(die) 되어 이 함수가 아예 안 불린다
        //   → 스크립트는 "TEST PASSED" 가 아니라 Report Summary 의 숫자를 봐야 한다.
        //----------------------------------------------------------------------
        function void report_phase(uvm_phase phase);
            uvm_report_server svr;
            int unsigned      n_err;
            int unsigned      n_fatal;
            super.report_phase(phase);
            svr     = uvm_report_server::get_server();
            n_err   = svr.get_severity_count(UVM_ERROR);
            n_fatal = svr.get_severity_count(UVM_FATAL);
            if (catcher != null)
                `uvm_info("CATCHER", $sformatf("demoted %0d expected errors", catcher.n_demoted), UVM_NONE)
            if (n_err == 0 && n_fatal == 0)
                `uvm_info("RESULT", $sformatf("** TEST PASSED ** %s", get_type_name()), UVM_NONE)
            else
                `uvm_info("RESULT", $sformatf("** TEST FAILED ** %s errors=%0d fatals=%0d",
                          get_type_name(), n_err, n_fatal), UVM_NONE)
        endfunction
    endclass

    //--------------------------------------------------------------------------
    // 4-9. 파생 test : 차이만 적는다
    //--------------------------------------------------------------------------

    // smoke : base 그대로 (k 쓰고 k 읽기). 경계 침범이 없으니 catcher 도 없다.
    // 기대 : SB_REPORT wr=N rd=N match=N mismatch=0 ovf=0 udf=0  (N 은 seed 에 따라 100~107)
    //        ** TEST PASSED **, UVM_ERROR : 0, UVM_FATAL : 0
    class fifo_smoke_test extends fifo_base_test;
        `uvm_component_utils(fifo_smoke_test)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
    endclass

    // 랜덤 50/50 : sequence 교체 = factory type override (build_phase 에서, create 보다 먼저)
    // 기대 : mismatch=0, ovf/udf 는 seed 에 따라 다름 (전부 INFO 로 강등), ** TEST PASSED **
    class fifo_rand_test extends fifo_base_test;
        `uvm_component_utils(fifo_rand_test)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
        virtual function void configure_test();
            cfg.demote_boundary = 1'b1;
            fifo_base_seq::type_id::set_type_override(fifo_rand_seq::get_type());
        endfunction
    endclass

    // 쓰기 위주 80/20 : rand_test 를 상속 → override 와 demote 는 그대로, 확률만 바꿈
    // 기대 : 금방 full 이 되어 ovf 가 많다 (200 사이클 중 대략 85~140 번, 중앙값 ~113, seed 의존)
    //        ** TEST PASSED **
    class fifo_wr_heavy_test extends fifo_rand_test;
        `uvm_component_utils(fifo_wr_heavy_test)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
        virtual function void configure_test();
            super.configure_test();
            cfg.wr_pct = 80;
            cfg.rd_pct = 20;
        endfunction
    endclass

    // 경계 directed : round 3 번 → 결과가 seed 와 무관하게 정해진다
    // 기대 : SB_REPORT wr=24 rd=24 match=24 mismatch=0 ovf=6 udf=6
    //        CATCHER demoted 12 expected errors, ** TEST PASSED **
    class fifo_fill_drain_test extends fifo_base_test;
        `uvm_component_utils(fifo_fill_drain_test)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
        virtual function void configure_test();
            cfg.demote_boundary = 1'b1;
            cfg.num_rounds      = 3;
            fifo_base_seq::type_id::set_type_override(fifo_fill_drain_seq::get_type());
        endfunction
    endclass

    // 일부러 FATAL : timeout 1us < smoke 실행 시간(200 사이클 이상 = 2us 이상)
    // 기대 : UVM_FATAL [PH_TIMEOUT] ... → report_phase 가 안 불려 "TEST PASSED/FAILED" 줄이 없다
    //        Report Summary 에 UVM_FATAL : 1  → 회귀 스크립트는 FAIL 로 분류해야 정상
    //   +UVM_TIMEOUT=100000,YES 를 주면 (UVM 단위 1ns → 100us) 명령행이 이겨서 PASS 로 끝난다
    //   (⑥ 단계 설명 확인용. "100us" 처럼 단위를 붙이면 100 으로 읽혀 오히려 더 빨리 FATAL)
    class fifo_timeout_demo_test extends fifo_base_test;
        `uvm_component_utils(fifo_timeout_demo_test)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
        virtual function void configure_test();
            cfg.timeout = 1us;
        endfunction
    endclass

endpackage


//------------------------------------------------------------------------------
// 5. tb_top
//   seed : SV 표준에는 "현재 seed 읽기" 함수가 없다. 툴 로그에 찍힌 seed 를 기록해 두고
//          재현할 때 같은 값을 준다 (xrun -svseed 1234 / xsim -sv_seed 1234).
//          같은 seed + 같은 코드 = 같은 결과 (random stability). 코드를 고치면 달라질 수 있다.
//------------------------------------------------------------------------------
module tb_top;
    import uvm_pkg::*;
    import ex6_9_param_pkg::*;
    import ex6_9_pkg::*;

    logic clk = 1'b0;
    logic rst_n;

    fifo_if u_fifo_if (
    /*  input   */  .iCLK   (clk  ),
    /*  input   */  .iRST_N (rst_n)
    );

    sync_fifo #(
        .WIDTH    (DW       ),
        .DEPTH    (DEPTH    ),
        .AF_LEVEL (DEPTH - 2)
    ) dut (
    /*  input   */  .iCLK         (clk                  ),
    /*  input   */  .iRST_N       (rst_n                ),
    /*  input   */  .iWR_EN       (u_fifo_if.wr_en      ),
    /*  input   */  .iWR_DATA     (u_fifo_if.wr_data    ),
    /*  input   */  .iRD_EN       (u_fifo_if.rd_en      ),
    /*  output  */  .oRD_DATA     (u_fifo_if.rd_data    ),
    /*  output  */  .oRD_VALID    (u_fifo_if.rd_valid   ),
    /*  output  */  .oFULL        (u_fifo_if.full       ),
    /*  output  */  .oEMPTY       (u_fifo_if.empty      ),
    /*  output  */  .oALMOST_FULL (u_fifo_if.almost_full),
    /*  output  */  .oCOUNT       (u_fifo_if.count      ),
    /*  output  */  .oOVERFLOW    (u_fifo_if.ovf        ),
    /*  output  */  .oUNDERFLOW   (u_fifo_if.udf        )
    );

    //==========================================================================
    // 클럭 (10ns) / 리셋
    //==========================================================================
    always #5 clk = ~clk;

    initial begin
        rst_n = 1'b0;
        repeat (3) @(posedge clk);
        @(negedge clk) rst_n = 1'b1;
    end

    //==========================================================================
    // vif 등록 : "uvm_test_top*" → test 자신과 그 아래 전부 (test 도 drain 에 vif 를 쓴다)
    //==========================================================================
    initial begin
        uvm_config_db#(virtual fifo_if)::set(null, "uvm_test_top*", "vif", u_fifo_if);
        run_test("fifo_smoke_test");
    end

    //==========================================================================
    // 최후의 안전장치 : UVM timeout(기본 1ms) 보다 길게. 이게 찍히면 UVM 자체가 멈춘 것.
    //==========================================================================
    initial begin
        #10ms;
        $display("[tb_top] TIMEOUT (UVM timeout did not fire)");
        $finish;
    end

endmodule
