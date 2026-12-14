//==============================================================================
// 파일 : 6_11_ral.sv
// 주제 : [Lv.6 / 보충] UVM 레지스터 모델(RAL) — uvm_reg, uvm_reg_block, adapter, predictor
// 실행 : xrun -uvm -access +rw 6_11_ral.sv -top tb_top +UVM_TESTNAME=ral_test
//        (-access +rw : backdoor(peek/poke) 가 DPI 로 HDL 신호를 읽고 쓰려면 필요)
//        xsim : xvlog -sv -L uvm 6_11_ral.sv
//               xelab tb_top -L uvm -s tb_top
//               xsim tb_top -R --testplusarg UVM_TESTNAME=ral_test --testplusarg NO_BACKDOOR
//               (xsim 의 UVM backdoor 지원은 버전에 따라 다르다 → 막히면 +NO_BACKDOOR 로 건너뛴다)
//------------------------------------------------------------------------------
// 핵심 요약
//   - RAL(Register Abstraction Layer) = DUT 레지스터를 클래스로 본뜬 "모델".
//     주소·비트 위치 대신 이름으로 접근한다 :  rm.ctrl.write(st, 'h5);  rm.ctrl.mode.get();
//   - 계층 : uvm_reg_block ⊃ uvm_reg_map(주소 배치) ⊃ uvm_reg ⊃ uvm_reg_field
//   - 값 3 가지 : desired  (set() 으로 바꾸는 "목표값", 아직 DUT 에 안 씀)
//                 mirrored (모델이 "DUT 에 이 값이 있다" 고 믿는 값)
//                 DUT 실제 값
//   - adapter   : 레지스터 연산(uvm_reg_bus_op) ↔ 버스 transaction 변환. 버스 프로토콜마다 하나.
//   - predictor : monitor 가 본 버스 transaction 으로 mirror 를 갱신 (explicit prediction).
//   - frontdoor = 버스 transaction 으로 접근 (시간이 든다),  backdoor = HDL 경로로 직접 (0 시간).
//   - 내장 sequence : uvm_reg_hw_reset_seq (리셋값), uvm_reg_bit_bash_seq (RW 비트 하나씩),
//                     uvm_reg_access_seq (frontdoor/backdoor 교차 확인) ...
//   - 실무에서는 손으로 쓰지 않고 SystemRDL / IP-XACT 에서 생성한다 (PeakRDL-uvm 등).
//     생성된 코드를 "읽고 쓸 줄" 아는 것이 목표다. 아래 4-5 ~ 4-6 이 생성기가 만들어 주는 부분.
//==============================================================================
`timescale 1ns/1ps
`include "uvm_macros.svh"


