//==============================================================================
// 파일 : 2_10_sync_fifo.sv
// 주제 : [Lv.2 / 2-10] ★ 졸업 과제 : 파라미터화된 동기 FIFO (테스트벤치 제공)
// 실행 : xrun -sv 2_10_sync_fifo.sv -top ex2_10
//------------------------------------------------------------------------------
// 핵심 요약
//   - 포인터를 주소폭 + 1 비트로 만든다. 여분 MSB 가 "한 바퀴 더 돌았는가" 를 표시.
//       empty : wr_ptr == rd_ptr
//       full  : MSB 만 다르고 나머지(주소) 는 같음
//       count : wr_ptr - rd_ptr (모듈러 뺄셈이라 wrap 이 저절로 처리됨)
//   - full 일 때 write, empty 일 때 read 는 무시하고 에러 플래그를 1 사이클 올린다.
//   - 읽기 데이터는 레지스터 출력 : iRD_EN 다음 사이클에 oRD_DATA/oRD_VALID 가 나온다.
//     (FWFT/show-ahead 는 head 데이터가 미리 나와 있는 방식 — 3 절에서 비교)
//   - DEPTH 는 2 의 거듭제곱. 폭은 전부 $clog2(DEPTH) 에서 유도한다.
//==============================================================================
`timescale 1ns/1ps


//------------------------------------------------------------------------------
// 1. 포인터에 여분 MSB 를 두는 이유 (DEPTH=4, 주소 2비트, 포인터 3비트)
//
//      상태              wr_ptr   rd_ptr   주소 같음?  MSB 같음?   판정
//      ----------------  -------  -------  ----------  ----------  ------
//      리셋 직후         0_00     0_00     O           O           empty
//      2개 write         0_10     0_00     X           -           count=2
//      4개 write (꽉 참) 1_00     0_00     O           X           full
//      4개 read 후       1_00     1_00     O           O           empty
//
//    주소만 비교하면 "꽉 참" 과 "비었음" 이 둘 다 wr_addr == rd_addr 라서 구별할 수 없다.
//    MSB 1 비트를 더 두면 쓰기 포인터가 한 바퀴 앞섰는지(=full) 알 수 있다.
//    (다른 방법 : count 레지스터를 따로 두거나, 한 칸을 항상 비워 두는 방식 — 면적/용량 손해)
//
//    count = wr_ptr - rd_ptr  (AW+1 비트)
//      예 : wr_ptr=0_01, rd_ptr=1_11 (wr 이 wrap 해서 숫자가 더 작아 보임)
//           3'b001 - 3'b111 = 3'b010 = 2  ← 모듈러 연산이라 정답
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 2. 동시 read + write 정책 (이 설계)
//
//      | 상태     | wr | rd | 결과                                   | count      |
//      |----------|----|----|----------------------------------------|------------|
//      | empty    | 1  | 0  | write                                  | 0 → 1      |
//      | empty    | 0  | 1  | 무시, oUNDERFLOW=1                     | 0          |
//      | empty    | 1  | 1  | write 만, read 무시 (oUNDERFLOW=1)     | 0 → 1      |
//      | full     | 1  | 0  | 무시, oOVERFLOW=1                      | D          |
//      | full     | 0  | 1  | read                                   | D → D-1    |
//      | full     | 1  | 1  | read 만, write 무시 (oOVERFLOW=1)      | D → D-1    |
//      | 그 외    | 1  | 1  | 둘 다                                  | 유지       |
//
//    판단 근거 : wr_ok = iWR_EN && !full, rd_ok = iRD_EN && !empty 로 "에지 직전 상태" 만 본다.
//      → 판정 로직이 가장 짧고, 같은 주소를 같은 에지에 읽고 쓰는 경우가 원천적으로 없다
//        (empty 면 read 가 막히고, full 이면 write 가 막힘 → 둘 다 성립할 땐 주소가 다름)
//    다른 정책 : full 에서 rd 와 같이 오면 write 도 허용 (wr_ok = iWR_EN && (!full || iRD_EN))
//      → 처리량은 조금 좋아지지만 wr_ok 가 iRD_EN 에 조합으로 의존 + 같은 주소 read/write
//        동시 발생 → RAM 의 read-during-write 동작을 따져야 한다. 졸업 과제 범위 밖.
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 3. 레지스터 읽기 vs FWFT (First-Word Fall-Through, show-ahead)
//
//    (a) 레지스터 읽기 (이 설계) : 요청하면 다음 사이클에 데이터
//      cycle      :  0    1    2    3
//      iRD_EN     :  1    1    0    0
//      oRD_VALID  :  0    1    1    0
//      oRD_DATA   :  -    D0   D1   D1   (새 read 가 없으면 마지막 값 유지)
//
//    (b) FWFT : !empty 이면 oRD_DATA 에 head 가 "이미" 나와 있다. iRD_EN 은 "가져갔음(pop)" 신호.
//      cycle      :  0    1    2
//      empty      :  0    0    1
//      oRD_DATA   :  D0   D1   -
//      iRD_EN     :  1    1    0        → valid/ready 핸드셰이크와 똑같다
//                                          (valid = !empty, ready = iRD_EN) — 2-8 참고
//
//      | 방식   | 읽기 지연 | 출력 타이밍               | 면적                       |
//      |--------|-----------|---------------------------|----------------------------|
//      | 레지스터 | 1 사이클  | 플롭 출력 (깨끗함)         | 작음, BRAM 그대로 매핑      |
//      | FWFT   | 0 사이클  | RAM 읽기 경로가 출력까지   | 출력 레지스터/prefetch 추가 |
//    추천 : 기본은 레지스터 읽기. 스트리밍(valid/ready) 인터페이스가 필요할 때만 FWFT.
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 4. 동기 FIFO 본체
//------------------------------------------------------------------------------
module sync_fifo #(
    parameter int WIDTH    = 8,
    parameter int DEPTH    = 8,             // 2 의 거듭제곱, 2 이상
    parameter int AF_LEVEL = DEPTH - 2      // count >= AF_LEVEL 이면 almost full
) (
    input  logic                     iCLK,
    input  logic                     iRST_N,
    // write 쪽
    input  logic                     iWR_EN,
    input  logic [WIDTH-1:0]         iWR_DATA,
    // read 쪽
    input  logic                     iRD_EN,
    output logic [WIDTH-1:0]         oRD_DATA,
    output logic                     oRD_VALID,     // iRD_EN 이 받아진 다음 사이클 1
    // 상태
    output logic                     oFULL,
    output logic                     oEMPTY,
    output logic                     oALMOST_FULL,
    output logic [$clog2(DEPTH):0]   oCOUNT,        // 0 ~ DEPTH 이므로 AW+1 비트
    // 에러 (1 사이클 펄스)
    output logic                     oOVERFLOW,     // full 인데 write 시도
    output logic                     oUNDERFLOW     // empty 인데 read 시도
);
    //==========================================================================
    // 폭 유도 — 매직 넘버 없이 DEPTH 에서 계산
    //   DEPTH 가 2 의 거듭제곱이 아니면 (예 : 6) 주소 3비트가 0~7 을 돌아서 틀린다.
    //   → 파라미터 문서/상위에서 보장. (시뮬 전용 검사는 TB 에서 한다)
    //==========================================================================
    localparam int               AW    = $clog2(DEPTH);
    localparam int               CW    = AW + 1;
    localparam logic [CW-1:0]    AF_TH = CW'(AF_LEVEL);

    logic [WIDTH-1:0] mem [DEPTH];          // 저장 공간
    logic [AW:0]      wr_ptr, rd_ptr;       // 여분 MSB 포함
    logic [AW-1:0]    wr_addr, rd_addr;
    logic             wr_ok, rd_ok;

    assign wr_addr = wr_ptr[AW-1:0];
    assign rd_addr = rd_ptr[AW-1:0];

    //==========================================================================
    // 상태 플래그 (조합) : 포인터 플롭 → 비교기 → 출력
    //   레지스터로 만들 수도 있지만 다음 값을 미리 계산해야 해서 로직이 복잡해진다.
    //   DEPTH 가 작으면 비교기 한 단이라 타이밍 걱정이 거의 없다.
    //==========================================================================
    always_comb begin
        oEMPTY       = (wr_ptr == rd_ptr);
        oFULL        = (wr_ptr[AW] != rd_ptr[AW]) && (wr_addr == rd_addr);
        oCOUNT       = wr_ptr - rd_ptr;     // CW 비트 모듈러 뺄셈
        oALMOST_FULL = (oCOUNT >= AF_TH);
        wr_ok        = iWR_EN && !oFULL;    // 2 절의 정책
        rd_ok        = iRD_EN && !oEMPTY;
    end

    //==========================================================================
    // 포인터
    //==========================================================================
    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) begin
            wr_ptr <= '0;
            rd_ptr <= '0;
        end else begin
            if (wr_ok) wr_ptr <= wr_ptr + 1'b1;     // 끝까지 가면 MSB 가 뒤집히며 wrap
            if (rd_ok) rd_ptr <= rd_ptr + 1'b1;
        end
    end

    //==========================================================================
    // 메모리 쓰기 — 리셋 없음 (의도적인 예외)
    //   - RAM(BRAM/분산 RAM) 은 내용 전체를 리셋할 수 없다. 리셋을 넣으면 플롭 수천 개로 합성.
    //   - 내용이 쓰레기여도 포인터가 "유효 구간" 만 읽게 해 주므로 기능상 문제 없다.
    //==========================================================================
    always_ff @(posedge iCLK) begin
        if (wr_ok) mem[wr_addr] <= iWR_DATA;
    end

    //==========================================================================
    // 읽기 데이터 레지스터 + 에러 플래그
    //   oRD_DATA 는 새 read 가 있을 때만 갱신 → 없으면 마지막 값 유지
    //==========================================================================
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

//  (참고) 합성 관점
//    - mem 이 작으면(수십 entry) 분산 RAM/플롭, 크면 BRAM 으로 추론된다.
//    - 비동기 리셋이 걸린 oRD_DATA 는 BRAM 내부 출력 레지스터로 흡수되지 않을 수 있다.
//      BRAM 을 꼭 쓰려면 읽기 레지스터 리셋을 빼거나 동기 리셋으로 바꾼다 (벤더 가이드 확인).
//    - 두 클럭 도메인 사이라면 이 구조를 쓰면 안 된다 → async FIFO (Gray 포인터 + 2-flop).


//------------------------------------------------------------------------------
// 5. self-checking TB
//    - 참조 모델 : SV 큐 model_q (Lv.3 에서 자세히). push_back = write, pop_front = read
//    - 체커 : posedge 에서 "에지 직전" DUT 출력과 모델 상태를 비교한 뒤 모델을 갱신
//    - 자극 : negedge 에서 drive(wr, rd, data) 한 번 = 정확히 1 사이클
//    - 시나리오
//        A. fill   : write 10 번 (8 개 저장 + overflow 2 번)
//        B. full 에서 동시 rd/wr 3 사이클
//        C. drain  : read 10 번 (남은 7 개 + underflow 3 번)
//        D. empty 에서 동시 rd/wr 3 사이클
//        E. 랜덤 600 사이클 (write 위주 / read 위주 / 반반 각 200)
//        F. 마지막 drain 10 사이클, G. idle 2 사이클
//------------------------------------------------------------------------------
module ex2_10;

    //==========================================================================
    // 파라미터·신호 선언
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
    // DUT 인스턴스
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
    // ① 클럭
    //==========================================================================
    always #5 clk = ~clk;

    //==========================================================================
    // ③④ 체커 + 참조 모델 (posedge, 에지 직전 값 사용 → race-free)
    //   1) 비교 : DUT 출력(플롭/플롭 기반 조합) 은 아직 NBA 갱신 전 = 모델의 현재 상태와 같아야 함
    //   2) 갱신 : wr_en/rd_en 은 negedge 에서만 바뀌므로 지금 안정 → 모델에 반영
    //==========================================================================
    always @(posedge clk) begin
        if (rst_n === 1'b1) begin
            chk_cnt++;
            if (full     !== (model_q.size() == DEPTH)     ||
                empty    !== (model_q.size() == 0)         ||
                count    !== CW'(model_q.size())           ||
                afull    !== (model_q.size() >= AF)        ||
                rd_valid !== exp_rd_valid                  ||
                ovf      !== exp_ovf                       ||
                udf      !== exp_udf                       ||
                (exp_rd_valid && rd_data !== exp_rd_data)) begin
                err_cnt++;
                $display("%t ERROR full=%b empty=%b cnt=%0d af=%b rv=%b rd=%h ovf=%b udf=%b | model size=%0d rv=%b rd=%h ovf=%b udf=%b",
                         $time, full, empty, count, afull, rd_valid, rd_data, ovf, udf,
                         model_q.size(), exp_rd_valid, exp_rd_data, exp_ovf, exp_udf);
            end

            // 모델 갱신 : 판정은 반드시 갱신 "전" 크기로 (DUT 와 같은 정책)
            m_wr_ok      = wr_en && (model_q.size() != DEPTH);
            m_rd_ok      = rd_en && (model_q.size() != 0);
            exp_ovf      = wr_en && !m_wr_ok;
            exp_udf      = rd_en && !m_rd_ok;
            exp_rd_valid = m_rd_ok;
            if (m_rd_ok) exp_rd_data = model_q.pop_front();
            if (m_wr_ok) model_q.push_back(wr_data);
        end
    end

    //==========================================================================
    // ② 자극 : 한 번 호출 = 입력 설정 후 다음 negedge 까지 = 1 사이클
    //==========================================================================
    task automatic drive(input logic wr, input logic rd, input logic [WIDTH-1:0] data);
        wr_en   = wr;
        rd_en   = rd;
        wr_data = data;
        @(negedge clk);
    endtask

    task automatic show(input string tag);
        $display("%s : full=%b empty=%b count=%0d af=%b ovf=%b udf=%b rd_valid=%b rd_data=%h",
                 tag, full, empty, count, afull, ovf, udf, rd_valid, rd_data);
    endtask

    initial begin
        // DEPTH 검사 (시뮬 전용) : 2 의 거듭제곱인가
        if ((1 << $clog2(DEPTH)) != DEPTH) begin
            $display("[ex2_10] DEPTH=%0d 는 2 의 거듭제곱이 아님", DEPTH);
            $finish;
        end

        rst_n   = 1'b0;
        wr_en   = 1'b0;
        rd_en   = 1'b0;
        wr_data = '0;
        repeat (3) @(posedge clk);
        @(negedge clk) rst_n = 1'b1;

        //----------------------------------------------------------------------
        // A. fill : A0..A9 write → A0..A7 저장, A8/A9 는 overflow 로 버려짐
        //----------------------------------------------------------------------
        for (int i = 0; i < DEPTH + 2; i++) drive(1'b1, 1'b0, WIDTH'(8'hA0 + i));
        show("A fill");     // full=1 empty=0 count=8 af=1 ovf=1 udf=0 rd_valid=0 rd_data=00

        //----------------------------------------------------------------------
        // B. full 에서 동시 rd/wr : B0 버려짐(A0 읽음), 이후 B1/B2 저장(A1, A2 읽음)
        //----------------------------------------------------------------------
        for (int i = 0; i < 3; i++) drive(1'b1, 1'b1, WIDTH'(8'hB0 + i));
        show("B full");     // full=0 empty=0 count=7 af=1 ovf=0 udf=0 rd_valid=1 rd_data=a2

        //----------------------------------------------------------------------
        // C. drain : A3..A7, B1, B2 읽고 3 번 underflow
        //----------------------------------------------------------------------
        for (int i = 0; i < DEPTH + 2; i++) drive(1'b0, 1'b1, '0);
        show("C drain");    // full=0 empty=1 count=0 af=0 ovf=0 udf=1 rd_valid=0 rd_data=b2

        //----------------------------------------------------------------------
        // D. empty 에서 동시 rd/wr : D0 만 write(read 무시), 이후 D0, D1 읽고 D1, D2 저장
        //----------------------------------------------------------------------
        for (int i = 0; i < 3; i++) drive(1'b1, 1'b1, WIDTH'(8'hD0 + i));
        show("D empty");    // full=0 empty=0 count=1 af=0 ovf=0 udf=0 rd_valid=1 rd_data=d1

        //----------------------------------------------------------------------
        // E. 랜덤 : write 위주 → read 위주 → 반반 (full/empty 경계를 여러 번 왕복)
        //----------------------------------------------------------------------
        repeat (200) drive(($urandom_range(99, 0) < 70), ($urandom_range(99, 0) < 30), WIDTH'($urandom));
        repeat (200) drive(($urandom_range(99, 0) < 30), ($urandom_range(99, 0) < 70), WIDTH'($urandom));
        repeat (200) drive(($urandom_range(99, 0) < 50), ($urandom_range(99, 0) < 50), WIDTH'($urandom));

        //----------------------------------------------------------------------
        // F. 마지막 drain (최대 8 개 남아 있음) → G. idle 2 사이클 (마지막 read 데이터 확인)
        //----------------------------------------------------------------------
        for (int i = 0; i < DEPTH + 2; i++) drive(1'b0, 1'b1, '0);
        drive(1'b0, 1'b0, '0);
        drive(1'b0, 1'b0, '0);
        show("F end");      // full=0 empty=1 count=0 af=0 ovf=0 udf=0 rd_valid=0 rd_data=(랜덤 값)

        //----------------------------------------------------------------------
        // 결과 : 사이클 체크 638 번 (= drive 호출 수) + 최종 모델 비었는지 1 번
        //----------------------------------------------------------------------
        chk_cnt++;
        if (model_q.size() != 0 || empty !== 1'b1) begin
            err_cnt++;
            $display("[ex2_10] ERROR 최종 상태 model size=%0d empty=%b", model_q.size(), empty);
        end

        if (err_cnt == 0) $display("[ex2_10] PASS  checks=%0d", chk_cnt);      // [ex2_10] PASS  checks=639
        else              $display("[ex2_10] FAIL  errors=%0d checks=%0d", err_cnt, chk_cnt);
        $finish;
    end

    initial begin
        $dumpfile("ex2_10.vcd");
        $dumpvars(0, ex2_10);
    end

    initial begin
        #100us;
        $display("[ex2_10] TIMEOUT");
        $finish;
    end

endmodule
