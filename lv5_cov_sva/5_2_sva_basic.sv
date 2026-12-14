//==============================================================================
// 파일 : 5_2_sva_basic.sv
// 주제 : [Lv.5 / 5-2] SVA 1 : immediate assertion 과 기본 concurrent assertion
// 실행 : xrun -sv 5_2_sva_basic.sv -top ex5_2
//        xvlog -sv 5_2_sva_basic.sv ; xelab ex5_2 -s ex5_2 ; xsim ex5_2 -R
//------------------------------------------------------------------------------
// 핵심 요약
//   - immediate assertion : 절차 코드 안의 if 같은 검사. 그 순간 한 번 평가.
//       assert (조건) else $error(...);   assume / cover 도 같은 모양.
//   - deferred immediate : assert #0 / assert final. 같은 시간 안의 glitch 를 걸러 낸다.
//   - concurrent assertion : 클럭마다 "시간에 걸친 규칙" 을 검사.
//       assert property (@(posedge clk) disable iff (!rst_n) 전제 |-> 결과);
//   - |-> : 전제가 참인 "그 사이클" 부터 결과 검사,  |=> : "다음 사이클" 부터 (= |-> ##1)
//   - 값은 에지 직전(Preponed) 으로 샘플된다 → TB/DUT 와 race 가 없다.
//   - $rose/$fell/$stable/$changed/$past, $onehot/$onehot0/$isunknown 이 기본 도구.
//       $changed(x) = !$stable(x) : "직전 샘플과 달라졌다" (SV-2009 추가, 5-4 절).
//   - bind : DUT 소스를 안 건드리고 checker 모듈을 DUT 안에 꽂는다.
//   - 데모 : req_ack_dut 에 일부러 넣은 버그 → 135 ns, 145 ns 에 assertion 2 개 실패.
//==============================================================================
`timescale 1ns/1ps


//------------------------------------------------------------------------------
// 1. assertion 종류
//
//   | 종류                | 문법 예                         | 보고(action) 시점      | 주 용도                 |
//   |---------------------|---------------------------------|-----------------------|-------------------------|
//   | immediate           | assert (a == b) else ...;       | 실행되는 그 순간       | TB 체크, 함수 인자 검사  |
//   | deferred (#0)       | assert #0 (a == b) else f();    | 그 시간의 Observed    | always_comb 안 조합 검사 |
//   | deferred (final)    | assert final (a == b) else f(); | 그 시간의 Postponed   | 〃 (더 늦게, 최종값만)   |
//   | concurrent          | assert property (@(clk) ...);   | 클럭마다, 여러 사이클  | 프로토콜/타이밍 규칙     |
//
//   주의 : deferred 도 "조건식 평가" 는 문장이 실행되는 그 순간에 한다 (immediate 와 같음).
//          늦춰지는 것은 결과 "보고" 뿐이고, 그 전에 같은 프로세스가 다시 깨어나면(flush point)
//          대기 중인 보고는 버려진다 (LRM 16.4).
//
//   assert / assume / cover 의 차이
//     assert : "설계가 지켜야 할 것"     → 시뮬/formal 모두 검사
//     assume : "환경(입력)이 지켜야 할 것" → formal 에서는 입력 제약, 시뮬에서는 assert 처럼 검사
//     cover  : "일어나긴 했나"           → 실패 개념 없음, 맞은 횟수만 센다 (커버리지)
//
//   합성 : 대부분의 합성기는 assertion 을 무시하지만, 툴/버전에 따라 경고나 에러가 날 수
//          있다 (미검증). 그래서 RTL 안에 둘 때는 `ifndef SYNTHESIS / translate_off 로 감싸거나,
//          보통은 별도 checker 모듈에 두고 bind 로 붙인다 → 설계 파일이 깨끗하다.
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 2. concurrent assertion 타이밍 ( |-> 와 |=> , ##N )
//
//   샘플 시점(posedge) :   t0    t1    t2    t3
//   req (샘플 값)       :   1     0     0     0
//   ack (샘플 값)       :   0     0     1     0
//
//   req |-> ack          : t0 에서 ack 검사 → 0 → 실패
//   req |=> ack          : t1 에서 ack 검사 → 0 → 실패      ( |=> 는 |-> ##1 과 같다 )
//   req |-> ##2 ack      : t2 에서 ack 검사 → 1 → 통과
//   req |-> ##[1:3] ack  : t1~t3 중 한 번이라도 1 → 통과 (5-3 에서 자세히)
//
//   전제(antecedent)가 거짓인 사이클은 "vacuous pass" (공허한 통과). 실패로 세지 않는다.
//   → 그래서 cover 로 "전제가 실제로 일어났는지" 를 같이 확인하는 습관이 필요하다.
//
//   샘플 규칙 : 속성 안의 신호는 클럭 에지 "직전" 값 (Preponed 영역).
//     DUT 플롭은 NBA 에서 바뀌고, TB 는 negedge 에서 바꾸므로 race 가 생길 틈이 없다.
//
//   disable iff (!rst_n) : 리셋 중에는 검사를 하지 않고, 진행 중이던 검사도 취소.
//     나쁜 예 : disable iff 없이 쓰면 리셋 중 X/0 값 때문에 시작부터 실패가 쏟아진다.
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 3. DUT 1 : lv2_rtl/2_10_sync_fifo.sv 에서 복사 (설명 주석은 원본 참고)
//------------------------------------------------------------------------------
module sync_fifo #(
    parameter int WIDTH    = 8,
    parameter int DEPTH    = 8,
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
// 4. DUT 2 : req/ack 응답기 — ★ 일부러 버그를 넣은 설계
//
//   명세 : iREQ 1 사이클 펄스가 샘플되면 정확히 2 사이클 뒤에 oACK 1 사이클 펄스.
//   버그 : iDATA == BUG_DATA (8'hFF) 이면 단계가 하나 더 있어 3 사이클 뒤에 ack.
//
//     posedge    :  T     T+1    T+2    T+3
//     iREQ(샘플) :  1     0      0      0
//     정상 oACK  :  0     0      1      0       ← T+2 에서 샘플됨
//     버그 oACK  :  0     0      0      1       ← 한 사이클 늦음
//------------------------------------------------------------------------------
module req_ack_dut #(
    parameter int             DW       = 8,
    parameter logic [DW-1:0]  BUG_DATA = '1
) (
    input  logic          iCLK,
    input  logic          iRST_N,
    input  logic          iREQ,
    input  logic [DW-1:0] iDATA,
    output logic          oACK
);
    logic req_d1;       // 요청 1 단 지연
    logic bug_d1;       // 버그 경로 표시
    logic slow_q;       // 버그 경로의 추가 단

    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) begin
            req_d1 <= 1'b0;
            bug_d1 <= 1'b0;
            slow_q <= 1'b0;
            oACK   <= 1'b0;
        end else begin
            req_d1 <= iREQ;
            bug_d1 <= iREQ && (iDATA == BUG_DATA);
            slow_q <= req_d1 && bug_d1;
            oACK   <= (req_d1 && !bug_d1) || slow_q;
        end
    end
