//==============================================================================
// 파일 : 4_8_layered_tb_fifo.sv
// 주제 : [Lv.4 / 4-8] ★ 졸업 과제 : sync_fifo 용 class 기반 계층형 테스트벤치
// 실행 : xrun -sv 4_8_layered_tb_fifo.sv -top ex4_8 +TEST=fifo_test_random
//        (xsim) xvlog -sv 4_8_layered_tb_fifo.sv ; xelab ex4_8 -s ex4_8 -debug typical ;
//               xsim ex4_8 -R --testplusarg TEST=fifo_test_random
//        TEST = fifo_base_test (기본) | fifo_test_fill_drain | fifo_test_random
//------------------------------------------------------------------------------
// 핵심 요약
//   - 4-7 구조를 FIFO 에 적용 + 두 가지를 업그레이드
//       (1) clocking block : 구동/샘플 타이밍을 interface 한 곳에서 정한다 (negedge 트릭 불필요)
//       (2) 입력 monitor / 출력 monitor 분리 + 사이클 정확 reference model
//   - transaction 1 개 = 1 사이클의 (wr_en, rd_en, wr_data). FIFO 는 "매 사이클" 의
//     조합이 중요해서 (동시 rd/wr, full 에서 write ...) 사이클 단위 자극이 자연스럽다.
//   - test 는 generator 에 "phase(이름, 사이클 수, wr%, rd%)" 목록만 준다.
//     base test 가 마지막에 drain + idle 을 붙여 "모든 데이터가 나왔는지" 를 보장한다.
//   - +TEST= 로 test class 를 고른다 (UVM 의 +UVM_TESTNAME 과 같은 역할).
//   - Lv.5 (covergroup, SVA) 와 Lv.6 (UVM 이식) 이 이 파일 구조를 그대로 쓴다.
//==============================================================================
`timescale 1ns/1ps


//------------------------------------------------------------------------------
// 1. 전체 구조
//
//   ex4_8 (top) ── +TEST= ──> create_test() ──> fifo_*_test
//                                                  |
//   +--------------------------------- fifo_env ---+------------------------------+
//   |                                                                             |
//   |  generator --[gen2drv(1)]--> driver ==drv_cb==> +-----------+               |
//   |   (phase 목록)                                  |  DUT       |               |
//   |                                                 | sync_fifo  |               |
//   |                     in_monitor <==mon_cb======= |            |               |
//   |                         |                       +-----------+               |
//   |                         |                             ||                    |
//   |                    [in_mbx]     out_monitor <==mon_cb==++                   |
//   |                         |            |                                      |
//   |                         v       [out_mbx]                                   |
//   |                    scoreboard <------+                                      |
//   |                     └ fifo_ref_model (큐 기반, 사이클 정확)                  |
//   +-----------------------------------------------------------------------------+
//
//   monitor 를 입력/출력으로 나누는 이유
//     - UVM 에서 입력 agent (active: driver+monitor) 와 출력 agent (passive: monitor) 로
//       나뉘는 구조와 같다. 출력 쪽만 다른 블록에 연결되는 경우에도 그대로 재사용.
//     - 입력 monitor 는 "DUT 에 실제로 들어간 것", 출력 monitor 는 "DUT 가 낸 것" 만 본다.
//       scoreboard 는 둘을 모델로 이어 붙여 비교한다.
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 2. DUT : lv2_rtl/2_10_sync_fifo.sv 에서 복사
//   (동작 표, 포인터 설명은 원본 1~3 절 참고)
//   - 레지스터 읽기 : iRD_EN 다음 사이클에 oRD_VALID/oRD_DATA
//   - full 에서 write / empty 에서 read 는 무시 + oOVERFLOW / oUNDERFLOW 1 사이클 펄스
//------------------------------------------------------------------------------
// DUT : lv2_rtl/2_10_sync_fifo.sv 에서 복사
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

    always_ff @(posedge iCLK) begin             // RAM : 리셋 없음 (의도적 예외)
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
// 3. 파라미터 package
//   interface 와 class 가 같은 폭을 쓰도록 한 곳에 둔다.
//   (interface 를 #(WIDTH) 로 파라미터화하면 class 쪽 virtual 타입도 #(...) 를 맞춰야
//    해서 번거롭다. 한 TB 에 FIFO 한 종류라면 package 상수가 가장 단순하다)
//------------------------------------------------------------------------------
package fifo_param_pkg;
    localparam int               WIDTH    = 8;
    localparam int               DEPTH    = 8;
    localparam int               AF_LEVEL = DEPTH - 2;
    localparam int               CW       = $clog2(DEPTH) + 1;
    localparam logic [WIDTH-1:0] MAXV     = '1;
endpackage


//------------------------------------------------------------------------------
// 4. interface + clocking block
//
//   clocking block = "이 클럭 기준으로 언제 샘플하고 언제 구동할지" 를 선언한 것
//     default input #1step output #1;
//       input  #1step : posedge 바로 "직전" 값을 샘플 (이전 타임스텝의 최종값)
//       output #1     : posedge 후 1ns 에 구동 (timescale 1ns 기준)
//
//      clk        ___/~~~~~\_____/~~~~~\_____
//                    ^ E1        ^ E2
//      drv_cb 구동      |<-1ns->| wr_en 변경
//      mon_cb 샘플   E2 직전 값 (= E1+1ns 에 구동된 값)
//
//   얻는 것
//     - TB 가 posedge 에서 구동해도 DUT 와 경쟁이 없다 (DUT 는 E1 에서 이미 옛 값을 읽음).
//     - monitor 가 posedge 에서 읽어도 DUT NBA 갱신 전/후 순서를 따질 필요가 없다.
//     - 4-7 의 "negedge 에 구동" 규칙이 interface 선언 한 줄로 바뀐다.
//     - 사용법 : 구동 vif.drv_cb.wr_en <= 1;  대기 @(vif.drv_cb);  샘플 vif.mon_cb.full
//
//   나쁜 예
//     vif.wr_en = 1;              // 클럭킹 블록을 우회한 직접 구동 → posedge 에 하면 경쟁
//     vif.drv_cb.wr_en = 1;       // clocking 출력은 반드시 <= (synchronous drive) 로
//     @(posedge vif.clk); x = vif.full;   // 섞어 쓰면 샘플 시점이 다시 모호해짐
//
//   modport 는 방향 문서화 용으로 둔다. class 는 편의상 modport 없는 virtual fifo_if 를
//   쓰지만 drv_cb 는 driver 만, mon_cb 는 monitor 만 쓰는 규칙을 지킨다.
//------------------------------------------------------------------------------
interface fifo_if (
    input logic clk
);
    import fifo_param_pkg::*;

    logic             rst_n;
    logic             wr_en;
    logic [WIDTH-1:0] wr_data;
    logic             rd_en;
    logic [WIDTH-1:0] rd_data;
    logic             rd_valid;
    logic             full;
    logic             empty;
    logic             afull;
    logic [CW-1:0]    count;
    logic             ovf;
    logic             udf;

    clocking drv_cb @(posedge clk);
        default input #1step output #1;
        output wr_en, wr_data, rd_en;
        input  full, empty;             // 반응형 driver 가 필요할 때 (이 TB 는 안 씀)
    endclocking

    clocking mon_cb @(posedge clk);
        default input #1step;
        input rst_n, wr_en, wr_data, rd_en;
        input rd_data, rd_valid, full, empty, afull, count, ovf, udf;
    endclocking

    modport drv_mp (clocking drv_cb, input rst_n);
    modport mon_mp (clocking mon_cb);
endinterface


//------------------------------------------------------------------------------
// 5. TB class package
//------------------------------------------------------------------------------
package fifo_tb_pkg;
    import fifo_param_pkg::*;

    typedef virtual fifo_if fifo_vif_t;

    // generator 가 실행할 구간 하나
    typedef struct {
        string name;
        int    n;           // 사이클 수
        int    wr_pct;      // wr_en=1 확률 (%)
        int    rd_pct;      // rd_en=1 확률 (%)
    } phase_t;

    //--------------------------------------------------------------------------
    // 5-1. fifo_txn : 1 사이클의 입력 자극
    //   - wr_pct / rd_pct : rand 가 아닌 "손잡이(knob)". 생성 전에 값을 넣으면 dist 가중치로 쓰인다.
    //   - 0%, 100% 를 확실히 지키도록 implication 을 함께 둔다
    //     (가중치 0 을 "절대 안 나옴" 으로 처리하는지는 툴 해석에 맡기지 않는다).
    //   - wr_en=0 이면 wr_data 는 의미 없으니 0 으로 고정 → 파형/로그가 읽기 쉽다.
    //--------------------------------------------------------------------------
    class fifo_txn;
        rand bit               wr_en;
        rand bit               rd_en;
        rand logic [WIDTH-1:0] wr_data;
        int                    wr_pct = 50;
        int                    rd_pct = 50;

        constraint c_wr {
            wr_en dist { 1'b1 := wr_pct, 1'b0 := 100 - wr_pct };
            (wr_pct <= 0)   -> (wr_en == 1'b0);
            (wr_pct >= 100) -> (wr_en == 1'b1);
        }
        constraint c_rd {
            rd_en dist { 1'b1 := rd_pct, 1'b0 := 100 - rd_pct };
            (rd_pct <= 0)   -> (rd_en == 1'b0);
            (rd_pct >= 100) -> (rd_en == 1'b1);
        }
        constraint c_data {
            wr_en  -> wr_data dist { 0 := 1, MAXV := 1, [1:MAXV-1] :/ 8 };
            !wr_en -> wr_data == 0;
        }

        function fifo_txn copy();
            copy         = new();
            copy.wr_en   = wr_en;
            copy.rd_en   = rd_en;
            copy.wr_data = wr_data;
            copy.wr_pct  = wr_pct;
            copy.rd_pct  = rd_pct;
        endfunction

        function string convert2string();
            return $sformatf("wr=%b rd=%b data=%h", wr_en, rd_en, wr_data);
        endfunction
    endclass

    //--------------------------------------------------------------------------
    // 5-2. fifo_obs : 1 사이클의 DUT 출력 관찰값 (출력 monitor → scoreboard)
    //   compare() : 기대값과 비교. rd_data 는 rd_valid 일 때만 의미가 있다.
    //--------------------------------------------------------------------------
    class fifo_obs;
        logic             rd_valid;
        logic [WIDTH-1:0] rd_data;
        logic             full;
        logic             empty;
        logic             afull;
        logic [CW-1:0]    count;
        logic             ovf;
        logic             udf;

        function bit compare(fifo_obs exp);
            return (rd_valid === exp.rd_valid) &&
                   (full     === exp.full    ) &&
                   (empty    === exp.empty   ) &&
                   (afull    === exp.afull   ) &&
                   (count    === exp.count   ) &&
                   (ovf      === exp.ovf     ) &&
                   (udf      === exp.udf     ) &&
                   (!exp.rd_valid || (rd_data === exp.rd_data));
        endfunction

        function string convert2string();
            return $sformatf("rv=%b rd=%h full=%b empty=%b af=%b cnt=%0d ovf=%b udf=%b",
                             rd_valid, rd_data, full, empty, afull, count, ovf, udf);
        endfunction
    endclass

    //--------------------------------------------------------------------------
    // 5-3. generator : phase 목록대로 사이클 수만큼 txn 생성
    //   - 매 txn 마다 new() (4-7 의 나쁜 예 참고)
    //   - gen2drv 는 bounded(1) → driver 보다 최대 1 개만 앞서간다.
    //     그래서 "[gen] phase ..." 로그가 실제 그 phase 가 DUT 에 들어가는 시점 근처에 찍힌다.
    //--------------------------------------------------------------------------
    class fifo_generator;
        mailbox #(fifo_txn) gen2drv;
        phase_t             phases[$];
        event               done_ev;
        fifo_txn            tr;
        phase_t             ph;

        function new(mailbox #(fifo_txn) gen2drv);
            this.gen2drv = gen2drv;
        endfunction

        function void add_phase(string name, int n, int wr_pct, int rd_pct);
            ph.name   = name;
            ph.n      = n;
            ph.wr_pct = wr_pct;
            ph.rd_pct = rd_pct;
            phases.push_back(ph);
        endfunction

        function int total();
            total = 0;
            foreach (phases[i]) total += phases[i].n;
        endfunction

        task run();
            foreach (phases[p]) begin
                $display("[gen] phase %s n=%0d wr=%0d%% rd=%0d%%",
                         phases[p].name, phases[p].n, phases[p].wr_pct, phases[p].rd_pct);
                repeat (phases[p].n) begin
                    tr        = new();
                    tr.wr_pct = phases[p].wr_pct;     // knob 은 randomize 전에 설정
                    tr.rd_pct = phases[p].rd_pct;
                    if (!tr.randomize()) $fatal(1, "[gen] randomize 실패 (phase %s)", phases[p].name);
                    gen2drv.put(tr);
                end
            end
            -> done_ev;
        endtask
    endclass

    //--------------------------------------------------------------------------
    // 5-4. driver : 매 클럭 txn 하나를 drv_cb 로 구동
    //   - 리셋 중에는 idle(0) 구동. 리셋 해제 후 첫 posedge(E1)부터 txn 을 낸다.
    //   - 꺼낼 txn 이 없으면(try_get 실패) idle 구동 → 마지막 값이 남아 반복 write 되는 사고 방지.
    //   - n_expected 개를 다 구동하면 done_ev (env 의 종료 기준)
    //
    //      edge      :  E1      E2      E3   ...  EN      EN+1
    //      구동(+1ns):  txn1    txn2    txn3 ...  txnN    idle
    //      DUT 반영  :  -       txn1    txn2 ...  txnN-1  txnN
    //--------------------------------------------------------------------------
    class fifo_driver;
        fifo_vif_t          vif;
        mailbox #(fifo_txn) gen2drv;
        int                 n_expected = 0;
        int                 n_driven   = 0;
        event               done_ev;
        fifo_txn            tr;

        function new(fifo_vif_t vif, mailbox #(fifo_txn) gen2drv);
            this.vif     = vif;
            this.gen2drv = gen2drv;
        endfunction

        task drive_idle();
            vif.drv_cb.wr_en   <= 1'b0;
            vif.drv_cb.rd_en   <= 1'b0;
            vif.drv_cb.wr_data <= '0;
        endtask

        task run();
            drive_idle();                       // 첫 drv_cb 이벤트 + 1ns 에 적용
            wait (vif.rst_n === 1'b1);
            forever begin
                @(vif.drv_cb);
                if (gen2drv.try_get(tr)) begin
                    vif.drv_cb.wr_en   <= tr.wr_en;
                    vif.drv_cb.rd_en   <= tr.rd_en;
                    vif.drv_cb.wr_data <= tr.wr_data;
                    n_driven++;
                    if (n_driven == n_expected) -> done_ev;
                end else begin
                    drive_idle();
                end
            end
        endtask
    endclass

    //--------------------------------------------------------------------------
    // 5-5. 입력 monitor : 매 사이클 DUT 에 들어간 입력을 fifo_txn 으로
    //   mon_cb 샘플 = 에지 직전 값 → "이번 에지에서 DUT 가 본 입력" 과 정확히 같다.
    //--------------------------------------------------------------------------
    class fifo_in_monitor;
        fifo_vif_t          vif;
        mailbox #(fifo_txn) in_mbx;
        fifo_txn            tr;

        function new(fifo_vif_t vif, mailbox #(fifo_txn) in_mbx);
            this.vif    = vif;
            this.in_mbx = in_mbx;
        endfunction

        task run();
            forever begin
                @(vif.mon_cb);
                if (vif.mon_cb.rst_n === 1'b1) begin
                    tr         = new();
                    tr.wr_en   = vif.mon_cb.wr_en;
                    tr.rd_en   = vif.mon_cb.rd_en;
                    tr.wr_data = vif.mon_cb.wr_data;
                    in_mbx.put(tr);
                end
            end
        endtask
    endclass

    //--------------------------------------------------------------------------
    // 5-6. 출력 monitor : 매 사이클 DUT 출력을 fifo_obs 로
    //   같은 에지에서 샘플한 출력은 "이전 에지까지의 입력" 의 결과다.
    //   → scoreboard 가 이 한 사이클 차이를 모델로 맞춘다 (5-8).
    //--------------------------------------------------------------------------
    class fifo_out_monitor;
        fifo_vif_t          vif;
        mailbox #(fifo_obs) out_mbx;
        fifo_obs            obs;

        function new(fifo_vif_t vif, mailbox #(fifo_obs) out_mbx);
            this.vif     = vif;
            this.out_mbx = out_mbx;
        endfunction

        task run();
            forever begin
                @(vif.mon_cb);
                if (vif.mon_cb.rst_n === 1'b1) begin
                    obs          = new();
                    obs.rd_valid = vif.mon_cb.rd_valid;
                    obs.rd_data  = vif.mon_cb.rd_data;
                    obs.full     = vif.mon_cb.full;
                    obs.empty    = vif.mon_cb.empty;
                    obs.afull    = vif.mon_cb.afull;
                    obs.count    = vif.mon_cb.count;
                    obs.ovf      = vif.mon_cb.ovf;
                    obs.udf      = vif.mon_cb.udf;
                    out_mbx.put(obs);
                end
            end
        endtask
    endclass

    //--------------------------------------------------------------------------
    // 5-7. reference model : 명세(2-10 의 2 절 표)를 큐로 구현. RTL 을 복사하지 않는다.
    //   predict() : 현재 상태에서 DUT 가 내야 할 출력
    //   update()  : 이번 사이클 입력을 반영 (판정은 반드시 갱신 "전" 크기로)
    //   통계(n_wr, n_rd, ...)는 Lv.5 의 coverage 로 발전한다.
    //--------------------------------------------------------------------------
    class fifo_ref_model;
        logic [WIDTH-1:0] q[$];
        bit               exp_rd_valid = 1'b0;
        logic [WIDTH-1:0] exp_rd_data  = '0;
        bit               exp_ovf      = 1'b0;
        bit               exp_udf      = 1'b0;
        int               n_wr = 0, n_rd = 0, n_ovf = 0, n_udf = 0, max_count = 0;
        bit               wr_ok, rd_ok;

        function fifo_obs predict();
            predict          = new();
            predict.rd_valid = exp_rd_valid;
            predict.rd_data  = exp_rd_data;
            predict.full     = (q.size() == DEPTH);
            predict.empty    = (q.size() == 0);
            predict.afull    = (q.size() >= AF_LEVEL);
            predict.count    = CW'(q.size());
            predict.ovf      = exp_ovf;
            predict.udf      = exp_udf;
        endfunction

        function void update(fifo_txn in);
            wr_ok        = in.wr_en && (q.size() != DEPTH);
            rd_ok        = in.rd_en && (q.size() != 0);
            exp_ovf      = in.wr_en && !wr_ok;
            exp_udf      = in.rd_en && !rd_ok;
            exp_rd_valid = rd_ok;
            if (rd_ok) exp_rd_data = q.pop_front();
            if (wr_ok) q.push_back(in.wr_data);

            n_wr  += wr_ok;
            n_rd  += rd_ok;
            n_ovf += exp_ovf;
            n_udf += exp_udf;
            if (q.size() > max_count) max_count = q.size();
        endfunction
    endclass

    //--------------------------------------------------------------------------
    // 5-8. scoreboard : 사이클마다 (출력 비교 → 입력 반영)
    //
    //      edge   :  E1          E2          E3          E4
    //      out_mbx:  리셋 상태    idle 결과    txn1 결과    txn2 결과
    //      in_mbx :  idle        txn1        txn2        txn3
    //      처리   :  비교→갱신    비교→갱신    비교→갱신    비교→갱신
    //   (Ek 의 out 은 E(k-1) 에서 DUT 가 받은 입력의 결과. 모델도 "비교 후 갱신" 순서라
    //    Ek 의 predict() 는 E(k-1) 까지의 입력만 반영한 상태 → 한 사이클 차이가 자동으로 맞는다)
    //
    //   같은 에지의 obs 와 txn 을 한 쌍으로 꺼낸다. 두 monitor 가 같은 조건(rst_n)으로
    //   매 사이클 하나씩 넣으므로 개수가 항상 맞는다.
    //   에러 로그는 max_print 개까지만 (첫 에러가 원인, 나머지는 대개 연쇄)
    //--------------------------------------------------------------------------
    class fifo_scoreboard;
        mailbox #(fifo_txn) in_mbx;
        mailbox #(fifo_obs) out_mbx;
        fifo_ref_model      model;
        int                 n_checked = 0;
        int                 n_err     = 0;
        int                 max_print = 10;
        fifo_txn            in_tr;
        fifo_obs            obs;
        fifo_obs            exp;

        function new(mailbox #(fifo_txn) in_mbx, mailbox #(fifo_obs) out_mbx);
            this.in_mbx  = in_mbx;
            this.out_mbx = out_mbx;
            model        = new();
        endfunction

        task run();
            forever begin
                out_mbx.get(obs);
                in_mbx.get(in_tr);
                exp = model.predict();
                n_checked++;
                if (!obs.compare(exp)) begin
                    n_err++;
                    if (n_err <= max_print) begin
                        $display("%t [scb] ERROR cycle=%0d", $time, n_checked);
                        $display("        got : %s", obs.convert2string());
                        $display("        exp : %s", exp.convert2string());
                    end
                end
                model.update(in_tr);
            end
        endtask
    endclass

    //--------------------------------------------------------------------------
    // 5-9. environment
    //
    //   종료 : driver 가 마지막 txn 을 구동(EN) → done_ev → 2 사이클 더 관찰 → 종료
    //     EN+1 : 마지막 txn 이 DUT 에 반영 (in_monitor 가 txnN 을 봄)
    //     EN+2 : 그 결과(rd_valid 등)가 출력에 보임 (out_monitor)
    //     → drain_cycles = 2. 그 뒤 negedge 까지 기다려 EN+2 의 비교가 끝난 것을 보장
    //       (같은 posedge 에 끊으면 scoreboard 가 마지막 쌍을 처리했는지 순서가 툴마다 다름)
    //     → 비교 사이클 수 = E1 ~ EN+2 = n_expected + 2  (결정적)
    //
    //   drain 대기를 @(vif.mon_cb) 가 아니라 @(posedge vif.clk) 로 세는 이유
    //     done_ev 는 driver 가 EN 의 drv_cb 이벤트에서 깨어난 뒤 트리거된다. 같은 EN 에서
    //     mon_cb 이벤트가 drv_cb 보다 "나중에" 트리거되는 툴이라면 @(vif.mon_cb) 가 EN 자신에서
    //     바로 풀려 drain 이 1 사이클 모자란다 (두 clocking 이벤트 사이 순서는 LRM 이 정하지 않음).
    //     posedge clk 은 drv_cb 이벤트의 "원인" 이라 EN 에서 이미 지나갔음이 확실 → EN+1 부터 센다.
    //--------------------------------------------------------------------------
    class fifo_env;
        fifo_vif_t          vif;
        mailbox #(fifo_txn) gen2drv;
        mailbox #(fifo_txn) in_mbx;
        mailbox #(fifo_obs) out_mbx;
        fifo_generator      gen;
        fifo_driver         drv;
        fifo_in_monitor     in_mon;
        fifo_out_monitor    out_mon;
        fifo_scoreboard     scb;
        int                 drain_cycles   = 2;
        int                 timeout_cycles = 100000;
        bit                 timed_out      = 1'b0;

        function new(fifo_vif_t vif);
            this.vif = vif;
            gen2drv  = new(1);
            in_mbx   = new();
            out_mbx  = new();
            gen      = new(gen2drv);
            drv      = new(vif, gen2drv);
            in_mon   = new(vif, in_mbx);
            out_mon  = new(vif, out_mbx);
            scb      = new(in_mbx, out_mbx);
        endfunction

        task run();
            drv.n_expected = gen.total();
            if (drv.n_expected == 0) return;

            fork
                gen.run();
                drv.run();
                in_mon.run();
                out_mon.run();
                scb.run();
            join_none

            fork
                begin
                    @(drv.done_ev);
                    repeat (drain_cycles) @(posedge vif.clk);   // EN+1, EN+2
                    @(negedge vif.clk);
                end
                begin
                    repeat (timeout_cycles) @(posedge vif.clk);
                    timed_out = 1'b1;
                    $display("%t [env] TIMEOUT driven=%0d / %0d", $time, drv.n_driven, drv.n_expected);
                end
            join_any
            disable fork;           // gen/drv/mon/scb 의 forever 루프를 모두 종료
        endtask

        function bit report();
            int exp_checks;
            exp_checks = drv.n_expected + drain_cycles;
            $display("[env] -------------------------------------------------");
            $display("[env] cycles checked = %0d (expected %0d), errors = %0d",
                     scb.n_checked, exp_checks, scb.n_err);
            $display("[env] model : wr=%0d rd=%0d ovf=%0d udf=%0d max_count=%0d left=%0d",
                     scb.model.n_wr, scb.model.n_rd, scb.model.n_ovf, scb.model.n_udf,
                     scb.model.max_count, scb.model.q.size());
            $display("[env] -------------------------------------------------");
            return (!timed_out                     &&
                    scb.n_err == 0                 &&
                    scb.n_checked == exp_checks    &&
                    scb.model.q.size() == 0        &&   // drain 후 FIFO 가 비어야 함
                    scb.model.n_wr == scb.model.n_rd);  // 들어간 만큼 나옴
        endfunction
    endclass

    //--------------------------------------------------------------------------
    // 5-10. test 계층
    //
    //   fifo_base_test.run() 이 순서를 고정하고 (template method)
    //   파생 test 는 virtual configure() 만 바꾼다. → 종료 처리, drain, 보고를 test 마다
    //   다시 쓰지 않는다. (UVM 의 base_test / derived_test 와 같은 패턴)
    //
    //     | test                 | 시나리오                                   | 검사 사이클 |
    //     |----------------------|--------------------------------------------|-------------|
    //     | fifo_base_test       | smoke 30 (50/50)                           | 44          |
    //     | fifo_test_fill_drain | fill / full 동시 rw / drain / empty 동시 rw | 40          |
    //     | fifo_test_random     | write 위주, read 위주, 반반 각 200          | 614         |
    //     (공통으로 뒤에 final_drain DEPTH+2 + idle 2 가 붙는다 → 사이클 = phase 합 + 12 + 2)
    //--------------------------------------------------------------------------
    class fifo_base_test;
        string   name = "fifo_base_test";
        fifo_env env;

        function new(fifo_vif_t vif);
            env = new(vif);
        endfunction

        virtual function void configure();
            env.gen.add_phase("smoke", 30, 50, 50);
        endfunction

        task run(output bit pass);
            $display("[test] %s", name);
            configure();                                    // 파생 class 의 것이 불린다
            env.gen.add_phase("final_drain", DEPTH + 2, 0, 100);
            env.gen.add_phase("idle", 2, 0, 0);             // 마지막 read 결과 확인용
            env.run();
            pass = env.report();
        endtask
    endclass

    // 경계 시나리오 : 2-10 TB 의 A~D 를 class 로 옮긴 것. 데이터만 랜덤, 흐름은 결정적.
    class fifo_test_fill_drain extends fifo_base_test;
        function new(fifo_vif_t vif);
            super.new(vif);
            name = "fifo_test_fill_drain";
        endfunction

        virtual function void configure();
            env.gen.add_phase("fill",     DEPTH + 2, 100,   0);   // 8 저장 + overflow 2
            env.gen.add_phase("full_rw",  3,         100, 100);   // full 에서 동시 rd/wr
            env.gen.add_phase("drain",    DEPTH + 2,   0, 100);   // 7 읽기 + underflow 3
            env.gen.add_phase("empty_rw", 3,         100, 100);   // empty 에서 동시 rd/wr
        endfunction
    endclass

    // 랜덤 시나리오 : 비율을 바꿔 full/empty 경계를 여러 번 왕복
    class fifo_test_random extends fifo_base_test;
        function new(fifo_vif_t vif);
            super.new(vif);
            name = "fifo_test_random";
        endfunction

        virtual function void configure();
            env.gen.add_phase("wr_heavy", 200, 70, 30);
            env.gen.add_phase("rd_heavy", 200, 30, 70);
            env.gen.add_phase("mixed",    200, 50, 50);
        endfunction
    endclass

    //--------------------------------------------------------------------------
    // 5-11. 이름으로 test 만들기 (작은 factory)
    //   반환 타입은 base. 실제 객체는 파생 class → run() 안의 configure() 가 다형성으로 동작.
    //   UVM 은 이 case 문을 factory 등록(`uvm_component_utils)으로 자동화한다.
    //--------------------------------------------------------------------------
    function automatic fifo_base_test create_test(string name, fifo_vif_t vif);
        fifo_base_test       t_base;
        fifo_test_fill_drain t_fd;
        fifo_test_random     t_rnd;
        case (name)
            "fifo_base_test"       : begin t_base = new(vif); return t_base; end
            "fifo_test_fill_drain" : begin t_fd   = new(vif); return t_fd;   end
            "fifo_test_random"     : begin t_rnd  = new(vif); return t_rnd;  end
            default : begin
                $fatal(1, "[create_test] 알 수 없는 TEST=%s", name);
                return null;
            end
        endcase
    endfunction