//------------------------------------------------------------------------------
// 1. RAL API 한눈에
//
//   | 메서드                         | 버스 사용 | desired | mirrored        | 용도                          |
//   |--------------------------------|-----------|---------|-----------------|-------------------------------|
//   | write(st, v)                   | O         | v       | v (예측)        | 값 쓰기                       |
//   | read(st, v)                    | O         | -       | 읽은 값 (예측)  | 값 읽기                       |
//   | set(v) / get()                 | X         | v / 읽기 | -              | 목표값만 바꾸기/보기          |
//   | update(st)                     | 필요 시   | -       | desired         | desired != mirrored 일 때 write |
//   | mirror(st, UVM_CHECK)          | O (read)  | -       | 읽은 값         | 읽어서 mirror 와 비교         |
//   | get_mirrored_value()           | X         | -       | 읽기            | 모델이 믿는 값                |
//   | predict(v)                     | X         | v       | v               | 버스 없이 모델만 맞추기       |
//   | peek(st, v) / poke(st, v)      | backdoor  | -       | 갱신            | 0 시간 직접 읽기/쓰기         |
//   | reset()                        | X         | 리셋값  | 리셋값          | HW 리셋에 맞춰 모델 초기화    |
//   | needs_update()                 | X         | -       | -               | desired != mirrored ?         |
//
//   필드 접근 정책(access) 예 : "RW", "RO", "WO", "W1C", "W1S", "RC"(읽으면 clear), "WRC" ...
//   → write/read 후 mirror 를 어떻게 예측할지가 이 문자열로 정해진다.
//
//   prediction 방식
//     | 방식              | 설정                        | mirror 갱신 시점                  | 특징                      |
//     |-------------------|-----------------------------|-----------------------------------|---------------------------|
//     | auto (implicit)   | set_auto_predict(1)         | write/read 호출이 끝날 때          | 간단. 다른 master 접근 못 봄 |
//     | explicit          | set_auto_predict(0)+predictor | monitor 가 버스에서 볼 때        | 실무 표준. 이 파일의 방식   |
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 2. DUT : 레지스터 4 개짜리 간단한 슬레이브
//
//   레지스터 맵
//   | 주소 | 이름     | 비트   | 필드     | 접근 | 리셋 | 설명                                      |
//   |------|----------|--------|----------|------|------|-------------------------------------------|
//   | 0x00 | CTRL     | [0]    | EN       | RW   | 0    | 동작 enable                               |
//   |      |          | [3:1]  | MODE     | RW   | 0    | 동작 모드                                 |
//   | 0x04 | STAT     | [0]    | EN_ECHO  | RO   | 0    | CTRL.EN 을 그대로 보여 줌 (HW 가 바꿈)    |
//   |      |          | [15:8] | VERSION  | RO   | 0x12 | 고정값                                    |
//   | 0x08 | INTR     | [0]    | DONE     | W1C  | 0    | EN 0→1 다음 사이클 HW 가 set, 1 을 쓰면 clear |
//   | 0x0C | SCRATCH  | [31:0] | DATA     | RW   | 0    | 아무 값 저장 (backdoor 시연용)            |
//
//   버스 (1 transfer = 1 사이클, 읽기 데이터는 조합 출력)
//     clk    : ‾\_/‾\_/‾\_/‾\_
//     sel    : ___/‾‾‾\_______     negedge 에서 driver 가 건다
//     write  : ___/‾‾‾\_______
//     addr   : ===X A X=======
//     rdata  : ===X D X=======     read 일 때 iADDR 로 고른 값 (조합)
//                    ↑ posedge : write 면 플롭 갱신, read 면 driver/monitor 가 rdata 를 읽는다
//
//   DONE 의 set 이 W1C clear 보다 우선 (같은 사이클이면 set 이 이긴다 → 이벤트를 잃지 않음)
//------------------------------------------------------------------------------
module reg_dut #(
    parameter int AW = 8,
    parameter int DW = 32
) (
    input  logic          iCLK,
    input  logic          iRST_N,
    input  logic          iSEL,
    input  logic          iWRITE,
    input  logic [AW-1:0] iADDR,
    input  logic [DW-1:0] iWDATA,
    output logic [DW-1:0] oRDATA
);
    localparam logic [AW-1:0] ADDR_CTRL    = AW'('h00);
    localparam logic [AW-1:0] ADDR_STAT    = AW'('h04);
    localparam logic [AW-1:0] ADDR_INTR    = AW'('h08);
    localparam logic [AW-1:0] ADDR_SCRATCH = AW'('h0C);
    localparam logic [7:0]    VERSION      = 8'h12;
    localparam int            MODE_W       = 3;

    logic              ctrl_en;
    logic [MODE_W-1:0] ctrl_mode;
    logic              en_d;            // ctrl_en 1 사이클 지연 (상승 에지 검출용)
    logic              done;
    logic [DW-1:0]     scratch_q;       // backdoor 경로 : tb_top.dut.scratch_q
    logic              wr;
    logic              rd;

    always_comb begin
        wr = iSEL &&  iWRITE;
        rd = iSEL && !iWRITE;
    end

    // 쓰기
    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) begin
            ctrl_en   <= 1'b0;
            ctrl_mode <= '0;
            scratch_q <= '0;
        end else if (wr) begin
            case (iADDR)
                ADDR_CTRL    : {ctrl_mode, ctrl_en} <= iWDATA[MODE_W:0];
                ADDR_SCRATCH : scratch_q            <= iWDATA;
                default      : ;                    // STAT 은 RO, INTR 은 아래 블록
            endcase
        end
    end

    // DONE : EN 상승 에지에서 set, INTR 에 1 을 쓰면 clear (set 우선)
    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) begin
            en_d <= 1'b0;
            done <= 1'b0;
        end else begin
            en_d <= ctrl_en;
            if (ctrl_en && !en_d)                            done <= 1'b1;
            else if (wr && (iADDR == ADDR_INTR) && iWDATA[0]) done <= 1'b0;
        end
    end

    // 읽기 (조합)
    always_comb begin
        oRDATA = '0;
        if (rd) begin
            case (iADDR)
                ADDR_CTRL    : oRDATA = DW'({ctrl_mode, ctrl_en});
                ADDR_STAT    : oRDATA = DW'({VERSION, 7'b0, ctrl_en});     // [15:8] VERSION, [0] EN_ECHO
                ADDR_INTR    : oRDATA = DW'(done);
                ADDR_SCRATCH : oRDATA = scratch_q;
                default      : oRDATA = '0;
            endcase
        end
    end