endmodule


//------------------------------------------------------------------------------
// 5. checker 1 : FIFO 용 concurrent assertion 모음 (bind 로 sync_fifo 안에 붙는다)
//
//   - checker 모듈의 포트는 전부 input (관찰만). 이름 규칙대로 i 접두어를 쓰고,
//     bind 할 때 .iFULL (oFULL) 처럼 DUT 신호에 연결한다.
//   - 실패 횟수를 변수로 세어 두면 TB 가 마지막에 PASS/FAIL 판정에 쓸 수 있다.
//   - (5-3 예고) default clocking / default disable iff 로 반복을 줄일 수 있다.
//     여기서는 모든 property 에 @(posedge iCLK) disable iff (!iRST_N) 를 직접 적는다.
//------------------------------------------------------------------------------
module fifo_sva #(
    parameter int DEPTH = 8
) (
    input  logic                     iCLK,
    input  logic                     iRST_N,
    input  logic                     iWR_EN,
    input  logic                     iRD_EN,
    input  logic                     iFULL,
    input  logic                     iEMPTY,
    input  logic                     iRD_VALID,
    input  logic                     iOVERFLOW,
    input  logic                     iUNDERFLOW,
    input  logic [$clog2(DEPTH):0]   iCOUNT
);
    int fail_cnt      = 0;
    int cov_full_cnt  = 0;
    int cov_ovf_cnt   = 0;
    int cov_wr_rd_cnt = 0;

    //--------------------------------------------------------------------------
    // 5-1. 같은 사이클 규칙 (|-> 또는 전제 없음)
    //--------------------------------------------------------------------------
    // full 과 empty 는 동시에 1 이 될 수 없다 : $onehot0 = "1 인 비트가 0 개 또는 1 개"
    a_flag_excl : assert property (@(posedge iCLK) disable iff (!iRST_N)
                      $onehot0({iFULL, iEMPTY}))
                  else begin fail_cnt++; $error("[a_flag_excl] full=%b empty=%b", iFULL, iEMPTY); end

    // 리셋 이후 상태 출력에 X/Z 가 없어야 한다
    a_no_x      : assert property (@(posedge iCLK) disable iff (!iRST_N)
                      !$isunknown({iFULL, iEMPTY, iCOUNT, iRD_VALID}))
                  else begin fail_cnt++; $error("[a_no_x] X 발견 count=%b", iCOUNT); end

    // 입력 조합 4 가지 중 정확히 하나 : $onehot = "1 인 비트가 정확히 1 개"
    a_op_onehot : assert property (@(posedge iCLK) disable iff (!iRST_N)
                      $onehot({!iWR_EN && !iRD_EN, iWR_EN && !iRD_EN,
                               !iWR_EN && iRD_EN,  iWR_EN && iRD_EN}))
                  else begin fail_cnt++; $error("[a_op_onehot] wr=%b rd=%b", iWR_EN, iRD_EN); end
    //   wr/rd 가 X 면 네 항 중 일부가 X → $onehot 결과가 거짓 → 실패로 잡힌다.

    // full 이면 count 는 DEPTH
    a_full_cnt  : assert property (@(posedge iCLK) disable iff (!iRST_N)
                      iFULL |-> (iCOUNT == DEPTH))
                  else begin fail_cnt++; $error("[a_full_cnt] count=%0d", iCOUNT); end

    //--------------------------------------------------------------------------
    // 5-2. 다음 사이클 규칙 (|=>)
    //--------------------------------------------------------------------------
    // full 인데 write → 다음 사이클 overflow 펄스
    a_ovf       : assert property (@(posedge iCLK) disable iff (!iRST_N)
                      (iWR_EN && iFULL) |=> iOVERFLOW)
                  else begin fail_cnt++; $error("[a_ovf] overflow 없음"); end

    // empty 인데 read → 다음 사이클 underflow 펄스
    a_udf       : assert property (@(posedge iCLK) disable iff (!iRST_N)
                      (iRD_EN && iEMPTY) |=> iUNDERFLOW)
                  else begin fail_cnt++; $error("[a_udf] underflow 없음"); end

    // 유효한 read → 다음 사이클 rd_valid,  반대로 rd_valid 는 직전 유효 read 가 있었을 때만
    a_rd_valid  : assert property (@(posedge iCLK) disable iff (!iRST_N)
                      (iRD_EN && !iEMPTY) |=> iRD_VALID)
                  else begin fail_cnt++; $error("[a_rd_valid] rd_valid 없음"); end

    a_rd_valid_rev : assert property (@(posedge iCLK) disable iff (!iRST_N)
                      iRD_VALID |-> $past(iRD_EN && !iEMPTY))
                  else begin fail_cnt++; $error("[a_rd_valid_rev] 요청 없는 rd_valid"); end

    //--------------------------------------------------------------------------
    // 5-3. $stable / $past 로 count 변화 검사
    //   $past(x)    : 1 클럭 전 샘플 값,  $past(x, N) : N 클럭 전
    //   $stable(x)  : 이번 샘플 == 직전 샘플
    //   폭 : iCOUNT 는 CW 비트, $past(iCOUNT) + 1'b1 도 CW 비트 문맥에서 계산된다.
    //        count 는 최대 DEPTH 라 캐리 손실이 없다 (inc 는 !full 일 때만이므로 ≤ DEPTH).
    //--------------------------------------------------------------------------
    a_cnt_hold  : assert property (@(posedge iCLK) disable iff (!iRST_N)
                      (!iWR_EN && !iRD_EN) |=> $stable(iCOUNT))
                  else begin fail_cnt++; $error("[a_cnt_hold] count 변함"); end

    a_cnt_inc   : assert property (@(posedge iCLK) disable iff (!iRST_N)
                      (iWR_EN && !iRD_EN && !iFULL) |=> (iCOUNT == $past(iCOUNT) + 1'b1))
                  else begin fail_cnt++; $error("[a_cnt_inc] count=%0d", iCOUNT); end

    a_cnt_dec   : assert property (@(posedge iCLK) disable iff (!iRST_N)
                      (iRD_EN && !iWR_EN && !iEMPTY) |=> (iCOUNT == $past(iCOUNT) - 1'b1))
                  else begin fail_cnt++; $error("[a_cnt_dec] count=%0d", iCOUNT); end

    //--------------------------------------------------------------------------
    // 5-4. $rose / $fell / $changed : 샘플 값이 0→1 / 1→0 / 아무 방향으로 바뀐 사이클에 참
    //   full 이 새로 켜졌다면 직전 사이클은 "write 만" 이었어야 한다.
    //   empty 가 꺼졌다면 직전 사이클에 write 가 있었어야 한다.
    //   주의 : $rose(sig) 는 "샘플 값" 기준. 같은 사이클 안의 글리치는 보지 못한다.
    //--------------------------------------------------------------------------
    a_full_rose : assert property (@(posedge iCLK) disable iff (!iRST_N)
                      $rose(iFULL) |-> $past(iWR_EN && !iRD_EN))
                  else begin fail_cnt++; $error("[a_full_rose]"); end

    a_empty_fell : assert property (@(posedge iCLK) disable iff (!iRST_N)
                      $fell(iEMPTY) |-> $past(iWR_EN))
                  else begin fail_cnt++; $error("[a_empty_fell]"); end

    // $changed(x) : 이번 샘플 != 직전 샘플. 멀티비트 값의 "변화" 를 볼 때 $rose/$fell 대신 쓴다.
    //   ($rose/$fell 은 LSB 한 비트만 본다 → 멀티비트에 쓰면 의도와 다르게 동작)
    //   count 가 바뀌었다면 직전 사이클에 "받아들여진 write" 와 "받아들여진 read" 중
    //   정확히 하나만 있었어야 한다. 둘 다 있으면 +1 -1 = 0 이라 count 는 그대로다.
    //
    //     edge       :  P1         P2          P3
    //     wr_ok/rd_ok:  1 / 0      1 / 1       0 / 0
    //     count(샘플):  2          3           3
    //     $changed   :  -          1 (2→3)     0 (3→3)
    //     $past(xor) :  -          1 (P1 의 1^0) → 통과
    a_cnt_changed : assert property (@(posedge iCLK) disable iff (!iRST_N)
                      $changed(iCOUNT) |-> $past((iWR_EN && !iFULL) != (iRD_EN && !iEMPTY)))
                  else begin fail_cnt++; $error("[a_cnt_changed] count=%0d", iCOUNT); end

    //--------------------------------------------------------------------------
    // 5-5. cover property : 맞을 때마다 뒤의 문장 실행 (실패 없음)
    //   "full 이 된 적이 있나", "overflow 상황이 있었나" → 위 assertion 들이
    //   vacuous pass 만 한 게 아님을 보여 준다.
    //--------------------------------------------------------------------------
    c_full      : cover property (@(posedge iCLK) disable iff (!iRST_N)
                      $rose(iFULL))
                  cov_full_cnt++;

    c_ovf       : cover property (@(posedge iCLK) disable iff (!iRST_N)
                      iWR_EN && iFULL)
                  cov_ovf_cnt++;

    c_wr_rd     : cover property (@(posedge iCLK) disable iff (!iRST_N)
                      iWR_EN ##1 iRD_EN)
                  cov_wr_rd_cnt++;
endmodule


//------------------------------------------------------------------------------
// 6. checker 2 : req/ack 명세 검사 (bind 로 req_ack_dut 안에 붙는다)
//------------------------------------------------------------------------------
module req_ack_sva #(
    parameter int DW = 8
) (
    input  logic          iCLK,
    input  logic          iRST_N,
    input  logic          iREQ,
    input  logic [DW-1:0] iDATA,
    input  logic          iACK
);
    int late_cnt     = 0;
    int spurious_cnt = 0;
    int pulse_cnt    = 0;
    int cov_ok_cnt   = 0;
    int cov_bug_cnt  = 0;

    // 환경 가정 : req 는 1 사이클 펄스 (formal 에서는 입력 제약, 시뮬에서는 검사)
    m_req_pulse  : assume property (@(posedge iCLK) disable iff (!iRST_N)
                       iREQ |=> !iREQ)
                   else $error("[m_req_pulse] req 가 2 사이클 이상 유지됨 (TB 문제)");

    // 명세 1 : req 2 사이클 뒤 ack   ← 버그로 실패할 assertion
    a_req_ack    : assert property (@(posedge iCLK) disable iff (!iRST_N)
                       iREQ |-> ##2 iACK)
                   else begin
                       late_cnt++;
                       $error("[a_req_ack] %t : 2 사이클 전 req 에 대한 ack 없음", $time);
                   end

    // 명세 2 : ack 는 2 사이클 전에 req 가 있었을 때만   ← 버그로 실패할 assertion
    a_no_spurious : assert property (@(posedge iCLK) disable iff (!iRST_N)
                       iACK |-> $past(iREQ, 2))
                   else begin
                       spurious_cnt++;
                       $error("[a_no_spurious] %t : 요청 없는 ack", $time);
                   end

    // 명세 3 : ack 는 1 사이클 펄스
    a_ack_pulse  : assert property (@(posedge iCLK) disable iff (!iRST_N)
                       iACK |=> !iACK)
                   else begin pulse_cnt++; $error("[a_ack_pulse] ack 가 2 사이클 이상"); end

    // 정상 응답 횟수 / 버그 데이터가 들어온 횟수
    c_req_ack    : cover property (@(posedge iCLK) disable iff (!iRST_N)
                       iREQ ##2 iACK)
                   cov_ok_cnt++;

    c_bug_data   : cover property (@(posedge iCLK) disable iff (!iRST_N)
                       iREQ && (iDATA == '1))
                   cov_bug_cnt++;
endmodule


//------------------------------------------------------------------------------
// 7. ex5_2 : TB
//
//   A. deferred immediate 데모 (1 ns) : 같은 시간 안에서 x, y 가 순서대로 바뀌는 glitch
//   B. req/ack : 11, 22, FF, 33 전송. FF 에서 의도된 실패 2 건
//        req(FF) 샘플 115 ns → a_req_ack 실패 @135 ns, a_no_spurious 실패 @145 ns
//   C. FIFO : fill 10 / drain 10 / 랜덤 300 / drain 10 → fifo_sva 실패 0 건이어야 함
//
//   예상 로그 (형식은 툴마다 다름, Xcelium 은 대략 아래처럼 툴 메시지 + 사용자 메시지)
//     xmsim: *E,ASRTST (./5_2_sva_basic.sv,<줄>): (time 135 NS) Assertion
//            ex5_2.dut_ra.u_ra_sva.a_req_ack has failed (3 cycles, starting 115 NS)
//     [a_req_ack] 135 ns : 2 사이클 전 req 에 대한 ack 없음
//     ... (time 145 NS) Assertion ex5_2.dut_ra.u_ra_sva.a_no_spurious has failed ...
//     [a_no_spurious] 145 ns : 요청 없는 ack
//   ("3 cycles" = 115, 125, 135 세 번의 클럭에 걸친 시도라는 뜻)
//------------------------------------------------------------------------------
module ex5_2;

    localparam int WIDTH = 8;
    localparam int DEPTH = 8;
    localparam int CW    = $clog2(DEPTH) + 1;

    logic             clk = 1'b0;
    logic             rst_n;

    // FIFO
    logic             wr_en, rd_en;
    logic [WIDTH-1:0] wr_data;
    logic [WIDTH-1:0] rd_data;
    logic             rd_valid;
    logic             full, empty, afull;
    logic [CW-1:0]    count;
    logic             ovf, udf;

    // req/ack
    logic             req;
    logic [7:0]       req_data;
    logic             ack;

    //==========================================================================
    // DUT 인스턴스 (DUT 가 둘이라 FIFO 는 dut, req/ack 는 dut_ra)
    //==========================================================================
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

    req_ack_dut #(
        .DW     (8)
    ) dut_ra (
    /*  input   */  .iCLK   (clk     ),
    /*  input   */  .iRST_N (rst_n   ),
    /*  input   */  .iREQ   (req     ),
    /*  input   */  .iDATA  (req_data),
    /*  output  */  .oACK   (ack     )
    );

    //==========================================================================
    // bind : "모듈 이름" 에 붙이면 그 모듈의 모든 인스턴스 안에 checker 가 생긴다.
    //   - 연결 식(.iFULL (oFULL)) 과 파라미터(.DEPTH (DEPTH)) 는 "대상 모듈 안" 에서 해석.
    //     → DUT 내부 신호(wr_ptr 등) 도 연결할 수 있다.
    //   - 인스턴스 하나에만 붙이려면 : bind sync_fifo:dut fifo_sva ... (또는 bind ex5_2.dut ...)
    //   - 결과 계층 : ex5_2.dut.u_fifo_sva, ex5_2.dut_ra.u_ra_sva
    //   - 장점 : 설계자가 RTL 을 고치지 않아도 검증 쪽에서 assertion 을 추가/제거할 수 있다.
    //==========================================================================
    bind sync_fifo fifo_sva #(
        .DEPTH      (DEPTH)
    ) u_fifo_sva (
    /*  input   */  .iCLK       (iCLK      ),
    /*  input   */  .iRST_N     (iRST_N    ),
    /*  input   */  .iWR_EN     (iWR_EN    ),
    /*  input   */  .iRD_EN     (iRD_EN    ),
    /*  input   */  .iFULL      (oFULL     ),
    /*  input   */  .iEMPTY     (oEMPTY    ),
    /*  input   */  .iRD_VALID  (oRD_VALID ),
    /*  input   */  .iOVERFLOW  (oOVERFLOW ),
    /*  input   */  .iUNDERFLOW (oUNDERFLOW),
    /*  input   */  .iCOUNT     (oCOUNT    )
    );

    bind req_ack_dut req_ack_sva #(
        .DW     (DW)
    ) u_ra_sva (
    /*  input   */  .iCLK   (iCLK  ),
    /*  input   */  .iRST_N (iRST_N),
    /*  input   */  .iREQ   (iREQ  ),
    /*  input   */  .iDATA  (iDATA ),
    /*  input   */  .iACK   (oACK  )
    );

    always #5 clk = ~clk;       // posedge : 5, 15, 25, ... ns

    //==========================================================================
    // A. deferred immediate assertion 데모
    //   initial 에서 x = 1; #0; y = 1; → 같은 1 ns 안에서 잠깐 x != y (glitch)
    //
    //   Active   : x=1 → 아래 always 실행 → immediate 즉시 실패 (imm_cnt=1)
    //                                        #0 / final 은 "보고 대기" 상태
    //   Inactive : initial 재개, y=1 → always 다시 실행 = flush point
    //              → 대기 중이던 deferred 보고는 버려지고 새로 평가 (x==y, 통과)
    //   결과 : imm_cnt=1, def0_cnt=0, fin_cnt=0
    //
    //   왜 always_comb 가 아니라 always @(x or y) 인가 :
    //     always_comb 안에서 실패 카운터(imm_cnt++) 를 쓰면 imm_cnt 가 "그 always_comb 가
    //     구동하는 조합 출력" 으로 취급된다 (다른 프로세스에서 쓰기 금지, lint/툴 경고 대상).
    //     또 always_comb 는 time 0 에 한 번 자동 실행되어 데모 타이밍 설명이 복잡해진다.
    //     데모용 부작용 카운터라서 명시 감도 always 를 쓴다.
    //     (실무 always_comb 안의 deferred assertion 은 $error 만 부르면 문제없다)
    //
    //   deferred assertion 의 action block 은 "서브루틴 호출 하나" 만 허용 (LRM 16.4)
    //     나쁜 예 : assert #0 (x == y) else begin cnt++; $error(...); end   → 컴파일 에러
    //==========================================================================
    bit x;
    bit y;
    int imm_cnt  = 0;
    int def0_cnt = 0;
    int fin_cnt  = 0;

    function void def0_fail();
        def0_cnt++;
        $warning("[a_def0] %t : x=%b y=%b", $time, x, y);
    endfunction

    function void fin_fail();
        fin_cnt++;
        $warning("[a_fin] %t : x=%b y=%b", $time, x, y);
    endfunction

    always @(x or y) begin
        a_imm  : assert (x == y)       else begin imm_cnt++; $warning("[a_imm] %t : glitch x=%b y=%b (의도된 실패)", $time, x, y); end
        a_def0 : assert #0 (x == y)    else def0_fail();
        a_fin  : assert final (x == y) else fin_fail();
    end

    initial begin
        #1;
        x = 1'b1;
        #0;                 // Inactive 로 양보 → 그 사이 always 가 x=1, y=0 을 본다
        y = 1'b1;
    end
    //   예상 출력 : [a_imm] 1 ns : glitch x=1 y=0 (의도된 실패)   (Warning 한 줄)

    //==========================================================================
    // B. req/ack 자극 : 호출 시점(negedge) 에 req=1, 다음 negedge 에 0, 3 사이클 쉼
    //==========================================================================
    task automatic send(input logic [7:0] d);
        req      = 1'b1;
        req_data = d;
        @(negedge clk);
        req      = 1'b0;
        repeat (3) @(negedge clk);
    endtask

    //==========================================================================
    // C. FIFO 자극 : 1 번 호출 = 1 사이클
    //==========================================================================
    task automatic fifo_drive(input logic wr, input logic rd);
        wr_en   = wr;
        rd_en   = rd;
        wr_data = WIDTH'($urandom);
        @(negedge clk);
    endtask

    //==========================================================================
    // 메인
    //==========================================================================
    int err_cnt = 0;

    initial begin
        $timeformat(-9, 0, " ns", 0);

        rst_n    = 1'b0;
        wr_en    = 1'b0;
        rd_en    = 1'b0;
        wr_data  = '0;
        req      = 1'b0;
        req_data = '0;

        //----------------------------------------------------------------------
        // immediate assume : 파라미터 가정 확인 (실패면 더 진행할 의미 없음 → $fatal)
        //----------------------------------------------------------------------
        m_depth : assume ((1 << $clog2(DEPTH)) == DEPTH)
                  else $fatal(1, "[m_depth] DEPTH=%0d 는 2 의 거듭제곱이 아님", DEPTH);

        repeat (3) @(posedge clk);
        @(negedge clk) rst_n = 1'b1;                        // 30 ns

        //----------------------------------------------------------------------
        // immediate assert : 리셋 직후 상태. !== / === 로 X 도 잡는다
        //   나쁜 예 : assert (empty == 1) → empty 가 X 면 결과 X → 실패로 처리되긴 하지만
        //            (immediate assert 는 X/Z 를 거짓으로 본다) 의도를 분명히 하려면 === 사용
        //----------------------------------------------------------------------
        a_rst_state : assert (empty === 1'b1 && count === '0 && ack === 1'b0)
                      else begin err_cnt++; $error("[a_rst_state] empty=%b count=%0d ack=%b", empty, count, ack); end

        //----------------------------------------------------------------------
        // B. req/ack : req 샘플 시각 35, 75, 115(FF), 155 ns
        //----------------------------------------------------------------------
        send(8'h11);        // 30 ~ 70 ns
        send(8'h22);        // 70 ~ 110 ns
        send(8'hFF);        // 110 ~ 150 ns  ★ 버그 데이터
        send(8'h33);        // 150 ~ 190 ns

        //----------------------------------------------------------------------
        // C. FIFO
        //----------------------------------------------------------------------
        repeat (DEPTH + 2) fifo_drive(1'b1, 1'b0);          // fill + overflow 2 번

        // immediate cover : 이 순간 full 인가 (맞으면 문장 실행)
        c_full_now : cover (full === 1'b1) $display("[c_full_now] %t : fill 후 full 확인", $time);
        //   예상 : [c_full_now] 290 ns : fill 후 full 확인   (190 + 10 x 10)

        repeat (DEPTH + 2) fifo_drive(1'b0, 1'b1);          // drain + underflow 2 번

        repeat (300) fifo_drive(($urandom_range(99, 0) < 50), ($urandom_range(99, 0) < 50));
        repeat (DEPTH + 2) fifo_drive(1'b0, 1'b1);
        fifo_drive(1'b0, 1'b0);
        fifo_drive(1'b0, 1'b0);

        //----------------------------------------------------------------------
        // 결과 정리 : 의도한 실패 수와 정확히 같아야 PASS
        //   bind 로 생긴 인스턴스도 일반 계층 이름으로 접근할 수 있다.
        //----------------------------------------------------------------------
        $display("[ex5_2] ---- 결과 ----");
        $display("  A. imm=%0d def0=%0d final=%0d          (기대 1 0 0)",
                 imm_cnt, def0_cnt, fin_cnt);
        $display("  B. late=%0d spurious=%0d pulse=%0d     (기대 1 1 0)",
                 dut_ra.u_ra_sva.late_cnt, dut_ra.u_ra_sva.spurious_cnt, dut_ra.u_ra_sva.pulse_cnt);
        $display("     cover req##2ack=%0d bug_data=%0d    (기대 3 1)",
                 dut_ra.u_ra_sva.cov_ok_cnt, dut_ra.u_ra_sva.cov_bug_cnt);
        $display("  C. fifo fail=%0d                        (기대 0)", dut.u_fifo_sva.fail_cnt);
        $display("     cover full=%0d ovf=%0d wr##1rd=%0d   (seed 의존, 각각 1 이상이어야 함)",
                 dut.u_fifo_sva.cov_full_cnt, dut.u_fifo_sva.cov_ovf_cnt, dut.u_fifo_sva.cov_wr_rd_cnt);

        if (imm_cnt  != 1 || def0_cnt != 0 || fin_cnt != 0)               err_cnt++;
        if (dut_ra.u_ra_sva.late_cnt     != 1)                            err_cnt++;
        if (dut_ra.u_ra_sva.spurious_cnt != 1)                            err_cnt++;
        if (dut_ra.u_ra_sva.pulse_cnt    != 0)                            err_cnt++;
        if (dut_ra.u_ra_sva.cov_ok_cnt   != 3)                            err_cnt++;
        if (dut_ra.u_ra_sva.cov_bug_cnt  != 1)                            err_cnt++;
        if (dut.u_fifo_sva.fail_cnt      != 0)                            err_cnt++;
        if (dut.u_fifo_sva.cov_full_cnt == 0 || dut.u_fifo_sva.cov_ovf_cnt == 0 ||
            dut.u_fifo_sva.cov_wr_rd_cnt == 0)                            err_cnt++;

        // 툴의 $error 카운트는 2 (+ 경고 1) 가 정상. 그 2 건이 "잡아야 할 버그" 다.
        if (err_cnt == 0) $display("[ex5_2] PASS  의도한 실패 2 건(135 ns, 145 ns) 확인, 나머지 assertion 통과");
        else              $display("[ex5_2] FAIL  errors=%0d", err_cnt);
        $finish;
    end

    initial begin
        $dumpfile("ex5_2.vcd");
        $dumpvars(0, ex5_2);
    end

    initial begin
        #100us;
        $display("[ex5_2] TIMEOUT");
        $finish;
    end

endmodule


//------------------------------------------------------------------------------
// 8. 정리 / 실무 메모
//
//   | 하고 싶은 것                       | 쓰는 것                                   |
//   |------------------------------------|-------------------------------------------|
//   | TB 에서 값 하나 확인               | immediate assert (=== 로 X 포함)          |
//   | always_comb 결과 확인 (glitch 무시) | assert #0 / assert final                  |
//   | 사이클에 걸친 규칙                 | assert property + |-> / |=> / ##N          |
//   | 리셋 중 검사 끄기                  | disable iff (!rst_n)                      |
//   | 시나리오가 실제로 일어났나          | cover property (vacuous pass 대비)        |
//   | RTL 수정 없이 checker 붙이기       | bind                                      |
//   | 특정 구간 assertion 끄기           | $assertoff(0, 계층) / $asserton            |
//
//   - assertion 이 실패하면 : 실패 시각 → "starting" 시각(전제 시작) 을 파형에서 같이 본다.
//   - 실패 메시지에 신호 값을 찍을 때, action block 은 Reactive 영역에서 실행되므로
//     "현재" 값이 찍힌다 (샘플 값과 다를 수 있음). 샘플 값이 필요하면 $sampled(sig).
//
//   (도구 메모 — 미검증)
//   - Xcelium : 전부 지원. 실패는 *E,ASRTST 로 보고, -assert_count 등으로 통계 확인.
//   - xsim    : concurrent assertion, bind 를 지원하는 것으로 알려져 있으나
//               assert final, 모듈 안 bind 의 파라미터 전달, cover property 의 action 문은
//               버전에 따라 경고/미지원일 수 있다. 에러가 나면 해당 줄만 주석 처리할 것.
//------------------------------------------------------------------------------
