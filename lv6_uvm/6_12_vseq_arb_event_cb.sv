//==============================================================================
// 파일 : 6_12_vseq_arb_event_cb.sv
// 주제 : [Lv.6 / 보충] virtual sequence, sequencer 중재(arbitration)·lock/grab,
//        uvm_event, uvm_callback
// 실행 : xrun -uvm 6_12_vseq_arb_event_cb.sv -top tb_top +UVM_TESTNAME=vs_test
//        xsim : xvlog -sv -L uvm 6_12_vseq_arb_event_cb.sv
//               xelab tb_top -L uvm -s tb_top
//               xsim tb_top -R --testplusarg UVM_TESTNAME=vs_test
//------------------------------------------------------------------------------
// 핵심 요약
//   - virtual sequence : 자기는 item 을 안 보내고, 여러 agent 의 sequence 를 순서/병렬로 지휘.
//       virtual sequencer(하위 sequencer 핸들 묶음) + `uvm_declare_p_sequencer 로 접근한다.
//   - 중재 : 한 sequencer 에 sequence 여럿이 동시에 item 을 요청하면 누구에게 줄지 정한다.
//       sqr.set_arbitration(UVM_SEQ_ARB_STRICT_FIFO);  seq.start(sqr, null, 우선순위);
//   - lock / grab : 한 sequence 가 sequencer 를 독점. grab 은 대기열 맨 앞으로 끼어든다.
//   - uvm_event : 컴포넌트끼리 이름으로 찾는 이벤트 + 데이터 전달. uvm_event_pool::get_global("이름")
//   - uvm_callback : 컴포넌트 코드 안에 "끼워 넣을 자리(hook)" 를 만들어 두고,
//       test 에서 객체 단위로 동작을 추가/제거. 에러 주입에 많이 쓴다.
//   - DUT 없이 시간만으로 도는 데모. driver 는 CYC 마다 item 하나를 받아 이름을 기록한다.
//==============================================================================
`timescale 1ns/1ps
`include "uvm_macros.svh"


