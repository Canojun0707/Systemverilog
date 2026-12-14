//==============================================================================
// 파일 : 6_4_driver_monitor_agent.sv
// 주제 : [Lv.6 / 6-4] driver, monitor, agent
// 실행 : xrun -uvm 6_4_driver_monitor_agent.sv -top tb_top +UVM_TESTNAME=vr_test
//        (xsim) xvlog -sv -L uvm 6_4_driver_monitor_agent.sv
//               xelab tb_top -L uvm -s tb_top
//               xsim tb_top -R --testplusarg UVM_TESTNAME=vr_test
//------------------------------------------------------------------------------
// 핵심 요약
//   - driver  : item → 핀. seq_item_port.get_next_item(req) → 구동 → item_done()
//   - monitor : 핀 → item. 핀만 보고 transaction 을 "복원" 해서 analysis_port.write(t)
//   - agent   : sequencer + driver + monitor 묶음. is_active 로 ACTIVE / PASSIVE 결정
//               (PASSIVE = monitor 만. 남이 구동하는 버스를 관찰할 때)
//   - virtual interface 는 tb_top 에서 uvm_config_db 로 넣고, driver/monitor 가 build_phase 에서 꺼낸다.
//   - build 는 위→아래(top-down), connect 는 아래→위(bottom-up) 순서로 실행된다.
//   - race 회피 : driver 는 negedge 에서 구동, monitor 는 posedge 에서 "에지 직전 값" 을 샘플.
//   - DUT : lv2 의 pipe_stage (valid/ready 1 단). 입력쪽 agent 는 ACTIVE, 출력쪽 agent 는 PASSIVE.
//==============================================================================
`timescale 1ns/1ps


//------------------------------------------------------------------------------
// 1. 구조
//
//   uvm_test_top (vr_test)
//    └─ env (vr_env)
//        ├─ in_agt  (vr_agent, ACTIVE)  ── u_in_if  ──▶ DUT 입력 (iVALID/iDATA, oREADY)
//        │    ├─ sqr  (uvm_sequencer)
//        │    ├─ drv  (vr_driver)    : valid/data 구동
//        │    └─ mon  (vr_monitor)   : 전송(valid && ready) 관찰
//        ├─ out_agt (vr_agent, PASSIVE) ── u_out_if ──▶ DUT 출력 (oVALID/oDATA, iREADY)
//        │    └─ mon  (vr_monitor)   : 관찰만 (ready 는 tb_top 이 랜덤 구동)
//        ├─ in_log  (vr_logger)  ◀── in_agt.ap
//        └─ out_log (vr_logger)  ◀── out_agt.ap
//
//   같은 agent 클래스를 두 번 쓴다 : 설정(is_active)과 연결된 interface 만 다르다.
//   → 이것이 agent 를 만드는 이유 (재사용 단위 = 인터페이스 하나).
//
//   | is_active   | 만드는 것                | 용도                                     |
//   |-------------|--------------------------|------------------------------------------|
//   | UVM_ACTIVE  | sequencer + driver + mon | TB 가 그 버스를 구동 (블록 레벨 검증)     |
//   | UVM_PASSIVE | monitor 만               | DUT/다른 블록이 구동하는 버스 관찰,      |
//   |             |                          | SoC 레벨에서 내부 버스 재사용            |
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 2. DUT : lv2_rtl/2_8_pipeline_valid_ready.sv 에서 복사 (pipe_stage)
//   oREADY = !valid_q || iREADY  (조합). 받을 수 있을 때만 valid_q/data_q 갱신.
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

    assign oREADY = !valid_q || iREADY;     // ★ 조합 경로 : iREADY → oREADY

    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) begin
            valid_q <= 1'b0;
            data_q  <= '0;
        end else if (oREADY) begin          // 받을 수 있을 때만 갱신
            valid_q <= iVALID;              // 새 값이 없으면 비워진다
            if (iVALID) data_q <= iDATA;
        end
    end

    assign oVALID = valid_q;
    assign oDATA  = data_q;
endmodule


//------------------------------------------------------------------------------
// 3. interface : valid/ready 버스 한 개
//   - 클래스(driver/monitor) 는 모듈 계층에 직접 접근할 수 없다.
//     → "virtual vr_if" 라는 handle 로 interface 인스턴스를 가리킨다.
//   - 파라미터가 있는 interface 는 virtual 타입도 같은 파라미터여야 한다.
//     여기서는 기본값(DW=8) 만 쓴다 : virtual vr_if == virtual vr_if #(8)
//   - clocking block 을 넣어 구동/샘플 시점을 고정하는 방법도 많이 쓴다.
//     이 파일은 Lv.1~2 와 같은 "negedge 구동 / posedge 샘플" 규칙을 그대로 쓴다.
//------------------------------------------------------------------------------
interface vr_if #(
    parameter int DW = 8
) (
    input logic iCLK,
    input logic iRST_N
);
    logic          valid;
    logic          ready;
    logic [DW-1:0] data;
endinterface


//------------------------------------------------------------------------------
// 4. package
//------------------------------------------------------------------------------
package ex6_4_pkg;
    import uvm_pkg::*;
    `include "uvm_macros.svh"

    //--------------------------------------------------------------------------
    // 4-1. transaction
    //   data        : 요청 (rand, compare 대상)
    //   delay       : driver 가 valid 를 올리기 전에 쉬는 사이클 (제어 노브, 비교 제외)
    //   wait_cycles : monitor 가 관찰한 "valid=1 인데 ready=0" 사이클 수 (관찰 정보, 비교 제외)
    //--------------------------------------------------------------------------
    class vr_txn extends uvm_sequence_item;
        rand bit [7:0]     data;
        rand int unsigned  delay;
        int unsigned       wait_cycles;

        constraint c_delay { delay dist { 0 := 6, [1:3] :/ 4 }; }

        `uvm_object_utils(vr_txn)

        function new(string name = "vr_txn");
            super.new(name);
        endfunction

        virtual function void do_copy(uvm_object rhs);
            vr_txn rhs_;
            if (!$cast(rhs_, rhs)) begin
                `uvm_fatal("DO_COPY", "rhs 가 vr_txn 이 아님")
            end
            super.do_copy(rhs);
            data        = rhs_.data;
            delay       = rhs_.delay;
            wait_cycles = rhs_.wait_cycles;
        endfunction

        virtual function bit do_compare(uvm_object rhs, uvm_comparer comparer);
            vr_txn rhs_;
            if (!$cast(rhs_, rhs)) return 1'b0;
            return super.do_compare(rhs, comparer) && (data == rhs_.data);
        endfunction

        virtual function string convert2string();
            return $sformatf("data=%02h delay=%0d wait=%0d", data, delay, wait_cycles);
        endfunction
    endclass

    typedef uvm_sequencer #(vr_txn) vr_sequencer;

    //--------------------------------------------------------------------------
    // 4-2. sequence : num 개를 명시적 4 단계로 보낸다 (6-3 과 같은 방식)
    //--------------------------------------------------------------------------
    class vr_seq extends uvm_sequence #(vr_txn);
        `uvm_object_utils(vr_seq)

        rand int unsigned num;
        constraint c_num { num inside {[1:50]}; }

        function new(string name = "vr_seq");
            super.new(name);
        endfunction

        virtual task body();
            vr_txn tx;
            repeat (num) begin
                tx = vr_txn::type_id::create("tx");
                start_item(tx);
                if (!tx.randomize()) begin
                    `uvm_fatal("RAND", "vr_txn randomize 실패")
                end
                finish_item(tx);
            end
        endtask
    endclass


    //--------------------------------------------------------------------------
    // 4-3. driver
    //
    //   기본 골격
    //     forever begin
    //         seq_item_port.get_next_item(req);    // item 올 때까지 블록
    //         drive_item(req);                     // 핀 구동 (시간 소비)
    //         seq_item_port.item_done();           // sequence 의 finish_item 을 풀어 줌
    //     end
    //
    //   drive_item 타이밍 (negedge 에서 구동, posedge 에서 전송 판정)
    //     - negedge : valid=1, data=D  (delay 가 있으면 그만큼 negedge 를 더 기다림)
    //     - posedge : ready 를 "에지 직전 값" 으로 봄. 1 이면 이 에지에서 전송 성립
    //                 0 이면 valid/data 를 그대로 두고 다음 posedge 를 다시 봄 (valid/ready 규칙 2)
    //     - 전송된 posedge 에서 valid <= 0 (nonblocking)
    //         · 다음 item 이 바로 오면 다음 negedge 에 다시 valid=1 → posedge 기준으로는 끊김 없음
    //         · 다음 item 이 없으면 valid=0 으로 남는다 → 같은 데이터가 두 번 전송되는 일 없음
    //
    //       posedge  :   e0      e1      e2      e3      e4
    //       valid    :  1(D0)   1(D1)   1(D1)   0       1(D2)     (D2 는 delay=1)
    //       ready    :   1       0       1       x       1
    //       전송     :   D0      .       D1      .       D2
    //
    //   나쁜 예 : 전송 후 valid 를 내리지 않고 바로 get_next_item 에서 블록
    //     → sequence 가 끝났는데 valid=1, data=D1 이 계속 남아 DUT 가 D1 을 매 사이클 다시 받는다.
    //   나쁜 예 : posedge 에서 blocking 으로 valid = 0
    //     → 같은 posedge 에서 DUT always_ff 와 순서 경쟁 (DUT 가 0 을 볼 수도 있음).
    //       nonblocking(<=) 이면 DUT 가 샘플한 뒤(NBA 영역)에 바뀌므로 안전.
    //--------------------------------------------------------------------------
    class vr_driver extends uvm_driver #(vr_txn);
        `uvm_component_utils(vr_driver)

        virtual vr_if vif;
        int unsigned  item_cnt = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        // vif 는 build_phase 에서 꺼낸다. 없으면 즉시 fatal (나중에 null 접근으로 죽는 것보다 낫다)
        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db #(virtual vr_if)::get(this, "", "vif", vif)) begin
                `uvm_fatal("NOVIF", {"vif 가 없음 : ", get_full_name()})
            end
        endfunction

        virtual task run_phase(uvm_phase phase);
            vif.valid = 1'b0;
            vif.data  = '0;
            wait (vif.iRST_N === 1'b1);
            forever begin
                seq_item_port.get_next_item(req);
                drive_item(req);
                item_cnt++;
                seq_item_port.item_done();
            end
        endtask

        task drive_item(input vr_txn t);
            @(negedge vif.iCLK);
            repeat (t.delay) @(negedge vif.iCLK);   // valid=0 인 쉬는 사이클
            vif.valid = 1'b1;
            vif.data  = t.data;
            @(posedge vif.iCLK);
            while (vif.ready !== 1'b1) @(posedge vif.iCLK);
            vif.valid <= 1'b0;                      // 이 에지에서 전송 완료
        endtask
    endclass


    //--------------------------------------------------------------------------
    // 4-4. monitor
    //   - 매 posedge 에 에지 직전 값을 본다.
    //       valid && !ready → 기다리는 중 (stall_cnt++)
    //       valid &&  ready → 전송 1 개 : 새 객체를 만들어 ap.write(t)
    //   - 매번 "새 객체" 를 만드는 이유 : write 는 handle 을 넘긴다.
    //     같은 객체를 재사용하면 subscriber 가 큐에 넣어 둔 값이 다음 전송에서 덮어써진다.
    //   - monitor 는 구동하지 않는다 (vif 에 쓰기 금지). PASSIVE agent 에서도 그대로 동작해야 하니까.
    //   - analysis_port.write 는 function (시간 소비 없음). 연결된 곳이 0 개여도, 여러 개여도 된다.
    //--------------------------------------------------------------------------
    class vr_monitor extends uvm_monitor;
        `uvm_component_utils(vr_monitor)

        virtual vr_if               vif;
        uvm_analysis_port #(vr_txn) ap;
        int unsigned                stall_cnt = 0;
        int unsigned                obs_cnt   = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            ap = new("ap", this);
            if (!uvm_config_db #(virtual vr_if)::get(this, "", "vif", vif)) begin
                `uvm_fatal("NOVIF", {"vif 가 없음 : ", get_full_name()})
            end
        endfunction

        virtual task run_phase(uvm_phase phase);
            vr_txn t;
            forever begin
                @(posedge vif.iCLK);
                if (vif.iRST_N !== 1'b1) begin
                    stall_cnt = 0;
                end else if (vif.valid === 1'b1 && vif.ready !== 1'b1) begin
                    stall_cnt++;
                end else if (vif.valid === 1'b1 && vif.ready === 1'b1) begin
                    t             = vr_txn::type_id::create("t");
                    t.data        = vif.data;
                    t.wait_cycles = stall_cnt;
                    stall_cnt     = 0;
                    obs_cnt++;
                    // 메시지 머리에 컴포넌트 경로가 붙어서 in/out 구분이 된다
                    `uvm_info("MON", $sformatf("#%0d %s", obs_cnt, t.convert2string()), UVM_MEDIUM)
                    ap.write(t);
                end
            end
        endtask
    endclass


    //--------------------------------------------------------------------------
    // 4-5. agent
    //   build_phase
    //     - super.build_phase 가 config_db 에서 "is_active" 를 읽어 온다 (기본 UVM_ACTIVE).
    //     - get_is_active() 로 판단해서 sqr/drv 를 만들지 정한다. monitor 는 항상 만든다.
    //   connect_phase
    //     - ap = mon.ap : agent 바깥에 monitor 의 port 를 그대로 노출 (handle 복사).
    //       build_phase 에서 하면 안 된다 → 그때는 mon 의 build_phase 가 아직 안 돌아서 mon.ap == null.
    //       connect 는 bottom-up 이라 agent connect 가 env connect 보다 먼저 → env 가 쓸 때는 이미 채워짐.
    //     - ACTIVE 일 때만 drv.seq_item_port ↔ sqr.seq_item_export 연결.
    //--------------------------------------------------------------------------
    class vr_agent extends uvm_agent;
        `uvm_component_utils(vr_agent)

        vr_sequencer                sqr;
        vr_driver                   drv;
        vr_monitor                  mon;
        uvm_analysis_port #(vr_txn) ap;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            mon = vr_monitor::type_id::create("mon", this);
            if (get_is_active() == UVM_ACTIVE) begin
                sqr = vr_sequencer::type_id::create("sqr", this);
                drv = vr_driver::type_id::create("drv", this);
            end
        endfunction

        virtual function void connect_phase(uvm_phase phase);
            ap = mon.ap;
            if (get_is_active() == UVM_ACTIVE) begin
                drv.seq_item_port.connect(sqr.seq_item_export);
            end
        endfunction
    endclass


    //--------------------------------------------------------------------------
    // 4-6. logger : monitor 가 보낸 item 을 큐에 모아 두는 subscriber
    //   uvm_subscriber #(T) = analysis_export 1 개 + write(T t) 를 구현하면 끝.
    //   (scoreboard/coverage 는 6-8 에서. 여기서는 "모아 두기" 만)
    //--------------------------------------------------------------------------
    class vr_logger extends uvm_subscriber #(vr_txn);
        `uvm_component_utils(vr_logger)

        vr_txn q [$];

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void write(vr_txn t);
            q.push_back(t);
        endfunction
    endclass


    //--------------------------------------------------------------------------
    // 4-7. env
    //   - out_agt 를 PASSIVE 로 : 자식 create 전에 config_db 에 넣는다.
    //     (set 의 경로는 "this 기준 상대 경로" = "out_agt")
    //   - check_phase : 입력쪽 전송 순서 == 출력쪽 전송 순서 인지 (pipe_stage 는 값을 그대로 통과)
    //--------------------------------------------------------------------------
    class vr_env extends uvm_env;
        `uvm_component_utils(vr_env)

        vr_agent     in_agt;
        vr_agent     out_agt;
        vr_logger    in_log;
        vr_logger    out_log;
        int unsigned chk_cnt = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            uvm_config_db #(uvm_active_passive_enum)::set(this, "in_agt",  "is_active", UVM_ACTIVE);
            uvm_config_db #(uvm_active_passive_enum)::set(this, "out_agt", "is_active", UVM_PASSIVE);
            in_agt  = vr_agent::type_id::create("in_agt",  this);
            out_agt = vr_agent::type_id::create("out_agt", this);
            in_log  = vr_logger::type_id::create("in_log",  this);
            out_log = vr_logger::type_id::create("out_log", this);
        endfunction

        virtual function void connect_phase(uvm_phase phase);
            in_agt.ap.connect(in_log.analysis_export);
            out_agt.ap.connect(out_log.analysis_export);
        endfunction

        virtual function void check_phase(uvm_phase phase);
            int n;
            chk_cnt++;
            if (in_log.q.size() != out_log.q.size()) begin
                `uvm_error("CHK", $sformatf("개수 다름 in=%0d out=%0d", in_log.q.size(), out_log.q.size()))
            end
            n = (in_log.q.size() < out_log.q.size()) ? in_log.q.size() : out_log.q.size();
            for (int i = 0; i < n; i++) begin
                chk_cnt++;
                if (!out_log.q[i].compare(in_log.q[i])) begin
                    `uvm_error("CHK", $sformatf("#%0d in=%s out=%s", i,
                               in_log.q[i].convert2string(), out_log.q[i].convert2string()))
                end
            end
        endfunction
    endclass


    //--------------------------------------------------------------------------
    // 4-8. test
    //   - end_of_elaboration_phase : 계층 출력 (in_agt 에는 sqr/drv/mon, out_agt 에는 mon 만)
    //   - run_phase : objection → sequence 20 개 → 출력쪽이 20 개 받을 때까지 대기 → drop
    //     입력 전송이 끝나도 마지막 데이터는 DUT 안에 있다. 바로 drop 하면 출력 1 개를 놓친다.
    //     (대안 : phase.get_objection().set_drain_time(this, 100ns) — 시간으로 여유를 줌)
    //--------------------------------------------------------------------------
    class vr_test extends uvm_test;
        `uvm_component_utils(vr_test)

        vr_env env;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env = vr_env::type_id::create("env", this);
        endfunction

        virtual function void end_of_elaboration_phase(uvm_phase phase);
            uvm_root::get().print_topology();
        endfunction

        virtual task run_phase(uvm_phase phase);
            vr_seq seq;
            phase.raise_objection(this, "vr_test 시작");

            seq = vr_seq::type_id::create("seq");
            if (!seq.randomize() with { num == 20; }) begin
                `uvm_fatal("RAND", "vr_seq randomize 실패")
            end
            seq.start(env.in_agt.sqr);

            // 출력 모니터가 다 받을 때까지 (멈추면 tb_top watchdog 이 끝낸다)
            while (env.out_log.q.size() < seq.num) #10ns;
            #20ns;

            phase.drop_objection(this, "vr_test 끝");
        endtask

        virtual function void report_phase(uvm_phase phase);
            uvm_report_server svr;
            int               n_err;
            svr   = uvm_report_server::get_server();
            n_err = svr.get_severity_count(UVM_ERROR) + svr.get_severity_count(UVM_FATAL);
            $display("[ex6_4] drv=%0d in_mon=%0d out_mon=%0d",
                     env.in_agt.drv.item_cnt, env.in_agt.mon.obs_cnt, env.out_agt.mon.obs_cnt);
                                                    // [ex6_4] drv=20 in_mon=20 out_mon=20
            if (n_err == 0) $display("[ex6_4] PASS  checks=%0d", env.chk_cnt);   // checks=21
            else            $display("[ex6_4] FAIL  errors=%0d checks=%0d", n_err, env.chk_cnt);
        endfunction
    endclass

endpackage


//------------------------------------------------------------------------------
// 5. tb_top
//   - 클럭/리셋, interface 2 개, DUT, downstream ready 랜덤 구동 (PASSIVE 쪽은 TB 가 안 함)
//   - config_db set 은 run_test "전에" (같은 initial 안에서 먼저) 해야 build_phase 에서 보인다.
//     경로 "uvm_test_top.env.in_agt.*" : in_agt 아래 모든 컴포넌트(drv, mon) 에 보임.
//   - 기대 출력 (wait/delay 값, 출력 순서의 시각은 seed 의존)
//       UVM_INFO <파일>(<줄>) @ <시각>: uvm_test_top.env.in_agt.mon [MON] #1 data=.. delay=0 wait=..
//       UVM_INFO <파일>(<줄>) @ <시각>: uvm_test_top.env.out_agt.mon [MON] #1 data=.. (같은 data, 1 사이클 이상 뒤)
//       (monitor 가 만든 item 은 delay 를 모르므로 항상 delay=0 으로 찍힌다)
//       ...
//       [ex6_4] drv=20 in_mon=20 out_mon=20
//       [ex6_4] PASS  checks=21
//------------------------------------------------------------------------------
module tb_top;
    import uvm_pkg::*;
    import ex6_4_pkg::*;

    logic clk = 1'b0;
    logic rst_n;

    //==========================================================================
    // interface 인스턴스
    //==========================================================================
    vr_if u_in_if  (
    /*  input   */  .iCLK   (clk  ),
    /*  input   */  .iRST_N (rst_n)
    );
    vr_if u_out_if (
    /*  input   */  .iCLK   (clk  ),
    /*  input   */  .iRST_N (rst_n)
    );

    //==========================================================================
    // DUT
    //==========================================================================
    pipe_stage #(
        .WIDTH (8)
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
    // 클럭, 리셋
    //==========================================================================
    always #5 clk = ~clk;

    initial begin
        rst_n = 1'b0;
        repeat (3) @(posedge clk);
        @(negedge clk) rst_n = 1'b1;
    end

    //==========================================================================
    // downstream back-pressure : negedge 에서 70% 확률로 ready=1
    //   (6-5 이후에는 이 역할도 "slave driver" 를 가진 agent 로 옮길 수 있다)
    //==========================================================================
    initial begin
        u_out_if.ready = 1'b0;
        forever begin
            @(negedge clk);
            u_out_if.ready = ($urandom_range(99, 0) < 70);
        end
    end

    //==========================================================================
    // vif 전달 + test 시작
    //==========================================================================
    initial begin
        uvm_config_db #(virtual vr_if)::set(null, "uvm_test_top.env.in_agt.*",  "vif", u_in_if);
        uvm_config_db #(virtual vr_if)::set(null, "uvm_test_top.env.out_agt.*", "vif", u_out_if);
        run_test("vr_test");
    end

    initial begin
        $dumpfile("ex6_4.vcd");
        $dumpvars(0, tb_top);
    end

    initial begin
        #1ms;
        $display("[ex6_4] TIMEOUT");
        $finish;
    end
endmodule
