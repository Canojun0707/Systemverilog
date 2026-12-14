//==============================================================================
// 파일 : 6_7_tlm.sv
// 주제 : [Lv.6 / 6-7] TLM 통신 — analysis port/export/imp, imp_decl, analysis fifo, put/get
// 실행 : xrun -uvm 6_7_tlm.sv -top tb_top +UVM_TESTNAME=tlm_test
//        xsim : xvlog -sv -L uvm 6_7_tlm.sv
//               xelab tb_top -L uvm -s tb_top
//               xsim tb_top -R --testplusarg UVM_TESTNAME=tlm_test
//------------------------------------------------------------------------------
// 핵심 요약
//   - TLM = 컴포넌트끼리 "신호" 대신 "트랜잭션 객체" 를 함수/태스크 호출로 주고받는 것.
//   - 3 종류 끝점
//       port   : 호출하는 쪽 (요구, "나는 put 을 부를 거야")
//       export : 중계 (계층 경계를 넘길 때. 자기 구현은 없음)
//       imp    : 구현하는 쪽 (실제 write/put/get 함수가 있는 컴포넌트)
//   - 연결 방향 : port → (port) → (export) → imp.  connect 는 항상 "호출하는 쪽.connect(받는 쪽)".
//   - analysis port : write() 함수 하나. 0 개 이상 연결 가능, 전부에게 방송(broadcast). 블록 안 함.
//   - put/get port  : 1 : 1. blocking(task) / nonblocking(try_*, can_* 함수) 두 종류.
//   - uvm_tlm_fifo / uvm_tlm_analysis_fifo : 생산자와 소비자 사이 버퍼 (속도 차이 흡수).
//   - driver.seq_item_port → sequencer.seq_item_export 도 같은 TLM pull 연결이다.
//   - DUT 없이 클래스만으로 돈다. 시간은 #지연으로 만든다.
//==============================================================================
`timescale 1ns/1ps
`include "uvm_macros.svh"


//------------------------------------------------------------------------------
// 1. 연결 규칙 표 (connect 는 부모 컴포넌트의 connect_phase 에서)
//
//   | 호출                          | 의미                         | 예                                 |
//   |-------------------------------|------------------------------|------------------------------------|
//   | 자식 port.connect(부모 port)   | 위로 올려 보내기              | src.ap.connect(up_ap)              |
//   | port.connect(export)          | 옆(형제) 으로 보내기           | up_ap.connect(sub_w.aexp)          |
//   | port.connect(imp)             | 옆으로 바로 구현체에          | up_ap.connect(sub_b.imp)           |
//   | 부모 export.connect(자식 export/imp) | 아래로 내려 보내기     | aexp.connect(leaf.imp)             |
//
//   그림 (A 절 데모)
//     [src_wrap]                          [env]                       [sub_wrap]
//       src.ap(port) ──► up_ap(port) ──┬──► sub_a.analysis_export(imp)
//                                      ├──► sub_b.imp(imp)
//                                      └──► sub_w.aexp(export) ──► leaf.imp(imp)
//
//   나쁜 예
//     (a) imp.connect(port) 처럼 방향을 거꾸로 → 컴파일은 되지만 connect_phase 에서 UVM_ERROR
//         ("Cannot call an imp port's connect method") — imp 는 connect 를 부를 수 없다.
//     (b) put_port 를 연결 안 함 → end_of_elaboration 에서
//         "connection count of 0 does not meet required minimum of 1" 에러.
//         (analysis port 만 0 개 연결이 허용된다 — 구독자가 없어도 되니까)
//     (c) 구독자가 write 로 받은 객체를 수정 → 같은 핸들을 받은 다른 구독자도 바뀐 값을 본다.
//         수정이 필요하면 $cast(my, t.clone()) 로 복사본을 만든다.
//------------------------------------------------------------------------------


