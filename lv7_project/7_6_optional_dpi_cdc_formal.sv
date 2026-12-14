//==============================================================================
// 파일 : 7_6_optional_dpi_cdc_formal.sv
// 주제 : [Lv.7 / 선택] DPI-C, CDC 구조 4 종(2-flop / pulse / handshake / async FIFO), formal 개요
// 실행 : xrun -sv 7_6_optional_dpi_cdc_formal.sv 7_6_dpi_model.c -top ex7_6
//        (C 없이) xrun -sv 7_6_optional_dpi_cdc_formal.sv -top ex7_6 +define+NO_DPI
//        (xsim) xsc 7_6_dpi_model.c ; xvlog -sv 7_6_optional_dpi_cdc_formal.sv
//               xelab ex7_6 -sv_lib dpi -s ex7_6 ; xsim ex7_6 -R
//        (xsim, C 없이) xvlog -sv -d NO_DPI 7_6_optional_dpi_cdc_formal.sv ; xelab ex7_6 -s ex7_6 ; xsim ex7_6 -R
//        (xsim 이 assume property 를 지원하지 않는다는 에러를 내면 -d NO_ASSUME 추가 → assert 로 바뀜)
//------------------------------------------------------------------------------
// 핵심 요약
//   - DPI-C : import(SV → C 호출) / export(C → SV 호출). pure function, context task 차이.
//             C 참조 모델을 그대로 scoreboard 에서 쓰는 것이 실무의 주된 용도.
//   - CDC   : 1 비트 레벨 → 2-flop / 1 클럭 펄스 → toggle + 2-flop / 멀티비트 가끔 → handshake
//             / 멀티비트 연속 → async FIFO (gray 포인터). 7-2 의 iRXD 는 첫 번째 경우.
//   - 멀티비트를 2-flop 으로 넘겨도 되는 유일한 경우 : 한 번에 1 비트만 바뀌는 값(gray 코드).
//   - formal : assume(환경 제약) / assert(증명 대상) / cover(도달 가능성). 시뮬에서 assume 은 assert 처럼 검사.
//   - TB ex7_6 : DPI 비교, pulse 6 개 전달, handshake 8 워드, async FIFO 40 워드 + gray 속성 검사.
//==============================================================================
`timescale 1ns/1ps

`ifdef NO_ASSUME
    `define ASSUME_P assert property
`else
    `define ASSUME_P assume property
`endif


//------------------------------------------------------------------------------
// 1. DPI-C 개요
//
//   | 선언                                         | 방향      | C 쪽 모양                          |
//   |----------------------------------------------|-----------|-----------------------------------|
//   | import "DPI-C" pure function int f(...)      | SV → C    | int f(...)  (부작용 없음, 캐시 가능) |
//   | import "DPI-C" function ...                  | SV → C    | 상태(static 변수)를 가져도 됨          |
//   | import "DPI-C" context task t(...)           | SV → C    | int t(...)  export 루틴 호출 가능     |
//   | export "DPI-C" function g;                   | C → SV    | void g(...)  시간 소비 없음           |
//   | export "DPI-C" task w;                       | C → SV    | int w(...)   시간 소비 가능           |
//
//   - pure   : 결과가 인자에만 의존. 툴이 호출을 생략/재배치해도 된다 → 상태를 가지면 안 된다.
//   - context: C 가 "어느 SV 스코프에서 불렸는지" 를 안다 → export 루틴 호출, svGetScope 사용 가능.
//              context 없이 export 를 부르면 런타임 에러.
//   - 시간을 소비하는 C 코드는 반드시 import task 이고, 시간은 SV 의 export task 를 불러서만 흐른다.
//     (C 에서 sleep 해도 시뮬레이션 시간은 안 흐른다.)
//   - 타입은 2-state 위주로 (int, byte, bit). logic 벡터는 svLogicVecVal(aval/bval) 로 넘어와 다루기 번거롭다.
//   - 쓰임새 : C/C++ 참조 모델(코덱, CRC, 암호화), 펌웨어 코드를 TB 에서 재사용, 파일/소켓 I/O.
//
//   나쁜 예 : pure 로 선언한 함수 안에서 static 카운터를 증가 → 툴이 호출을 줄이면 카운트가 틀어진다.
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 2. CDC 방식 비교 (목적지 클럭 = dst, 출발 클럭 = src)
//
//   | 방식            | 넘기는 것             | 지연(대략)              | 처리량                | 면적  |
//   |-----------------|----------------------|-------------------------|----------------------|-------|
//   | 2-flop          | 1 비트 레벨 / gray 값 | 2~3 dst 클럭            | 레벨이므로 해당 없음   | 최소  |
//   | pulse (toggle)  | 1 클럭 펄스           | 2~3 dst 클럭 + 1        | 펄스 간격 ≥ 약 3 dst  | 작음  |
//   | handshake       | 멀티비트, 가끔        | 2~3 dst + 2~3 src (왕복) | 왕복마다 1 워드        | 중간  |
//   | async FIFO      | 멀티비트, 연속        | 2~3 dst (포인터 동기화)  | 클럭마다 1 워드        | 큼(RAM) |
//
//   추천 : 1 비트는 2-flop, 이벤트는 pulse, 설정값처럼 가끔 바뀌는 버스는 handshake,
//          데이터 스트림은 async FIFO. "멀티비트 + 2-flop" 은 gray 코드일 때만.
//
//   왜 멀티비트 2-flop 이 위험한가 (예 : 8'h7F → 8'h80, 8 비트가 동시에 바뀜)
//     각 비트의 첫 플롭이 독립적으로 메타 → 정착 → 어떤 비트는 새 값, 어떤 비트는 옛 값.
//     dst 는 한 클럭 동안 8'hFF 나 8'h00 같은 "존재한 적 없는 값" 을 볼 수 있다.
//     gray 코드는 한 번에 1 비트만 바뀌므로 최악이라도 "옛 값 또는 새 값" 둘 중 하나.
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 3. sync_2ff : 기본 동기화기
//   - WIDTH > 1 은 "gray 코드" 또는 "준정적(바뀐 뒤 오래 유지) 값" 에만 쓴다.
//   - ASYNC_REG : Vivado 가 두 플롭을 같은 슬라이스에 두고, CDC 리포트에서 동기화기로 인식.
//   - 첫 플롭 앞에 조합 논리 금지 (글리치가 잡힐 확률을 높임). src 쪽은 플롭 출력이어야 한다.
//   - MTBF 계산과 메타스테이블 설명은 7_2_uart_rtl.sv 4 절.
//------------------------------------------------------------------------------
module sync_2ff #(
    parameter int   WIDTH     = 1,
    parameter logic RESET_VAL = 1'b0
) (
    input  logic             iCLK,
    input  logic             iRST_N,
    input  logic [WIDTH-1:0] iD,
    output logic [WIDTH-1:0] oQ
);
    (* ASYNC_REG = "TRUE" *) logic [WIDTH-1:0] meta;
    (* ASYNC_REG = "TRUE" *) logic [WIDTH-1:0] sync;

    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) begin
            meta <= {WIDTH{RESET_VAL}};
            sync <= {WIDTH{RESET_VAL}};
        end else begin
            meta <= iD;
            sync <= meta;
        end
    end

    assign oQ = sync;
