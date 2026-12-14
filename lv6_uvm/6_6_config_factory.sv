//==============================================================================
// 파일 : 6_6_config_factory.sv
// 주제 : [Lv.6 / 6-6] configuration 과 factory — uvm_config_db, config object, override
// 실행 : xrun -uvm 6_6_config_factory.sv -top tb_top +UVM_TESTNAME=fifo_base_test
//        xsim : xvlog -sv -L uvm 6_6_config_factory.sv
//               xelab tb_top -L uvm -s tb_top
//               xsim tb_top -R --testplusarg UVM_TESTNAME=fifo_base_test
//        test : fifo_base_test / fifo_err_txn_test / fifo_err_drv_test
//        커맨드라인 override (재컴파일 없음) :
//               xrun ... +UVM_TESTNAME=fifo_base_test +uvm_set_type_override=fifo_txn,fifo_err_txn
//               xrun ... +uvm_set_config_int=uvm_test_top,num_txn,30
//------------------------------------------------------------------------------
// 핵심 요약
//   - uvm_config_db#(T)::set(cntxt, "inst 경로", "필드명", 값)
//     uvm_config_db#(T)::get(this,  "",          "필드명", 변수)   → 찾으면 1, 못 찾으면 0
//   - 타입 T 가 set 과 get 에서 "정확히" 같아야 찾는다. int 와 int unsigned 는 다른 타입.
//   - 실제 경로 = {cntxt.get_full_name(), ".", inst}. glob 와일드카드(*, ?) 를 쓸 수 있다.
//       "env.*" 는 env 아래만,  "env*" 는 env 자신 + 아래 전부.
//   - build 단계 우선순위 : 계층 위쪽(top 에 가까운) 의 set 이 이긴다. 같은 깊이면 나중 set.
//   - 설정이 많으면 config object(fifo_env_cfg) 하나에 묶어 한 번에 넘긴다. vif 도 그 안에.
//   - factory : new() 대신 type_id::create() 로 만들어야 override 가 적용된다.
//   - override 는 create 보다 먼저 등록한다 → derived test 의 build_phase 에서 super 호출 전에.
//==============================================================================
`timescale 1ns/1ps
`include "uvm_macros.svh"


//------------------------------------------------------------------------------
// 1. uvm_config_db 개념
//
//   전역 "자원 표(resource pool)" 에 (scope 문자열, 필드명, 타입, 값) 을 적어 두고,
//   아래 계층의 컴포넌트가 자기 full name 으로 조회하는 구조다.
//
//   | 호출 위치         | cntxt | inst      | 만들어지는 scope                 | build 우선순위 |
//   |-------------------|-------|-----------|----------------------------------|----------------|
//   | tb_top (module)   | null  | "uvm_test_top" | "uvm_test_top"              | 1000 (최고)    |
//   | test build_phase  | this  | "env.agt" | "uvm_test_top.env.agt"           | 1000 - 1       |
//   | env  build_phase  | this  | "agt"     | "uvm_test_top.env.agt"           | 1000 - 2       |
//     (우선순위 = default_precedence - cntxt 깊이. build 단계에서만 적용. 이후엔 나중 set 이 이김)
//
//   get 할 때 : 자기 full name 에 맞는 scope 들 중 우선순위 최고 → 같으면 가장 최근 set.
//   디버그   : +UVM_CONFIG_DB_TRACE 를 주면 set/get 이 전부 로그로 찍힌다.
//
//   나쁜 예
//     (a) set#(int) 하고 get#(int unsigned) → 못 찾음 (에러도 없이 0 리턴) — 아래 agent 에서 시연
//     (b) get 리턴값 무시 → 못 찾아도 변수는 기본값 그대로, 조용히 틀린 설정으로 돈다.
//         vif/cfg 처럼 필수인 것은 반드시 if (!get) `uvm_fatal.
//     (c) constructor(new) 에서 get → 부모 build 의 set 이 아직 안 됐을 수 있다. get 은 build_phase 에서.
//     (d) connect_phase 에서 set → 자식 build 가 이미 끝나서 아무도 못 읽는다.
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 2. DUT : lv2_rtl/2_10_sync_fifo.sv 에서 복사 (설명 주석은 원본 참고)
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
// 3. interface : 클래스는 이것을 "virtual fifo_if" 로 가리킨다 (4-6 virtual interface)
//    파라미터 기본값(DW=8, DEPTH=8) 그대로 인스턴스하므로 virtual fifo_if 와 타입이 맞는다.
//    (기본값과 다르게 인스턴스하면 virtual fifo_if #(16, 8) 처럼 타입에도 파라미터를 붙여야 함)
//------------------------------------------------------------------------------
interface fifo_if #(
    parameter int DW    = 8,
    parameter int DEPTH = 8
) (
    input logic iCLK,
    input logic iRST_N
);
    logic                   wr_en;
    logic [DW-1:0]          wr_data;
    logic                   rd_en;
    logic [DW-1:0]          rd_data;
    logic                   rd_valid;
    logic                   full;
    logic                   empty;
    logic                   afull;
    logic [$clog2(DEPTH):0] count;
    logic                   ovf;
    logic                   udf;