package ex6_7_pkg;
    import uvm_pkg::*;

    localparam int DW = 8;

    //==========================================================================
    // 2. 트랜잭션
    //==========================================================================
    class tlm_pkt extends uvm_sequence_item;
        int          id;
        bit [DW-1:0] data;

        `uvm_object_utils_begin(tlm_pkt)
            `uvm_field_int(id,   UVM_ALL_ON)
            `uvm_field_int(data, UVM_ALL_ON)
        `uvm_object_utils_end

        function new(string name = "tlm_pkt");
            super.new(name);
        endfunction

        virtual function string convert2string();
            return $sformatf("id=%0d data=%h", id, data);
        endfunction

        // 편의 생성 함수 (factory 로 만들고 필드 채움)
        static function tlm_pkt mk(int id, bit [DW-1:0] data);
            tlm_pkt p;
            p      = tlm_pkt::type_id::create("p");
            p.id   = id;
            p.data = data;
            return p;
        endfunction
    endclass

    //==========================================================================
    // 3. analysis 생산자
    //   ap.write(p) : 연결된 모든 imp 의 write(p) 를 차례로 부른다 (함수 → 시간 0, 블록 없음).
    //   monitor 가 쓰는 포트가 바로 이것 — 구독자(scoreboard, coverage) 가 몇 개든 monitor 는 모른다.
    //==========================================================================
    class pkt_source extends uvm_component;
        `uvm_component_utils(pkt_source)

        uvm_analysis_port #(tlm_pkt) ap;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            ap = new("ap", this);
        endfunction

        function void send(int id, bit [DW-1:0] data);
            tlm_pkt p;
            p = tlm_pkt::mk(id, data);
            `uvm_info("SRC", {"write ", p.convert2string()}, UVM_LOW)
            ap.write(p);
        endfunction
    endclass

    // 자식 port → 부모 port : 계층 밖으로 올려 보내기 (agent 의 ap 가 monitor.ap 를 올리는 패턴)
    class src_wrap extends uvm_component;
        `uvm_component_utils(src_wrap)

        uvm_analysis_port #(tlm_pkt) up_ap;
        pkt_source                   src;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            up_ap = new("up_ap", this);
            src   = pkt_source::type_id::create("src", this);
        endfunction

        virtual function void connect_phase(uvm_phase phase);
            src.ap.connect(up_ap);
        endfunction
    endclass

    //==========================================================================
    // 4. analysis 구독자 3 가지
    //   (1) uvm_subscriber #(T) : analysis_export(실체는 imp) 하나 + pure virtual write(T t)
    //       → write 만 구현하면 끝. 입력이 하나뿐인 coverage collector 에 딱 맞다.
    //   (2) uvm_analysis_imp #(T, 구현클래스) 를 직접 선언 + write 구현
    //   (3) export 로 한 번 중계 → 안쪽 자식의 imp (계층 안으로 내려 보내기)
    //   override 하는 write 의 인자 이름은 부모와 같게 (t). virtual 메서드는 이름까지 맞아야 한다.
    //==========================================================================
    class pkt_logger extends uvm_subscriber #(tlm_pkt);
        `uvm_component_utils(pkt_logger)

        int unsigned cnt = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void write(tlm_pkt t);
            cnt++;
            `uvm_info("SUB", {"got ", t.convert2string()}, UVM_LOW)
        endfunction
    endclass

    class pkt_imp_sub extends uvm_component;
        `uvm_component_utils(pkt_imp_sub)

        uvm_analysis_imp #(tlm_pkt, pkt_imp_sub) imp;
        int unsigned                             cnt = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            imp = new("imp", this);         // 두 번째 인자 = write 를 구현한 객체 (this)
        endfunction

        function void write(tlm_pkt t);
            cnt++;
            `uvm_info("SUB", {"got ", t.convert2string()}, UVM_LOW)
        endfunction
    endclass

    class sub_wrap extends uvm_component;
        `uvm_component_utils(sub_wrap)

        uvm_analysis_export #(tlm_pkt) aexp;
        pkt_imp_sub                    leaf;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            aexp = new("aexp", this);
            leaf = pkt_imp_sub::type_id::create("leaf", this);
        endfunction

        virtual function void connect_phase(uvm_phase phase);
            aexp.connect(leaf.imp);         // 부모 export → 자식 imp
        endfunction
    endclass

    //==========================================================================
    // 5. 입력이 둘인 scoreboard : `uvm_analysis_imp_decl
    //   uvm_analysis_imp 는 항상 "write" 라는 이름의 함수를 부른다.
    //   imp 를 두 개 두면 둘 다 write 를 부르니 어느 쪽에서 왔는지 구별이 안 된다.
    //   → `uvm_analysis_imp_decl(_exp) 가 uvm_analysis_imp_exp 클래스를 새로 만들고,
    //     그 imp 는 write_exp() 를 부른다. (_act 도 같음)
    //   매크로는 클래스 "밖" (package 영역) 에, 사용하는 클래스보다 먼저 둔다.
    //
    //   도착 순서가 섞여도 되게 양쪽에 큐를 둔다 : 상대 큐에 있으면 바로 비교, 없으면 자기 큐에 대기.
    //==========================================================================
    `uvm_analysis_imp_decl(_exp)
    `uvm_analysis_imp_decl(_act)

    class pair_sb extends uvm_component;
        `uvm_component_utils(pair_sb)

        uvm_analysis_imp_exp #(tlm_pkt, pair_sb) exp_imp;
        uvm_analysis_imp_act #(tlm_pkt, pair_sb) act_imp;
        tlm_pkt                                  exp_q[$];
        tlm_pkt                                  act_q[$];
        int unsigned                             match_cnt = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            exp_imp = new("exp_imp", this);
            act_imp = new("act_imp", this);
        endfunction

        function void write_exp(tlm_pkt t);
            if (act_q.size() != 0) check_pair(t, act_q.pop_front());
            else                   exp_q.push_back(t);
        endfunction

        function void write_act(tlm_pkt t);
            if (exp_q.size() != 0) check_pair(exp_q.pop_front(), t);
            else                   act_q.push_back(t);
        endfunction

        // 이름을 compare 로 하면 uvm_object::compare 와 겹친다 → check_pair
        function void check_pair(tlm_pkt e, tlm_pkt a);
            if (a.compare(e)) begin
                match_cnt++;
                `uvm_info("SB", {"match ", a.convert2string()}, UVM_LOW)
            end else begin
                `uvm_error("SB", {"mismatch exp ", e.convert2string(), " act ", a.convert2string()})
            end
        endfunction

        virtual function void check_phase(uvm_phase phase);
            if (exp_q.size() != 0 || act_q.size() != 0)
                `uvm_error("SB", $sformatf("짝 없는 항목 exp=%0d act=%0d", exp_q.size(), act_q.size()))
        endfunction
    endclass

    class dual_source extends uvm_component;
        `uvm_component_utils(dual_source)

        uvm_analysis_port #(tlm_pkt) exp_ap;    // 보통 참조 모델(predictor) 출력
        uvm_analysis_port #(tlm_pkt) act_ap;    // 보통 출력 쪽 monitor

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            exp_ap = new("exp_ap", this);
            act_ap = new("act_ap", this);
        endfunction

        function void send_exp(int id, bit [DW-1:0] data); exp_ap.write(tlm_pkt::mk(id, data)); endfunction
        function void send_act(int id, bit [DW-1:0] data); act_ap.write(tlm_pkt::mk(id, data)); endfunction
    endclass

    //==========================================================================
    // 6. uvm_tlm_analysis_fifo : analysis(push, 함수) 를 get(pull, 태스크) 로 바꿔 주는 버퍼
    //   - analysis_export 로 write 를 받아 무한 크기 큐에 쌓는다 (write 는 절대 블록 안 함).
    //   - 소비자는 자기 속도로 get (비었으면 기다림) / try_get (비었으면 0) 한다.
    //   - scoreboard 가 시간을 써서(태스크) 비교해야 할 때 쓰는 표준 패턴.
    //   주의 : 무한 크기라 소비자가 안 꺼내면 메모리가 계속 늘어난다. check_phase 에서 used()==0 확인.
    //==========================================================================
    class afifo_consumer extends uvm_component;
        `uvm_component_utils(afifo_consumer)

        uvm_tlm_analysis_fifo #(tlm_pkt) afifo;
        int unsigned                     got_cnt = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            afifo = new("afifo", this);
        endfunction

        task drain(int n, int gap_ns);
            tlm_pkt p;
            repeat (n) begin
                #(gap_ns);
                afifo.get(p);
                got_cnt++;
                `uvm_info("AFIFO", {"get ", p.convert2string()}, UVM_LOW)
            end
            if (!afifo.try_get(p)) `uvm_info("AFIFO", "try_get → 0 (비었음, 기다리지 않음)", UVM_LOW)
        endtask
    endclass

    //==========================================================================
    // 7. put / get port (1 : 1)
    //   | 포트                         | 메서드                       | 성격                    |
    //   |------------------------------|------------------------------|-------------------------|
    //   | uvm_blocking_put_port        | task put(t)                  | 받아 줄 때까지 기다림    |
    //   | uvm_nonblocking_put_port     | function try_put(t), can_put | 즉시 1/0 리턴           |
    //   | uvm_put_port                 | 위 둘 다                     |                         |
    //   | uvm_blocking_get_port        | task get(t)                  | 줄 게 생길 때까지 기다림 |
    //   | uvm_nonblocking_get_port     | function try_get(t), can_get | 즉시 1/0 리턴           |
    //   | uvm_get_port                 | 위 둘 다                     |                         |
    //
    //   (a) port → uvm_tlm_fifo(size N) → port : 생산자/소비자가 각자 port 만 가진다. 버퍼가 차면 put 이 블록.
    //   (b) port → imp 직접 : put 을 부르면 "받는 쪽의 put 태스크" 가 호출자 스레드에서 실행된다.
    //       받는 쪽이 #3 을 쓰면 호출자도 3ns 멈춘다. 버퍼 없음.
    //==========================================================================
    class put_producer extends uvm_component;
        `uvm_component_utils(put_producer)

        uvm_blocking_put_port #(tlm_pkt) put_port;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            put_port = new("put_port", this);
        endfunction

        task run_puts(int n, int base_id);
            tlm_pkt p;
            for (int i = 0; i < n; i++) begin
                p = tlm_pkt::mk(base_id + i, DW'(base_id + i));
                put_port.put(p);
                `uvm_info("PUT", {"put 완료 ", p.convert2string()}, UVM_LOW)
            end
        endtask
    endclass

    class get_consumer extends uvm_component;
        `uvm_component_utils(get_consumer)

        uvm_blocking_get_port #(tlm_pkt) get_port;
        int unsigned                     got_cnt = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            get_port = new("get_port", this);
        endfunction

        task run_gets(int n, int gap_ns);
            tlm_pkt p;
            repeat (n) begin
                #(gap_ns);                  // 소비자가 느림 → fifo 가 차서 생산자가 기다린다
                get_port.get(p);
                got_cnt++;
                `uvm_info("GET", {"get ", p.convert2string()}, UVM_LOW)
            end
        endtask
    endclass

    class put_target extends uvm_component;
        `uvm_component_utils(put_target)

        uvm_blocking_put_imp #(tlm_pkt, put_target) put_imp;
        int unsigned                                got_cnt = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            put_imp = new("put_imp", this);
        endfunction

        task put(tlm_pkt t);                // imp 가 부르는 구현 : 이름이 반드시 put
            #3;                             // 처리 시간 → 호출자(put_producer) 도 같이 멈춤
            got_cnt++;
            `uvm_info("TGT", {"처리 완료 ", t.convert2string()}, UVM_LOW)
        endtask
    endclass

    class nb_producer extends uvm_component;
        `uvm_component_utils(nb_producer)

        uvm_nonblocking_put_port #(tlm_pkt) nb_put_port;
        int unsigned                        ok_cnt = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            nb_put_port = new("nb_put_port", this);
        endfunction

        function void try_three();
            bit ok;
            for (int i = 0; i < 3; i++) begin
                ok = nb_put_port.try_put(tlm_pkt::mk(200 + i, DW'(i)));
                if (ok) ok_cnt++;
                `uvm_info("NBPUT", $sformatf("try_put id=%0d → %0b", 200 + i, ok), UVM_LOW)
            end
            `uvm_info("NBPUT", $sformatf("can_put → %0b", nb_put_port.can_put()), UVM_LOW)
        endfunction
    endclass

    class nb_consumer extends uvm_component;
        `uvm_component_utils(nb_consumer)

        uvm_nonblocking_get_port #(tlm_pkt) nb_get_port;
        int unsigned                        ok_cnt = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            nb_get_port = new("nb_get_port", this);
        endfunction

        function void try_three();
            tlm_pkt p;
            bit     ok;
            for (int i = 0; i < 3; i++) begin
                ok = nb_get_port.try_get(p);
                if (ok) begin
                    ok_cnt++;
                    `uvm_info("NBGET", {"try_get → 1 ", p.convert2string()}, UVM_LOW)
                end else begin
                    `uvm_info("NBGET", "try_get → 0", UVM_LOW)
                end
            end
        endfunction
    endclass

    //==========================================================================
    // 8. seq_item_port / seq_item_export : driver 와 sequencer 사이도 TLM 이다
    //
    //   driver.seq_item_port      : uvm_seq_item_pull_port #(REQ, RSP)   ← port (호출하는 쪽)
    //   sequencer.seq_item_export : uvm_seq_item_pull_imp  #(REQ, RSP, ..) ← 이름은 export 지만 실체는 imp
    //   연결 : drv.seq_item_port.connect(sqr.seq_item_export);   (port → imp, 형제끼리)
    //
    //   | driver 호출        | sequence 쪽에서 풀리는 곳              |
    //   |--------------------|----------------------------------------|
    //   | get_next_item(req) | start_item 의 grant → finish_item 이 item 을 넘김 |
    //   | item_done()        | finish_item 리턴                        |
    //   | try_next_item(req) | item 이 없으면 바로 null                 |
    //   pull 방식 : driver 가 "준비됐을 때" 당겨 간다 → DUT 속도에 맞춰 자극이 나간다.
    //   (반대로 generator 가 mailbox 로 밀어 넣던 Lv.4 구조는 push 방식)
    //==========================================================================
    typedef uvm_sequencer #(tlm_pkt) pkt_sequencer;

    class pkt_driver extends uvm_driver #(tlm_pkt);
        `uvm_component_utils(pkt_driver)

        int unsigned done_cnt = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual task run_phase(uvm_phase phase);
            forever begin
                seq_item_port.get_next_item(req);
                #10;                                    // DUT 구동에 걸리는 시간 흉내
                done_cnt++;
                `uvm_info("DRV", {"구동 끝 ", req.convert2string()}, UVM_LOW)
                seq_item_port.item_done();
            end
        endtask
    endclass

    class pkt_seq extends uvm_sequence #(tlm_pkt);
        `uvm_object_utils(pkt_seq)

        function new(string name = "pkt_seq");
            super.new(name);
        endfunction

        virtual task body();
            for (int i = 0; i < 3; i++) begin
                req = tlm_pkt::type_id::create("req");
                start_item(req);
                req.id   = 100 + i;
                req.data = DW'(8'hC0 + i);
                finish_item(req);
                `uvm_info("SEQ", $sformatf("finish_item 리턴 id=%0d", req.id), UVM_LOW)
            end
        endtask
    endclass

    //==========================================================================
    // 9. env : 생성(build) 과 연결(connect) 을 한 곳에
    //==========================================================================
    class tlm_env extends uvm_env;
        `uvm_component_utils(tlm_env)

        // A. broadcast
        src_wrap                 sw;
        pkt_logger               sub_a;
        pkt_imp_sub              sub_b;
        sub_wrap                 sub_w;
        // B. imp_decl
        dual_source              dsrc;
        pair_sb                  sb;
        // C. analysis fifo
        pkt_source               asrc;
        afifo_consumer           acons;
        // D. put/get
        put_producer             pp;
        get_consumer             gc;
        uvm_tlm_fifo #(tlm_pkt)  pg_fifo;
        put_producer             dp;
        put_target               tgt;
        // E. nonblocking
        nb_producer              nbp;
        nb_consumer              nbc;
        uvm_tlm_fifo #(tlm_pkt)  nb_fifo;
        // F. seq_item
        pkt_sequencer            sqr;
        pkt_driver               drv;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            sw      = src_wrap::type_id::create("sw",    this);
            sub_a   = pkt_logger::type_id::create("sub_a", this);
            sub_b   = pkt_imp_sub::type_id::create("sub_b", this);
            sub_w   = sub_wrap::type_id::create("sub_w", this);
            dsrc    = dual_source::type_id::create("dsrc",  this);
            sb      = pair_sb::type_id::create("sb",    this);
            asrc    = pkt_source::type_id::create("asrc",  this);
            acons   = afifo_consumer::type_id::create("acons", this);
            pp      = put_producer::type_id::create("pp",    this);
            gc      = get_consumer::type_id::create("gc",    this);
            dp      = put_producer::type_id::create("dp",    this);
            tgt     = put_target::type_id::create("tgt",   this);
            nbp     = nb_producer::type_id::create("nbp",   this);
            nbc     = nb_consumer::type_id::create("nbc",   this);
            sqr     = pkt_sequencer::type_id::create("sqr",   this);
            drv     = pkt_driver::type_id::create("drv",   this);
            pg_fifo = new("pg_fifo", this, 2);      // 크기 2 (0 이면 무제한)
            nb_fifo = new("nb_fifo", this, 2);
        endfunction

        virtual function void connect_phase(uvm_phase phase);
            // A : 한 port 에 셋 연결 → broadcast
            sw.up_ap.connect(sub_a.analysis_export);
            sw.up_ap.connect(sub_b.imp);
            sw.up_ap.connect(sub_w.aexp);
            // B
            dsrc.exp_ap.connect(sb.exp_imp);
            dsrc.act_ap.connect(sb.act_imp);
            // C
            asrc.ap.connect(acons.afifo.analysis_export);
            // D
            pp.put_port.connect(pg_fifo.put_export);
            gc.get_port.connect(pg_fifo.get_export);
            dp.put_port.connect(tgt.put_imp);
            // E
            nbp.nb_put_port.connect(nb_fifo.put_export);
            nbc.nb_get_port.connect(nb_fifo.get_export);
            // F
            drv.seq_item_port.connect(sqr.seq_item_export);
        endfunction
    endclass

    //==========================================================================
    // 10. test : 데모를 시간 순서대로 실행하고 개수를 검사
    //   예상 로그 (시간은 ns, 메시지 앞의 경로/파일 정보는 생략)
    //   A @0   : SRC write id=0 data=10 → sub_a, sub_b, sub_w.leaf 가 각각 got id=0 data=10
    //            SRC write id=1 data=11 → 위와 같이 3 번
    //            구독자 호출 순서는 UVM 구현상 imp 의 full name 사전순 (sub_a → sub_b → sub_w.leaf).
    //            순서에 의존하는 코드를 짜면 안 된다.
    //   B @10  : match id=0, (act1 이 먼저 와서 대기) match id=1, match id=2
    //   C @20  : SRC write id=0..2 (data=a0..a2), used()=3
    //            @25 get id=0, @30 get id=1, @35 get id=2, @35 try_get → 0
    //   D @40  : put 완료 id=0, put 완료 id=1           (fifo 2 칸 꽉 참, id=2 put 블록)
    //            @50 get id=0, put 완료 id=2
    //            @60 get id=1, put 완료 id=3
    //            @70 get id=2, put 완료 id=4
    //            @80 get id=3,  @90 get id=4
    //            @93 처리 완료 id=50 → put 완료 id=50   (imp 직접 : 호출자도 3ns 멈춤)
    //   E @100 : try_put id=200 → 1, id=201 → 1, id=202 → 0, can_put → 0
    //            try_get → 1 id=200, try_get → 1 id=201, try_get → 0
    //   F @110 구동 끝 id=100 → finish_item 리턴 id=100
    //     @120 id=101, @130 id=102
    //   끝 @140 : [tb_top] PASS
    //==========================================================================
    class tlm_test extends uvm_test;
        `uvm_component_utils(tlm_test)

        tlm_env env;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env = tlm_env::type_id::create("env", this);
        endfunction

        virtual function void end_of_elaboration_phase(uvm_phase phase);
            uvm_root::get().print_topology();
        endfunction

        virtual task run_phase(uvm_phase phase);
            pkt_seq seq;
            phase.raise_objection(this);

            `uvm_info("TEST", "---- A. analysis broadcast ----", UVM_LOW)
            env.sw.src.send(0, 8'h10);
            env.sw.src.send(1, 8'h11);
            #10;

            `uvm_info("TEST", "---- B. imp_decl 두 입력 scoreboard ----", UVM_LOW)
            env.dsrc.send_exp(0, 8'h20);
            env.dsrc.send_act(0, 8'h20);
            env.dsrc.send_act(1, 8'h21);        // 실제 값이 먼저 도착
            env.dsrc.send_exp(1, 8'h21);
            env.dsrc.send_exp(2, 8'h22);
            env.dsrc.send_act(2, 8'h22);
            #10;

            `uvm_info("TEST", "---- C. uvm_tlm_analysis_fifo ----", UVM_LOW)
            for (int i = 0; i < 3; i++) env.asrc.send(i, DW'(8'hA0 + i));
            `uvm_info("TEST", $sformatf("afifo.used()=%0d", env.acons.afifo.used()), UVM_LOW)   // 3
            env.acons.drain(3, 5);
            #5;

            `uvm_info("TEST", "---- D. blocking put/get + uvm_tlm_fifo(2) ----", UVM_LOW)
            fork
                env.pp.run_puts(5, 0);
                env.gc.run_gets(5, 10);
            join
            env.dp.run_puts(1, 50);             // port → imp 직접
            #7;

            `uvm_info("TEST", "---- E. nonblocking try_put/try_get ----", UVM_LOW)
            env.nbp.try_three();
            env.nbc.try_three();

            `uvm_info("TEST", "---- F. seq_item_port ↔ seq_item_export ----", UVM_LOW)
            seq = pkt_seq::type_id::create("seq");
            seq.start(env.sqr);
            #10;

            phase.drop_objection(this);
        endtask

        virtual function void check_phase(uvm_phase phase);
            chk("sub_a",     env.sub_a.cnt,      2);
            chk("sub_b",     env.sub_b.cnt,      2);
            chk("leaf",      env.sub_w.leaf.cnt, 2);
            chk("sb.match",  env.sb.match_cnt,   3);
            chk("afifo get", env.acons.got_cnt,  3);
            chk("gc get",    env.gc.got_cnt,     5);
            chk("tgt put",   env.tgt.got_cnt,    1);
            chk("nb put ok", env.nbp.ok_cnt,     2);
            chk("nb get ok", env.nbc.ok_cnt,     2);
            chk("drv done",  env.drv.done_cnt,   3);
        endfunction

        function void chk(string what, int unsigned got, int unsigned exp);
            if (got != exp) `uvm_error("CHK", $sformatf("%s : got=%0d exp=%0d", what, got, exp))
        endfunction

        virtual function void report_phase(uvm_phase phase);
            uvm_report_server svr;
            int               n_err;
            svr   = uvm_report_server::get_server();
            n_err = svr.get_severity_count(UVM_ERROR) + svr.get_severity_count(UVM_FATAL);
            if (n_err == 0) $display("[tb_top] PASS  tlm_test : 10 checks");     // [tb_top] PASS  tlm_test : 10 checks
            else            $display("[tb_top] FAIL  tlm_test : errors=%0d", n_err);
        endfunction
    endclass

endpackage


//------------------------------------------------------------------------------
// 11. tb_top : DUT 없음. run_test 만 부른다.
//------------------------------------------------------------------------------
module tb_top;
    import uvm_pkg::*;
    import ex6_7_pkg::*;

    initial begin
        run_test("tlm_test");
    end

    //==========================================================================
    // TIMEOUT watchdog (정상이라면 140ns 에 끝난다)
    //==========================================================================
    initial begin
        #10us;
        $display("[tb_top] TIMEOUT");
        $finish;
    end

endmodule