endpackage


//------------------------------------------------------------------------------
// 6. top
//
//   예상 출력 (+TEST=fifo_test_fill_drain, 데이터 값과 무관하게 아래 숫자는 고정)
//     [test] fifo_test_fill_drain
//     [gen] phase fill n=10 wr=100% rd=0%
//     ... (full_rw, drain, empty_rw, final_drain, idle)
//     [env] cycles checked = 40 (expected 40), errors = 0
//     [env] model : wr=13 rd=13 ovf=3 udf=13 max_count=8 left=0
//     [ex4_8] PASS  test=fifo_test_fill_drain checks=40
//
//   다른 test (통계 숫자는 seed 에 따라 다름, checks 는 고정)
//     fifo_base_test   → [ex4_8] PASS  test=fifo_base_test checks=44
//     fifo_test_random → [ex4_8] PASS  test=fifo_test_random checks=614
//
//   버그 주입 연습 : DUT 의 wr_ok 를 iWR_EN 으로 바꾸면 (full 에서도 write)
//     fill_drain 의 fill phase 에서 count/full 불일치 에러가 바로 난다.
//------------------------------------------------------------------------------
module ex4_8;
    import fifo_param_pkg::*;
    import fifo_tb_pkg::*;

    logic          clk = 1'b0;
    string         test_name;
    fifo_base_test test;
    bit            pass;

    fifo_if u_if (
    /*  input   */  .clk (clk)
    );

    sync_fifo #(
        .WIDTH    (WIDTH   ),
        .DEPTH    (DEPTH   ),
        .AF_LEVEL (AF_LEVEL)
    ) dut (
    /*  input   */  .iCLK         (clk          ),
    /*  input   */  .iRST_N       (u_if.rst_n   ),
    /*  input   */  .iWR_EN       (u_if.wr_en   ),
    /*  input   */  .iWR_DATA     (u_if.wr_data ),
    /*  input   */  .iRD_EN       (u_if.rd_en   ),
    /*  output  */  .oRD_DATA     (u_if.rd_data ),
    /*  output  */  .oRD_VALID    (u_if.rd_valid),
    /*  output  */  .oFULL        (u_if.full    ),
    /*  output  */  .oEMPTY       (u_if.empty   ),
    /*  output  */  .oALMOST_FULL (u_if.afull   ),
    /*  output  */  .oCOUNT       (u_if.count   ),
    /*  output  */  .oOVERFLOW    (u_if.ovf     ),
    /*  output  */  .oUNDERFLOW   (u_if.udf     )
    );

    //==========================================================================
    // 클럭 / 리셋 (리셋 해제는 negedge → 첫 유효 posedge 에서 경쟁 없음)
    //==========================================================================
    always #5 clk = ~clk;

    initial begin
        u_if.rst_n = 1'b0;
        repeat (3) @(posedge clk);
        @(negedge clk) u_if.rst_n = 1'b1;
    end

    //==========================================================================
    // test 선택 + 실행
    //==========================================================================
    initial begin
        if (!$value$plusargs("TEST=%s", test_name)) test_name = "fifo_base_test";
        test = create_test(test_name, u_if);
        test.run(pass);
        if (pass) $display("[ex4_8] PASS  test=%s checks=%0d", test.name, test.env.scb.n_checked);
        else      $display("[ex4_8] FAIL  test=%s errors=%0d checks=%0d",
                           test.name, test.env.scb.n_err, test.env.scb.n_checked);
        $finish;
    end

    initial begin
        $dumpfile("ex4_8.vcd");
        $dumpvars(0, ex4_8);
    end

    initial begin
        #10ms;
        $display("[ex4_8] TIMEOUT");
        $finish;
    end

endmodule
