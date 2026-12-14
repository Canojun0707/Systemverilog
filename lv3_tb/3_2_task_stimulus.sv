//==============================================================================
// 파일 : 3_2_task_stimulus.sv
// 주제 : [Lv.3 / 3-2] task / function 으로 자극 만들기
// 실행 : xrun -sv 3_2_task_stimulus.sv -top ex3_2 +SEED=1
//        (xsim) xvlog -sv 3_2_task_stimulus.sv ; xelab ex3_2 -s ex3_2 ;
//               xsim ex3_2 -R --testplusarg SEED=1
//------------------------------------------------------------------------------
// 핵심 요약
//   - function : 0 시간, 값을 돌려준다 (데이터 패턴, 비교, 문자열 만들기).
//     task     : 시간을 쓸 수 있다 (@, #, wait) → 버스 동작(push, pop, reset).
//   - 모듈 안 task/function 은 기본이 static (지역 변수를 모든 호출이 공유).
//     fork 로 동시에 부를 일이 있으면 반드시 automatic. TB task 는 그냥 전부 automatic.
//   - 인자 방향 : input(복사해 들어감) / output(끝날 때 복사해 나감) / ref(실시간 공유)
//     / const ref(공유하되 읽기만). ref 는 automatic 에서만.
//   - 버스 task 의 "호출 규약" 을 정한다 : negedge 직후에 호출, negedge 에서 반환.
//     이 규약 하나로 task 를 몇 개 이어 붙여도 race 가 생기지 않는다.
//   - 기다리는 task 에는 반드시 timeout. 두 가지 방법 : 카운터 루프 / fork-join_any.
//   - 작은 task(push/pop) → 시퀀스 task(fill/drain/burst/random) → 테스트 순서로 쌓는다.
//   - directed(정해진 값) 와 손으로 제약한 random($urandom_range + 조건) 을 섞는다.
//==============================================================================
`timescale 1ns/1ps


//------------------------------------------------------------------------------
// 1. task vs function
//
//    | 항목             | function                     | task                          |
//    |------------------|------------------------------|-------------------------------|
//    | 시간 소비        | 불가 (@, #, wait 금지)       | 가능                          |
//    | 반환값           | 있음 (또는 void)             | 없음 (output 인자로 돌려줌)   |
//    | 부를 수 있는 것  | function                     | function, task                |
//    | 식 안에서 사용   | 가능 : x = f(a) + 1          | 불가 (문장으로만)             |
//    | 쓰임새 (TB)      | 패턴 생성, 비교, 포맷 문자열 | 핀 흔들기, 대기, 시퀀스       |
//    | 합성 (RTL)       | 조합 논리로 펼쳐짐           | 시간 제어가 있으면 합성 불가  |
//
//    - 결과를 안 쓰는 function 호출은 void'(f(x)); 로 경고를 없앤다.
//    - task 도 return; 으로 중간에 빠져나갈 수 있다 (SV).
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 2. static vs automatic
//
//    static    : 지역 변수와 인자가 "task 하나에 한 벌". 동시에 두 번 부르면 서로 덮어쓴다.
//    automatic : 호출마다 새 스택 프레임. 재귀·동시 호출 안전. ref 인자 사용 가능.
//
//    | 어디에 선언                 | 기본 lifetime |
//    |-----------------------------|---------------|
//    | module / interface / program| static        |
//    | class 의 method             | automatic     |
//    | task automatic / function automatic | automatic |
//
//    아래 ex3_2 의 demo_static_vs_automatic() 결과 (t 는 시뮬 시간)
//      static    : id=2 t=5 ns
//      static    : id=2 t=10 ns     ← id=1 이어야 하는데 2 가 덮어씀
//      automatic : id=2 t=15 ns
//      automatic : id=1 t=20 ns     ← 호출마다 자기 id 를 가짐
//    (fork 안 두 호출의 시작 순서는 표준이 정하지 않는다. 반대 순서면 static 은 id=1 이 두 번.
//     어느 쪽이든 "같은 id 가 두 번" 나온다는 것이 핵심.)
//
//    또 하나의 static 함정 : 선언 초기값은 "시뮬 시작 때 한 번" 만 들어간다.
//      task cnt_up();  static int n = 0;  n++;  $display(n);  endtask   // static
//        → 부를 때마다 1, 2, 3 ... (0 으로 다시 초기화되지 않음)
//      표준(1800-2012 6.21)은 이 경우 static 키워드를 "명시" 하라고 요구한다.
//      int n = 0; 처럼 static 을 생략하면 툴에 따라 컴파일 에러/경고가 난다 — 의도가 모호하므로.
//      그래서 이 강좌는 static 블록 안에서 초기값 있는 지역 변수 선언을 쓰지 않는다.
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 3. 인자 방향과 전달 방식
//
//    | 방향      | 들어갈 때     | 나올 때          | 호출 중 바깥에서 보이나 | 비고              |
//    |-----------|---------------|------------------|-------------------------|-------------------|
//    | input     | 복사          | -                | -                       | 기본              |
//    | output    | -             | 끝날 때 복사     | 안 보임                 |                   |
//    | inout     | 복사          | 끝날 때 복사     | 안 보임                 |                   |
//    | ref       | 주소 공유     | -                | 즉시 보임               | automatic 전용    |
//    | const ref | 주소 공유     | -                | -                       | 읽기 전용, 큰 배열 복사 방지 |
//
//    demo_output_vs_ref() 결과 (task 가 v=1, 5ns 후 v=2, 다시 5ns 대기)
//      output : 7ns 후 demo_val=0, task 끝난 뒤 demo_val=2
//      ref    : 7ns 후 demo_val=2, task 끝난 뒤 demo_val=2
//
//    - 기본값 인자   : task automatic fifo_idle(input int n_cyc = 1);  → fifo_idle();
//    - 이름으로 연결 : fifo_push(.data(x), .ok(ok), .timeout_cyc(5));  → 순서 실수 방지
//    - 주의 : ref 인자는 task 안의 fork-join_any / join_none 블록에서 쓸 수 없다
//             (task 가 먼저 끝나면 가리키는 대상이 사라질 수 있으므로).
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 4. DUT : lv2_rtl/2_10_sync_fifo.sv 에서 복사
//    (full 에서 write / empty 에서 read 무시 + 에러 펄스, 읽기는 1 사이클 레지스터 출력)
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
// 5. 테스트벤치 top
//------------------------------------------------------------------------------
module ex3_2;

    //==========================================================================
    // 5-1. 파라미터 · 신호
    //==========================================================================
    localparam int WIDTH   = 8;
    localparam int DEPTH   = 8;
    localparam int CW      = $clog2(DEPTH) + 1;
    localparam int TO_CYC  = 50;                // 기본 대기 한도 (사이클)

    typedef enum int {PAT_INC, PAT_WALK1, PAT_ALT, PAT_RAND} pat_e;

    logic             clk = 1'b0;
    logic             rst_n;
    logic             wr_en, rd_en;
    logic [WIDTH-1:0] wr_data;
    logic [WIDTH-1:0] rd_data;
    logic             rd_valid;
    logic             full, empty, afull;
    logic [CW-1:0]    count;
    logic             ovf, udf;

    // 기대값 모델 : push 가 받아질 때 넣고, pop 데이터가 나오면 앞에서 꺼내 비교
    logic [WIDTH-1:0] exp_q [$];

    int               seed       = 1;
    int               err_cnt    = 0;
    int               chk_cnt    = 0;       // check_pop 호출 수
    int               n_ovf_exp  = 0;       // task 가 "overflow 날 것" 이라 예측한 횟수
    int               n_udf_exp  = 0;
    int               n_rv_seen  = 0;       // 모니터가 본 펄스 수
    int               n_ovf_seen = 0;
    int               n_udf_seen = 0;
    int               n_produced = 0;
    int               n_consumed = 0;
    int               n_popped   = 0;
    int               demo_val   = 0;
    bit               ok_b;
    logic [WIDTH-1:0] rdata_b;
    bit               pass;

    //==========================================================================
    // DUT
    //==========================================================================
    sync_fifo #(
        .WIDTH    (WIDTH    ),
        .DEPTH    (DEPTH    ),
        .AF_LEVEL (DEPTH - 2)
    ) dut (
    /*  input   */  .iCLK         (clk     ),
    /*  input   */  .iRST_N       (rst_n   ),
    /*  input   */  .iWR_EN       (wr_en   ),
    /*  input   */  .iWR_DATA     (wr_data ),
    /*  input   */  .iRD_EN       (rd_en   ),
    /*  output  */  .oRD_DATA     (rd_data ),
    /*  output  */  .oRD_VALID    (rd_valid),
    /*  output  */  .oFULL        (full    ),
    /*  output  */  .oEMPTY       (empty   ),
    /*  output  */  .oALMOST_FULL (afull   ),
    /*  output  */  .oCOUNT       (count   ),
    /*  output  */  .oOVERFLOW    (ovf     ),
    /*  output  */  .oUNDERFLOW   (udf     )
    );

    always #5 clk = ~clk;

    //==========================================================================
    // 5-2. 작은 모니터 : 펄스 개수만 센다 (posedge, 에지 직전 값)
    //   task 안에서만 확인하면 "task 가 안 보는 순간" 의 DUT 이상 동작을 놓친다.
    //   예 : 아무도 read 안 했는데 rd_valid 가 뜸 → 끝에 n_rv_seen != chk_cnt 로 잡힌다.
    //==========================================================================
    always @(posedge clk) begin
        if (rst_n === 1'b1) begin
            n_rv_seen  += int'(rd_valid === 1'b1);
            n_ovf_seen += int'(ovf      === 1'b1);
            n_udf_seen += int'(udf      === 1'b1);
        end
    end

    //==========================================================================
    // 6. 데모 task (2 절, 3 절)
    //==========================================================================

    // 모듈 안이라 기본 static — 일부러 automatic 을 안 붙임
    task static_show(input int id, input int dly);
        #(dly);
        $display("  static    : id=%0d t=%0t", id, $time);
    endtask

    task automatic auto_show(input int id, input int dly);
        #(dly);
        $display("  automatic : id=%0d t=%0t", id, $time);
    endtask

    task automatic demo_static_vs_automatic();
        $display("[ex3_2] --- demo : static vs automatic ---");
        fork
            static_show(1, 10);
            static_show(2, 5);
        join
        fork
            auto_show(1, 10);
            auto_show(2, 5);
        join
    endtask

    task automatic set_by_output(output int v);
        v = 1;
        #5;
        v = 2;
        #5;
    endtask

    task automatic set_by_ref(ref int v);
        v = 1;
        #5;
        v = 2;
        #5;
    endtask

    task automatic demo_output_vs_ref();
        $display("[ex3_2] --- demo : output vs ref ---");
        demo_val = 0;
        fork
            set_by_output(demo_val);
            begin #7; $display("  output : 7ns 후 demo_val=%0d", demo_val); end       // 0
        join
        $display("  output : 끝난 뒤 demo_val=%0d", demo_val);                       // 2
        demo_val = 0;
        fork
            set_by_ref(demo_val);
            begin #7; $display("  ref    : 7ns 후 demo_val=%0d", demo_val); end       // 2
        join
        $display("  ref    : 끝난 뒤 demo_val=%0d", demo_val);                       // 2
    endtask

    //==========================================================================
    // 7. function : 0 시간 도우미
    //==========================================================================

    // 데이터 패턴. 같은 (kind, idx) 면 같은 값 → directed 테스트가 읽기 쉬워진다.
    //   PAT_ALT 는 WIDTH 가 짝수라고 가정 (8 → AA / 55)
    function automatic logic [WIDTH-1:0] gen_pattern(input pat_e kind, input int idx);
        case (kind)
            PAT_INC   : return WIDTH'(idx);
            PAT_WALK1 : return WIDTH'(1) << (idx % WIDTH);
            PAT_ALT   : return (idx % 2 == 0) ? {(WIDTH/2){2'b10}} : {(WIDTH/2){2'b01}};
            PAT_RAND  : return WIDTH'($urandom);
            default   : return '0;
        endcase
    endfunction

    // const ref : 큐를 복사하지 않고 읽기만 (바꾸려 하면 컴파일 에러)
    function automatic string q2str(const ref logic [WIDTH-1:0] q[$]);
        string s;
        s = "";
        foreach (q[i]) s = {s, $sformatf("%h ", q[i])};
        return s;
    endfunction

    // 비교 : 기대값 큐 앞에서 꺼내 비교. 자극 task 와 분리해 두면 체크 방식을 바꾸기 쉽다.
    function automatic void check_pop(input logic [WIDTH-1:0] got);
        logic [WIDTH-1:0] exp_d;
        chk_cnt++;
        if (exp_q.size() == 0) begin
            err_cnt++;
            $display("%t ERROR pop 데이터 %h 가 나왔는데 기대값 큐가 비었음", $time, got);
            return;
        end
        exp_d = exp_q.pop_front();
        if (got !== exp_d) begin
            err_cnt++;
            $display("%t ERROR data got=%h exp=%h", $time, got, exp_d);
        end
    endfunction

    //==========================================================================
    // 8. 버스 task — 호출 규약 : negedge 직후 호출, negedge 에서 반환
    //
    //    cycle       :   n0      p1      n1      p2      n2
    //    clk         :   \_______/‾‾‾‾‾‾‾\_______/‾‾‾‾‾‾‾\___
    //    fifo_pop    :   rd_en=1 [받아짐] rd_en=0, data=rd_data 읽고 반환
    //    rd_valid    :   0       ──────── 1 ───────        0 (다음 pop 없으면)
    //
    //    - negedge 에서 입력을 바꾸므로 posedge 의 DUT 는 반 주기 동안 안정된 값을 본다.
    //    - full/empty 는 posedge 에서만 바뀐다 → negedge 에서 읽으면 "다음 posedge 직전 값" 과 같다.
    //      그래서 task 가 negedge 에서 full 을 보고 "이번 write 가 받아질지" 를 미리 안다.
    //    - 나쁜 예 : @(posedge clk) wr_en = 1;  (blocking, posedge 에서)
    //      DUT always_ff 와 같은 시각에 바뀜 → 어느 쪽이 먼저 실행되느냐에 따라 결과가 다름(race).
    //==========================================================================

    task automatic fifo_reset(input int n_cyc = 3);
        rst_n   = 1'b0;
        wr_en   = 1'b0;
        rd_en   = 1'b0;
        wr_data = '0;
        exp_q.delete();                 // 모델도 같이 리셋
        repeat (n_cyc) @(posedge clk);
        @(negedge clk);
        rst_n   = 1'b1;
    endtask

    // 주의 : 두 신호를 모두 0 으로 만든다. fork 로 producer/consumer 가 동시에 돌 때는
    //        상대 신호까지 꺼 버리므로 쓰지 않는다 (10 절 D 참고).
    task automatic fifo_idle(input int n_cyc = 1);
        wr_en = 1'b0;
        rd_en = 1'b0;
        repeat (n_cyc) @(negedge clk);
    endtask

    // 기본 push : full 이어도 그대로 시도 (overflow 테스트용). wr_en 만 건드린다.
    task automatic fifo_push_raw(input logic [WIDTH-1:0] data);
        wr_en   = 1'b1;
        wr_data = data;
        if (full === 1'b1) n_ovf_exp++;         // DUT 가 버릴 것 → 모델에 넣지 않음
        else               exp_q.push_back(data);
        @(negedge clk);
        wr_en   = 1'b0;
        // 연속 호출 시 wr_en 이 0 → 1 로 같은 시각에 다시 바뀐다. 사이에 posedge 가 없으므로
        // DUT 는 계속 1 로 본다 (0 시간 글리치는 무해).
    endtask

    // 기다리는 push (방법 1 : 카운터 루프로 timeout)
    task automatic fifo_push(input  logic [WIDTH-1:0] data,
                             output bit               ok,
                             input  int               timeout_cyc = TO_CYC);
        int waited;
        waited = 0;
        while (full === 1'b1 && waited < timeout_cyc) begin
            @(negedge clk);
            waited++;
        end
        if (full === 1'b1) begin
            ok = 1'b0;
            $display("%t [push] %0d 사이클 기다렸지만 full — timeout", $time, timeout_cyc);
            return;
        end
        ok = 1'b1;
        fifo_push_raw(data);
    endtask

    // 기다리기 (방법 2 : fork-join_any 로 timeout)
    //   - 조건 확인은 negedge 에서만. wait (empty === 0) 로 쓰면 posedge 직후에 깨어나서
    //     호출 규약(negedge 에서 반환) 이 깨진다 → 다음 task 가 posedge 근처에서 핀을 흔듦.
    //   - 바깥 fork begin ... end join 은 "격리용". disable fork 는 현재 스레드의 자식을
    //     전부 죽이므로, 격리 없이 쓰면 호출한 쪽이 먼저 fork 해 둔 스레드까지 죽는다.
    //   - 두 갈래가 같은 negedge 에 끝나면 어느 쪽이 먼저인지 정해지지 않음 → 경계에서 1 사이클 오차.
    task automatic wait_not_empty(input int max_cyc, output bit ok);
        bit got;
        got = 1'b0;
        fork
            begin
                fork
                    begin
                        while (empty !== 1'b0) @(negedge clk);
                        got = 1'b1;
                    end
                    begin
                        repeat (max_cyc) @(negedge clk);
                    end
                join_any
                disable fork;
            end
        join
        ok = got;
    endtask

    //    | timeout 방법       | 장점                             | 단점                          |
    //    |--------------------|----------------------------------|-------------------------------|
    //    | 카운터 루프        | 단순, 사이클 정확, 스레드 없음   | 조건마다 루프를 새로 써야 함  |
    //    | fork-join_any      | 어떤 대기(이벤트, task 통째)에도 | disable fork 격리 필요,       |
    //    |                    | 붙일 수 있음                     | 동시 종료 시 순서 미정        |
    //    추천 : 사이클 단위 대기는 카운터 루프. 임의의 task 를 감쌀 땐 fork-join_any.

    // 기본 pop : empty 여도 그대로 시도 (underflow 테스트용). rd_en 만 건드린다.
    task automatic fifo_pop(output logic [WIDTH-1:0] data, output bit ok);
        rd_en = 1'b1;
        if (empty === 1'b1) n_udf_exp++;
        @(negedge clk);
        rd_en = 1'b0;
        data  = rd_data;                // posedge 에서 갱신된 레지스터 출력, 지금 안정
        ok    = (rd_valid === 1'b1);
    endtask

    task automatic fifo_pop_wait(input  int               max_cyc,
                                 output logic [WIDTH-1:0] data,
                                 output bit               ok);
        data = '0;
        wait_not_empty(max_cyc, ok);
        if (!ok) begin
            $display("%t [pop] %0d 사이클 기다렸지만 empty — timeout", $time, max_cyc);
            return;
        end
        fifo_pop(data, ok);
    endtask

    // 같은 사이클에 write + read. 2-10 정책 : empty 면 read 무시, full 이면 write 무시.
    task automatic fifo_push_pop(input  logic [WIDTH-1:0] wdata,
                                 output logic [WIDTH-1:0] rdata,
                                 output bit               rd_ok);
        wr_en   = 1'b1;
        rd_en   = 1'b1;
        wr_data = wdata;
        if (full === 1'b1) n_ovf_exp++;
        else               exp_q.push_back(wdata);
        if (empty === 1'b1) n_udf_exp++;
        @(negedge clk);
        wr_en   = 1'b0;
        rd_en   = 1'b0;
        rdata   = rd_data;
        rd_ok   = (rd_valid === 1'b1);
    endtask

    //==========================================================================
    // 9. 시퀀스 task — 버스 task 를 조합한 재사용 단위
    //    테스트는 "시퀀스를 어떤 순서로 부를까" 만 적으면 된다.
    //==========================================================================

    task automatic seq_fill(input pat_e pat, input int base, input int n);
        bit ok;
        for (int i = 0; i < n; i++) begin
            fifo_push(gen_pattern(pat, base + i), ok);
            if (!ok) begin
                err_cnt++;
                return;
            end
        end
    endtask

    // empty 가 될 때까지 pop + 비교. guard 로 무한 루프 방지.
    task automatic seq_drain(output int n_out);
        logic [WIDTH-1:0] d;
        bit               ok;
        int               guard;
        n_out = 0;
        guard = 0;
        while (empty === 1'b0 && guard < 2 * DEPTH) begin
            fifo_pop(d, ok);
            if (ok) begin
                check_pop(d);
                n_out++;
            end
            guard++;
        end
    endtask

    // 랜덤 길이 burst : write len 개 → read len 개. len 은 1 ~ DEPTH (full 까지 포함)
    task automatic seq_bursts(input int n_bursts);
        int               len;
        logic [WIDTH-1:0] d;
        bit               ok;
        for (int b = 0; b < n_bursts; b++) begin
            len = $urandom_range(DEPTH, 1);
            $display("[ex3_2]   burst %0d len=%0d", b, len);        // 시드에 따라 다름
            seq_fill(PAT_RAND, 0, len);
            for (int i = 0; i < len; i++) begin
                fifo_pop(d, ok);
                if (ok) check_pop(d);
                else begin
                    err_cnt++;
                    $display("%t ERROR burst pop 실패", $time);
                end
            end
        end
    endtask

    // 손으로 제약한 random : 매 사이클 push / pop / idle 중 하나
    //   - 가중치 : r < wr_pct → push, r < wr_pct+rd_pct → pop, 나머지 idle
    //   - 합법 자극만 : full 이면 push 대신 pop 쪽으로, empty 면 pop 대신 idle 로 넘어간다
    //     (overflow/underflow 는 directed 로 따로 확인했으므로 여기선 정상 트래픽만)
    //   - Lv.4 의 constraint { } 가 이 if 문들을 대신 써 준다.
    task automatic seq_random(input int n, input int wr_pct = 45, input int rd_pct = 45);
        int               r;
        logic [WIDTH-1:0] d;
        bit               ok;
        for (int i = 0; i < n; i++) begin
            r = $urandom_range(99, 0);
            if (r < wr_pct && full !== 1'b1) begin
                fifo_push_raw(gen_pattern(PAT_RAND, i));
            end else if (r < wr_pct + rd_pct && empty !== 1'b1) begin
                fifo_pop(d, ok);
                if (ok) check_pop(d);
            end else begin
                fifo_idle();
            end
        end
    endtask

    // 동시 동작용 : producer 는 wr_en 만, consumer 는 rd_en 만 건드린다
    task automatic producer(input int base, input int n);
        bit ok;
        for (int i = 0; i < n; i++) begin
            fifo_push(gen_pattern(PAT_INC, base + i), ok);
            if (ok) n_produced++;
            else    err_cnt++;
        end
    endtask

    task automatic consumer(input int n, input int max_gap);
        logic [WIDTH-1:0] d;
        bit               ok;
        for (int i = 0; i < n; i++) begin
            repeat ($urandom_range(max_gap, 0)) @(negedge clk);   // 느린 소비자 흉내
            fifo_pop_wait(TO_CYC, d, ok);
            if (ok) begin
                check_pop(d);
                n_consumed++;
            end else begin
                err_cnt++;
            end
        end
    endtask

    //    directed vs random
    //      | 방식             | 장점                           | 단점                       |
    //      |------------------|--------------------------------|----------------------------|
    //      | directed         | 기대 결과를 사람이 읽을 수 있음 | 생각한 경우만 확인         |
    //      | 손 random        | 생각 못한 조합을 찾음           | 합법성 조건을 직접 짜야 함 |
    //      | (Lv.4) constraint| 합법성을 선언적으로            | class/solver 학습 필요     |
    //    추천 : 경계(full/empty/overflow/underflow) 는 directed, 정상 트래픽은 random.

    //==========================================================================
    // 10. main — 데모 → A~E 섹션 → 리포트
    //==========================================================================
    initial begin : main
        $timeformat(-9, 0, " ns", 0);
        rst_n   = 1'b0;                 // 시간 0 부터 리셋 (x 상태 방지)
        wr_en   = 1'b0;
        rd_en   = 1'b0;
        wr_data = '0;
        void'($value$plusargs("SEED=%d", seed));
        void'($urandom(seed));          // main 스레드 RNG. fork 자식은 여기서 파생된 시드를 받음
        $display("[ex3_2] SEED=%0d", seed);

        // 데모 (t = 0 ~ 40 ns)
        demo_static_vs_automatic();
        demo_output_vs_ref();

        fifo_reset(3);                  // t=40 시작 → t=70 ns negedge 에 해제

        //----------------------------------------------------------------------
        // A. directed : 증가 패턴 4 개 쓰고 다 읽기
        //----------------------------------------------------------------------
        $display("[ex3_2] --- A : fill 4 / drain ---");
        seq_fill(PAT_INC, 0, 4);
        $display("[ex3_2]   exp_q = %s", q2str(exp_q));             // 00 01 02 03
        seq_drain(n_popped);
        $display("[ex3_2]   drained=%0d checks=%0d", n_popped, chk_cnt);   // drained=4 checks=4

        //----------------------------------------------------------------------
        // B. directed : walking-1 로 꽉 채움 → push timeout → 강제 overflow → drain
        //----------------------------------------------------------------------
        $display("[ex3_2] --- B : full / timeout / overflow ---");
        seq_fill(PAT_WALK1, 0, DEPTH);
        $display("[ex3_2]   exp_q = %s full=%b", q2str(exp_q), full);   // 01 02 04 08 10 20 40 80  full=1
        fifo_push(.data(WIDTH'(8'hEE)), .ok(ok_b), .timeout_cyc(5));  // 이름 연결, 순서 무관
        $display("[ex3_2]   push(EE) ok=%0b", ok_b);                    // [push] ... timeout 후 ok=0
        fifo_push_raw(WIDTH'(8'hEE));                                    // 일부러 overflow
        seq_drain(n_popped);
        $display("[ex3_2]   drained=%0d checks=%0d", n_popped, chk_cnt);   // drained=8 checks=12

        //----------------------------------------------------------------------
        // C. directed : 동시 push+pop (empty 에서 / 1 개 있을 때)
        //----------------------------------------------------------------------
        $display("[ex3_2] --- C : push_pop ---");
        fifo_push_pop(WIDTH'(8'hC0), rdata_b, ok_b);                     // empty → read 무시
        $display("[ex3_2]   push_pop(c0) rd_ok=%0b", ok_b);             // rd_ok=0 (underflow)
        fifo_push_pop(WIDTH'(8'hC1), rdata_b, ok_b);
        if (ok_b) check_pop(rdata_b);
        $display("[ex3_2]   push_pop(c1) rd_ok=%0b rdata=%h", ok_b, rdata_b);   // rd_ok=1 rdata=c0
        fifo_push_pop(WIDTH'(8'hC2), rdata_b, ok_b);
        if (ok_b) check_pop(rdata_b);
        $display("[ex3_2]   push_pop(c2) rd_ok=%0b rdata=%h", ok_b, rdata_b);   // rd_ok=1 rdata=c1
        $display("[ex3_2]   exp_q = %s", q2str(exp_q));             // c2
        seq_drain(n_popped);
        $display("[ex3_2]   drained=%0d checks=%0d", n_popped, chk_cnt);   // drained=1 checks=15

        //----------------------------------------------------------------------
        // D. 동시 실행 : 빠른 producer + 느린 consumer (fork ... join)
        //    producer 가 full 에 막혀 기다렸다가 consumer 가 비우면 이어서 쓴다.
        //    소요 사이클은 시드에 따라 다르지만 결과 개수는 항상 같다.
        //----------------------------------------------------------------------
        $display("[ex3_2] --- D : producer / consumer ---");
        fork
            producer(8'h40, 2 * DEPTH);
            consumer(2 * DEPTH, 3);
        join
        $display("[ex3_2]   produced=%0d consumed=%0d checks=%0d",
                 n_produced, n_consumed, chk_cnt);                   // produced=16 consumed=16 checks=31

        //----------------------------------------------------------------------
        // E. 손 random : burst 4 번 + 매 사이클 random 200 → drain
        //----------------------------------------------------------------------
        $display("[ex3_2] --- E : random ---");
        seq_bursts(4);
        seq_random(200);
        seq_drain(n_popped);
        $display("[ex3_2]   checks=%0d (시드에 따라 다름)", chk_cnt);

        //----------------------------------------------------------------------
        // 리포트 : idle 2 사이클 뒤 (마지막 rd_valid 펄스를 모니터가 세도록)
        //----------------------------------------------------------------------
        fifo_idle(2);
        pass = (err_cnt == 0) && (chk_cnt > 0) && (exp_q.size() == 0) &&
               (n_rv_seen  == chk_cnt)   &&
               (n_ovf_seen == n_ovf_exp) &&
               (n_udf_seen == n_udf_exp);
        $display("[ex3_2] rd_valid seen=%0d checks=%0d | ovf seen/exp=%0d/%0d | udf seen/exp=%0d/%0d",
                 n_rv_seen, chk_cnt, n_ovf_seen, n_ovf_exp, n_udf_seen, n_udf_exp);
                 // ovf 1/1, udf 1/1 (B 의 강제 overflow, C 의 empty push_pop). 나머지는 시드 의존
        if (pass) $display("[ex3_2] PASS  seed=%0d checks=%0d", seed, chk_cnt);
        else      $display("[ex3_2] FAIL  seed=%0d errors=%0d checks=%0d", seed, err_cnt, chk_cnt);
        $finish;
    end

    initial begin : watchdog
        #200us;
        $display("[ex3_2] TIMEOUT");
        $display("[ex3_2] FAIL  seed=%0d errors=%0d checks=%0d (timeout)", seed, err_cnt, chk_cnt);
        $finish;
    end

    initial begin : dump
        if ($test$plusargs("DUMP")) begin
            $dumpfile("ex3_2.vcd");
            $dumpvars(0, ex3_2);
        end
    end

endmodule
