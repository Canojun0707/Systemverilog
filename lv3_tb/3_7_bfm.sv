//==============================================================================
// 파일 : 3_7_bfm.sv
// 주제 : [Lv.3 / 3-7] BFM (bus-functional model)
// 실행 : xrun -sv 3_7_bfm.sv -top ex3_7
//        (xsim) xvlog -sv 3_7_bfm.sv ; xelab ex3_7 -s ex3_7 ; xsim ex3_7 -R
//------------------------------------------------------------------------------
// 핵심 요약
//   - BFM : 버스 프로토콜(핀 흔들기)을 task 안에 숨기고, 테스트는 write(addr, data) /
//           read(addr, data) 같은 "트랜잭션" 만 부르게 하는 TB 부품.
//   - master BFM : interface 안의 task + clocking block 으로 만든다 (race 없음, 3-6).
//   - slave(responder) BFM : RTL slave 와 "같은 포트" 를 가진 TB 모듈.
//       → RTL 이 없어도 master 쪽을 먼저 검증할 수 있고, RTL 과 바꿔 끼울 수 있다.
//   - monitor : 버스를 관찰만 해서 트랜잭션 개수 집계 + 프로토콜 규칙 검사.
//   - 이 파일의 버스는 "단순화한 APB 유사 버스" 다. AMBA APB 스펙(RTL/04_AMBA)과
//     대조하지 않았다. PPROT/PSTRB/PSLVERR 없음, 전송 사이 IDLE 1 사이클 고정.
//   - Lv.4 에서는 같은 일을 class(driver/monitor) + virtual interface 로 다시 만든다.
//==============================================================================
`timescale 1ns/1ps


//------------------------------------------------------------------------------
// 1. 왜 BFM 인가
//
//   핀 수준 TB (Lv.1~2 방식)
//       @(negedge clk) psel = 1; pwrite = 1; paddr = 4; pwdata = 32'h...;
//       @(negedge clk) penable = 1;
//       wait (pready); ...                      ← 테스트마다 이 10 줄을 복사
//   BFM 사용
//       u_apb.write(4'h4, 32'hCAFE_F00D);       ← 한 줄. 프로토콜은 BFM 한 곳에만
//
//   | 항목            | 핀 수준 TB                | BFM                                  |
//   |-----------------|---------------------------|--------------------------------------|
//   | 테스트 가독성   | 신호 나열, 의도가 묻힘     | write/read 로 의도가 보임            |
//   | 프로토콜 버그   | 복사한 곳마다 따로 수정    | BFM 한 곳만 수정                     |
//   | 타이밍 실수     | 테스트마다 race 위험       | clocking block 으로 한 번만 맞춤     |
//   | 재사용          | 거의 불가                  | 같은 버스를 쓰는 다른 블록에 재사용  |
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 2. 단순화 APB 유사 버스 (이 파일 전용 규칙)
//
//   신호 : psel, penable, pwrite, paddr, pwdata (master → slave)
//          prdata, pready                       (slave → master)
//
//   상태 : IDLE (psel=0) → SETUP (psel=1, penable=0, 1 사이클)
//          → ACCESS (psel=1, penable=1, pready=1 이 될 때까지 유지) → IDLE
//   - SETUP 에서 정한 paddr/pwrite/pwdata 는 ACCESS 가 끝날 때까지 바꾸지 않는다.
//   - 전송 완료 = posedge 에서 psel && penable && pready.
//   - read 데이터는 완료 에지에서 prdata 를 잡는다.
//   - 이 BFM 은 전송 사이에 IDLE 를 항상 1 사이클 넣는다 (실제 APB 는 연속 전송도 가능).
//
//   WAIT_CYC=1 인 RTL slave 와의 write (각 에지에서 "에지 직전" 값)
//
//      edge (time) :  E0(35)  E1(45)  E2(55)   E3(65)   E4(75)
//      psel        :  0       1       1        1        0
//      penable     :  0       0       1        1        0
//      pready      :  0       0       0        1        0
//      phase       :  IDLE    SETUP   ACCESS   ACCESS   IDLE
//                                     (wait)   (완료 → reg 갱신)
//      BFM 구동    :  SETUP   penable           idle     다음 SETUP   (mcb 구동, 핀은 +1ns)
//                     (→36)   (→46)             (→66)    (→76)
//      BFM 샘플    :                  pready=0 pready=1
//                                     (대기)   (완료)
//
//   → write/read 한 번 = 4 사이클 (SETUP 1 + ACCESS 1+wait + IDLE 1, 호출 에지 포함)
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 3. DUT : 4 워드 레지스터 파일 (APB 유사 slave)
//
//      주소   이름    속성  리셋값
//      0x0    CTRL    RW    0
//      0x4    DATA0   RW    0
//      0x8    DATA1   RW    0
//      0xC    ID      RO    ID_VALUE (write 무시)
//
//   - 주소 하위 2비트(바이트 오프셋)는 무시 → 0x5 는 DATA0 (TB 에서 확인)
//   - WAIT_CYC : ACCESS 에서 pready 를 몇 사이클 늦게 올릴지 (0 이면 wait 없음)
//   - prdata 는 조합 출력 : psel && !pwrite 동안 선택된 레지스터 값
//------------------------------------------------------------------------------
module apb_regfile #(
    parameter int            AW       = 4,
    parameter int            DW       = 32,
    parameter int            WAIT_CYC = 1,
    parameter logic [DW-1:0] ID_VALUE = 32'hA5A5_0001
) (
    input  logic          iPCLK,
    input  logic          iPRESET_N,
    input  logic          iPSEL,
    input  logic          iPENABLE,
    input  logic          iPWRITE,
    input  logic [AW-1:0] iPADDR,
    input  logic [DW-1:0] iPWDATA,
    output logic [DW-1:0] oPRDATA,
    output logic          oPREADY
);
    //==========================================================================
    // 폭 유도 : DW=32 → 바이트 오프셋 2비트, AW=4 → 인덱스 2비트, 레지스터 4개
    //==========================================================================
    localparam int BW     = $clog2(DW / 8);
    localparam int IW     = AW - BW;
    localparam int NREG   = 1 << IW;
    localparam int ID_IDX = NREG - 1;
    localparam int WCW    = (WAIT_CYC > 0) ? $clog2(WAIT_CYC + 1) : 1;

    logic [DW-1:0]  regs [NREG];        // regs[ID_IDX] 는 쓰이지 않음 → 합성 시 상수로 제거
    logic [IW-1:0]  idx;
    logic           access;
    logic           wr_fire;
    logic [WCW-1:0] wait_cnt;

    assign idx     = iPADDR[AW-1:BW];
    assign access  = iPSEL && iPENABLE;
    assign oPREADY = (wait_cnt == WCW'(WAIT_CYC));
    assign wr_fire = access && iPWRITE && oPREADY && (idx != IW'(ID_IDX));

    //==========================================================================
    // wait 카운터 : ACCESS 인데 아직 ready 가 아니면 +1, 완료/IDLE 이면 0
    //   WAIT_CYC=1 : ACCESS 첫 사이클 cnt=0(ready=0) → 다음 사이클 cnt=1(ready=1)
    //   WAIT_CYC=0 : cnt 는 항상 0 = WAIT_CYC → ready 항상 1
    //==========================================================================
    always_ff @(posedge iPCLK or negedge iPRESET_N) begin
        if (!iPRESET_N)              wait_cnt <= '0;
        else if (access && !oPREADY) wait_cnt <= wait_cnt + 1'b1;
        else                         wait_cnt <= '0;
    end

    //==========================================================================
    // 레지스터 쓰기 (완료 에지에서만)
    //==========================================================================
    always_ff @(posedge iPCLK or negedge iPRESET_N) begin
        if (!iPRESET_N) begin
            for (int i = 0; i < NREG; i++) regs[i] <= '0;
        end else if (wr_fire) begin
            regs[idx] <= iPWDATA;
        end
    end

    //==========================================================================
    // 읽기 mux (조합) : 모든 경로에 값 할당 → 래치 없음
    //==========================================================================
    always_comb begin
        oPRDATA = '0;
        if (iPSEL && !iPWRITE) begin
            if (idx == IW'(ID_IDX)) oPRDATA = ID_VALUE;
            else                    oPRDATA = regs[idx];
        end
    end
endmodule


//------------------------------------------------------------------------------
// 4. interface + master BFM
//
//   - master 출력은 clocking mcb 로만 구동 (output #1 : 에지 1ns 뒤 핀 변경)
//   - slave 출력(prdata, pready) 은 연결된 slave(RTL 또는 slave BFM) 가 포트로 구동
//     → interface 안에 "slave 구동용 clocking" 을 두지 않는다.
//       RTL slave 가 continuous 로 구동하는 변수를 clocking 이 또 구동하면
//       다중 드라이버 에러가 날 수 있기 때문. slave BFM 은 자기 모듈 안에 clocking 을 둔다.
//
//   BFM task 사용 규칙
//     - mcb 에지에 정렬된 상태에서 호출하고, 끝나면 에지에 정렬된 상태로 돌아온다.
//       → write; read; write; ... 를 그냥 이어서 불러도 된다.
//     - 한 interface 인스턴스를 두 프로세스가 동시에 쓰면 안 된다 (버스 하나 = 드라이버 하나).
//       동시에 쓰려면 semaphore 로 잠그거나 sequencer(UVM) 가 중재해야 한다.
//------------------------------------------------------------------------------
interface apb_if #(
    parameter int AW = 4,
    parameter int DW = 32
) (
    input logic iPCLK,
    input logic iPRESET_N
);
    localparam int PREADY_TIMEOUT = 16;     // pready 를 이 사이클 넘게 못 받으면 BFM 에러

    // master → slave (mcb 로만 구동)
    logic          psel    = 1'b0;
    logic          penable = 1'b0;
    logic          pwrite  = 1'b0;
    logic [AW-1:0] paddr   = '0;
    logic [DW-1:0] pwdata  = '0;
    // slave → master (slave 포트가 구동)
    logic [DW-1:0] prdata;
    logic          pready;

    int            bfm_err = 0;             // BFM 자체가 발견한 에러 (timeout)

    clocking mcb @(posedge iPCLK);
        default input #1step output #1;
        output psel, penable, pwrite, paddr, pwdata;
        input  prdata, pready;
    endclocking

    clocking mon_cb @(posedge iPCLK);
        default input #1step;
        input iPRESET_N, psel, penable, pwrite, paddr, pwdata, prdata, pready;
    endclocking

    modport master  (clocking mcb, input iPRESET_N,
                     import wait_reset_release, idle, write, read);
    modport monitor (clocking mon_cb);
    modport slave   (input  iPCLK, iPRESET_N, psel, penable, pwrite, paddr, pwdata,
                     output prdata, pready);

    //--------------------------------------------------------------------------
    // 4-1. 리셋 해제 대기 : 리셋이 풀린 뒤 첫 mcb 에지에 정렬해서 돌아온다
    //--------------------------------------------------------------------------
    task automatic wait_reset_release();
        @(mcb);
        while (iPRESET_N !== 1'b1) @(mcb);
    endtask

    //--------------------------------------------------------------------------
    // 4-2. n 사이클 쉬기 (default clocking 이 있으면 ##n 과 같다)
    //--------------------------------------------------------------------------
    task automatic idle(input int n);
        repeat (n) @(mcb);
    endtask

    //--------------------------------------------------------------------------
    // 4-3. ACCESS 에서 pready 기다리기 (timeout 보호)
    //   mcb.pready 는 에지 직전 값 → "이번 에지에서 전송이 완료되는가" 와 정확히 같다
    //   나쁜 예 : while (!pready) @(posedge iPCLK);   ← 핀을 직접 읽으면 slave 가 같은 에지에
    //             pready 를 바꾸는 방식(blocking 구동, 클럭 생성 방식 등)에 따라 옛 값/새 값이
    //             갈린다 (3-6 의 race). cb 의 #1step 샘플은 항상 에지 직전 값.
    //--------------------------------------------------------------------------
    task automatic wait_ready();
        int n;
        n = 0;
        while (mcb.pready !== 1'b1) begin
            if (n == PREADY_TIMEOUT) begin
                bfm_err++;
                $display("%t [apb_bfm] ERROR pready timeout addr=%h", $time, paddr);
                return;
            end
            n++;
            @(mcb);
        end
    endtask

    //--------------------------------------------------------------------------
    // 4-4. write 트랜잭션
    //   한 에지에서 한 clockvar 는 한 번만 구동 (3-6 의 나쁜 예 3)
    //   → 끝의 IDLE 구동(완료 에지)과 다음 호출의 SETUP 구동(그 다음 에지)이 겹치지 않는다
    //--------------------------------------------------------------------------
    task automatic write(input logic [AW-1:0] addr, input logic [DW-1:0] data);
        // SETUP
        mcb.psel    <= 1'b1;
        mcb.penable <= 1'b0;
        mcb.pwrite  <= 1'b1;
        mcb.paddr   <= addr;
        mcb.pwdata  <= data;
        @(mcb);
        // ACCESS
        mcb.penable <= 1'b1;
        @(mcb);
        wait_ready();
        // IDLE
        mcb.psel    <= 1'b0;
        mcb.penable <= 1'b0;
        @(mcb);
    endtask

    //--------------------------------------------------------------------------
    // 4-5. read 트랜잭션 : 완료 에지의 prdata(에지 직전 값)를 돌려준다
    //   pwdata 는 건드리지 않는다 (read 에서는 의미 없음, 불필요한 토글 방지)
    //--------------------------------------------------------------------------
    task automatic read(input logic [AW-1:0] addr, output logic [DW-1:0] data);
        // SETUP
        mcb.psel    <= 1'b1;
        mcb.penable <= 1'b0;
        mcb.pwrite  <= 1'b0;
        mcb.paddr   <= addr;
        @(mcb);
        // ACCESS
        mcb.penable <= 1'b1;
        @(mcb);
        wait_ready();
        data = mcb.prdata;
        // IDLE
        mcb.psel    <= 1'b0;
        mcb.penable <= 1'b0;
        @(mcb);
    endtask

endinterface


//------------------------------------------------------------------------------
// 5. slave(responder) BFM : apb_regfile 과 "같은 포트" 의 TB 모듈
//
//   - 메모리 : 연관 배열 (쓴 주소만 저장, 안 쓴 주소 read → DEFAULT_RDATA)
//   - wait   : 전송마다 0 ~ MAX_WAIT 사이클 무작위 (seed 의존)
//   - 자기 모듈 안에 clocking scb 를 두고 자기 출력 포트만 구동한다.
//
//   타이밍 (n_wait=1 예)
//      edge   :  S0          S1             S2
//      샘플   :  SETUP 감지  ACCESS(wait)   ACCESS(완료)
//      구동   :  (없음)      pready<=1      pready<=0, write 면 mem 갱신
//                            prdata<=값
//
//   용도 : RTL slave 가 아직 없을 때 master 쪽(RTL master 나 master BFM)을 먼저 검증,
//          또는 무작위 wait 처럼 RTL 로 만들기 귀찮은 상황을 만든다.
//------------------------------------------------------------------------------
module apb_slave_bfm #(
    parameter int            AW            = 4,
    parameter int            DW            = 32,
    parameter int            MAX_WAIT      = 3,
    parameter logic [DW-1:0] DEFAULT_RDATA = 32'hDEAD_BEEF
) (
    input  logic          iPCLK,
    input  logic          iPRESET_N,
    input  logic          iPSEL,
    input  logic          iPENABLE,
    input  logic          iPWRITE,
    input  logic [AW-1:0] iPADDR,
    input  logic [DW-1:0] iPWDATA,
    output logic [DW-1:0] oPRDATA,
    output logic          oPREADY
);
    logic [DW-1:0] mem [logic [AW-1:0]];
    int            n_wait;
    logic          t_write;
    logic [AW-1:0] t_addr;
    int            xfer_cnt = 0;            // 처리한 전송 수
    int            wait_sum = 0;            // 넣은 wait 사이클 합

    clocking scb @(posedge iPCLK);
        default input #1step output #1;
        input  iPRESET_N, iPSEL, iPENABLE, iPWRITE, iPADDR, iPWDATA;
        output oPRDATA, oPREADY;
    endclocking

    // backdoor 읽기 : 버스를 거치지 않고 내용 확인 (TB 디버그용)
    function automatic logic [DW-1:0] peek(input logic [AW-1:0] a);
        if (mem.exists(a)) return mem[a];
        else               return DEFAULT_RDATA;
    endfunction

    initial begin
        oPRDATA = '0;
        oPREADY = 1'b0;
        forever begin
            @(scb);
            if (scb.iPRESET_N === 1'b1 && scb.iPSEL === 1'b1 && scb.iPENABLE === 1'b0) begin
                // SETUP 을 본 에지 : 주소/방향 확보, wait 수 결정
                t_write = scb.iPWRITE;
                t_addr  = scb.iPADDR;
                n_wait  = $urandom_range(MAX_WAIT, 0);
                repeat (n_wait) @(scb);                 // 이 동안 pready=0
                scb.oPREADY <= 1'b1;
                if (!t_write) scb.oPRDATA <= peek(t_addr);
                @(scb);                                 // 완료 에지
                if (t_write) mem[t_addr] = scb.iPWDATA; // master 가 ACCESS 내내 유지한 값
                scb.oPREADY <= 1'b0;
                xfer_cnt++;
                wait_sum += n_wait;
            end
        end
    end
endmodule


//------------------------------------------------------------------------------
// 6. monitor + 프로토콜 체커 (관찰 전용)
//
//   매 에지 mon_cb 로 "에지 직전" 값을 보고 아래 규칙을 검사한다.
//     R1 : penable=1 이면 psel=1
//     R2 : 직전 샘플이 SETUP 이면 이번엔 ACCESS (psel=1, penable=1)
//     R3 : 직전 샘플이 SETUP 또는 wait 중 ACCESS 면 paddr/pwrite/(write 면 pwdata) 유지
//   완료(psel && penable && pready) 를 보면 write/read 개수를 센다.
//   log_en=1 이면 완료 트랜잭션을 출력 (TB 가 계층 참조로 끄고 켠다)
//------------------------------------------------------------------------------
module apb_monitor #(
    parameter int    AW   = 4,
    parameter int    DW   = 32,
    parameter string NAME = "mon"
) (
    apb_if.monitor bus
);
    bit            log_en     = 1'b1;
    int            wr_cnt     = 0;
    int            rd_cnt     = 0;
    int            err_cnt    = 0;
    bit            prev_setup = 1'b0;
    bit            prev_hold  = 1'b0;      // 다음 샘플에서 주소/데이터가 유지돼야 하는가
    logic          prev_write;
    logic [AW-1:0] prev_addr;
    logic [DW-1:0] prev_wdata;

    task automatic proto_err(input string msg);
        err_cnt++;
        $display("%t [%s] PROTOCOL ERROR %s", $time, NAME, msg);
    endtask

    always @(bus.mon_cb) begin
        if (bus.mon_cb.iPRESET_N !== 1'b1) begin
            prev_setup = 1'b0;
            prev_hold  = 1'b0;
        end else begin
            if (bus.mon_cb.penable === 1'b1 && bus.mon_cb.psel !== 1'b1)
                proto_err("R1 penable without psel");
            if (prev_setup && !(bus.mon_cb.psel === 1'b1 && bus.mon_cb.penable === 1'b1))
                proto_err("R2 SETUP not followed by ACCESS");
            if (prev_hold && (bus.mon_cb.pwrite !== prev_write || bus.mon_cb.paddr !== prev_addr ||
                              (prev_write && bus.mon_cb.pwdata !== prev_wdata)))
                proto_err("R3 addr/ctrl/data changed during transfer");

            if (bus.mon_cb.psel === 1'b1 && bus.mon_cb.penable === 1'b1 && bus.mon_cb.pready === 1'b1) begin
                if (bus.mon_cb.pwrite) begin
                    wr_cnt++;
                    if (log_en) $display("%t [%s] WRITE addr=%h data=%h", $time, NAME,
                                         bus.mon_cb.paddr, bus.mon_cb.pwdata);
                end else begin
                    rd_cnt++;
                    if (log_en) $display("%t [%s] READ  addr=%h data=%h", $time, NAME,
                                         bus.mon_cb.paddr, bus.mon_cb.prdata);
                end
            end

            prev_setup = (bus.mon_cb.psel === 1'b1 && bus.mon_cb.penable === 1'b0);
            prev_hold  = prev_setup ||
                         (bus.mon_cb.psel === 1'b1 && bus.mon_cb.penable === 1'b1 && bus.mon_cb.pready !== 1'b1);
            prev_write = bus.mon_cb.pwrite;
            prev_addr  = bus.mon_cb.paddr;
            prev_wdata = bus.mon_cb.pwdata;
        end
    end
endmodule


//------------------------------------------------------------------------------
// 7. BFM (task) vs driver class (Lv.4)
//
//   | 항목          | BFM task (이 파일)                  | driver class + virtual interface (Lv.4~5) |
//   |---------------|-------------------------------------|-------------------------------------------|
//   | 위치          | interface / module 안 (정적)        | class 객체 (실행 중 생성)                 |
//   | 트랜잭션 표현 | task 인자 (addr, data)              | transaction 객체 (랜덤화, 복사, 비교)     |
//   | 다형성        | 없음 (task 교체 = 코드 수정)        | 상속·override 로 동작 교체               |
//   | 자극 생성     | 테스트가 직접 호출                  | generator/sequence → mailbox → driver    |
//   | 재사용        | 같은 버스의 다른 TB 정도            | agent 로 묶어 프로젝트 간 재사용          |
//   | 학습 비용     | 낮음, 바로 사용                     | OOP + 구조 이해 필요                      |
//
//   핵심 : driver class 의 run() 안에서 하는 일은 결국 이 파일의 write/read 와 같다.
//          vif.mcb.psel <= 1; @(vif.mcb); ... → BFM 을 이해하면 driver 는 "감싸는 방법" 만 남는다.
//   추천 : 블록 단위 빠른 검증·디버그 = BFM task, 랜덤/커버리지/재사용 = class (Lv.4 이후).
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 8. TB
//
//   ex3_7
//    ├─ u_apb_a (apb_if) : master BFM ──▶ dut       (apb_regfile, WAIT_CYC=1)
//    │                     u_mon_a     (관찰)
//    └─ u_apb_b (apb_if) : master BFM ──▶ u_slv_bfm (apb_slave_bfm, wait 0~3 랜덤)
//                          u_mon_b     (관찰)
//
//   A. 버스 A directed : ID/리셋값/RW/RO/비정렬 주소      (check 7)
//   B. 버스 B directed : 트랜잭션 큐(struct) 로 실행     (check 2)
//   C. 두 버스 동시 랜덤 (fork/join) : write 후 read 20 번씩 (check 40)
//   D. monitor/BFM 집계 확인                             (check 9)
//------------------------------------------------------------------------------
module ex3_7;

    //==========================================================================
    // 파라미터·신호 선언
    //==========================================================================
    localparam int            AW            = 4;
    localparam int            DW            = 32;
    localparam int            WAIT_CYC      = 1;
    localparam int            MAX_WAIT      = 3;
    localparam int            BW            = $clog2(DW / 8);         // 바이트 오프셋 2비트
    localparam int            NREG          = (1 << AW) / (DW / 8);   // 4
    localparam int            ID_IDX        = NREG - 1;
    localparam int            NRAND         = 20;
    localparam logic [DW-1:0] ID_VALUE      = 32'hA5A5_0001;
    localparam logic [DW-1:0] DEFAULT_RDATA = 32'hDEAD_BEEF;

    localparam logic [AW-1:0] ADDR_CTRL  = 4'h0;
    localparam logic [AW-1:0] ADDR_DATA0 = 4'h4;
    localparam logic [AW-1:0] ADDR_DATA1 = 4'h8;
    localparam logic [AW-1:0] ADDR_ID    = 4'hC;

    // 트랜잭션 표현 : read 일 때 data 는 "기대값"
    typedef struct {
        bit            write;
        logic [AW-1:0] addr;
        logic [DW-1:0] data;
    } apb_txn_t;

    logic          clk = 1'b0;
    logic          rst_n;

    logic [DW-1:0] rdata;
    logic [DW-1:0] ref_a [NREG];                // 버스 A 참조 모델 (레지스터 파일)
    logic [DW-1:0] ref_b [logic [AW-1:0]];      // 버스 B 참조 모델 (주소별 메모리)
    apb_txn_t      txq_b [$];

    int            err_cnt = 0;
    int            chk_cnt = 0;

    //==========================================================================
    // interface / DUT / BFM / monitor 인스턴스
    //==========================================================================
    apb_if #(.AW(AW), .DW(DW)) u_apb_a (
    /*  input   */  .iPCLK     (clk  ),
    /*  input   */  .iPRESET_N (rst_n)
    );
    apb_if #(.AW(AW), .DW(DW)) u_apb_b (
    /*  input   */  .iPCLK     (clk  ),
    /*  input   */  .iPRESET_N (rst_n)
    );

    apb_regfile #(
        .AW       (AW      ),
        .DW       (DW      ),
        .WAIT_CYC (WAIT_CYC),
        .ID_VALUE (ID_VALUE)
    ) dut (
    /*  input   */  .iPCLK     (clk            ),
    /*  input   */  .iPRESET_N (rst_n          ),
    /*  input   */  .iPSEL     (u_apb_a.psel   ),
    /*  input   */  .iPENABLE  (u_apb_a.penable),
    /*  input   */  .iPWRITE   (u_apb_a.pwrite ),
    /*  input   */  .iPADDR    (u_apb_a.paddr  ),
    /*  input   */  .iPWDATA   (u_apb_a.pwdata ),
    /*  output  */  .oPRDATA   (u_apb_a.prdata ),
    /*  output  */  .oPREADY   (u_apb_a.pready )
    );

    // RTL slave 와 포트가 같다 → 연결 코드도 똑같은 모양
    apb_slave_bfm #(
        .AW            (AW           ),
        .DW            (DW           ),
        .MAX_WAIT      (MAX_WAIT     ),
        .DEFAULT_RDATA (DEFAULT_RDATA)
    ) u_slv_bfm (
    /*  input   */  .iPCLK     (clk            ),
    /*  input   */  .iPRESET_N (rst_n          ),
    /*  input   */  .iPSEL     (u_apb_b.psel   ),
    /*  input   */  .iPENABLE  (u_apb_b.penable),
    /*  input   */  .iPWRITE   (u_apb_b.pwrite ),
    /*  input   */  .iPADDR    (u_apb_b.paddr  ),
    /*  input   */  .iPWDATA   (u_apb_b.pwdata ),
    /*  output  */  .oPRDATA   (u_apb_b.prdata ),
    /*  output  */  .oPREADY   (u_apb_b.pready )
    );

    apb_monitor #(.AW(AW), .DW(DW), .NAME("mon_a")) u_mon_a (
    /*  intf    */  .bus (u_apb_a)
    );
    apb_monitor #(.AW(AW), .DW(DW), .NAME("mon_b")) u_mon_b (
    /*  intf    */  .bus (u_apb_b)
    );

    //==========================================================================
    // 클럭 : posedge 5, 15, 25, 35 ...
    //==========================================================================
    always #5 clk = ~clk;

    //==========================================================================
    // 공용 task / function
    //==========================================================================
    task automatic check(input string tag, input logic [DW-1:0] got, input logic [DW-1:0] exp);
        chk_cnt++;
        if (got !== exp) begin
            err_cnt++;
            $display("%t ERROR %s got=%h exp=%h", $time, tag, got, exp);
        end
    endtask

    function automatic apb_txn_t mk_txn(input bit w, input logic [AW-1:0] a, input logic [DW-1:0] d);
        apb_txn_t t;
        t.write = w;
        t.addr  = a;
        t.data  = d;
        return t;
    endfunction

    // 버스 A 랜덤 : 무작위 레지스터에 write → 무작위 레지스터 read 후 모델과 비교
    task automatic random_a(input int n);
        int unsigned   idx;
        logic [AW-1:0] addr;
        logic [DW-1:0] data;
        logic [DW-1:0] got;
        logic [DW-1:0] exp;
        for (int i = 0; i < n; i++) begin
            idx  = $urandom_range(NREG - 1, 0);
            addr = AW'(idx * (DW / 8));
            data = $urandom;
            u_apb_a.write(addr, data);
            if (idx != ID_IDX) ref_a[idx] = data;       // ID 는 RO → 모델도 갱신 안 함

            idx  = $urandom_range(NREG - 1, 0);
            addr = AW'(idx * (DW / 8));
            u_apb_a.read(addr, got);
            exp  = (idx == ID_IDX) ? ID_VALUE : ref_a[idx];
            check($sformatf("A rand[%0d] addr=%h", i, addr), got, exp);
        end
    endtask

    // 버스 B 랜덤 : 바이트 주소 전체(0~15)를 key 로 쓰는 메모리 모델
    task automatic random_b(input int n);
        logic [AW-1:0] addr;
        logic [DW-1:0] data;
        logic [DW-1:0] got;
        logic [DW-1:0] exp;
        for (int i = 0; i < n; i++) begin
            addr = AW'($urandom_range((1 << AW) - 1, 0));
            data = $urandom;
            u_apb_b.write(addr, data);
            ref_b[addr] = data;

            addr = AW'($urandom_range((1 << AW) - 1, 0));
            u_apb_b.read(addr, got);
            exp  = ref_b.exists(addr) ? ref_b[addr] : DEFAULT_RDATA;
            check($sformatf("B rand[%0d] addr=%h", i, addr), got, exp);
        end
    endtask

    //==========================================================================
    // 자극 + 검사
    //==========================================================================
    initial begin
        $timeformat(-9, 0, " ns", 8);
        foreach (ref_a[i]) ref_a[i] = '0;           // DUT 리셋값과 같게

        rst_n = 1'b0;
        repeat (3) @(posedge clk);
        @(negedge clk) rst_n = 1'b1;                // 30ns
        u_apb_a.wait_reset_release();               // 35ns 에지에 정렬 (u_apb_b 도 같은 clk)

        //----------------------------------------------------------------------
        // A. 버스 A directed (전송 1 번 = 40ns, 완료 시각 = 시작 + 30ns)
        //    u_mon_a 출력 (시각은 결정적)
        //          65 ns [mon_a] READ  addr=c data=a5a50001
        //         105 ns [mon_a] READ  addr=0 data=00000000
        //         145 ns [mon_a] WRITE addr=0 data=12345678
        //         185 ns [mon_a] READ  addr=0 data=12345678
        //         225 ns [mon_a] WRITE addr=4 data=cafef00d
        //         265 ns [mon_a] WRITE addr=8 data=000000ff
        //         305 ns [mon_a] READ  addr=4 data=cafef00d
        //         345 ns [mon_a] READ  addr=8 data=000000ff
        //         385 ns [mon_a] WRITE addr=c data=ffffffff
        //         425 ns [mon_a] READ  addr=c data=a5a50001
        //         465 ns [mon_a] READ  addr=5 data=cafef00d
        //----------------------------------------------------------------------
        u_apb_a.read (ADDR_ID, rdata);
        check("A ID",          rdata, ID_VALUE);
        u_apb_a.read (ADDR_CTRL, rdata);
        check("A CTRL reset",  rdata, '0);

        u_apb_a.write(ADDR_CTRL, 32'h1234_5678);
        ref_a[ADDR_CTRL[AW-1:BW]] = 32'h1234_5678;
        u_apb_a.read (ADDR_CTRL, rdata);
        check("A CTRL",        rdata, 32'h1234_5678);

        u_apb_a.write(ADDR_DATA0, 32'hCAFE_F00D);
        ref_a[ADDR_DATA0[AW-1:BW]] = 32'hCAFE_F00D;
        u_apb_a.write(ADDR_DATA1, 32'h0000_00FF);
        ref_a[ADDR_DATA1[AW-1:BW]] = 32'h0000_00FF;
        u_apb_a.read (ADDR_DATA0, rdata);
        check("A DATA0",       rdata, 32'hCAFE_F00D);
        u_apb_a.read (ADDR_DATA1, rdata);
        check("A DATA1",       rdata, 32'h0000_00FF);

        u_apb_a.write(ADDR_ID, 32'hFFFF_FFFF);      // RO : 무시돼야 함
        u_apb_a.read (ADDR_ID, rdata);
        check("A ID RO",       rdata, ID_VALUE);

        u_apb_a.read (4'h5, rdata);                 // 하위 2비트 무시 → DATA0
        check("A unaligned",   rdata, 32'hCAFE_F00D);

        //----------------------------------------------------------------------
        // B. 버스 B directed : 트랜잭션을 큐에 담아 두고 차례로 실행
        //    (Lv.4 의 "transaction 객체 → driver" 구조의 예고편)
        //    wait 가 랜덤이라 u_mon_b 출력 시각은 seed 에 따라 다르다
        //      [mon_b] READ  addr=8 data=deadbeef
        //      [mon_b] WRITE addr=8 data=5555aaaa
        //      [mon_b] READ  addr=8 data=5555aaaa
        //----------------------------------------------------------------------
        //    버스를 바꿀 때 주의 : 지금 프로세스는 u_apb_a.mcb 이벤트로 깨어난 상태다.
        //    같은 posedge 의 u_apb_b.mcb 가 "이미" trigger 됐는지는 실행 순서에 달려 있다.
        //    (아직이면 @(u_apb_b.mcb) 가 같은 시각에 바로 돌아와 SETUP/ACCESS 구동이 한 에지에 겹친다)
        //    → negedge 로 한 번 비켜선 뒤 u_apb_b 의 mcb 로 다시 정렬하면 결정적이다.
        @(negedge clk);
        u_apb_b.idle(1);

        txq_b.push_back(mk_txn(1'b0, 4'h8, DEFAULT_RDATA));    // 안 쓴 주소 → 기본값
        txq_b.push_back(mk_txn(1'b1, 4'h8, 32'h5555_AAAA));
        txq_b.push_back(mk_txn(1'b0, 4'h8, 32'h5555_AAAA));

        foreach (txq_b[i]) begin
            if (txq_b[i].write) begin
                u_apb_b.write(txq_b[i].addr, txq_b[i].data);
                ref_b[txq_b[i].addr] = txq_b[i].data;
            end else begin
                u_apb_b.read(txq_b[i].addr, rdata);
                check($sformatf("B txq[%0d]", i), rdata, txq_b[i].data);
            end
        end

        //----------------------------------------------------------------------
        // C. 두 버스 동시 랜덤 : 버스가 다르므로 BFM 을 동시에 불러도 된다
        //    (같은 버스를 두 가지에서 부르면 신호가 섞인다 → 금지)
        //----------------------------------------------------------------------
        u_mon_a.log_en = 1'b0;
        u_mon_b.log_en = 1'b0;
        //    각 가지는 자기 버스의 mcb 에 먼저 정렬한다 (위 B 와 같은 이유)
        @(negedge clk);
        fork
            begin u_apb_a.idle(1); random_a(NRAND); end
            begin u_apb_b.idle(1); random_b(NRAND); end
        join

        //----------------------------------------------------------------------
        // D. 집계 확인
        //   버스 A : write 4 + 20 = 24, read 7 + 20 = 27
        //   버스 B : write 1 + 20 = 21, read 2 + 20 = 22, slave BFM 처리 43
        //----------------------------------------------------------------------
        check("mon_a wr_cnt",  u_mon_a.wr_cnt,    4 + NRAND);
        check("mon_a rd_cnt",  u_mon_a.rd_cnt,    7 + NRAND);
        check("mon_b wr_cnt",  u_mon_b.wr_cnt,    1 + NRAND);
        check("mon_b rd_cnt",  u_mon_b.rd_cnt,    2 + NRAND);
        check("mon_a err",     u_mon_a.err_cnt,   0);
        check("mon_b err",     u_mon_b.err_cnt,   0);
        check("bfm_a err",     u_apb_a.bfm_err,   0);
        check("bfm_b err",     u_apb_b.bfm_err,   0);
        check("slv xfer",      u_slv_bfm.xfer_cnt, 3 + 2 * NRAND);

        $display("slave BFM : xfer=%0d wait_sum=%0d (wait_sum 은 seed 의존)",
                 u_slv_bfm.xfer_cnt, u_slv_bfm.wait_sum);
                                                    // slave BFM : xfer=43 wait_sum=(랜덤)

        //----------------------------------------------------------------------
        // 결과 : 7 + 2 + 40 + 9 = 58
        //----------------------------------------------------------------------
        if (err_cnt == 0) $display("[ex3_7] PASS  checks=%0d", chk_cnt);     // [ex3_7] PASS  checks=58
        else              $display("[ex3_7] FAIL  errors=%0d checks=%0d", err_cnt, chk_cnt);
        $finish;
    end

    initial begin
        $dumpfile("ex3_7.vcd");
        $dumpvars(0, ex3_7);
    end

    initial begin
        #200us;
        $display("[ex3_7] TIMEOUT");
        $finish;
    end

endmodule