endmodule


//------------------------------------------------------------------------------
// 4. pulse_sync : 1 클럭 펄스를 다른 도메인으로
//
//   src 펄스 → toggle 플롭 (레벨 변화로 바꿈) → 2-flop → 이전 값과 XOR → dst 펄스 1 개
//
//     clk_src   : _|‾|_|‾|_|‾|_|‾|_|‾|_
//     pulse_src : __|‾‾|______________
//     tgl_src   : _____|‾‾‾‾‾‾‾‾‾‾‾‾‾‾  (레벨로 오래 남아서 느린 dst 도 반드시 본다)
//     clk_dst   : __|‾‾‾|___|‾‾‾|___|‾‾‾|___|‾‾‾|___
//     tgl_sync  :           ____|‾‾‾‾‾‾‾‾‾‾‾‾‾ (2 dst 클럭 뒤)
//     pulse_dst :                ____|‾‾‾‾|____ (1 dst 클럭)
//
//   나쁜 예 : 펄스를 그대로 2-flop 에 넣는다 → fast→slow 에서는 펄스가 dst 에지 사이에 끝나 사라짐.
//   제약     : 다음 펄스는 toggle 이 dst 에 전달된 뒤(≥ 약 3 dst 클럭)에 와야 한다.
//              연속 두 펄스면 toggle 이 0→1→0 으로 돌아와 dst 는 0 개 또는 2 개를 본다 (1 개가 아님!).
//------------------------------------------------------------------------------
module pulse_sync (
    input  logic iCLK_SRC,
    input  logic iRST_SRC_N,
    input  logic iPULSE_SRC,
    input  logic iCLK_DST,
    input  logic iRST_DST_N,
    output logic oPULSE_DST
);
    logic tgl_src;
    logic tgl_sync_dst;
    logic tgl_sync_d_dst;

    always_ff @(posedge iCLK_SRC or negedge iRST_SRC_N) begin
        if (!iRST_SRC_N)     tgl_src <= 1'b0;
        else if (iPULSE_SRC) tgl_src <= ~tgl_src;
    end

    sync_2ff #(
        .WIDTH     (1   ),
        .RESET_VAL (1'b0)
    ) u_tgl_sync (
        .iCLK   (iCLK_DST    ),
        .iRST_N (iRST_DST_N  ),
        .iD     (tgl_src     ),
        .oQ     (tgl_sync_dst)
    );

    always_ff @(posedge iCLK_DST or negedge iRST_DST_N) begin
        if (!iRST_DST_N) begin
            tgl_sync_d_dst <= 1'b0;
            oPULSE_DST     <= 1'b0;
        end else begin
            tgl_sync_d_dst <= tgl_sync_dst;
            oPULSE_DST     <= tgl_sync_dst ^ tgl_sync_d_dst;    // 레지스터 출력 → 글리치 없음
        end
    end
endmodule


