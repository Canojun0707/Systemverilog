//==============================================================================
// 파일 : 3_6_clocking_program.sv
// 주제 : [Lv.3 / 3-6] clocking block 과 program, 경쟁 조건(race) 피하기
// 실행 : xrun -sv 3_6_clocking_program.sv -top ex3_6
//        (xsim) xvlog -sv 3_6_clocking_program.sv ; xelab ex3_6 -s ex3_6 ; xsim ex3_6 -R
//------------------------------------------------------------------------------
// 핵심 요약
//   - race : 같은 시간(같은 posedge)에 TB 와 DUT 가 같은 신호를 읽고/쓰면
//            "누가 먼저 실행되느냐" 에 따라 결과가 달라진다. 순서는 표준이 정하지 않는다.
//   - clocking block 은 "언제 샘플하고 언제 구동하는지" 를 한 곳에 선언한다.
//       input  #1step : 에지 "직전" 값(이전 time step 끝 값)을 샘플 → DUT 가 본 값과 같다
//       output #2     : 에지 2ns 뒤에 구동 → DUT 는 다음 에지에서 본다
//   - 사용법 : @(cb) 로 기다리고, cb.sig <= v 로 구동(반드시 <=), cb.sig 로 읽는다.
//   - ##N : default clocking 의 N 사이클 대기. default clocking 이 있는 scope 에서만 쓴다.
//   - modport 에 clocking 을 넣으면 TB 는 "cb 로만" 버스에 접근하게 된다.
//   - program 은 TB 코드를 Reactive region 에서 돌려 race 를 피하려던 장치.
//     clocking block 만으로 충분해서 요즘(UVM 포함)은 module + clocking 이 표준이다.
//==============================================================================
`timescale 1ns/1ps


//------------------------------------------------------------------------------
// 1. race 가 생기는 이유 — 한 time step 안의 스케줄링 region (자세한 건 3-5)
//
//      region          | 여기서 일어나는 일
//      ----------------|-----------------------------------------------------
//      Preponed        | 값이 바뀌기 "전" 스냅샷 → clocking input #1step 이 여기 값
//      Active          | always/initial 실행, blocking(=) 대입, assign 갱신
//      Inactive        | #0 으로 미룬 것
//      NBA             | <= 의 실제 갱신 (DUT 플롭 출력이 여기서 바뀜)
//      Observed        | concurrent assertion 평가
//      Reactive        | program 코드 실행
//      Re-NBA          | program 안의 <= 갱신, clocking output #0 구동
//      Postponed       | $strobe, $monitor (모든 갱신이 끝난 값)
//
//    posedge 한 순간에 Active region 에는 아래 둘이 "동시에" 들어온다.
//      (a) DUT : always_ff @(posedge clk) q <= d;
//      (b) TB  : @(posedge clk) d = 8'h55;          ← blocking
//    (a) 가 먼저면 q 는 옛 d, (b) 가 먼저면 q 는 55. 표준은 순서를 정하지 않는다.
//    → 시뮬레이터/버전/코드 위치만 바꿔도 결과가 바뀐다 = race.
//
//    race 를 피하는 방법 (아래 6 절 표에서 비교)
//      ① negedge 에 구동 (Lv.1~2 방식)       ② posedge 에 <= 로 구동
//      ③ clocking block (이 파일 주제)        ④ program block
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 2. race 데모용 레지스터 (8비트 D 플롭)
//------------------------------------------------------------------------------
module race_reg #(
    parameter int WIDTH = 8
) (
    input  logic             iCLK,
    input  logic             iRST_N,
    input  logic [WIDTH-1:0] iD,
    output logic [WIDTH-1:0] oQ
);
    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) oQ <= '0;
        else         oQ <= iD;
    end
endmodule


//------------------------------------------------------------------------------
// 3. DUT : lv2_rtl/2_10_sync_fifo.sv 에서 복사 (설명 주석은 원본 참고)
//    - 읽기는 레지스터 출력 : iRD_EN 다음 사이클에 oRD_DATA/oRD_VALID
//    - full 에서 write, empty 에서 read 는 무시 + oOVERFLOW/oUNDERFLOW 1 사이클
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
// 4. clocking block 이 들어간 interface
//
//   clocking 이름 @(클럭 이벤트);
//       default input #입력skew output #출력skew;
//       output 신호들;      ← TB 가 구동 (cb.x <= v)
//       input  신호들;      ← TB 가 샘플 (v = cb.x)
//       inout  신호들;      ← 둘 다 (양방향 버스, 드물다)
//   endclocking
//
//   skew 를 생략하면 기본값은 input #1step, output #0.
//
//   타이밍 (클럭 주기 10ns, posedge 가 t=35, 45, 55 ...)
//
//      time        :  33   34.999  35(에지)   37            45(에지)
//      ------------|------------------------------------------------------
//      input 샘플  :        ●← #1step : 35 직전 값을 잡는다 (= DUT 플롭이 35 에서 본 값)
//      TB 코드     :               @(cb) 복귀
//                  :               cb.wr_en <= 1
//      wr_en 핀    :   0      0       0        ──▶ 1 (37 에서 바뀜, output #2)
//      DUT 샘플    :                  wr_en=0                    wr_en=1 → write
//
//   - input #1step : "1 정밀도 단위 전" = 사실상 Preponed region 값.
//                    DUT 의 NBA 갱신과 절대 겹치지 않는다 → 샘플 race 없음.
//                    input #2 로 주면 에지 2ns 전 값 (셋업 시간 모델링, 게이트 시뮬용).
//   - output #2    : 에지 2ns 뒤에 핀이 바뀐다. 파형에서 "에지 뒤에 입력이 바뀜" 이 눈에 보인다.
//                    output #0 이면 같은 에지의 Re-NBA region 에서 바뀐다.
//                    DUT 플롭은 이미 Active/NBA 에서 옛 값을 잡았으므로 역시 race 없음.
//
//   default clocking : 이 scope 에서 ##N 이 어느 clocking 을 기준으로 하는지 정한다.
//     interface 안에 두면 interface 의 task 에서 ##1 을 쓸 수 있다.
//     모듈에서는 repeat (N) @(u_if.cb); 로 같은 효과를 낸다.
//------------------------------------------------------------------------------
interface fifo_if #(
    parameter int WIDTH = 8,
    parameter int DEPTH = 8
) (
    input logic iCLK,
    input logic iRST_N
);
    localparam int CW = $clog2(DEPTH) + 1;

    // TB → DUT : clocking output 으로만 구동한다 (선언 초기값으로 시간 0 의 x 를 막음)
    logic             wr_en   = 1'b0;
    logic [WIDTH-1:0] wr_data = '0;
    logic             rd_en   = 1'b0;

    // DUT → TB : DUT 출력 포트가 구동
    logic [WIDTH-1:0] rd_data;
    logic             rd_valid;
    logic             full;
    logic             empty;
    logic             afull;
    logic [CW-1:0]    count;
    logic             ovf;
    logic             udf;

    // program 데모(7 절)와 module 이 주고받는 플래그
    logic             prog_start = 1'b0;
    logic             prog_done  = 1'b0;
    int               prog_err   = 0;

    //--------------------------------------------------------------------------
    // 4-1. 드라이버용 clocking (default) : TB 가 DUT 입력을 구동, DUT 출력을 샘플
    //--------------------------------------------------------------------------
    default clocking cb @(posedge iCLK);
        default input #1step output #2;
        output wr_en, wr_data, rd_en;
        input  rd_data, rd_valid, full, empty, afull, count, ovf, udf;
    endclocking

    //--------------------------------------------------------------------------
    // 4-2. 모니터용 clocking : 전부 input. 같은 신호가 여러 clocking 에 들어가도 된다.
    //      DUT 입력(wr_en 등)도 샘플하므로 "이번 에지에 DUT 가 본 명령" 을 알 수 있다.
    //      (cb 의 output 인 wr_en 은 cb.wr_en 으로 "읽을 수 없다" → 모니터 cb 가 따로 필요)
    //--------------------------------------------------------------------------
    clocking mon_cb @(posedge iCLK);
        default input #1step;
        input iRST_N, wr_en, wr_data, rd_en;
        input rd_data, rd_valid, full, empty, afull, count, ovf, udf;
    endclocking

    //--------------------------------------------------------------------------
    // 4-3. modport 에 clocking 넣기
    //   tb  : 신호를 직접 보지 않고 cb 를 통해서만 접근 → 실수로 "= " 구동하는 것을 막는다
    //   mon : 관찰 전용
    //   dut : 포트를 interface 로 받는 RTL 이라면 이 modport 를 쓴다
    //         (이 파일의 sync_fifo 는 평범한 포트라 신호를 하나씩 연결했다)
    //--------------------------------------------------------------------------
    modport tb  (clocking cb,
                 input  iRST_N, prog_start,
                 output prog_done, prog_err,
                 import drive_cycle);

    modport mon (clocking mon_cb);

    modport dut (input  iCLK, iRST_N, wr_en, wr_data, rd_en,
                 output rd_data, rd_valid, full, empty, afull, count, ovf, udf);

    //--------------------------------------------------------------------------
    // 4-4. 한 사이클 구동 task
    //   전제 : cb 에지에 정렬된 상태(@(cb) 나 ##1 에서 막 돌아온 시점)에서 호출.
    //   동작 : 에지 E 에서 호출 → E+2ns 에 핀 변경 → ##1 로 E+1 까지 대기
    //          → DUT 는 E+1 에서 이 값을 본다 → 호출 1 번 = 정확히 1 사이클
    //
    //   나쁜 예 1 : cb.wr_en = wr;      → 컴파일 에러. clockvar 는 <= (synchronous drive) 만 허용.
    //   나쁜 예 2 : 에지가 아닌 시점(예 : #3 뒤)에 호출
    //               → 구동은 "다음 에지 + 2ns" 로 미뤄지는데 ##1 은 그 다음 에지에서 돌아온다.
    //               → DUT 가 한 사이클 늦게 보거나 값을 못 본다 (off-by-one). 먼저 @(cb) 로 정렬.
    //   나쁜 예 3 : 같은 time step 에 같은 clockvar 를 두 번 구동 (예 : 끝에서 0, 다음 호출에서 1)
    //               → 표준판마다 처리(마지막 값 / 충돌 x)가 달랐다. 한 에지에 한 번만 구동한다.
    //--------------------------------------------------------------------------
    task automatic drive_cycle(input logic wr, input logic rd, input logic [WIDTH-1:0] data);
        cb.wr_en   <= wr;
        cb.rd_en   <= rd;
        cb.wr_data <= data;
        ##1;                    // default clocking(cb) 1 사이클 = @(cb) 와 같다
    endtask

endinterface


//------------------------------------------------------------------------------
// 5. program block
//
//   program 안의 initial 은 Reactive region 에서 실행된다.
//     → DUT(Active/NBA) 가 이번 에지 처리를 모두 끝낸 "뒤" 에 TB 가 돈다.
//     → 원래 목적 : clocking block 없이도 TB/DUT race 를 없애는 것.
//
//   제약 (module 과 다른 점)
//     - always, module/interface 인스턴스, 다른 program 을 둘 수 없다
//       (initial, final, task/function, clocking, assign, assertion 등은 가능)
//     - 모든 program 의 initial 이 끝나면 시뮬레이션이 "자동으로 $finish" 된다.
//       → 이 파일에서는 module 이 요약을 찍어야 하므로 program 은 끝에서 forever 대기.
//     - 모듈 쪽에서 program 내부 task/변수를 계층 참조하는 것은 제한/툴 의존
//       → 통신은 포트(여기서는 interface 의 prog_* 플래그)로 한다.
//
//   왜 요즘 덜 쓰나
//     - clocking block 이 이미 샘플(#1step)·구동(skew) 시점을 고정해 준다 → program 이 할 일이 없다.
//     - UVM 은 class 기반이라 module 의 initial 에서 run_test() 를 부른다. class 코드는
//       "어디서 불렀느냐" 에 따라 region 이 달라져 program 의 보장이 깨지기 쉽다.
//     - 자동 $finish, always 금지, 계층 참조 제한 때문에 오히려 디버그가 불편하다.
//     → 결론 : 읽을 줄은 알되, 새 코드는 module + interface + clocking block.
//------------------------------------------------------------------------------
program automatic fifo_prog #(
    parameter int WIDTH = 8
) (
    fifo_if.tb bus
);
    logic [WIDTH-1:0] exp_d;
    int               err;

    initial begin
        err = 0;
        wait (bus.prog_start === 1'b1);     // module 이 넘겨줄 때까지 대기
        @(bus.cb);                          // 다음 에지에 정렬

        // C0, C1, C2 push (에지마다 한 번 구동)
        for (int i = 0; i < 3; i++) begin
            bus.cb.wr_en   <= 1'b1;
            bus.cb.wr_data <= WIDTH'(8'hC0 + i);
            @(bus.cb);
        end

        // pop 3 번 : read 를 받은 에지의 "다음" 에지에서 cb 로 rd_valid/rd_data 가 보인다
        //   에지    : P0      P1          P2           P3           P4
        //   rd_en   : 1 구동  DUT read C0 DUT read C1  DUT read C2  (rd_en=0)
        //   cb 샘플 :                     C0 확인      C1 확인      C2 확인
        bus.cb.wr_en <= 1'b0;
        bus.cb.rd_en <= 1'b1;
        @(bus.cb);
        for (int i = 0; i < 3; i++) begin
            if (i == 2) bus.cb.rd_en <= 1'b0;
            @(bus.cb);
            exp_d = WIDTH'(8'hC0 + i);
            if (bus.cb.rd_valid !== 1'b1 || bus.cb.rd_data !== exp_d) begin
                err++;
                $display("%t [prog] ERROR rd_valid=%b rd_data=%h exp=%h",
                         $time, bus.cb.rd_valid, bus.cb.rd_data, exp_d);
            end else begin
                $display("%t [prog] pop %h OK", $time, bus.cb.rd_data);
            end
        end
        //   3505.0 ns [prog] pop c0 OK
        //   3515.0 ns [prog] pop c1 OK
        //   3525.0 ns [prog] pop c2 OK

        bus.prog_err  = err;
        bus.prog_done = 1'b1;
        forever @(bus.cb);                  // 여기서 끝나면 자동 $finish → module 요약이 안 찍힌다
    end
endprogram


//------------------------------------------------------------------------------
// 6. race 회피 방법 비교
//
//   | 방법              | 구동 시점          | 샘플 시점             | 장점                     | 단점                              |
//   |-------------------|--------------------|-----------------------|--------------------------|-----------------------------------|
//   | ① negedge 구동    | negedge, =         | negedge 또는 posedge  | 가장 단순, 툴 무관       | 반 주기 셋업만 줌, DDR/양 에지 X |
//   | ② posedge + <=    | posedge, <=        | posedge (에지 직전값) | RTL 과 같은 규칙         | 규칙을 사람이 지켜야 함           |
//   | ③ clocking block  | cb.x <= (skew)     | cb.x (#1step)         | 시점을 선언으로 고정     | 문법 학습, ##/정렬 규칙          |
//   | ④ program         | Reactive region    | Reactive region       | TB 전체가 DUT 뒤에 실행  | 제약 많음, UVM 과 궁합 나쁨       |
//
//   추천 : ③ clocking block. UVM 드라이버/모니터도 virtual interface 의 cb 를 쓴다 (Lv.4~5).
//          작은 단위 TB 는 ① 도 충분하다 (Lv.1~2 의 방식).
//
//   주의 : @(posedge clk) 와 @(cb) 를 섞지 않는다.
//          @(posedge clk) 로 깨어난 직후 cb.x 를 읽으면 cb 가 이번 에지 샘플을 끝냈는지가
//          실행 순서에 달려 있다 → 또 다른 race. cb 를 쓰기로 했으면 기다리는 것도 @(cb).
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 7. TB
//   A. race 데모   : blocking vs nonblocking 으로 posedge 에 구동 (결과 비교)
//   B. 샘플 관찰   : cb.count (에지 직전값) vs count (현재값)
//   C. 시나리오    : drive_cycle 로 2-10 과 같은 fill/full/drain/empty/랜덤
//   D. program     : 같은 버스를 program 에서 구동 (push 3 / pop 3)
//   체커 : mon_cb 로 매 에지 "DUT 가 본 입력" 과 "에지 직전 출력" 을 참조 모델과 비교
//------------------------------------------------------------------------------
module ex3_6;

    //==========================================================================
    // 파라미터·신호 선언
    //==========================================================================
    localparam int WIDTH = 8;
    localparam int DEPTH = 8;
    localparam int AF    = DEPTH - 2;
    localparam int CW    = $clog2(DEPTH) + 1;

    logic             clk = 1'b0;
    logic             rst_n;

    // race 데모
    logic [WIDTH-1:0] d_bad  = '0;
    logic [WIDTH-1:0] d_good = '0;
    logic [WIDTH-1:0] q_bad;
    logic [WIDTH-1:0] q_good;

    // 참조 모델
    logic [WIDTH-1:0] model_q [$];
    logic [WIDTH-1:0] exp_rd_data  = '0;
    bit               exp_rd_valid = 1'b0;
    bit               exp_ovf      = 1'b0;
    bit               exp_udf      = 1'b0;
    bit               m_wr_ok, m_rd_ok;

    int               err_cnt = 0;
    int               chk_cnt = 0;

    //==========================================================================
    // interface / DUT / program 인스턴스
    //==========================================================================
    fifo_if #(.WIDTH(WIDTH), .DEPTH(DEPTH)) u_if (
    /*  input   */  .iCLK   (clk  ),
    /*  input   */  .iRST_N (rst_n)
    );

    sync_fifo #(
        .WIDTH    (WIDTH),
        .DEPTH    (DEPTH),
        .AF_LEVEL (AF   )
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

    fifo_prog #(.WIDTH(WIDTH)) u_prog (
    /*  intf    */  .bus (u_if)
    );

    race_reg #(.WIDTH(WIDTH)) u_reg_bad (
    /*  input   */  .iCLK   (clk   ),
    /*  input   */  .iRST_N (rst_n ),
    /*  input   */  .iD     (d_bad ),
    /*  output  */  .oQ     (q_bad )
    );

    race_reg #(.WIDTH(WIDTH)) u_reg_good (
    /*  input   */  .iCLK   (clk   ),
    /*  input   */  .iRST_N (rst_n ),
    /*  input   */  .iD     (d_good),
    /*  output  */  .oQ     (q_good)
    );

    //==========================================================================
    // 클럭 : posedge 5, 15, 25, 35 ...
    //==========================================================================
    always #5 clk = ~clk;

    //==========================================================================
    // 체커 + 참조 모델 : mon_cb 기준
    //   mon_cb 의 값은 전부 "이번 에지 직전" 값
    //     - DUT 출력 : 지난 에지까지 반영된 상태 → 모델의 현재 상태와 같아야 한다
    //     - DUT 입력 : 이번 에지에 DUT 가 받는 명령 → 비교 후 모델에 반영
    //   (2-10 의 posedge 체커와 같은 일을 clocking 으로 명시한 것)
    //==========================================================================
    always @(u_if.mon_cb) begin
        if (u_if.mon_cb.iRST_N === 1'b1) begin
            chk_cnt++;
            if (u_if.mon_cb.full     !== (model_q.size() == DEPTH) ||
                u_if.mon_cb.empty    !== (model_q.size() == 0)     ||
                u_if.mon_cb.count    !== CW'(model_q.size())       ||
                u_if.mon_cb.afull    !== (model_q.size() >= AF)    ||
                u_if.mon_cb.rd_valid !== exp_rd_valid              ||
                u_if.mon_cb.ovf      !== exp_ovf                   ||
                u_if.mon_cb.udf      !== exp_udf                   ||
                (exp_rd_valid && u_if.mon_cb.rd_data !== exp_rd_data)) begin
                err_cnt++;
                $display("%t ERROR full=%b empty=%b cnt=%0d rv=%b rd=%h ovf=%b udf=%b | model size=%0d rv=%b rd=%h",
                         $time, u_if.mon_cb.full, u_if.mon_cb.empty, u_if.mon_cb.count,
                         u_if.mon_cb.rd_valid, u_if.mon_cb.rd_data, u_if.mon_cb.ovf, u_if.mon_cb.udf,
                         model_q.size(), exp_rd_valid, exp_rd_data);
            end

            m_wr_ok      = u_if.mon_cb.wr_en && (model_q.size() != DEPTH);
            m_rd_ok      = u_if.mon_cb.rd_en && (model_q.size() != 0);
            exp_ovf      = u_if.mon_cb.wr_en && !m_wr_ok;
            exp_udf      = u_if.mon_cb.rd_en && !m_rd_ok;
            exp_rd_valid = m_rd_ok;
            if (m_rd_ok) exp_rd_data = model_q.pop_front();
            if (m_wr_ok) model_q.push_back(u_if.mon_cb.wr_data);
        end
    end

    //==========================================================================
    // 공용 task
    //==========================================================================
    task automatic check(input string tag, input logic [31:0] got, input logic [31:0] exp);
        chk_cnt++;
        if (got !== exp) begin
            err_cnt++;
            $display("%t ERROR %s got=%0h exp=%0h", $time, tag, got, exp);
        end
    endtask

    // cb 로 읽은 값 = 마지막 에지 "직전" 값 → 방금 돌린 drive_cycle 의 마지막 사이클 결과는 아직 안 보인다
    task automatic show(input string tag);
        $display("%s : full=%b empty=%b count=%0d af=%b ovf=%b udf=%b rd_valid=%b rd_data=%h",
                 tag, u_if.cb.full, u_if.cb.empty, u_if.cb.count, u_if.cb.afull,
                 u_if.cb.ovf, u_if.cb.udf, u_if.cb.rd_valid, u_if.cb.rd_data);
    endtask

    //==========================================================================
    // A. race 데모 : 리셋 해제 뒤 첫 posedge(35ns) 에 두 방식으로 55 를 넣는다
    //   d_bad  = 55  : Active region 에서 즉시 바뀜 → u_reg_bad 의 always_ff 와 순서 경쟁
    //   d_good <= 55 : NBA 에서 바뀜 → u_reg_good 은 반드시 옛 값(00)을 잡는다
    //==========================================================================
    initial begin
        wait (rst_n === 1'b1);              // 30ns
        @(posedge clk);                     // 35ns
        d_bad  =  8'h55;                    // 나쁜 예 : posedge 에 blocking 구동
        d_good <= 8'h55;                    // 좋은 예 : posedge 에 nonblocking 구동
        @(negedge clk);                     // 40ns
        $display("[race] 35ns 에지 직후 : q_good=%h (항상 00)  q_bad=%h (00 또는 55, 툴/순서 의존)",
                 q_good, q_bad);
        @(negedge clk);                     // 50ns : 두 번째 에지 뒤엔 둘 다 55
        $display("[race] 45ns 에지 직후 : q_good=%h  q_bad=%h", q_good, q_bad);
                                            // [race] 45ns 에지 직후 : q_good=55  q_bad=55
    end

    //==========================================================================
    // 자극 (main)
    //==========================================================================
    initial begin
        $timeformat(-9, 1, " ns", 10);

        if ((1 << $clog2(DEPTH)) != DEPTH) begin
            $display("[ex3_6] DEPTH=%0d 는 2 의 거듭제곱이 아님", DEPTH);
            $finish;
        end

        //----------------------------------------------------------------------
        // 리셋 : rst_n 은 interface 밖 신호라 1~2 장 방식대로 negedge 에서 해제
        //----------------------------------------------------------------------
        rst_n = 1'b0;
        repeat (3) @(posedge clk);
        @(negedge clk) rst_n = 1'b1;        // 30ns
        @(u_if.cb);                         // 35ns : 여기서부터 cb 에지에 정렬된 상태 (E0)

        //----------------------------------------------------------------------
        // B. 샘플/구동 시점 관찰
        //
        //   time  | TB 동작                     | wr_en 핀 | count | cb.count
        //   ------|-----------------------------|----------|-------|---------
        //   35 E0 | cb.wr_en <= 1, data=11      | 0        | 0     | 0
        //   37    | (output #2 → 핀 변경)       | 1        | 0     | 0
        //   45 E1 | @(cb) 복귀, cb.wr_en <= 0   | 1        | 0→1   | 0 (45 직전값)
        //   46    | #1 뒤 관찰                  | 1        | 1     | 0
        //   47    | (핀 변경)                   | 0        | 1     | 0
        //   48    | #2 뒤 관찰                  | 0        | 1     | 0
        //   55 E2 | @(cb) 복귀                  | 0        | 1     | 1
        //----------------------------------------------------------------------
        u_if.cb.wr_en   <= 1'b1;
        u_if.cb.wr_data <= 8'h11;
        @(u_if.cb);                         // 45ns : DUT 가 11 을 write
        u_if.cb.wr_en   <= 1'b0;
        #1;                                 // 46ns
        $display("%t count=%0d cb.count=%0d wr_en=%b", $time, u_if.count, u_if.cb.count, u_if.wr_en);
                                            //   46.0 ns count=1 cb.count=0 wr_en=1
        check("B raw count 46ns", u_if.count,    1);
        check("B cb.count 46ns",  u_if.cb.count, 0);
        #2;                                 // 48ns
        $display("%t wr_en=%b (47ns 에 내려감)", $time, u_if.wr_en);
                                            //   48.0 ns wr_en=0 (47ns 에 내려감)
        @(u_if.cb);                         // 55ns : #1/#2 로 어긋난 정렬을 다시 맞춘다 (E2)
        $display("%t cb.count=%0d", $time, u_if.cb.count);
                                            //   55.0 ns cb.count=1
        check("B cb.count 55ns",  u_if.cb.count, 1);

        //----------------------------------------------------------------------
        // C. 시나리오 (2-10 과 같은 순서). drive_cycle 1 번 = 1 사이클
        //   show() 는 cb 값 = "마지막 사이클 직전 상태" 라서 2-10 의 출력과 한 사이클 차이가 난다.
        //----------------------------------------------------------------------
        u_if.drive_cycle(1'b0, 1'b1, '0);                                       // 11 꺼내기

        for (int i = 0; i < DEPTH + 2; i++) u_if.drive_cycle(1'b1, 1'b0, WIDTH'(8'hA0 + i));
        show("A fill ");    // full=1 empty=0 count=8 af=1 ovf=1 udf=0 rd_valid=0 rd_data=11

        for (int i = 0; i < 3; i++) u_if.drive_cycle(1'b1, 1'b1, WIDTH'(8'hB0 + i));
        show("B full ");    // full=0 empty=0 count=7 af=1 ovf=0 udf=0 rd_valid=1 rd_data=a1
                            //   (2-10 은 a2 : 마지막 사이클의 read 결과는 다음 에지에야 cb 에 보인다)

        for (int i = 0; i < DEPTH + 2; i++) u_if.drive_cycle(1'b0, 1'b1, '0);
        show("C drain");    // full=0 empty=1 count=0 af=0 ovf=0 udf=1 rd_valid=0 rd_data=b2

        for (int i = 0; i < 3; i++) u_if.drive_cycle(1'b1, 1'b1, WIDTH'(8'hD0 + i));
        show("D empty");    // full=0 empty=0 count=1 af=0 ovf=0 udf=0 rd_valid=1 rd_data=d0

        repeat (100) u_if.drive_cycle(($urandom_range(99, 0) < 70), ($urandom_range(99, 0) < 30), WIDTH'($urandom));
        repeat (100) u_if.drive_cycle(($urandom_range(99, 0) < 30), ($urandom_range(99, 0) < 70), WIDTH'($urandom));
        repeat (100) u_if.drive_cycle(($urandom_range(99, 0) < 50), ($urandom_range(99, 0) < 50), WIDTH'($urandom));

        for (int i = 0; i < DEPTH + 2; i++) u_if.drive_cycle(1'b0, 1'b1, '0);
        u_if.drive_cycle(1'b0, 1'b0, '0);
        u_if.drive_cycle(1'b0, 1'b0, '0);
        show("F end  ");    // full=0 empty=1 count=0 af=0 ovf=0 udf=0 rd_valid=0 rd_data=(랜덤, seed 의존)

        //----------------------------------------------------------------------
        // D. program 에 버스를 넘긴다 (3445ns 에지) → program 이 3525ns 에 끝냄
        //    module 은 그동안 구동하지 않는다 (한 clockvar 를 두 프로세스가 동시에 구동하지 않게)
        //----------------------------------------------------------------------
        u_if.prog_start = 1'b1;
        wait (u_if.prog_done === 1'b1);
        @(u_if.cb);                         // 3535ns : 다시 에지에 정렬
        #1;                                 // 이번 에지의 체커 실행이 끝난 뒤 집계

        //----------------------------------------------------------------------
        // 결과
        //   에지 체크 : 35ns ~ 3535ns 의 posedge 351 번
        //   + B 관찰 3 번 + 최종 상태 1 번 = 355
        //----------------------------------------------------------------------
        chk_cnt++;
        if (model_q.size() != 0 || u_if.empty !== 1'b1) begin
            err_cnt++;
            $display("[ex3_6] ERROR 최종 상태 model size=%0d empty=%b", model_q.size(), u_if.empty);
        end

        if (err_cnt == 0 && u_if.prog_err == 0)
            $display("[ex3_6] PASS  checks=%0d prog_err=%0d", chk_cnt, u_if.prog_err);
                                            // [ex3_6] PASS  checks=355 prog_err=0
        else
            $display("[ex3_6] FAIL  errors=%0d checks=%0d prog_err=%0d", err_cnt, chk_cnt, u_if.prog_err);
        $finish;
    end

    initial begin
        $dumpfile("ex3_6.vcd");
        $dumpvars(0, ex3_6);
    end

    initial begin
        #100us;
        $display("[ex3_6] TIMEOUT");
        $finish;
    end

endmodule
