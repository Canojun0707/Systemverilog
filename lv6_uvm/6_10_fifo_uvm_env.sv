//==============================================================================
// 파일 : 6_10_fifo_uvm_env.sv
// 주제 : [Lv.6 / 6-10] ★ 졸업 과제 : sync_fifo 검증 환경을 UVM 으로 이식
// 실행 : xrun -sv -uvm 6_10_fifo_uvm_env.sv -top tb_top +UVM_TESTNAME=fifo_random_test
//        (xsim) xvlog -sv -L uvm 6_10_fifo_uvm_env.sv
//               xelab tb_top -L uvm -s tb_top -debug typical   (UVM 관련 에러가 나면 -relax 추가)
//               xsim tb_top -R --testplusarg UVM_TESTNAME=fifo_random_test
//        테스트 : fifo_smoke_test(기본값) / fifo_random_test / fifo_override_test
//------------------------------------------------------------------------------
// 핵심 요약
//   - Lv.4 계층형 TB(generator/driver/monitor/scoreboard/env) 의 "역할" 은 그대로 두고
//     연결 방식만 UVM 표준으로 바꾼다 : mailbox → TLM, new(vif) → config_db,
//     env.run() 의 fork → phase, done event → objection.
//   - 자극 1 개 = fifo_item 1 개 = 정확히 1 사이클 (wr_en, rd_en, wr_data).
//   - 입력 monitor → predictor(참조 모델) → 기대값 ─┐
//     출력 monitor ─────────────────────────── 실제값 ┴→ scoreboard (순서대로 비교)
//   - 커버리지는 uvm_subscriber 안의 covergroup (Lv.5 의 것 이식), SVA 는 bind 로 DUT 에 붙인다.
//   - 테스트 3 개 : smoke(directed), random(가중치 랜덤), override(factory override 시연).
//   - 1 개 파일로 컴파일된다 : DUT → 파라미터 package → interface → SVA → UVM package → tb_top 순서.
//==============================================================================
`timescale 1ns/1ps
`include "uvm_macros.svh"


//------------------------------------------------------------------------------
// 0. Lv.4 / Lv.5 클래스 → UVM 대응표 (Lv.4 4-8, Lv.5 5-4 의 구조 기준. 이름이 다르면 역할로 대응)
//
//   | Lv.4 / Lv.5 (순수 SV 클래스)          | Lv.6 UVM (이 파일)                          | 바뀐 점                                   |
//   |---------------------------------------|---------------------------------------------|-------------------------------------------|
//   | fifo_txn (class, rand 필드)           | fifo_item extends uvm_sequence_item         | factory 등록, copy/compare/convert2string |
//   | fifo_generator (for 루프 + mailbox)   | fifo_*_seq extends uvm_sequence             | 시나리오를 클래스로 분리, 재사용/조합      |
//   | gen2drv mailbox                       | fifo_sequencer + seq_item_port              | 요청/응답 핸드셰이크 (item_done)          |
//   | fifo_driver (mbx.get → vif 구동)      | fifo_driver extends uvm_driver              | get_next/try_next_item, item_done         |
//   | fifo_monitor (mbx.put)                | fifo_in_monitor / fifo_out_monitor          | analysis_port.write (1:N 방송)            |
//   | fifo_scoreboard (model_q 내장)        | fifo_predictor + fifo_scoreboard            | 모델과 비교기를 분리 → 모델 교체 쉬움      |
//   | fifo_coverage (Lv.5 covergroup)       | fifo_coverage extends uvm_subscriber        | write() 에서 sample                       |
//   | fifo_env (new(vif), run() 에서 fork)  | fifo_env extends uvm_env                    | build/connect/run phase 가 순서를 보장    |
//   | env 생성자 인자 (vif, 개수 등)        | fifo_env_cfg + uvm_config_db                | 계층 어디서든 get, 테스트가 설정          |
//   | program/module 의 initial 시나리오    | fifo_base_test 와 파생 테스트               | +UVM_TESTNAME 으로 재컴파일 없이 선택      |
//   | done event / repeat 후 $finish        | raise/drop_objection                        | 모든 objection 이 내려가면 자동 종료       |
//   | Lv.5 assertion (TB 모듈 안)           | fifo_sva + bind                             | DUT 소스 수정 없이 부착                    |
//   | 클래스 교체 = 코드 수정               | factory override (type / inst)              | 테스트 한 줄로 교체 (5-12 절 override_test)   |
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 1. DUT : lv2_rtl/2_10_sync_fifo.sv 에서 복사 (주석 축약, 동작 동일)
//    정책 : wr_ok = iWR_EN && !full, rd_ok = iRD_EN && !empty (에지 직전 상태로만 판정)
//           읽기는 레지스터 출력 → iRD_EN 다음 사이클에 oRD_VALID/oRD_DATA
//           overflow/underflow 는 시도한 다음 사이클 1 사이클 펄스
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

    always_ff @(posedge iCLK) begin                 // RAM : 의도적으로 리셋 없음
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
// 2. 파라미터 package
//    - interface 와 UVM 클래스가 같은 폭을 써야 하므로 한 곳에 모은다.
//    - interface 를 파라미터화(#(WIDTH)) 하면 virtual interface 타입도 virtual fifo_if #(8,8)
//      처럼 매번 파라미터를 적어야 해서 클래스가 지저분해진다 → 입문 단계에서는 package 상수.
//    - 이름을 FIFO_ 로 시작 : uvm_pkg::* 와 같이 wildcard import 해도 충돌할 일이 없게.
//------------------------------------------------------------------------------
package fifo_params_pkg;
    localparam int FIFO_WIDTH = 8;
    localparam int FIFO_DEPTH = 8;
    localparam int FIFO_AF    = FIFO_DEPTH - 2;
    localparam int FIFO_CW    = $clog2(FIFO_DEPTH) + 1;     // count 폭 (0 ~ DEPTH)
endpackage


