//==============================================================================
// 파일 : 6_8_scoreboard_coverage.sv
// 주제 : [Lv.6 / 6-8] scoreboard 와 coverage (predictor, in-order/out-of-order 비교, subscriber)
// 실행 : xrun -uvm 6_8_scoreboard_coverage.sv -top tb_top +UVM_TESTNAME=sb_inorder_test
//        (xsim) xvlog -sv -L uvm 6_8_scoreboard_coverage.sv
//               xelab tb_top -L uvm -s tb6_8 -timescale 1ns/1ps
//               xsim tb6_8 -R -testplusarg UVM_TESTNAME=sb_inorder_test
//        테스트 : sb_inorder_test(기본) / sb_ooo_test / sb_bug_test(일부러 FAIL)
//------------------------------------------------------------------------------
// 핵심 요약
//   - scoreboard 는 "기대값" 과 "실제값" 을 받아 비교만 한다. 둘을 만드는 건 다른 컴포넌트.
//       기대값 : 입력 monitor → predictor(참조 모델) → scoreboard.exp_imp
//       실제값 : 출력 monitor → scoreboard.act_imp
//   - imp 가 두 개면 write() 이름이 겹친다 → `uvm_analysis_imp_decl(_exp) 로 write_exp() 를 만든다.
//   - in-order 비교 : 큐 2 개(exp_q, act_q), 둘 다 있을 때 앞에서부터 꺼내 비교.
//   - out-of-order 비교 : 연관 배열(key → 개수). AXI ID 처럼 순서가 섞이는 DUT 용.
//   - check_phase 에서 "남은 것" 을 검사한다. 안 하면 출력이 아예 안 나온 버그를 놓친다.
//   - coverage 는 uvm_subscriber 로 만든다. analysis_export + write() 가 이미 있어서 편하다.
//   - DUT : lv2_rtl/2_8 의 pipe_stage (valid/ready 1 단 파이프라인)
//==============================================================================
`timescale 1ns/1ps
`include "uvm_macros.svh"


//------------------------------------------------------------------------------
// 1. 공통 파라미터 package
//    interface 와 class package 가 같은 폭을 쓰도록 맨 앞에 둔다 (선언 순서 = 사용 순서).
//------------------------------------------------------------------------------
package ex6_8_param_pkg;
    localparam int DW   = 8;
    localparam int MAXV = (1 << DW) - 1;    // 255
    localparam int QTR  = (1 << DW) / 4;    // 64 : coverage bin 경계
endpackage