endmodule


//------------------------------------------------------------------------------
// 3. interface
//------------------------------------------------------------------------------
interface bus_if #(
    parameter int AW = 8,
    parameter int DW = 32
) (
    input logic iCLK,
    input logic iRST_N
);
    logic          sel;
    logic          write;
    logic [AW-1:0] addr;
    logic [DW-1:0] wdata;
    logic [DW-1:0] rdata;
endinterface


//------------------------------------------------------------------------------
// 4. 검증 클래스 package
//------------------------------------------------------------------------------
package ex6_11_pkg;
    import uvm_pkg::*;

    localparam int AW = 8;              // bus_if / reg_dut 기본값과 같아야 한다
    localparam int DW = 32;

    //==========================================================================
    // 4-1. 버스 transaction
    //==========================================================================
    class bus_txn extends uvm_sequence_item;
        `uvm_object_utils(bus_txn)

        rand bit          write;
        rand bit [AW-1:0] addr;
        rand bit [DW-1:0] data;         // write : 쓸 값,  read : driver 가 읽은 값을 채운다

        function new(string name = "bus_txn");
            super.new(name);
        endfunction

        virtual function string convert2string();
            return $sformatf("%s addr=0x%02h data=0x%08h", write ? "WR" : "RD", addr, data);
        endfunction
    endclass

    typedef uvm_sequencer #(bus_txn) bus_sequencer;

    //==========================================================================
    // 4-2. driver : negedge 에서 걸고, posedge 에서 read 데이터를 읽고, 다음 negedge 에서 idle
    //   read 결과는 req.data 에 채운다. adapter 의 bus2reg 가 이 값을 레지스터 모델로 돌려준다.
    //   (provides_responses = 0 → 별도 rsp 없이 req 객체 자체를 결과로 쓴다)
    //==========================================================================
    class bus_driver extends uvm_driver #(bus_txn);
        `uvm_component_utils(bus_driver)

        virtual bus_if vif;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual bus_if)::get(this, "", "vif", vif))
                `uvm_fatal("NOVIF", "virtual bus_if 를 config_db 에서 못 찾음")
        endfunction

        virtual task run_phase(uvm_phase phase);
            drive_idle();
            wait (vif.iRST_N === 1'b1);
            forever begin
                seq_item_port.get_next_item(req);
                @(negedge vif.iCLK);
                vif.sel   = 1'b1;
                vif.write = req.write;
                vif.addr  = req.addr;
                vif.wdata = req.write ? req.data : '0;
                @(posedge vif.iCLK);
                if (!req.write) req.data = vif.rdata;   // 조합 rdata 를 에지에서 읽는다
                @(negedge vif.iCLK);
                drive_idle();
                `uvm_info("DRV", req.convert2string(), UVM_HIGH)
                seq_item_port.item_done();
            end
        endtask

        virtual function void drive_idle();
            vif.sel   = 1'b0;
            vif.write = 1'b0;
            vif.addr  = '0;
            vif.wdata = '0;
        endfunction
    endclass

    //==========================================================================
    // 4-3. monitor : posedge 에서 sel=1 이면 transaction 하나를 만들어 내보낸다
    //   → predictor 가 받아서 mirror 갱신. driver 의 item_done(다음 negedge) 보다 먼저 일어나므로
    //     write()/read() 가 돌아왔을 때 mirror 는 이미 새 값이다.
    //==========================================================================
    class bus_monitor extends uvm_monitor;
        `uvm_component_utils(bus_monitor)

        uvm_analysis_port #(bus_txn) ap;
        virtual bus_if               vif;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            ap = new("ap", this);
            if (!uvm_config_db#(virtual bus_if)::get(this, "", "vif", vif))
                `uvm_fatal("NOVIF", "virtual bus_if 를 config_db 에서 못 찾음")
        endfunction

        virtual task run_phase(uvm_phase phase);
            bus_txn t;
            forever begin
                @(posedge vif.iCLK);
                if (vif.iRST_N === 1'b1 && vif.sel === 1'b1) begin
                    t       = bus_txn::type_id::create("t");
                    t.write = vif.write;
                    t.addr  = vif.addr;
                    t.data  = vif.write ? vif.wdata : vif.rdata;
                    ap.write(t);
                end
            end
        endtask
    endclass

    class bus_agent extends uvm_agent;
        `uvm_component_utils(bus_agent)

        bus_sequencer sqr;
        bus_driver    drv;
        bus_monitor   mon;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            sqr = bus_sequencer::type_id::create("sqr", this);
            drv = bus_driver::type_id::create("drv", this);
            mon = bus_monitor::type_id::create("mon", this);
        endfunction

        virtual function void connect_phase(uvm_phase phase);
            drv.seq_item_port.connect(sqr.seq_item_export);
        endfunction
    endclass

    //==========================================================================
    // 4-4. 레지스터 클래스 (uvm_reg) — 레지스터 하나 = 클래스 하나
    //   uvm_reg::new(이름, 비트 수, 커버리지)
    //   uvm_reg_field::configure 인자 (순서 외우기보다 주석 줄 맞춰 읽는 습관)
    //     parent   : 소속 레지스터 (this)
    //     size     : 필드 비트 수
    //     lsb_pos  : 필드 LSB 위치
    //     access   : "RW", "RO", "W1C" ...
    //     volatile : 1 = HW 가 스스로 바꾸는 필드 → mirror(UVM_CHECK) 에서 비교 안 함
    //     reset    : 리셋값
    //     has_reset: 리셋값이 있나
    //     is_rand  : rm.randomize() 대상인가 (RO 는 0)
    //     indiv    : 필드 단독 접근 가능 (byte enable 없는 버스면 0)
    //   build() 는 uvm_reg 가 정의한 메서드가 아니라 "관례" 다. 생성기도 이 이름을 쓴다.
    //==========================================================================
    class ctrl_reg extends uvm_reg;
        `uvm_object_utils(ctrl_reg)

        rand uvm_reg_field en;
        rand uvm_reg_field mode;

        function new(string name = "ctrl_reg");
            super.new(name, DW, UVM_NO_COVERAGE);
        endfunction

        virtual function void build();
            en   = uvm_reg_field::type_id::create("en");
            mode = uvm_reg_field::type_id::create("mode");
            //              parent size lsb access volatile reset has_reset is_rand indiv
            en.configure  ( this,  1,   0, "RW",  0,       'h0,  1,        1,      0);
            mode.configure( this,  3,   1, "RW",  0,       'h0,  1,        1,      0);
        endfunction
    endclass

    class stat_reg extends uvm_reg;
        `uvm_object_utils(stat_reg)

        uvm_reg_field en_echo;
        uvm_reg_field version;

        function new(string name = "stat_reg");
            super.new(name, DW, UVM_NO_COVERAGE);
        endfunction

        virtual function void build();
            en_echo = uvm_reg_field::type_id::create("en_echo");
            version = uvm_reg_field::type_id::create("version");
            //                 parent size lsb access volatile reset has_reset is_rand indiv
            en_echo.configure( this,  1,   0, "RO",  1,       'h0,  1,        0,      0);
            version.configure( this,  8,   8, "RO",  0,       'h12, 1,        0,      0);
        endfunction
    endclass

    class intr_reg extends uvm_reg;
        `uvm_object_utils(intr_reg)

        uvm_reg_field done;

        function new(string name = "intr_reg");
            super.new(name, DW, UVM_NO_COVERAGE);
        endfunction

        virtual function void build();
            done = uvm_reg_field::type_id::create("done");
            //              parent size lsb access volatile reset has_reset is_rand indiv
            done.configure( this,  1,   0, "W1C", 1,       'h0,  1,        0,      0);
        endfunction
    endclass

    class scratch_reg extends uvm_reg;
        `uvm_object_utils(scratch_reg)

        rand uvm_reg_field data;

        function new(string name = "scratch_reg");
            super.new(name, DW, UVM_NO_COVERAGE);
        endfunction

        virtual function void build();
            data = uvm_reg_field::type_id::create("data");
            //              parent size lsb access volatile reset has_reset is_rand indiv
            data.configure( this,  DW,  0, "RW",  0,       'h0,  1,        1,      0);
        endfunction
    endclass

    //==========================================================================
    // 4-5. 레지스터 block (uvm_reg_block) — 레지스터들 + 주소 맵
    //   create_map(이름, base 주소, 버스 바이트 수, 엔디언)  : 버스 폭 32 비트 → 4
    //   reg.configure(block, regfile, hdl_path) : hdl_path 를 주면 backdoor 경로가 된다
    //       최종 경로 = <block 의 hdl 경로> . <reg 의 hdl_path>  = "tb_top.dut.scratch_q"
    //   add_reg(reg, offset, 권한) : 맵에 주소 배치
    //   lock_model() : 더 이상 구조를 못 바꾸게 잠그고 주소 표를 만든다. 반드시 마지막에.
    //==========================================================================
    class ral_block extends uvm_reg_block;
        `uvm_object_utils(ral_block)

        rand ctrl_reg    ctrl;
        rand stat_reg    stat;
        rand intr_reg    intr;
        rand scratch_reg scratch;

        function new(string name = "ral_block");
            super.new(name, UVM_NO_COVERAGE);
        endfunction

        virtual function void build();
            default_map = create_map("default_map", 'h0, DW / 8, UVM_LITTLE_ENDIAN);

            ctrl = ctrl_reg::type_id::create("ctrl");
            ctrl.configure(this, null, "");
            ctrl.build();
            default_map.add_reg(ctrl, 'h00, "RW");

            stat = stat_reg::type_id::create("stat");
            stat.configure(this, null, "");
            stat.build();
            default_map.add_reg(stat, 'h04, "RO");

            intr = intr_reg::type_id::create("intr");
            intr.configure(this, null, "");
            intr.build();
            default_map.add_reg(intr, 'h08, "RW");

            scratch = scratch_reg::type_id::create("scratch");
            scratch.configure(this, null, "scratch_q");     // backdoor 경로
            scratch.build();
            default_map.add_reg(scratch, 'h0C, "RW");

            lock_model();
        endfunction
    endclass

    //==========================================================================
    // 4-6. adapter : uvm_reg_bus_op(kind, addr, data, n_bits, byte_en, status) ↔ bus_txn
    //   reg2bus : 모델이 write/read 를 요청 → 버스 item 으로 바꿔 sequencer 에 보낸다
    //   bus2reg : 버스 item(드라이버가 채운 결과 또는 monitor 관찰값) → 모델이 이해하는 형태로
    //   APB/AXI/OSPI 등 버스가 바뀌면 이 클래스만 새로 쓴다. 레지스터 모델은 그대로.
    //==========================================================================
    class bus_adapter extends uvm_reg_adapter;
        `uvm_object_utils(bus_adapter)

        function new(string name = "bus_adapter");
            super.new(name);
            supports_byte_enable = 0;
            provides_responses   = 0;
        endfunction

        virtual function uvm_sequence_item reg2bus(const ref uvm_reg_bus_op rw);
            bus_txn t;
            t       = bus_txn::type_id::create("t");
            t.write = (rw.kind == UVM_WRITE);
            t.addr  = rw.addr[AW-1:0];
            t.data  = rw.data[DW-1:0];
            return t;
        endfunction

        virtual function void bus2reg(uvm_sequence_item bus_item, ref uvm_reg_bus_op rw);
            bus_txn t;
            if (!$cast(t, bus_item)) begin
                `uvm_fatal("CAST", "bus2reg : bus_txn 이 아님")
                return;
            end
            rw.kind   = t.write ? UVM_WRITE : UVM_READ;
            rw.addr   = t.addr;
            rw.data   = t.data;
            rw.status = UVM_IS_OK;
        endfunction
    endclass

    //==========================================================================
    // 4-7. env : agent + 레지스터 모델 + adapter + predictor 연결
    //
    //     rm.ctrl.write() ──▶ default_map ──adapter.reg2bus──▶ sqr ──▶ drv ──▶ DUT
    //                                                                        │
    //     rm (mirror) ◀── predictor ◀──adapter.bus2reg── mon.ap ◀────────────┘
    //==========================================================================
    class ral_env extends uvm_env;
        `uvm_component_utils(ral_env)

        bus_agent                    agt;
        ral_block                    rm;
        bus_adapter                  adapter;
        uvm_reg_predictor #(bus_txn) predictor;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            agt = bus_agent::type_id::create("agt", this);

            rm = ral_block::type_id::create("rm");          // uvm_object → parent 없음
            rm.configure(null, "tb_top.dut");                // 최상위 block 의 HDL 경로
            rm.build();
            rm.reset();                                      // desired/mirrored = 리셋값

            adapter   = bus_adapter::type_id::create("adapter");
            predictor = uvm_reg_predictor #(bus_txn)::type_id::create("predictor", this);
        endfunction

        virtual function void connect_phase(uvm_phase phase);
            rm.default_map.set_sequencer(agt.sqr, adapter); // frontdoor 가 쓸 sequencer
            rm.default_map.set_auto_predict(0);             // explicit prediction
            predictor.map     = rm.default_map;
            predictor.adapter = adapter;
            agt.mon.ap.connect(predictor.bus_in);
        endfunction
    endclass

    //==========================================================================
    // 4-8. test : RAL API 를 순서대로 써 본다
    //   ① 내장 리셋값 검사  ② frontdoor write/read  ③ desired/mirrored/update
    //   ④ mirror(UVM_CHECK) + volatile  ⑤ W1C  ⑥ backdoor peek/poke
    //   ⑦ 모델 순회·주소로 찾기  ⑧ predict 와 mirror 로 다시 맞추기
    //==========================================================================
    class ral_test extends uvm_test;
        `uvm_component_utils(ral_test)

        ral_env        env;
        virtual bus_if vif;
        int unsigned   n_chk = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual bus_if)::get(this, "", "vif", vif))
                `uvm_fatal("NOVIF", "virtual bus_if 를 config_db 에서 못 찾음")
            uvm_config_db#(virtual bus_if)::set(this, "env*", "vif", vif);
            env = ral_env::type_id::create("env", this);
        endfunction

        function void chk(string tag, uvm_reg_data_t got, uvm_reg_data_t expv);
            n_chk++;
            if (got !== expv) `uvm_error("CHK", $sformatf("%s : got=0x%0h exp=0x%0h", tag, got, expv))
            else              `uvm_info ("CHK", $sformatf("%s = 0x%0h", tag, got), UVM_LOW)
        endfunction

        function void chk_ok(string tag, uvm_status_e st);
            if (st != UVM_IS_OK) `uvm_error("STATUS", $sformatf("%s : status=%s", tag, st.name()))
        endfunction

        virtual task run_phase(uvm_phase phase);
            uvm_status_e         st;
            uvm_reg_data_t       data;
            uvm_reg              regs [$];
            uvm_reg              r;
            uvm_reg_hw_reset_seq rst_seq;

            phase.raise_objection(this);
            wait (vif.iRST_N === 1'b1);
            @(posedge vif.iCLK);

            //------------------------------------------------------------------
            // ① 내장 sequence : 모든 레지스터를 읽어 리셋값과 비교
            //    reg sequence 는 모델의 map 이 sequencer 를 알고 있으므로 start(null) 로 돌린다.
            //    틀리면 내부에서 UVM_ERROR → report_phase 에서 FAIL.
            //------------------------------------------------------------------
            rst_seq       = uvm_reg_hw_reset_seq::type_id::create("rst_seq");
            rst_seq.model = env.rm;
            rst_seq.start(null);

            //------------------------------------------------------------------
            // ② frontdoor write / read : 주소 대신 이름
            //    MODE=6, EN=0 → {3'b110, 1'b0} = 4'b1100 = 0xC
            //------------------------------------------------------------------
            env.rm.ctrl.write(st, 'h0C);
            chk_ok("ctrl.write", st);
            env.rm.ctrl.read(st, data);
            chk_ok("ctrl.read", st);
            chk("ctrl.read",        data,                                  'h0C);
            chk("ctrl.mode mirror", env.rm.ctrl.mode.get_mirrored_value(), 'h6);

            //------------------------------------------------------------------
            // ③ desired vs mirrored : set() 은 모델만 바꾼다. update() 가 차이를 버스로 쓴다.
            //    여러 필드를 set 으로 모았다가 update 한 번에 쓰는 것이 흔한 패턴.
            //    EN 이 0→1 이 되므로 DUT 는 다음 사이클 DONE 을 set 한다 (⑤에서 확인).
            //------------------------------------------------------------------
            env.rm.ctrl.en.set(1'b1);
            chk("ctrl desired",            env.rm.ctrl.get(),                'h0D);
            chk("ctrl mirrored (아직)",    env.rm.ctrl.get_mirrored_value(), 'h0C);
            chk("needs_update",            env.rm.ctrl.needs_update(),       1);
            env.rm.ctrl.update(st);
            chk_ok("ctrl.update", st);
            chk("ctrl mirrored (update 후)", env.rm.ctrl.get_mirrored_value(), 'h0D);
            chk("needs_update (update 후)",  env.rm.ctrl.needs_update(),       0);

            //------------------------------------------------------------------
            // ④ mirror(UVM_CHECK) : 읽어서 "읽기 전 mirror" 와 비교, 그다음 mirror 갱신
            //    STAT 의 mirror 는 리셋값 0x1200 이지만 DUT 는 EN_ECHO=1 → 0x1201.
            //    EN_ECHO 는 volatile 이라 비교에서 빠진다 → 에러 없음. VERSION(0x12) 만 비교.
            //    volatile 을 0 으로 바꿔 보면 여기서 UVM_ERROR 가 난다 (직접 해 볼 것).
            //------------------------------------------------------------------
            env.rm.stat.mirror(st, UVM_CHECK);
            chk_ok("stat.mirror", st);
            chk("stat mirrored", env.rm.stat.get_mirrored_value(), 'h1201);

            //------------------------------------------------------------------
            // ⑤ W1C : 1 을 쓰면 지워지는 필드. predictor 가 "W1C" 규칙으로 mirror 를 0 으로 예측.
            //------------------------------------------------------------------
            env.rm.intr.read(st, data);
            chk("intr.done (HW 가 set)", data, 1);
            env.rm.intr.write(st, 1);
            chk_ok("intr.write", st);
            chk("intr mirrored (W1C 예측)", env.rm.intr.get_mirrored_value(), 0);
            env.rm.intr.read(st, data);
            chk("intr.done (clear 후)", data, 0);

            //------------------------------------------------------------------
            // ⑥ backdoor : 버스 없이 HDL 신호(tb_top.dut.scratch_q) 를 직접 읽고 쓴다. 0 시간.
            //    peek/poke 는 항상 backdoor. write/read 도 path 인자로 UVM_BACKDOOR 를 줄 수 있다.
            //    쓰임 : 큰 메모리 초기화, 버스로 못 만드는 상태 강제, 빠른 결과 확인.
            //    주의 : backdoor write 는 DUT 의 쓰기 부수 효과(인터럽트 등) 를 일으키지 않는다.
            //------------------------------------------------------------------
            if ($test$plusargs("NO_BACKDOOR")) begin
                `uvm_info("BD", "+NO_BACKDOOR : backdoor 시연 건너뜀", UVM_LOW)
            end else begin
                env.rm.scratch.write(st, 'hCAFE_F00D);                    // frontdoor
                env.rm.scratch.peek(st, data);                            // backdoor read
                chk("scratch.peek", data, 'hCAFE_F00D);
                env.rm.scratch.poke(st, 'h1234_5678);                     // backdoor write
                chk("scratch mirrored (poke 후)", env.rm.scratch.get_mirrored_value(), 'h1234_5678);
                env.rm.scratch.read(st, data);                            // frontdoor 로 확인
                chk("scratch.read (poke 후)", data, 'h1234_5678);
                env.rm.scratch.write(st, 'hA5A5_A5A5, UVM_BACKDOOR);      // write 의 path 만 바꿈
                env.rm.scratch.read(st, data);
                chk("scratch.read (backdoor write 후)", data, 'hA5A5_A5A5);
            end

            //------------------------------------------------------------------
            // ⑦ 모델 순회 / 주소로 찾기 : "모든 레지스터에 대해 ..." 같은 범용 sequence 의 재료
            //------------------------------------------------------------------
            env.rm.get_registers(regs);
            chk("레지스터 수", regs.size(), 4);
            foreach (regs[i]) begin
                `uvm_info("MAP", $sformatf("%-8s addr=0x%02h mirror=0x%08h",
                          regs[i].get_name(), regs[i].get_address(), regs[i].get_mirrored_value()), UVM_LOW)
            end
            r = env.rm.default_map.get_reg_by_offset('h0C);
            chk("get_reg_by_offset(0x0C) == scratch", (r == env.rm.scratch), 1);

            //------------------------------------------------------------------
            // ⑧ predict : 버스 없이 mirror 만 바꾼다 (DUT 가 다른 경로로 바뀌었을 때 모델을 맞추는 용도)
            //    잘못 predict 하면 모델과 DUT 가 어긋난다 → mirror(UVM_NO_CHECK) 로 다시 읽어 맞춘다.
            //------------------------------------------------------------------
            void'(env.rm.ctrl.predict('h0));
            chk("ctrl mirrored (predict 0)", env.rm.ctrl.get_mirrored_value(), 'h0);
            env.rm.ctrl.mirror(st, UVM_NO_CHECK);
            chk("ctrl mirrored (다시 읽음)", env.rm.ctrl.get_mirrored_value(), 'h0D);

            repeat (2) @(posedge vif.iCLK);
            phase.drop_objection(this);
        endtask

        virtual function void report_phase(uvm_phase phase);
            uvm_report_server svr;
            int               n_err;
            svr   = uvm_report_server::get_server();
            n_err = svr.get_severity_count(UVM_ERROR) + svr.get_severity_count(UVM_FATAL);
            if (n_err == 0) $display("[tb_top] PASS  test=%s checks=%0d", get_type_name(), n_chk);
            else            $display("[tb_top] FAIL  test=%s errors=%0d checks=%0d", get_type_name(), n_err, n_chk);
            // 기대 : [tb_top] PASS  test=ral_test checks=19   (+NO_BACKDOOR 면 checks=15)
        endfunction
    endclass

endpackage


//------------------------------------------------------------------------------
// 5. tb_top
//------------------------------------------------------------------------------
module tb_top;
    import uvm_pkg::*;
    import ex6_11_pkg::*;

    logic clk = 1'b0;
    logic rst_n;

    bus_if #(
        .AW (AW),
        .DW (DW)
    ) u_if (
    /*  input   */  .iCLK   (clk  ),
    /*  input   */  .iRST_N (rst_n)
    );

    reg_dut #(
        .AW (AW),
        .DW (DW)
    ) dut (
    /*  input   */  .iCLK   (clk       ),
    /*  input   */  .iRST_N (rst_n     ),
    /*  input   */  .iSEL   (u_if.sel  ),
    /*  input   */  .iWRITE (u_if.write),
    /*  input   */  .iADDR  (u_if.addr ),
    /*  input   */  .iWDATA (u_if.wdata),
    /*  output  */  .oRDATA (u_if.rdata)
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
    //==========================================================================
    initial begin
        uvm_config_db#(virtual bus_if)::set(null, "uvm_test_top", "vif", u_if);
        run_test("ral_test");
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


//------------------------------------------------------------------------------
// 6. 정리 / 실무 메모
//
//   | 하고 싶은 것                          | 쓰는 것                                         |
//   |---------------------------------------|-------------------------------------------------|
//   | 레지스터 값 쓰기/읽기                 | rm.<reg>.write / read                           |
//   | 필드 몇 개 바꿔서 한 번에 쓰기        | <field>.set(...) 여러 번 → <reg>.update         |
//   | 읽어서 모델과 비교                    | <reg>.mirror(st, UVM_CHECK)                     |
//   | 리셋값 전수 검사                      | uvm_reg_hw_reset_seq                            |
//   | RW 비트 하나씩 0/1 확인               | uvm_reg_bit_bash_seq                            |
//   | 0 시간 확인/강제                      | peek / poke (hdl_path 필요, xrun -access +rw)   |
//   | 다른 master 가 바꾼 것도 모델에 반영  | explicit predictor (auto_predict 끔)            |
//   | 레지스터 랜덤 설정                    | rm.randomize() + rm.update()                    |
//
//   - OSPI 컨트롤러처럼 SystemRDL 이 있으면 PeakRDL-uvm 으로 4-4 ~ 4-5 를 생성하고,
//     adapter(4-6) 와 env 연결(4-7) 만 손으로 쓴다.
//   - HW 가 스스로 바꾸는 필드(status, counter, interrupt) 는 volatile=1 로 두어야
//     mirror 검사에서 거짓 에러가 안 난다. 대신 그 필드는 scoreboard 에서 따로 확인한다.
//   - auto_predict 를 켜고 predictor 도 연결하면 같은 접근이 두 번 예측된다. 둘 중 하나만.
//------------------------------------------------------------------------------
