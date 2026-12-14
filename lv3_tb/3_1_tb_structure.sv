//==============================================================================
// 파일 : 3_1_tb_structure.sv
// 주제 : [Lv.3 / 3-1] 테스트벤치 구조 — 한 모듈 안에서 역할(층) 나누기
// 실행 : xrun -sv 3_1_tb_structure.sv -top ex3_1 +TEST=all +SEED=1
//        (xsim) xvlog -sv 3_1_tb_structure.sv ; xelab ex3_1 -s ex3_1 ;
//               xsim ex3_1 -R --testplusarg TEST=all --testplusarg SEED=1
//------------------------------------------------------------------------------
// 핵심 요약
//   - TB 를 역할별로 나눈다 : ① 클럭/리셋 ② 자극(driver) ③ 모니터 ④ 참조 모델
//     ⑤ 체커 ⑥ 리포트. 각 역할은 task/function 하나 또는 always 블록 하나.
//   - 모니터는 DUT 핀만 본다. 참조 모델은 모니터가 본 "입력" 만 먹는다 (DUT 출력 금지).
//   - plusarg(+TEST=, +SEED=, +NUM=, +VERBOSE ...) 로 재컴파일 없이 시나리오/시드를 바꾼다.
//   - 시드는 반드시 출력한다. FAIL 이 나면 같은 시드로 다시 돌려 재현한다.
//   - 종료 조건 = 자극 끝 + drain + 남은 기대값 0 + 체크 수 > 0 + 에러 0.
//     "시간이 다 됐으니 끝" 은 종료 조건이 아니다. 워치독은 끝나지 않는 TB 를 FAIL 로 만든다.
//   - DUT 는 2-10 의 sync_fifo 그대로. Lv.4 에서 이 층들이 그대로 class 로 바뀐다.
//==============================================================================
`timescale 1ns/1ps


//------------------------------------------------------------------------------
// 1. 왜 층을 나누나 — 2-10 TB 와 비교
//
//    2-10 의 TB 는 "always 하나에 비교 + 모델 갱신" 이 섞여 있었다. 작을 땐 괜찮지만
//      - 시나리오를 하나 추가할 때마다 initial 블록이 길어지고
//      - 체커를 바꾸려면 모델 코드까지 건드려야 하고
//      - 어떤 시나리오를 돌릴지 바꾸려면 다시 컴파일해야 한다.
//
//    이 파일의 구조 (모두 모듈 ex3_1 하나 안에 있음)
//
//      [① clk / rst]
//           |
//      [② 자극 : test_* task] --wr_en/rd_en/wr_data--> [ DUT sync_fifo ]
//                                     |                       |
//                                     +-----> [③ 모니터] <-----+   (posedge 마다 핀 샘플)
//                                                 | obs (관측 구조체)
//                                       +---------+---------+
//                                       v                   v
//                                  [⑤ 체커] <---예측--- [④ 참조 모델]
//                                       | err_cnt, 통계
//                                       v
//                                  [⑥ 리포트 / PASS·FAIL 판정]
//
//    통신 규칙
//      - ② 는 DUT 입력만 쓴다. 출력을 보고 판정하지 않는다 (판정은 ⑤ 의 일).
//      - ③ 은 "읽기 전용". DUT 핀을 샘플해서 obs 에 담기만 한다.
//      - ④ 는 obs 의 입력 필드(wr_en, rd_en, wr_data) 만 쓴다. obs.full 같은 출력을 쓰면
//        DUT 버그가 모델로 그대로 복사돼서 비교가 항상 같게 나온다.
//      - ⑤ 는 ④ 의 예측과 obs 의 출력 필드를 비교만 한다. 모델을 바꾸지 않는다.
//
//    Lv.4 (class 기반) 와의 대응
//      | 이 파일 (모듈 하나)        | Lv.4 class            | Lv.6 UVM              |
//      |----------------------------|-----------------------|-----------------------|
//      | drive() / test_* task      | driver + generator    | uvm_driver + sequence |
//      | always @(posedge) monitor  | monitor               | uvm_monitor           |
//      | model_step() + m_q         | reference model       | predictor             |
//      | check_cycle()              | scoreboard            | uvm_scoreboard        |
//      | +TEST= 분기 (case)          | test class            | uvm_test + UVM_TESTNAME|
//      | report()                   | report 함수           | report_phase          |
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 2. DUT : lv2_rtl/2_10_sync_fifo.sv 에서 복사
//    (정책 요약 : full 에서 write / empty 에서 read 는 무시 + 에러 펄스,
//     읽기 데이터는 iRD_EN 받아진 다음 사이클에 oRD_DATA/oRD_VALID)
//------------------------------------------------------------------------------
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
// 3. plusarg — 실행할 때 명령줄에서 값을 넘기는 방법
//
//    | plusarg        | 시스템 함수                               | 기본값 | 의미                 |
//    |----------------|-------------------------------------------|--------|----------------------|
//    | +TEST=<이름>   | $value$plusargs("TEST=%s", test_name)     | all    | 시나리오 선택        |
//    | +SEED=<정수>   | $value$plusargs("SEED=%d", seed)          | 1      | 자극 스레드 시드     |
//    | +NUM=<정수>    | $value$plusargs("NUM=%d", num_rand)       | 300    | 랜덤 사이클 수       |
//    | +TIMEOUT=<정수>| $value$plusargs("TIMEOUT=%d", timeout_cyc)| 20000  | 워치독 (사이클)      |
//    | +MAX_ERR=<정수>| $value$plusargs("MAX_ERR=%d", max_err)    | 10     | 이만큼 틀리면 중단   |
//    | +VERBOSE       | $test$plusargs("VERBOSE")                 | 꺼짐   | 매 사이클 모니터 출력|
//    | +DUMP          | $test$plusargs("DUMP")                    | 꺼짐   | VCD 덤프             |
//
//    - $value$plusargs 는 찾으면 1 을 돌려주고 변수에 값을 넣는다. 못 찾으면 0, 변수는 그대로
//      → 변수 선언 초기값이 곧 기본값이 된다.
//    - $test$plusargs 는 "앞부분 일치" 다. +VERBOSE_ALL 도 "VERBOSE" 에 걸린다. 이름을 겹치지 않게.
//    - 명령줄 표기
//        xrun : xrun ... +TEST=smoke +SEED=7 +VERBOSE
//        xsim : xsim ex3_1 -R --testplusarg TEST=smoke --testplusarg SEED=7 --testplusarg VERBOSE
//
//    시드 이야기
//    - SV 의 $urandom 은 "스레드(initial/always/fork 자식) 마다" 자기 RNG 를 갖는다.
//      각 스레드의 초기 시드는 시뮬레이터 전역 시드 + 스레드 생성 순서에서 정해진다.
//        전역 시드 : xrun -svseed 7 (또는 -svseed random) / xsim -sv_seed 7
//    - void'($urandom(seed)) : "지금 이 스레드" 의 RNG 를 seed 로 다시 심는다.
//      그래서 자극을 만드는 main initial 안에서, 첫 $urandom 호출보다 먼저 부른다.
//      (같은 일 : process::self().srandom(seed); — Lv.4 class 에서 다시 봄)
//    - 같은 시드라도 시뮬레이터가 다르면 숫자열이 다르다 (RNG 알고리즘이 표준이 아님).
//      또 함수 인자 평가 순서도 표준이 정하지 않으므로 drive($urandom, $urandom) 같은 코드는
//      툴마다 다른 값이 나온다. 재현은 "같은 툴 + 같은 코드 + 같은 시드" 에서만 보장.
//
//    나쁜 예 : 시드를 출력하지 않는 TB
//      → 밤새 돌린 회귀에서 FAIL 1 건이 나와도 재현할 방법이 없다.
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 4. 종료 조건 (end-of-test)
//
//    | 조건                         | 왜 필요한가                                         |
//    |------------------------------|-----------------------------------------------------|
//    | 자극 task 가 모두 끝남       | 당연                                                |
//    | drain : FIFO 를 비울 때까지 read | 안에 남은 데이터는 "비교되지 않은 데이터" 다      |
//    | idle 2 사이클                | 마지막 read 의 oRD_VALID 는 한 사이클 뒤에 나온다    |
//    | 모델 큐가 비었음             | 기대한 출력이 아직 안 나온 것 = 데이터 유실         |
//    | data_chk == 받아들인 write 수 | 쓴 것은 전부 읽어서 비교했다                       |
//    | chk_cnt > 0                  | 체커가 한 번도 안 돌았는데 PASS 가 찍히는 사고 방지 |
//    | err_cnt == 0                 | 당연                                                |
//
//    나쁜 예 1 : initial #10000 $finish;
//      → 자극이 길어지면 중간에 끊기고, 짧으면 놀다 끝난다. PASS/FAIL 판정도 없다.
//    나쁜 예 2 : if (err_cnt == 0) $display("PASS");
//      → 리셋이 안 풀려서(rst_n=x) 체커가 한 번도 안 돌아도 PASS. chk_cnt > 0 을 같이 본다.
//    워치독 : 종료 조건이 영원히 안 오면(예 : 핸드셰이크 데드락) TIMEOUT 을 찍고 FAIL.
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 5. 테스트벤치 top
//------------------------------------------------------------------------------
module ex3_1;

    //==========================================================================
    // 5-1. 파라미터 · DUT 연결 신호
    //==========================================================================
    localparam int WIDTH = 8;
    localparam int DEPTH = 8;
    localparam int AF    = DEPTH - 2;
    localparam int CW    = $clog2(DEPTH) + 1;

    logic             clk = 1'b0;
    logic             rst_n;

    logic             wr_en, rd_en;
    logic [WIDTH-1:0] wr_data;
    logic [WIDTH-1:0] rd_data;
    logic             rd_valid;
    logic             full, empty, afull;
    logic [CW-1:0]    count;
    logic             ovf, udf;

    //==========================================================================
    // 5-2. 설정 (plusarg 로 덮어씀) — 선언 초기값 = 기본값
    //==========================================================================
    string test_name   = "all";
    int    seed        = 1;
    int    num_rand    = 300;
    int    timeout_cyc = 20000;
    int    max_err     = 10;
    bit    verbose     = 1'b0;
    bit    cfg_done    = 1'b0;          // plusarg 읽기 끝났음 → 워치독 시작 신호

    //==========================================================================
    // 5-3. 모니터가 한 사이클에 본 것 (관측 구조체)
    //      Lv.4 에서는 이것이 transaction class 가 된다.
    //==========================================================================
    typedef struct {
        logic             wr_en;
        logic             rd_en;
        logic [WIDTH-1:0] wr_data;
        logic             full;
        logic             empty;
        logic             afull;
        logic [CW-1:0]    count;
        logic             rd_valid;
        logic [WIDTH-1:0] rd_data;
        logic             ovf;
        logic             udf;
    } obs_t;

    obs_t             obs;

    //==========================================================================
    // 5-4. 참조 모델 상태
    //   m_cnt : 에지 "직후" DUT 안에 있어야 할 개수 (= oCOUNT 예측)
    //   m_q   : 받아들였지만 아직 oRD_DATA 로 "확인되지 않은" 데이터
    //           → read 가 받아진 사이클엔 m_cnt 는 줄지만 데이터는 다음 사이클에 나오므로
    //             m_q 에는 한 사이클 더 남아 있다.  불변식 : m_q.size() == m_cnt + exp_rd_valid
    //==========================================================================
    int               m_cnt        = 0;
    logic [WIDTH-1:0] m_q [$];
    bit               exp_rd_valid = 1'b0;
    bit               exp_ovf      = 1'b0;
    bit               exp_udf      = 1'b0;

    //==========================================================================
    // 5-5. 결과 / 통계
    //==========================================================================
    int               err_cnt  = 0;
    int               chk_cnt  = 0;     // 사이클 체크 횟수
    int               data_chk = 0;     // 읽기 데이터 비교 횟수
    int               n_wr     = 0;     // 받아들인 write
    int               n_rd     = 0;     // 받아들인 read
    int               n_ovf    = 0;
    int               n_udf    = 0;
    bit               reported = 1'b0;  // report 두 번 찍기 방지

    //==========================================================================
    // DUT
    //==========================================================================
    sync_fifo #(
        .WIDTH    (WIDTH),
        .DEPTH    (DEPTH),
        .AF_LEVEL (AF   )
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

    //==========================================================================
    // ① 클럭 (10ns, 100MHz)
    //==========================================================================
    always #5 clk = ~clk;

    //==========================================================================
    // ① 리셋 task — DUT 와 "모델을 함께" 리셋한다
    //   나쁜 예 : DUT 만 리셋 → 모델엔 옛 데이터가 남아 이후 비교가 전부 FAIL.
    //   rst_n 해제는 negedge 에서 (posedge 와 겹치면 DUT 가 이번 에지에 리셋인지 아닌지 모호)
    //==========================================================================
    task automatic apply_reset(input int n_cyc);
        rst_n        = 1'b0;
        wr_en        = 1'b0;
        rd_en        = 1'b0;
        wr_data      = '0;
        m_q.delete();
        m_cnt        = 0;
        exp_rd_valid = 1'b0;
        exp_ovf      = 1'b0;
        exp_udf      = 1'b0;
        repeat (n_cyc) @(posedge clk);
        @(negedge clk) rst_n = 1'b1;
    endtask

    //==========================================================================
    // ② 자극 : 한 번 호출 = 입력 설정 후 다음 negedge 까지 = 정확히 1 사이클
    //   - negedge 에서 바꾸므로 posedge 에서 DUT/모니터가 보는 값은 반 주기 동안 안정 (race 없음)
    //   - 호출 규약 : negedge 직후에 부르고, negedge 에서 돌아온다.
    //==========================================================================
    task automatic drive(input logic wr, input logic rd, input logic [WIDTH-1:0] data);
        wr_en   = wr;
        rd_en   = rd;
        wr_data = data;
        @(negedge clk);
    endtask

    //==========================================================================
    // ③ 모니터 : posedge 에서 핀을 샘플 → ⑤ 체커 → ④ 모델 순서로 호출
    //   - posedge 에서 always 가 깨어나는 순간 DUT 의 NBA(<=) 갱신은 아직 안 일어났다
    //     → 출력은 "에지 직전 값", 입력은 negedge 에 바뀐 안정된 값.
    //   - 체커를 먼저, 모델 갱신을 나중에 : 비교는 "현재 예측" 과, 갱신은 "이번 에지 결과" 로.
    //     순서를 바꾸면 한 사이클 앞선 예측과 비교하게 돼서 전부 FAIL.
    //==========================================================================
    always @(posedge clk) begin : monitor
        if (rst_n === 1'b1) begin
            obs.wr_en    = wr_en;
            obs.rd_en    = rd_en;
            obs.wr_data  = wr_data;
            obs.full     = full;
            obs.empty    = empty;
            obs.afull    = afull;
            obs.count    = count;
            obs.rd_valid = rd_valid;
            obs.rd_data  = rd_data;
            obs.ovf      = ovf;
            obs.udf      = udf;

            if (verbose) print_obs(obs);
            check_cycle(obs);           // ⑤
            model_step(obs);            // ④

            if (err_cnt >= max_err) begin
                $display("[ex3_1] MAX_ERR(%0d) 도달 — 중단", max_err);
                report();
                $finish;
            end
        end
    end

    function automatic void print_obs(input obs_t o);
        $display("%t MON wr=%b(%h) rd=%b | full=%b empty=%b cnt=%0d af=%b rv=%b rdata=%h ovf=%b udf=%b",
                 $time, o.wr_en, o.wr_data, o.rd_en, o.full, o.empty, o.count, o.afull,
                 o.rd_valid, o.rd_data, o.ovf, o.udf);
    endfunction

    //==========================================================================
    // ④ 참조 모델 : 관측된 "입력" 만으로 다음 상태를 예측
    //   - 판정은 에지 직전의 m_cnt 로 (DUT 정책 : wr_ok = wr_en && !full)
    //   - 나쁜 예 : rd_ok = o.rd_en && !o.empty;   ← DUT 의 empty 를 믿음
    //               DUT empty 가 틀리면 모델도 같이 틀려서 체커가 못 잡는다.
    //==========================================================================
    function automatic void model_step(input obs_t o);
        bit wr_ok;
        bit rd_ok;

        // (a) 이번 사이클에 확인된 read 데이터는 큐에서 뺀다 (모델 자신의 예측 기준)
        if (exp_rd_valid && m_q.size() > 0) void'(m_q.pop_front());

        // (b) 이번 posedge 에서 일어날 일
        wr_ok        = o.wr_en && (m_cnt != DEPTH);
        rd_ok        = o.rd_en && (m_cnt != 0);
        exp_ovf      = o.wr_en && !wr_ok;
        exp_udf      = o.rd_en && !rd_ok;
        exp_rd_valid = rd_ok;
        if (wr_ok) m_q.push_back(o.wr_data);
        m_cnt        = m_cnt + int'(wr_ok) - int'(rd_ok);

        // (c) 통계
        n_wr  += int'(wr_ok);
        n_rd  += int'(rd_ok);
        n_ovf += int'(exp_ovf);
        n_udf += int'(exp_udf);
    endfunction

    //==========================================================================
    // ⑤ 체커 : 예측 vs 관측. 모델 상태는 절대 바꾸지 않는다.
    //   - !== 사용 : 출력이 x 면 != 는 x → if 거짓 → 오류를 놓친다.
    //   - 입력이 x 인지도 본다 : 자극 쪽 버그(초기화 안 된 신호)를 DUT 버그로 착각하지 않게.
    //==========================================================================
    function automatic void check_cycle(input obs_t o);
        chk_cnt++;

        if ($isunknown({o.wr_en, o.rd_en})) begin
            err_cnt++;
            $display("%t ERROR [stim] 입력에 x : wr_en=%b rd_en=%b", $time, o.wr_en, o.rd_en);
        end

        if (o.full     !== (m_cnt == DEPTH) ||
            o.empty    !== (m_cnt == 0)     ||
            o.count    !== CW'(m_cnt)       ||
            o.afull    !== (m_cnt >= AF)    ||
            o.rd_valid !== exp_rd_valid     ||
            o.ovf      !== exp_ovf          ||
            o.udf      !== exp_udf) begin
            err_cnt++;
            $display("%t ERROR [flag] DUT full=%b empty=%b cnt=%0d af=%b rv=%b ovf=%b udf=%b | exp cnt=%0d rv=%b ovf=%b udf=%b",
                     $time, o.full, o.empty, o.count, o.afull, o.rd_valid, o.ovf, o.udf,
                     m_cnt, exp_rd_valid, exp_ovf, exp_udf);
        end

        if (exp_rd_valid) begin
            data_chk++;
            if (m_q.size() == 0) begin
                err_cnt++;
                $display("%t ERROR [model] 읽기 예측인데 모델 큐가 비었음", $time);
            end else if (o.rd_data !== m_q[0]) begin
                err_cnt++;
                $display("%t ERROR [data] rd_data=%h exp=%h", $time, o.rd_data, m_q[0]);
            end
        end

        // 모델 자기 점검 (불변식). 모델 버그를 DUT 버그로 오해하지 않게.
        if (m_q.size() != m_cnt + int'(exp_rd_valid)) begin
            err_cnt++;
            $display("%t ERROR [model] 불변식 깨짐 size=%0d cnt=%0d", $time, m_q.size(), m_cnt);
        end
    endfunction

    //==========================================================================
    // ⑥ 리포트 : 종료 조건(4 절) 을 전부 확인하고 PASS/FAIL
    //==========================================================================
    function automatic void report();
        bit pass;
        if (reported) return;
        reported = 1'b1;

        pass = (err_cnt == 0) && (chk_cnt > 0) && (m_q.size() == 0) &&
               (m_cnt == 0)   && (data_chk == n_wr);

        $display("[ex3_1] ---------------- REPORT ----------------");
        $display("[ex3_1] cycles=%0d wr=%0d rd=%0d data_chk=%0d ovf=%0d udf=%0d leftover=%0d",
                 chk_cnt, n_wr, n_rd, data_chk, n_ovf, n_udf, m_q.size());
        if (pass) $display("[ex3_1] PASS  test=%s seed=%0d checks=%0d", test_name, seed, chk_cnt);
        else      $display("[ex3_1] FAIL  test=%s seed=%0d errors=%0d checks=%0d",
                           test_name, seed, err_cnt, chk_cnt);
        $display("[ex3_1] 재현 : +TEST=%s +SEED=%0d", test_name, seed);
    endfunction

    //==========================================================================
    // 설정 읽기
    //==========================================================================
    function automatic void read_plusargs();
        void'($value$plusargs("TEST=%s",    test_name  ));
        void'($value$plusargs("SEED=%d",    seed       ));
        void'($value$plusargs("NUM=%d",     num_rand   ));
        void'($value$plusargs("TIMEOUT=%d", timeout_cyc));
        void'($value$plusargs("MAX_ERR=%d", max_err    ));
        verbose = ($test$plusargs("VERBOSE") != 0);
    endfunction

    //==========================================================================
    // ② 시나리오 (test) — 자극 task 를 조합한 것. 체크 코드는 한 줄도 없다.
    //==========================================================================

    // smoke : 가장 짧은 정상 동작 확인. 회귀의 첫 관문.
    task automatic test_smoke();
        $display("[ex3_1] --- test_smoke ---");
        drive(1'b1, 1'b0, WIDTH'(8'h11));
        drive(1'b1, 1'b0, WIDTH'(8'h22));
        drive(1'b1, 1'b0, WIDTH'(8'h33));
        repeat (3) drive(1'b0, 1'b1, '0);           // 11, 22, 33 이 차례로 나온다
    endtask

    // fill_drain : 경계 조건 (full + overflow 2 번, empty + underflow 2 번)
    task automatic test_fill_drain();
        $display("[ex3_1] --- test_fill_drain ---");
        for (int i = 0; i < DEPTH + 2; i++) drive(1'b1, 1'b0, WIDTH'(8'hA0 + i));
        for (int i = 0; i < DEPTH + 2; i++) drive(1'b0, 1'b1, '0);
    endtask

    // random : 3 구간 (write 위주 → read 위주 → 반반) 으로 full/empty 를 여러 번 왕복
    task automatic test_random(input int n);
        int wr_pct;
        int rd_pct;
        logic w, r;
        $display("[ex3_1] --- test_random n=%0d ---", n);
        for (int i = 0; i < n; i++) begin
            if      (i < n / 3)       begin wr_pct = 70; rd_pct = 30; end
            else if (i < 2 * n / 3)   begin wr_pct = 30; rd_pct = 70; end
            else                      begin wr_pct = 50; rd_pct = 50; end
            // 인자 안에서 $urandom 을 여러 번 부르면 평가 순서가 툴마다 다르다 → 먼저 변수로
            w = ($urandom_range(99, 0) < wr_pct);
            r = ($urandom_range(99, 0) < rd_pct);
            drive(w, r, WIDTH'($urandom));
        end
    endtask

    // drain : 모델이 "DUT 에 남았다" 고 예측하는 만큼 read → idle 2 사이클
    //   m_cnt 는 posedge 에서 갱신되므로 negedge 인 지금 읽으면 최신 값.
    //   guard : 모델/DUT 가 어긋나 m_cnt 가 안 줄어도 무한 루프가 되지 않게.
    task automatic drain();
        int guard;
        guard = 0;
        while (m_cnt != 0 && guard < 2 * DEPTH) begin
            drive(1'b0, 1'b1, '0);
            guard++;
        end
        drive(1'b0, 1'b0, '0);      // 마지막 read 의 rd_valid 를 모니터가 본다
        drive(1'b0, 1'b0, '0);      // rd_valid 가 0 으로 내려간 것까지 본다
    endtask

    //==========================================================================
    // main : 설정 → 시드 → 리셋 → 시나리오 → drain → 리포트
    //==========================================================================
    initial begin : main
        $timeformat(-9, 0, " ns", 8);
        read_plusargs();
        void'($urandom(seed));          // 이 스레드(main) 의 RNG 를 seed 로 심는다
        cfg_done = 1'b1;
        $display("[ex3_1] config : TEST=%s SEED=%0d NUM=%0d TIMEOUT=%0d MAX_ERR=%0d VERBOSE=%0b",
                 test_name, seed, num_rand, timeout_cyc, max_err, verbose);

        apply_reset(3);

        case (test_name)
            "smoke"      : test_smoke();
            "fill_drain" : test_fill_drain();
            "random"     : test_random(num_rand);
            "all"        : begin
                               test_smoke();
                               test_fill_drain();
                               test_random(num_rand);
                           end
            default      : begin
                               // 오타로 아무 것도 안 돌고 PASS 되는 것을 막는다
                               $display("[ex3_1] ERROR 알 수 없는 TEST=%s", test_name);
                               err_cnt++;
                           end
        endcase

        drain();
        report();
        $finish;
    end

    //==========================================================================
    // 워치독 : plusarg 를 읽은 뒤에 시작 (TIMEOUT 값을 알아야 하므로)
    //==========================================================================
    initial begin : watchdog
        wait (cfg_done);
        repeat (timeout_cyc) @(posedge clk);
        $display("[ex3_1] TIMEOUT %0d cycles — 종료 조건에 도달하지 못함", timeout_cyc);
        err_cnt++;
        report();
        $finish;
    end

    //==========================================================================
    // 파형 : +DUMP 일 때만 (긴 회귀에서 VCD 가 디스크를 채우지 않게)
    //==========================================================================
    initial begin : dump
        if ($test$plusargs("DUMP")) begin
            $dumpfile("ex3_1.vcd");
            $dumpvars(0, ex3_1);
        end
    end

    //--------------------------------------------------------------------------
    // 예상 출력 (손 계산, 사이클 = drive 호출 수)
    //
    //   +TEST=smoke
    //     [ex3_1] cycles=8 wr=3 rd=3 data_chk=3 ovf=0 udf=0 leftover=0
    //     [ex3_1] PASS  test=smoke seed=1 checks=8
    //       (drive 6 번 + drain 의 read 0 번 + idle 2 번)
    //
    //   +TEST=fill_drain
    //     [ex3_1] cycles=22 wr=8 rd=8 data_chk=8 ovf=2 udf=2 leftover=0
    //     [ex3_1] PASS  test=fill_drain seed=1 checks=22
    //       (write 10 + read 10 + drain 0 + idle 2)
    //
    //   +TEST=random / all
    //     cycles, wr, rd, ovf, udf 는 시드에 따라 다름. PASS 여야 한다.
    //       all 의 cycles = 6 + 20 + NUM + (drain 에서 read 한 수) + 2
    //
    //   +TEST=smok (오타)
    //     [ex3_1] ERROR 알 수 없는 TEST=smok
    //     [ex3_1] FAIL  test=smok seed=1 errors=1 checks=2
    //       (drain 의 idle 2 사이클만 체크됨 → chk_cnt>0 이지만 err_cnt=1 이라 FAIL)
    //
    //   +TIMEOUT=10 : 시작 후 10 번째 posedge (95 ns) 에서 자극 도중에 끊김
    //     [ex3_1] TIMEOUT 10 cycles — 종료 조건에 도달하지 못함
    //     [ex3_1] FAIL  test=all seed=1 errors=1 checks=...
    //--------------------------------------------------------------------------

endmodule
