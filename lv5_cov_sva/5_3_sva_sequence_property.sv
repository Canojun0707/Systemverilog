//==============================================================================
// 파일 : 5_3_sva_sequence_property.sv
// 주제 : [Lv.5 / 5-3] SVA 2 : sequence 와 property
// 실행 : xrun -sv 5_3_sva_sequence_property.sv -top ex5_3
//        xvlog -sv 5_3_sva_sequence_property.sv ; xelab ex5_3 -s ex5_3 -debug typical ; xsim ex5_3 -R
//------------------------------------------------------------------------------
// 핵심 요약
//   - SVA 는 3 층 구조 : boolean 식 → sequence (시간 순서) → property (|->, not, if) → assert/cover
//   - sequence 연산자
//       ##N, ##[m:n]           : 지연 / 지연 범위
//       [*n], [*m:n]           : 연속 반복
//       [->n]                  : goto 반복 (n 번째 발생 "그 사이클" 에 끝남)
//       [=n]                   : 비연속 반복 (n 번째 발생 뒤 아무 때나 끝날 수 있음)
//       throughout / within    : "구간 내내 유지" / "구간 안에 포함"
//       intersect / and / or   : 같은 시작·같은 끝 / 둘 다 / 둘 중 하나
//       first_match            : 여러 매치 중 첫 번째만
//   - local variable : (조건, v = 데이터) 로 값을 캡처해서 N 사이클 뒤 비교 → 데이터 무결성 검사
//   - valid/ready 규칙은 property 몇 개로 표현되고, checker 모듈 + bind 로 RTL 을 건드리지 않고 붙인다.
//   - 이 파일의 cover 는 시나리오별로 1 번만 시작되게 만들어 기대 횟수를 손으로 셀 수 있다.
//   - 툴 지원 : Xcelium 은 전부 지원. xsim 은 버전에 따라 일부 연산자(local variable, within,
//     intersect 등) 를 거부할 수 있다 → 그 assertion 줄만 주석 처리하고 기대값 표를 같이 고친다.
//==============================================================================
`timescale 1ns/1ps


//------------------------------------------------------------------------------
// 1. sequence 와 property 의 차이
//
//    sequence : "시간에 걸친 boolean 패턴". 매치(match) 가 0 개, 1 개, 여러 개일 수 있다.
//               예) a ##[1:3] b  → b 가 1, 2, 3 사이클 뒤 어디서든 오면 매치 (최대 3 개)
//    property : sequence 를 "참/거짓" 으로 판정하는 층. |->, |=>, not, if/else, and/or 사용.
//               예) a |-> ##[1:3] b  → a 가 오면 1~3 사이클 안에 b 가 와야 한다 (안 오면 실패)
//
//    assert property (p) : 매 클럭 "시도(attempt)" 를 시작. 실패하면 else 블록 (기본 $error).
//    cover  property (p) : 성공한 시도 횟수를 센다. 성공 시 action 블록 실행.
//
//    vacuous success (공허한 성공) : |-> 앞(antecedent) 이 매치되지 않으면 property 는 "참".
//      → a 가 한 번도 안 오면 a |-> b 는 영원히 통과. 그래서 assert 옆에 cover 를 꼭 같이 둔다.
//
//    (나쁜 예) assert property (@(posedge clk) a ##1 b);
//      → implication 없이 sequence 만 쓰면 "매 사이클 a 가 1 이어야 한다" 는 뜻이 되어 거의 항상 실패.
//         의도는 대부분 a |=> b 다.
//
//    (참고) 동시 assertion 은 sampled value(preponed 영역 값) 를 본다.
//      → posedge 직전 값으로 판정하므로 TB 가 negedge 에 구동하든 posedge NBA 로 구동하든 race 가 없다.
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 2. DUT : lv2_rtl/2_8_pipeline_valid_ready.sv 에서 복사
//    (a) pipe_nobp  : 고정 지연 STAGES 사이클 → local variable 로 "들어간 데이터가 그대로 나오는가"
//    (b) pipe_stage : 1 단 valid/ready 스테이지 → 핸드셰이크 property 세트를 bind 로 붙인다
//------------------------------------------------------------------------------
// DUT : lv2_rtl/2_8_pipeline_valid_ready.sv 에서 복사
module pipe_nobp #(
    parameter int WIDTH  = 8,
    parameter int STAGES = 2                // 1 이상
) (
    input  logic             iCLK,
    input  logic             iRST_N,
    input  logic             iVALID,
    input  logic [WIDTH-1:0] iDATA,
    output logic             oVALID,
    output logic [WIDTH-1:0] oDATA
);
    logic [STAGES-1:0] vld;
    logic [WIDTH-1:0]  dat [STAGES];

    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) begin
            vld <= '0;
            for (int i = 0; i < STAGES; i++) dat[i] <= '0;
        end else begin
            vld[0] <= iVALID;
            if (iVALID) dat[0] <= iDATA;
            for (int i = 1; i < STAGES; i++) begin
                vld[i] <= vld[i-1];
                if (vld[i-1]) dat[i] <= dat[i-1];   // valid 일 때만 데이터 이동
            end
        end
    end

    assign oVALID = vld[STAGES-1];
    assign oDATA  = dat[STAGES-1];
endmodule

// DUT : lv2_rtl/2_8_pipeline_valid_ready.sv 에서 복사
module pipe_stage #(
    parameter int WIDTH = 8
) (
    input  logic             iCLK,
    input  logic             iRST_N,
    // 앞단(upstream) 쪽
    input  logic             iVALID,
    input  logic [WIDTH-1:0] iDATA,
    output logic             oREADY,
    // 뒷단(downstream) 쪽
    output logic             oVALID,
    output logic [WIDTH-1:0] oDATA,
    input  logic             iREADY
);
    logic             valid_q;
    logic [WIDTH-1:0] data_q;

    assign oREADY = !valid_q || iREADY;     // ★ 조합 경로 : iREADY → oREADY

    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) begin
            valid_q <= 1'b0;
            data_q  <= '0;
        end else if (oREADY) begin          // 받을 수 있을 때만 갱신
            valid_q <= iVALID;              // 새 값이 없으면 비워진다
            if (iVALID) data_q <= iDATA;
        end
    end

    assign oVALID = valid_q;                // valid 는 플롭 출력 → ready 와 무관
    assign oDATA  = data_q;
endmodule


//------------------------------------------------------------------------------
// 3. assertion 기반 checker 모듈 : valid/ready 핸드셰이크 property 세트
//
//    규칙 (2-8 의 규칙 2)                          property
//    ------------------------------------------   -----------------------------------------
//    valid 를 올리면 ready 전까지 내리지 않는다    (iVALID && !iREADY) |=> iVALID
//    기다리는 동안 data 를 바꾸지 않는다           (iVALID && !iREADY) |=> $stable(iDATA)
//    valid 는 X 가 아니고, valid 일 때 data 도      !$isunknown(iVALID) && (!iVALID || !$isunknown(iDATA))
//    valid 를 올리면 언젠가 ready 가 온다          iVALID |-> ##[0:MAX_WAIT] iREADY   (bounded liveness)
//
//    왜 "모듈" 인가
//      - RTL 파일에 assertion 을 직접 넣으면 합성 툴마다 처리 방식이 다르고, 설계자/검증자 파일이 섞인다.
//      - 별도 모듈로 만들고 bind 로 붙이면 RTL 은 한 글자도 안 바뀐다. 같은 checker 를 여러 포트에 재사용.
//      - SV 에는 전용 checker ... endchecker 구문도 있지만 툴 지원이 들쭉날쭉 → 실무에서는 모듈이 무난.
//    ports 는 전부 input : checker 는 관찰만 한다 (아무것도 구동하지 않음).
//------------------------------------------------------------------------------
module vr_checker #(
    parameter int WIDTH    = 8,
    parameter int MAX_WAIT = 16             // valid 후 ready 를 기다릴 최대 사이클
) (
    input  logic             iCLK,
    input  logic             iRST_N,
    input  logic             iVALID,
    input  logic             iREADY,
    input  logic [WIDTH-1:0] iDATA
);
    // 실패/커버 카운터 : TB 가 계층 이름으로 읽어서 PASS/FAIL 판정에 쓴다
    int n_fail_vstable = 0;
    int n_fail_dstable = 0;
    int n_fail_known   = 0;
    int n_fail_live    = 0;
    int n_xfer         = 0;
    int n_stall_xfer   = 0;

    property p_valid_stable;
        @(posedge iCLK) disable iff (!iRST_N)
        (iVALID && !iREADY) |=> iVALID;
    endproperty

    property p_data_stable;
        @(posedge iCLK) disable iff (!iRST_N)
        (iVALID && !iREADY) |=> $stable(iDATA);
    endproperty

    property p_known;
        @(posedge iCLK) disable iff (!iRST_N)
        !$isunknown(iVALID) && (!iVALID || !$isunknown(iDATA));
    endproperty

    // s_eventually 대신 상한이 있는 liveness
    //   iVALID |-> s_eventually iREADY  : 형식 검증(formal) 에서는 이게 정석이지만
    //     시뮬에서는 "시뮬 끝까지 안 와도" 끝날 때만 실패로 보고되고, xsim 지원도 불확실하다.
    //   ##[0:MAX_WAIT] 로 상한을 두면 실패 시점이 명확하다 (스펙의 최대 대기 시간과 맞춘다).
    property p_live;
        @(posedge iCLK) disable iff (!iRST_N)
        iVALID |-> ##[0:MAX_WAIT] iREADY;
    endproperty

    a_valid_stable : assert property (p_valid_stable)
        else begin n_fail_vstable++; $error("[vr_chk] %m : valid 가 ready 전에 내려감"); end
    a_data_stable  : assert property (p_data_stable)
        else begin n_fail_dstable++; $error("[vr_chk] %m : 대기 중 data 가 바뀜"); end
    a_known        : assert property (p_known)
        else begin n_fail_known++;   $error("[vr_chk] %m : valid/data 에 X"); end
    a_live         : assert property (p_live)
        else begin n_fail_live++;    $error("[vr_chk] %m : %0d 사이클 안에 ready 없음", MAX_WAIT); end

    // cover : "검사가 실제로 일어났는가" 의 증거. stall 이 한 번도 없으면 위 assertion 들은 공허한 통과다.
    c_xfer       : cover property (@(posedge iCLK) disable iff (!iRST_N) iVALID && iREADY)
                       n_xfer++;
    c_stall_xfer : cover property (@(posedge iCLK) disable iff (!iRST_N)
                                   (iVALID && !iREADY) ##1 (iVALID && iREADY))
                       n_stall_xfer++;
endmodule


//------------------------------------------------------------------------------
// 4. bind : 대상 모듈(pipe_stage) 의 "모든 인스턴스" 안에 checker 를 심는다
//
//    bind <대상 모듈 이름> <checker 모듈> #(파라미터) <인스턴스 이름> (포트 연결);
//      - 포트 연결식과 파라미터 값은 "대상 모듈 안" 의 이름으로 해석된다 (iVALID, oREADY, WIDTH ...)
//        → 내부 신호(valid_q 등) 도 연결할 수 있다 (white-box 검사).
//      - 결과 계층 : ex5_3.dut.u_chk_up, ex5_3.dut.u_chk_dn
//      - 특정 인스턴스에만 붙이려면 : bind ex5_3.dut vr_checker ...  (계층 경로 지정)
//    같은 checker 를 앞단(upstream) 과 뒷단(downstream) 에 각각 붙인다.
//    합성 : bind 와 checker 는 시뮬/formal 파일 목록에만 넣는다. RTL 합성 목록에는 넣지 않는다.
//------------------------------------------------------------------------------
bind pipe_stage vr_checker #(.WIDTH(WIDTH)) u_chk_up (
/*  input   */  .iCLK   (iCLK  ),
/*  input   */  .iRST_N (iRST_N),
/*  input   */  .iVALID (iVALID),
/*  input   */  .iREADY (oREADY),
/*  input   */  .iDATA  (iDATA )
);

bind pipe_stage vr_checker #(.WIDTH(WIDTH)) u_chk_dn (
/*  input   */  .iCLK   (iCLK  ),
/*  input   */  .iRST_N (iRST_N),
/*  input   */  .iVALID (oVALID),
/*  input   */  .iREADY (iREADY),
/*  input   */  .iDATA  (oDATA )
);


//------------------------------------------------------------------------------
// 5. 예제 TB
//    Part A : sequence 연산자 데모 (신호 a, b, c, d 를 사이클 단위로 직접 구동)
//             시나리오 번호 sc 를 같이 구동하고 각 cover/assert 의 시작 조건에 (sc == N) 을 넣어
//             "그 시나리오에서만" 시도가 시작되게 했다 → 기대 횟수가 결정적이다.
//    Part B : local variable 로 pipe_nobp 의 고정 지연 데이터 무결성 검사
//    Part C : pipe_stage + 랜덤 valid/ready + scoreboard (bind 된 checker 가 감시)
//    Part D : 규칙 위반을 일부러 주입 → checker 가 정확히 잡는지 확인
//
//    구동 규칙 : 모든 입력은 negedge 에서 바꾼다. assertion 은 posedge 직전 값을 보므로 race 없음.
//------------------------------------------------------------------------------
module ex5_3;

    localparam int WIDTH = 8;
    localparam int LAT   = 3;               // pipe_nobp 지연

    logic clk = 1'b0;
    logic rst_n;

    always #5 clk = ~clk;

    //==========================================================================
    // Part A 신호와 카운터
    //==========================================================================
    logic a = 1'b0;
    logic b = 1'b0;
    logic c = 1'b0;
    logic d = 1'b0;
    int   sc = 0;                           // 시나리오 번호 (0 = idle)

    // cover 인덱스 (hit 배열)
    localparam int H_DLY2      = 0;
    localparam int H_DLY1      = 1;
    localparam int H_RANGE     = 2;
    localparam int H_REP3      = 3;
    localparam int H_REP24     = 4;
    localparam int H_GOTO1     = 5;
    localparam int H_GOTO3     = 6;
    localparam int H_NONCON    = 7;
    localparam int H_THRU_OK   = 8;
    localparam int H_THRU_NG   = 9;
    localparam int H_WITHIN_OK = 10;
    localparam int H_WITHIN_NG = 11;
    localparam int H_ISECT_OK  = 12;
    localparam int H_ISECT_NG  = 13;
    localparam int H_AND_NG    = 14;
    localparam int H_OR        = 15;
    localparam int H_AND_OK    = 16;
    localparam int H_LAT_SEQ   = 17;
    localparam int NH          = 18;

    // assert 실패 인덱스 (fl 배열) — "일부러 실패하는" 것 포함
    localparam int F_MULTI     = 0;
    localparam int F_FIRST     = 1;
    localparam int F_NOT_S1    = 2;
    localparam int F_NOT_S2    = 3;
    localparam int F_IFELSE    = 4;
    localparam int F_LAT_OK    = 5;
    localparam int F_LAT_BAD   = 6;
    localparam int NF          = 7;

    int    hit [NH];                        // int 는 2-state → 0 으로 시작
    int    fl  [NF];
    int    exp_hit [NH] = '{1, 0, 1, 1, 1, 0, 1, 1, 1, 0, 1, 0, 1, 0, 0, 1, 1, 20};
    int    exp_fl  [NF] = '{1, 0, 0, 1, 1, 0, 20};
    string hname   [NH] = '{"a ##2 b", "a ##1 b", "s_req_ack ##[1:3]", "b[*3]", "b[*2:4]",
                            "b[->2] ##1 c", "b[->2] ##3 c", "b[=2] ##1 c",
                            "throughout ok", "throughout ng", "within ok", "within ng",
                            "intersect ok", "intersect ng", "and (S10)", "or (S10)",
                            "and (S11)", "local var seq"};
    string fname   [NF] = '{"multi-match |->", "first_match |->", "not (S1)", "not (S2)",
                            "if/else", "latency ##LAT", "latency ##LAT-1"};

    //--------------------------------------------------------------------------
    // A-1. 지연 : ##N, ##[m:n], 인자가 있는 named sequence
    //
    //   S1   t : 0 1 2 3
    //        a : 1 . . .
    //        b : . . 1 .
    //
    //   named sequence 는 함수처럼 인자를 받는다 (타입 생략 = untyped, 식을 그대로 치환).
    //   타입을 붙일 수도 있다 : sequence s_x(logic req, logic ack); — 폭 검사가 생겨 더 안전.
    //   반복 횟수/지연 값으로 쓰는 인자는 elaboration 상수여야 한다 (툴 지원 편차가 있어 여기선 안 씀).
    //--------------------------------------------------------------------------
    sequence s_req_ack(req, ack);
        req ##[1:3] ack;
    endsequence

    c_dly2  : cover property (@(posedge clk) (sc == 1 && a) ##2 b)        hit[H_DLY2]++;   // 1
    c_dly1  : cover property (@(posedge clk) (sc == 1 && a) ##1 b)        hit[H_DLY1]++;   // 0
    c_range : cover property (@(posedge clk) s_req_ack(sc == 1 && a, b))  hit[H_RANGE]++;  // 1

    //--------------------------------------------------------------------------
    // A-2. 연속 반복 [*n], [*m:n]
    //
    //   S2   t : 0 1 2 3 4
    //        a : 1 . . . .
    //        b : . 1 1 1 .
    //        c : . . . . 1
    //
    //   b[*2:4] ##1 c : b[*2] 끝(t2) → c@t3 없음 / b[*3] 끝(t3) → c@t4 있음 / b[*4] 는 t4 에 b 없음
    //                   → 매치 1 개
    //--------------------------------------------------------------------------
    c_rep3  : cover property (@(posedge clk) (sc == 2 && a) ##1 b[*3] ##1 c)    hit[H_REP3]++;   // 1
    c_rep24 : cover property (@(posedge clk) (sc == 2 && a) ##1 b[*2:4] ##1 c)  hit[H_REP24]++;  // 1

    //--------------------------------------------------------------------------
    // A-3. goto [->n] vs 비연속 [=n]
    //
    //   S3   t : 0 1 2 3 4 5 6
    //        a : 1 . . . . . .
    //        b : . 1 . 1 . . .
    //        c : . . . . . . 1
    //
    //   b[->2] : 2 번째 b 가 온 "그 사이클"(t3) 에 끝난다.     ##1 c → c@t4 필요 → 0
    //                                                          ##3 c → c@t6     → 1
    //   b[=2]  : 2 번째 b 뒤 b 가 더 안 오는 동안 아무 때나(t3, t4, t5, ...) 끝날 수 있다.
    //            ##1 c → t5 에서 끝난 경우 c@t6 → 1
    //
    //   실무 감각 : req ##1 ack[->1] ##1 done  = "ack 가 처음 오는 바로 다음 사이클에 done"
    //              req ##1 ack[=1]  ##1 done  = "ack 가 한 번 온 뒤(더 오지 않고) 언젠가 done"
    //--------------------------------------------------------------------------
    c_goto1  : cover property (@(posedge clk) (sc == 3 && a) ##1 b[->2] ##1 c)  hit[H_GOTO1]++;   // 0
    c_goto3  : cover property (@(posedge clk) (sc == 3 && a) ##1 b[->2] ##3 c)  hit[H_GOTO3]++;   // 1
    c_noncon : cover property (@(posedge clk) (sc == 3 && a) ##1 b[=2]  ##1 c)  hit[H_NONCON]++;  // 1

    //--------------------------------------------------------------------------
    // A-4. throughout : "seq 가 진행되는 동안 매 사이클 cond 유지"
    //
    //   S4   t : 0 1 2 3 4 5        S5   t : 0 1 2 3 4 5
    //        a : 1 . . . . .             a : 1 . . . . .
    //        b : . . 1 . 1 .             b : . . 1 . 1 .
    //        d : . 1 1 1 1 .             d : . 1 1 . 1 .     ← t3 에서 d 가 빠짐
    //        c : . . . . . 1             c : . . . . . 1
    //
    //   주의 : 우선순위가 ## 보다 낮다 → 반드시 괄호. (d throughout b[->2])
    //   예 : "버스 grant 가 유지되는 동안 burst 4 beat 완료" → gnt throughout beat[->4]
    //--------------------------------------------------------------------------
    property p_thru(en);
        @(posedge clk) (en && a) ##1 (d throughout b[->2]) ##1 c;
    endproperty

    c_thru_ok : cover property (p_thru(sc == 4))  hit[H_THRU_OK]++;   // 1
    c_thru_ng : cover property (p_thru(sc == 5))  hit[H_THRU_NG]++;   // 0

    //--------------------------------------------------------------------------
    // A-5. within : "seq1 이 seq2 의 구간 안에 통째로 들어간다"
    //      s1 within s2  ≡  (1[*0:$] ##1 s1 ##1 1[*0:$]) intersect s2
    //
    //   S6   t : 0 1 2 3 4 5        S7   t : 0 1 2 3 4
    //        a : 1 . . . . .             a : 1 . . . .
    //        b : . . 1 1 . .             b : . . . 1 1
    //        c : . . . . . 1             c : . . 1 . .
    //
    //   c[->1] 구간 : S6 = t1~t5 (b,b 가 안에 있음 → 1) / S7 = t1~t2 (b,b 가 구간 밖 → 0)
    //--------------------------------------------------------------------------
    property p_within(en);
        @(posedge clk) (en && a) ##1 (b[*2] within c[->1]);
    endproperty

    c_within_ok : cover property (p_within(sc == 6))  hit[H_WITHIN_OK]++;   // 1
    c_within_ng : cover property (p_within(sc == 7))  hit[H_WITHIN_NG]++;   // 0

    //--------------------------------------------------------------------------
    // A-6. intersect : 두 sequence 가 같은 사이클에 시작하고 같은 사이클에 끝나야 한다
    //      → 길이 제한으로 자주 쓴다 : (b[->2] intersect 1'b1[*3]) = "b 두 번이 정확히 3 사이클 안에"
    //
    //   S8   t : 0 1 2 3 4          S9   t : 0 1 2 3 4 5
    //        a : 1 . . . .               a : 1 . . . . .
    //        b : . . 1 1 .               b : . . 1 . 1 .
    //        c : . . . . 1               c : . . . . . 1
    //
    //   b[->2] 길이 : S8 = t1~t3 (3) → 1 / S9 = t1~t4 (4) → 0
    //   (참고) b[->2] intersect 1'b1[*1:3] 처럼 범위를 주면 "3 사이클 이내"
    //--------------------------------------------------------------------------
    property p_isect(en);
        @(posedge clk) (en && a) ##1 (b[->2] intersect 1'b1[*3]) ##1 c;
    endproperty

    c_isect_ok : cover property (p_isect(sc == 8))  hit[H_ISECT_OK]++;   // 1
    c_isect_ng : cover property (p_isect(sc == 9))  hit[H_ISECT_NG]++;   // 0

    //--------------------------------------------------------------------------
    // A-7. and / or
    //   and : 둘 다 매치 (같은 시점 시작, 끝은 늦게 끝나는 쪽) / or : 하나라도 매치
    //
    //   S10  t : 0 1 2              S11  t : 0 1 2
    //        a : 1 . .                   a : 1 . .
    //        b : . 1 .                   b : . 1 .
    //        c : . . .                   c : . . 1
    //
    //   intersect 와의 차이 : and 는 끝나는 시점이 달라도 된다 (t1 과 t2).
    //--------------------------------------------------------------------------
    c_and_ng : cover property (@(posedge clk) ((sc == 10 && a) ##1 b) and ((sc == 10 && a) ##2 c))
                   hit[H_AND_NG]++;   // 0
    c_or     : cover property (@(posedge clk) ((sc == 10 && a) ##1 b) or  ((sc == 10 && a) ##2 c))
                   hit[H_OR]++;       // 1
    c_and_ok : cover property (@(posedge clk) ((sc == 11 && a) ##1 b) and ((sc == 11 && a) ##2 c))
                   hit[H_AND_OK]++;   // 1

    //--------------------------------------------------------------------------
    // A-8. first_match : antecedent 가 여러 번 매치될 때의 함정
    //
    //   S12  t : 0 1 2 3 4
    //        a : 1 . . . .
    //        b : . 1 . 1 .
    //        c : . . 1 . .
    //
    //   (a ##[1:4] b) |-> ##1 c
    //     → antecedent 매치 2 개 (t1, t3). |-> 는 "모든" 매치에 대해 consequent 를 요구한다.
    //       t1 → c@t2 OK, t3 → c@t4 없음 → 실패 1 번          (의도 : "처음 b 다음에 c")
    //   first_match(a ##[1:4] b) |-> ##1 c
    //     → t1 매치만 남음 → 통과 (실패 0)
    //
    //   이 두 assertion 은 "일부러" 실패를 세는 데모라서 else 블록에서 조용히 카운트만 한다.
    //--------------------------------------------------------------------------
    a_multi : assert property (@(posedge clk) ((sc == 12 && a) ##[1:4] b) |-> ##1 c)
                  else fl[F_MULTI]++;   // 1 (의도된 실패)
    a_first : assert property (@(posedge clk) first_match((sc == 12 && a) ##[1:4] b) |-> ##1 c)
                  else fl[F_FIRST]++;   // 0

    //--------------------------------------------------------------------------
    // A-9. not : "이 패턴이 일어나면 안 된다"
    //   not (a ##1 b) : a 다음 사이클에 b 가 오면 실패.  S1 에서는 안 옴(0), S2 에서는 옴(1).
    //   (나쁜 예) assert property (not a |=> b) — not 의 범위가 헷갈린다. 괄호로 범위를 명확히.
    //--------------------------------------------------------------------------
    a_not_s1 : assert property (@(posedge clk) not ((sc == 1 && a) ##1 b))  else fl[F_NOT_S1]++;  // 0
    a_not_s2 : assert property (@(posedge clk) not ((sc == 2 && a) ##1 b))  else fl[F_NOT_S2]++;  // 1

    //--------------------------------------------------------------------------
    // A-10. if / else property : 조건에 따라 다른 요구
    //   "a 가 올 때 d=1 이면 다음 사이클 b, d=0 이면 2 사이클 뒤 c"
    //
    //   S13  t : 0 1 2 3 4 5 6 7 8 9 10
    //        a : 1 . . . 1 . . . 1 . .
    //        d : 1 . . . . . . . 1 . .
    //        b : . 1 . . . . . . . . 1
    //        c : . . . . . . 1 . . . .
    //
    //   t0 : d=1 → b@t1 OK / t4 : d=0 → c@t6 OK / t8 : d=1 → b@t9 없음 → 실패 1
    //--------------------------------------------------------------------------
    a_ifelse : assert property (@(posedge clk) (sc == 13 && a) |-> if (d) (##1 b) else (##2 c))
                   else fl[F_IFELSE]++;   // 1 (의도된 실패)

    //--------------------------------------------------------------------------
    // (참고) 멀티 클럭 / always / s_eventually — 문법만
    //
    //   멀티 클럭 : 클럭이 바뀌는 지점에 ##1 또는 |=> 를 써서 "다음 clk2 에지" 로 넘어간다.
    //     assert property (@(posedge clk_a) req |=> @(posedge clk_b) ack_sync[->1]);
    //     - CDC 경로를 assertion 으로 기술할 때 쓰지만, 툴 지원과 의미가 까다롭다.
    //       실무에서는 각 도메인 안에서 single-clock assertion 으로 나눠 쓰는 편이 안전.
    //   always : property 안에서 "이후 계속" (assert 는 이미 매 사이클 시도라서 보통 필요 없음)
    //     assert property (@(posedge clk) $rose(init_done) |-> always !err);
    //   s_eventually : 언젠가 반드시 (strong). 시뮬 종료까지 안 오면 실패. formal 의 liveness 용.
    //     assert property (@(posedge clk) req |-> s_eventually ack);
    //   → 시뮬에서는 ##[0:N] 같은 상한 있는 형태를 권장 (3 절 p_live 참고).
    //--------------------------------------------------------------------------

    //==========================================================================
    // Part B : local variable 로 데이터 무결성 (pipe_nobp, 지연 LAT=3)
    //
    //   (lat_vi, v = lat_di) : lat_vi 가 1 인 사이클에 그 사이클의 데이터를 v 에 저장.
    //                          → 시도(attempt) 마다 v 가 따로 있다 (매 사이클 새 attempt 가 생겨도 안 섞임)
    //   ##LAT (lat_vo && lat_do == v) : LAT 사이클 뒤 같은 데이터가 나와야 한다.
    //
    //   (나쁜 예) 모듈 변수 하나에 저장해서 비교 → 연속으로 들어오면 덮어써져서 틀린다.
    //            local variable 은 attempt 별 저장소라 파이프라인에 몇 개가 떠 있어도 정확하다.
    //
    //   자극 : i = 0..29, valid = (i % 3 != 0) → valid 20 개, data = 8'h10 + i (모두 다름)
    //   ##(LAT-1) 로 일부러 틀린 지연을 주면 20 번 모두 실패한다.
    //==========================================================================
    logic             lat_vi = 1'b0;
    logic [WIDTH-1:0] lat_di = '0;
    logic             lat_vo;
    logic [WIDTH-1:0] lat_do;

    pipe_nobp #(
        .WIDTH  (WIDTH),
        .STAGES (LAT  )
    ) u_pipe_lat (
    /*  input   */  .iCLK   (clk   ),
    /*  input   */  .iRST_N (rst_n ),
    /*  input   */  .iVALID (lat_vi),
    /*  input   */  .iDATA  (lat_di),
    /*  output  */  .oVALID (lat_vo),
    /*  output  */  .oDATA  (lat_do)
    );

    // property 안의 local variable
    property p_lat;
        logic [WIDTH-1:0] v;
        @(posedge clk) disable iff (!rst_n)
        (lat_vi, v = lat_di) |-> ##LAT (lat_vo && lat_do == v);
    endproperty

    property p_lat_bad;
        logic [WIDTH-1:0] v;
        @(posedge clk) disable iff (!rst_n)
        (lat_vi, v = lat_di) |-> ##(LAT-1) (lat_vo && lat_do == v);
    endproperty

    // sequence 안의 local variable (cover 용) : 매치 횟수 = 정상 통과한 데이터 수
    sequence s_lat_cap;
        logic [WIDTH-1:0] v;
        (lat_vi, v = lat_di) ##LAT (lat_vo && lat_do == v);
    endsequence

    a_lat_ok  : assert property (p_lat)     else fl[F_LAT_OK]++;    // 0
    a_lat_bad : assert property (p_lat_bad) else fl[F_LAT_BAD]++;   // 20 (의도된 실패)
    c_lat_seq : cover  property (@(posedge clk) disable iff (!rst_n) s_lat_cap)
                    hit[H_LAT_SEQ]++;                               // 20

    //==========================================================================
    // Part C/D : pipe_stage (dut) + bind 된 vr_checker 2 개 + scoreboard
    //==========================================================================
    logic             up_valid = 1'b0;
    logic [WIDTH-1:0] up_data  = '0;
    logic             up_ready;
    logic             dn_valid;
    logic [WIDTH-1:0] dn_data;
    logic             dn_ready = 1'b1;

    pipe_stage #(
        .WIDTH (WIDTH)
    ) dut (
    /*  input   */  .iCLK   (clk     ),
    /*  input   */  .iRST_N (rst_n   ),
    /*  input   */  .iVALID (up_valid),
    /*  input   */  .iDATA  (up_data ),
    /*  output  */  .oREADY (up_ready),
    /*  output  */  .oVALID (dn_valid),
    /*  output  */  .oDATA  (dn_data ),
    /*  input   */  .iREADY (dn_ready)
    );

    // scoreboard : 입력에서 받아진 데이터 순서 = 출력 순서
    logic [WIDTH-1:0] exp_q [$];
    logic [WIDTH-1:0] exp_v;
    int               sb_err = 0;
    int               sb_chk = 0;

    always @(posedge clk) begin
        if (rst_n) begin
            // 출력 쪽 먼저 : 출력 데이터는 이번 에지 입력보다 먼저 들어간 것
            if (dn_valid && dn_ready) begin
                sb_chk++;
                if (exp_q.size() == 0) begin
                    sb_err++;
                    $display("[ex5_3] SB ERROR 예상 없는 출력 %h", dn_data);
                end else begin
                    exp_v = exp_q.pop_front();
                    if (dn_data !== exp_v) begin
                        sb_err++;
                        $display("[ex5_3] SB ERROR exp=%h got=%h", exp_v, dn_data);
                    end
                end
            end
            if (up_valid && up_ready) exp_q.push_back(up_data);
        end
    end

    //==========================================================================
    // 자극 task
    //==========================================================================
    // 한 번 호출 = 신호 설정 후 다음 negedge 까지 = 정확히 1 사이클
    task automatic cyc(input int s, input logic va, input logic vb, input logic vc, input logic vd);
        sc = s;
        a  = va;
        b  = vb;
        c  = vc;
        d  = vd;
        @(negedge clk);
    endtask

    task automatic idle(input int n);
        repeat (n) cyc(0, 1'b0, 1'b0, 1'b0, 1'b0);
    endtask

    // 규칙을 지키는 랜덤 producer : n_tx 개가 "받아질" 때까지
    //   valid 는 받아진 뒤에만 내리고(또는 바로 다음 것을 올리고), 대기 중 data 는 그대로.
    logic [WIDTH-1:0] data_seq = '0;
    logic             acc;

    task automatic produce(input int n_tx);
        int sent = 0;                       // automatic task → 선언 초기화 OK
        while (sent < n_tx) begin
            // negedge : 이번 사이클 입력 결정
            if (!up_valid && ($urandom_range(99, 0) < 60)) begin
                up_valid = 1'b1;
                up_data  = data_seq;
                data_seq = data_seq + 1'b1;
            end
            dn_ready = ($urandom_range(99, 0) < 70);
            @(posedge clk);
            acc = up_valid && up_ready;     // posedge 의 active 영역 → DUT NBA 전 값 (에지 직전)
            @(negedge clk);
            if (acc) begin
                sent++;
                up_valid = 1'b0;            // 다음 루프에서 곧바로 새 valid 를 올릴 수 있다
            end
        end
    endtask

    //==========================================================================
    // 메인 시퀀스
    //==========================================================================
    int err_cnt = 0;
    int chk_cnt = 0;

    initial begin
        rst_n = 1'b0;
        repeat (3) @(posedge clk);
        @(negedge clk) rst_n = 1'b1;
        idle(2);

        //----------------------------------------------------------------------
        // Part A : 시나리오 S1 ~ S13 (각 시나리오 사이 idle 4)
        //                  sc  a  b  c  d
        //----------------------------------------------------------------------
        // S1
        cyc(1, 1, 0, 0, 0); cyc(1, 0, 0, 0, 0); cyc(1, 0, 1, 0, 0); cyc(1, 0, 0, 0, 0);
        idle(4);
        // S2
        cyc(2, 1, 0, 0, 0); cyc(2, 0, 1, 0, 0); cyc(2, 0, 1, 0, 0); cyc(2, 0, 1, 0, 0);
        cyc(2, 0, 0, 1, 0);
        idle(4);
        // S3
        cyc(3, 1, 0, 0, 0); cyc(3, 0, 1, 0, 0); cyc(3, 0, 0, 0, 0); cyc(3, 0, 1, 0, 0);
        cyc(3, 0, 0, 0, 0); cyc(3, 0, 0, 0, 0); cyc(3, 0, 0, 1, 0);
        idle(4);
        // S4 (d 유지)
        cyc(4, 1, 0, 0, 0); cyc(4, 0, 0, 0, 1); cyc(4, 0, 1, 0, 1); cyc(4, 0, 0, 0, 1);
        cyc(4, 0, 1, 0, 1); cyc(4, 0, 0, 1, 0);
        idle(4);
        // S5 (t3 에서 d 빠짐)
        cyc(5, 1, 0, 0, 0); cyc(5, 0, 0, 0, 1); cyc(5, 0, 1, 0, 1); cyc(5, 0, 0, 0, 0);
        cyc(5, 0, 1, 0, 1); cyc(5, 0, 0, 1, 0);
        idle(4);
        // S6
        cyc(6, 1, 0, 0, 0); cyc(6, 0, 0, 0, 0); cyc(6, 0, 1, 0, 0); cyc(6, 0, 1, 0, 0);
        cyc(6, 0, 0, 0, 0); cyc(6, 0, 0, 1, 0);
        idle(4);
        // S7
        cyc(7, 1, 0, 0, 0); cyc(7, 0, 0, 0, 0); cyc(7, 0, 0, 1, 0); cyc(7, 0, 1, 0, 0);
        cyc(7, 0, 1, 0, 0);
        idle(4);
        // S8
        cyc(8, 1, 0, 0, 0); cyc(8, 0, 0, 0, 0); cyc(8, 0, 1, 0, 0); cyc(8, 0, 1, 0, 0);
        cyc(8, 0, 0, 1, 0);
        idle(4);
        // S9
        cyc(9, 1, 0, 0, 0); cyc(9, 0, 0, 0, 0); cyc(9, 0, 1, 0, 0); cyc(9, 0, 0, 0, 0);
        cyc(9, 0, 1, 0, 0); cyc(9, 0, 0, 1, 0);
        idle(4);
        // S10
        cyc(10, 1, 0, 0, 0); cyc(10, 0, 1, 0, 0); cyc(10, 0, 0, 0, 0);
        idle(4);
        // S11
        cyc(11, 1, 0, 0, 0); cyc(11, 0, 1, 0, 0); cyc(11, 0, 0, 1, 0);
        idle(4);
        // S12
        cyc(12, 1, 0, 0, 0); cyc(12, 0, 1, 0, 0); cyc(12, 0, 0, 1, 0); cyc(12, 0, 1, 0, 0);
        cyc(12, 0, 0, 0, 0);
        idle(4);
        // S13
        cyc(13, 1, 0, 0, 1); cyc(13, 0, 1, 0, 0); cyc(13, 0, 0, 0, 0); cyc(13, 0, 0, 0, 0);
        cyc(13, 1, 0, 0, 0); cyc(13, 0, 0, 0, 0); cyc(13, 0, 0, 1, 0); cyc(13, 0, 0, 0, 0);
        cyc(13, 1, 0, 0, 1); cyc(13, 0, 0, 0, 0); cyc(13, 0, 1, 0, 0); cyc(13, 0, 0, 0, 0);
        idle(6);

        //----------------------------------------------------------------------
        // Part B : 고정 지연 파이프 (30 사이클 + 비우기 6 사이클)
        //----------------------------------------------------------------------
        for (int i = 0; i < 30; i++) begin
            lat_vi = (i % 3 != 0);
            lat_di = WIDTH'(8'h10 + i);
            @(negedge clk);
        end
        lat_vi = 1'b0;
        repeat (6) @(negedge clk);

        //----------------------------------------------------------------------
        // Part C : 규칙을 지키는 랜덤 핸드셰이크 200 개 → 비우기
        //----------------------------------------------------------------------
        produce(200);
        dn_ready = 1'b1;
        repeat (4) @(negedge clk);

        //----------------------------------------------------------------------
        // Part D : 규칙 위반 주입 (stage 는 비어 있고 up_valid=0 인 상태에서 시작)
        //
        //   negedge 설정               posedge  oREADY  결과
        //   ------------------------   -------  ------  -------------------------------------
        //   n0 : dn_rdy=0, v=1, E0     P0       1       E0 받아짐 → stage 가 참 (valid_q=1)
        //   n1 : v=1, E1 (새 데이터)   P1       0       대기 시작 (attempt)
        //   n2 : E2 ★ 데이터 바꿈      P2       0       a_data_stable 실패 1
        //   n3 : v=0 ★ valid 내림      P3       0       a_valid_stable 실패 1
        //   n4 : dn_rdy=1              P4       1       E0 출력 (scoreboard OK)
        //   → u_chk_up : vstable 1, dstable 1 / u_chk_dn : 0 (stage 자체는 규칙을 지킴)
        //   → 로그에 $error 2 줄이 찍히는 것이 정상
        //----------------------------------------------------------------------
        dn_ready = 1'b0; up_valid = 1'b1; up_data = 8'hE0; @(negedge clk);
        up_data  = 8'hE1;                                  @(negedge clk);
        up_data  = 8'hE2;                                  @(negedge clk);
        up_valid = 1'b0;                                   @(negedge clk);
        dn_ready = 1'b1;                                   @(negedge clk);
        repeat (4) @(negedge clk);

        //----------------------------------------------------------------------
        // 결과
        //----------------------------------------------------------------------
        $display("---- cover hit (기대값과 비교) ----");
        for (int i = 0; i < NH; i++) begin
            chk_cnt++;
            $display("  %s : %0d (exp %0d)", hname[i], hit[i], exp_hit[i]);
            if (hit[i] != exp_hit[i]) err_cnt++;
        end
        $display("---- assert fail (일부는 의도된 실패) ----");
        for (int i = 0; i < NF; i++) begin
            chk_cnt++;
            $display("  %s : %0d (exp %0d)", fname[i], fl[i], exp_fl[i]);
            if (fl[i] != exp_fl[i]) err_cnt++;
        end

        $display("---- bind checker ----");
        $display("  up : vstable=%0d dstable=%0d known=%0d live=%0d xfer=%0d stall_xfer=%0d",
                 dut.u_chk_up.n_fail_vstable, dut.u_chk_up.n_fail_dstable,
                 dut.u_chk_up.n_fail_known,   dut.u_chk_up.n_fail_live,
                 dut.u_chk_up.n_xfer,         dut.u_chk_up.n_stall_xfer);
        $display("  dn : vstable=%0d dstable=%0d known=%0d live=%0d xfer=%0d stall_xfer=%0d",
                 dut.u_chk_dn.n_fail_vstable, dut.u_chk_dn.n_fail_dstable,
                 dut.u_chk_dn.n_fail_known,   dut.u_chk_dn.n_fail_live,
                 dut.u_chk_dn.n_xfer,         dut.u_chk_dn.n_stall_xfer);
        //   up : vstable=1 dstable=1 known=0 live=0 xfer=(201 = 200 + E0) stall_xfer=(seed 에 따라 다름)
        //   dn : vstable=0 dstable=0 known=0 live=0 xfer=201                stall_xfer=(seed 에 따라 다름)
        chk_cnt += 8;
        if (dut.u_chk_up.n_fail_vstable != 1) err_cnt++;
        if (dut.u_chk_up.n_fail_dstable != 1) err_cnt++;
        if (dut.u_chk_up.n_fail_known   != 0) err_cnt++;
        if (dut.u_chk_up.n_fail_live    != 0) err_cnt++;
        if (dut.u_chk_dn.n_fail_vstable != 0) err_cnt++;
        if (dut.u_chk_dn.n_fail_dstable != 0) err_cnt++;
        if (dut.u_chk_dn.n_fail_known   != 0) err_cnt++;
        if (dut.u_chk_dn.n_fail_live    != 0) err_cnt++;

        $display("---- scoreboard : transfers=%0d errors=%0d left=%0d ----", sb_chk, sb_err, exp_q.size());
        //   transfers=201 errors=0 left=0
        chk_cnt++;
        if (sb_err != 0 || exp_q.size() != 0 || sb_chk != 201) err_cnt++;

        if (err_cnt == 0) $display("[ex5_3] PASS  checks=%0d", chk_cnt);       // [ex5_3] PASS  checks=34
        else              $display("[ex5_3] FAIL  errors=%0d checks=%0d", err_cnt, chk_cnt);
        $finish;
    end

    initial begin
        $dumpfile("ex5_3.vcd");
        $dumpvars(0, ex5_3);
    end

    initial begin
        #200us;
        $display("[ex5_3] TIMEOUT");
        $finish;
    end

endmodule

//------------------------------------------------------------------------------
// (정리) 자주 하는 실수
//   1. ## 와 throughout/within/intersect 의 우선순위 → 항상 괄호
//   2. |-> 의 antecedent 가 여러 번 매치 → 의도가 "첫 번째" 면 first_match 또는 [->1]
//   3. [->n] 과 [=n] 혼동 → "바로 다음" 이면 goto, "언젠가" 면 비연속
//   4. vacuous pass 를 통과로 착각 → assert 마다 같은 조건의 cover 를 둔다
//   5. $past(ptr) + 1 의 폭 → 비교 상대 폭으로 잘리지 않으면 wrap 에서 틀린다 (5-4 참고)
//   6. disable iff 누락 → 리셋 중 X 때문에 가짜 실패가 쏟아진다
//------------------------------------------------------------------------------
