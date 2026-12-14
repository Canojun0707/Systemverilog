//==============================================================================
// 파일 : 5_1_covergroup.sv
// 주제 : [Lv.5 / 5-1] functional coverage : covergroup, bin, cross
// 실행 : xrun -sv 5_1_covergroup.sv -top ex5_1
//        xvlog -sv 5_1_covergroup.sv ; xelab ex5_1 -s ex5_1 ; xsim ex5_1 -R
//------------------------------------------------------------------------------
// 핵심 요약
//   - code coverage(줄/분기/토글)는 "코드가 실행됐나", functional coverage 는
//     "검증 계획에 적은 상황이 실제로 일어났나" 를 잰다. 둘은 서로 대신하지 못한다.
//   - covergroup = 측정 단위. 안에 coverpoint(값 하나) 와 cross(값 조합) 를 둔다.
//   - bin = "이 값(범위/전이)이 한 번이라도 나왔나" 를 세는 칸. coverage = 친 bin / 전체 bin.
//   - 샘플 시점 : 클럭 이벤트(@(posedge clk)) 로 자동, 또는 .sample() 로 직접.
//   - ignore_bins 는 분모에서 뺀다. illegal_bins 는 분모에서 빼고, 맞으면 런타임 에러.
//   - option.weight / at_least / goal / per_instance 로 계산 방식을 조정한다.
//   - get_coverage() = 타입(모든 인스턴스) 기준, get_inst_coverage() = 인스턴스 기준.
//==============================================================================
`timescale 1ns/1ps


//------------------------------------------------------------------------------
// 1. code coverage vs functional coverage
//
//   | 구분       | code coverage                     | functional coverage                  |
//   |------------|-----------------------------------|--------------------------------------|
//   | 무엇을     | line, branch, condition, toggle,  | 검증 계획의 기능 항목                 |
//   |            | FSM state/arc                     | (예 : full 에서 write 시도)          |
//   | 누가 만드나 | 툴이 RTL 에서 자동 추출            | 엔지니어가 covergroup 을 직접 작성    |
//   | 100% 의 뜻 | 모든 코드가 한 번은 실행됨          | 적어 둔 상황이 모두 한 번은 일어남     |
//   | 못 잡는 것 | "없는 기능" (코드가 없으니 측정 X)  | 적지 않은 상황 (계획 누락)            |
//   | 켜는 법    | xrun -coverage all (imc 로 보기)  | 코드에 covergroup 만 있으면 수집       |
//
//   - code 100% + functional 60% : 코드는 다 돌았지만 중요한 "조합" 을 안 해 봤다.
//   - functional 100% + code 70% : 계획이 모자라거나, 죽은 코드가 있다.
//   - 결론 : 둘 다 본다. sign-off 기준은 보통 "functional 100% + code 리뷰 완료".
//
//   (xsim) 코드 커버리지는 xelab 의 --cc_type 계열 옵션, 리포트는 xcrg 를 쓰는 것으로 알려져
//          있다. 버전마다 옵션이 달라 UG900 을 확인할 것 (미검증).
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 2. covergroup 문법 한눈에 보기
//
//   covergroup cg_name [@(샘플 이벤트)];        ← 이벤트가 없으면 .sample() 로만 샘플
//       option.per_instance = 1;                 ← covergroup 전체 옵션
//       cp_a : coverpoint 식 [iff (조건)] {
//           bins        b0     = {0};            ← 값 하나
//           bins        rng    = {[1:3]};        ← 범위 하나 = bin 하나
//           bins        each[] = {[4:7]};        ← 값마다 bin 하나씩 (4 개)
//           bins        two[2] = {[8:15]};       ← 범위를 bin 2 개로 균등 분할
//           wildcard bins odd  = {4'b???1};      ← ? 는 don't care
//           bins        tr     = (1 => 2);       ← 전이(transition) : 직전 샘플 1, 이번 샘플 2
//           ignore_bins ign    = {15};           ← 분모에서 제외 (관심 없음)
//           illegal_bins bad   = {14};           ← 나오면 에러 (나오면 안 되는 값)
//       }
//       cx_ab : cross cp_a, cp_b { ignore_bins ... = binsof(cp_b) intersect {3}; }
//   endgroup
//
//   covergroup 은 "타입" 이다 → class 처럼 new 로 인스턴스를 만들어야 수집이 시작된다.
//   나쁜 예 : covergroup 만 선언하고 new 를 빼먹음 → 에러 없이 coverage 0 (가장 흔한 실수)
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 3. DUT : lv2_rtl/2_10_sync_fifo.sv 에서 복사 (설명 주석은 원본 참고)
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
// 4. class 안의 covergroup (embedded covergroup) — 검증 환경에서 가장 많이 쓰는 형태
//
//   - class 안에 covergroup 을 선언하면 class 멤버 변수를 그대로 샘플할 수 있다.
//   - 반드시 class 의 new() 안에서 cg = new(); 로 만든다 (다른 곳에서 new 하면 에러).
//   - 샘플 이벤트 없이 선언하고, 모니터가 트랜잭션을 받을 때 sample() 을 부른다.
//     → "언제 샘플할지" 를 TB 가 정확히 통제 (클럭마다가 아니라 의미 있는 순간마다)
//
//   검증 계획 (이 covergroup 이 답하는 질문)
//     cp_op      : idle / write 만 / read 만 / 동시 rd+wr 가 다 나왔나
//     cp_flag    : empty / full / 그 사이 상태를 다 거쳤나 (full && empty 는 불법)
//     cp_count   : count 0 ~ DEPTH 를 전부 거쳤나 (DEPTH 초과는 불법)
//     cx_op_flag : "full 에서 write(overflow)", "empty 에서 read(underflow)" 같은 경계 조합
//     cp_burst   : write 가 4 사이클 연속으로 들어온 적이 있나 (전이 bin)
//------------------------------------------------------------------------------
package fifo_cov_pkg;

    localparam int DEPTH = 8;
    localparam int CW    = $clog2(DEPTH) + 1;

    class fifo_cov;

        // 샘플할 값 : sample_txn() 이 채운 뒤 cg.sample() 호출
        bit          wr;
        bit          rd;
        bit          full;
        bit          empty;
        bit [CW-1:0] count;

        covergroup cg;
            option.per_instance         = 1;   // 인스턴스별 결과도 따로 저장
            type_option.merge_instances = 1;   // 타입 coverage = 인스턴스들의 bin 합집합
            //   merge_instances = 0 (기본) 이면 타입 coverage = 인스턴스 coverage 의 가중 평균.
            //   툴마다 지원/기본 동작이 달라 결과가 다를 수 있음 (미검증)

            cp_op : coverpoint {wr, rd} {
                bins idle    = {2'b00};
                bins rd_only = {2'b01};
                bins wr_only = {2'b10};
                bins both    = {2'b11};
            }

            cp_flag : coverpoint {full, empty} {
                bins         f_normal = {2'b00};
                bins         f_empty  = {2'b01};
                bins         f_full   = {2'b10};
                illegal_bins f_both   = {2'b11};   // DUT 버그가 아니면 절대 안 나옴
            }

            cp_count : coverpoint count {
                bins         zero  = {0};
                bins         mid[] = {[1:DEPTH-1]};    // 7 개
                bins         max   = {DEPTH};
                illegal_bins over  = {[DEPTH+1:$]};    // $ = 그 폭의 최댓값 (여기선 15)
            }   // 전체 9 bins

            // cross : cp_op(4) x cp_flag(3, illegal 제외) = 12 bins
            //   illegal/ignore 로 빠진 bin 은 cross 에도 들어가지 않는다.
            cx_op_flag : cross cp_op, cp_flag;

            // 전이 bin : 연속 4 번 샘플에서 wr == 1
            cp_burst : coverpoint wr {
                bins wr_burst4 = (1 [*4]);
            }
        endgroup

        function new(string name);
            cg = new();                 // ★ embedded covergroup 은 여기서만 new 가능
            cg.set_inst_name(name);     // 리포트에서 인스턴스 구분용
        endfunction

        // 모니터가 부르는 함수 : 값을 저장한 뒤 sample
        function void sample_txn(bit i_wr, bit i_rd, bit i_full, bit i_empty, bit [CW-1:0] i_count);
            wr    = i_wr;
            rd    = i_rd;
            full  = i_full;
            empty = i_empty;
            count = i_count;
            cg.sample();
        endfunction

    endclass

endpackage


//------------------------------------------------------------------------------
// 5. ex5_1 : 두 가지 데모
//   A. 모듈 안 covergroup + sample() 직접 호출 — 값 7 개를 넣고 손계산과 비교
//   B. FIFO 를 directed 시나리오로 돌리며
//        - class covergroup 두 인스턴스 (cov_a : 전부 샘플, cov_b : 앞 7 샘플만)
//        - 모듈 covergroup + 샘플 이벤트 @(posedge clk)
//------------------------------------------------------------------------------
module ex5_1;
    import fifo_cov_pkg::*;

    //==========================================================================
    // A-1. 모듈 covergroup : 모듈 변수 val, op 를 샘플 (이벤트 없음 → sample() 로만)
    //      op 의미 : 0=IDLE, 1=WR, 2=RD, 3=WR+RD
    //==========================================================================
    bit [3:0] val;
    bit [1:0] op;

    covergroup cg_demo;
        option.per_instance = 1;
        option.goal         = 90;   // 목표치(리포트 표시용). 계산 값 자체는 바뀌지 않는다

        // 명시 bin 7 개 (zero, low, mid x4, high), 15 는 ignore
        cp_val : coverpoint val {
            bins        zero   = {0};
            bins        low    = {[1:3]};
            bins        mid[]  = {[4:7]};
            bins        high   = {[8:14]};
            ignore_bins unused = {15};
        }

        // bin 을 안 적으면 auto bin : 2 비트 → 값마다 하나씩 4 개 (auto_bin_max 기본 64)
        cp_op : coverpoint op;

        // wildcard + at_least : 4 번 이상 맞아야 "covered"
        cp_wild : coverpoint val {
            option.at_least = 4;
            wildcard bins even = {4'b???0};
            wildcard bins odd  = {4'b???1};
        }

        // 전이 bin 5 개
        cp_trans : coverpoint op {
            bins wr_to_rd  = (1 => 2);
            bins wr_x3     = (1 [*3]);          // 연속 3 샘플 동안 1
            bins idle_wr_rd = (0 => 1 => 2);
            bins wr_to_idle = (1 => 0);
            bins rd_to_idle = (2 => 0);
        }

        // cross 재료 전용 coverpoint : weight 0 → 그룹 점수에는 안 들어감
        //   option.weight      : 인스턴스 coverage(get_inst_coverage) 계산용 가중치
        //   type_option.weight : 타입 coverage(get_coverage) 계산용 가중치 (LRM 19.7)
        //   → 둘 다 0 으로 둬야 inst/type 결과가 같아진다. option 만 0 이면 타입 쪽은
        //     cp_size(100) 가 weight 1 로 들어가 (345.48 + 100) / 6 = 74.25 가 될 수 있다.
        //   나쁜 예 : bins small = ...  → small/medium/large 는 Verilog 예약어(전하 세기)라
        //            컴파일 에러. bin 이름도 식별자 규칙을 따른다.
        cp_size : coverpoint val {
            option.weight      = 0;
            type_option.weight = 0;
            bins sz_small = {[0:7]};
            bins sz_big   = {[8:15]};
        }

        // 2 x 4 = 8 bins 중 op==3 인 2 개를 ignore → 6 bins
        cx_size_op : cross cp_size, cp_op {
            ignore_bins no_wrrd = binsof(cp_op) intersect {3};
        }
        //   (참고) cross 안에 bins 를 직접 적으면 "적은 bin + 나머지 자동 bin" 이 같이 생긴다.
        //          분모 계산이 헷갈리므로 처음엔 ignore_bins 로 빼는 방식이 읽기 쉽다.
    endgroup

    //==========================================================================
    // A-2. 샘플할 값 7 개와 손계산
    //
    //   #   val  op  | cp_val  cp_wild  cp_size   cp_trans(op 흐름)
    //   1    0   0   | zero    even     sz_small
    //   2    2   1   | low     even     sz_small  0=>1
    //   3    5   2   | mid[5]  odd      sz_small  0=>1=>2 , 1=>2
    //   4    5   1   | mid[5]  odd      sz_small
    //   5    9   1   | high    odd      sz_big
    //   6   12   1   | high    even     sz_big    1[*3] (4~6)
    //   7   15   0   | (무시)  odd      sz_big    1=>0
    //
    //   cp_val     : zero, low, mid[5], high / 7            = 4/7 = 57.14
    //   cp_op      : 0, 1, 2 / 4 (3 은 안 나옴)               = 3/4 = 75.00
    //   cp_wild    : even 3 번(<4, 미달), odd 4 번(충족)       = 1/2 = 50.00
    //   cp_trans   : rd_to_idle 만 못 침                      = 4/5 = 80.00
    //   cx_size_op : sz_small×{0,1,2}, sz_big×{0,1} / 6 (sz_big×2 없음) = 5/6 = 83.33
    //   cp_size    : 100 이지만 weight 0 (option + type_option) → 그룹 계산에서 빠짐
    //   그룹       : (57.14 + 75 + 50 + 80 + 83.33) / 5      = 69.10
    //   (각 항목 weight 기본 1. 가중 평균 = Σ(weight × coverage) / Σweight)
    //==========================================================================
    bit [3:0] s_val [7] = '{4'd0, 4'd2, 4'd5, 4'd5, 4'd9, 4'd12, 4'd15};
    bit [1:0] s_op  [7] = '{2'd0, 2'd1, 2'd2, 2'd1, 2'd1, 2'd1,  2'd0};

    cg_demo cg_demo_i;

    //==========================================================================
    // B-1. FIFO 연결
    //==========================================================================
    localparam int WIDTH = 8;

    logic             clk = 1'b0;
    logic             rst_n;
    logic             wr_en, rd_en;
    logic [WIDTH-1:0] wr_data;
    logic [WIDTH-1:0] rd_data;
    logic             rd_valid;
    logic             full, empty, afull;
    logic [CW-1:0]    count;
    logic             ovf, udf;

    sync_fifo #(
        .WIDTH    (WIDTH),
        .DEPTH    (DEPTH)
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
    // B-2. 샘플 이벤트가 있는 모듈 covergroup
    //   - @(posedge clk) 가 올 때마다 자동 샘플. iff (rst_n) 으로 리셋 중은 제외.
    //   - posedge 의 Active 영역에서 샘플 → DUT 플롭은 NBA 에서 바뀌므로 "에지 직전 값".
    //     TB 입력은 negedge 에서만 바꾸므로 경쟁 없음.
    //   - 나쁜 예 : TB 가 posedge 에서 blocking(=) 으로 입력을 바꾸면 샘플 값이
    //     프로세스 실행 순서에 따라 바뀐다 (race).
    //   - 1 비트 auto bin 2 개 (0, 1) x 2 coverpoint
    //==========================================================================
    covergroup cg_fifo_evt @(posedge clk);
        cp_afull : coverpoint afull iff (rst_n);
        cp_ovf   : coverpoint ovf   iff (rst_n);
    endgroup

    cg_fifo_evt cg_fifo_evt_i;

    //==========================================================================
    // B-3. 모니터 : posedge 에서 에지 직전 값으로 class covergroup 샘플
    //   cov_a : 모든 사이클,  cov_b : 리셋 해제 후 처음 7 샘플만
    //==========================================================================
    fifo_cov cov_a;
    fifo_cov cov_b;
    int      smp_cnt = 0;

    always @(posedge clk) begin
        if (rst_n === 1'b1) begin
            cov_a.sample_txn(wr_en, rd_en, full, empty, count);
            if (smp_cnt < 7) cov_b.sample_txn(wr_en, rd_en, full, empty, count);
            smp_cnt++;
        end
    end

    //==========================================================================
    // B-4. directed 시나리오 (drive 1 번 = 1 사이클, 샘플은 그 사이클의 posedge)
    //
    //   step op    상태(샘플 시)  count  | step op    상태    count
    //   1    idle  empty          0      | 8~13 wr    normal  1~6
    //   2    rd    empty          0      | 14   wr    normal  7 → full
    //   3    wr    empty          0      | 15   idle  full    8
    //   4    rd    normal         1      | 16   wr    full    8 (overflow)
    //   5    both  empty          0      | 17   both  full    8 (read 만)
    //   6    idle  normal         1      | 18   wr    normal  7
    //   7    both  normal         1      | 19   rd    full    8
    //
    //   → cp_op 4/4, cp_flag 3/3, cp_count 0~8 전부, cross 12 칸 전부, burst(8~14) 충족
    //     cov_a = 100.00
    //   → cov_b (step 1~7 만)
    //       cp_op 4/4 = 100, cp_flag {empty, normal} 2/3 = 66.67, cp_count {0,1} 2/9 = 22.22
    //       cross : empty×4 + normal×{rd,idle,both} = 7/12 = 58.33, burst 0/1 = 0
    //       평균 = (100 + 66.67 + 22.22 + 58.33 + 0) / 5 = 49.44
    //   → 타입 coverage (merge_instances=1, bin 합집합) = 100.00
    //==========================================================================
    task automatic drive(input logic wr, input logic rd);
        wr_en   = wr;
        rd_en   = rd;
        wr_data = WIDTH'($urandom);
        @(negedge clk);
    endtask

    //==========================================================================
    // 결과 비교 (실수 비교는 오차 허용)
    //==========================================================================
    int err_cnt = 0;
    int chk_cnt = 0;

    function automatic void chk(input string name, input real got, input real exp);
        real diff;
        diff = got - exp;
        if (diff < 0.0) diff = -diff;
        chk_cnt++;
        if (diff > 0.05) begin
            err_cnt++;
            $display("  %6.2f  (기대 %6.2f)  %s  <-- 다름", got, exp, name);
        end else begin
            $display("  %6.2f  %s", got, name);
        end
    endfunction

    //==========================================================================
    // 메인
    //==========================================================================
    initial begin
        // 인스턴스 생성 (new 를 빼먹으면 coverage 0)
        cg_demo_i     = new();
        cg_fifo_evt_i = new();
        cov_a         = new("cov_a");
        cov_b         = new("cov_b");

        //----------------------------------------------------------------------
        // A. sample() 직접 호출
        //----------------------------------------------------------------------
        for (int i = 0; i < 7; i++) begin
            val = s_val[i];
            op  = s_op[i];
            cg_demo_i.sample();
        end

        $display("[ex5_1] A. 모듈 covergroup (sample() 직접 호출)");
        chk("cp_val",               cg_demo_i.cp_val.get_coverage(),     57.14);
        chk("cp_op (auto bins)",    cg_demo_i.cp_op.get_coverage(),      75.00);
        chk("cp_wild (at_least=4)", cg_demo_i.cp_wild.get_coverage(),    50.00);
        chk("cp_trans",             cg_demo_i.cp_trans.get_coverage(),   80.00);
        chk("cx_size_op",           cg_demo_i.cx_size_op.get_coverage(), 83.33);
        chk("cg_demo inst",         cg_demo_i.get_inst_coverage(),       69.10);
        chk("cg_demo type",         cg_demo_i.get_coverage(),            69.10);
        // 인스턴스가 하나뿐이므로 inst == type.
        // cg_demo::get_coverage() 처럼 타입 이름으로 불러도 같은 값 (static 메서드)

        //----------------------------------------------------------------------
        // B. FIFO directed
        //----------------------------------------------------------------------
        rst_n   = 1'b0;
        wr_en   = 1'b0;
        rd_en   = 1'b0;
        wr_data = '0;
        repeat (3) @(posedge clk);
        @(negedge clk) rst_n = 1'b1;

        drive(0, 0);                        //  1 idle  @empty
        drive(0, 1);                        //  2 rd    @empty (underflow)
        drive(1, 0);                        //  3 wr    @empty
        drive(0, 1);                        //  4 rd    @normal
        drive(1, 1);                        //  5 both  @empty (write 만)
        drive(0, 0);                        //  6 idle  @normal
        drive(1, 1);                        //  7 both  @normal
        repeat (6) drive(1, 0);             //  8~13 wr @normal
        drive(1, 0);                        // 14 wr    @normal → full
        drive(0, 0);                        // 15 idle  @full
        drive(1, 0);                        // 16 wr    @full (overflow)
        drive(1, 1);                        // 17 both  @full (read 만)
        drive(1, 0);                        // 18 wr    @normal → full
        drive(0, 1);                        // 19 rd    @full
        drive(0, 0);                        // 20 idle (oOVERFLOW 등 마무리)

        $display("[ex5_1] B. FIFO class covergroup / 이벤트 covergroup");
        chk("cov_a inst",               cov_a.cg.get_inst_coverage(), 100.00);
        chk("cov_b inst",               cov_b.cg.get_inst_coverage(),  49.44);
        chk("fifo_cov::cg type (merge)", cov_a.cg.get_coverage(),     100.00);
        //   merge_instances 가 무시되는 툴이면 평균 (100 + 49.44) / 2 = 74.72 가 나온다.
        chk("cg_fifo_evt",              cg_fifo_evt_i.get_coverage(), 100.00);
        // cov_b 세부 : 어디가 비었는지 보는 습관
        $display("    cov_b cp_count = %6.2f  cx_op_flag = %6.2f  cp_burst = %6.2f",
                 cov_b.cg.cp_count.get_inst_coverage(),
                 cov_b.cg.cx_op_flag.get_inst_coverage(),
                 cov_b.cg.cp_burst.get_inst_coverage());
        //   cov_b cp_count =  22.22  cx_op_flag =  58.33  cp_burst =   0.00

        //----------------------------------------------------------------------
        // 결과 요약
        //   툴마다 cross/전이 bin 계산이 미세하게 다를 수 있다. 차이가 나면
        //   리포트(xrun : imc, xsim : xcrg) 의 bin 별 hit 수를 보고 손계산과 맞춰 볼 것.
        //----------------------------------------------------------------------
        if (err_cnt == 0) $display("[ex5_1] PASS  checks=%0d", chk_cnt);    // [ex5_1] PASS  checks=11
        else              $display("[ex5_1] FAIL  errors=%0d checks=%0d", err_cnt, chk_cnt);
        $finish;
    end

    initial begin
        #10us;
        $display("[ex5_1] TIMEOUT");
        $finish;
    end

endmodule


//------------------------------------------------------------------------------
// 6. 정리 / 자주 하는 실수
//
//   | 실수                                     | 증상                       | 대책                         |
//   |------------------------------------------|----------------------------|------------------------------|
//   | covergroup new 누락                      | 항상 0%                    | 생성 위치를 한 곳으로 정리    |
//   | 32 비트 값에 auto bin                     | bin 64 개로 뭉개져 의미 없음 | 범위 bin 을 직접 정의         |
//   | 리셋 중에도 샘플                          | 리셋 값이 bin 을 채워 버림  | iff (rst_n) 또는 모니터에서 거름 |
//   | 불가능한 bin 을 bins 로 둠                | 영원히 100% 안 됨           | ignore_bins / illegal_bins   |
//   | 큰 cross (예 : 16 x 16 x 8)               | 2048 칸, 대부분 무의미       | 필요한 조합만 남기고 ignore   |
//   | posedge 에서 TB 가 입력을 = 로 변경        | 샘플 값이 실행 순서에 의존   | negedge / clocking block     |
//
//   (도구 메모 — 미검증)
//   - Xcelium : covergroup 전체 지원. 리포트는 imc (-coverage u 등으로 DB 생성).
//   - xsim    : covergroup/coverpoint/cross 를 지원하는 것으로 알려져 있으나,
//               type_option.merge_instances, coverpoint 단위 get_inst_coverage,
//               전이 bin 의 [*N] 반복 등은 버전에 따라 미지원/경고일 수 있다.
//               에러가 나면 해당 줄만 주석 처리하고 나머지로 공부할 것.
//------------------------------------------------------------------------------