//------------------------------------------------------------------------------
// 2. valid/ready interface
//
//    같은 interface 를 두 번 쓴다 : u_in_if (TB → DUT), u_out_if (DUT → TB)
//      u_in_if  : valid/data 는 TB 가, ready 는 DUT(oREADY) 가 구동
//      u_out_if : valid/data 는 DUT 가, ready 는 TB 가 구동
//
//    ★ 방향이 인스턴스마다 다를 때의 다중 구동자 문제
//      virtual interface 를 통한 쓰기(vif.ready <= ...) 는 "vr_if 타입의 모든 인스턴스" 에
//      대한 procedural 구동으로 취급된다 (어느 인스턴스를 가리킬지 elaboration 때 모름).
//      그런데 u_in_if.ready, u_out_if.valid/data 는 DUT 출력 포트가 연속 할당으로 구동한다.
//      → 같은 변수(logic) 에 continuous + procedural 구동 = LRM 위반
//        (Questa vopt-3838, Xcelium/xsim 도 multiple driver 에러/경고). clocking output 도 같다.
//      나쁜 예 : logic valid; 를 DUT 포트에 연결하고 driver 가 vif.valid <= 1 로 구동.
//
//    해결 : 신호는 wire, TB 는 별도 변수(*_tb) 에 쓰고 assign 으로 wire 에 연결.
//      *_tb 초기값 = 'z → 아무도 안 쓰는 쪽은 z 를 내보내 DUT 구동값이 그대로 이긴다
//        (wire 는 다중 구동자를 resolution 으로 합친다 : z + 값 = 값).
//      u_in_if  : valid_tb/data_tb 는 driver 가 씀,  ready_tb 는 계속 z (DUT 가 ready 구동)
//      u_out_if : ready_tb 는 rdy_drv 가 씀,        valid_tb/data_tb 는 계속 z
//      (다른 방법 : 방향별로 interface 를 나눈다. 6_9 는 방향이 하나라 drv_cb output 을 쓴다.)
//
//    race 회피 규칙 (Lv.3 3-6)
//      샘플 : cb.xxx (#1step = 에지 직전 값)
//      구동 : @(cb) 로 깨어난 직후 vif.xxx_tb <= v  (NBA → DUT 는 이번 에지에서 옛 값을 봄)
//------------------------------------------------------------------------------
interface vr_if (input logic iCLK, input logic iRST_N);
    import ex6_8_param_pkg::*;

    wire           valid;
    wire           ready;
    wire  [DW-1:0] data;

    // TB 구동용 변수 : 초기값 z (모듈/인터페이스 레벨 선언이라 초기화 가능)
    logic          valid_tb = 1'bz;
    logic          ready_tb = 1'bz;
    logic [DW-1:0] data_tb  = {DW{1'bz}};

    assign valid = valid_tb;
    assign ready = ready_tb;
    assign data  = data_tb;

    clocking cb @(posedge iCLK);
        default input #1step;
        input valid, ready, data;
    endclocking
endinterface


//------------------------------------------------------------------------------
// 3. DUT : lv2_rtl/2_8_pipeline_valid_ready.sv 에서 복사 (pipe_stage)
//    oREADY = !valid_q || iREADY  → 비어 있거나 뒷단이 받으면 받는다. 지연 1 사이클.
//------------------------------------------------------------------------------
module pipe_stage #(
    parameter int WIDTH = 8
) (
    input  logic             iCLK,
    input  logic             iRST_N,
    // 앞단(upstream) 쪽
    input  logic             iVALID,
    input  logic [WIDTH-1:0] iDATA,
    output logic             oREADY,
    // 뒷단(downstream) 쪽
    output logic             oVALID,
    output logic [WIDTH-1:0] oDATA,
    input  logic             iREADY
);
    logic             valid_q;
    logic [WIDTH-1:0] data_q;

    assign oREADY = !valid_q || iREADY;     // 조합 경로 : iREADY → oREADY

    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) begin
            valid_q <= 1'b0;
            data_q  <= '0;
        end else if (oREADY) begin
            valid_q <= iVALID;
            if (iVALID) data_q <= iDATA;
        end
    end

    assign oVALID = valid_q;
    assign oDATA  = data_q;
endmodule


