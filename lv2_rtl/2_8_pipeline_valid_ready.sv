//==============================================================================
// 파일 : 2_8_pipeline_valid_ready.sv
// 주제 : [Lv.2 / 2-8] 파이프라인과 valid/ready 핸드셰이크
// 실행 : xrun -sv 2_8_pipeline_valid_ready.sv -top ex2_8
//------------------------------------------------------------------------------
// 핵심 요약
//   - 전송(transfer)은 posedge 에서 valid && ready 가 둘 다 1 일 때 "한 번" 일어난다.
//   - 규칙 1 : valid 는 ready 에 조합적으로 의존하면 안 된다 (조합 루프 / 데드락).
//   - 규칙 2 : valid 를 한 번 올리면 받아질 때까지 valid=1, data 를 그대로 유지한다.
//   - backpressure 가 없으면 valid 만 시프트하면 끝 (pipe_nobp).
//   - backpressure 가 있으면 ready = !valid_q || ready_in (pipe_stage)
//       → ready 가 조합으로 뒤에서 앞으로 줄줄이 이어져 타이밍이 나빠진다.
//   - skid buffer(2-entry) 는 ready 를 플롭에서 바로 내서 그 조합 경로를 끊는다.
//==============================================================================
`timescale 1ns/1ps


//------------------------------------------------------------------------------
// 1. 핸드셰이크 규칙
//
//    송신측(producer)            수신측(consumer)
//      oVALID  ───────────────▶  iVALID
//      oDATA   ───────────────▶  iDATA
//      iREADY  ◀───────────────  oREADY
//
//    전송 조건 : posedge 시점에 valid == 1 && ready == 1
//
//    edge    :   e0    e1    e2    e3    e4
//    valid   :   1     1     1     1     0
//    data    :   D0    D0    D0    D1    -
//    ready   :   0     0     1     1     x
//    전송    :   -     -     D0    D1    -
//
//    - e0, e1 : valid=1 이지만 ready=0 → 전송 없음. 송신측은 D0 를 계속 들고 있어야 함 (규칙 2)
//    - e2     : 둘 다 1 → D0 전송. 다음 사이클에 송신측은 다음 데이터(D1)를 내도 된다
//    - e3     : D1 전송 (연속 전송 = 사이클당 1개 = 최대 처리량)
//    - valid=0 일 때 ready 값은 상관없다 (x)
//
//    ready 는 valid 를 보고 결정해도 된다 (ready 가 valid 에 의존하는 것은 허용).
//    반대로 valid 가 ready 를 보고 결정되면 안 된다.
//
//    나쁜 예 1 (규칙 1 위반) — 송신측
//      assign oVALID = have_data && iREADY;   // "받아줄 때만 내놓겠다"
//      → 수신측이 assign oREADY = iVALID && ... 로 만들면
//        valid → ready → valid 조합 루프가 생긴다. 양쪽이 서로 먼저 1 을 기다리면 데드락.
//
//    나쁜 예 2 (규칙 2 위반) — 송신측
//      if (!iREADY) oVALID <= 1'b0;           // 안 받아주니 포기하고 내림
//      if (!iREADY) oDATA  <= next_data;      // 기다리는 중에 데이터를 바꿈
//      → 수신측이 "언제" 받았는지와 상관없이 데이터가 사라지거나 바뀐다 (데이터 손실).
//      AXI 스펙도 같은 규칙을 요구한다 (VALID 는 handshake 전까지 deassert 금지).
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 2. backpressure 없는 파이프라인 : valid 를 데이터와 함께 시프트
//    - 뒷단이 "항상 받는다" 가 보장될 때만 쓴다 (예 : 고정 지연 연산기, DSP 체인)
//    - ready 가 없으니 타이밍 문제가 전혀 없고 면적도 최소
//    - 데이터 레지스터는 valid 일 때만 갱신 → 쓸데없는 토글 감소 (전력)
//    - 뒷단이 멈출 수 있는데 이걸 쓰면 데이터가 그냥 밀려나 사라진다
//
//      cycle   :  0   1   2   3   4
//      iVALID  :  1   0   1   0   0
//      vld[0]  :  0   1   0   1   0
//      oVALID  :  0   0   1   0   1      (STAGES=2 → 2 사이클 뒤에 같은 패턴이 나옴)
//------------------------------------------------------------------------------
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

//  (참고) 실무에서는 데이터 레지스터에 리셋을 빼기도 한다 (valid 만 리셋하면 기능상 충분,
//         리셋 배선·면적 절약). 이 폴더는 "모든 레지스터 리셋" 규칙이라 넣었다.


//------------------------------------------------------------------------------
// 3. backpressure 있는 파이프라인 단 (1-entry)
//
//    oREADY = !valid_q || iREADY
//      - valid_q == 0 : 내 레지스터가 비었다 → 무조건 받을 수 있음
//      - iREADY  == 1 : 내 값이 이번 에지에 뒷단으로 나간다 → 빈 자리에 새 값을 받음
//
//      cycle    :  0   1   2   3   4   5
//      iVALID   :  1   1   1   1   0   0
//      iDATA    :  A   B   B   B   -   -      (B 는 받아질 때까지 유지 — 규칙 2)
//      oREADY   :  1   0   0   1   1   1
//      valid_q  :  0   1   1   1   1   0
//      data_q   :  -   A   A   A   B   -
//      iREADY   :  1   0   0   1   1   1
//      in  전송 :  A   .   .   B   .   .
//      out 전송 :  .   .   .   A   B   .
//
//    장점 : 사이클당 1개 처리량 유지, 레지스터 1 개뿐
//    문제 : oREADY 가 iREADY 에 "조합"으로 연결된다.
//           N 단을 이으면 맨 끝 consumer 의 ready 가 N 단의 AND/OR 를 거쳐
//           맨 앞 producer 까지 한 사이클 안에 도착해야 한다.
//
//      producer ◀─ready── st0 ◀─ready── st1 ◀─ready── st2 ◀─ready── consumer
//                (OR)            (OR)            (OR)
//      → ready 경로 지연 ≈ N × (OR 게이트 + 배선). 단 수가 늘수록 Fmax 가 떨어진다.
//      → 해결 : 중간중간 skid buffer 를 넣어 ready 경로를 끊는다 (4 절).
//------------------------------------------------------------------------------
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
        // oREADY == 0 (꽉 찼고 뒷단도 안 받음) → 그대로 유지 = 규칙 2 를 자동으로 지킴
    end

    assign oVALID = valid_q;                // valid 는 플롭 출력 → ready 와 무관 (규칙 1)
    assign oDATA  = data_q;
endmodule


//------------------------------------------------------------------------------
// 4. skid buffer (2-entry, ready 완전 레지스터화)
//
//    아이디어 : oREADY 를 "이번 사이클의 iREADY" 가 아니라 "내 상태(플롭)" 로만 만든다.
//      oREADY = !skid_valid       (플롭 출력 + 인버터, iREADY 와 조합 경로 없음)
//
//    그런데 oREADY=1 을 낸 사이클에 뒷단이 iREADY=0 으로 막으면?
//      → 앞단은 이미 데이터를 보냈다 (전송 성립). 받아 둘 자리가 하나 더 필요하다.
//      → 그 여분 자리가 skid 레지스터 ("미끄러져 들어온" 데이터를 받아 줌)
//
//    구조 :  iDATA ──┬────────────────▶ [ main (oVALID/oDATA) ] ──▶ oDATA
//                    └─▶ [ skid ] ──────▲
//
//      cycle    :  0   1   2   3   4   5   6
//      iVALID   :  1   1   1   1   1   0   0
//      iDATA    :  A   B   C   C   C   -   -
//      oREADY   :  1   1   0   0   1   1   1     (= !skid_valid)
//      in  전송 :  A   B   .   .   C   .   .
//      skid     :  -   -   B   B   -   -   -
//      oVALID   :  0   1   1   1   1   1   0
//      oDATA    :  -   A   A   A   B   C   -
//      iREADY   :  1   0   0   1   1   1   1
//      out 전송 :  .   .   .   A   B   C   .
//
//      (cycle N 의 값으로 cycle N 끝의 posedge 에서 전송이 일어난다)
//      - cycle 1 : main 에 A 가 있고 iREADY=0 인데 B 가 들어옴 → B 는 skid 로
//      - cycle 2 : skid 가 찼으니 oREADY=0 (한 사이클 늦게 반응 — 그래서 skid 가 필요)
//      - cycle 3 : A 가 나가고 skid 의 B 가 main 으로 이동
//
//    특성 : 처리량 사이클당 1개 유지, 레지스터 2 배, ready 타이밍이 깨끗함
//           (AXI 레지스터 슬라이스의 "full" 모드가 이 구조다)
//------------------------------------------------------------------------------
module skid_buffer #(
    parameter int WIDTH = 8
) (
    input  logic             iCLK,
    input  logic             iRST_N,
    input  logic             iVALID,
    input  logic [WIDTH-1:0] iDATA,
    output logic             oREADY,
    output logic             oVALID,
    output logic [WIDTH-1:0] oDATA,
    input  logic             iREADY
);
    logic             skid_valid;
    logic [WIDTH-1:0] skid_data;
    logic             in_fire;

    assign oREADY = !skid_valid;            // ★ iREADY 가 들어가지 않는다

    always_comb begin
        in_fire = iVALID && oREADY;         // 앞단 → 나 전송 성립
    end

    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) begin
            oVALID     <= 1'b0;
            oDATA      <= '0;
            skid_valid <= 1'b0;
            skid_data  <= '0;
        end else begin
            if (!oVALID || iREADY) begin
                // main 이 비었거나 이번 에지에 뒷단으로 나감 → main 을 새로 채울 수 있음
                if (skid_valid) begin
                    oVALID     <= 1'b1;         // skid 에 있던 값이 먼저 (순서 유지)
                    oDATA      <= skid_data;
                    skid_valid <= 1'b0;         // skid_valid=1 이면 oREADY=0 → in_fire=0
                end else begin
                    oVALID <= in_fire;
                    if (in_fire) oDATA <= iDATA;
                end
            end else if (in_fire) begin
                // main 이 막혀 있는데 입력이 들어옴 → skid 에 보관
                skid_valid <= 1'b1;
                skid_data  <= iDATA;
            end
        end
    end
    // 불변식 : skid_valid == 1 이면 항상 oVALID == 1 (skid 는 main 이 막혔을 때만 찬다)
endmodule


//------------------------------------------------------------------------------
// 5. 2단 파이프라인 : pipe_stage → (+1 연산) → skid_buffer
//    - 1단 출력에 조합 연산(+1)을 붙이고 2단에서 다시 레지스터로 받는다.
//    - 1단 data 는 받아질 때까지 고정 → +1 결과도 고정 → 규칙 2 유지
//    - 2단이 skid 라서 s1_ready 는 플롭 출력. 1단의 oREADY 조합 경로는
//      "skid 플롭 → OR 1개 → producer" 로 짧게 끝난다 (consumer 의 ready 는 끊김).
//
//      producer ─▶ [u_st0 pipe_stage] ─s0─▶ (+1) ─▶ [u_st1 skid_buffer] ─▶ consumer
//      지연 : 최소 2 사이클 (막힘이 없으면 입력 전송 후 2 번째 에지에 출력 전송 가능)
//
//    방식 비교
//      | 방식        | 레지스터   | ready 조합 경로      | 처리량      | 용도                 |
//      |-------------|-----------|----------------------|-------------|----------------------|
//      | pipe_nobp   | 1 x 단수  | 없음 (ready 자체 없음) | 1/cycle     | 멈추지 않는 데이터패스 |
//      | pipe_stage  | 1 x 단수  | 단마다 누적          | 1/cycle     | 단 수가 적을 때        |
//      | skid_buffer | 2 x 단수  | 없음 (끊김)          | 1/cycle     | 긴 체인, 모듈 경계     |
//    추천 : 모듈 경계(입출력)는 skid, 내부 짧은 구간은 pipe_stage 로 섞어 쓴다.
//------------------------------------------------------------------------------
module pipe2 #(
    parameter int WIDTH = 8
) (
    input  logic             iCLK,
    input  logic             iRST_N,
    input  logic             iVALID,
    input  logic [WIDTH-1:0] iDATA,
    output logic             oREADY,
    output logic             oVALID,
    output logic [WIDTH-1:0] oDATA,
    input  logic             iREADY
);
    logic             s0_valid;
    logic [WIDTH-1:0] s0_data;
    logic             s1_ready;
    logic [WIDTH-1:0] s1_in_data;

    pipe_stage #(
        .WIDTH (WIDTH)
    ) u_st0 (
    /*  input   */  .iCLK   (iCLK    ),
    /*  input   */  .iRST_N (iRST_N  ),
    /*  input   */  .iVALID (iVALID  ),
    /*  input   */  .iDATA  (iDATA   ),
    /*  output  */  .oREADY (oREADY  ),
    /*  output  */  .oVALID (s0_valid),
    /*  output  */  .oDATA  (s0_data ),
    /*  input   */  .iREADY (s1_ready)
    );

    assign s1_in_data = s0_data + 1'b1;     // 파이프라인이 하는 "일" (WIDTH 비트로 wrap)

    skid_buffer #(
        .WIDTH (WIDTH)
    ) u_st1 (
    /*  input   */  .iCLK   (iCLK      ),
    /*  input   */  .iRST_N (iRST_N    ),
    /*  input   */  .iVALID (s0_valid  ),
    /*  input   */  .iDATA  (s1_in_data),
    /*  output  */  .oREADY (s1_ready  ),
    /*  output  */  .oVALID (oVALID    ),
    /*  output  */  .oDATA  (oDATA     ),
    /*  input   */  .iREADY (iREADY    )
    );
endmodule


//------------------------------------------------------------------------------
// 6. TB 하네스 (DUT 1 개 + producer + consumer + scoreboard)
//    MODE 0 : pipe_nobp (out_ready 항상 1)   MODE 1 : pipe_stage
//    MODE 2 : skid_buffer                     MODE 3 : pipe2 (출력 = 입력 + 1)
//
//    scoreboard : 입력 전송 시 기대값을 큐에 push, 출력 전송 시 pop 해서 비교
//      → 순서(in-order), 손실(큐에 남음), 중복(빈 큐에서 pop) 을 모두 잡는다.
//      (큐 [$] 는 TB 전용 문법이다. 자세한 건 Lv.3 에서 다룬다.)
//
//    race 방지
//      - 자극(valid/data/ready) 은 negedge 에서만 바꾼다.
//      - 전송 판정과 비교는 posedge 의 "에지 직전 값" 으로 한다 (1_8 과 같은 방식).
//      - producer 는 posedge 에서 기록한 last_in_fire 를 negedge 에서 읽는다 (시점이 다름).
//------------------------------------------------------------------------------
module vr_harness #(
    parameter int MODE      = 1,
    parameter int W         = 8,
    parameter int NUM_TX    = 200,
    parameter int VALID_PCT = 70,           // producer 가 새 데이터를 낼 확률 (%)
    parameter int READY_PCT = 50            // consumer 가 ready=1 을 낼 확률 (%)
) (
    input  logic iCLK,
    input  logic iRST_N,
    output logic oDONE,
    output int   oERR,
    output int   oCHK,
    output int   oXFER
);
    logic         in_valid;
    logic [W-1:0] in_data;
    logic         in_ready;
    logic         out_valid;
    logic [W-1:0] out_data;
    logic         out_ready;

    logic [W-1:0] exp_q [$];                // scoreboard 큐
    logic [W-1:0] exp_data;
    logic [W-1:0] out_hold_data = '0;
    bit           out_stall_d   = 1'b0;
    bit           last_in_fire  = 1'b0;
    int           gen_cnt  = 0;             // producer 가 만든 데이터 수
    int           sent_cnt = 0;             // 입력 전송 수
    int           recv_cnt = 0;             // 출력 전송 수
    int           err_cnt  = 0;
    int           chk_cnt  = 0;

    assign oERR  = err_cnt;
    assign oCHK  = chk_cnt;
    assign oXFER = recv_cnt;

    //==========================================================================
    // DUT 선택 (2-6 의 generate if)
    //==========================================================================
    generate
        if (MODE == 0) begin : g_nobp
            pipe_nobp #(
                .WIDTH  (W),
                .STAGES (2)
            ) dut (
            /*  input   */  .iCLK   (iCLK     ),
            /*  input   */  .iRST_N (iRST_N   ),
            /*  input   */  .iVALID (in_valid ),
            /*  input   */  .iDATA  (in_data  ),
            /*  output  */  .oVALID (out_valid),
            /*  output  */  .oDATA  (out_data )
            );
            assign in_ready = 1'b1;         // ready 가 없는 구조 → 항상 받음
        end else if (MODE == 1) begin : g_stage
            pipe_stage #(
                .WIDTH (W)
            ) dut (
            /*  input   */  .iCLK   (iCLK     ),
            /*  input   */  .iRST_N (iRST_N   ),
            /*  input   */  .iVALID (in_valid ),
            /*  input   */  .iDATA  (in_data  ),
            /*  output  */  .oREADY (in_ready ),
            /*  output  */  .oVALID (out_valid),
            /*  output  */  .oDATA  (out_data ),
            /*  input   */  .iREADY (out_ready)
            );
        end else if (MODE == 2) begin : g_skid
            skid_buffer #(
                .WIDTH (W)
            ) dut (
            /*  input   */  .iCLK   (iCLK     ),
            /*  input   */  .iRST_N (iRST_N   ),
            /*  input   */  .iVALID (in_valid ),
            /*  input   */  .iDATA  (in_data  ),
            /*  output  */  .oREADY (in_ready ),
            /*  output  */  .oVALID (out_valid),
            /*  output  */  .oDATA  (out_data ),
            /*  input   */  .iREADY (out_ready)
            );
        end else begin : g_pipe2
            pipe2 #(
                .WIDTH (W)
            ) dut (
            /*  input   */  .iCLK   (iCLK     ),
            /*  input   */  .iRST_N (iRST_N   ),
            /*  input   */  .iVALID (in_valid ),
            /*  input   */  .iDATA  (in_data  ),
            /*  output  */  .oREADY (in_ready ),
            /*  output  */  .oVALID (out_valid),
            /*  output  */  .oDATA  (out_data ),
            /*  input   */  .iREADY (out_ready)
            );
        end
    endgenerate

    // 기대값 모델 : pipe2 만 +1, 나머지는 그대로 통과
    function automatic logic [W-1:0] exp_of(input logic [W-1:0] d);
        if (MODE == 3) return d + 1'b1;
        else           return d;
    endfunction

    //==========================================================================
    // 자극 : negedge 에서 producer(valid/data) 와 consumer(ready) 를 랜덤 구동
    //==========================================================================
    initial begin
        in_valid  = 1'b0;
        in_data   = '0;
        out_ready = 1'b0;
        wait (iRST_N === 1'b1);
        forever begin
            @(negedge iCLK);
            // producer : 비어 있거나 직전 에지에서 받아졌을 때만 새 결정을 한다.
            //            아니면 valid/data 를 그대로 둔다 (규칙 2)
            if (!in_valid || last_in_fire) begin
                if (gen_cnt < NUM_TX && $urandom_range(99, 0) < VALID_PCT) begin
                    in_valid = 1'b1;
                    in_data  = W'($urandom);
                    gen_cnt++;
                end else begin
                    in_valid = 1'b0;
                end
            end
            // consumer : ready 는 매 사이클 마음대로 바꿔도 된다
            if (MODE == 0) out_ready = 1'b1;
            else           out_ready = ($urandom_range(99, 0) < READY_PCT);
        end
    end

    //==========================================================================
    // 체커 : posedge 에서 에지 직전 값으로 전송 판정
    //==========================================================================
    always @(posedge iCLK) begin
        if (iRST_N === 1'b1) begin
            // (a) DUT 출력쪽도 규칙 2 를 지키는가 : 막혔던 데이터가 유지되는가
            if (out_stall_d && (out_valid !== 1'b1 || out_data !== out_hold_data)) begin
                err_cnt++;
                $display("%t [MODE%0d] ERROR hold 규칙 위반 valid=%b data=%h (hold=%h)",
                         $time, MODE, out_valid, out_data, out_hold_data);
            end
            out_stall_d   = out_valid && !out_ready;
            out_hold_data = out_data;

            // (b) 출력 전송 → pop 후 비교 (push 보다 먼저 : 빈 큐 pop = 중복/유령 데이터)
            if (out_valid === 1'b1 && out_ready === 1'b1) begin
                chk_cnt++;
                recv_cnt++;
                if (exp_q.size() == 0) begin
                    err_cnt++;
                    $display("%t [MODE%0d] ERROR 기대하지 않은 출력 %h", $time, MODE, out_data);
                end else begin
                    exp_data = exp_q.pop_front();
                    if (out_data !== exp_data) begin
                        err_cnt++;
                        $display("%t [MODE%0d] ERROR out=%h exp=%h", $time, MODE, out_data, exp_data);
                    end
                end
            end

            // (c) 입력 전송 → 기대값 push
            last_in_fire = in_valid && in_ready;
            if (last_in_fire) begin
                exp_q.push_back(exp_of(in_data));
                sent_cnt++;
            end
        end
    end

    //==========================================================================
    // 종료 판정 : NUM_TX 개를 다 받고 몇 사이클 더 봐서 남은/추가 데이터 없는지
    //==========================================================================
    initial begin
        oDONE = 1'b0;
        wait (recv_cnt == NUM_TX);
        repeat (5) @(negedge iCLK);
        chk_cnt++;
        if (exp_q.size() != 0 || sent_cnt != NUM_TX || recv_cnt != NUM_TX) begin
            err_cnt++;
            $display("[MODE%0d] ERROR 손실/중복 sent=%0d recv=%0d left=%0d",
                     MODE, sent_cnt, recv_cnt, exp_q.size());
        end
        oDONE = 1'b1;
    end
endmodule


//------------------------------------------------------------------------------
// 7. TB top : 네 구조를 동시에 같은 클럭으로 검증
//------------------------------------------------------------------------------
module ex2_8;

    localparam int W      = 8;
    localparam int NUM_TX = 200;

    logic clk = 1'b0;
    logic rst_n;

    logic done0, done1, done2, done3;
    int   err0,  err1,  err2,  err3;
    int   chk0,  chk1,  chk2,  chk3;
    int   xfer0, xfer1, xfer2, xfer3;

    int   err_cnt = 0;
    int   chk_cnt = 0;

    //==========================================================================
    // 하네스 인스턴스 (MODE 별 1 개씩)
    //==========================================================================
    vr_harness #(
        .MODE      (0     ),
        .W         (W     ),
        .NUM_TX    (NUM_TX),
        .VALID_PCT (60    ),
        .READY_PCT (100   )
    ) u_h0 (
    /*  input   */  .iCLK   (clk  ),
    /*  input   */  .iRST_N (rst_n),
    /*  output  */  .oDONE  (done0),
    /*  output  */  .oERR   (err0 ),
    /*  output  */  .oCHK   (chk0 ),
    /*  output  */  .oXFER  (xfer0)
    );

    vr_harness #(
        .MODE      (1     ),
        .W         (W     ),
        .NUM_TX    (NUM_TX),
        .VALID_PCT (70    ),
        .READY_PCT (50    )
    ) u_h1 (
    /*  input   */  .iCLK   (clk  ),
    /*  input   */  .iRST_N (rst_n),
    /*  output  */  .oDONE  (done1),
    /*  output  */  .oERR   (err1 ),
    /*  output  */  .oCHK   (chk1 ),
    /*  output  */  .oXFER  (xfer1)
    );

    vr_harness #(
        .MODE      (2     ),
        .W         (W     ),
        .NUM_TX    (NUM_TX),
        .VALID_PCT (70    ),
        .READY_PCT (50    )
    ) u_h2 (
    /*  input   */  .iCLK   (clk  ),
    /*  input   */  .iRST_N (rst_n),
    /*  output  */  .oDONE  (done2),
    /*  output  */  .oERR   (err2 ),
    /*  output  */  .oCHK   (chk2 ),
    /*  output  */  .oXFER  (xfer2)
    );

    vr_harness #(
        .MODE      (3     ),
        .W         (W     ),
        .NUM_TX    (NUM_TX),
        .VALID_PCT (80    ),
        .READY_PCT (40    )
    ) u_h3 (
    /*  input   */  .iCLK   (clk  ),
    /*  input   */  .iRST_N (rst_n),
    /*  output  */  .oDONE  (done3),
    /*  output  */  .oERR   (err3 ),
    /*  output  */  .oCHK   (chk3 ),
    /*  output  */  .oXFER  (xfer3)
    );

    //==========================================================================
    // ① 클럭
    //==========================================================================
    always #5 clk = ~clk;

    //==========================================================================
    // ② 리셋 → 완료 대기 → 결과
    //==========================================================================
    initial begin
        rst_n = 1'b0;
        repeat (3) @(posedge clk);
        @(negedge clk) rst_n = 1'b1;

        wait (done0 && done1 && done2 && done3);

        $display("[ex2_8] MODE0 pipe_nobp   xfer=%0d checks=%0d errors=%0d", xfer0, chk0, err0); // xfer=200 checks=201 errors=0
        $display("[ex2_8] MODE1 pipe_stage  xfer=%0d checks=%0d errors=%0d", xfer1, chk1, err1); // xfer=200 checks=201 errors=0
        $display("[ex2_8] MODE2 skid_buffer xfer=%0d checks=%0d errors=%0d", xfer2, chk2, err2); // xfer=200 checks=201 errors=0
        $display("[ex2_8] MODE3 pipe2       xfer=%0d checks=%0d errors=%0d", xfer3, chk3, err3); // xfer=200 checks=201 errors=0

        err_cnt = err0 + err1 + err2 + err3;
        chk_cnt = chk0 + chk1 + chk2 + chk3;
        if (err_cnt == 0) $display("[ex2_8] PASS  checks=%0d", chk_cnt);                     // [ex2_8] PASS  checks=804
        else              $display("[ex2_8] FAIL  errors=%0d checks=%0d", err_cnt, chk_cnt);
        $finish;
    end

    initial begin
        $dumpfile("ex2_8.vcd");
        $dumpvars(0, ex2_8);
    end

    initial begin
        #200us;
        $display("[ex2_8] TIMEOUT");
        $finish;
    end

endmodule
