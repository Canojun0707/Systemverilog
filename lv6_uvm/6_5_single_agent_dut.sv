//==============================================================================
// 파일 : 6_5_single_agent_dut.sv
// 주제 : [Lv.6 / 6-5] ★ 중간 과제 : agent 하나로 DUT 구동 (sync_fifo)
// 실행 : xrun -uvm 6_5_single_agent_dut.sv -top tb_top +UVM_TESTNAME=fifo_basic_test
//        (xsim) xvlog -sv -L uvm 6_5_single_agent_dut.sv
//               xelab tb_top -L uvm -s tb_top
//               xsim tb_top -R --testplusarg UVM_TESTNAME=fifo_basic_test
//------------------------------------------------------------------------------
// 핵심 요약
//   - 6-3(item/sequence) + 6-4(driver/monitor/agent) 를 합쳐 "끝까지 도는" 최소 UVM 환경.
//       tb_top → test → env → agent(sqr, drv, mon) + checker
//   - item 하나 = FIFO 의 한 사이클 동작 (push / pop / 둘 다). driver 는 1 item = 1 사이클 구동.
//   - monitor 는 "요청(그 사이클)" + "결과(다음 사이클)" 를 합쳐서 완성된 transaction 을 만든다.
//       (oRD_VALID/oRD_DATA/oOVERFLOW/oUNDERFLOW 가 1 사이클 뒤에 나오는 레지스터 출력이라서)
//   - checker 는 SV 큐 참조 모델로 매 transaction 을 검사한다 (본격 scoreboard 는 6-8).
//   - test : objection raise → fill / drain / random / drain sequence → 여유 → drop
//==============================================================================
`timescale 1ns/1ps


//------------------------------------------------------------------------------
// 1. 이 과제에서 확인할 것 (읽으면서 체크)
//
//   [ ] tb_top 이 config_db 로 vif 를 넣고 run_test 를 부르는 순서
//   [ ] build(top-down) 에서 env → agent → sqr/drv/mon 이 만들어지는 순서 (print_topology)
//   [ ] connect(bottom-up) 에서 drv ↔ sqr, mon.ap → checker 연결
//   [ ] driver : get_next_item → negedge 구동 → posedge → NBA 로 끄기 → item_done
//   [ ] monitor : posedge 샘플, 결과를 1 사이클 뒤에 붙여서 write
//   [ ] test : objection 이 없으면 run_phase 가 0 시간에 끝난다 (해 볼 것 : raise 를 주석 처리)
//   [ ] 마지막 op 의 결과는 다음 posedge 에 나온다 → drop 전에 여유 시간이 필요한 이유
//
//   transaction 흐름
//     fifo_fill_seq ─┐
//     fifo_drain_seq ┼─▶ agt.sqr ─▶ agt.drv ─▶ u_fifo_if ─▶ dut(sync_fifo)
//     fifo_rand_seq ─┘                              │
//                                                   ▼
//                                   agt.mon ─ap─▶ chk (fifo_checker, 참조 모델)
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 2. DUT : lv2_rtl/2_10_sync_fifo.sv 에서 복사
//   - wr_ok = iWR_EN && !full, rd_ok = iRD_EN && !empty (에지 직전 상태로만 판정)
//   - 읽기 데이터/에러 플래그는 레지스터 출력 : 요청 다음 사이클에 나온다
//------------------------------------------------------------------------------
module sync_fifo #(
    parameter int WIDTH    = 8,
    parameter int DEPTH    = 8,             // 2 의 거듭제곱, 2 이상
    parameter int AF_LEVEL = DEPTH - 2      // count >= AF_LEVEL 이면 almost full
) (
    input  logic                     iCLK,
    input  logic                     iRST_N,
    // write 쪽
    input  logic                     iWR_EN,
    input  logic [WIDTH-1:0]         iWR_DATA,
    // read 쪽
    input  logic                     iRD_EN,
    output logic [WIDTH-1:0]         oRD_DATA,
    output logic                     oRD_VALID,     // iRD_EN 이 받아진 다음 사이클 1
    // 상태
    output logic                     oFULL,
    output logic                     oEMPTY,
    output logic                     oALMOST_FULL,
    output logic [$clog2(DEPTH):0]   oCOUNT,        // 0 ~ DEPTH 이므로 AW+1 비트
    // 에러 (1 사이클 펄스)
    output logic                     oOVERFLOW,     // full 인데 write 시도
    output logic                     oUNDERFLOW     // empty 인데 read 시도
);
    localparam int               AW    = $clog2(DEPTH);
    localparam int               CW    = AW + 1;
    localparam logic [CW-1:0]    AF_TH = CW'(AF_LEVEL);

    logic [WIDTH-1:0] mem [DEPTH];          // 저장 공간
    logic [AW:0]      wr_ptr, rd_ptr;       // 여분 MSB 포함
    logic [AW-1:0]    wr_addr, rd_addr;
    logic             wr_ok, rd_ok;

    assign wr_addr = wr_ptr[AW-1:0];
    assign rd_addr = rd_ptr[AW-1:0];

    always_comb begin
        oEMPTY       = (wr_ptr == rd_ptr);
        oFULL        = (wr_ptr[AW] != rd_ptr[AW]) && (wr_addr == rd_addr);
        oCOUNT       = wr_ptr - rd_ptr;     // CW 비트 모듈러 뺄셈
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

    // 메모리 쓰기 — 리셋 없음 (RAM 추론을 위한 의도적인 예외)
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
// 3. interface : FIFO 핀 전체를 하나로 묶는다
//   - 기본 파라미터(W=8, D=8) 가 package 의 FIFO_W/FIFO_D 와 같아야 한다.
//     다르면 tb_top 의 config_db set 에서 "virtual fifo_if (기본 파라미터) 에
//     다른 파라미터 인스턴스를 넣음" 으로 elaboration 에러가 난다 (안전장치 역할).
//   - interface 를 package 보다 먼저 선언 : package 안 클래스가 virtual fifo_if 를 쓰기 때문.
//------------------------------------------------------------------------------
interface fifo_if #(
    parameter int W = 8,
    parameter int D = 8
) (
    input logic iCLK,
    input logic iRST_N
);
    localparam int CW = $clog2(D) + 1;

    // TB → DUT
    logic          wr_en;
    logic [W-1:0]  wr_data;
    logic          rd_en;
    // DUT → TB
    logic [W-1:0]  rd_data;
    logic          rd_valid;
    logic          full;
    logic          empty;
    logic          almost_full;
    logic [CW-1:0] count;
    logic          ovf;
    logic          udf;
endinterface


//------------------------------------------------------------------------------
// 4. package
//------------------------------------------------------------------------------
package ex6_5_pkg;
    import uvm_pkg::*;
    `include "uvm_macros.svh"

    localparam int FIFO_W  = 8;
    localparam int FIFO_D  = 8;
    localparam int FIFO_CW = $clog2(FIFO_D) + 1;

    //--------------------------------------------------------------------------
    // 4-1. transaction : FIFO 한 사이클 동작 + 관찰 결과
    //
    //   | 필드              | 종류     | 채우는 쪽         | 의미                          |
    //   |-------------------|----------|-------------------|-------------------------------|
    //   | wr, rd, wdata     | 요청     | sequence (rand)   | 이 사이클의 iWR_EN/iRD_EN/data |
    //   | idle              | 제어     | sequence (rand)   | 동작 전 쉬는 사이클 수         |
    //   | full/empty/count  | 관찰(전) | monitor           | 동작 "직전" 상태 (에지 직전)   |
    //   | rvalid/rdata      | 관찰(후) | monitor           | 다음 사이클의 읽기 결과        |
    //   | ovf/udf           | 관찰(후) | monitor           | 다음 사이클의 에러 펄스        |
    //
    //   constraint c_op : wr || rd — item 하나는 반드시 무언가를 한다
    //     (아무것도 안 하는 사이클은 idle 로 표현. "빈 item" 을 만들지 않는다)
    //--------------------------------------------------------------------------
    class fifo_txn extends uvm_sequence_item;
        // 요청
        rand bit                wr;
        rand bit                rd;
        rand bit [FIFO_W-1:0]   wdata;
        rand int unsigned       idle;
        // 관찰 : 동작 직전 상태
        bit                     full;
        bit                     empty;
        bit [FIFO_CW-1:0]       count;
        // 관찰 : 다음 사이클 결과
        bit                     rvalid;
        bit [FIFO_W-1:0]        rdata;
        bit                     ovf;
        bit                     udf;

        constraint c_op   { wr || rd; }
        constraint c_idle { idle dist { 0 := 8, [1:2] :/ 2 }; }

        `uvm_object_utils(fifo_txn)

        function new(string name = "fifo_txn");
            super.new(name);
        endfunction

        virtual function void do_copy(uvm_object rhs);
            fifo_txn rhs_;
            if (!$cast(rhs_, rhs)) begin
                `uvm_fatal("DO_COPY", "rhs 가 fifo_txn 이 아님")
            end
            super.do_copy(rhs);
            wr     = rhs_.wr;
            rd     = rhs_.rd;
            wdata  = rhs_.wdata;
            idle   = rhs_.idle;
            full   = rhs_.full;
            empty  = rhs_.empty;
            count  = rhs_.count;
            rvalid = rhs_.rvalid;
            rdata  = rhs_.rdata;
            ovf    = rhs_.ovf;
            udf    = rhs_.udf;
        endfunction

        // idle 은 제어 노브라 비교 제외. rdata 는 rvalid 일 때만 의미 있음
        virtual function bit do_compare(uvm_object rhs, uvm_comparer comparer);
            fifo_txn rhs_;
            if (!$cast(rhs_, rhs)) return 1'b0;
            return super.do_compare(rhs, comparer) &&
                   (wr     == rhs_.wr    ) && (rd    == rhs_.rd   ) &&
                   (wdata  == rhs_.wdata ) &&
                   (full   == rhs_.full  ) && (empty == rhs_.empty) && (count == rhs_.count) &&
                   (rvalid == rhs_.rvalid) && (!rvalid || (rdata == rhs_.rdata)) &&
                   (ovf    == rhs_.ovf   ) && (udf   == rhs_.udf  );
        endfunction

        function string op_str();
            if (wr && rd) return "WR+RD";
            if (wr)       return "WR   ";
            return "RD   ";
        endfunction

        virtual function string convert2string();
            return $sformatf("%s wdata=%02h | pre: full=%0b empty=%0b cnt=%0d | post: rvalid=%0b rdata=%02h ovf=%0b udf=%0b",
                             op_str(), wdata, full, empty, count, rvalid, rdata, ovf, udf);
        endfunction
    endclass

    typedef uvm_sequencer #(fifo_txn) fifo_sequencer;


    //--------------------------------------------------------------------------
    // 4-2. sequences
    //   fifo_base_seq.do_op(w, r, d) : idle=0 으로 고정한 op 1 개 (명시적 4 단계)
    //   fifo_fill_seq  : write 만 num 번 (data = m_base + i)
    //   fifo_drain_seq : read 만 num 번
    //   fifo_rand_seq  : 랜덤 num 번. mix 로 write 위주 / read 위주 / 반반 선택
    //   sequence 설정값(num, m_base, mix)은 test 가 start 전에 직접 넣는다.
    //   (rand 로 선언하고 randomize() with 로 줘도 된다 — 6-3 의 burst_seq 참고)
    //--------------------------------------------------------------------------
    class fifo_base_seq extends uvm_sequence #(fifo_txn);
        `uvm_object_utils(fifo_base_seq)

        int unsigned num = 1;

        function new(string name = "fifo_base_seq");
            super.new(name);
        endfunction

        task do_op(input bit w, input bit r, input bit [FIFO_W-1:0] d);
            fifo_txn tx;
            tx = fifo_txn::type_id::create("tx");
            start_item(tx);
            if (!tx.randomize() with { wr == w; rd == r; wdata == d; idle == 0; }) begin
                `uvm_fatal("RAND", "do_op randomize 실패")
            end
            finish_item(tx);
        endtask
    endclass

    class fifo_fill_seq extends fifo_base_seq;
        `uvm_object_utils(fifo_fill_seq)

        bit [FIFO_W-1:0] m_base = 8'hA0;

        function new(string name = "fifo_fill_seq");
            super.new(name);
        endfunction

        virtual task body();
            for (int i = 0; i < num; i++) do_op(1'b1, 1'b0, m_base + FIFO_W'(i));
        endtask
    endclass

    class fifo_drain_seq extends fifo_base_seq;
        `uvm_object_utils(fifo_drain_seq)

        function new(string name = "fifo_drain_seq");
            super.new(name);
        endfunction

        virtual task body();
            for (int i = 0; i < num; i++) do_op(1'b0, 1'b1, '0);
        endtask
    endclass

    typedef enum int {
        MIX_BAL = 0,        // 반반
        MIX_WR  = 1,        // write 위주 → full 근처를 자주 친다
        MIX_RD  = 2         // read 위주  → empty 근처를 자주 친다
    } mix_e;

    class fifo_rand_seq extends fifo_base_seq;
        `uvm_object_utils(fifo_rand_seq)

        mix_e mix = MIX_BAL;

        function new(string name = "fifo_rand_seq");
            super.new(name);
        endfunction

        virtual task body();
            fifo_txn tx;
            bit      ok;
            repeat (num) begin
                tx = fifo_txn::type_id::create("tx");
                start_item(tx);
                case (mix)
                    MIX_WR  : ok = tx.randomize() with { wr dist {1 := 8, 0 := 2}; rd dist {1 := 3, 0 := 7}; };
                    MIX_RD  : ok = tx.randomize() with { wr dist {1 := 3, 0 := 7}; rd dist {1 := 8, 0 := 2}; };
                    default : ok = tx.randomize();
                endcase
                if (!ok) begin
                    `uvm_fatal("RAND", "fifo_rand_seq randomize 실패")
                end
                finish_item(tx);
            end
        endtask
    endclass


    //--------------------------------------------------------------------------
    // 4-3. driver : 1 item = 정확히 1 사이클 동작
    //
    //     negedge    : (idle 만큼 더 기다린 뒤) wr_en/rd_en/wr_data 설정
    //     posedge    : DUT 가 이 값으로 동작. 같은 에지에서 wr_en/rd_en <= 0 (NBA)
    //     item_done  : 다음 item 이 바로 오면 다음 negedge 에 다시 설정 → 매 사이클 op 가능
    //
    //       posedge   :  e0        e1        e2        e3
    //       wr_en/rd_en: WR(A0)    WR(A1)    0         RD
    //                                        (idle=1)
    //   나쁜 예 : 끄는 코드 없이 item_done → 다음 item 이 늦게 오면 wr_en=1 이 남아
    //            같은 데이터가 매 사이클 계속 push 된다.
    //--------------------------------------------------------------------------
    class fifo_driver extends uvm_driver #(fifo_txn);
        `uvm_component_utils(fifo_driver)

        virtual fifo_if vif;
        int unsigned    item_cnt = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db #(virtual fifo_if)::get(this, "", "vif", vif)) begin
                `uvm_fatal("NOVIF", {"vif 가 없음 : ", get_full_name()})
            end
        endfunction

        virtual task run_phase(uvm_phase phase);
            vif.wr_en   = 1'b0;
            vif.rd_en   = 1'b0;
            vif.wr_data = '0;
            wait (vif.iRST_N === 1'b1);
            forever begin
                seq_item_port.get_next_item(req);
                @(negedge vif.iCLK);
                repeat (req.idle) @(negedge vif.iCLK);
                vif.wr_en   = req.wr;
                vif.rd_en   = req.rd;
                vif.wr_data = req.wdata;
                @(posedge vif.iCLK);                // 이 에지에서 DUT 가 동작
                vif.wr_en <= 1'b0;
                vif.rd_en <= 1'b0;
                item_cnt++;
                seq_item_port.item_done();
            end
        endtask
    endclass


    //--------------------------------------------------------------------------
    // 4-4. monitor : 요청 + 다음 사이클 결과 → 완성된 transaction
    //
    //   posedge 마다 (에지 직전 값)
    //     ① pend 가 있으면 : 지금 보이는 rd_valid/rd_data/ovf/udf 는 "직전 사이클 op" 의 결과
    //                        → pend 에 채워서 ap.write(pend)
    //     ② 이번 에지에 op 가 있으면 (wr_en || rd_en) : 새 pend 를 만들고
    //                        요청 + 동작 직전 상태(full/empty/count) 를 기록
    //   ①을 ②보다 먼저 : 연속 op 일 때 같은 에지에서 이전 것 완성 + 새것 시작이 일어난다.
    //
    //       posedge :   e0            e1                 e2
    //       핀      :   wr_en=1(A0)   rd_en=1            -
    //       mon     :   pend=WR(A0)   write(WR A0 결과)  write(RD 결과: rvalid=1 rdata=A0)
    //                                 pend=RD
    //--------------------------------------------------------------------------
    class fifo_monitor extends uvm_monitor;
        `uvm_component_utils(fifo_monitor)

        virtual fifo_if                 vif;
        uvm_analysis_port #(fifo_txn)   ap;
        fifo_txn                        pend;
        int unsigned                    obs_cnt = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            ap = new("ap", this);
            if (!uvm_config_db #(virtual fifo_if)::get(this, "", "vif", vif)) begin
                `uvm_fatal("NOVIF", {"vif 가 없음 : ", get_full_name()})
            end
        endfunction

        virtual task run_phase(uvm_phase phase);
            forever begin
                @(posedge vif.iCLK);
                if (vif.iRST_N !== 1'b1) begin
                    pend = null;
                end else begin
                    // ① 직전 op 완성
                    if (pend != null) begin
                        pend.rvalid = vif.rd_valid;
                        pend.rdata  = vif.rd_data;
                        pend.ovf    = vif.ovf;
                        pend.udf    = vif.udf;
                        obs_cnt++;
                        `uvm_info("MON", $sformatf("#%0d %s", obs_cnt, pend.convert2string()), UVM_MEDIUM)
                        ap.write(pend);
                        pend = null;
                    end
                    // ② 이번 op 시작
                    if (vif.wr_en === 1'b1 || vif.rd_en === 1'b1) begin
                        pend       = fifo_txn::type_id::create("pend");
                        pend.wr    = vif.wr_en;
                        pend.rd    = vif.rd_en;
                        pend.wdata = vif.wr_data;
                        pend.full  = vif.full;
                        pend.empty = vif.empty;
                        pend.count = vif.count;
                    end
                end
            end
        endtask
    endclass


    //--------------------------------------------------------------------------
    // 4-5. agent (6-4 와 같은 구조. 여기서는 ACTIVE 만 쓴다)
    //--------------------------------------------------------------------------
    class fifo_agent extends uvm_agent;
        `uvm_component_utils(fifo_agent)

        fifo_sequencer                  sqr;
        fifo_driver                     drv;
        fifo_monitor                    mon;
        uvm_analysis_port #(fifo_txn)   ap;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            mon = fifo_monitor::type_id::create("mon", this);
            if (get_is_active() == UVM_ACTIVE) begin
                sqr = fifo_sequencer::type_id::create("sqr", this);
                drv = fifo_driver::type_id::create("drv", this);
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
    // 4-6. checker : SV 큐 참조 모델 (lv2 2_10 TB 의 체커를 subscriber 로 옮긴 것)
    //   매 transaction 에서
    //     - 동작 직전 상태 비교 : full/empty/count == 모델 크기로 계산한 값
    //     - 판정 : m_wr_ok = wr && !full, m_rd_ok = rd && !empty (DUT 와 같은 정책)
    //     - 결과 비교 : rvalid == m_rd_ok, rdata == pop 한 값, ovf/udf
    //     - 모델 갱신 : pop 먼저, push 나중 (empty 에서 WR+RD 면 read 무시 → 위 판정에서 이미 처리)
    //   기대 transaction 을 fifo_txn 으로 만들어 compare() 하나로 비교 → do_compare 재사용.
    //--------------------------------------------------------------------------
    class fifo_checker extends uvm_subscriber #(fifo_txn);
        `uvm_component_utils(fifo_checker)

        bit [FIFO_W-1:0] model_q [$];
        int unsigned     txn_cnt = 0;
        int unsigned     chk_cnt = 0;
        int unsigned     err_cnt = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void write(fifo_txn t);
            fifo_txn exp_t;
            int      sz;
            bit      m_wr_ok;
            bit      m_rd_ok;

            sz      = model_q.size();
            m_wr_ok = t.wr && (sz != FIFO_D);
            m_rd_ok = t.rd && (sz != 0);

            exp_t        = fifo_txn::type_id::create("exp");
            exp_t.wr     = t.wr;
            exp_t.rd     = t.rd;
            exp_t.wdata  = t.wdata;
            exp_t.full   = (sz == FIFO_D);
            exp_t.empty  = (sz == 0);
            exp_t.count  = FIFO_CW'(sz);
            exp_t.rvalid = m_rd_ok;
            exp_t.rdata  = '0;
            exp_t.ovf    = t.wr && !m_wr_ok;
            exp_t.udf    = t.rd && !m_rd_ok;
            if (m_rd_ok) exp_t.rdata = model_q.pop_front();
            if (m_wr_ok) model_q.push_back(t.wdata);

            txn_cnt++;
            chk_cnt++;
            if (!t.compare(exp_t)) begin
                err_cnt++;
                `uvm_error("CHK", $sformatf("\n  got : %s\n  exp : %s", t.convert2string(), exp_t.convert2string()))
            end
        endfunction
    endclass


    //--------------------------------------------------------------------------
    // 4-7. env : agent 1 개 + checker. 끝에서 "빠진 op 가 없는가" 를 한 번 더 본다
    //   check_phase
    //     - driver 가 보낸 item 수 == checker 가 받은 transaction 수 (모니터 누락/중복 검출)
    //     - 마지막 drain 후 모델이 비었는가
    //--------------------------------------------------------------------------
    class fifo_env extends uvm_env;
        `uvm_component_utils(fifo_env)

        fifo_agent   agt;
        fifo_checker chk;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            agt = fifo_agent::type_id::create("agt", this);
            chk = fifo_checker::type_id::create("chk", this);
        endfunction

        virtual function void connect_phase(uvm_phase phase);
            agt.ap.connect(chk.analysis_export);
        endfunction

        virtual function void check_phase(uvm_phase phase);
            chk.chk_cnt++;
            if (agt.drv.item_cnt != chk.txn_cnt) begin
                chk.err_cnt++;
                `uvm_error("CHK", $sformatf("op 개수 불일치 drv=%0d mon=%0d", agt.drv.item_cnt, chk.txn_cnt))
            end
            chk.chk_cnt++;
            if (chk.model_q.size() != 0) begin
                chk.err_cnt++;
                `uvm_error("CHK", $sformatf("마지막에 모델이 비어 있지 않음 size=%0d", chk.model_q.size()))
            end
        endfunction
    endclass


    //--------------------------------------------------------------------------
    // 4-8. test
    //   시나리오 (총 90 op, 순서는 고정 / 랜덤 구간의 내용만 seed 의존)
    //     A. fill  10 : A0..A7 저장, A8/A9 는 overflow                    (#1  ~ #10)
    //     B. drain 10 : A0..A7 읽기, 마지막 2 번 underflow                 (#11 ~ #20)
    //     C. random 20 x 3 : write 위주 → read 위주 → 반반                 (#21 ~ #80)
    //     D. drain 10 : 남은 것(최대 8 개) 다 읽기 → 모델/DUT 비움          (#81 ~ #90)
    //
    //   기대 monitor 로그 (A, B 구간은 값까지 고정)
    //     #1  WR    wdata=a0 | pre: full=0 empty=1 cnt=0 | post: rvalid=0 rdata=00 ovf=0 udf=0
    //     #8  WR    wdata=a7 | pre: full=0 empty=0 cnt=7 | post: rvalid=0 rdata=00 ovf=0 udf=0
    //     #9  WR    wdata=a8 | pre: full=1 empty=0 cnt=8 | post: rvalid=0 rdata=00 ovf=1 udf=0
    //     #11 RD    wdata=00 | pre: full=1 empty=0 cnt=8 | post: rvalid=1 rdata=a0 ovf=0 udf=0
    //     #18 RD    wdata=00 | pre: full=0 empty=0 cnt=1 | post: rvalid=1 rdata=a7 ovf=0 udf=0
    //     #19 RD    wdata=00 | pre: full=0 empty=1 cnt=0 | post: rvalid=0 rdata=a7 ovf=0 udf=1
    //       (rdata 는 새 read 가 없으면 마지막 값 유지 → #19, #20 은 a7 이 보인다)
    //
    //   drop 전 #50ns : 마지막 op(#90) 의 결과는 그 다음 posedge 에 monitor 가 완성한다.
    //                   바로 drop 하면 #90 이 checker 에 안 들어가 "op 개수 불일치" 에러.
    //--------------------------------------------------------------------------
    class fifo_basic_test extends uvm_test;
        `uvm_component_utils(fifo_basic_test)

        fifo_env env;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env = fifo_env::type_id::create("env", this);
        endfunction

        virtual function void end_of_elaboration_phase(uvm_phase phase);
            uvm_root::get().print_topology();
        endfunction

        virtual task run_phase(uvm_phase phase);
            fifo_fill_seq  s_fill;
            fifo_drain_seq s_drain;
            fifo_rand_seq  s_rand;

            phase.raise_objection(this, "fifo_basic_test 시작");

            // A. fill (DEPTH + 2)
            s_fill        = fifo_fill_seq::type_id::create("s_fill");
            s_fill.num    = FIFO_D + 2;
            s_fill.m_base = 8'hA0;
            s_fill.start(env.agt.sqr);

            // B. drain (DEPTH + 2)
            s_drain     = fifo_drain_seq::type_id::create("s_drain");
            s_drain.num = FIFO_D + 2;
            s_drain.start(env.agt.sqr);

            // C. random : 같은 sequence 객체를 설정만 바꿔 재사용해도 된다
            s_rand     = fifo_rand_seq::type_id::create("s_rand");
            s_rand.num = 20;
            s_rand.mix = MIX_WR;
            s_rand.start(env.agt.sqr);
            s_rand.mix = MIX_RD;
            s_rand.start(env.agt.sqr);
            s_rand.mix = MIX_BAL;
            s_rand.start(env.agt.sqr);

            // D. 마지막 drain
            s_drain.start(env.agt.sqr);

            #50ns;
            phase.drop_objection(this, "fifo_basic_test 끝");
        endtask

        virtual function void report_phase(uvm_phase phase);
            uvm_report_server svr;
            int               n_err;
            svr   = uvm_report_server::get_server();
            n_err = svr.get_severity_count(UVM_ERROR) + svr.get_severity_count(UVM_FATAL);
            $display("[ex6_5] drv=%0d mon=%0d", env.agt.drv.item_cnt, env.chk.txn_cnt);   // drv=90 mon=90
            if (n_err == 0) $display("[ex6_5] PASS  checks=%0d", env.chk.chk_cnt);         // checks=92
            else            $display("[ex6_5] FAIL  errors=%0d checks=%0d", n_err, env.chk.chk_cnt);
        endfunction
    endclass

endpackage


//------------------------------------------------------------------------------
// 5. tb_top
//   - 클럭(10ns), 리셋, interface, DUT, config_db set, run_test
//   - DUT 포트를 interface 신호에 직접 연결. 출력 포트 → interface 변수 연결은
//     암묵적 연속 할당이라 TB 가 그 신호에 쓰면 안 된다 (다중 드라이버).
//   - 기대 출력 (끝 부분)
//       [ex6_5] drv=90 mon=90
//       [ex6_5] PASS  checks=92        (90 transaction + 개수 1 + 모델 비었음 1)
//       --- UVM Report Summary ---  UVM_ERROR : 0  UVM_FATAL : 0
//   - monitor 로그를 끄려면 +UVM_VERBOSITY=UVM_LOW
//   - 해 볼 것 : DUT 의 wr_ok 를 iWR_EN 만으로 바꾸면(full 무시) #10 에서 checker 가 잡는다.
//       #9 자체는 pre(full=1 cnt=8)/post(ovf=1) 가 모두 기대와 같아서 통과한다.
//       하지만 #9 에서 wr_ptr 가 9 로 넘어가 #10 의 pre 가 full=0 cnt=9 → 기대(full=1 cnt=8) 와 다름.
//------------------------------------------------------------------------------
module tb_top;
    import uvm_pkg::*;
    import ex6_5_pkg::*;

    logic clk = 1'b0;
    logic rst_n;

    //==========================================================================
    // interface + DUT
    //==========================================================================
    fifo_if #(
        .W (FIFO_W),
        .D (FIFO_D)
    ) u_fifo_if (
    /*  input   */  .iCLK   (clk  ),
    /*  input   */  .iRST_N (rst_n)
    );

    sync_fifo #(
        .WIDTH    (FIFO_W    ),
        .DEPTH    (FIFO_D    ),
        .AF_LEVEL (FIFO_D - 2)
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
    // 클럭, 리셋 (negedge 에서 해제 → 첫 posedge 와 경쟁 없음)
    //==========================================================================
    always #5 clk = ~clk;

    initial begin
        rst_n = 1'b0;
        repeat (3) @(posedge clk);
        @(negedge clk) rst_n = 1'b1;
    end

    //==========================================================================
    // vif 전달 + test 시작
    //   경로 "uvm_test_top.env.agt.*" → agt 아래 drv, mon 이 같은 vif 를 받는다
    //==========================================================================
    initial begin
        uvm_config_db #(virtual fifo_if)::set(null, "uvm_test_top.env.agt.*", "vif", u_fifo_if);
        run_test("fifo_basic_test");
    end

    initial begin
        $dumpfile("ex6_5.vcd");
        $dumpvars(0, tb_top);
    end

    initial begin
        #1ms;
        $display("[ex6_5] TIMEOUT");
        $finish;
    end
endmodule
