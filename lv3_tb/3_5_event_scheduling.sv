//==============================================================================
// 파일 : 3_5_event_scheduling.sv
// 주제 : [Lv.3 / 3-5] 시뮬레이션 시간과 이벤트 스케줄링
// 실행 : xrun -sv 3_5_event_scheduling.sv -top ex3_5
//        (xsim) xvlog -sv 3_5_event_scheduling.sv; xelab ex3_5 -s ex3_5; xsim ex3_5 -R
//------------------------------------------------------------------------------
// 핵심 요약
//   - 시뮬레이터는 "시간 칸(time slot)" 하나 안에서도 정해진 영역(region) 순서로 일을 한다.
//       Preponed → Active → Inactive → NBA → Observed → Reactive → Postponed
//   - 같은 영역 안의 프로세스 실행 순서는 표준이 정하지 않는다 → 여기서 race 가 생긴다.
//   - blocking(=) 은 Active 에서 즉시, nonblocking(<=) 은 오른쪽만 즉시 계산하고 대입은 NBA 에서.
//     → 플롭 출력을 <= 로 만들면 같은 에지의 다른 프로세스는 모두 "에지 직전 값" 을 본다.
//   - #0 은 Inactive 로 한 칸 미루는 것뿐. 상대도 #0 을 쓰면 다시 race. 쓰지 않는다.
//   - $display = 지금(Active), $strobe = 칸 끝(Postponed), $monitor = 칸 끝 + 값이 바뀐 칸만.
//   - TB 규칙 : 입력은 negedge 또는 <= 로 구동, 출력은 posedge 에서 읽거나 clocking block(3-6).
//   - 이 파일의 데모는 "결정적(deterministic)" 인 것만 PASS/FAIL 로 검사하고,
//     race 데모 결과는 "(시뮬레이터 의존)" 이라고 표시해서 참고로만 출력한다.
//==============================================================================
`timescale 1ns/1ps


//------------------------------------------------------------------------------
// 1. 시간 칸(time slot) 하나의 영역 (IEEE 1800-2012 4.4 절, 단순화)
//
//   시간 T
//   ┌──────────────────────────────────────────────────────────────────────┐
//   │ Preponed  : 값 "샘플" 만. 동시 assertion(SVA)·clocking block 입력이      │
//   │             여기서 값을 읽는다 → T 에서 무슨 일이 생겨도 "직전 값"        │
//   ├──────────────────────────────────────────────────────────────────────┤
//   │ ┌▶ Active    : blocking 대입, assign 갱신, $display, NBA 의 RHS 계산 │
//   │ │  Inactive  : #0 으로 미룬 프로세스                                 │
//   │ │  NBA       : <= 의 실제 대입. 값이 바뀌면 깨어날 프로세스가 생김     │
//   │ └── (새 이벤트가 생기면 Active 로 되돌아감 — 이 고리를 delta cycle 이라 부른다)│
//   ├──────────────────────────────────────────────────────────────────────┤
//   │ Observed  : 동시 assertion 평가 (Preponed 에 샘플한 값으로)              │
//   │ Reactive  : assertion action block, program 블록 코드 (3-6)              │
//   │   (Re-Inactive, Re-NBA 가 있고, 새 이벤트가 생기면 Active 부터 다시 돈다) │
//   ├──────────────────────────────────────────────────────────────────────┤
//   │ Postponed : $strobe, $monitor 출력. 이 칸에서 더 이상 값 변경 불가        │
//   └──────────────────────────────────────────────────────────────────────┘
//   시간 T+1 ...
//
//   이 모든 영역을 다 돌아도 시뮬레이션 "시간" 은 0 만큼 흐른다.
//   파형에는 T 에서 최종 값만 보인다 (delta 단위 중간 값은 보통 안 보임).
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 2. 데모용 플롭 (리셋 있는 W 비트 레지스터)
//------------------------------------------------------------------------------
module dff_demo #(
    parameter int W = 8
) (
    input  logic         iCLK,
    input  logic         iRST_N,
    input  logic [W-1:0] iD,
    output logic [W-1:0] oQ
);
    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) oQ <= '0;
        else         oQ <= iD;
    end
endmodule


//------------------------------------------------------------------------------
// 3. top : 데모를 시간대별로 나눠서 실행 (서로 섞이지 않게)
//      t =  0       D5 time-0 초기화 race
//      t = 10       D0 한 시간 칸 안의 영역 순서
//      t = 20       D1 blocking vs nonblocking
//      t = 30..33   D2 $monitor
//      t = 40       D3 두 initial 의 race, #0, NBA 해법
//      t = 50       D4 event 트리거 race 와 .triggered
//      t = 100..    D6 TB 가 posedge 에서 = 로 구동 (클럭 사용)
//      t = 200..    D7 always 두 개로 만든 shift 의 race
//      t = 300..    D8 assertion 은 Preponed 에서 샘플 → race 없음
//      t = 500      결과 요약
//    클럭 : 주기 10ns, posedge 5, 15, 25, ...  (D0~D4 는 클럭과 무관한 변수만 쓴다)
//------------------------------------------------------------------------------
module ex3_5;

    localparam int W = 8;

    logic clk = 1'b0;
    logic rst_n;

    int   err_cnt = 0;
    int   chk_cnt = 0;

    always #5 clk = ~clk;

    initial begin
        rst_n = 1'b0;
        #12 rst_n = 1'b1;           // posedge 5 에서 리셋, 12ns 에 해제 (에지와 겹치지 않게)
    end

    // 결정적 데모 결과 확인용
    task automatic check(input string tag, input int act, input int exp);
        chk_cnt++;
        if (act !== exp) begin
            err_cnt++;
            $display("[ex3_5] ERROR %s : act=%0d exp=%0d", tag, act, exp);
        end
    endtask


    //==========================================================================
    // D0 (t=10) : 한 시간 칸 안에서 영역이 도는 순서를 눈으로 확인
    //   출력 순서 (결정적)
    //     [D0] t=10 Active     : ord=1
    //     [D0] t=10 Inactive   : ord=1          ← #0 뒤라도 NBA 는 아직
    //     [D0] t=10 Active(2차): ord=3          ← NBA 가 값을 바꿔서 wait 이 깨어남 (delta)
    //     [D0] t=10 Postponed  : ord=3          ← $strobe 는 칸 맨 끝
    //==========================================================================
    int ord = 0;
    int d0_act, d0_inact, d0_nba;

    initial begin
        #10;
        ord = 1;                                        // Active, 즉시
        d0_act = ord;
        $display("[D0] t=%0d Active     : ord=%0d", $time, ord);
        ord <= 3;                                       // RHS 는 지금, 대입은 NBA
        $strobe ("[D0] t=%0d Postponed  : ord=%0d", $time, ord);
        #0;                                             // Inactive 로 이동
        d0_inact = ord;
        $display("[D0] t=%0d Inactive   : ord=%0d", $time, ord);
    end

    initial begin
        wait (ord == 3);                                // 시간 0 부터 대기
        d0_nba = ord;
        $display("[D0] t=%0d Active(2차): ord=%0d", $time, ord);
    end


    //==========================================================================
    // D1 (t=20) : blocking vs nonblocking — 한 프로세스 안이라 결정적
    //   blocking   : a = b; b = a;  → 위 줄이 끝난 값을 아래 줄이 읽음 → 둘 다 2 (swap 실패)
    //   nonblocking: c <= d; d <= c; → RHS 를 모두 "옛 값" 으로 계산 → swap 성공
    //   이것이 "순차 로직은 <=" 규칙의 이유 : 플롭 여러 개가 동시에 옛 값을 보고 갱신.
    //==========================================================================
    int d1_a, d1_b, d1_c, d1_d;

    initial begin
        #20;
        d1_a = 1;  d1_b = 2;
        d1_a = d1_b;
        d1_b = d1_a;
        $display("[D1] blocking     : a=%0d b=%0d", d1_a, d1_b);           // a=2 b=2
        d1_c = 1;  d1_d = 2;
        d1_c <= d1_d;
        d1_d <= d1_c;
        $display("[D1] NBA $display : c=%0d d=%0d", d1_c, d1_d);           // c=1 d=2 (갱신 전)
        $strobe ("[D1] NBA $strobe  : c=%0d d=%0d", d1_c, d1_d);           // c=2 d=1 (갱신 후)
    end


    //==========================================================================
    // D2 (t=30~33) : $monitor
    //   - 인자 중 하나라도 "값이 바뀐" 시간 칸에서만, 그 칸의 최종 값을 Postponed 에 한 줄 출력.
    //   - $time/$realtime 인자는 바뀌어도 출력을 일으키지 않는다.
    //   - 동시에 하나만 동작 (새 $monitor 를 부르면 이전 것을 대체).
    //   출력 (결정적)
    //     [D2] t=30 $monitor : mon_v=3      ← 1, 2, 3 으로 세 번 바뀌어도 한 줄, 최종 값만
    //     [D2] t=31 $monitor : mon_v=4
    //     (t=32 : 같은 값 대입 → 변화 없음 → 출력 없음)
    //     (t=33 : $monitoroff 뒤 → 출력 없음)
    //==========================================================================
    int mon_v = 0;

    initial begin
        #30;
        $monitor("[D2] t=%0d $monitor : mon_v=%0d", $time, mon_v);
        mon_v = 1;
        mon_v = 2;
        mon_v <= 3;
        #1 mon_v = 4;
        #1 mon_v = 4;
        #1 $monitoroff;
        mon_v = 5;
    end


    //==========================================================================
    // D3 (t=40) : 서로 다른 initial 이 같은 시간에 쓰고/읽기
    //
    //   (a) race         : 쓰기(=) 와 읽기가 둘 다 Active → 실행 순서 미정 → 0 또는 7
    //   (b) #0 읽기      : 읽는 쪽을 Inactive 로 미룸 → 쓰기 뒤 → 7 (쓰는 쪽이 #0 을 안 쓰는 한)
    //   (c) #0 군비 경쟁 : 쓰는 쪽도 #0 → 둘 다 Inactive → 다시 race (0 또는 7)
    //       → #0 은 순서를 "한 칸" 미룰 뿐이다. 코드가 커지면 누가 몇 번 #0 했는지 아무도 모른다.
    //   (d) NBA 해법     : 쓰는 쪽이 <= → 같은 칸의 Active/Inactive 읽기는 모두 옛 값 0 (결정적)
    //                      다음 시간(t=41)에 읽으면 7. "값이 언제 보이는지" 가 규칙으로 정해짐.
    //   진짜 해법 : 프로세스 간 순서는 event, wait(조건), mailbox 같은 동기화로 명시한다.
    //==========================================================================
    int r_a = 0, r_c = 0, r_d = 0;
    int seen_a_race, seen_b_zero, seen_c_race;
    int seen_d_act, seen_d_zero, seen_d_next;

    // (a) / (b) 공용 쓰기
    initial begin #40; r_a = 7; end
    initial begin #40; seen_a_race = r_a; end                 // 0 또는 7 (시뮬레이터 의존)
    initial begin #40; #0; seen_b_zero = r_a; end             // 7 (결정적)

    // (c)
    initial begin #40; #0; r_c = 7; end
    initial begin #40; #0; seen_c_race = r_c; end             // 0 또는 7 (시뮬레이터 의존)

    // (d)
    initial begin #40; r_d <= 7; end
    initial begin #40; seen_d_act = r_d; end                  // 0 (결정적)
    initial begin #40; #0; seen_d_zero = r_d; end             // 0 (결정적, Inactive 는 NBA 보다 앞)
    initial begin #41; seen_d_next = r_d; end                 // 7 (결정적)


    //==========================================================================
    // D4 (t=50) : named event 의 race
    //   -> ev  : 그 순간 @(ev) 로 "이미 기다리고 있는" 프로세스만 깨운다.
    //   같은 시간에 기다리기 시작하는 프로세스가 트리거보다 늦게 실행되면 이벤트를 놓치고
    //   영원히 멈춘다 (시뮬레이터 의존).
    //   해법 : wait (ev.triggered) — triggered 는 트리거된 시간 칸 끝까지 1 로 남아 있어서
    //          먼저 실행되든 나중에 실행되든 깨어난다 (결정적).
    //==========================================================================
    event ev;
    int   ev_at_plain = -1;
    int   ev_at_trig  = -1;

    initial begin #50; -> ev; end
    initial begin #50; @(ev);              ev_at_plain = $time; end   // 50 또는 -1 (시뮬레이터 의존)
    initial begin #50; wait (ev.triggered); ev_at_trig  = $time; end  // 50 (결정적)


    //==========================================================================
    // D5 (t=0) : 시간 0 초기화 race
    //   - 선언 초기화 (logic x = 1;) : SV 에서는 모든 initial/always 가 시작되기 "전" 에 끝난다
    //     → 시간 0 에 읽어도 항상 1 (결정적). 단 이 초기화는 이벤트를 만들지 않는다
    //       → always @(t0_decl) 는 시간 0 에 깨어나지 않는다.
    //     (Verilog-2001 에서는 선언 초기화가 initial 과 같은 취급이라 race 였다)
    //   - initial 에서 대입 : 다른 initial 과 실행 순서 미정 → 1 또는 x (시뮬레이터 의존)
    //   - 참고 : always @(sig) 는 시간 0 에 아직 대기 상태가 아닐 수 있어 첫 변화를 놓칠 수 있다.
    //            always_comb 는 시간 0 에 한 번 무조건 실행되므로 이 문제가 없다 (RTL 에서 권장 이유).
    //==========================================================================
    logic t0_decl = 1'b1;
    logic t0_var;
    logic t0_seen_decl;
    logic t0_seen_var;

    initial t0_var = 1'b1;
    initial begin
        t0_seen_decl = t0_decl;                                 // 1 (결정적)
        t0_seen_var  = t0_var;                                  // 1 또는 x (시뮬레이터 의존)
    end


    //==========================================================================
    // D6 (t=100~) : TB 가 플롭 입력을 posedge 에서 구동하는 세 가지 방법
    //   u_bad : @(posedge clk) d_bad =  k;  → TB 와 always_ff 가 같은 posedge 의 Active 에서 경쟁
    //            TB 가 먼저면 플롭이 "새 값" 을 잡아 지연 0, 나중이면 지연 1 (시뮬레이터 의존)
    //   u_nba : @(posedge clk) d_nba <= k;  → 대입이 NBA → 플롭은 항상 옛 값을 잡음 (결정적)
    //   u_neg : @(negedge clk) d_neg =  k;  → 에지에서 반 주기 떨어져 있음 (결정적, 이 과정 기본)
    //
    //   샘플러는 posedge 에서 q 를 읽는다. q 는 always_ff 의 <= 로 바뀌므로
    //   Active 에서 읽는 값은 항상 "에지 직전 값" (결정적). → 출력 샘플은 posedge 에서 해도 된다.
    //   위험한 것은 "입력을 posedge 에서 = 로 바꾸는 것" 이다.
    //
    //   edge(ns)      : 105  115  125  135  145  155
    //   구동 k (bad/nba): 1    2    3    4    -    -     (posedge 105..135 에서)
    //   구동 k (neg)  : negedge 110, 120, 130, 140 에 1..4
    //   샘플 q_nba    :  0    0    1    2    3    4
    //   샘플 q_neg    :  0    0    1    2    3    4
    //   샘플 q_bad    :  0    0    1    2    3    4   (TB 가 나중에 실행된 경우)
    //                 :  0    1    2    3    4    4   (TB 가 먼저 실행된 경우)
    //==========================================================================
    localparam int N_SMP = 6;

    logic [W-1:0] d_bad = '0;
    logic [W-1:0] d_nba = '0;
    logic [W-1:0] d_neg = '0;
    logic [W-1:0] q_bad, q_nba, q_neg;
    logic [W-1:0] smp_bad [N_SMP];
    logic [W-1:0] smp_nba [N_SMP];
    logic [W-1:0] smp_neg [N_SMP];

    dff_demo #(.W(W)) u_bad (
    /*  input   */  .iCLK   (clk  ),
    /*  input   */  .iRST_N (rst_n),
    /*  input   */  .iD     (d_bad),
    /*  output  */  .oQ     (q_bad)
    );
    dff_demo #(.W(W)) u_nba (
    /*  input   */  .iCLK   (clk  ),
    /*  input   */  .iRST_N (rst_n),
    /*  input   */  .iD     (d_nba),
    /*  output  */  .oQ     (q_nba)
    );
    dff_demo #(.W(W)) u_neg (
    /*  input   */  .iCLK   (clk  ),
    /*  input   */  .iRST_N (rst_n),
    /*  input   */  .iD     (d_neg),
    /*  output  */  .oQ     (q_neg)
    );

    // 시작을 102ns 로 : 100ns 는 clk 의 negedge 라서 #100 뒤 @(negedge) 가 또 race 가 된다
    initial begin
        #102;
        for (int k = 1; k <= 4; k++) begin
            @(posedge clk);
            d_bad = W'(k);                  // 나쁜 예 : posedge 에서 blocking
            d_nba <= W'(k);                 // posedge 에서 nonblocking
        end
    end

    initial begin
        #102;
        for (int k = 1; k <= 4; k++) begin
            @(negedge clk);
            d_neg = W'(k);                  // negedge 에서 blocking
        end
    end

    initial begin
        #102;
        for (int s = 0; s < N_SMP; s++) begin
            @(posedge clk);
            smp_bad[s] = q_bad;
            smp_nba[s] = q_nba;
            smp_neg[s] = q_neg;
        end
    end


    //==========================================================================
    // D7 (t=200~) : always 두 개로 만든 2단 shift
    //   blocking : s1_blk = s_in;  (always A)   s2_blk = s1_blk;  (always B)
    //              A 가 먼저면 s2 가 "새" s1 을 받아 1단으로 뭉개짐, B 가 먼저면 정상 2단
    //              → 같은 RTL 이 시뮬레이터마다(심지어 컴파일 옵션마다) 다르게 동작. 합성 결과는 2단.
    //   nonblocking : 항상 2단 (결정적)
    //
    //   구동 : negedge 210/220/230 에 s_in = 11/22/33, sh_en 은 210~240 동안 1
    //   posedge 215/225/235 이후 : s1_nba = 33, s2_nba = 22 (결정적)
    //                              s2_blk = 22 또는 33 (시뮬레이터 의존)
    //==========================================================================
    logic         sh_en  = 1'b0;
    logic [W-1:0] s_in   = '0;
    logic [W-1:0] s1_blk = '0;
    logic [W-1:0] s2_blk = '0;
    logic [W-1:0] s1_nba = '0;
    logic [W-1:0] s2_nba = '0;

    always @(posedge clk) if (sh_en) s1_blk = s_in;       // 나쁜 예
    always @(posedge clk) if (sh_en) s2_blk = s1_blk;     // 나쁜 예
    always @(posedge clk) if (sh_en) s1_nba <= s_in;
    always @(posedge clk) if (sh_en) s2_nba <= s1_nba;

    initial begin
        #202;
        @(negedge clk);  sh_en = 1'b1;  s_in = W'(8'h11);     // 210
        @(negedge clk);                 s_in = W'(8'h22);     // 220
        @(negedge clk);                 s_in = W'(8'h33);     // 230
        @(negedge clk);  sh_en = 1'b0;                        // 240
    end


    //==========================================================================
    // D8 (t=300~) : 동시 assertion 은 Preponed 에서 샘플 → TB race 에 영향받지 않음
    //   TB 가 posedge 에서 pv = 1 (blocking, 나쁜 습관) 하고 negedge 에서 pv = 0 으로 돌린다.
    //   - 일반 always @(posedge) 읽기 : pv 가 0 일지 1 일지 race (시뮬레이터 의존)
    //   - assertion : Preponed 샘플 = 에지 직전 값 = 항상 0 (결정적)
    //       a_pre0 : pv == 0 을 기대 → 실패 0 번
    //       a_pre1 : pv == 1 을 기대 → 4 번 모두 실패 (posedge 315/325/335/345)
    //   action block(else ...) 은 Reactive 영역에서 실행된다.
    //   (clocking block 의 입력 샘플도 같은 원리 → 3-6 에서 TB 구동/샘플을 이것으로 정리)
    //==========================================================================
    logic pv     = 1'b0;
    logic sva_en = 1'b0;
    int   sva_fail0 = 0;
    int   sva_fail1 = 0;
    int   race_pv_sum = 0;

    a_pre0 : assert property (@(posedge clk) sva_en |-> (pv == 1'b0))
             else sva_fail0++;
    a_pre1 : assert property (@(posedge clk) sva_en |-> (pv == 1'b1))
             else sva_fail1++;

    always @(posedge clk) if (sva_en) race_pv_sum += pv;     // 0 또는 4 (시뮬레이터 의존)

    initial begin
        #302;
        @(negedge clk) sva_en = 1'b1;                         // 310
        repeat (4) begin
            @(posedge clk) pv = 1'b1;                         // 나쁜 예 : posedge 에서 blocking
            @(negedge clk) pv = 1'b0;
        end
        sva_en = 1'b0;                                        // 350
    end


    //==========================================================================
    // 결과 요약 (t=500)
    //==========================================================================
    initial begin
        #500;
        $display("");
        $display("[ex3_5] ---- 결정적 데모 검사 ----");

        check("D0 Active",          d0_act,   1);
        check("D0 Inactive",        d0_inact, 1);
        check("D0 NBA 후 Active",   d0_nba,   3);

        check("D1 blocking a",      d1_a, 2);
        check("D1 blocking b",      d1_b, 2);
        check("D1 NBA c",           d1_c, 2);
        check("D1 NBA d",           d1_d, 1);

        check("D3(b) #0 읽기",       seen_b_zero, 7);
        check("D3(d) NBA Active",   seen_d_act,  0);
        check("D3(d) NBA #0",       seen_d_zero, 0);
        check("D3(d) NBA 다음 시간", seen_d_next, 7);

        check("D4 triggered",       ev_at_trig, 50);

        check("D5 선언 초기화",      int'(t0_seen_decl === 1'b1), 1);

        for (int s = 0; s < N_SMP; s++) begin
            check($sformatf("D6 q_nba[%0d]", s), int'(smp_nba[s]), (s < 2) ? 0 : s - 1);
            check($sformatf("D6 q_neg[%0d]", s), int'(smp_neg[s]), (s < 2) ? 0 : s - 1);
        end

        check("D7 s1_nba",          int'(s1_nba), 8'h33);
        check("D7 s2_nba",          int'(s2_nba), 8'h22);

        check("D8 a_pre0 실패 수",   sva_fail0, 0);
        check("D8 a_pre1 실패 수",   sva_fail1, 4);

        //----------------------------------------------------------------------
        // race 데모 : 참고용 출력 (검사하지 않음)
        //----------------------------------------------------------------------
        $display("[ex3_5] ---- race 데모 (시뮬레이터 의존, 참고용) ----");
        $display("[ex3_5] D3(a) 같은 Active 읽기     : %0d   (0 또는 7)", seen_a_race);
        $display("[ex3_5] D3(c) 양쪽 #0             : %0d   (0 또는 7)", seen_c_race);
        $display("[ex3_5] D4 @(ev) 깨어난 시간       : %0d  (50, 놓쳤으면 -1)", ev_at_plain);
        $display("[ex3_5] D5 initial 대입 읽기       : %b   (1 또는 x)", t0_seen_var);
        $display("[ex3_5] D6 q_bad 샘플             : %0d %0d %0d %0d %0d %0d  (0 0 1 2 3 4 또는 0 1 2 3 4 4)",
                 smp_bad[0], smp_bad[1], smp_bad[2], smp_bad[3], smp_bad[4], smp_bad[5]);
        $display("[ex3_5] D7 s2_blk                 : %h  (22 또는 33)", s2_blk);
        $display("[ex3_5] D8 always 로 읽은 pv 합    : %0d   (0 또는 4)", race_pv_sum);

        // 체크 수 : D0 3 + D1 4 + D3 4 + D4 1 + D5 1 + D6 12 + D7 2 + D8 2 = 29
        if (err_cnt == 0) $display("[ex3_5] PASS  checks=%0d", chk_cnt);    // [ex3_5] PASS  checks=29
        else              $display("[ex3_5] FAIL  errors=%0d checks=%0d", err_cnt, chk_cnt);
        $finish;
    end

    initial begin
        $dumpfile("ex3_5.vcd");
        $dumpvars(0, ex3_5);
    end

    initial begin
        #10us;
        $display("[ex3_5] TIMEOUT");
        $finish;
    end

endmodule


//------------------------------------------------------------------------------
// 4. 정리 : race 를 만들지 않는 TB 규칙
//
//   | 상황                          | 나쁜 예                         | 좋은 예                              |
//   |-------------------------------|---------------------------------|--------------------------------------|
//   | DUT 입력 구동                 | @(posedge clk) d = v;           | @(negedge clk) d = v; / d <= v; / cb |
//   | DUT 출력 샘플                 | 조합 출력을 posedge 에서 = 읽기  | posedge 에서 플롭 출력 / cb 입력     |
//   | 순차 RTL                      | always @(posedge) q = d;        | always_ff ... q <= d;                |
//   | 프로세스 간 순서              | #0, #1 로 맞추기                | event + .triggered, wait, mailbox    |
//   | 시간 0 초기값                 | initial x = 1; 을 다른 initial 이 읽음 | 선언 초기화, 또는 리셋 뒤에 시작 |
//   | 체크                          | always @(posedge) 에서 = 로 바뀐 값 읽기 | assertion / clocking block   |
//
//   - "조합 출력을 posedge 에서 읽기" 가 위험한 이유 : 조합 출력은 입력이 바뀌는 즉시
//     (같은 Active/다음 delta) 바뀐다. TB 가 같은 posedge 에 입력을 = 로 바꾸면 그 영향이
//     읽기 전에 들어올 수도, 안 들어올 수도 있다. 플롭 출력은 NBA 라서 안전.
//   - 3-6 clocking block 은 "입력 샘플 = Preponed(#1step), 출력 구동 = Re-NBA(출력 skew #0 일 때)" 로 이것을
//     문법으로 강제한다. 이 파일의 D6/D8 결과가 그 동기(motivation)다.
//------------------------------------------------------------------------------