endinterface


//------------------------------------------------------------------------------
// 4. 검증 클래스 package
//------------------------------------------------------------------------------
package ex6_6_pkg;
    import uvm_pkg::*;

    localparam int DW         = 8;      // fifo_if / sync_fifo 기본값과 같아야 한다
    localparam int DEPTH      = 8;
    localparam int INJ_PERIOD = 4;      // fifo_err_driver : 몇 번째 item 마다 read 를 끼워 넣나

    //==========================================================================
    // 4-1. config object 패턴
    //   config_db 에 값 10 개를 따로 set/get 하면 문자열 오타 하나로 조용히 기본값이 된다.
    //   → 필드를 클래스 하나에 모아 "핸들 하나" 만 config_db 로 넘긴다.
    //     - 타입 검사를 컴파일러가 해 준다 (cfg.num_tx 오타 → 컴파일 에러)
    //     - 같은 핸들을 env/agent/driver 가 공유 → 한 곳에서 바꾸면 모두 보인다
    //     - test 에서 randomize 해서 설정 자체를 랜덤으로 만들 수도 있다
    //   uvm_object 이므로 parent 가 없고 phase 도 없다. create("cfg") 처럼 이름만 준다.
    //==========================================================================
    class fifo_env_cfg extends uvm_object;
        `uvm_object_utils(fifo_env_cfg)

        virtual fifo_if         vif;
        uvm_active_passive_enum is_active = UVM_ACTIVE;
        int unsigned            num_txn   = 20;
        bit                     has_sb    = 1'b1;

        function new(string name = "fifo_env_cfg");
            super.new(name);
        endfunction

        virtual function string convert2string();
            return $sformatf("is_active=%s num_txn=%0d has_sb=%0b vif=%s",
                             is_active.name(), num_txn, has_sb, (vif == null) ? "null" : "set");
        endfunction
    endclass

    //==========================================================================
    // 4-2. sequence item 과 error-injection 자식
    //   fifo_err_txn 은 constraint c_op 를 "같은 이름" 으로 다시 선언 → 부모 c_op 를 대체한다.
    //   (다른 이름으로 선언하면 부모 것과 AND 로 합쳐진다 → dist 와 == 가 같이 걸림)
    //==========================================================================
    class fifo_txn extends uvm_sequence_item;
        rand bit          wr;
        rand bit          rd;
        rand bit [DW-1:0] data;

        constraint c_op { wr dist {1'b1 := 6, 1'b0 := 4};
                          rd dist {1'b1 := 4, 1'b0 := 6}; }

        `uvm_object_utils_begin(fifo_txn)
            `uvm_field_int(wr,   UVM_ALL_ON)
            `uvm_field_int(rd,   UVM_ALL_ON)
            `uvm_field_int(data, UVM_ALL_ON)
        `uvm_object_utils_end

        function new(string name = "fifo_txn");
            super.new(name);
        endfunction

        virtual function string convert2string();
            return $sformatf("%s wr=%0b rd=%0b data=%h", get_type_name(), wr, rd, data);
        endfunction
    endclass

    class fifo_err_txn extends fifo_txn;
        `uvm_object_utils(fifo_err_txn)

        constraint c_op   { wr == 1'b1; rd == 1'b0; }           // write 만 → overflow 유발
        constraint c_data { data inside {[8'hE0:8'hEF]}; }      // 파형에서 눈에 띄는 패턴

        function new(string name = "fifo_err_txn");
            super.new(name);
        endfunction
    endclass

    //==========================================================================
    // 4-3. monitor 가 매 사이클 만드는 관찰 객체
    //==========================================================================
    class fifo_obs extends uvm_object;
        `uvm_object_utils(fifo_obs)
        bit          wr_en, rd_en, full, empty, rd_valid, ovf, udf;
        bit [DW-1:0] wr_data, rd_data;
        function new(string name = "fifo_obs");
            super.new(name);
        endfunction
    endclass

    //==========================================================================
    // 4-4. sequence
    //   item 은 반드시 fifo_txn::type_id::create 로 만든다 → type override 가 여기서 먹힌다.
    //   나쁜 예 : t = new("t");  → 항상 fifo_txn. fifo_err_txn override 가 무시된다.
    //
    //   drain 구간은 randomize 하지 않고 직접 대입한다.
    //     override 로 fifo_err_txn 이 오면 c_op 가 wr==1 로 고정이라
    //     randomize() with { wr == 0; } 는 모순 → randomize 실패.
    //==========================================================================
    class fifo_rand_seq extends uvm_sequence #(fifo_txn);
        `uvm_object_utils(fifo_rand_seq)

        int unsigned num_txn = 20;

        function new(string name = "fifo_rand_seq");
            super.new(name);
        endfunction

        virtual task body();
            fifo_txn t;
            repeat (num_txn) begin
                t = fifo_txn::type_id::create("t");
                start_item(t);
                if (!t.randomize()) `uvm_error("RAND", "randomize 실패")
                finish_item(t);
            end
            repeat (DEPTH + 2) begin                // drain : 최대 DEPTH 개 읽기 + 여유 2 번 (최소 2 번은 underflow)
                t = fifo_txn::type_id::create("t_drain");
                start_item(t);
                t.wr   = 1'b0;
                t.rd   = 1'b1;
                t.data = '0;
                finish_item(t);
            end
        endtask
    endclass

    //==========================================================================
    // 4-5. driver 와 error-injection 자식
    //   - cfg 를 config_db 에서 받고, vif 는 cfg 안의 것을 쓴다.
    //   - 구동 : negedge 에서 입력을 바꾼다 → DUT 는 다음 posedge 에 안정된 값을 샘플 (race 없음).
    //   - item 이 없으면 idle (wr/rd=0). 마지막 item 값이 계속 남아 있으면 의도치 않은 write 가 반복됨.
    //   - drive_item 을 virtual 로 빼 두면 자식이 그 부분만 바꿔 끼울 수 있다 (factory override 대상).
    //==========================================================================
    class fifo_driver extends uvm_driver #(fifo_txn);
        `uvm_component_utils(fifo_driver)

        fifo_env_cfg    cfg;
        virtual fifo_if vif;
        string          tag = "none";

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(fifo_env_cfg)::get(this, "", "cfg", cfg))
                `uvm_fatal("NOCFG", "cfg 를 config_db 에서 못 찾음")
            vif = cfg.vif;
            // tag 는 test 와 tb_top 이 둘 다 set → top 이 우선순위가 높아 "DRV_FROM_TOP"
            void'(uvm_config_db#(string)::get(this, "", "tag", tag));
            `uvm_info("CFG", $sformatf("tag=%s", tag), UVM_LOW)            // tag=DRV_FROM_TOP
        endfunction

        virtual task run_phase(uvm_phase phase);
            drive_idle();
            wait (vif.iRST_N === 1'b1);
            forever begin
                @(negedge vif.iCLK);
                seq_item_port.try_next_item(req);
                if (req == null) drive_idle();
                else begin
                    drive_item(req);
                    seq_item_port.item_done();
                end
            end
        endtask

        virtual function void drive_idle();
            vif.wr_en   = 1'b0;
            vif.rd_en   = 1'b0;
            vif.wr_data = '0;
        endfunction

        virtual function void drive_item(fifo_txn t);
            vif.wr_en   = t.wr;
            vif.rd_en   = t.rd;
            vif.wr_data = t.data;
        endfunction
    endclass

    class fifo_err_driver extends fifo_driver;
        `uvm_component_utils(fifo_err_driver)

        int unsigned item_cnt = 0;
        int unsigned inj_cnt  = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        // 부모 동작 + INJ_PERIOD 번째 item 마다 read 를 강제로 끼워 넣는다
        virtual function void drive_item(fifo_txn t);
            super.drive_item(t);
            item_cnt++;
            if (item_cnt % INJ_PERIOD == 0) begin
                vif.rd_en = 1'b1;
                inj_cnt++;
                `uvm_info("INJ", $sformatf("item #%0d 에 read 주입", item_cnt), UVM_MEDIUM)
            end
        endfunction
    endclass

    //==========================================================================
    // 4-6. monitor : posedge 에서 "에지 직전" 값을 읽는다
    //   class 의 @(posedge) 는 Active 영역에서 깨어나고, DUT 플롭 갱신은 NBA 영역 → 아직 옛 값.
    //   입력은 negedge 에서만 바뀌므로 이미 안정. (2-10 체커와 같은 원리)
    //==========================================================================
    class fifo_monitor extends uvm_monitor;
        `uvm_component_utils(fifo_monitor)

        uvm_analysis_port #(fifo_obs) ap;
        fifo_env_cfg                  cfg;
        virtual fifo_if               vif;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            ap = new("ap", this);
            if (!uvm_config_db#(fifo_env_cfg)::get(this, "", "cfg", cfg))
                `uvm_fatal("NOCFG", "cfg 를 config_db 에서 못 찾음")
            vif = cfg.vif;
        endfunction

        virtual task run_phase(uvm_phase phase);
            fifo_obs o;
            forever begin
                @(posedge vif.iCLK);
                if (vif.iRST_N === 1'b1) begin
                    o          = fifo_obs::type_id::create("o");
                    o.wr_en    = vif.wr_en;
                    o.rd_en    = vif.rd_en;
                    o.wr_data  = vif.wr_data;
                    o.full     = vif.full;
                    o.empty    = vif.empty;
                    o.rd_valid = vif.rd_valid;
                    o.rd_data  = vif.rd_data;
                    o.ovf      = vif.ovf;
                    o.udf      = vif.udf;
                    ap.write(o);
                end
            end
        endtask
    endclass

    //==========================================================================
    // 4-7. scoreboard : 큐 참조 모델로 read 데이터 순서 검사 + overflow/underflow 개수 집계
    //   rd_valid 는 "이전 에지에서 받아진 read" 의 결과 → 그때까지 push 된 데이터와 비교.
    //   pop 을 먼저, 이번 에지의 write push 를 나중에 한다.
    //==========================================================================
    class fifo_scoreboard extends uvm_subscriber #(fifo_obs);
        `uvm_component_utils(fifo_scoreboard)

        bit [DW-1:0] exp_q[$];
        int unsigned match_cnt = 0;
        int unsigned ovf_cnt   = 0;
        int unsigned udf_cnt   = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void write(fifo_obs t);
            bit [DW-1:0] exp;
            if (t.rd_valid) begin
                if (exp_q.size() == 0) begin
                    `uvm_error("SB", "rd_valid=1 인데 모델 큐가 비었음")
                end else begin
                    exp = exp_q.pop_front();
                    if (t.rd_data !== exp) `uvm_error("SB", $sformatf("rd_data=%h exp=%h", t.rd_data, exp))
                    else                   match_cnt++;
                end
            end
            if (t.ovf) ovf_cnt++;
            if (t.udf) udf_cnt++;
            if (t.wr_en && !t.full) exp_q.push_back(t.wr_data);
        endfunction

        virtual function void check_phase(uvm_phase phase);
            super.check_phase(phase);
            if (exp_q.size() != 0) `uvm_error("SB", $sformatf("끝났는데 모델에 %0d 개 남음", exp_q.size()))
        endfunction
    endclass

    //==========================================================================
    // 4-8. agent : config_db get 시연 (타입, 와일드카드, 우선순위)
    //==========================================================================
    typedef uvm_sequencer #(fifo_txn) fifo_sequencer;

    class fifo_agent extends uvm_agent;
        `uvm_component_utils(fifo_agent)

        fifo_env_cfg   cfg;
        fifo_sequencer sqr;
        fifo_driver    drv;
        fifo_monitor   mon;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            int          vl;
            int unsigned vl_u;
            int          pri;
            super.build_phase(phase);
            if (!uvm_config_db#(fifo_env_cfg)::get(this, "", "cfg", cfg))
                `uvm_fatal("NOCFG", "cfg 를 config_db 에서 못 찾음")

            // (1) 와일드카드 : test 가 "env.*" 로 set → uvm_test_top.env.agt 는 매치
            if (uvm_config_db#(int)::get(this, "", "verbose_lvl", vl))
                `uvm_info("CFG", $sformatf("verbose_lvl=%0d (env.* 매치)", vl), UVM_LOW)   // verbose_lvl=2

            // (2) 타입 불일치 : set 은 int, get 은 int unsigned → 못 찾는다 (에러 메시지도 없음)
            if (!uvm_config_db#(int unsigned)::get(this, "", "verbose_lvl", vl_u))
                `uvm_info("CFG", "int unsigned 로 get → 못 찾음 (타입 불일치)", UVM_LOW)

            // (3) 우선순위 : test(깊이 1) 가 111, env(깊이 2) 가 나중에 222 를 set
            //     build 단계에서는 계층 위쪽이 이긴다 → 111. (나중 set 이 이기는 게 아님)
            if (uvm_config_db#(int)::get(this, "", "pri_demo", pri))
                `uvm_info("CFG", $sformatf("pri_demo=%0d", pri), UVM_LOW)                 // pri_demo=111

            // (4) factory create : override 가 있으면 여기서 자식 타입이 나온다
            mon = fifo_monitor::type_id::create("mon", this);
            if (cfg.is_active == UVM_ACTIVE) begin
                sqr = fifo_sequencer::type_id::create("sqr", this);
                drv = fifo_driver::type_id::create("drv", this);    // 나쁜 예 : drv = new("drv", this);
            end
        endfunction

        virtual function void connect_phase(uvm_phase phase);
            if (cfg.is_active == UVM_ACTIVE) drv.seq_item_port.connect(sqr.seq_item_export);
        endfunction
    endclass

    //==========================================================================
    // 4-9. env
    //==========================================================================
    class fifo_env extends uvm_env;
        `uvm_component_utils(fifo_env)

        fifo_env_cfg    cfg;
        fifo_agent      agt;
        fifo_scoreboard sb;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            int vl;
            super.build_phase(phase);
            // "env*" 는 env 자신도 매치 → cfg 를 받는다
            if (!uvm_config_db#(fifo_env_cfg)::get(this, "", "cfg", cfg))
                `uvm_fatal("NOCFG", "cfg 를 config_db 에서 못 찾음")
            `uvm_info("CFG", cfg.convert2string(), UVM_LOW)   // is_active=UVM_ACTIVE num_txn=20 has_sb=1 vif=set

            // "env.*" 는 env 자신을 매치하지 않는다 ("uvm_test_top.env" 뒤에 "." 이 없음)
            if (!uvm_config_db#(int)::get(this, "", "verbose_lvl", vl))
                `uvm_info("CFG", "env 에서는 verbose_lvl 못 찾음 (env.* 는 env 자신 제외)", UVM_LOW)

            // 우선순위 시연용 : test 보다 "나중에" set 하지만 계층이 아래라 진다
            uvm_config_db#(int)::set(this, "agt", "pri_demo", 222);

            agt = fifo_agent::type_id::create("agt", this);
            if (cfg.has_sb) sb = fifo_scoreboard::type_id::create("sb", this);
        endfunction

        virtual function void connect_phase(uvm_phase phase);
            if (cfg.has_sb) agt.mon.ap.connect(sb.analysis_export);
        endfunction
    endclass

    //==========================================================================
    // 4-10. base test
    //   build : vif get → cfg 생성/채움 → cfg set → config 시연 set → env create
    //   end_of_elaboration : topology, factory 상태 출력
    //==========================================================================
    class fifo_base_test extends uvm_test;
        `uvm_component_utils(fifo_base_test)

        fifo_env_cfg cfg;
        fifo_env     env;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            uvm_bitstream_t bs;
            super.build_phase(phase);

            cfg = fifo_env_cfg::type_id::create("cfg");
            // tb_top 이 (null, "uvm_test_top") 으로 set 한 vif. 없으면 진행 불가 → fatal
            if (!uvm_config_db#(virtual fifo_if)::get(this, "", "vif", cfg.vif))
                `uvm_fatal("NOVIF", "virtual fifo_if 를 config_db 에서 못 찾음")

            // +uvm_set_config_int=uvm_test_top,num_txn,30 → uvm_config_int(= #(uvm_bitstream_t)) 로 들어온다
            // 그래서 #(int) 로 get 하면 못 찾는다. 반드시 uvm_config_int::get.
            if (uvm_config_int::get(this, "", "num_txn", bs)) cfg.num_txn = bs[31:0];

            // config object 한 번에 전달 : "env*" = env 자신 + 그 아래 전부 (agt, drv, mon, sb ...)
            uvm_config_db#(fifo_env_cfg)::set(this, "env*", "cfg", cfg);

            // 시연용 개별 설정
            uvm_config_db#(int)::set(this, "env.*", "verbose_lvl", 2);
            uvm_config_db#(int)::set(this, "env.agt", "pri_demo", 111);
            uvm_config_db#(string)::set(this, "env.agt.drv", "tag", "DRV_FROM_TEST");

            env = fifo_env::type_id::create("env", this);
        endfunction

        virtual function void end_of_elaboration_phase(uvm_phase phase);
            uvm_root::get().print_topology();
            // factory.print(1) : 등록된 override + 사용자 타입 목록 (출력 형식은 UVM 버전마다 조금 다름)
            //   fifo_err_txn_test 예 :
            //     Type Overrides:
            //       Requested Type  Override Type
            //       --------------  -------------
            //       fifo_txn        fifo_err_txn
            //   fifo_err_drv_test 예 :
            //     Instance Overrides:
            //       Requested Type  Override Path                Override Type
            //       fifo_driver     uvm_test_top.env.agt.drv     fifo_err_driver
            uvm_factory::get().print(1);
            `uvm_info("OVR", $sformatf("drv 실제 타입 = %s", env.agt.drv.get_type_name()), UVM_LOW)
            // base / err_txn : fifo_driver,  err_drv : fifo_err_driver
        endfunction

        virtual task run_phase(uvm_phase phase);
            fifo_rand_seq seq;
            phase.raise_objection(this);
            seq         = fifo_rand_seq::type_id::create("seq");
            seq.num_txn = cfg.num_txn;
            seq.start(env.agt.sqr);
            repeat (3) @(posedge cfg.vif.iCLK);     // 마지막 read 의 rd_valid / udf 까지 관찰
            phase.drop_objection(this);
        endtask

        virtual function void report_phase(uvm_phase phase);
            uvm_report_server svr;
            int               n_err;
            svr   = uvm_report_server::get_server();
            n_err = svr.get_severity_count(UVM_ERROR) + svr.get_severity_count(UVM_FATAL);
            if (n_err == 0)
                $display("[tb_top] PASS  test=%s match=%0d ovf=%0d udf=%0d",
                         get_type_name(), env.sb.match_cnt, env.sb.ovf_cnt, env.sb.udf_cnt);
            else
                $display("[tb_top] FAIL  test=%s errors=%0d", get_type_name(), n_err);
            // fifo_base_test    : 숫자는 seed 에 따라 다름 (PASS 여야 함)
            // fifo_err_txn_test : [tb_top] PASS  test=fifo_err_txn_test match=8 ovf=12 udf=2
            //                     (write 20 번 → 8 저장 + 12 overflow, read 10 번 → 8 읽음 + 2 underflow)
            // fifo_err_drv_test : 숫자는 seed 에 따라 다름 (PASS 여야 함)
        endfunction
    endclass

    //==========================================================================
    // 4-11. derived test 1 : type override — 모든 fifo_txn 을 fifo_err_txn 으로
    //   set_type_override_by_type(원래 타입, 대체 타입)
    //     - 어디서 create 하든(이 test 아래든 아니든) 전부 바뀐다 (전역).
    //     - 대체 타입은 원래 타입의 자식이어야 한다 (핸들 대입이 되어야 하니까).
    //   커맨드라인 동치 : +uvm_set_type_override=fifo_txn,fifo_err_txn
    //==========================================================================
    class fifo_err_txn_test extends fifo_base_test;
        `uvm_component_utils(fifo_err_txn_test)

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            set_type_override_by_type(fifo_txn::get_type(), fifo_err_txn::get_type());
            super.build_phase(phase);           // override 등록 "후에" env 생성
        endfunction

        virtual function void check_phase(uvm_phase phase);
            super.check_phase(phase);
            if (env.sb.ovf_cnt == 0) `uvm_error("ERRTXN", "override 했는데 overflow 가 한 번도 없음")
        endfunction
    endclass

    //==========================================================================
    // 4-12. derived test 2 : instance override — 특정 경로의 driver 만 교체
    //   set_inst_override_by_type("상대 경로", 원래, 대체)
    //     - 경로 = {this.get_full_name(), ".", "env.agt.drv"} = "uvm_test_top.env.agt.drv"
    //     - 와일드카드 가능 : "env.*.drv" (agent 가 여럿일 때 전부)
    //   커맨드라인 동치 : +uvm_set_inst_override=fifo_driver,fifo_err_driver,uvm_test_top.env.agt.drv
    //
    //   type vs inst override
    //     | 종류 | 범위            | 용도                                    |
    //     |------|-----------------|-----------------------------------------|
    //     | type | 전역, 모든 생성  | "이 테스트에선 txn 전부 에러 버전"       |
    //     | inst | 경로 일치만      | "agent 2 개 중 하나만 에러 driver"        |
    //     둘 다 걸리면 inst override 가 우선.
    //   sequence item 처럼 parent 없는 object 에 inst override 를 쓰려면 create 의 3 번째 인자
    //   (contxt) 로 경로를 줘야 한다 : fifo_txn::type_id::create("t", null, get_full_name())
    //==========================================================================
    class fifo_err_drv_test extends fifo_base_test;
        `uvm_component_utils(fifo_err_drv_test)

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            set_inst_override_by_type("env.agt.drv", fifo_driver::get_type(), fifo_err_driver::get_type());
            super.build_phase(phase);
        endfunction

        virtual function void check_phase(uvm_phase phase);
            fifo_err_driver edrv;
            super.check_phase(phase);
            // 부모 핸들(fifo_driver) 에 담긴 실제 객체가 자식인지 $cast 로 확인
            if (!$cast(edrv, env.agt.drv))
                `uvm_error("ERRDRV", "drv 가 fifo_err_driver 가 아님 (override 실패)")
            else
                `uvm_info("ERRDRV", $sformatf("inj_cnt=%0d", edrv.inj_cnt), UVM_LOW)
            // inj_cnt=7 : item 30 개(20 + drain 10) 중 4, 8, ..., 28 번째
        endfunction
    endclass

endpackage


//------------------------------------------------------------------------------
// 5. tb_top
//   - vif 는 module 에서만 만들 수 있다 → config_db 로 클래스 세계에 넘긴다.
//   - set(null, "uvm_test_top", ...) : cntxt=null 이면 uvm_root 기준. test 이름은 항상 uvm_test_top.
//     "*" 로 뿌리는 것도 흔하지만 (모두가 볼 수 있음) 범위를 좁히는 편이 디버그가 쉽다.
//   - run_test("fifo_base_test") : 기본 test. +UVM_TESTNAME 이 있으면 그것이 우선.
//   - run_test 는 끝나면 summary 출력 후 $finish 까지 한다.
//------------------------------------------------------------------------------
module tb_top;
    import uvm_pkg::*;
    import ex6_6_pkg::*;

    logic clk = 1'b0;
    logic rst_n;

    fifo_if u_if (
    /*  input   */  .iCLK   (clk  ),
    /*  input   */  .iRST_N (rst_n)
    );

    sync_fifo #(
        .WIDTH (DW   ),
        .DEPTH (DEPTH)
    ) dut (
    /*  input   */  .iCLK         (clk           ),
    /*  input   */  .iRST_N       (rst_n         ),
    /*  input   */  .iWR_EN       (u_if.wr_en    ),
    /*  input   */  .iWR_DATA     (u_if.wr_data  ),
    /*  input   */  .iRD_EN       (u_if.rd_en    ),
    /*  output  */  .oRD_DATA     (u_if.rd_data  ),
    /*  output  */  .oRD_VALID    (u_if.rd_valid ),
    /*  output  */  .oFULL        (u_if.full     ),
    /*  output  */  .oEMPTY       (u_if.empty    ),
    /*  output  */  .oALMOST_FULL (u_if.afull    ),
    /*  output  */  .oCOUNT       (u_if.count    ),
    /*  output  */  .oOVERFLOW    (u_if.ovf      ),
    /*  output  */  .oUNDERFLOW   (u_if.udf      )
    );

    //==========================================================================
    // 클럭 / 리셋 (negedge 에서 해제)
    //==========================================================================
    always #5 clk = ~clk;

    initial begin
        rst_n = 1'b0;
        repeat (3) @(posedge clk);
        @(negedge clk) rst_n = 1'b1;
    end

    //==========================================================================
    // config_db set + run_test
    //   tag : 여기(run_test 전, 우선순위 1000) 와 test build(999) 가 같은 경로에 set
    //         → driver 는 "DRV_FROM_TOP" 를 받는다.
    //==========================================================================
    initial begin
        uvm_config_db#(virtual fifo_if)::set(null, "uvm_test_top", "vif", u_if);
        uvm_config_db#(string)::set(null, "uvm_test_top.env.agt.drv", "tag", "DRV_FROM_TOP");
        run_test("fifo_base_test");
    end

    //==========================================================================
    // TIMEOUT watchdog
    //==========================================================================
    initial begin
        #200us;
        $display("[tb_top] TIMEOUT");
        $finish;
    end

endmodule