//------------------------------------------------------------------------------
// 1. 개념 표
//
//   (1) 중재 방식 (uvm_sequencer_arb_mode)
//   | 방식                    | 동작                                                  |
//   |-------------------------|-------------------------------------------------------|
//   | UVM_SEQ_ARB_FIFO (기본) | 요청 순서대로. 우선순위 무시                          |
//   | UVM_SEQ_ARB_STRICT_FIFO | 우선순위 높은 것 먼저, 같으면 요청 순서               |
//   | UVM_SEQ_ARB_WEIGHTED    | 우선순위를 가중치로 랜덤                              |
//   | UVM_SEQ_ARB_RANDOM      | 우선순위 무시하고 랜덤                                |
//   | UVM_SEQ_ARB_STRICT_RANDOM | 가장 높은 우선순위들 중 랜덤                        |
//   | UVM_SEQ_ARB_USER        | user_priority_arbitration() 를 override 해서 직접     |
//   우선순위 : seq.start(sqr, parent, this_priority) 의 세 번째 인자. 기본 -1 → 100 으로 취급.
//
//   (2) lock vs grab
//   | 호출   | 언제 독점이 시작되나                           | 해제      |
//   |--------|------------------------------------------------|-----------|
//   | lock() | 대기열 "뒤에" 줄 서서 자기 차례가 오면          | unlock()  |
//   | grab() | 대기열 "맨 앞에" 끼어들어 다음 중재에서 바로    | ungrab()  |
//   독점 중에는 다른 sequence 의 요청이 막힌다 (자식 sequence 는 통과). 해제를 잊으면 영원히 멈춘다.
//   용도 : 인터럽트 서비스 sequence(grab), 여러 item 이 끊기면 안 되는 묶음 접근(lock).
//
//   (3) uvm_event vs SV event
//   | 항목            | SV event (-> / @)          | uvm_event                                 |
//   |-----------------|----------------------------|-------------------------------------------|
//   | 찾는 방법       | 핸들을 직접 넘겨야 함       | uvm_event_pool::get_global("이름") 어디서나 |
//   | 데이터          | 없음                        | trigger(obj) / get_trigger_data()         |
//   | 같은 시각 race  | .triggered 로 회피          | wait_ptrigger() (persistent)             |
//   | 상태            | 없음                        | is_on(), reset(), get_num_waiters() ...    |
//
//   (4) callback vs factory override
//   | 항목            | factory override (6-6)            | uvm_callback                         |
//   |-----------------|-----------------------------------|--------------------------------------|
//   | 바꾸는 단위     | 클래스 전체 (자식 클래스로 교체)   | 미리 만든 hook 지점의 동작만          |
//   | 적용 시점       | create 전 (build_phase)           | 실행 중 언제든 add / delete           |
//   | 여러 개 조합    | 한 번에 하나                       | 여러 callback 을 순서대로 쌓기        |
//   | 필요한 준비     | type_id::create 로 만들기          | `uvm_register_cb + `uvm_do_callbacks  |
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 2. 검증 클래스 package
//------------------------------------------------------------------------------
package ex6_12_pkg;
    import uvm_pkg::*;

    localparam time CYC = 10ns;     // driver 가 item 하나를 처리하는 주기

    //==========================================================================
    // 2-1. item / sequence
    //==========================================================================
    class vs_item extends uvm_sequence_item;
        `uvm_object_utils(vs_item)

        rand bit [7:0] data;
        string         tag;         // 누가 보낸 몇 번째 item 인가 (예 : "H0")

        function new(string name = "vs_item");
            super.new(name);
        endfunction

        virtual function string convert2string();
            return $sformatf("%s(%02h)", tag, data);
        endfunction
    endclass

    typedef uvm_sequencer #(vs_item) vs_sequencer;

    // prefix 로 이름 붙인 item 을 n 개 보내는 sequence
    class tag_seq extends uvm_sequence #(vs_item);
        `uvm_object_utils(tag_seq)

        string       prefix = "X";
        int unsigned n      = 3;

        function new(string name = "tag_seq");
            super.new(name);
        endfunction

        virtual task body();
            vs_item t;
            for (int i = 0; i < n; i++) begin
                t = vs_item::type_id::create($sformatf("%s%0d", prefix, i));
                start_item(t);                              // 중재가 여기서 일어난다
                if (!t.randomize()) `uvm_error("RAND", "randomize 실패")
                t.tag = $sformatf("%s%0d", prefix, i);
                finish_item(t);
            end
        endtask
    endclass

    // sequencer 를 독점하고 item 을 보내는 sequence (use_grab : 1 = grab, 0 = lock)
    class excl_seq extends tag_seq;
        `uvm_object_utils(excl_seq)

        bit use_grab = 1'b1;

        function new(string name = "excl_seq");
            super.new(name);
        endfunction

        virtual task body();
            if (use_grab) grab();                           // m_sequencer 를 독점
            else          lock();
            super.body();
            if (use_grab) ungrab();                         // 반드시 해제
            else          unlock();
        endtask
    endclass

    //==========================================================================
    // 2-2. callback 클래스 : hook 의 "모양" 을 정한다 (빈 기본 구현)
    //   callback 이 driver 타입을 인자로 쓰고, driver 는 callback 타입을 등록한다 → 서로 참조.
    //   typedef class 로 driver 를 먼저 "이름만" 선언해 두면 해결된다 (4-1 forward declaration).
    //==========================================================================
    typedef class vs_driver;

    class vs_drv_cb extends uvm_callback;
        `uvm_object_utils(vs_drv_cb)

        function new(string name = "vs_drv_cb");
            super.new(name);
        endfunction

        // driver 가 item 을 내보내기 직전에 불린다. 기본은 아무것도 안 함.
        virtual function void pre_drive(vs_driver drv, vs_item t);
        endfunction
    endclass

    // 실제 동작 : 짝수 번째 item 의 데이터를 뒤집고 tag 에 "*" 표시 (에러 주입 흉내)
    class flip_cb extends vs_drv_cb;
        `uvm_object_utils(flip_cb)

        int unsigned seen = 0;
        int unsigned hits = 0;

        function new(string name = "flip_cb");
            super.new(name);
        endfunction

        virtual function void pre_drive(vs_driver drv, vs_item t);
            seen++;
            if (seen % 2 == 0) begin
                t.data = ~t.data;
                t.tag  = {t.tag, "*"};
                hits++;
            end
        endfunction
    endclass

    //==========================================================================
    // 2-3. driver : CYC 마다 try_next_item. item 을 받으면
    //        ① callback hook 실행  ② log 기록  ③ uvm_event trigger  ④ item_done
    //   item_done 이 poll 시각에 일어나므로, 다음 poll(CYC 뒤) 전에 모든 sequence 의
    //   다음 요청이 대기열에 들어가 있다 → 중재 결과가 결정적(deterministic) 이다.
    //==========================================================================
    class vs_driver extends uvm_driver #(vs_item);
        `uvm_component_utils(vs_driver)
        `uvm_register_cb(vs_driver, vs_drv_cb)              // 이 클래스에 vs_drv_cb 를 붙일 수 있다

        string    log   [$];        // 받은 item 의 tag 순서
        time      t_log [$];        // 받은 시각
        uvm_event ev_item;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            // 이름으로 전역 pool 에서 가져온다 (없으면 만들어짐). 다른 쪽도 같은 이름이면 같은 객체.
            ev_item = uvm_event_pool::get_global({get_full_name(), ".item"});
        endfunction

        virtual task run_phase(uvm_phase phase);
            forever begin
                #(CYC);
                seq_item_port.try_next_item(req);
                if (req == null) continue;
                `uvm_do_callbacks(vs_driver, vs_drv_cb, pre_drive(this, req))
                log.push_back(req.tag);
                t_log.push_back($time);
                `uvm_info("DRV", req.convert2string(), UVM_MEDIUM)
                ev_item.trigger(req);                       // 기다리던 쪽에 item 을 데이터로 전달
                seq_item_port.item_done();
            end
        endtask
    endclass

    class vs_agent extends uvm_agent;
        `uvm_component_utils(vs_agent)

        vs_sequencer sqr;
        vs_driver    drv;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            sqr = vs_sequencer::type_id::create("sqr", this);
            drv = vs_driver::type_id::create("drv", this);
        endfunction

        virtual function void connect_phase(uvm_phase phase);
            drv.seq_item_port.connect(sqr.seq_item_export);
        endfunction
    endclass

    //==========================================================================
    // 2-4. virtual sequencer : 하위 sequencer 핸들만 들고 있는 sequencer
    //   item 을 처리하지 않으므로 driver 와 연결하지 않는다. env 가 핸들을 채운다.
    //==========================================================================
    class vs_vsequencer extends uvm_sequencer;
        `uvm_component_utils(vs_vsequencer)

        vs_sequencer sqr_a;
        vs_sequencer sqr_b;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
    endclass

    //==========================================================================
    // 2-5. virtual sequence (방법 1) : virtual sequencer 위에서 돈다
    //   `uvm_declare_p_sequencer(T) : p_sequencer 라는 T 타입 핸들을 만들고
    //    start 할 때 m_sequencer 를 T 로 $cast 해 준다 (타입이 틀리면 fatal).
    //   child.start(하위 sequencer, this) : 두 번째 인자 this = 부모 sequence
    //==========================================================================
    class top_vseq extends uvm_sequence;
        `uvm_object_utils(top_vseq)
        `uvm_declare_p_sequencer(vs_vsequencer)

        function new(string name = "top_vseq");
            super.new(name);
        endfunction

        virtual task body();
            tag_seq pa, pb, sa, sb;
            pa = tag_seq::type_id::create("pa");  pa.prefix = "A";
            pb = tag_seq::type_id::create("pb");  pb.prefix = "B";
            sa = tag_seq::type_id::create("sa");  sa.prefix = "a";
            sb = tag_seq::type_id::create("sb");  sb.prefix = "b";

            // (1) 병렬 : 두 버스에 동시에 트래픽
            fork
                pa.start(p_sequencer.sqr_a, this);
                pb.start(p_sequencer.sqr_b, this);
            join

            // (2) 순차 : A 쪽 설정이 끝난 다음 B 쪽 시작 (예 : 레지스터 설정 → 데이터 전송)
            sa.start(p_sequencer.sqr_a, this);
            sb.start(p_sequencer.sqr_b, this);
        endtask
    endclass

    //==========================================================================
    // 2-6. virtual sequence (방법 2) : virtual sequencer 없이 핸들을 직접 받는다
    //   test 가 sqr_a/sqr_b 를 채우고 start(null). 구조는 단순하지만 test 가 계층을 알아야 한다.
    //   | 방법                    | 장점                         | 단점                          |
    //   |-------------------------|------------------------------|-------------------------------|
    //   | 1. virtual sequencer    | 계층 정보가 env 한 곳에      | 클래스 하나 더                |
    //   | 2. 핸들 직접            | 간단                         | test/sequence 가 env 계층에 의존 |
    //==========================================================================
    class top_vseq_nosqr extends uvm_sequence;
        `uvm_object_utils(top_vseq_nosqr)

        vs_sequencer sqr_a;
        vs_sequencer sqr_b;

        function new(string name = "top_vseq_nosqr");
            super.new(name);
        endfunction

        virtual task body();
            tag_seq p, q;
            p = tag_seq::type_id::create("p");  p.prefix = "P";  p.n = 1;
            q = tag_seq::type_id::create("q");  q.prefix = "Q";  q.n = 1;
            fork
                p.start(sqr_a, this);
                q.start(sqr_b, this);
            join
        endtask
    endclass

    //==========================================================================
    // 2-7. env
    //==========================================================================
    class vs_env extends uvm_env;
        `uvm_component_utils(vs_env)

        vs_agent      agt_a;
        vs_agent      agt_b;
        vs_vsequencer vsqr;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            agt_a = vs_agent::type_id::create("agt_a", this);
            agt_b = vs_agent::type_id::create("agt_b", this);
            vsqr  = vs_vsequencer::type_id::create("vsqr", this);
        endfunction

        virtual function void connect_phase(uvm_phase phase);
            vsqr.sqr_a = agt_a.sqr;
            vsqr.sqr_b = agt_b.sqr;
        endfunction
    endclass

    //==========================================================================
    // 2-8. test : 데모 4 개를 차례로
    //   각 데모는 align() 으로 poll 시각(CYC 의 배수) 을 피해서 시작한다.
    //   (poll 과 같은 시각에 요청하면 같은 시각 안의 실행 순서에 따라 결과가 바뀔 수 있다)
    //==========================================================================
    class vs_test extends uvm_test;
        `uvm_component_utils(vs_test)

        vs_env       env;
        int unsigned n_chk = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env = vs_env::type_id::create("env", this);
        endfunction

        //----------------------------------------------------------------------
        // 헬퍼
        //----------------------------------------------------------------------
        function void chk_s(string tag, string got, string expv);
            n_chk++;
            if (got != expv) `uvm_error("CHK", $sformatf("%s : got=\"%s\" exp=\"%s\"", tag, got, expv))
            else             `uvm_info ("CHK", $sformatf("%s = \"%s\"", tag, got), UVM_LOW)
        endfunction

        function void chk_b(string tag, bit cond);
            n_chk++;
            if (!cond) `uvm_error("CHK", {tag, " : 거짓"})
            else       `uvm_info ("CHK", {tag, " : OK"}, UVM_LOW)
        endfunction

        function string join_log(string q [$]);
            string s = "";
            foreach (q[i]) s = (i == 0) ? q[i] : {s, " ", q[i]};
            return s;
        endfunction

        function bit has_prefix(string s, string p);
            return (s.len() >= p.len()) && (s.substr(0, p.len() - 1) == p);
        endfunction

        function int first_idx(string q [$], string p);
            foreach (q[i]) if (has_prefix(q[i], p)) return i;
            return -1;
        endfunction

        function int count_prefix(string q [$], string p);
            int c = 0;
            foreach (q[i]) if (has_prefix(q[i], p)) c++;
            return c;
        endfunction

        // prefix 로 시작하는 n 개가 끊기지 않고 붙어 있나
        function bit adjacent(string q [$], string p, int n);
            int s = first_idx(q, p);
            if (s < 0 || s + n > q.size()) return 1'b0;
            for (int i = s; i < s + n; i++) if (!has_prefix(q[i], p)) return 1'b0;
            return 1'b1;
        endfunction

        function tag_seq mk_seq(string p, int unsigned n);
            tag_seq s;
            s        = tag_seq::type_id::create({"seq_", p});
            s.prefix = p;
            s.n      = n;
            return s;
        endfunction

        function void clear_logs();
            env.agt_a.drv.log.delete();
            env.agt_a.drv.t_log.delete();
            env.agt_b.drv.log.delete();
            env.agt_b.drv.t_log.delete();
        endfunction

        task align();
            #(CYC / 2);
        endtask

        //----------------------------------------------------------------------
        // 데모 1 : virtual sequence
        //----------------------------------------------------------------------
        task demo_vseq();
            top_vseq       vseq;
            top_vseq_nosqr vseq2;
            vs_driver      da;
            vs_driver      db;
            da = env.agt_a.drv;
            db = env.agt_b.drv;

            align();
            clear_logs();
            vseq = top_vseq::type_id::create("vseq");
            vseq.start(env.vsqr);                           // virtual sequencer 위에서
            chk_s("vseq A log", join_log(da.log), "A0 A1 A2 a0 a1 a2");
            chk_s("vseq B log", join_log(db.log), "B0 B1 B2 b0 b1 b2");
            chk_b("병렬 : A0 와 B0 가 같은 시각", da.t_log[0] == db.t_log[0]);
            chk_b("순차 : a2 가 끝난 뒤에 b0",   da.t_log[5] <  db.t_log[3]);

            align();
            vseq2       = top_vseq_nosqr::type_id::create("vseq2");
            vseq2.sqr_a = env.agt_a.sqr;                    // 방법 2 : 핸들 직접
            vseq2.sqr_b = env.agt_b.sqr;
            vseq2.start(null);
            chk_s("vseq2 A 마지막", da.log[$], "P0");
            chk_s("vseq2 B 마지막", db.log[$], "Q0");
        endtask

        //----------------------------------------------------------------------
        // 데모 2 : 중재. 우선순위 300 / 200 / 100 인 sequence 3 개를 같은 sequencer 에 동시에
        //   FIFO        : 우선순위 무시, 돌아가며 → 예 : H0 M0 L0 H1 M1 L1 H2 M2 L2
        //                 (처음 순서는 fork 안 프로세스 실행 순서라 툴마다 다를 수 있다)
        //   STRICT_FIFO : 높은 것부터 → H0 H1 H2 M0 M1 M2 L0 L1 L2
        //----------------------------------------------------------------------
        task demo_arb();
            vs_sequencer sqr;
            vs_driver    drv;
            tag_seq      h, m, l;
            sqr = env.agt_a.sqr;
            drv = env.agt_a.drv;

            // (a) FIFO (기본)
            align();
            clear_logs();
            sqr.set_arbitration(UVM_SEQ_ARB_FIFO);
            h = mk_seq("H", 3);
            m = mk_seq("M", 3);
            l = mk_seq("L", 3);
            fork
                h.start(sqr, null, 300);
                m.start(sqr, null, 200);
                l.start(sqr, null, 100);
            join
            `uvm_info("ARB", {"FIFO        : ", join_log(drv.log)}, UVM_LOW)
            chk_b("FIFO : 처음 세 개가 서로 다른 sequence",
                  drv.log.size() >= 3 &&
                  drv.log[0].substr(0, 0) != drv.log[1].substr(0, 0) &&
                  drv.log[1].substr(0, 0) != drv.log[2].substr(0, 0) &&
                  drv.log[0].substr(0, 0) != drv.log[2].substr(0, 0));

            // (b) STRICT_FIFO
            align();
            clear_logs();
            sqr.set_arbitration(UVM_SEQ_ARB_STRICT_FIFO);
            h = mk_seq("H", 3);
            m = mk_seq("M", 3);
            l = mk_seq("L", 3);
            fork
                h.start(sqr, null, 300);
                m.start(sqr, null, 200);
                l.start(sqr, null, 100);
            join
            `uvm_info("ARB", {"STRICT_FIFO : ", join_log(drv.log)}, UVM_LOW)
            chk_s("STRICT_FIFO 순서", join_log(drv.log), "H0 H1 H2 M0 M1 M2 L0 L1 L2");

            sqr.set_arbitration(UVM_SEQ_ARB_FIFO);          // 원래대로
        endtask

        //----------------------------------------------------------------------
        // 데모 3 : grab / lock. 배경 sequence(B 8 개) 가 도는 중간에 독점 sequence 가 들어온다.
        //   시작 t0 = poll 사이 시각. t0 + 2 CYC 에 독점 요청 (B1 과 B2 사이)
        //     grab : 대기 중인 B2 요청을 앞지른다 → 예 : B0 B1 G0 G1 B2 ...   (G0 위치 2)
        //     lock : B2 요청 뒤에 줄 선다         → 예 : B0 B1 B2 K0 K1 B3 ... (K0 위치 3)
        //   위치 숫자는 UVM 구현에 따라 ±1 다를 수 있어 정보로만 출력. 검사는 "끊기지 않음" 만.
        //----------------------------------------------------------------------
        task demo_excl();
            vs_sequencer sqr;
            vs_driver    drv;
            tag_seq      bg;
            excl_seq     ex;
            sqr = env.agt_a.sqr;
            drv = env.agt_a.drv;

            // (a) grab
            align();
            clear_logs();
            bg          = mk_seq("B", 8);
            ex          = excl_seq::type_id::create("ex_grab");
            ex.prefix   = "G";
            ex.n        = 2;
            ex.use_grab = 1'b1;
            fork
                bg.start(sqr);
                begin
                    #(2 * CYC);
                    ex.start(sqr);
                end
            join
            `uvm_info("EXCL", $sformatf("grab : %s  (G0 위치 %0d, 예상 2)",
                      join_log(drv.log), first_idx(drv.log, "G")), UVM_LOW)
            chk_b("grab : G0 G1 이 끊기지 않음", adjacent(drv.log, "G", 2));
            chk_b("grab : 배경 B 8 개 모두 처리", count_prefix(drv.log, "B") == 8);

            // (b) lock
            align();
            clear_logs();
            bg          = mk_seq("B", 8);
            ex          = excl_seq::type_id::create("ex_lock");
            ex.prefix   = "K";
            ex.n        = 2;
            ex.use_grab = 1'b0;
            fork
                bg.start(sqr);
                begin
                    #(2 * CYC);
                    ex.start(sqr);
                end
            join
            `uvm_info("EXCL", $sformatf("lock : %s  (K0 위치 %0d, 예상 3)",
                      join_log(drv.log), first_idx(drv.log, "K")), UVM_LOW)
            chk_b("lock : K0 K1 이 끊기지 않음", adjacent(drv.log, "K", 2));
            chk_b("lock : 배경 B 8 개 모두 처리", count_prefix(drv.log, "B") == 8);
        endtask

        //----------------------------------------------------------------------
        // 데모 4 : uvm_callback + uvm_event
        //   uvm_callbacks #(T, CB)::add(객체, cb)    : 그 객체에만 붙인다 (null 이면 T 타입 전부)
        //   uvm_callbacks #(T, CB)::delete(객체, cb) : 실행 중 떼어 낸다
        //   wait_trigger()     : "지금부터" 다음 trigger 까지 대기 (이미 지난 trigger 는 못 봄)
        //   wait_ptrigger()    : 같은 시각에 이미 trigger 됐으면 바로 통과 (race 회피)
        //   get_trigger_data() : trigger(obj) 로 넘긴 객체 (uvm_object 라서 $cast 필요)
        //----------------------------------------------------------------------
        task demo_cb_event();
            vs_driver  drv;
            tag_seq    cs;
            flip_cb    cb;
            uvm_event  ev;
            uvm_object obj;
            vs_item    it;
            drv = env.agt_a.drv;

            align();
            clear_logs();
            cb = flip_cb::type_id::create("cb");
            uvm_callbacks #(vs_driver, vs_drv_cb)::add(drv, cb);
            ev = uvm_event_pool::get_global({drv.get_full_name(), ".item"});   // driver 와 같은 이름

            cs = mk_seq("C", 4);
            fork
                begin
                    ev.wait_trigger();
                    obj = ev.get_trigger_data();
                    if (!$cast(it, obj)) `uvm_error("CAST", "trigger data 가 vs_item 이 아님")
                end
                cs.start(env.agt_a.sqr);
            join
            chk_s("event 로 받은 첫 item", (it == null) ? "null" : it.tag, "C0");
            chk_s("callback 적용 log", join_log(drv.log), "C0 C1* C2 C3*");
            chk_b("callback hits == 2", cb.hits == 2);

            // 떼어 낸 뒤에는 원래 동작
            uvm_callbacks #(vs_driver, vs_drv_cb)::delete(drv, cb);
            align();
            clear_logs();
            cs = mk_seq("D", 2);
            cs.start(env.agt_a.sqr);
            chk_s("callback 제거 후 log", join_log(drv.log), "D0 D1");
        endtask

        virtual task run_phase(uvm_phase phase);
            phase.raise_objection(this);
            demo_vseq();
            demo_arb();
            demo_excl();
            demo_cb_event();
            #(CYC);
            phase.drop_objection(this);
        endtask

        virtual function void report_phase(uvm_phase phase);
            uvm_report_server svr;
            int               n_err;
            svr   = uvm_report_server::get_server();
            n_err = svr.get_severity_count(UVM_ERROR) + svr.get_severity_count(UVM_FATAL);
            if (n_err == 0) $display("[tb_top] PASS  test=%s checks=%0d", get_type_name(), n_chk);
            else            $display("[tb_top] FAIL  test=%s errors=%0d checks=%0d", get_type_name(), n_err, n_chk);
            // 기대 : [tb_top] PASS  test=vs_test checks=16
        endfunction
    endclass