//------------------------------------------------------------------------------
// 5. hs_sync : 2-phase(toggle) 요청/응답 핸드셰이크로 멀티비트 전달
//
//   src : valid && ready → data_hold 에 저장, req 토글. ready = (req == ack_sync) → 왕복 끝날 때까지 0
//   dst : req 를 2-flop 동기화 → 새 토글을 보면 data_hold 를 캡처, oVALID_DST 1 클럭, ack(=req_seen) 갱신
//   src : ack 를 2-flop 동기화 → req 와 같아지면 다시 ready
//
//   data_hold_src 는 동기화기 없이 dst 플롭으로 바로 들어간다. 괜찮은 이유 :
//     req 토글이 dst 에 보이기까지 ≥ 2 dst 클럭 → 그동안 data_hold 는 이미 안정.
//     ack 가 돌아오기 전에는 src 가 data_hold 를 바꾸지 않는다 (ready=0).
//     → 캡처 순간 data_hold 는 setup/hold 창에서 절대 바뀌지 않는다 (MCP : multi-cycle path 형식).
//   CDC 툴에는 "data_hold_src → oDATA_DST 는 req 로 qualify 된 경로" 로 알려 준다 (툴마다 문법 다름).
//   타이밍 : data_hold → oDATA_DST 경로는 set_max_delay -datapath_only 로 묶는 것이 보통 (추정치 아님,
//            값은 프로젝트 정책에 따름 — 흔히 dst 클럭 1~2 주기).
//   (간소화) dst 쪽 backpressure 없음 : dst 는 항상 받는다.
//------------------------------------------------------------------------------
module hs_sync #(
    parameter int WIDTH = 8
) (
    input  logic             iCLK_SRC,
    input  logic             iRST_SRC_N,
    input  logic             iVALID_SRC,
    input  logic [WIDTH-1:0] iDATA_SRC,
    output logic             oREADY_SRC,
    input  logic             iCLK_DST,
    input  logic             iRST_DST_N,
    output logic             oVALID_DST,
    output logic [WIDTH-1:0] oDATA_DST
);
    logic [WIDTH-1:0] data_hold_src;
    logic             req_tgl_src;
    logic             ack_sync_src;
    logic             req_sync_dst;
    logic             req_seen_dst;         // 마지막으로 처리한 req 레벨 = ack 토글

    //==========================================================================
    // src 도메인
    //==========================================================================
    assign oREADY_SRC = (req_tgl_src == ack_sync_src);

    always_ff @(posedge iCLK_SRC or negedge iRST_SRC_N) begin
        if (!iRST_SRC_N) begin
            data_hold_src <= {WIDTH{1'b0}};
            req_tgl_src   <= 1'b0;
        end else if (iVALID_SRC && oREADY_SRC) begin
            data_hold_src <= iDATA_SRC;
            req_tgl_src   <= ~req_tgl_src;
        end
    end

    sync_2ff #(
        .WIDTH     (1   ),
        .RESET_VAL (1'b0)
    ) u_ack_sync (
        .iCLK   (iCLK_SRC    ),
        .iRST_N (iRST_SRC_N  ),
        .iD     (req_seen_dst),
        .oQ     (ack_sync_src)
    );

    //==========================================================================
    // dst 도메인
    //==========================================================================
    sync_2ff #(
        .WIDTH     (1   ),
        .RESET_VAL (1'b0)
    ) u_req_sync (
    /*  input   */  .iCLK   (iCLK_DST    ),
    /*  input   */  .iRST_N (iRST_DST_N  ),
    /*  input   */  .iD     (req_tgl_src ),
    /*  output  */  .oQ     (req_sync_dst)
    );

    always_ff @(posedge iCLK_DST or negedge iRST_DST_N) begin
        if (!iRST_DST_N) begin
            req_seen_dst <= 1'b0;
            oVALID_DST   <= 1'b0;
            oDATA_DST    <= {WIDTH{1'b0}};
        end else begin
            oVALID_DST <= 1'b0;
            if (req_sync_dst != req_seen_dst) begin
                req_seen_dst <= req_sync_dst;
                oDATA_DST    <= data_hold_src;      // 의도된 CDC 경로 (위 설명)
                oVALID_DST   <= 1'b1;
            end
        end
    end
endmodule


//------------------------------------------------------------------------------
// 6. async_fifo : gray 포인터 비동기 FIFO (Cummings 방식 단순화)
//
//   포인터는 AW+1 비트 (상위 1 비트 = 한 바퀴 표시). 2-8/2-10 의 sync_fifo 와 같은 아이디어.
//   각 도메인은 상대 포인터를 gray 로 받아 2-flop 동기화 → 한 번에 1 비트만 바뀌므로 안전.
//     empty (rclk) : 다음 rgray == 동기화된 wgray
//     full  (wclk) : 다음 wgray == 동기화된 rgray 의 상위 2 비트 반전 (gray 에서 "한 바퀴 차이")
//   동기화 지연 때문에 플래그는 "보수적" 이다 :
//     empty 는 실제로 데이터가 들어온 뒤 2~3 rclk 늦게 풀림 → 빈 곳을 읽는 일은 없다
//     full  은 실제로 읽힌 뒤 2~3 wclk 늦게 풀림           → 덮어쓰는 일은 없다
//   oRD_DATA 는 mem 을 조합으로 읽는 show-ahead 형식 (!empty 면 맨 앞 데이터가 이미 출력에 있음).
//     mem 은 wclk 로 쓰지만, rclk 쪽에서 읽는 칸은 wgray 동기화로 "이미 쓴 칸" 임이 보장된다.
//   제약 : DEPTH 는 2 의 거듭제곱이고 4 이상 (full 비교식이 상위 2 비트를 쓰므로 AW ≥ 2).
//   리셋 : 두 도메인 리셋을 동시에 걸어야 한다 (한쪽만 리셋하면 포인터가 어긋남). 해제는 각 도메인에 동기화.
//------------------------------------------------------------------------------
module async_fifo #(
    parameter int WIDTH = 8,
    parameter int DEPTH = 8
) (
    input  logic             iWCLK,
    input  logic             iWRST_N,
    input  logic             iWR_EN,
    input  logic [WIDTH-1:0] iWR_DATA,
    output logic             oFULL,
    input  logic             iRCLK,
    input  logic             iRRST_N,
    input  logic             iRD_EN,
    output logic [WIDTH-1:0] oRD_DATA,
    output logic             oEMPTY
);
    localparam int AW = $clog2(DEPTH);
    localparam int PW = AW + 1;

    logic [WIDTH-1:0] mem [DEPTH];

    logic [PW-1:0] wbin_wclk, wgray_wclk, wbin_next_wclk, wgray_next_wclk, rgray_sync_wclk;
    logic [PW-1:0] rbin_rclk, rgray_rclk, rbin_next_rclk, rgray_next_rclk, wgray_sync_rclk;
    logic          wr_ok_wclk;
    logic          rd_ok_rclk;

    function automatic logic [PW-1:0] bin2gray(input logic [PW-1:0] b);
        return b ^ (b >> 1);
    endfunction

    //==========================================================================
    // 쓰기 도메인 (wclk)
    //==========================================================================
    assign wr_ok_wclk      = iWR_EN && !oFULL;
    assign wbin_next_wclk  = wbin_wclk + PW'(wr_ok_wclk);
    assign wgray_next_wclk = bin2gray(wbin_next_wclk);

    always_ff @(posedge iWCLK or negedge iWRST_N) begin
        if (!iWRST_N) begin
            wbin_wclk  <= {PW{1'b0}};
            wgray_wclk <= {PW{1'b0}};
            oFULL      <= 1'b0;
        end else begin
            wbin_wclk  <= wbin_next_wclk;
            wgray_wclk <= wgray_next_wclk;
            oFULL      <= (wgray_next_wclk == {~rgray_sync_wclk[AW:AW-1], rgray_sync_wclk[AW-2:0]});
        end
    end

    always_ff @(posedge iWCLK) begin                // RAM : 리셋 없음
        if (wr_ok_wclk) mem[wbin_wclk[AW-1:0]] <= iWR_DATA;
    end

    sync_2ff #(
        .WIDTH     (PW  ),
        .RESET_VAL (1'b0)
    ) u_rptr_sync (
        .iCLK   (iWCLK          ),
        .iRST_N (iWRST_N        ),
        .iD     (rgray_rclk     ),          // gray 라서 멀티비트 2-flop 허용
        .oQ     (rgray_sync_wclk)
    );

    //==========================================================================
    // 읽기 도메인 (rclk)
    //==========================================================================
    assign rd_ok_rclk      = iRD_EN && !oEMPTY;
    assign rbin_next_rclk  = rbin_rclk + PW'(rd_ok_rclk);
    assign rgray_next_rclk = bin2gray(rbin_next_rclk);
    assign oRD_DATA        = mem[rbin_rclk[AW-1:0]];

    always_ff @(posedge iRCLK or negedge iRRST_N) begin
        if (!iRRST_N) begin
            rbin_rclk  <= {PW{1'b0}};
            rgray_rclk <= {PW{1'b0}};
            oEMPTY     <= 1'b1;
        end else begin
            rbin_rclk  <= rbin_next_rclk;
            rgray_rclk <= rgray_next_rclk;
            oEMPTY     <= (rgray_next_rclk == wgray_sync_rclk);
        end
    end

    sync_2ff #(
        .WIDTH     (PW  ),
        .RESET_VAL (1'b0)
    ) u_wptr_sync (
        .iCLK   (iRCLK          ),
        .iRST_N (iRRST_N        ),
        .iD     (wgray_wclk     ),
        .oQ     (wgray_sync_rclk)
    );
endmodule
//  나쁜 예 : 바이너리 포인터 wbin_wclk 를 그대로 sync_2ff 로 넘김
//    3 → 4 (011 → 100) 처럼 여러 비트가 동시에 바뀌는 순간 rclk 가 111 이나 000 을 볼 수 있다.
//    → empty 가 잘못 풀려 쓰지 않은 칸을 읽거나, full 이 잘못 풀려 덮어쓴다. 시뮬에서는 재현 안 됨.


//------------------------------------------------------------------------------
// 7. formal 개요 + 속성 모듈 (async_fifo 에 bind)
//
//   시뮬레이션 : 내가 만든 자극에서만 확인. "버그가 없다" 를 보이지 못함.
//   formal      : 입력이 "assume 을 만족하는 모든 경우" 에 assert 가 성립하는지 수학적으로 탐색.
//                 성공 = proven (또는 깊이 N 까지 bounded proven), 실패 = 반례(CEX) 파형.
//
//   | 키워드  | formal 에서                            | 시뮬에서                        |
//   |---------|----------------------------------------|---------------------------------|
//   | assume  | 입력 제약. 이걸 어기는 입력은 탐색 안 함 | assert 처럼 검사 (TB 가 지키는지) |
//   | assert  | 증명 대상                               | 위반 시 에러                     |
//   | cover   | 도달 가능한가 (못 가면 과제약 의심)        | 몇 번 일어났는지 카운트            |
//
//   요령
//     - assume 이 너무 강하면(과제약) 모든 assert 가 공짜로 증명된다 → cover 로 "full 에 도달하는가"
//       같은 시나리오를 반드시 같이 확인한다.
//     - 한 모듈의 assume 은 이웃 모듈의 assert 가 된다 (assume-guarantee). 아래 m_no_wr_full 은
//       FIFO 를 쓰는 상위 블록 입장에서 assert 로 검사할 대상이다.
//     - 큰 메모리/깊은 카운터는 상태 공간을 폭발시킨다 → DEPTH 를 줄이거나 블랙박스/추상화.
//     - CDC 자체(메타스테이블)는 formal 도 기본적으로 모델링하지 않는다. CDC 는 구조 검사 툴
//       (Vivado report_cdc, Conformal/Questa/Spyglass CDC 등)로 보고, formal 은 프로토콜 속성에 쓴다.
//   툴 예 : Cadence Jasper, Synopsys VC Formal, Siemens Questa Formal, 오픈소스 SymbiYosys.
//           실행 명령과 지원 범위는 툴 문서를 확인한다 (여기서는 다루지 않음).
//------------------------------------------------------------------------------
module async_fifo_props #(
    parameter int AW = 3
) (
    input logic        iWCLK,
    input logic        iWRST_N,
    input logic        iWR_EN,
    input logic        iFULL,
    input logic [AW:0] iWBIN,
    input logic [AW:0] iWGRAY,
    input logic        iRCLK,
    input logic        iRRST_N,
    input logic        iRD_EN,
    input logic        iEMPTY,
    input logic [AW:0] iRGRAY
);
    // 환경 제약 (assume) : 사용자는 full 에 쓰지 않고 empty 에서 읽지 않는다
    m_no_wr_full  : `ASSUME_P (@(posedge iWCLK) disable iff (!iWRST_N) !(iWR_EN && iFULL))
        else $error("[props] full 에 write 시도");
    m_no_rd_empty : `ASSUME_P (@(posedge iRCLK) disable iff (!iRRST_N) !(iRD_EN && iEMPTY))
        else $error("[props] empty 에서 read 시도");

    // 증명 대상 (assert) : gray 포인터는 한 클럭에 최대 1 비트만 바뀐다 → 2-flop 동기화가 안전한 근거
    a_wgray_1bit : assert property (@(posedge iWCLK) disable iff (!iWRST_N)
                                    $countones(iWGRAY ^ $past(iWGRAY)) <= 1)
        else $error("[props] wgray 가 2 비트 이상 동시에 바뀜");
    a_rgray_1bit : assert property (@(posedge iRCLK) disable iff (!iRRST_N)
                                    $countones(iRGRAY ^ $past(iRGRAY)) <= 1)
        else $error("[props] rgray 가 2 비트 이상 동시에 바뀜");

    // gray 와 binary 의 일관성
    a_wgray_eq : assert property (@(posedge iWCLK) disable iff (!iWRST_N)
                                  iWGRAY == (iWBIN ^ (iWBIN >> 1)))
        else $error("[props] wgray != bin2gray(wbin)");

    // full 이면 쓰기 포인터가 움직이지 않는다 (덮어쓰기 없음)
    a_full_hold : assert property (@(posedge iWCLK) disable iff (!iWRST_N)
                                   iFULL |=> (iWBIN == $past(iWBIN)))
        else $error("[props] full 인데 쓰기 포인터가 움직임");

    // 도달 확인 (cover)
    c_full        : cover property (@(posedge iWCLK) disable iff (!iWRST_N) iFULL);
    c_empty_again : cover property (@(posedge iRCLK) disable iff (!iRRST_N) !iEMPTY ##[1:$] iEMPTY);
endmodule


//------------------------------------------------------------------------------
// 8. TB : ex7_6
//   clk_a = 10 ns (100 MHz, src / 쓰기), clk_b = 27 ns (약 37 MHz, dst / 읽기). 서로 배수가 아님.
//   리셋은 도메인별 (rst_a_n, rst_b_n), 각 도메인 negedge 에서 해제.
//   자극은 해당 클럭 negedge 에서 구동, 관측은 해당 클럭 posedge 에서 에지 직전 값 → race 없음.
//   시나리오
//     A. DPI   : C CRC-8("123456789") = 0xF4, SV 구현과 일치 / 프레임 256 값 비교 / context task
//     B. pulse : a → b 펄스 6 개 (간격 12 clk_a = 120 ns ≈ 4.4 clk_b) → 6 개 도착
//                + 관찰 : 연속 2 펄스 → 0 개 또는 2 개 (검사하지 않음)
//     C. hs    : a → b 8 워드 핸드셰이크
//     D. fifo  : a 에서 40 워드 쓰기, b 에서 읽기 (쓰기가 빨라 full 이 발생해야 함)
//------------------------------------------------------------------------------
module ex7_6;

    localparam real CLK_A_NS = 10.0;
    localparam real CLK_B_NS = 27.0;
    localparam int  N_PULSE  = 6;
    localparam int  N_HS     = 8;
    localparam int  N_FIFO   = 40;

    //==========================================================================
    // 신호
    //==========================================================================
    logic       clk_a = 1'b0;
    logic       clk_b = 1'b0;
    logic       rst_a_n;
    logic       rst_b_n;

    logic       pulse_a;
    logic       pulse_b;

    logic       hs_valid_a;
    logic [7:0] hs_data_a;
    logic       hs_ready_a;
    logic       hs_valid_b;
    logic [7:0] hs_data_b;

    logic       wr_en_a;
    logic [7:0] wr_data_a;
    logic       full_a;
    logic       rd_en_b;
    logic [7:0] rd_data_b;
    logic       empty_b;

    int         err_cnt = 0;
    int         chk_cnt = 0;
    int         pulse_cnt = 0;
    int         pulse_base;
    int         log_cnt = 0;
    int         full_seen = 0;
    int         n_wr;
    int         dpi_err;
    int unsigned crc_c, crc_sv;
    string      chk_str;
    logic [7:0] hs_exp_q   [$];
    logic [7:0] hs_got_q   [$];
    logic [7:0] fifo_exp_q [$];
    logic [7:0] fifo_got_q [$];
    bit         wr_done;

    //==========================================================================
    // DPI 선언 (C 파일이 없을 때는 +define+NO_DPI)
    //==========================================================================
`ifndef NO_DPI
    import "DPI-C" pure function int unsigned c_crc8(input int unsigned crc, input byte unsigned data);
    import "DPI-C" pure function int c_uart_frame(input byte unsigned data);
    import "DPI-C" context task c_model_task(input int n);
    export "DPI-C" function sv_log;
    export "DPI-C" task sv_wait_cycles;
`endif

    // export 대상 : C 가 부른다
    function void sv_log(input string msg);
        $display("[ex7_6][C] %s  (t=%0t)", msg, $time);
        log_cnt++;
    endfunction

    task sv_wait_cycles(input int n);
        repeat (n) @(posedge clk_a);
    endtask

    // C 와 같은 알고리즘의 SV 구현 (두 모델을 서로 비교 → 어느 한쪽 실수를 잡는다)
    function automatic int unsigned sv_crc8(input int unsigned crc, input byte unsigned data);
        int unsigned c;
        c = (crc ^ data) & 32'hFF;
        for (int i = 0; i < 8; i++) begin
            if (c & 32'h80) c = ((c << 1) ^ 32'h07) & 32'hFF;
            else            c = (c << 1) & 32'hFF;
        end
        return c;
    endfunction

    function automatic int sv_uart_frame(input byte unsigned d);
        return (1 << 9) | (int'(d) << 1);
    endfunction

    //==========================================================================
    // DUT 인스턴스 (CDC 블록 3 개)
    //==========================================================================
    pulse_sync u_pulse (
    /*  input   */  .iCLK_SRC   (clk_a  ),
    /*  input   */  .iRST_SRC_N (rst_a_n),
    /*  input   */  .iPULSE_SRC (pulse_a),
    /*  input   */  .iCLK_DST   (clk_b  ),
    /*  input   */  .iRST_DST_N (rst_b_n),
    /*  output  */  .oPULSE_DST (pulse_b)
    );

    hs_sync #(
        .WIDTH (8)
    ) u_hs (
    /*  input   */  .iCLK_SRC   (clk_a     ),
    /*  input   */  .iRST_SRC_N (rst_a_n   ),
    /*  input   */  .iVALID_SRC (hs_valid_a),
    /*  input   */  .iDATA_SRC  (hs_data_a ),
    /*  output  */  .oREADY_SRC (hs_ready_a),
    /*  input   */  .iCLK_DST   (clk_b     ),
    /*  input   */  .iRST_DST_N (rst_b_n   ),
    /*  output  */  .oVALID_DST (hs_valid_b),
    /*  output  */  .oDATA_DST  (hs_data_b )
    );

    async_fifo #(
        .WIDTH (8),
        .DEPTH (8)
    ) dut (
    /*  input   */  .iWCLK    (clk_a    ),
    /*  input   */  .iWRST_N  (rst_a_n  ),
    /*  input   */  .iWR_EN   (wr_en_a  ),
    /*  input   */  .iWR_DATA (wr_data_a),
    /*  output  */  .oFULL    (full_a   ),
    /*  input   */  .iRCLK    (clk_b    ),
    /*  input   */  .iRRST_N  (rst_b_n  ),
    /*  input   */  .iRD_EN   (rd_en_b  ),
    /*  output  */  .oRD_DATA (rd_data_b),
    /*  output  */  .oEMPTY   (empty_b  )
    );

    // 속성 모듈을 async_fifo 안에 bind (연결식은 async_fifo 스코프의 이름)
    bind async_fifo async_fifo_props #(
        .AW ($clog2(DEPTH))
    ) u_props (
    /*  input   */  .iWCLK   (iWCLK     ),
    /*  input   */  .iWRST_N (iWRST_N   ),
    /*  input   */  .iWR_EN  (iWR_EN    ),
    /*  input   */  .iFULL   (oFULL     ),
    /*  input   */  .iWBIN   (wbin_wclk ),
    /*  input   */  .iWGRAY  (wgray_wclk),
    /*  input   */  .iRCLK   (iRCLK     ),
    /*  input   */  .iRRST_N (iRRST_N   ),
    /*  input   */  .iRD_EN  (iRD_EN    ),
    /*  input   */  .iEMPTY  (oEMPTY    ),
    /*  input   */  .iRGRAY  (rgray_rclk)
    );

    //==========================================================================
    // ① 클럭 / 리셋 (rst 를 X 로 시작해 1 ns 에 0 → X→0 negedge 로 비동기 리셋이 확실히 걸림)
    //==========================================================================
    always #(CLK_A_NS / 2.0) clk_a = ~clk_a;
    always #(CLK_B_NS / 2.0) clk_b = ~clk_b;

    initial begin
        #1 rst_a_n = 1'b0;
        repeat (4) @(posedge clk_a);
        @(negedge clk_a) rst_a_n = 1'b1;
    end

    initial begin
        #1 rst_b_n = 1'b0;
        repeat (4) @(posedge clk_b);
        @(negedge clk_b) rst_b_n = 1'b1;
    end

    //==========================================================================
    // ④ 관측기 (posedge, 에지 직전 값)
    //==========================================================================
    always @(posedge clk_b) begin
        if (rst_b_n === 1'b1) begin
            if (pulse_b)    pulse_cnt++;
            if (hs_valid_b) hs_got_q.push_back(hs_data_b);
        end
    end

    always @(posedge clk_a) begin
        if (rst_a_n === 1'b1 && full_a === 1'b1) full_seen++;
    end

    //==========================================================================
    // D 의 읽기 쪽 (clk_b 도메인, negedge 구동) : !empty 면 맨 앞 데이터를 기록하고 rd_en=1
    //   show-ahead 라서 rd_en 을 올린 "그 사이클" 에 이미 oRD_DATA 가 맨 앞 값이다.
    //==========================================================================
    initial begin : fifo_reader
        rd_en_b = 1'b0;
        wait (rst_b_n === 1'b1);
        forever begin
            @(negedge clk_b);
            if (empty_b === 1'b0) begin
                fifo_got_q.push_back(rd_data_b);
                rd_en_b = 1'b1;
            end else begin
                rd_en_b = 1'b0;
            end
        end
    end

    //==========================================================================
    // ④ 비교 task
    //==========================================================================
    task automatic cmp_q(input string tag, ref logic [7:0] exp_q [$], ref logic [7:0] got_q [$]);
        chk_cnt++;
        if (got_q.size() != exp_q.size()) begin
            err_cnt++;
            $display("%t ERROR %s : 개수 exp=%0d got=%0d", $realtime, tag, exp_q.size(), got_q.size());
        end
        foreach (exp_q[i]) begin
            if (i < got_q.size()) begin
                chk_cnt++;
                if (got_q[i] !== exp_q[i]) begin
                    err_cnt++;
                    $display("%t ERROR %s[%0d] : exp=%h got=%h", $realtime, tag, i, exp_q[i], got_q[i]);
                end
            end
        end
        $display("[ex7_6] %s : exp=%0d got=%0d", tag, exp_q.size(), got_q.size());
    endtask

    //==========================================================================
    // ② 시나리오 (clk_a 도메인 자극은 negedge clk_a 에서)
    //==========================================================================
    initial begin
        $timeformat(-9, 1, " ns", 12);
        pulse_a    = 1'b0;
        hs_valid_a = 1'b0;
        hs_data_a  = '0;
        wr_en_a    = 1'b0;
        wr_data_a  = '0;
        wr_done    = 1'b0;
        wait (rst_a_n === 1'b1 && rst_b_n === 1'b1);
        repeat (3) @(negedge clk_a);

        //----------------------------------------------------------------------
        // A. DPI
        //----------------------------------------------------------------------
`ifndef NO_DPI
        chk_str = "123456789";
        crc_c   = 0;
        crc_sv  = 0;
        for (int i = 0; i < chk_str.len(); i++) begin
            crc_c  = c_crc8(crc_c, chk_str[i]);
            crc_sv = sv_crc8(crc_sv, chk_str[i]);
        end
        chk_cnt++;
        if (crc_c != 32'hF4) begin
            err_cnt++;
            $display("ERROR A : C CRC-8 = %h (기대 f4)", crc_c);
        end
        chk_cnt++;
        if (crc_sv != crc_c) begin
            err_cnt++;
            $display("ERROR A : SV CRC-8 %h != C CRC-8 %h", crc_sv, crc_c);
        end
        $display("[ex7_6] A crc8       : C=%h SV=%h", crc_c, crc_sv);          // C=000000f4 SV=000000f4

        dpi_err = 0;
        for (int v = 0; v < 256; v++) begin
            if (c_uart_frame(byte'(v)) != sv_uart_frame(byte'(v))) dpi_err++;
        end
        chk_cnt++;
        if (dpi_err != 0) begin
            err_cnt++;
            $display("ERROR A : 프레임 불일치 %0d 개", dpi_err);
        end
        $display("[ex7_6] A frame(55)  : %h", c_uart_frame(8'h55));             // 000002aa

        c_model_task(3);        // [ex7_6][C] step 0 : frame(0x00)=0x200 ... step 2 : frame(0x22)=0x244
        chk_cnt++;
        if (log_cnt != 3) begin
            err_cnt++;
            $display("ERROR A : sv_log 호출 %0d 번 (기대 3)", log_cnt);
        end
        @(negedge clk_a);
`else
        $display("[ex7_6] A DPI 건너뜀 (NO_DPI)");
`endif

        //----------------------------------------------------------------------
        // B. pulse_sync : 펄스 6 개, 간격 12 clk_a
        //----------------------------------------------------------------------
        repeat (N_PULSE) begin
            pulse_a = 1'b1;
            @(negedge clk_a);
            pulse_a = 1'b0;
            repeat (11) @(negedge clk_a);
        end
        repeat (10) @(negedge clk_a);           // 마지막 펄스가 b 에 도착할 시간 (≈ 4 clk_b)
        chk_cnt++;
        if (pulse_cnt != N_PULSE) begin
            err_cnt++;
            $display("ERROR B : 도착한 펄스 %0d 개 (기대 %0d)", pulse_cnt, N_PULSE);
        end
        $display("[ex7_6] B pulse      : sent=%0d got=%0d", N_PULSE, pulse_cnt);  // sent=6 got=6

        // 관찰 : 연속 2 펄스 (규칙 위반) → 0 또는 2. 결과는 클럭 위상에 따라 결정되므로 검사 안 함
        pulse_base = pulse_cnt;
        pulse_a = 1'b1;
        repeat (2) @(negedge clk_a);
        pulse_a = 1'b0;
        repeat (20) @(negedge clk_a);
        $display("[ex7_6] B 위반 관찰  : 연속 2 펄스 → 도착 %0d 개 (0 또는 2, 1 이 아님)", pulse_cnt - pulse_base);

        //----------------------------------------------------------------------
        // C. hs_sync : 8 워드
        //----------------------------------------------------------------------
        for (int i = 0; i < N_HS; i++) begin
            hs_valid_a = 1'b1;
            hs_data_a  = 8'hA0 + 8'(i);
            hs_exp_q.push_back(hs_data_a);
            do @(posedge clk_a); while (hs_ready_a !== 1'b1);
            @(negedge clk_a);
            hs_valid_a = 1'b0;
        end
        repeat (20) @(negedge clk_a);           // 마지막 워드가 b 에 도착할 시간
        cmp_q("C handshake", hs_exp_q, hs_got_q);                                // exp=8 got=8

        //----------------------------------------------------------------------
        // D. async FIFO : 쓰기 40 워드 (full 이면 대기). 읽기는 fifo_reader 가 계속 돈다.
        //----------------------------------------------------------------------
        n_wr = 0;
        while (n_wr < N_FIFO) begin
            if (full_a === 1'b0) begin
                wr_en_a   = 1'b1;
                wr_data_a = 8'(n_wr * 7 + 3);
                fifo_exp_q.push_back(wr_data_a);
                n_wr++;
            end else begin
                wr_en_a   = 1'b0;
            end
            @(negedge clk_a);
        end
        wr_en_a = 1'b0;
        wr_done = 1'b1;
        // wait (fifo_got_q.size() >= N_FIFO) 는 메서드 호출 결과에 대한 감도라 툴에 따라 안 깨어날 수
        // 있다 → 클럭마다 확인하는 루프로 쓴다.
        while (fifo_got_q.size() < N_FIFO) @(negedge clk_b);
        repeat (10) @(negedge clk_b);
        cmp_q("D async fifo", fifo_exp_q, fifo_got_q);                           // exp=40 got=40
        chk_cnt++;
        if (full_seen == 0) begin
            err_cnt++;
            $display("ERROR D : full 이 한 번도 안 됨 (쓰기가 더 빠르므로 나와야 함)");
        end
        $display("[ex7_6] D full_seen  : %0d clk_a 사이클 (0 보다 커야 함, 값은 위상 의존)", full_seen);

        //----------------------------------------------------------------------
        // 결과 : A 4 + B 1 + C 9 + D 42 = 56  (NO_DPI 이면 52)
        //----------------------------------------------------------------------
        if (err_cnt == 0) $display("[ex7_6] PASS  checks=%0d", chk_cnt);    // [ex7_6] PASS  checks=56
        else              $display("[ex7_6] FAIL  errors=%0d checks=%0d", err_cnt, chk_cnt);
        $finish;
    end

    //==========================================================================
    // 파형 / 타임아웃 (전체 약 10 us 예상)
    //==========================================================================
    initial begin
        $dumpfile("ex7_6.vcd");
        $dumpvars(0, ex7_6);
    end

    initial begin
        #200us;
        $display("[ex7_6] TIMEOUT");
        $finish;
    end

endmodule
