//==============================================================================
// 파일 : 4_3_randomization.sv
// 주제 : [Lv.4 / 4-3] 랜덤화와 constraint
// 실행 : xrun -sv 4_3_randomization.sv -top ex4_3 -svseed 1
//        (xsim) xvlog -sv 4_3_randomization.sv && xelab ex4_3 -s ex4_3 && xsim ex4_3 -R -sv_seed 1
//------------------------------------------------------------------------------
// 핵심 요약
//   - rand  : 매번 독립적으로 값을 고른다.  randc : 가능한 값을 한 바퀴 다 돌기 전엔 반복 없음.
//   - randomize() 는 성공 1 / 실패 0 을 반환한다. 반환값은 "반드시" if 로 검사한다.
//   - constraint 는 "대입" 이 아니라 "관계식" 이다. 모든 식을 동시에 만족하는 해 중 하나를 고른다.
//   - dist  :=  값 하나하나에 weight  /  :/  범위 전체에 weight 를 "나눠" 준다.
//   - ->, if-else 는 조건부 constraint. solve a before b 는 해 집합은 그대로, "확률" 만 바꾼다.
//   - soft constraint 는 다른 constraint 와 충돌하면 조용히 양보한다 → 기본값(default) 용도.
//   - randomize() with {...} : 그 호출 한 번에만 추가되는 inline constraint. 이름 가림은 local::.
//   - constraint_mode(0) / rand_mode(0) 로 끄고 켠다. pre/post_randomize 는 콜백.
//   - 같은 seed → 같은 결과 (random stability). 재현이 되어야 디버깅이 된다.
//   - 랜덤 결과는 seed 에 따라 다르므로, 체커는 "정확한 값" 이 아니라 "성질(property)" 을 검사한다.
//==============================================================================
`timescale 1ns/1ps


//------------------------------------------------------------------------------
// 0. 왜 랜덤화인가
//
//    directed test : 사람이 생각한 시나리오만 검사 → 생각 못 한 조합에서 버그가 숨는다.
//    random test   : 규칙(constraint) 만 정하고 값은 툴이 고른다 → 사람이 못 떠올린 조합을 친다.
//    constrained random = "합법적인 입력 공간" 을 constraint 로 정의하고 그 안에서 무작위 탐색.
//
//    $urandom / $urandom_range (Lv.2~3 에서 사용) 와의 차이
//      | 방법                | 여러 변수 간 관계 | 재사용        | 끄고 켜기             |
//      |---------------------|-------------------|---------------|-----------------------|
//      | $urandom_range      | 직접 코딩         | 어려움        | if 문으로             |
//      | class + constraint  | solver 가 처리    | 상속으로 확장 | constraint_mode()     |
//
//    constraint solver 는 시뮬레이터마다 내부 알고리즘이 달라서 같은 seed 라도
//    툴이 다르면 값이 다르다. 같은 툴/같은 버전/같은 seed/같은 코드 일 때만 재현된다.
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 1. 이 파일의 클래스들 (package 로 묶어서 모듈 앞에 선언)
//------------------------------------------------------------------------------
package rnd_pkg;

    // enum 을 rand 로 두면 "정의된 값" 만 나온다 (bit [1:0] 이라도 3 은 안 나옴)
    typedef enum bit [1:0] {SINGLE, BURST, WRAP} mode_e;

    //--------------------------------------------------------------------------
    // 1-1. rand / randc / 일반 멤버
    //--------------------------------------------------------------------------
    class basic_item;
        rand  bit [3:0] a;          // 0~15 중 매번 독립적으로 (중복 가능)
        randc bit [1:0] c;          // 0~3 을 한 바퀴(4 번) 도는 동안 중복 없음
        bit       [3:0] not_rand;   // rand 가 아님 → randomize() 가 건드리지 않음
    endclass
    //  randc 주의
    //    - 값 공간이 크면(예 : 32 비트) 툴이 "이미 나온 값" 을 기억해야 해서 메모리/속도 부담.
    //      → randc 는 작은 폭(ID, 채널 번호 등) 에만 쓴다.
    //    - randc 변수는 solve...before 에 쓸 수 없다 (항상 먼저 풀리는 변수 취급).

    //--------------------------------------------------------------------------
    // 1-2. 범위, inside, 조건부(->, if-else)
    //--------------------------------------------------------------------------
    class range_item;
        rand bit [7:0] addr;
        rand bit [7:0] data;
        rand mode_e    mode;
        rand bit [4:0] len;

        // 범위 : 여러 식을 ; 로 나열하면 AND
        constraint c_addr { addr >= 8'h10; addr <= 8'h1F; }
        //  같은 뜻 : addr inside {[8'h10:8'h1F]};
        //  나쁜 예 : 8'h10 <= addr <= 8'h1F;
        //            → (8'h10 <= addr) 가 0/1 이 되고, 그게 8'h1F 이하인지 비교 → 항상 참!
        //              문법 오류가 아니라서 컴파일이 된다. 가장 흔한 실수.

        // inside : 값 목록 + 범위 혼합
        constraint c_data { data inside {8'h00, 8'hFF, [8'h40:8'h4F]}; }
        //  반대 : !(data inside {...});

        // 조건부 : -> (implication) 와 if-else 는 같은 표현력
        constraint c_mode_len {
            (mode == SINGLE) -> (len == 1);
            if (mode == BURST) {
                len inside {4, 8, 16};
            } else if (mode == WRAP) {
                len inside {4, 8};
            }
        }
        //  주의 : a -> b 는 "a 이면 b" 일 뿐, solver 가 a 를 고르는 방향은 바꾸지 않는다.
        //         mode 확률은 해 공간 크기에 비례 → SINGLE(len 1개) : BURST(3개) : WRAP(2개)
        //         ≈ 1/6 : 3/6 : 2/6. 균등하게 원하면 solve mode before len; (6 절)
    endclass

    //--------------------------------------------------------------------------
    // 1-3. dist : := 와 :/
    //--------------------------------------------------------------------------
    class dist_item;
        rand bit [1:0] x;
        rand bit [1:0] y;
        // := 는 범위 안 "각 값" 에 weight 1 → 0,1,2,3 각 1 → 25% 씩
        constraint c_x { x dist { 0 := 1, [1:3] := 1 }; }
        // :/ 는 범위 "전체" 에 weight 1 → 1,2,3 이 1/3 씩 나눔 → 0:50%, 1/2/3:16.7% 씩
        constraint c_y { y dist { 0 := 1, [1:3] :/ 1 }; }
    endclass
    //  계산 예 (weight 가 클 때)
    //    v dist {0 := 40, [1:3] := 60}  → 총 40+60*3 = 220 → 0 : 18.2%, 1~3 : 27.3% 씩
    //    v dist {0 := 40, [1:3] :/ 60}  → 총 40+60     = 100 → 0 : 40.0%, 1~3 : 20.0% 씩
    //  dist 도 hard constraint 이다 : 목록에 없는 값은 절대 안 나온다 (inside 와 같은 효과).
    //  weight 에 변수(knob) 를 쓸 수 있다 → 4-4 에서 사용.

    //--------------------------------------------------------------------------
    // 1-4. 배열 : size, foreach, sum, unique
    //--------------------------------------------------------------------------
    class array_item;
        rand bit [7:0] arr[];        // 동적 배열 : 크기도 랜덤
        rand bit [3:0] ids[4];       // 고정 크기 배열

        constraint c_size  { arr.size() inside {[2:6]}; }       // 동적 배열은 크기 constraint 필수
        constraint c_order { foreach (arr[i]) if (i > 0) arr[i] > arr[i-1]; }  // 오름차순
        constraint c_sum   { arr.sum() with (int'(item)) <= 600; }
        //  나쁜 예 : arr.sum() <= 600;
        //    → sum() 결과 폭 = 원소 폭(8 비트). 합이 256 을 넘으면 wrap 되어 600 보다 항상 작다.
        //      constraint 가 "있으나 마나" 가 된다. with (int'(item)) 로 32 비트 합을 만든다.
        constraint c_uniq  { unique {ids}; }                    // 4 개 원소가 전부 다름
        //  unique 를 지원하지 않는 툴/버전이라면 같은 뜻으로 :
        //    foreach (ids[i]) foreach (ids[j]) if (i < j) ids[i] != ids[j];
    endclass
    //  동적 배열 크기에 상한을 꼭 둔다. size() 를 안 묶으면 툴이 거대한 크기를 고르거나 실패한다.

    //--------------------------------------------------------------------------
    // 1-5. solve ... before : 확률 분포만 바꾼다
    //--------------------------------------------------------------------------
    class order_item;
        rand bit       is_zero;
        rand bit [7:0] val;
        constraint c_imp { is_zero -> (val == 0); }
        //  해 공간 : (is_zero=1, val=0) 1 개 + (is_zero=0, val=0~255) 256 개 = 257 개
        //  solver 는 해를 균등하게 고른다 → P(is_zero=1) = 1/257 ≈ 0.4%
    endclass

    class order_item_sb extends order_item;     // 상속으로 constraint 만 추가 (4-2)
        constraint c_order { solve is_zero before val; }
        //  is_zero 를 먼저 50:50 으로 정하고 val 을 푼다 → P(is_zero=1) = 50%
        //  해 집합은 그대로 (불가능한 값이 가능해지지 않음). 분포만 달라진다.
    endclass

    //--------------------------------------------------------------------------
    // 1-6. soft constraint
    //--------------------------------------------------------------------------
    class soft_item;
        rand bit [4:0] len;
        rand bit [7:0] data;
        constraint c_len_dflt { soft len == 4; }      // 기본값 : 아무도 안 건드리면 4
        constraint c_data     { data < 8'h80; }       // hard
    endclass
    //  soft 가 쓰이는 곳 : "기본은 이렇게, 테스트에서 덮어쓸 수 있게" (UVM 시퀀스 아이템에서 매우 흔함)
    //  soft 끼리 충돌하면 "나중에 선언된 것 / inline 쪽" 이 우선 (LRM 18.5.14 우선순위 규칙).

    //--------------------------------------------------------------------------
    // 1-7. pre_randomize / post_randomize
    //--------------------------------------------------------------------------
    class cb_item;
        rand bit [7:0] data;
        bit            parity;      // 파생 값 : rand 가 아님. post_randomize 에서 계산
        int            pre_cnt;
        int            post_cnt;

        constraint c_nz { data != 8'h00; }

        function void pre_randomize();      // randomize() 가 풀기 "전" 에 자동 호출
            pre_cnt++;
        endfunction

        function void post_randomize();     // 성공한 경우에만, 풀고 난 "후" 자동 호출
            post_cnt++;
            parity = ^data;
        endfunction
        //  상속 클래스에서 재정의할 땐 super.pre_randomize() / super.post_randomize() 를 꼭 부른다.
        //  (안 부르면 부모의 파생 값 계산이 조용히 빠진다)
    endclass

endpackage


//------------------------------------------------------------------------------
// 2. 실행 TB
//    - 절마다 task 하나. task 는 automatic 이라 안에서 초기값 있는 선언이 가능하다.
//    - 랜덤 값 자체는 seed 에 따라 다르므로 출력 주석은 "예" 로만 본다.
//      check() 는 seed 와 무관하게 항상 성립해야 하는 성질만 검사한다.
//------------------------------------------------------------------------------
module ex4_3;
    import rnd_pkg::*;

    localparam int N_LOOP = 300;
    localparam int N_DIST = 4000;
    localparam int N_SOLVE = 2000;

    int       err_cnt = 0;
    int       chk_cnt = 0;

    bit [4:0] len;              // 8 절 : 클래스 멤버와 이름이 같은 모듈 변수 (이름 가림 데모)
    bit [7:0] sx, sy;           // 11, 13 절 : std::randomize 대상

    function automatic void check(input string tag, input bit cond);
        chk_cnt++;
        if (!cond) begin
            err_cnt++;
            $display("[ex4_3] ERROR %s", tag);
        end
    endfunction

    //==========================================================================
    // 1 절 : rand / randc
    //==========================================================================
    task automatic sec1_rand_randc();
        basic_item b = new();
        bit [3:0]  seen;
        int        ok;
        b.not_rand = 4'd9;
        for (int round = 0; round < 3; round++) begin
            seen = '0;
            for (int k = 0; k < 4; k++) begin
                ok = b.randomize();
                check("sec1 randomize", ok == 1);
                seen[b.c] = 1'b1;
                $write("(a=%0d c=%0d) ", b.a, b.c);
            end
            $display("→ round %0d seen=%b", round, seen);
            // 예 : (a=7 c=2) (a=7 c=0) (a=12 c=3) (a=1 c=1) → round 0 seen=1111
            //      a 는 중복 가능, c 는 4 번 안에 0~3 이 꼭 한 번씩 (seen 은 항상 1111)
            check("sec1 randc 한 바퀴", seen == 4'b1111);
        end
        check("sec1 non-rand 유지", b.not_rand == 4'd9);
    endtask

    //==========================================================================
    // 2 절 : randomize() 반환값 검사
    //   좋은 예 : if (!obj.randomize()) $fatal(1, "randomize 실패");
    //   나쁜 예 : obj.randomize();            → 실패해도 모르고 지나감 (이전 값 그대로 사용)
    //   나쁜 예 : assert(obj.randomize());    → $assertoff / 툴 옵션으로 assertion 을 끄면
    //             randomize() 호출 자체가 사라진다! (assert 안의 식은 평가되지 않음)
    //   void'(obj.randomize()) 는 "실패해도 상관없음" 을 명시하는 것 — 데모 외엔 쓰지 않는다.
    //   실패하면 rand 변수는 "호출 전 값" 을 그대로 유지한다 (LRM 18.6.3).
    //==========================================================================
    task automatic sec2_return_check();
        basic_item b = new();
        bit [3:0]  a_before;
        int        ok;
        if (!b.randomize()) check("sec2 첫 randomize", 1'b0);
        a_before = b.a;
        ok = b.randomize() with { a > 15; };        // 4 비트 a 는 최대 15 → 해 없음
        $display("[sec2] 불가능한 constraint : ok=%0d a=%0d (전과 같음)", ok, b.a);   // ok=0
        check("sec2 실패 시 0 반환", ok == 0);
        check("sec2 실패 시 값 유지", b.a == a_before);
    endtask

    //==========================================================================
    // 3 절 : 범위 / inside / -> / if-else
    //==========================================================================
    task automatic sec3_basic_constraints();
        range_item r = new();
        int        fail = 0, bad_addr = 0, bad_data = 0, bad_len = 0;
        int        mode_hist[3] = '{default:0};
        for (int n = 0; n < N_LOOP; n++) begin
            if (!r.randomize()) fail++;
            if (!(r.addr inside {[8'h10:8'h1F]}))               bad_addr++;
            if (!(r.data inside {8'h00, 8'hFF, [8'h40:8'h4F]})) bad_data++;
            case (r.mode)
                SINGLE  : if (r.len != 1)                bad_len++;
                BURST   : if (!(r.len inside {4, 8, 16})) bad_len++;
                WRAP    : if (!(r.len inside {4, 8}))     bad_len++;
                default : bad_len++;
            endcase
            mode_hist[r.mode]++;
        end
        $display("[sec3] mode 분포 SINGLE=%0d BURST=%0d WRAP=%0d (총 %0d)",
                 mode_hist[0], mode_hist[1], mode_hist[2], N_LOOP);
        // 예 : SINGLE=49 BURST=152 WRAP=99  ← 약 1/6 : 3/6 : 2/6 (해 공간 크기 비례, seed 따라 다름)
        check("sec3 randomize 실패 없음", fail == 0);
        check("sec3 addr 범위",           bad_addr == 0);
        check("sec3 data inside",         bad_data == 0);
        check("sec3 mode/len 조건부",     bad_len == 0);
    endtask

    //==========================================================================
    // 4 절 : dist := vs :/
    //   N=4000 이면 표준편차가 1% 안팎이므로 ±5% 허용 범위는 seed 와 무관하게 사실상 항상 통과.
    //==========================================================================
    task automatic sec4_dist();
        dist_item d = new();
        int       fail = 0;
        int       hx[4] = '{default:0};
        int       hy[4] = '{default:0};
        real      px, py;
        for (int n = 0; n < N_DIST; n++) begin
            if (!d.randomize()) fail++;
            hx[d.x]++;
            hy[d.y]++;
        end
        check("sec4 randomize 실패 없음", fail == 0);
        for (int v = 0; v < 4; v++) begin
            px = real'(hx[v]) / N_DIST;
            py = real'(hy[v]) / N_DIST;
            $display("[sec4] v=%0d  x(:=) %5.1f%%   y(:/) %5.1f%%", v, px * 100.0, py * 100.0);
            // 예 : v=0  x(:=)  25.3%   y(:/)  49.6%
            //      v=1  x(:=)  24.8%   y(:/)  16.9%   (v=2,3 도 x≈25%, y≈16.7%)
            check("sec4 x := 각 25%", px > 0.20 && px < 0.30);
            if (v == 0) check("sec4 y :/ 0 은 50%",     py > 0.45 && py < 0.55);
            else        check("sec4 y :/ 1~3 은 16.7%", py > 0.12 && py < 0.22);
        end
    endtask

    //==========================================================================
    // 5 절 : 배열 constraint (size / foreach / sum / unique)
    //==========================================================================
    task automatic sec5_array();
        array_item a = new();
        int        fail = 0, bad_size = 0, bad_order = 0, bad_sum = 0, bad_uniq = 0;
        int        s;
        for (int n = 0; n < 200; n++) begin
            if (!a.randomize()) fail++;
            if (a.arr.size() < 2 || a.arr.size() > 6) bad_size++;
            s = 0;
            foreach (a.arr[i]) begin
                s += a.arr[i];
                if (i > 0 && a.arr[i] <= a.arr[i-1]) bad_order++;
            end
            if (s > 600) bad_sum++;
            foreach (a.ids[i]) foreach (a.ids[j]) if (i < j && a.ids[i] == a.ids[j]) bad_uniq++;
        end
        $display("[sec5] 마지막 arr=%p ids=%p", a.arr, a.ids);
        // 예 : arr='{17, 90, 133, 201} ids='{9, 2, 14, 5}  (항상 오름차순, ids 는 전부 다름)
        check("sec5 randomize 실패 없음", fail == 0);
        check("sec5 size 2~6",            bad_size == 0);
        check("sec5 foreach 오름차순",    bad_order == 0);
        check("sec5 sum <= 600",          bad_sum == 0);
        check("sec5 unique",              bad_uniq == 0);
    endtask

    //==========================================================================
    // 6 절 : solve ... before
    //==========================================================================
    task automatic sec6_solve_before();
        order_item    o  = new();
        order_item_sb ob = new();
        int           z_plain = 0, z_sb = 0, bad_imp = 0;
        real          p_plain, p_sb;
        for (int n = 0; n < N_SOLVE; n++) begin
            void'(o.randomize());           // 데모용 (이 constraint 는 실패할 수 없음)
            if (o.is_zero) z_plain++;
            if (!ob.randomize()) bad_imp++;
            if (ob.is_zero) begin
                z_sb++;
                if (ob.val != 0) bad_imp++;
            end
        end
        p_plain = real'(z_plain) / N_SOLVE;
        p_sb    = real'(z_sb)    / N_SOLVE;
        $display("[sec6] P(is_zero) : solve 없음 %5.2f%%  /  solve before %5.2f%%",
                 p_plain * 100.0, p_sb * 100.0);
        // 예 : solve 없음  0.40%  /  solve before 50.35%
        //      (solve 없음 쪽은 LRM 이 요구하는 "해 공간 균등" 을 툴이 따를 때 약 0.39%. 검사는 안 함)
        check("sec6 solve before → 약 50%", p_sb > 0.40 && p_sb < 0.60);
        check("sec6 implication 유지",      bad_imp == 0);
    endtask

    //==========================================================================
    // 7 절 : soft constraint
    //==========================================================================
    task automatic sec7_soft();
        soft_item s = new();
        int       ok, bad = 0;
        for (int n = 0; n < 10; n++) begin
            if (!s.randomize() || s.len != 4) bad++;
        end
        check("sec7 soft 기본값 len=4", bad == 0);

        ok = s.randomize() with { len == 8; };      // soft 와 충돌 → soft 가 양보
        $display("[sec7] with {len==8}    : ok=%0d len=%0d", ok, s.len);   // ok=1 len=8
        check("sec7 inline 이 soft 를 이김", ok == 1 && s.len == 8);

        ok = s.randomize() with { data == 8'h90; }; // hard(data<0x80) 와 충돌 → 실패
        $display("[sec7] with {data==90}  : ok=%0d", ok);                  // ok=0
        check("sec7 hard 충돌은 실패", ok == 0);
    endtask

    //==========================================================================
    // 8 절 : inline constraint, local::, randomize(인자)
    //   with { } 안의 이름은 "객체 멤버" 를 먼저 찾는다 (LRM 18.7.1).
    //   나쁜 예 : r.randomize() with { len == len; };
    //             → 두 len 모두 r.len → 항상 참 → 모듈 변수 len 은 무시된다. 에러도 안 난다!
    //   좋은 예 : r.randomize() with { len == local::len; };   local:: = 호출한 쪽 스코프
    //   (가장 쉬운 예방 : TB 쪽 변수 이름을 멤버와 다르게 짓는다. 예 : want_len)
    //==========================================================================
    task automatic sec8_inline();
        range_item r = new();
        int        ok;
        len = 5'd8;
        ok  = r.randomize() with { mode == BURST; len == local::len; };
        $display("[sec8] local::len → ok=%0d mode=%s len=%0d", ok, r.mode.name(), r.len);
        // ok=1 mode=BURST len=8
        check("sec8 local::", ok == 1 && r.mode == BURST && r.len == 8);

        // randomize(addr) : 인자로 준 변수만 랜덤, 나머지는 "현재 값 고정" (state 변수 취급)
        //   고정된 값도 constraint 를 만족해야 한다. 안 그러면 실패.
        r.mode = SINGLE;
        r.len  = 5'd1;
        r.data = 8'h42;
        ok = r.randomize(addr);
        $display("[sec8] randomize(addr) → ok=%0d addr=%h data=%h", ok, r.addr, r.data);
        // 예 : ok=1 addr=1b data=42   (addr 만 10~1F 중 랜덤, data 는 42 그대로)
        check("sec8 randomize(addr)", ok == 1 && r.data == 8'h42 && r.mode == SINGLE &&
                                      r.len == 1 && r.addr inside {[8'h10:8'h1F]});
    endtask

    //==========================================================================
    // 9 절 : constraint_mode / rand_mode
    //   obj.c_name.constraint_mode(0)  : 그 블록만 끔      obj.constraint_mode(0) : 전부 끔
    //   obj.var.rand_mode(0)           : 그 변수만 고정    obj.rand_mode(0)       : 전부 고정
    //   인자 없이 부르면 현재 상태(1/0) 를 돌려준다.
    //   끄고 나서 다시 켜는 것을 잊으면 다음 테스트까지 영향 → 쓰고 나면 바로 복구.
    //==========================================================================
    task automatic sec9_modes();
        range_item r = new();
        int        ok, bad = 0;

        r.c_addr.constraint_mode(0);
        check("sec9 constraint_mode() 조회 = 0", r.c_addr.constraint_mode() == 0);
        ok = r.randomize() with { addr == 8'h80; };     // c_addr(10~1F) 가 꺼져 있어 가능
        check("sec9 c_addr 끈 상태", ok == 1 && r.addr == 8'h80);

        r.c_addr.constraint_mode(1);
        ok = r.randomize() with { addr == 8'h80; };     // 다시 켜면 불가능
        check("sec9 c_addr 켠 상태 → 실패", ok == 0);
        $display("[sec9] c_addr 켬 + addr==80 → ok=%0d", ok);    // ok=0

        r.data = 8'h4A;                                 // c_data 를 만족하는 값으로 고정
        r.data.rand_mode(0);
        check("sec9 rand_mode() 조회 = 0", r.data.rand_mode() == 0);
        for (int n = 0; n < 20; n++) begin
            if (!r.randomize() || r.data != 8'h4A) bad++;
        end
        check("sec9 rand_mode(0) 변수 고정", bad == 0);
        r.rand_mode(1);                                 // 복구
    endtask

    //==========================================================================
    // 10 절 : pre_randomize / post_randomize
    //==========================================================================
    task automatic sec10_callbacks();
        cb_item c = new();
        int     ok, bad = 0;
        bit [7:0] d_before;
        for (int n = 0; n < 10; n++) begin
            if (!c.randomize()) bad++;
            if (c.parity != ^c.data) bad++;
        end
        check("sec10 pre/post 각 10 회", c.pre_cnt == 10 && c.post_cnt == 10);
        check("sec10 post 에서 parity 계산", bad == 0);

        d_before = c.data;
        ok = c.randomize() with { data == 8'h00; };     // c_nz 와 충돌 → 실패
        $display("[sec10] 실패 후 pre=%0d post=%0d ok=%0d", c.pre_cnt, c.post_cnt, ok);
        // pre=11 post=10 ok=0  → 실패하면 post_randomize 는 호출되지 않는다
        check("sec10 실패 시 post 생략", ok == 0 && c.pre_cnt == 11 && c.post_cnt == 10 &&
                                         c.data == d_before);
    endtask

    //==========================================================================
    // 11 절 : std::randomize — 클래스 없이 지역/모듈 변수를 랜덤화
    //   간단한 TB 변수에 쓰기 좋다. constraint_mode 같은 제어는 없다.
    //==========================================================================
    task automatic sec11_std_randomize();
        int ok, bad = 0;
        int n_burst;
        for (int n = 0; n < 50; n++) begin
            ok = std::randomize(sx, sy) with { sx < sy; sy - sx >= 10; };
            if (!ok || !(sx < sy) || (sy - sx) < 10) bad++;
        end
        $display("[sec11] 마지막 sx=%0d sy=%0d", sx, sy);  // 예 : sx=37 sy=201 (sy-sx >= 10)
        check("sec11 std::randomize(sx, sy)", bad == 0);

        ok = std::randomize(n_burst) with { n_burst inside {[1:5]}; };
        check("sec11 지역 int 랜덤화", ok == 1 && n_burst >= 1 && n_burst <= 5);
    endtask

    //==========================================================================
    // 12 절 : seed 와 random stability
    //   - 객체마다 자기 RNG 를 가진다. new() 할 때 "만든 스레드의 RNG" 에서 seed 를 받는다.
    //     → 객체 생성 순서가 바뀌면 seed 가 바뀐다. 다른 스레드/객체의 randomize 는 영향 없음.
    //   - obj.srandom(seed)       : 객체 RNG 를 고정 seed 로
    //   - get_randstate/set_randstate : RNG 상태를 저장/복원 (같은 값을 다시 뽑기)
    //   - 전체 seed : xrun -svseed 1234 (또는 random), xsim -sv_seed 1234
    //     → 실패한 회귀(regression) 를 재현하려면 seed 를 로그에 꼭 남긴다.
    //   - process::self().srandom(seed) 로 현재 스레드 RNG 도 고정할 수 있다.
    //==========================================================================
    task automatic sec12_seed();
        basic_item b1 = new();
        basic_item b2 = new();
        string     st;
        bit [3:0]  v1, v2;
        int        diff = 0;

        b1.srandom(42);
        b2.srandom(42);
        for (int n = 0; n < 8; n++) begin
            void'(b1.randomize());
            void'(b2.randomize());
            if (b1.a != b2.a || b1.c != b2.c) diff++;
        end
        $display("[sec12] srandom(42) 두 객체 8 회 비교 diff=%0d", diff);     // diff=0
        check("sec12 같은 seed → 같은 순서", diff == 0);

        //  randstate 는 RNG 상태만 저장한다. randc 의 "이번 바퀴에 이미 나온 값" 기록은 포함되지
        //  않을 수 있어서(툴 구현), randc 가 같이 풀리면 복원 후 a 값이 달라질 수 있다.
        //  → randomize(a) 로 a 만 랜덤화해서 RNG 상태만으로 결과가 정해지게 한다.
        st = b1.get_randstate();
        void'(b1.randomize(a));
        v1 = b1.a;
        b1.set_randstate(st);
        void'(b1.randomize(a));
        v2 = b1.a;
        $display("[sec12] randstate 복원 v1=%0d v2=%0d", v1, v2);              // v1 == v2
        check("sec12 set_randstate 재현", v1 == v2);
    endtask

    //==========================================================================
    // 13 절 : 자주 하는 실수
    //   (a) 서로 모순인 constraint → randomize() = 0, 값 그대로. 툴은 경고를 찍는다
    //       (Xcelium : *W,SVRNDF 와 함께 어느 constraint 가 충돌했는지 출력).
    //   (b) unsigned 뺄셈 wrap : sy - sx > 5 는 sx > sy 여도 참이 된다 (32 비트 unsigned 로 커짐)
    //   (c) 8 비트 sum wrap  : arr.sum() 은 원소 폭으로 계산 (1-4 절)
    //   (d) rand 를 안 붙인 멤버 → 영원히 초기값. (e) rand 객체 핸들이 null → 하위 객체 랜덤화 안 됨
    //       class top_item; rand sub_item sub; function new(); sub = new(); endfunction endclass
    //   (f) 8'h10 <= x <= 8'h1F 같은 연쇄 비교 (1-2 절)
    //==========================================================================
    task automatic sec13_pitfalls();
        range_item r = new();
        int        ok;
        bit [7:0]  a0, d0;
        bit [7:0]  b3[3];
        int        real_sum;

        // (a) 모순
        void'(r.randomize());
        a0 = r.addr;
        d0 = r.data;
        ok = r.randomize() with { addr == 8'h00; };     // c_addr 는 10~1F
        $display("[sec13a] 모순 constraint → ok=%0d", ok);                      // ok=0
        check("sec13a 모순 → 실패, 값 유지", ok == 0 && r.addr == a0 && r.data == d0);

        // (b) unsigned wrap 함정 재현
        ok = std::randomize(sx, sy) with { sx > sy; sy - sx > 5; };
        $display("[sec13b] 함정 : ok=%0d sx=%0d sy=%0d (sx > sy 인데 통과)", ok, sx, sy);
        // ok=1 → 의도는 "sy 가 sx 보다 5 이상 크다" 였지만 sx > sy 와 동시에 성립해 버림
        check("sec13b wrap 함정 재현", ok == 1 && sx > sy);

        ok = std::randomize(sx, sy) with { sx > sy; int'(sy) - int'(sx) > 5; };
        $display("[sec13b] 수정 : ok=%0d (진짜 모순이므로 실패)", ok);          // ok=0
        check("sec13b signed 캐스팅으로 수정", ok == 0);
        //  더 좋은 수정 : sy > sx + 5;  (뺄셈을 덧셈으로 바꾸면 부호 문제가 없다)

        // (c) 8 비트 sum wrap (툴별 차이 가능성이 있어 결과만 출력, 검사는 안 함)
        ok = std::randomize(b3) with { b3.sum() == 8'd4; foreach (b3[i]) b3[i] >= 8'd100; };
        real_sum = int'(b3[0]) + int'(b3[1]) + int'(b3[2]);
        $display("[sec13c] sum()==4 & 각 원소>=100 → ok=%0d b3=%p 진짜 합=%0d", ok, b3, real_sum);
        // 예 : ok=1 b3='{172, 230, 114} 진짜 합=516 (= 2*256 + 4 → 8 비트로는 4)
    endtask

    //==========================================================================
    // 실행 순서
    //==========================================================================
    initial begin
        $display("[ex4_3] ===== 4-3 랜덤화와 constraint =====");
        sec1_rand_randc();
        sec2_return_check();
        sec3_basic_constraints();
        sec4_dist();
        sec5_array();
        sec6_solve_before();
        sec7_soft();
        sec8_inline();
        sec9_modes();
        sec10_callbacks();
        sec11_std_randomize();
        sec12_seed();
        sec13_pitfalls();

        if (err_cnt == 0) $display("[ex4_3] PASS  checks=%0d", chk_cnt);     // [ex4_3] PASS  checks=58
        else              $display("[ex4_3] FAIL  errors=%0d checks=%0d", err_cnt, chk_cnt);
        $finish;
    end

endmodule