endpackage


//------------------------------------------------------------------------------
// 3. tb_top : DUT 없이 test 만 돌린다
//------------------------------------------------------------------------------
module tb_top;
    import uvm_pkg::*;
    import ex6_12_pkg::*;

    initial begin
        run_test("vs_test");
    end

    //==========================================================================
    // TIMEOUT watchdog
    //==========================================================================
    initial begin
        #100us;
        $display("[tb_top] TIMEOUT");
        $finish;
    end

endmodule


//------------------------------------------------------------------------------
// 4. 정리 / 실무 메모
//
//   | 하고 싶은 것                               | 쓰는 것                                    |
//   |--------------------------------------------|--------------------------------------------|
//   | 여러 agent 를 시나리오 순서로 지휘         | virtual sequence (+ virtual sequencer)     |
//   | 한 sequencer 에서 우선순위대로             | set_arbitration(STRICT_FIFO) + start(.., 우선순위) |
//   | 인터럽트 처리처럼 즉시 끼어들기            | grab / ungrab                              |
//   | 여러 item 을 끊김 없이                      | lock / unlock                              |
//   | 컴포넌트 사이 신호 + 데이터                | uvm_event_pool::get_global                 |
//   | 특정 인스턴스에만 에러 주입                | uvm_callback (add/delete)                  |
//
//   - virtual sequence 안에서 하위 sequence 를 start 할 때 parent(this) 를 넘기면
//     부모의 우선순위·lock 이 자식에게 이어지고, 로그 계층 이름도 깔끔해진다.
//   - lock/grab 을 건 sequence 가 에러로 중간에 끝나면 해제가 안 될 수 있다 →
//     body 를 짧게 유지하고, kill 될 수 있는 경우 sequencer.stop_sequences() 로 정리.
//   - uvm_event 를 남발하면 누가 trigger 하는지 추적이 어려워진다. 같은 일은 TLM(analysis port)
//     으로 하는 편이 구조가 드러난다. 리셋·phase 맞추기 같은 "신호" 용도에 쓴다.
//------------------------------------------------------------------------------