//------------------------------------------------------------------------------
// 3. interface + clocking block
//
//    drv_cb : output skew #1 → posedge 후 1ns 에 신호가 바뀐다. DUT 는 다음 posedge 에 샘플.
//    mon_cb : input skew #1step → posedge "직전" 값을 샘플 (DUT 의 NBA 갱신과 경쟁 없음)
//
//      clk      : __|‾‾|__|‾‾|__|‾‾|__
//      edge     :    e0    e1    e2
//      drv 대입 :    ↑(e0 에서 wr_en <= 1)
//      wr_en    : ____|‾‾‾‾‾|_______       (e0 + 1ns 에 상승, e1 + 1ns 에 하강)
//      DUT 샘플 :          ↑ e1 에서 write
//      mon_cb   :          ↑ e1 에서 wr_en=1 로 보임 (#1step = e1 직전 값)
//      rd_valid 등 출력 : e1 의 결과는 e2 에서 mon_cb 로 보인다 (1 사이클 뒤)
//
//    나쁜 예 : 드라이버가 @(posedge clk) 직후 블로킹 대입(vif.wr_en = 1)
//      → 같은 타임스텝의 DUT always_ff 가 새 값을 볼지 옛 값을 볼지 스케줄 순서에 따라 갈린다.
//------------------------------------------------------------------------------
interface fifo_if (
    input logic iCLK,
    input logic iRST_N
);
    import fifo_params_pkg::*;

    // TB → DUT (clocking block 이 구동. 리셋 중 X 를 막으려고 초기값을 준다)
    logic                   wr_en   = 1'b0;
    logic                   rd_en   = 1'b0;
    logic [FIFO_WIDTH-1:0]  wr_data = '0;
    // DUT → TB
    logic [FIFO_WIDTH-1:0]  rd_data;
    logic                   rd_valid;
    logic                   full;
    logic                   empty;
    logic                   almost_full;
    logic [FIFO_CW-1:0]     count;
    logic                   overflow;
    logic                   underflow;

    clocking drv_cb @(posedge iCLK);
        default input #1step output #1;
        output wr_en, rd_en, wr_data;
        input  full, empty;
    endclocking

    clocking mon_cb @(posedge iCLK);
        default input #1step;
        input iRST_N, wr_en, rd_en, wr_data;
        input rd_data, rd_valid, full, empty, almost_full, count, overflow, underflow;
    endclocking

    // modport : 누가 어떤 clocking block 을 쓰는지 문서화. 이 파일의 클래스는 단순하게
    //           "virtual fifo_if" 전체 핸들을 쓴다 (virtual fifo_if.drv_mp 로 좁혀도 된다).
    modport drv_mp (clocking drv_cb, input iRST_N);
    modport mon_mp (clocking mon_cb);
endinterface