//------------------------------------------------------------------------------
// 4. UVM class package
//------------------------------------------------------------------------------
package ex6_8_pkg;
    import uvm_pkg::*;
    import ex6_8_param_pkg::*;

    //--------------------------------------------------------------------------
    // 4-1. imp 이름 선언 : class 바깥(package 안) 에 둔다
    //   `uvm_analysis_imp_decl(_exp) 가 만들어 주는 것
    //     class uvm_analysis_imp_exp #(T, IMP) ... write(t) 를 받으면 IMP.write_exp(t) 호출
    //   나쁜 예 : uvm_analysis_imp #(vr_txn, vr_scoreboard) 를 두 개 두면
    //            둘 다 scoreboard.write() 를 부른다 → 기대/실제를 구별할 수 없음.
    //--------------------------------------------------------------------------
    `uvm_analysis_imp_decl(_exp)
    `uvm_analysis_imp_decl(_act)

    //--------------------------------------------------------------------------
    // 4-2. transaction
    //   do_compare 는 data 만 비교한다. delay/stall 은 "타이밍 정보" 라서
    //   기대값(predictor) 과 실제값(monitor) 이 원래 다르다 → 비교하면 거짓 FAIL.
    //--------------------------------------------------------------------------
    class vr_txn extends uvm_sequence_item;
        `uvm_object_utils(vr_txn)

        rand bit [DW-1:0] data;
        rand int unsigned delay;        // driver 용 : valid 올리기 전 idle 사이클
        int unsigned      stall;        // monitor 가 채움 : valid=1, ready=0 으로 기다린 사이클

        constraint c_delay { delay dist {0 := 60, [1:3] :/ 40}; }

        function new(string name = "vr_txn");
            super.new(name);
        endfunction

        function void do_copy(uvm_object rhs);
            vr_txn rhs_;
            super.do_copy(rhs);
            if (!$cast(rhs_, rhs)) `uvm_fatal("CAST", "do_copy : type mismatch")
            data  = rhs_.data;
            delay = rhs_.delay;
            stall = rhs_.stall;
        endfunction

        function bit do_compare(uvm_object rhs, uvm_comparer comparer);
            vr_txn rhs_;
            if (!$cast(rhs_, rhs)) return 0;
            return super.do_compare(rhs, comparer) && (data == rhs_.data);
        endfunction

        function string convert2string();
            return $sformatf("data=0x%02h delay=%0d stall=%0d", data, delay, stall);
        endfunction
    endclass

    typedef uvm_sequencer #(vr_txn) vr_sequencer;

    //--------------------------------------------------------------------------
    // 4-3. sequence : num_items 개 랜덤
    //--------------------------------------------------------------------------
    class vr_seq extends uvm_sequence #(vr_txn);
        `uvm_object_utils(vr_seq)
        int unsigned num_items = 20;

        function new(string name = "vr_seq");
            super.new(name);
        endfunction

        task body();
            vr_txn t;
            repeat (num_items) begin
                t = vr_txn::type_id::create("t");
                start_item(t);
                if (!t.randomize()) `uvm_error("RAND", "randomize failed")
                finish_item(t);
            end
        endtask
    endclass

    //--------------------------------------------------------------------------
    // 4-4. driver (u_in_if 쪽 : valid/data 구동, ready 샘플)
    //
    //   edge     :   N        N+1      N+2
    //   valid    :   1 ────── 1 ────── (다음 item)
    //   cb.ready :            0        1   ← N+2 에지 직전 ready=1 → N+2 에서 전송 성립
    //   → do @(cb) while (!cb.ready) 가 N+2 에서 빠져나와 item_done
    //
    //   item_done 직후 valid <= 0 을 먼저 예약 → 다음 item 이 같은 시각에 오면 valid <= 1 이
    //   뒤에 실행되어 덮어쓴다 (같은 프로세스의 NBA 는 실행 순서대로 적용 = 마지막 값이 이김).
    //   나쁜 예 : valid 를 내리지 않으면 sequence 가 끝난 뒤 같은 data 가 한 번 더 전송된다.
    //--------------------------------------------------------------------------
    class vr_driver extends uvm_driver #(vr_txn);
        `uvm_component_utils(vr_driver)
        virtual vr_if vif;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual vr_if)::get(this, "", "vif", vif))
                `uvm_fatal("NOVIF", "vif not set")
        endfunction

        task run_phase(uvm_phase phase);
            vif.valid_tb <= 1'b0;
            vif.data_tb  <= '0;
            wait (vif.iRST_N === 1'b1);
            @(vif.cb);
            forever begin
                seq_item_port.get_next_item(req);
                repeat (req.delay) begin
                    vif.valid_tb <= 1'b0;
                    @(vif.cb);
                end
                vif.valid_tb <= 1'b1;
                vif.data_tb  <= req.data;
                do @(vif.cb); while (vif.cb.ready !== 1'b1);
                vif.valid_tb <= 1'b0;
                seq_item_port.item_done();
            end
        endtask
    endclass

    //--------------------------------------------------------------------------
    // 4-5. ready 구동기 (u_out_if 쪽) : 매 사이클 READY_PCT % 확률로 ready=1
    //   실제 프로젝트라면 slave agent + 반응형 sequence 로 만든다. 여기선 간단히 component.
    //--------------------------------------------------------------------------
    class vr_ready_driver extends uvm_component;
        `uvm_component_utils(vr_ready_driver)
        virtual vr_if vif;
        int ready_pct = 70;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual vr_if)::get(this, "", "vif", vif))
                `uvm_fatal("NOVIF", "vif not set")
            void'(uvm_config_db#(int)::get(this, "", "ready_pct", ready_pct));
        endfunction

        task run_phase(uvm_phase phase);
            vif.ready_tb <= 1'b0;
            forever begin
                @(vif.cb);
                vif.ready_tb <= ($urandom_range(99, 0) < ready_pct);
            end
        endtask
    endclass

    //--------------------------------------------------------------------------
    // 4-6. monitor : valid && ready 인 에지마다 txn 1 개. 기다린 사이클 수(stall) 도 기록.
    //   매번 새 객체를 create 한다. 나쁜 예 : 객체 하나를 재사용하면 scoreboard 큐에
    //   들어간 핸들들이 전부 같은 객체를 가리켜 값이 덮어써진다.
    //--------------------------------------------------------------------------
    class vr_monitor extends uvm_monitor;
        `uvm_component_utils(vr_monitor)
        virtual vr_if               vif;
        uvm_analysis_port #(vr_txn) ap;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            ap = new("ap", this);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual vr_if)::get(this, "", "vif", vif))
                `uvm_fatal("NOVIF", "vif not set")
        endfunction

        task run_phase(uvm_phase phase);
            vr_txn       t;
            int unsigned stall_cnt;
            stall_cnt = 0;
            forever begin
                @(vif.cb);
                if (vif.iRST_N !== 1'b1) begin
                    stall_cnt = 0;
                end else if (vif.cb.valid === 1'b1 && vif.cb.ready === 1'b1) begin
                    t       = vr_txn::type_id::create("t");
                    t.data  = vif.cb.data;
                    t.stall = stall_cnt;
                    stall_cnt = 0;
                    ap.write(t);
                end else if (vif.cb.valid === 1'b1) begin
                    stall_cnt++;
                end
            end
        endtask
    endclass

    //--------------------------------------------------------------------------
    // 4-7. agent : active = sqr + drv + mon, passive = mon 만
    //--------------------------------------------------------------------------
    class vr_agent extends uvm_agent;
        `uvm_component_utils(vr_agent)
        vr_sequencer sqr;
        vr_driver    drv;
        vr_monitor   mon;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            void'(uvm_config_db#(uvm_active_passive_enum)::get(this, "", "is_active", is_active));
            mon = vr_monitor::type_id::create("mon", this);
            if (get_is_active() == UVM_ACTIVE) begin
                sqr = vr_sequencer::type_id::create("sqr", this);
                drv = vr_driver::type_id::create("drv", this);
            end
        endfunction

        function void connect_phase(uvm_phase phase);
            if (get_is_active() == UVM_ACTIVE)
                drv.seq_item_port.connect(sqr.seq_item_export);
        endfunction
    endclass

    //--------------------------------------------------------------------------
    // 4-8. predictor (참조 모델) : 입력 txn → 기대 출력 txn
    //   pipe_stage 는 데이터를 바꾸지 않으므로 기대값 = 입력값.
    //   (덧셈기라면 여기서 a+b 를 계산. "DUT 기능의 소프트웨어 버전" 이 들어가는 자리)
    //   clone 하는 이유 : 입력 monitor 의 객체를 고치면 다른 구독자(coverage 등) 도 바뀐 값을 본다.
    //   bug_at : 학습용. n 번째 기대값의 bit0 을 뒤집어 scoreboard 가 잡는지 확인.
    //--------------------------------------------------------------------------
    class vr_predictor extends uvm_subscriber #(vr_txn);
        `uvm_component_utils(vr_predictor)
        uvm_analysis_port #(vr_txn) exp_ap;
        int bug_at = -1;
        int n_seen = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            exp_ap = new("exp_ap", this);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            void'(uvm_config_db#(int)::get(this, "", "bug_at", bug_at));
        endfunction

        function void write(vr_txn t);
            vr_txn e;
            if (!$cast(e, t.clone())) `uvm_fatal("CAST", "clone failed")
            if (n_seen == bug_at) e.data[0] = ~e.data[0];
            n_seen++;
            exp_ap.write(e);
        endfunction
    endclass

    //--------------------------------------------------------------------------
    // 4-9. scoreboard
    //
    //   (a) in-order : exp_q, act_q 두 큐. 어느 쪽이 먼저 와도 되게 양쪽 다 저장 후 비교.
    //       pipe_stage 는 exp 가 항상 먼저 오지만 (지연 1 사이클), 지연 0 인 DUT 나
    //       monitor 순서가 바뀌는 경우에도 안전하다.
    //   (b) out-of-order : key = data, 값 = 개수. 같은 data 가 두 번 나와도 개수로 처리.
    //       실제 DUT 는 key 를 AXI ID / tag 같은 "짝을 찾는 값" 으로 한다.
    //       단점 : 틀린 값이 와도 바로 알 수 없다 → 짝 없는 항목이 check_phase 에서 남는다.
    //
    //      | 방식          | 자료구조          | 오류 발견 시점   | 쓰는 곳                |
    //      |---------------|-------------------|------------------|------------------------|
    //      | in-order      | 큐 (push/pop)     | 즉시 (write 때)  | FIFO, 파이프라인       |
    //      | out-of-order  | 연관 배열 + 개수  | 끝(check_phase)  | AXI ID, 캐시, 스위치   |
    //--------------------------------------------------------------------------
    class vr_scoreboard extends uvm_scoreboard;
        `uvm_component_utils(vr_scoreboard)

        uvm_analysis_imp_exp #(vr_txn, vr_scoreboard) exp_imp;
        uvm_analysis_imp_act #(vr_txn, vr_scoreboard) act_imp;

        int ooo_mode = 0;

        vr_txn       exp_q[$];
        vr_txn       act_q[$];
        int unsigned exp_aa[bit [DW-1:0]];
        int unsigned act_aa[bit [DW-1:0]];

        int unsigned n_exp, n_act, n_match, n_mismatch;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            exp_imp = new("exp_imp", this);
            act_imp = new("act_imp", this);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            void'(uvm_config_db#(int)::get(this, "", "ooo_mode", ooo_mode));
        endfunction

        // 기대값 입구
        function void write_exp(vr_txn t);
            n_exp++;
            if (ooo_mode) ooo_put(t.data, exp_aa, act_aa);
            else begin
                exp_q.push_back(t);
                compare_inorder();
            end
        endfunction

        // 실제값 입구
        function void write_act(vr_txn t);
            n_act++;
            if (ooo_mode) ooo_put(t.data, act_aa, exp_aa);
            else begin
                act_q.push_back(t);
                compare_inorder();
            end
        endfunction

        function void compare_inorder();
            vr_txn e, a;
            while (exp_q.size() > 0 && act_q.size() > 0) begin
                e = exp_q.pop_front();
                a = act_q.pop_front();
                if (e.compare(a)) n_match++;
                else begin
                    n_mismatch++;
                    `uvm_error("SB_MISMATCH", $sformatf("exp(%s) act(%s)",
                               e.convert2string(), a.convert2string()))
                end
            end
        endfunction

        // 내 쪽(mine) 에 넣기 전에 상대 쪽(other) 에 짝이 있으면 지우고 match
        //   ref 인자 : 연관 배열을 복사하지 않고 원본을 고친다 (function 은 class 안이라 automatic)
        function void ooo_put(bit [DW-1:0] key,
                              ref int unsigned mine[bit [DW-1:0]],
                              ref int unsigned other[bit [DW-1:0]]);
            if (other.exists(key)) begin
                n_match++;
                if (other[key] == 1) other.delete(key);
                else                 other[key]--;
            end else if (mine.exists(key)) begin
                mine[key]++;
            end else begin
                mine[key] = 1;      // 없는 key 에 ++ 하면 툴에 따라 "읽기" 경고가 난다
            end
        endfunction

        // check_phase : run 이 끝난 뒤 "남은 것" 검사
        //   나쁜 예 : 이걸 빼면 DUT 가 출력을 하나도 안 내도 mismatch=0 이라 PASS 로 보인다.
        function void check_phase(uvm_phase phase);
            super.check_phase(phase);
            if (exp_q.size() != 0 || act_q.size() != 0)
                `uvm_error("SB_LEFTOVER", $sformatf("in-order leftover exp=%0d act=%0d",
                           exp_q.size(), act_q.size()))
            foreach (exp_aa[k])
                `uvm_error("SB_LEFTOVER", $sformatf("ooo exp 0x%02h x%0d not seen at output", k, exp_aa[k]))
            foreach (act_aa[k])
                `uvm_error("SB_LEFTOVER", $sformatf("ooo act 0x%02h x%0d unexpected", k, act_aa[k]))
        endfunction

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            `uvm_info("SB_REPORT", $sformatf("mode=%s exp=%0d act=%0d match=%0d mismatch=%0d",
                      ooo_mode ? "out-of-order" : "in-order", n_exp, n_act, n_match, n_mismatch), UVM_NONE)
        endfunction
    endclass

    //--------------------------------------------------------------------------
    // 4-10. coverage collector (uvm_subscriber)
    //   - covergroup 을 class 안에 두면 new() 에서 반드시 cg = new() (안 하면 null → sample 에서 죽음)
    //   - write 인자 이름은 uvm_subscriber 의 pure virtual write(T t) 와 같아야 한다 (t)
    //     → 멤버 이름은 cov_t 로 다르게 (같으면 인자가 가린다)
    //   - 무엇을 coverage 로 보나 : "검증 계획에서 꼭 봐야 한다고 정한 상황"
    //       cp_data  : 경계값(0, 최대) 과 구간
    //       cp_stall : backpressure 를 겪은 정도 (0 / 짧게 / 길게)
    //       cx       : "최대값이 길게 막힌 상황" 같은 조합
    //--------------------------------------------------------------------------
    class vr_cov extends uvm_subscriber #(vr_txn);
        `uvm_component_utils(vr_cov)
        vr_txn cov_t;

        covergroup cg;
            option.per_instance = 1;
            cp_data : coverpoint cov_t.data {
                bins zero = {0};
                bins low  = {[1        : QTR-1   ]};
                bins mid  = {[QTR      : MAXV-QTR]};
                bins high = {[MAXV-QTR+1 : MAXV-1]};
                bins max  = {MAXV};
            }
            cp_stall : coverpoint cov_t.stall {
                bins none  = {0};
                bins short = {[1:2]};
                bins long  = {[3:$]};
            }
            cx : cross cp_data, cp_stall;
        endgroup

        function new(string name, uvm_component parent);
            super.new(name, parent);
            cg = new();
        endfunction

        function void write(vr_txn t);
            cov_t = t;
            cg.sample();
        endfunction

        function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            // 값은 seed 에 따라 다르다. 40 개 랜덤이면 zero/max(각 1/256) 는 거의 안 나온다
            //   → cp_data 60% 근처가 흔함 = "coverage hole" → directed sequence 나 constraint 로 메운다
            `uvm_info("COV", $sformatf("total=%0.1f%% data=%0.1f%% stall=%0.1f%% cross=%0.1f%%",
                      cg.get_inst_coverage(), cg.cp_data.get_coverage(),
                      cg.cp_stall.get_coverage(), cg.cx.get_coverage()), UVM_NONE)
        endfunction
    endclass

    //--------------------------------------------------------------------------
    // 4-11. env : 연결도
    //
    //   in_agt.mon.ap ──▶ prd ──exp_ap──▶ sb.exp_imp
    //   out_agt.mon.ap ─┬────────────────▶ sb.act_imp
    //                   └────────────────▶ cov.analysis_export
    //   analysis port 는 1:N 방송이라 연결만 추가하면 구독자가 늘어난다.
    //--------------------------------------------------------------------------
    class vr_env extends uvm_env;
        `uvm_component_utils(vr_env)
        vr_agent        in_agt;
        vr_agent        out_agt;
        vr_ready_driver rdy_drv;
        vr_predictor    prd;
        vr_scoreboard   sb;
        vr_cov          cov;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            uvm_config_db#(uvm_active_passive_enum)::set(this, "out_agt", "is_active", UVM_PASSIVE);
            in_agt  = vr_agent::type_id::create("in_agt", this);
            out_agt = vr_agent::type_id::create("out_agt", this);
            rdy_drv = vr_ready_driver::type_id::create("rdy_drv", this);
            prd     = vr_predictor::type_id::create("prd", this);
            sb      = vr_scoreboard::type_id::create("sb", this);
            cov     = vr_cov::type_id::create("cov", this);
        endfunction

        function void connect_phase(uvm_phase phase);
            in_agt.mon.ap.connect(prd.analysis_export);
            prd.exp_ap.connect(sb.exp_imp);
            out_agt.mon.ap.connect(sb.act_imp);
            out_agt.mon.ap.connect(cov.analysis_export);
        endfunction
    endclass

    //--------------------------------------------------------------------------
    // 4-12. tests
    //   base : env 생성 + sequence 실행 + 최종 판정. 파생 test 는 config 만 바꾼다.
    //   종료 : sequence 가 끝나도 마지막 txn 은 아직 DUT 안에 있다 → 500ns(50 사이클) 더 기다림.
    //          50 사이클 연속 ready=0 일 확률 : ready 70% → 0.3^50 ≈ 7e-27, ready 30% → 0.7^50 ≈ 1.8e-8.
    //          그래도 남으면 check_phase 의 SB_LEFTOVER 가 잡는다 (조용히 PASS 되지 않음).
    //--------------------------------------------------------------------------
    class sb_base_test extends uvm_test;
        `uvm_component_utils(sb_base_test)
        vr_env       env;
        int unsigned num_items = 40;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env = vr_env::type_id::create("env", this);
        endfunction

        task run_phase(uvm_phase phase);
            vr_seq seq;
            phase.raise_objection(this);
            seq = vr_seq::type_id::create("seq");
            seq.num_items = num_items;
            seq.start(env.in_agt.sqr);
            #500ns;
            phase.drop_objection(this);
        endtask

        // report_phase 는 bottom-up → scoreboard/coverage 의 report 와 check_phase 에러가 이미 집계됨
        function void report_phase(uvm_phase phase);
            uvm_report_server svr;
            int unsigned      n_bad;
            super.report_phase(phase);
            svr   = uvm_report_server::get_server();
            n_bad = svr.get_severity_count(UVM_ERROR) + svr.get_severity_count(UVM_FATAL);
            if (n_bad == 0) `uvm_info("RESULT", $sformatf("[tb_top] PASS %s", get_type_name()), UVM_NONE)
            else            `uvm_info("RESULT", $sformatf("[tb_top] FAIL %s errors=%0d", get_type_name(), n_bad), UVM_NONE)
        endfunction
    endclass

    // 기대 출력 : SB_REPORT mode=in-order exp=40 act=40 match=40 mismatch=0 / [tb_top] PASS
    class sb_inorder_test extends sb_base_test;
        `uvm_component_utils(sb_inorder_test)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
    endclass

    // 기대 출력 : SB_REPORT mode=out-of-order exp=40 act=40 match=40 mismatch=0 / [tb_top] PASS
    //   ready 30% 로 backpressure 를 강하게 → cp_stall 의 long bin 이 잘 채워진다
    class sb_ooo_test extends sb_base_test;
        `uvm_component_utils(sb_ooo_test)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
        function void build_phase(uvm_phase phase);
            uvm_config_db#(int)::set(this, "env.sb",      "ooo_mode",  1);
            uvm_config_db#(int)::set(this, "env.rdy_drv", "ready_pct", 30);
            super.build_phase(phase);
        endfunction
    endclass

    // 일부러 FAIL : 6 번째(0 부터 5) 기대값을 망가뜨린다
    // 기대 출력 : UVM_ERROR [SB_MISMATCH] 1 번, match=39 mismatch=1, [tb_top] FAIL ... errors=1
    //   (out-of-order 모드였다면 즉시 mismatch 대신 check_phase 에서 보통 SB_LEFTOVER 2 번 :
    //    망가진 exp 1 개 + 짝 잃은 act 1 개. 같은 data 가 우연히 또 나오면 짝이 엇갈릴 수 있다)
    class sb_bug_test extends sb_base_test;
        `uvm_component_utils(sb_bug_test)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
        function void build_phase(uvm_phase phase);
            uvm_config_db#(int)::set(this, "env.prd", "bug_at", 5);
            super.build_phase(phase);
        endfunction
    endclass

endpackage


//------------------------------------------------------------------------------
// 5. tb_top : 클럭/리셋, interface 2 개, DUT, vif 등록, run_test
//   ★ import ex6_8_pkg::* 를 꼭 쓴다. top 에서 아무도 참조하지 않는 package 는
//     elaboration 에서 빠질 수 있다 → "test 'sb_inorder_test' not found" (factory 에 미등록)
//------------------------------------------------------------------------------
module tb_top;
    import uvm_pkg::*;
    import ex6_8_param_pkg::*;
    import ex6_8_pkg::*;

    logic clk = 1'b0;
    logic rst_n;

    vr_if u_in_if  (
    /*  input   */  .iCLK   (clk  ),
    /*  input   */  .iRST_N (rst_n)
    );
    vr_if u_out_if (
    /*  input   */  .iCLK   (clk  ),
    /*  input   */  .iRST_N (rst_n)
    );

    pipe_stage #(
        .WIDTH (DW)
    ) dut (
    /*  input   */  .iCLK   (clk           ),
    /*  input   */  .iRST_N (rst_n         ),
    /*  input   */  .iVALID (u_in_if.valid ),
    /*  input   */  .iDATA  (u_in_if.data  ),
    /*  output  */  .oREADY (u_in_if.ready ),
    /*  output  */  .oVALID (u_out_if.valid),
    /*  output  */  .oDATA  (u_out_if.data ),
    /*  input   */  .iREADY (u_out_if.ready)
    );

    //==========================================================================
    // 클럭 (10ns) / 리셋 (3 사이클 뒤 negedge 에서 해제)
    //==========================================================================
    always #5 clk = ~clk;

    initial begin
        rst_n = 1'b0;
        repeat (3) @(posedge clk);
        @(negedge clk) rst_n = 1'b1;
    end

    //==========================================================================
    // vif 등록 → run_test
    //   경로 "uvm_test_top.env.in_agt.*" : in_agt 아래 drv, mon 모두 해당
    //   set 은 run_test 전에 (build_phase 의 get 보다 먼저) 해야 한다.
    //   +UVM_TESTNAME 이 있으면 run_test 인자보다 우선한다.
    //==========================================================================
    initial begin
        uvm_config_db#(virtual vr_if)::set(null, "uvm_test_top.env.in_agt.*",  "vif", u_in_if);
        uvm_config_db#(virtual vr_if)::set(null, "uvm_test_top.env.out_agt.*", "vif", u_out_if);
        uvm_config_db#(virtual vr_if)::set(null, "uvm_test_top.env.rdy_drv",   "vif", u_out_if);
        run_test("sb_inorder_test");
    end

    //==========================================================================
    // 마지막 안전장치 (정상이면 2~3us 안에 끝난다)
    //==========================================================================
    initial begin
        #1ms;
        $display("[tb_top] TIMEOUT");
        $finish;
    end

    initial begin
        $dumpfile("tb6_8.vcd");
        $dumpvars(0, tb_top);
    end

endmodule
