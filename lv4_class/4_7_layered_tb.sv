//==============================================================================
// 파일 : 4_7_layered_tb.sv
// 주제 : [Lv.4 / 4-7] 계층형 테스트벤치 — transaction, generator, driver, monitor,
//                     scoreboard, environment, test
// 실행 : xrun -sv 4_7_layered_tb.sv -top ex4_7
//        (xsim) xvlog -sv 4_7_layered_tb.sv ; xelab ex4_7 -s ex4_7 -debug typical ; xsim ex4_7 -R
//------------------------------------------------------------------------------
// 핵심 요약
//   - 계층형 TB = "역할별 class" + "mailbox 로 연결". 각 class 는 자기 일만 한다.
//       generator  : 무엇을 보낼지 (transaction 객체 생성, 랜덤화)
//       driver     : 어떻게 보낼지 (transaction → 핀 레벨 신호, 프로토콜 담당)
//       monitor    : 핀을 보고 무슨 일이 있었는지 (신호 → transaction)
//       scoreboard : 맞았는지 (기대값 모델과 비교)
//       env        : 위 부품을 만들고 연결하고 동시에 돌린다 (fork)
//       test       : 이번 시뮬에서 무엇을 검증할지 설정 (개수, 비율, directed 항목)
//   - 프로토콜이 바뀌면 driver/monitor 만, 시나리오가 바뀌면 test 만 고친다.
//   - 종료 조건 : scoreboard 가 "기대 개수" 만큼 비교하면 done 이벤트 → env 가 끝낸다.
//   - DUT 는 valid/ready 1단 ALU (2-8 의 pipe_stage 에 연산기를 붙인 것).
//   - 이 파일은 negedge 구동 / posedge 샘플 방식. 4-8 에서 clocking block 으로 바꾼다.
//==============================================================================
`timescale 1ns/1ps


//------------------------------------------------------------------------------
// 1. 계층형 테스트벤치 구조
//
//   +--------------------------------- test ----------------------------------+
//   |  (개수, 비율, directed 항목 설정)                                         |
//   |  +------------------------------ env --------------------------------+  |
//   |  |                                                                   |  |
//   |  |  generator --[gen2drv]--> driver                                  |  |
//   |  |                             |  (vif 로 핀 구동)                    |  |
//   |  |                             v                                     |  |
//   |  |                       +-----------+                               |  |
//   |  |                       |    DUT    |  alu_stage                    |  |
//   |  |                       +-----------+                               |  |
//   |  |                             |  (vif 로 핀 관찰)                    |  |
//   |  |                             v                                     |  |
//   |  |                          monitor --[mon2scb_in ]--> scoreboard    |  |
//   |  |                                  --[mon2scb_out]-->  (ref model)  |  |
//   |  +-------------------------------------------------------------------+  |
//   +-------------------------------------------------------------------------+
//
//   왜 나누나 (Lv.3 의 "task 몇 개 + initial" TB 와 비교)
//     | 항목                 | task 기반 TB              | 계층형 TB                     |
//     |----------------------|---------------------------|-------------------------------|
//     | 시나리오 추가        | initial 블록 복사·수정    | test class 하나 추가          |
//     | 프로토콜 변경        | 여기저기 task 수정        | driver/monitor 만 수정        |
//     | 체커 재사용          | DUT 마다 새로 작성        | scoreboard 를 그대로 재사용   |
//     | 코드량 (작은 DUT)    | 적음                      | 많음 (초기 비용)              |
//   → DUT 가 작고 일회성이면 task TB 가 낫다. 재사용·회귀가 필요하면 계층형.
//     UVM(Lv.6) 은 이 구조에 factory, config, phase 를 얹은 표준 라이브러리다.
//
//   mailbox 를 쓰는 이유
//     - 생산자(generator)와 소비자(driver)의 속도가 다르다. generator 는 0 시간에
//       객체를 만들고, driver 는 클럭 단위로 소비한다. 둘 사이 버퍼가 필요.
//     - mailbox #(alu_txn) : 타입을 지정하면 다른 타입을 넣을 때 컴파일 에러.
//     - new(1) (bounded) : 1 개만 담을 수 있음 → put 이 막혀서 generator 가
//       driver 보다 너무 앞서 가지 않는다 (메모리, 디버그 로그 순서가 깔끔).
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 2. DUT : valid/ready 1단 ALU
//
//   - 2-8 의 pipe_stage 와 같은 핸드셰이크 : oREADY = !valid_q || iREADY
//   - 받은 순간 결과를 계산해서 레지스터에 넣는다 (지연 1 사이클, 순서 유지)
//   - 결과 폭 WIDTH+1 : ADD 의 carry, SUB 의 borrow 를 MSB 에 담는다
//       ADD : {0,A} + {0,B}   예 FF + 01 = 1_00
//       SUB : {0,A} - {0,B}   예 03 - 05 = 1_FE  (MSB 1 = borrow, 하위 8비트 = 2의 보수)
//       AND, XOR : MSB 는 0
//
//      cycle    :  0    1    2    3    4
//      iVALID   :  1    1    1    0    0
//      iOP/A/B  :  X0   X1   X1   -    -       (X1 은 받아질 때까지 유지)
//      oREADY   :  1    0    1    1    1
//      oVALID   :  0    1    1    1    0
//      oRESULT  :  -    R0   R0   R1   R1
//      iREADY   :  1    0    1    1    1
//      in  전송 :  X0   .    X1   .    .
//      out 전송 :  .    .    R0   R1   .
//------------------------------------------------------------------------------
module alu_stage #(
    parameter int WIDTH = 8
) (
    input  logic             iCLK,
    input  logic             iRST_N,
    // 입력 쪽 (upstream)
    input  logic             iVALID,
    output logic             oREADY,
    input  logic [1:0]       iOP,
    input  logic [WIDTH-1:0] iA,
    input  logic [WIDTH-1:0] iB,
    // 출력 쪽 (downstream)
    output logic             oVALID,
    input  logic             iREADY,
    output logic [WIDTH:0]   oRESULT
);
    localparam logic [1:0] OP_ADD = 2'd0;
    localparam logic [1:0] OP_SUB = 2'd1;
    localparam logic [1:0] OP_AND = 2'd2;
    localparam logic [1:0] OP_XOR = 2'd3;

    logic           valid_q;
    logic [WIDTH:0] result_q;
    logic [WIDTH:0] result_d;

    // 연산 (조합) : default 로 래치 방지
    always_comb begin
        case (iOP)
            OP_ADD  : result_d = {1'b0, iA} + {1'b0, iB};
            OP_SUB  : result_d = {1'b0, iA} - {1'b0, iB};
            OP_AND  : result_d = {1'b0, iA & iB};
            OP_XOR  : result_d = {1'b0, iA ^ iB};
            default : result_d = '0;
        endcase
    end

    assign oREADY = !valid_q || iREADY;     // iREADY → oREADY 조합 경로 (2-8 참고)

    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) begin
            valid_q  <= 1'b0;
            result_q <= '0;
        end else if (oREADY) begin
            valid_q <= iVALID;
            if (iVALID) result_q <= result_d;
        end
    end

    assign oVALID  = valid_q;
    assign oRESULT = result_q;
endmodule


//------------------------------------------------------------------------------
// 3. 파라미터 package + interface
//
//   선언 순서가 중요하다 (한 파일 단독 컴파일)
//     alu_param_pkg  →  alu_if (package 를 import)  →  alu_tb_pkg (virtual alu_if 사용)
//   - class 안에서 virtual alu_if 를 쓰려면 interface 가 먼저 선언돼 있어야 안전하다.
//   - interface 를 파라미터화하면 virtual 타입에도 #(...) 를 맞춰 줘야 해서 번거롭다.
//     → 폭은 package 에 두고 interface 와 class 가 같은 값을 import 한다.
//------------------------------------------------------------------------------
package alu_param_pkg;
    localparam int WIDTH = 8;
    localparam int RES_W = WIDTH + 1;
    localparam logic [WIDTH-1:0] MAXV = '1;     // 데이터 최대값 (8비트면 ff)

    // TB 용 enum. DUT 는 이 package 를 모른다 (RTL 은 TB 에 의존하지 않게)
    typedef enum logic [1:0] {
        ALU_ADD = 2'd0,
        ALU_SUB = 2'd1,
        ALU_AND = 2'd2,
        ALU_XOR = 2'd3
    } alu_op_e;
endpackage


interface alu_if (
    input logic clk
);
    import alu_param_pkg::*;

    logic             rst_n;
    // 입력 쪽
    logic             in_valid;
    logic             in_ready;
    logic [1:0]       op;
    logic [WIDTH-1:0] a;
    logic [WIDTH-1:0] b;
    // 출력 쪽
    logic             out_valid;
    logic             out_ready;
    logic [RES_W-1:0] result;
endinterface


//------------------------------------------------------------------------------
// 4. TB class package
//------------------------------------------------------------------------------
package alu_tb_pkg;
    import alu_param_pkg::*;

    // class 는 실제 interface 인스턴스를 직접 가질 수 없다 (interface 는 module 계층의 것).
    // virtual interface = interface 인스턴스를 가리키는 "핸들". top 이 new() 로 넘겨준다.
    typedef virtual alu_if alu_vif_t;

    //--------------------------------------------------------------------------
    // 4-1. transaction : DUT 한 번의 "연산 요청" 을 표현하는 데이터 객체
    //   - rand 필드 = 자극, 비-rand 필드(result) = 관찰 결과 (monitor 가 채움)
    //   - idle : 이 요청 앞에 쉬는 사이클 수 (타이밍도 랜덤화 대상)
    //   - copy() : 같은 객체를 여러 곳이 공유하면 한쪽 수정이 다른 쪽에 보인다 → 복사본 사용
    //--------------------------------------------------------------------------
    class alu_txn;
        rand alu_op_e          op;
        rand logic [WIDTH-1:0] a;
        rand logic [WIDTH-1:0] b;
        rand int unsigned      idle;
        logic [RES_W-1:0]      result;

        // 경계값(0, 최대값)을 일부러 자주 뽑는다. 균일 분포면 0 이 나올 확률은 1/256.
        constraint c_op   { op dist { ALU_ADD := 3, ALU_SUB := 3, ALU_AND := 2, ALU_XOR := 2 }; }
        constraint c_a    { a dist { 0 := 1, MAXV := 1, [1:MAXV-1] :/ 8 }; }
        constraint c_b    { b dist { 0 := 1, MAXV := 1, [1:MAXV-1] :/ 8 }; }
        constraint c_idle { idle dist { 0 := 70, [1:3] :/ 30 }; }   // 70% back-to-back

        function alu_txn copy();
            copy        = new();
            copy.op     = op;
            copy.a      = a;
            copy.b      = b;
            copy.idle   = idle;
            copy.result = result;
        endfunction

        function string convert2string();
            return $sformatf("%s a=%h b=%h", op.name(), a, b);
        endfunction
    endclass

    //--------------------------------------------------------------------------
    // 4-2. generator : directed 항목을 먼저, 그다음 랜덤 num_random 개
    //
    //   나쁜 예 (가장 흔한 실수) — 객체를 루프 밖에서 한 번만 new
    //     tr = new();
    //     repeat (N) begin
    //         tr.randomize();
    //         gen2drv.put(tr);     // 같은 핸들을 N 번 넣음
    //     end
    //     → mailbox 에는 "같은 객체" 가 N 번 들어간다. driver 가 꺼내기 전에
    //       다시 randomize 되면 앞의 값이 사라진다. 매번 new() 해야 한다.
    //--------------------------------------------------------------------------
    class alu_generator;
        mailbox #(alu_txn) gen2drv;
        alu_txn            directed_q[$];       // test 가 채움
        int                num_random = 0;      // test 가 설정
        event              done_ev;             // 다 보냈음 (참고용)
        alu_txn            tr;

        function new(mailbox #(alu_txn) gen2drv);
            this.gen2drv = gen2drv;
        endfunction

        function int total();
            return directed_q.size() + num_random;
        endfunction

        task run();
            foreach (directed_q[i]) gen2drv.put(directed_q[i]);
            repeat (num_random) begin
                tr = new();
                if (!tr.randomize()) $fatal(1, "[gen] randomize 실패");
                gen2drv.put(tr);                // bounded(1) → driver 가 가져갈 때까지 대기
            end
            -> done_ev;
        endtask
    endclass

    //--------------------------------------------------------------------------
    // 4-3. driver : transaction → 핀. 프로토콜 지식은 여기에만 있다.
    //
    //   경쟁 회피 (Lv.1~2 와 같은 규칙)
    //     - DUT 입력은 negedge 에서 바꾼다 → posedge 에서 DUT 와 monitor 가 안정된 값을 본다.
    //     - in_ready 는 posedge 에서 읽는다. 그 시점 DUT 의 플롭은 아직 NBA 갱신 전이므로
    //       "이번 에지에서 전송이 일어나는가" 를 정확히 판단한다.
    //
    //   한 transaction 의 흐름 (idle=1 인 경우)
    //     negedge : (idle 대기 1 사이클) → negedge : valid=1, op/a/b 올림
    //     posedge : in_ready=1 이면 전송 완료, 아니면 다음 posedge 까지 유지 (규칙 2)
    //     negedge : valid=0  (다음 txn 이 idle=0 이면 같은 시각에 바로 다시 1)
    //
    //   나쁜 예 : 전송 후 valid 를 내리지 않고 다음 get() 에서 막힘
    //     → 마지막 데이터가 valid=1 로 남아 DUT 가 같은 값을 매 사이클 다시 받는다.
    //
    //   출력 쪽 out_ready 도 driver 가 랜덤으로 흔든다 (back-pressure).
    //   큰 TB 에서는 이것을 별도 "sink driver"(출력 쪽 agent)로 분리한다.
    //--------------------------------------------------------------------------
    class alu_driver;
        alu_vif_t          vif;
        mailbox #(alu_txn) gen2drv;
        int                ready_pct = 70;      // out_ready=1 비율 (%)
        int                n_driven  = 0;
        alu_txn            tr;
        realtime           t_get;

        function new(alu_vif_t vif, mailbox #(alu_txn) gen2drv);
            this.vif     = vif;
            this.gen2drv = gen2drv;
        endfunction

        task run();
            vif.in_valid  = 1'b0;
            vif.op        = '0;
            vif.a         = '0;
            vif.b         = '0;
            vif.out_ready = 1'b0;
            wait (vif.rst_n === 1'b1);
            @(negedge vif.clk);
            fork
                drive_input();
                drive_ready();
            join
        endtask

        task drive_input();
            forever begin
                // get() 이 시간을 소비하며 막혔다면(generator 가 느린 경우) negedge 로 다시 맞춘다
                t_get = $realtime;
                gen2drv.get(tr);
                if ($realtime != t_get) @(negedge vif.clk);

                repeat (tr.idle) @(negedge vif.clk);        // valid=0 상태로 쉼
                vif.in_valid = 1'b1;
                vif.op       = tr.op;
                vif.a        = tr.a;
                vif.b        = tr.b;

                @(posedge vif.clk);
                while (vif.in_ready !== 1'b1) @(posedge vif.clk);   // 전송될 때까지 유지
                n_driven++;

                @(negedge vif.clk);
                vif.in_valid = 1'b0;
            end
        endtask

        task drive_ready();
            forever begin
                vif.out_ready = ($urandom_range(99, 0) < ready_pct);
                @(negedge vif.clk);
            end
        endtask
    endclass

    //--------------------------------------------------------------------------
    // 4-4. monitor : 핀 → transaction. DUT 를 절대 구동하지 않는다 (수동적).
    //   - 입력 쪽 전송(in_valid && in_ready)  → mon2scb_in  (무엇을 요청했나)
    //   - 출력 쪽 전송(out_valid && out_ready) → mon2scb_out (무엇이 나왔나)
    //   - driver 의 정보를 직접 받지 않고 "핀에서" 다시 읽는 이유 :
    //       driver 가 버그로 잘못 구동해도 실제로 DUT 에 들어간 값으로 비교하기 위해.
    //   - 샘플마다 new() : 같은 객체를 재사용하면 scoreboard 가 아직 안 꺼낸 값이 덮어써진다.
    //--------------------------------------------------------------------------
    class alu_monitor;
        alu_vif_t          vif;
        mailbox #(alu_txn) mon2scb_in;
        mailbox #(alu_txn) mon2scb_out;
        alu_txn            tr;

        function new(alu_vif_t vif, mailbox #(alu_txn) mon2scb_in, mailbox #(alu_txn) mon2scb_out);
            this.vif         = vif;
            this.mon2scb_in  = mon2scb_in;
            this.mon2scb_out = mon2scb_out;
        endfunction

        task run();
            forever begin
                @(posedge vif.clk);                     // 에지 직전 값 = 이번 에지의 전송 정보
                if (vif.rst_n === 1'b1) begin
                    if (vif.in_valid === 1'b1 && vif.in_ready === 1'b1) begin
                        tr    = new();
                        tr.op = alu_op_e'(vif.op);
                        tr.a  = vif.a;
                        tr.b  = vif.b;
                        mon2scb_in.put(tr);             // unbounded → 막히지 않음
                    end
                    if (vif.out_valid === 1'b1 && vif.out_ready === 1'b1) begin
                        tr        = new();
                        tr.result = vif.result;
                        mon2scb_out.put(tr);
                    end
                end
            end
        endtask
    endclass

    //--------------------------------------------------------------------------
    // 4-5. scoreboard : 기대값 모델 + 비교
    //   - DUT 는 순서를 바꾸지 않으므로 "들어간 순서 = 나온 순서" → mailbox 순서대로 짝짓기.
    //     (순서가 바뀌는 DUT 라면 id 로 연관 배열에서 찾아야 한다)
    //   - ref_model 은 RTL 을 복사하지 않고 명세(2 절 표)를 보고 따로 쓴다.
    //   - n_expected 만큼 비교하면 done_ev → env 가 시뮬을 끝낸다.
    //--------------------------------------------------------------------------
    class alu_scoreboard;
        mailbox #(alu_txn) mon2scb_in;
        mailbox #(alu_txn) mon2scb_out;
        int                n_expected = 0;
        int                n_checked  = 0;
        int                n_err      = 0;
        int                n_verbose  = 4;      // 처음 몇 개는 OK 도 출력
        event              done_ev;
        alu_txn            in_tr;
        alu_txn            out_tr;
        logic [RES_W-1:0]  exp;

        function new(mailbox #(alu_txn) mon2scb_in, mailbox #(alu_txn) mon2scb_out);
            this.mon2scb_in  = mon2scb_in;
            this.mon2scb_out = mon2scb_out;
        endfunction

        function logic [RES_W-1:0] ref_model(alu_txn t);
            case (t.op)
                ALU_ADD : return RES_W'(t.a) + RES_W'(t.b);
                ALU_SUB : return RES_W'(t.a) - RES_W'(t.b);   // RES_W 비트 모듈러 → borrow 가 MSB
                ALU_AND : return RES_W'(t.a & t.b);
                ALU_XOR : return RES_W'(t.a ^ t.b);
                default : return 'x;
            endcase
        endfunction

        task run();
            forever begin
                mon2scb_in.get(in_tr);      // 요청이 먼저 관찰된다 (출력이 요청보다 앞설 수 없음)
                mon2scb_out.get(out_tr);
                exp = ref_model(in_tr);
                n_checked++;
                if (out_tr.result !== exp) begin
                    n_err++;
                    $display("%t [scb] ERROR #%0d %s got=%h exp=%h",
                             $time, n_checked, in_tr.convert2string(), out_tr.result, exp);
                end else if (n_checked <= n_verbose) begin
                    $display("[scb] #%0d %s -> %h (exp %h) OK",
                             n_checked, in_tr.convert2string(), out_tr.result, exp);
                end
                if (n_checked == n_expected) -> done_ev;
            end
        endtask
    endclass

    //--------------------------------------------------------------------------
    // 4-6. environment : 부품 생성 + 연결 + 동시 실행 + 종료
    //
    //   종료 조건을 정하는 방법들
    //     | 방법                         | 장점                    | 단점                           |
    //     |------------------------------|-------------------------|--------------------------------|
    //     | 고정 시간 (#10us)            | 가장 단순               | 너무 짧으면 놓치고 길면 낭비    |
    //     | generator 완료 + 여유 사이클 | 단순                    | DUT 지연이 길면 여유를 맞춰야 함 |
    //     | 기대 개수 비교 완료 (이 파일)| 정확, 지연과 무관       | 기대 개수를 미리 알아야 함      |
    //     | objection (UVM)              | 여러 부품이 각자 "아직" | 라이브러리 필요 (Lv.6)          |
    //   → 기대 개수 + 타임아웃 을 함께 쓴다. DUT 가 출력을 잃어버리면 done 이 안 오므로
    //     타임아웃이 없으면 시뮬이 영원히 돈다.
    //
    //   fork 구조
    //     fork gen, drv, mon, scb join_none   ← 넷 다 백그라운드로 (forever 라 끝나지 않음)
    //     fork done 대기, 타임아웃 join_any    ← 둘 중 먼저 오는 것
    //     disable fork                         ← 이 스레드가 만든 자식 프로세스 전부 종료
    //   주의 : disable fork 는 "호출한 프로세스의 모든 자식" 을 죽인다. env.run 을 부른
    //          initial 블록이 다른 fork 를 띄워 두었다면 그것도 같이 죽는다.
    //          (필요하면 fork begin ... end join 으로 한 겹 감싸 범위를 제한한다)
    //
    //   done_ev 를 놓치지 않는가?
    //     @(event) 는 "기다리기 시작한 뒤" 의 트리거만 잡는다. 여기서는 join_any 에서
    //     기다리기 시작하는 시각(0)과 첫 비교(클럭 몇 개 뒤) 사이에 시간이 있으므로 안전하다.
    //--------------------------------------------------------------------------
    class alu_env;
        alu_vif_t          vif;
        mailbox #(alu_txn) gen2drv;
        mailbox #(alu_txn) mon2scb_in;
        mailbox #(alu_txn) mon2scb_out;
        alu_generator      gen;
        alu_driver         drv;
        alu_monitor        mon;
        alu_scoreboard     scb;
        int                timeout_cycles = 10000;
        bit                timed_out      = 1'b0;

        function new(alu_vif_t vif);
            this.vif    = vif;
            gen2drv     = new(1);       // bounded
            mon2scb_in  = new();        // unbounded : monitor 가 막히면 샘플을 놓친다
            mon2scb_out = new();
            gen = new(gen2drv);
            drv = new(vif, gen2drv);
            mon = new(vif, mon2scb_in, mon2scb_out);
            scb = new(mon2scb_in, mon2scb_out);
        endfunction

        task run();
            scb.n_expected = gen.total();
            if (scb.n_expected == 0) return;    // 0 이면 done_ev 가 영원히 안 온다

            fork
                gen.run();
                drv.run();
                mon.run();
                scb.run();
            join_none

            fork
                @(scb.done_ev);
                begin
                    repeat (timeout_cycles) @(posedge vif.clk);
                    timed_out = 1'b1;
                    $display("%t [env] TIMEOUT checked=%0d / expected=%0d",
                             $time, scb.n_checked, scb.n_expected);
                end
            join_any
            disable fork;
        endtask

        function bit report();
            $display("[env] driven=%0d checked=%0d expected=%0d errors=%0d",
                     drv.n_driven, scb.n_checked, scb.n_expected, scb.n_err);
            return (!timed_out && scb.n_err == 0 && scb.n_checked == scb.n_expected);
        endfunction
    endclass

    //--------------------------------------------------------------------------
    // 4-7. test : "무엇을" 검증할지. 부품 코드는 건드리지 않고 설정만 바꾼다.
    //   - 경계값 directed 4 개 + 랜덤 50 개, out_ready 70%
    //   - 다른 시나리오는 이 class 를 상속해 run() 의 설정만 바꾸면 된다 (4-8 에서)
    //--------------------------------------------------------------------------
    class alu_test;
        alu_env env;
        alu_txn tr;

        function new(alu_vif_t vif);
            env = new(vif);
        endfunction

        function void add_directed(alu_op_e op, logic [WIDTH-1:0] a, logic [WIDTH-1:0] b);
            tr      = new();
            tr.op   = op;
            tr.a    = a;
            tr.b    = b;
            tr.idle = 0;
            env.gen.directed_q.push_back(tr);
        endfunction

        task run(output bit pass);
            add_directed(ALU_ADD, 8'hFF, 8'h01);    // carry       → 100
            add_directed(ALU_SUB, 8'h03, 8'h05);    // borrow      → 1fe
            add_directed(ALU_AND, 8'hF0, 8'h3C);    //             → 030
            add_directed(ALU_XOR, 8'hF0, 8'h3C);    //             → 0cc
            env.gen.num_random = 50;
            env.drv.ready_pct  = 70;
            env.run();
            pass = env.report();
        endtask
    endclass

endpackage


//------------------------------------------------------------------------------
// 5. top : 클럭, 리셋, interface, DUT, test 생성
//   - module 세계(신호, 인스턴스)와 class 세계(객체)의 경계.
//     interface 인스턴스 u_if 를 test 생성자에 넘기면 그것이 virtual interface 가 된다.
//
//   예상 출력 (directed 결과는 고정, 시각과 랜덤 값은 seed 에 따라 다름)
//     [scb] #1 ALU_ADD a=ff b=01 -> 100 (exp 100) OK
//     [scb] #2 ALU_SUB a=03 b=05 -> 1fe (exp 1fe) OK
//     [scb] #3 ALU_AND a=f0 b=3c -> 030 (exp 030) OK
//     [scb] #4 ALU_XOR a=f0 b=3c -> 0cc (exp 0cc) OK
//     [env] driven=54 checked=54 expected=54 errors=0
//     [ex4_7] PASS  checks=54
//------------------------------------------------------------------------------
module ex4_7;
    import alu_param_pkg::*;
    import alu_tb_pkg::*;

    logic    clk = 1'b0;
    alu_test test;
    bit      pass;

    alu_if u_if (
    /*  input   */  .clk (clk)
    );

    alu_stage #(
        .WIDTH (WIDTH)
    ) dut (
    /*  input   */  .iCLK    (clk           ),
    /*  input   */  .iRST_N  (u_if.rst_n    ),
    /*  input   */  .iVALID  (u_if.in_valid ),
    /*  output  */  .oREADY  (u_if.in_ready ),
    /*  input   */  .iOP     (u_if.op       ),
    /*  input   */  .iA      (u_if.a        ),
    /*  input   */  .iB      (u_if.b        ),
    /*  output  */  .oVALID  (u_if.out_valid),
    /*  input   */  .iREADY  (u_if.out_ready),
    /*  output  */  .oRESULT (u_if.result   )
    );

    //==========================================================================
    // 클럭 / 리셋
    //==========================================================================
    always #5 clk = ~clk;

    initial begin
        u_if.rst_n = 1'b0;
        repeat (3) @(posedge clk);
        @(negedge clk) u_if.rst_n = 1'b1;
    end

    //==========================================================================
    // test 실행
    //==========================================================================
    initial begin
        test = new(u_if);
        test.run(pass);
        if (pass) $display("[ex4_7] PASS  checks=%0d", test.env.scb.n_checked);
        else      $display("[ex4_7] FAIL  errors=%0d checks=%0d",
                           test.env.scb.n_err, test.env.scb.n_checked);
        $finish;
    end

    initial begin
        $dumpfile("ex4_7.vcd");
        $dumpvars(0, ex4_7);
    end

    // 전역 watchdog : env 타임아웃이 동작하지 않는 경우(클럭 정지 등) 대비
    initial begin
        #1ms;
        $display("[ex4_7] TIMEOUT");
        $finish;
    end

endmodule