//------------------------------------------------------------------------------
// 4. SVA checker (Lv.5 의 assertion 이식) — tb_top 안의 bind 로 sync_fifo 에 부착
//    - 포트는 전부 입력 → i 접두어. DUT 출력(oFULL) 을 iFULL 로 받는다.
//    - 실패 메시지를 `uvm_error 로 내면 UVM report server 가 개수를 세어
//      test 의 PASS/FAIL 판정에 자동으로 포함된다 ($error 는 UVM 이 모른다).
//    - 모듈이라 합성 툴에 넣으면 안 된다 (bind 는 시뮬/포멀 전용 파일 목록에만).
//------------------------------------------------------------------------------
module fifo_sva #(
    parameter int DEPTH = 8,
    parameter int CW    = $clog2(DEPTH) + 1
) (
    input logic             iCLK,
    input logic             iRST_N,
    input logic             iWR_EN,
    input logic             iRD_EN,
    input logic             iRD_VALID,
    input logic             iFULL,
    input logic             iEMPTY,
    input logic [CW-1:0]    iCOUNT,
    input logic             iOVERFLOW,
    input logic             iUNDERFLOW
);
    import uvm_pkg::*;

    // (a) full 과 empty 는 동시에 1 이 될 수 없다
    a_mutex : assert property (@(posedge iCLK) disable iff (!iRST_N)
                               !(iFULL && iEMPTY))
        else `uvm_error("SVA", "full 과 empty 가 동시에 1")

    // (b) 플래그와 count 의 일관성
    a_full_cnt : assert property (@(posedge iCLK) disable iff (!iRST_N)
                                  iFULL == (iCOUNT == CW'(DEPTH)))
        else `uvm_error("SVA", $sformatf("full=%b 인데 count=%0d", iFULL, iCOUNT))

    a_empty_cnt : assert property (@(posedge iCLK) disable iff (!iRST_N)
                                   iEMPTY == (iCOUNT == '0))
        else `uvm_error("SVA", $sformatf("empty=%b 인데 count=%0d", iEMPTY, iCOUNT))

    // (c) 에러 펄스 : 시도한 다음 사이클에 정확히 올라온다
    a_ovf : assert property (@(posedge iCLK) disable iff (!iRST_N)
                             (iWR_EN && iFULL) |=> iOVERFLOW)
        else `uvm_error("SVA", "full 에 write 했는데 overflow 가 안 올라옴")

    a_udf : assert property (@(posedge iCLK) disable iff (!iRST_N)
                             (iRD_EN && iEMPTY) |=> iUNDERFLOW)
        else `uvm_error("SVA", "empty 에 read 했는데 underflow 가 안 올라옴")

    // (d) 읽기 지연 = 1 사이클 (받아진 read 의 다음 사이클에 rd_valid)
    a_rd_lat : assert property (@(posedge iCLK) disable iff (!iRST_N)
                                (iRD_EN && !iEMPTY) |=> iRD_VALID)
        else `uvm_error("SVA", "read 다음 사이클에 rd_valid 없음")

    // (e) 아무 요청이 없으면 count 유지, write 만 받아지면 +1
    a_cnt_hold : assert property (@(posedge iCLK) disable iff (!iRST_N)
                                  (!iWR_EN && !iRD_EN) |=> $stable(iCOUNT))
        else `uvm_error("SVA", "idle 인데 count 변함")

    a_cnt_inc : assert property (@(posedge iCLK) disable iff (!iRST_N)
                                 (iWR_EN && !iFULL && !(iRD_EN && !iEMPTY)) |=> (iCOUNT == $past(iCOUNT) + 1'b1))
        else `uvm_error("SVA", "write 만 받아졌는데 count+1 아님")

    // (f) cover : 시나리오가 실제로 일어났는지 (fail 이 아니라 "도달" 확인)
    c_full_to_empty : cover property (@(posedge iCLK) disable iff (!iRST_N)
                                      iFULL ##[1:$] iEMPTY);
    c_simul_full    : cover property (@(posedge iCLK) disable iff (!iRST_N)
                                      iFULL && iWR_EN && iRD_EN);
endmodule


//------------------------------------------------------------------------------
// 5. UVM package — 클래스 선언 순서 = 사용 순서 (forward typedef 없이 컴파일되게)
//    item → sequence → sequencer → driver → monitor → cfg → agent → predictor → scoreboard
//    → coverage → env → test
//------------------------------------------------------------------------------
package fifo_uvm_pkg;
    import uvm_pkg::*;
    import fifo_params_pkg::*;

    typedef enum bit [1:0] {ST_EMPTY, ST_MID, ST_FULL} fifo_state_e;

    //==========================================================================
    // 5-1. fifo_item : 자극 필드(rand) + 관찰 필드(monitor 가 채움)
    //   - 하나의 클래스로 자극/관찰을 같이 쓰는 것은 Lv.4 fifo_txn 과 같은 방식.
    //   - 관찰 필드는 logic(4-state) → X 가 나와도 숨겨지지 않는다 (!== 로 비교).
    //   - field macro(`uvm_field_*) 대신 do_copy/do_compare 를 직접 쓴다 : 느리지 않고 디버그 쉬움.
    //==========================================================================
    class fifo_item extends uvm_sequence_item;
        `uvm_object_utils(fifo_item)

        rand bit                    wr_en;
        rand bit                    rd_en;
        rand bit [FIFO_WIDTH-1:0]   wr_data;

        logic                       rd_valid;
        logic [FIFO_WIDTH-1:0]      rd_data;
        logic                       full;
        logic                       empty;
        logic                       almost_full;
        logic [FIFO_CW-1:0]         count;
        logic                       overflow;
        logic                       underflow;

        function new(string name = "fifo_item");
            super.new(name);
        endfunction

        virtual function void do_copy(uvm_object rhs);
            fifo_item rhs_;
            if (!$cast(rhs_, rhs)) `uvm_fatal("COPY", "fifo_item 이 아닌 객체를 copy")
            super.do_copy(rhs);
            wr_en       = rhs_.wr_en;
            rd_en       = rhs_.rd_en;
            wr_data     = rhs_.wr_data;
            rd_valid    = rhs_.rd_valid;
            rd_data     = rhs_.rd_data;
            full        = rhs_.full;
            empty       = rhs_.empty;
            almost_full = rhs_.almost_full;
            count       = rhs_.count;
            overflow    = rhs_.overflow;
            underflow   = rhs_.underflow;
        endfunction

        // compare() 가 부르는 훅 : 자극 필드 기준 비교
        virtual function bit do_compare(uvm_object rhs, uvm_comparer comparer);
            fifo_item rhs_;
            if (!$cast(rhs_, rhs)) return 0;
            return super.do_compare(rhs, comparer) &&
                   (wr_en === rhs_.wr_en) && (rd_en === rhs_.rd_en) && (wr_data === rhs_.wr_data);
        endfunction

        // scoreboard 전용 : "출력" 필드만 비교. rd_data 는 rd_valid 일 때만 의미 있음
        function bit out_match(fifo_item act);
            if (rd_valid  !== act.rd_valid ) return 0;
            if (overflow  !== act.overflow ) return 0;
            if (underflow !== act.underflow) return 0;
            if (rd_valid && (rd_data !== act.rd_data)) return 0;
            return 1;
        endfunction

        virtual function string convert2string();
            return $sformatf("wr=%0b rd=%0b wd=%h | rv=%b rd=%h ovf=%b udf=%b full=%b empty=%b cnt=%0d",
                             wr_en, rd_en, wr_data, rd_valid, rd_data, overflow, underflow,
                             full, empty, count);
        endfunction
    endclass

    // factory override 용 파생 item : 데이터를 경계 패턴으로만 (cp_data 커버리지 채우기)
    //   주의 : fill/simul seq 처럼 wr_data 를 == 로 고정하는 sequence 와 같이 쓰면
    //          constraint 충돌 → randomize 실패. 그래서 override_test 는 random/drain 만 쓴다.
    class fifo_corner_item extends fifo_item;
        `uvm_object_utils(fifo_corner_item)
        constraint c_corner {
            wr_data inside {{FIFO_WIDTH{1'b0}}, {FIFO_WIDTH{1'b1}},
                            {(FIFO_WIDTH/2){2'b01}}, {(FIFO_WIDTH/2){2'b10}}};
        }
        function new(string name = "fifo_corner_item");
            super.new(name);
        endfunction
    endclass

    //==========================================================================
    // 5-2. sequences : Lv.4 generator 의 for 루프를 시나리오별 클래스로 분리
    //   start_item → randomize → finish_item (late randomization : 드라이버가 받을 준비가
    //   됐을 때 랜덤화 → 그 시점 상태를 constraint 에 반영할 수 있다).
    //   `uvm_do 매크로는 UVM 1.2 / 1800.2 사이에 인자가 바뀌어서 쓰지 않는다.
    //   item 생성은 반드시 type_id::create (new 로 만들면 factory override 가 안 먹힌다).
    //==========================================================================
    class fifo_base_seq extends uvm_sequence #(fifo_item);
        `uvm_object_utils(fifo_base_seq)
        int unsigned            n_items   = 10;
        bit [FIFO_WIDTH-1:0]    data_base = '0;

        function new(string name = "fifo_base_seq");
            super.new(name);
        endfunction

        // 1 사이클짜리 동작 하나. fix_data=1 이면 wr_data 를 data_val 로 고정
        //   (inline constraint 안의 이름은 item 필드를 먼저 찾으므로 인자 이름을 겹치지 않게)
        protected task send_op(bit op_wr, bit op_rd, bit fix_data, bit [FIFO_WIDTH-1:0] data_val);
            fifo_item item;
            item = fifo_item::type_id::create("item");
            start_item(item);
            if (!item.randomize() with { wr_en == op_wr;
                                         rd_en == op_rd;
                                         fix_data -> (wr_data == data_val); })
                `uvm_error("RAND", "fifo_item randomize 실패")
            finish_item(item);
        endtask
    endclass

    class fifo_fill_seq extends fifo_base_seq;          // write 만 n 번 (기본 DEPTH+2 → overflow 2)
        `uvm_object_utils(fifo_fill_seq)
        function new(string name = "fifo_fill_seq");
            super.new(name);
            n_items   = FIFO_DEPTH + 2;
            data_base = 'hA0;
        endfunction
        virtual task body();
            for (int i = 0; i < n_items; i++) send_op(1'b1, 1'b0, 1'b1, FIFO_WIDTH'(data_base + i));
        endtask
    endclass

    class fifo_drain_seq extends fifo_base_seq;         // read 만 n 번 (기본 DEPTH+2)
        `uvm_object_utils(fifo_drain_seq)
        function new(string name = "fifo_drain_seq");
            super.new(name);
            n_items = FIFO_DEPTH + 2;
        endfunction
        virtual task body();
            repeat (n_items) send_op(1'b0, 1'b1, 1'b0, '0);
        endtask
    endclass

    class fifo_simul_seq extends fifo_base_seq;         // 같은 사이클 read + write
        `uvm_object_utils(fifo_simul_seq)
        function new(string name = "fifo_simul_seq");
            super.new(name);
            n_items   = 3;
            data_base = 'hB0;
        endfunction
        virtual task body();
            for (int i = 0; i < n_items; i++) send_op(1'b1, 1'b1, 1'b1, FIFO_WIDTH'(data_base + i));
        endtask
    endclass

    class fifo_random_seq extends fifo_base_seq;        // wr/rd 확률을 knob 으로
        `uvm_object_utils(fifo_random_seq)
        int unsigned wr_pct = 50;                       // 0 ~ 100
        int unsigned rd_pct = 50;
        function new(string name = "fifo_random_seq");
            super.new(name);
            n_items = 200;
        endfunction
        virtual task body();
            fifo_item item;
            repeat (n_items) begin
                item = fifo_item::type_id::create("item");
                start_item(item);
                if (!item.randomize() with { wr_en dist {1'b1 := wr_pct, 1'b0 := 100 - wr_pct};
                                             rd_en dist {1'b1 := rd_pct, 1'b0 := 100 - rd_pct}; })
                    `uvm_error("RAND", "fifo_item randomize 실패")
                finish_item(item);                      // wr=rd=0 이면 idle 1 사이클
            end
        endtask
    endclass

    //==========================================================================
    // 5-3. sequencer : 기능 추가는 없지만 이름 있는 클래스로 두면 override / 디버그가 편하다
    //==========================================================================
    class fifo_sequencer extends uvm_sequencer #(fifo_item);
        `uvm_component_utils(fifo_sequencer)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
    endclass

    //==========================================================================
    // 5-4. driver : 매 posedge 마다 item 1 개 (없으면 idle)
    //   get_next_item 은 item 이 올 때까지 블록 → 그동안 이전 wr_en=1 이 계속 남는 버그.
    //   try_next_item 은 없으면 null → idle 을 구동하고 다음 사이클로. (사이클 정확한 버스에 적합)
    //   item 이 연속으로 오면 사이클마다 하나씩 → 최대 처리량 (back-to-back).
    //   (가정) 시뮬 중간 리셋은 없다. 있으면 reset 감시 fork 로 확장해야 함.
    //==========================================================================
    class fifo_driver extends uvm_driver #(fifo_item);
        `uvm_component_utils(fifo_driver)
        virtual fifo_if vif;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual task run_phase(uvm_phase phase);
            wait (vif.iRST_N === 1'b1);
            forever begin
                @(vif.drv_cb);
                seq_item_port.try_next_item(req);
                if (req == null) begin
                    drive_idle();
                end else begin
                    drive_item(req);
                    seq_item_port.item_done();
                end
            end
        endtask

        // clocking block 대입(<=) : 이번 에지 + output skew(#1) 에 반영 → DUT 는 다음 에지에 샘플
        virtual task drive_item(fifo_item t);
            vif.drv_cb.wr_en   <= t.wr_en;
            vif.drv_cb.rd_en   <= t.rd_en;
            vif.drv_cb.wr_data <= t.wr_data;
        endtask

        virtual task drive_idle();                      // virtual : 파생 driver 가 바꿀 수 있게
            vif.drv_cb.wr_en   <= 1'b0;
            vif.drv_cb.rd_en   <= 1'b0;
        endtask
    endclass

    // override 시연용 : idle 사이클에 wr_data 를 랜덤 쓰레기로 흔든다
    //   → "wr_en=0 이면 데이터는 무시" 를 검증. scoreboard 는 그대로 PASS 해야 정상.
    class fifo_noisy_driver extends fifo_driver;
        `uvm_component_utils(fifo_noisy_driver)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
        virtual task drive_idle();
            vif.drv_cb.wr_en   <= 1'b0;
            vif.drv_cb.rd_en   <= 1'b0;
            vif.drv_cb.wr_data <= FIFO_WIDTH'($urandom);
        endtask
    endclass

    //==========================================================================
    // 5-5. env config object : Lv.4 에서 생성자 인자로 넘기던 것들을 한 객체로
    //   test 가 만들어 config_db 로 "env*" 아래 전체에 뿌린다 → 각 컴포넌트가 get.
    //==========================================================================
    class fifo_env_cfg extends uvm_object;
        `uvm_object_utils(fifo_env_cfg)
        virtual fifo_if             vif;
        uvm_active_passive_enum     is_active      = UVM_ACTIVE;
        bit                         has_scoreboard = 1'b1;
        bit                         has_coverage   = 1'b1;
        int unsigned                drain_cycles   = 5;     // 마지막 자극 후 출력이 나올 때까지 대기

        function new(string name = "fifo_env_cfg");
            super.new(name);
        endfunction
    endclass

    //==========================================================================
    // 5-6. monitors : mon_cb(#1step) 로 에지 직전 값 → 경쟁 없음
    //   in_mon  : 요청이 있는 사이클(wr_en|rd_en) 의 자극 + 그 순간 상태(full/empty/count)
    //   out_mon : 출력 이벤트(rd_valid / overflow / underflow) 가 있는 사이클
    //   매 샘플마다 새 item 을 만든다 : 같은 핸들을 재사용하면 구독자가 저장해 둔 값이 덮어써짐.
    //==========================================================================
    class fifo_in_monitor extends uvm_monitor;
        `uvm_component_utils(fifo_in_monitor)
        virtual fifo_if                 vif;
        uvm_analysis_port #(fifo_item)  ap;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            ap = new("ap", this);
        endfunction

        virtual task run_phase(uvm_phase phase);
            fifo_item t;
            forever begin
                @(vif.mon_cb);
                if (vif.mon_cb.iRST_N !== 1'b1) continue;
                if (vif.mon_cb.wr_en !== 1'b0 || vif.mon_cb.rd_en !== 1'b0) begin   // X 도 잡는다
                    // fifo_item 의 wr_en/rd_en/wr_data 는 bit(2-state) → X 를 대입하면 0 으로 바뀌어
                    // 숨겨진다. 그래서 item 에 담기 "전" 에 여기서 직접 X 검사를 한다.
                    if ($isunknown({vif.mon_cb.wr_en, vif.mon_cb.rd_en}) ||
                        (vif.mon_cb.wr_en === 1'b1 && $isunknown(vif.mon_cb.wr_data)))
                        `uvm_error("INMON", "입력 신호에 X/Z (wr_en/rd_en 또는 write 중인 wr_data)")
                    t             = fifo_item::type_id::create("t_in");
                    t.wr_en       = vif.mon_cb.wr_en;
                    t.rd_en       = vif.mon_cb.rd_en;
                    t.wr_data     = vif.mon_cb.wr_data;
                    t.full        = vif.mon_cb.full;
                    t.empty       = vif.mon_cb.empty;
                    t.almost_full = vif.mon_cb.almost_full;
                    t.count       = vif.mon_cb.count;
                    ap.write(t);
                end
            end
        endtask
    endclass

    class fifo_out_monitor extends uvm_monitor;
        `uvm_component_utils(fifo_out_monitor)
        virtual fifo_if                 vif;
        uvm_analysis_port #(fifo_item)  ap;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            ap = new("ap", this);
        endfunction

        virtual task run_phase(uvm_phase phase);
            fifo_item t;
            forever begin
                @(vif.mon_cb);
                if (vif.mon_cb.iRST_N !== 1'b1) continue;
                if (vif.mon_cb.rd_valid  !== 1'b0 ||
                    vif.mon_cb.overflow  !== 1'b0 ||
                    vif.mon_cb.underflow !== 1'b0) begin
                    t           = fifo_item::type_id::create("t_out");
                    t.rd_valid  = vif.mon_cb.rd_valid;
                    t.rd_data   = vif.mon_cb.rd_data;
                    t.overflow  = vif.mon_cb.overflow;
                    t.underflow = vif.mon_cb.underflow;
                    ap.write(t);
                end
            end
        endtask
    endclass

    //==========================================================================
    // 5-7. agent : sequencer + driver + 두 monitor 를 묶음. passive 면 monitor 만.
    //   ap_in/ap_out 은 monitor 포트의 "별명" → env 는 agent 내부 구조를 몰라도 된다.
    //   connect_phase 는 bottom-up 이라 env.connect_phase 보다 먼저 실행 → 별명이 준비돼 있다.
    //==========================================================================
    class fifo_agent extends uvm_agent;
        `uvm_component_utils(fifo_agent)
        fifo_env_cfg                    cfg;
        fifo_sequencer                  sqr;
        fifo_driver                     drv;
        fifo_in_monitor                 in_mon;
        fifo_out_monitor                out_mon;
        uvm_analysis_port #(fifo_item)  ap_in;
        uvm_analysis_port #(fifo_item)  ap_out;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db #(fifo_env_cfg)::get(this, "", "cfg", cfg))
                `uvm_fatal("NOCFG", "fifo_env_cfg 를 config_db 에서 못 찾음")
            in_mon  = fifo_in_monitor::type_id::create("in_mon",  this);
            out_mon = fifo_out_monitor::type_id::create("out_mon", this);
            if (cfg.is_active == UVM_ACTIVE) begin
                sqr = fifo_sequencer::type_id::create("sqr", this);
                drv = fifo_driver::type_id::create("drv", this);     // override 대상
            end
        endfunction

        virtual function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            in_mon.vif  = cfg.vif;
            out_mon.vif = cfg.vif;
            ap_in       = in_mon.ap;
            ap_out      = out_mon.ap;
            if (cfg.is_active == UVM_ACTIVE) begin
                drv.vif = cfg.vif;
                drv.seq_item_port.connect(sqr.seq_item_export);
            end
        endfunction
    endclass

    //==========================================================================
    // 5-8. predictor (참조 모델) : Lv.4 scoreboard 안의 model_q 를 떼어 낸 것
    //   입력 item 1 개 (에지 k 의 요청 + 에지 k 직전 상태) 를 받아
    //     1) 상태 비교 : DUT 의 full/empty/count/almost_full 이 모델 크기와 맞는가
    //     2) 모델 갱신 : 판정은 갱신 "전" 크기로 (DUT 정책과 동일)
    //     3) 출력 이벤트가 생기면 기대 item 을 scoreboard 로 → 실제 출력은 에지 k+1 에 관찰됨
    //==========================================================================
    class fifo_predictor extends uvm_subscriber #(fifo_item);
        `uvm_component_utils(fifo_predictor)
        uvm_analysis_port #(fifo_item)  ap_exp;
        bit [FIFO_WIDTH-1:0]            model_q [$];
        int unsigned                    n_in, n_wr, n_rd, n_ovf, n_udf;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            ap_exp = new("ap_exp", this);
        endfunction

        virtual function void write(fifo_item t);
            fifo_item   e;
            bit         m_wr_ok, m_rd_ok;
            int         sz;

            n_in++;
            sz = model_q.size();
            if (t.full        !== (sz == FIFO_DEPTH)   ||
                t.empty       !== (sz == 0)            ||
                t.almost_full !== (sz >= FIFO_AF)      ||
                t.count       !== FIFO_CW'(sz))
                `uvm_error("PRED", $sformatf("상태 불일치 : model size=%0d / DUT %s", sz, t.convert2string()))

            m_wr_ok     = t.wr_en && (sz != FIFO_DEPTH);
            m_rd_ok     = t.rd_en && (sz != 0);
            e           = fifo_item::type_id::create("e");
            e.rd_valid  = m_rd_ok;
            e.rd_data   = '0;
            e.overflow  = t.wr_en && !m_wr_ok;
            e.underflow = t.rd_en && !m_rd_ok;
            if (m_rd_ok) begin e.rd_data = model_q.pop_front(); n_rd++; end   // pop 먼저
            if (m_wr_ok) begin model_q.push_back(t.wr_data);    n_wr++; end
            if (e.overflow)  n_ovf++;
            if (e.underflow) n_udf++;
            if (e.rd_valid || e.overflow || e.underflow) ap_exp.write(e);
        endfunction

        virtual function void report_phase(uvm_phase phase);
            `uvm_info("PRED", $sformatf("in_items=%0d writes=%0d reads=%0d overflow=%0d underflow=%0d left=%0d",
                                        n_in, n_wr, n_rd, n_ovf, n_udf, model_q.size()), UVM_LOW)
        endfunction
    endclass

    //==========================================================================
    // 5-9. scoreboard : 기대/실제 두 스트림을 순서대로 1:1 비교 (FIFO 는 순서 보존)
    //   analysis_imp 는 컴포넌트당 write() 하나뿐 → 입력이 둘이면 imp_decl 로 write_exp/write_act 생성.
    //   (다른 방법 : uvm_tlm_analysis_fifo 두 개 + run_phase 에서 get. 지연이 가변인 DUT 에 유리)
    //   기대값은 에지 k, 실제값은 에지 k+1 에 들어오므로 write_act 시점엔 기대값이 항상 먼저 있다.
    //==========================================================================
    `uvm_analysis_imp_decl(_exp)
    `uvm_analysis_imp_decl(_act)

    class fifo_scoreboard extends uvm_scoreboard;
        `uvm_component_utils(fifo_scoreboard)
        uvm_analysis_imp_exp #(fifo_item, fifo_scoreboard)  exp_imp;
        uvm_analysis_imp_act #(fifo_item, fifo_scoreboard)  act_imp;
        fifo_item                                           exp_q [$];
        int unsigned                                        n_match, n_mismatch;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            exp_imp = new("exp_imp", this);
            act_imp = new("act_imp", this);
        endfunction

        virtual function void write_exp(fifo_item t);
            exp_q.push_back(t);
        endfunction

        virtual function void write_act(fifo_item t);
            fifo_item e;
            if (exp_q.size() == 0) begin
                n_mismatch++;
                `uvm_error("SCB", {"기대값 없는 출력 : ", t.convert2string()})
                return;
            end
            e = exp_q.pop_front();
            if (e.out_match(t)) begin
                n_match++;
                `uvm_info("SCB", {"MATCH ", t.convert2string()}, UVM_HIGH)
            end else begin
                n_mismatch++;
                `uvm_error("SCB", {"MISMATCH\n  exp : ", e.convert2string(), "\n  act : ", t.convert2string()})
            end
        endfunction

        // 기대했는데 끝까지 안 나온 출력 = 출력 누락 버그
        virtual function void check_phase(uvm_phase phase);
            if (exp_q.size() != 0)
                `uvm_error("SCB", $sformatf("나오지 않은 기대 출력 %0d 개", exp_q.size()))
        endfunction

        virtual function void report_phase(uvm_phase phase);
            `uvm_info("SCB", $sformatf("matched=%0d mismatched=%0d pending=%0d",
                                       n_match, n_mismatch, exp_q.size()), UVM_LOW)
        endfunction
    endclass

    //==========================================================================
    // 5-10. coverage (Lv.5 covergroup 이식) : uvm_subscriber 의 write() 에서 sample
    //   covergroup 은 클래스 멤버 변수를 보고, 생성자에서 new 해야 한다 (build_phase 아님).
    //   sample() 인자 방식(with function sample) 대신 멤버 변수 방식 : 툴 지원 차이가 적다.
    //==========================================================================
    class fifo_coverage extends uvm_subscriber #(fifo_item);
        `uvm_component_utils(fifo_coverage)
        bit [1:0]               cov_op;         // {wr, rd}
        bit                     cov_wr;
        fifo_state_e            cov_state;
        int unsigned            cov_count;
        bit [FIFO_WIDTH-1:0]    cov_data;

        covergroup cg_fifo;
            cp_op : coverpoint cov_op {
                bins wr_only = {2'b10};
                bins rd_only = {2'b01};
                bins both    = {2'b11};
            }
            cp_state : coverpoint cov_state {
                bins empty = {ST_EMPTY};
                bins mid   = {ST_MID};
                bins full  = {ST_FULL};
            }
            cp_count : coverpoint cov_count {
                bins zero = {0};
                bins low  = {[1:FIFO_DEPTH/2-1]};
                bins high = {[FIFO_DEPTH/2:FIFO_DEPTH-1]};
                bins full = {FIFO_DEPTH};
            }
            x_op_state : cross cp_op, cp_state;      // 9 bin : full 에서 write(overflow) 등
            cp_data : coverpoint cov_data iff (cov_wr) {
                bins zero  = {{FIFO_WIDTH{1'b0}}};
                bins ones  = {{FIFO_WIDTH{1'b1}}};
                bins alt01 = {{(FIFO_WIDTH/2){2'b01}}};
                bins alt10 = {{(FIFO_WIDTH/2){2'b10}}};
            }
        endgroup

        function new(string name, uvm_component parent);
            super.new(name, parent);
            cg_fifo = new();
        endfunction

        virtual function void write(fifo_item t);
            cov_wr    = t.wr_en;
            cov_op    = {t.wr_en, t.rd_en};
            cov_state = (t.empty === 1'b1) ? ST_EMPTY : ((t.full === 1'b1) ? ST_FULL : ST_MID);
            cov_count = t.count;
            cov_data  = t.wr_data;
            cg_fifo.sample();
        endfunction

        virtual function void report_phase(uvm_phase phase);
            `uvm_info("COV", $sformatf("cg_fifo = %0.2f %%", cg_fifo.get_coverage()), UVM_LOW)
        endfunction
    endclass

    //==========================================================================
    // 5-11. env : cfg 에 따라 컴포넌트를 만들고 TLM 으로 연결
    //
    //    agt.ap_in ──┬──▶ pred.analysis_export ──▶ pred.ap_exp ──▶ scb.exp_imp
    //                └──▶ cov.analysis_export
    //    agt.ap_out ─────────────────────────────────────────────▶ scb.act_imp
    //==========================================================================
    class fifo_env extends uvm_env;
        `uvm_component_utils(fifo_env)
        fifo_env_cfg        cfg;
        fifo_agent          agt;
        fifo_predictor      pred;
        fifo_scoreboard     scb;
        fifo_coverage       cov;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db #(fifo_env_cfg)::get(this, "", "cfg", cfg))
                `uvm_fatal("NOCFG", "fifo_env_cfg 를 config_db 에서 못 찾음")
            agt = fifo_agent::type_id::create("agt", this);
            if (cfg.has_scoreboard) begin
                pred = fifo_predictor::type_id::create("pred", this);
                scb  = fifo_scoreboard::type_id::create("scb",  this);
            end
            if (cfg.has_coverage) cov = fifo_coverage::type_id::create("cov", this);
        endfunction

        virtual function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            if (cfg.has_scoreboard) begin
                agt.ap_in.connect(pred.analysis_export);
                pred.ap_exp.connect(scb.exp_imp);
                agt.ap_out.connect(scb.act_imp);
            end
            if (cfg.has_coverage) agt.ap_in.connect(cov.analysis_export);
        endfunction
    endclass

    //==========================================================================
    // 5-12. tests
    //   base_test : cfg 생성·배포, env 생성, objection, PASS/FAIL 판정. 시나리오는 run_seq() 훅.
    //   objection 은 test 에서만 올리고 내린다 (sequence 의 starting_phase 사용은 1800.2 에서 제거).
    //==========================================================================
    class fifo_base_test extends uvm_test;
        `uvm_component_utils(fifo_base_test)
        fifo_env        env;
        fifo_env_cfg    cfg;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void configure_cfg();          // 파생 test 가 cfg 를 바꾸는 훅
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            cfg = fifo_env_cfg::type_id::create("cfg");
            if (!uvm_config_db #(virtual fifo_if)::get(this, "", "vif", cfg.vif))
                `uvm_fatal("NOVIF", "tb_top 에서 vif 를 set 하지 않음")
            configure_cfg();
            uvm_config_db #(fifo_env_cfg)::set(this, "env*", "cfg", cfg);   // env 와 그 아래 전부
            env = fifo_env::type_id::create("env", this);
        endfunction

        virtual function void end_of_elaboration_phase(uvm_phase phase);
            uvm_root top;
            top = uvm_root::get();
            top.print_topology();
        endfunction

        virtual task run_seq();
            `uvm_warning("TEST", "base_test 는 시나리오가 없다. 파생 test 를 UVM_TESTNAME 으로 지정")
        endtask

        virtual task run_phase(uvm_phase phase);
            phase.raise_objection(this);
            wait (cfg.vif.iRST_N === 1'b1);
            @(cfg.vif.mon_cb);
            run_seq();
            repeat (cfg.drain_cycles) @(cfg.vif.mon_cb);  // 마지막 요청의 출력(1 사이클 뒤)까지 관찰
            phase.drop_objection(this);
        endtask

        virtual function void report_phase(uvm_phase phase);
            uvm_report_server svr;
            int unsigned      n_err;
            svr   = uvm_report_server::get_server();
            n_err = svr.get_severity_count(UVM_ERROR) + svr.get_severity_count(UVM_FATAL);
            if (n_err == 0) `uvm_info("RESULT", $sformatf("[tb_top] PASS  test=%s", get_type_name()), UVM_NONE)
            else            `uvm_info("RESULT", $sformatf("[tb_top] FAIL  test=%s errors=%0d", get_type_name(), n_err), UVM_NONE)
        endfunction
    endclass

    // (1) smoke : 2_10 의 A~D 시나리오를 그대로 (directed, 결과가 결정적)
    //   fill 10 → full 에서 동시 3 → drain 10 → empty 에서 동시 3 → drain 2
    //   예상 출력 (python 으로 계산해 확인)
    //     [PRED] in_items=28 writes=13 reads=13 overflow=3 underflow=5 left=0
    //     [SCB]  matched=20 mismatched=0 pending=0
    //     [COV]  x_op_state 9 bin 중 rd_only×full 1 개 미달, cp_data 0/4
    //            → 합계 약 77.78 % (bin 가중 방식은 툴마다 조금 다를 수 있음)
    //     [RESULT] [tb_top] PASS  test=fifo_smoke_test
    class fifo_smoke_test extends fifo_base_test;
        `uvm_component_utils(fifo_smoke_test)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual task run_seq();
            fifo_fill_seq   fill;
            fifo_simul_seq  simul;
            fifo_drain_seq  drain;

            fill = fifo_fill_seq::type_id::create("fill");
            fill.start(env.agt.sqr);                    // A0..A7 저장, A8/A9 overflow

            simul = fifo_simul_seq::type_id::create("simul_full");
            simul.start(env.agt.sqr);                   // B0 버려짐(+A0 읽음), B1/B2 저장

            drain = fifo_drain_seq::type_id::create("drain");
            drain.start(env.agt.sqr);                   // 7 개 읽고 underflow 3

            simul = fifo_simul_seq::type_id::create("simul_empty");
            simul.data_base = 'hD0;
            simul.start(env.agt.sqr);                   // D0 만 write(+underflow), 이후 D0, D1 읽음

            drain = fifo_drain_seq::type_id::create("drain_last");
            drain.n_items = 2;
            drain.start(env.agt.sqr);                   // D2 읽고 underflow 1
        endtask
    endclass

    // (2) random : write 위주 → read 위주 → 반반 → 마지막 drain
    //   결과 수치(writes/reads/coverage %) 는 seed 에 따라 다르다. matched 수 = 출력 이벤트 수.
    //   mismatched=0, PASS 가 나와야 정상. (xrun -svseed random / xsim -sv_seed 로 seed 변경)
    class fifo_random_test extends fifo_base_test;
        `uvm_component_utils(fifo_random_test)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual task run_seq();
            fifo_random_seq rnd;
            fifo_drain_seq  drain;

            rnd = fifo_random_seq::type_id::create("rnd_wr");
            rnd.wr_pct = 70;  rnd.rd_pct = 30;
            rnd.start(env.agt.sqr);

            rnd = fifo_random_seq::type_id::create("rnd_rd");
            rnd.wr_pct = 30;  rnd.rd_pct = 70;
            rnd.start(env.agt.sqr);

            rnd = fifo_random_seq::type_id::create("rnd_mix");
            rnd.wr_pct = 50;  rnd.rd_pct = 50;
            rnd.start(env.agt.sqr);

            drain = fifo_drain_seq::type_id::create("drain_last");
            drain.start(env.agt.sqr);                   // 최대 8 개 남은 것 비우기
        endtask
    endclass

    // (3) override : 시나리오는 random 과 같고, 클래스만 factory 로 교체
    //   - type override : fifo_item → fifo_corner_item (모든 type_id::create 가 영향)
    //       → cp_data 4 bin 이 거의 확실히 100 % (random_test 에서는 0x00/0xFF 가 잘 안 나옴)
    //   - inst override : env.agt.drv 만 fifo_noisy_driver 로 (경로 지정)
    //   override 는 반드시 대상이 create 되기 "전" 에 등록. 가장 안전한 위치 = super.build_phase 앞.
    //   주의 : build_phase 는 top-down 이라 super.build_phase 는 env 객체만 만들고, agt/drv 는
    //          그 뒤 env/agent 의 build_phase 에서 create 된다. 그래서 super.build_phase "뒤" 에
    //          drv override 를 걸어도 실제로는 먹힌다 (아직 drv 가 없으므로).
    //   나쁜 예 : super.build_phase(phase) 뒤에 fifo_env 자체를 override → env 는 이미 생성돼서 무효.
    //            또는 connect_phase 이후에 override → 모든 컴포넌트가 이미 생성돼서 무효.
    class fifo_override_test extends fifo_random_test;
        `uvm_component_utils(fifo_override_test)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            fifo_item::type_id::set_type_override(fifo_corner_item::get_type());
            fifo_driver::type_id::set_inst_override(fifo_noisy_driver::get_type(), "env.agt.drv", this);
            super.build_phase(phase);
        endfunction

        virtual function void end_of_elaboration_phase(uvm_phase phase);
            uvm_factory f;
            super.end_of_elaboration_phase(phase);
            f = uvm_factory::get();
            f.print();                                  // 등록된 override 목록 출력
            `uvm_info("OVR", $sformatf("drv 실제 타입 = %s", env.agt.drv.get_type_name()), UVM_LOW)
            // 예상 : drv 실제 타입 = fifo_noisy_driver
        endfunction
    endclass

endpackage


//------------------------------------------------------------------------------
// 6. tb_top : 클럭/리셋, interface, DUT, bind, config_db, run_test
//    - DUT 포트는 interface 신호에 named connection.
//    - vif 는 "uvm_test_top" 에만 set → test 가 cfg.vif 로 받아 아래로 배포 (경로 한 곳에서 관리).
//    - run_test("fifo_smoke_test") : +UVM_TESTNAME 이 있으면 그쪽이 우선.
//------------------------------------------------------------------------------
module tb_top;
    import uvm_pkg::*;
    import fifo_params_pkg::*;
    import fifo_uvm_pkg::*;         // 테스트 클래스가 factory 에 등록되도록 package 를 참조

    logic clk   = 1'b0;
    logic rst_n = 1'b0;

    //==========================================================================
    // ① 클럭 (10ns) / 리셋 (5 사이클, negedge 에서 해제 → 첫 유효 posedge 와 경쟁 없음)
    //==========================================================================
    always #5 clk = ~clk;

    initial begin
        rst_n = 1'b0;
        repeat (5) @(posedge clk);
        @(negedge clk) rst_n = 1'b1;
    end

    //==========================================================================
    // ② interface + DUT
    //==========================================================================
    fifo_if u_fifo_if (
    /*  input   */  .iCLK   (clk  ),
    /*  input   */  .iRST_N (rst_n)
    );

    sync_fifo #(
        .WIDTH    (FIFO_WIDTH),
        .DEPTH    (FIFO_DEPTH),
        .AF_LEVEL (FIFO_AF   )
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
    /*  output  */  .oOVERFLOW    (u_fifo_if.overflow   ),
    /*  output  */  .oUNDERFLOW   (u_fifo_if.underflow  )
    );

    //==========================================================================
    // ③ SVA bind : sync_fifo 의 "모든 인스턴스" 안에 u_sva 를 넣는다
    //   포트 연결식(iCLK, oFULL, DEPTH ...) 은 대상 모듈(sync_fifo) 스코프에서 해석된다.
    //   DUT RTL 파일은 손대지 않음 → 합성 파일 목록에는 fifo_sva 가 들어가지 않는다.
    //==========================================================================
    bind sync_fifo fifo_sva #(
        .DEPTH (DEPTH),
        .CW    ($clog2(DEPTH) + 1)
    ) u_sva (
    /*  input   */  .iCLK       (iCLK      ),
    /*  input   */  .iRST_N     (iRST_N    ),
    /*  input   */  .iWR_EN     (iWR_EN    ),
    /*  input   */  .iRD_EN     (iRD_EN    ),
    /*  input   */  .iRD_VALID  (oRD_VALID ),
    /*  input   */  .iFULL      (oFULL     ),
    /*  input   */  .iEMPTY     (oEMPTY    ),
    /*  input   */  .iCOUNT     (oCOUNT    ),
    /*  input   */  .iOVERFLOW  (oOVERFLOW ),
    /*  input   */  .iUNDERFLOW (oUNDERFLOW)
    );

    //==========================================================================
    // ④ UVM 시작
    //==========================================================================
    initial begin
        uvm_config_db #(virtual fifo_if)::set(null, "uvm_test_top", "vif", u_fifo_if);
        run_test("fifo_smoke_test");
    end

    initial begin
        $dumpfile("tb_top.vcd");
        $dumpvars(0, tb_top);
    end

    // TIMEOUT : random_test 도 약 620 사이클(6.2us) 이면 끝난다
    initial begin
        #100us;
        `uvm_fatal("TIMEOUT", "[tb_top] TIMEOUT : objection 이 내려가지 않음")
    end

endmodule

//------------------------------------------------------------------------------
// 7. 실행 결과 읽는 법 (smoke_test 기준, seed 무관)
//   UVM_INFO ... [PRED] in_items=28 writes=13 reads=13 overflow=3 underflow=5 left=0
//   UVM_INFO ... [SCB] matched=20 mismatched=0 pending=0
//   UVM_INFO ... [COV] cg_fifo = 77.78 %      (툴 계산 방식에 따라 소수점 차이 가능)
//   UVM_INFO ... [RESULT] [tb_top] PASS  test=fifo_smoke_test
//   --- UVM Report Summary --- UVM_ERROR : 0, UVM_FATAL : 0
//
//   버그 주입 연습 : DUT 의 oUNDERFLOW <= iRD_EN && oEMPTY 를 iRD_EN 로 바꾸면
//     → [SCB] MISMATCH (udf 기대 0, 실제 1) + [SVA] 는 통과(a_udf 는 한 방향만 검사)
//     → "assertion 은 한 방향, scoreboard 는 전체 비교" 의 차이를 확인할 수 있다.
//   +UVM_VERBOSITY=UVM_HIGH 를 주면 scoreboard 의 MATCH 로그가 한 줄씩 나온다.
//------------------------------------------------------------------------------
