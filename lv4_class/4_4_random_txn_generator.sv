//==============================================================================
// 파일 : 4_4_random_txn_generator.sv
// 주제 : [Lv.4 / 4-4] ★ 중간 과제 : 랜덤 transaction 생성기 (FIFO 용)
// 실행 : xrun -sv 4_4_random_txn_generator.sv -top ex4_4 -svseed 1
//        (xsim) xvlog -sv 4_4_random_txn_generator.sv && xelab ex4_4 -s ex4_4 && xsim ex4_4 -R -sv_seed 1
//------------------------------------------------------------------------------
// 핵심 요약
//   - transaction(fifo_txn) : "한 번의 동작" 을 객체로. op(PUSH/POP/BOTH/IDLE), data, idle_gap.
//   - knob(손잡이) : rand 가 아닌 멤버(weight, max_gap, small_data) 를 constraint 에서 참조
//     → 테스트가 코드 수정 없이 분포를 바꾼다.
//   - generator : blueprint(청사진) 객체를 randomize → clone → id 붙여 mailbox 로 보낸다.
//     같은 핸들을 그대로 넣으면 큐 안의 모든 항목이 "같은 객체" 가 된다 (5 절 나쁜 예).
//   - 분포는 assoc array 히스토그램으로 눈으로 확인한다 (생성기가 의도대로 도는지 검증).
//   - 방향 바꾸기 3 가지
//       ① inline constraint : randomize() with { op == want_op; }  — 한 번만, 가볍게
//       ② knob 변경          : w_push=90 같은 값만 바꿈              — 프로파일 전환
//       ③ 상속(확장 클래스)  : 같은 이름 constraint 를 재정의           — 에러 주입 등 "모드" 추가
//     ③ 은 blueprint 핸들만 바꿔 끼우면 generator 코드는 그대로 (다형성, 4-2).
//   - 이 파일은 DUT 를 구동하지 않는다. 구동은 4-6 ~ 4-8 (virtual interface, driver).
//     대신 sync_fifo(2-10) 의 정책을 흉내 낸 "레벨 모델" 로 에러 주입 효과를 확인한다.
//==============================================================================
`timescale 1ns/1ps


//------------------------------------------------------------------------------
// 1. 설계 메모 : 무엇을 랜덤으로 할 것인가
//
//    sync_fifo(2-10) 의 입력은 iWR_EN, iWR_DATA, iRD_EN 세 개. 사이클 단위로 보면
//      | op      | iWR_EN | iRD_EN | data 의미   |
//      |---------|--------|--------|-------------|
//      | OP_IDLE | 0      | 0      | 무시 (0)    |
//      | OP_PUSH | 1      | 0      | 쓰는 값     |
//      | OP_POP  | 0      | 1      | 무시 (0)    |
//      | OP_BOTH | 1      | 1      | 쓰는 값     |
//    idle_gap : 이 txn 다음에 IDLE 사이클을 몇 개 넣을지 (backpressure 없는 버스의 "숨 고르기")
//
//    기본 분포 (knob 기본값)
//      op       : PUSH 40%, POP 30%, BOTH 20%, IDLE 10%  → 평균적으로 쌓이는 쪽 (full 경계 자주 침)
//      data     : 00 10%, FF 10%, 그 외 80%              → 코너 값(전부 0 / 전부 1) 을 일부러 자주
//      idle_gap : 0 ~ max_gap(3) 균등
//
//    왜 코너 값에 weight 를 따로 주나 : 균등 분포면 00/FF 가 각각 1/256 = 0.4% 밖에 안 나온다.
//      비트 고착(stuck-at) 이나 부호 확장 버그는 보통 이런 극단 값에서 드러난다.
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 2. package : transaction, 확장 transaction, generator, 통계
//------------------------------------------------------------------------------
package fifo_txn_pkg;

    typedef enum bit [1:0] {OP_IDLE, OP_PUSH, OP_POP, OP_BOTH} fifo_op_e;
    typedef enum bit       {ERR_OVF, ERR_UDF} err_kind_e;

    //==========================================================================
    // 2-1. fifo_txn
    //==========================================================================
    class fifo_txn;
        // 랜덤 필드
        rand fifo_op_e    op;
        rand bit [7:0]    data;
        rand int unsigned idle_gap;

        // 비랜덤 필드
        int unsigned      id;               // generator 가 붙이는 순번

        // knob : 테스트가 바꾸는 값. constraint 안에서 "상수처럼" 읽힌다.
        int unsigned      w_push     = 40;
        int unsigned      w_pop      = 30;
        int unsigned      w_both     = 20;
        int unsigned      w_idle     = 10;
        int unsigned      max_gap    = 3;
        bit               small_data = 1'b0;   // 1 : data 를 0~15 로 (디버그 때 읽기 쉽게)

        //----------------------------------------------------------------------
        // constraint 는 목적별로 잘게 나눈다 → 하나만 끄거나(constraint_mode) 재정의하기 쉽다.
        //----------------------------------------------------------------------
        constraint c_op {
            op dist { OP_PUSH := w_push, OP_POP := w_pop, OP_BOTH := w_both, OP_IDLE := w_idle };
        }
        constraint c_gap   { idle_gap <= max_gap; }
        //  나쁜 예 : idle_gap 상한을 안 두면 int unsigned 전체(0 ~ 4e9) 에서 고른다 → 시뮬이 멈춘 듯 보임

        constraint c_data  { data dist { 8'h00 := 1, 8'hFF := 1, [8'h01:8'hFE] :/ 8 }; }
        constraint c_small { small_data -> (data < 8'd16); }

        // POP/IDLE 은 data 를 안 쓰므로 0 으로 고정 → 로그/파형이 깔끔
        constraint c_nodata { (op inside {OP_IDLE, OP_POP}) -> (data == 8'h00); }

        // 순서 : op 를 먼저 dist 대로 정한 뒤 data 를 푼다.
        //   이게 없으면 c_nodata 때문에 해 공간이 PUSH/BOTH 쪽(data 256 가지) 으로 쏠려
        //   op 분포가 weight 와 달라질 수 있다 (4-3 의 6 절과 같은 현상).
        constraint c_order { solve op before data; }

        //----------------------------------------------------------------------
        // 출력 / 복사
        //----------------------------------------------------------------------
        virtual function string convert2string();
            return $sformatf("#%0d %7s data=%02h gap=%0d", id, op.name(), data, idle_gap);
        endfunction

        // copy_from : rhs 의 내용을 this 로. 확장 클래스가 super 로 이어 붙인다.
        virtual function void copy_from(fifo_txn rhs);
            op         = rhs.op;
            data       = rhs.data;
            idle_gap   = rhs.idle_gap;
            id         = rhs.id;
            w_push     = rhs.w_push;
            w_pop      = rhs.w_pop;
            w_both     = rhs.w_both;
            w_idle     = rhs.w_idle;
            max_gap    = rhs.max_gap;
            small_data = rhs.small_data;
        endfunction

        // clone : "같은 타입" 의 새 객체를 만들어 복사. virtual 이라 확장 클래스면 확장 객체가 나온다.
        virtual function fifo_txn clone();
            fifo_txn t = new();
            t.copy_from(this);
            return t;
        endfunction
    endclass

    //==========================================================================
    // 2-2. 에러 주입 확장 : fifo_err_txn
    //   - 부모와 "같은 이름" 의 constraint 를 선언하면 부모 것을 대체(override) 한다.
    //       c_op  : dist 대신 err_kind 에 따라 PUSH 만 / POP 만
    //       c_gap : 쉬지 않고 연속으로 (idle_gap == 0)
    //   - 이름이 다르면 대체가 아니라 "추가" → 부모의 dist 와 AND 로 같이 걸린다.
    //   - err_kind 는 knob (rand 아님) : 테스트가 "지금은 overflow 를 내라" 고 정한다.
    //   sync_fifo 에서의 효과 : PUSH 연속 → full 이후 oOVERFLOW, POP 연속 → empty 이후 oUNDERFLOW
    //==========================================================================
    class fifo_err_txn extends fifo_txn;
        err_kind_e err_kind = ERR_OVF;

        constraint c_op {
            (err_kind == ERR_OVF) -> (op == OP_PUSH);
            (err_kind == ERR_UDF) -> (op == OP_POP);
        }
        constraint c_gap { idle_gap == 0; }

        virtual function string convert2string();
            return {super.convert2string(), $sformatf(" [ERR %s]", err_kind.name())};
        endfunction

        virtual function void copy_from(fifo_txn rhs);
            fifo_err_txn e;
            super.copy_from(rhs);
            if ($cast(e, rhs)) err_kind = e.err_kind;   // rhs 가 확장 객체일 때만
        endfunction

        virtual function fifo_txn clone();
            fifo_err_txn t = new();
            t.copy_from(this);
            return t;                                    // 부모 타입 핸들로 반환 (실제는 확장 객체)
        endfunction
    endclass

    //==========================================================================
    // 2-3. generator
    //   blueprint 패턴 : generator 는 "fifo_txn 핸들" 하나만 안다.
    //     테스트가 gen.blueprint = 확장_객체; 로 바꿔 끼우면 generator 수정 없이 동작이 바뀐다.
    //   mailbox : 생산자(generator) → 소비자(driver) 사이 FIFO. (자세히는 4-5)
    //     여기서는 unbounded mailbox 라 put() 이 막히지 않는다.
    //==========================================================================
    class fifo_gen;
        string              name;
        mailbox #(fifo_txn) mbx;
        fifo_txn            blueprint;
        int unsigned        next_id;

        function new(string name, mailbox #(fifo_txn) mbx);
            this.name = name;
            this.mbx  = mbx;
            blueprint = new();
            next_id   = 0;
        endfunction

        // 공통 : blueprint 를 복제해 id 를 붙여 보낸다
        protected task send_clone();
            fifo_txn t;
            t      = blueprint.clone();
            t.id   = next_id;
            next_id++;
            mbx.put(t);
        endtask

        // ① 기본 : n 개를 constraint 대로
        task run(int unsigned n);
            repeat (n) begin
                if (!blueprint.randomize())
                    $fatal(1, "[%s] randomize 실패 (constraint 충돌?)", name);
                send_clone();
            end
        endtask

        // ② directed : op 만 고정, 나머지(data, gap) 는 여전히 랜덤
        //   want_op 는 fifo_txn 멤버 이름과 겹치지 않게 지었다 (겹치면 local:: 필요, 4-3 8 절)
        task run_op(fifo_op_e want_op, int unsigned n);
            repeat (n) begin
                if (!blueprint.randomize() with { op == want_op; })
                    $fatal(1, "[%s] randomize with 실패", name);
                send_clone();
            end
        endtask
    endclass

    //==========================================================================
    // 2-4. 통계 : assoc array 히스토그램
    //   - 키 종류에 상관없이 "나온 값만" 저장된다 (희소 데이터에 적합).
    //   - foreach 는 키 순서(정수 오름차순 / enum 값 순 / 문자열 사전순) 로 돈다.
    //   - 없는 키를 읽으면 기본값 + 경고가 나올 수 있어 exists() 로 먼저 확인한다.
    //==========================================================================
    class fifo_stats;
        int unsigned op_hist  [fifo_op_e];
        int unsigned gap_hist [int unsigned];
        int unsigned data_hist[string];       // PUSH/BOTH 의 data 만 : "00", "FF", "mid"
        int unsigned total;
        int unsigned n_wdata;                 // data 가 의미 있는 txn 수 (PUSH + BOTH)

        function void clear();
            op_hist.delete();
            gap_hist.delete();
            data_hist.delete();
            total   = 0;
            n_wdata = 0;
        endfunction

        function void add(fifo_txn t);
            string key;
            total++;
            if (!op_hist.exists(t.op))        op_hist[t.op] = 0;
            op_hist[t.op]++;
            if (!gap_hist.exists(t.idle_gap)) gap_hist[t.idle_gap] = 0;
            gap_hist[t.idle_gap]++;
            if (t.op inside {OP_PUSH, OP_BOTH}) begin
                n_wdata++;
                if      (t.data == 8'h00) key = "00";
                else if (t.data == 8'hFF) key = "FF";
                else                      key = "mid";
                if (!data_hist.exists(key)) data_hist[key] = 0;
                data_hist[key]++;
            end
        endfunction

        function int unsigned op_cnt(fifo_op_e o);
            return op_hist.exists(o) ? op_hist[o] : 0;
        endfunction

        function int unsigned data_cnt(string k);
            return data_hist.exists(k) ? data_hist[k] : 0;
        endfunction

        // 막대 : 100% = 50 글자
        function string bar(int unsigned cnt, int unsigned base);
            string s = "";
            int unsigned n;
            n = (base == 0) ? 0 : (cnt * 50) / base;
            repeat (n) s = {s, "#"};
            return s;
        endfunction

        function void print(string title);
            $display("  ---- %s : total=%0d ----", title, total);
            foreach (op_hist[k])
                $display("  op   %7s %5d (%5.1f%%) %s", k.name(), op_hist[k],
                         100.0 * op_hist[k] / total, bar(op_hist[k], total));
            foreach (gap_hist[k])
                $display("  gap  %7d %5d (%5.1f%%) %s", k, gap_hist[k],
                         100.0 * gap_hist[k] / total, bar(gap_hist[k], total));
            foreach (data_hist[k])
                $display("  data %7s %5d (%5.1f%%) %s", k, data_hist[k],
                         100.0 * data_hist[k] / n_wdata, bar(data_hist[k], n_wdata));
        endfunction
    endclass

endpackage


//------------------------------------------------------------------------------
// 3. 실행 TB
//    A. 기본 프로파일 2000 개 → constraint 위반 0, id 연속, 분포 ±5%
//    B. inline directed : PUSH 20 개
//    C. knob 변경 : PUSH 위주 + gap 0 + small data
//    D. 확장 클래스 에러 주입 : OVF 20 → UDF 20, 레벨 모델로 overflow/underflow 횟수 확인
//    E. 나쁜 예 : 같은 핸들 재사용
//    F. seed 재현성 : 같은 srandom → 같은 스트림
//    클럭/DUT 가 없으므로 시간은 흐르지 않는다 (0 시간에 전부 끝남). 안전장치로 watchdog 만 둔다.
//------------------------------------------------------------------------------
module ex4_4;
    import fifo_txn_pkg::*;

    localparam int N_DFLT = 2000;
    localparam int N_KNOB = 1000;
    localparam int DEPTH  = 8;           // sync_fifo(2-10) 기본 DEPTH

    mailbox #(fifo_txn) mbx = new();     // unbounded
    fifo_gen            gen;
    fifo_stats          st  = new();
    fifo_txn            rx_q[$];         // mailbox 에서 꺼낸 txn (소비자 역할)

    // 레벨 모델 : sync_fifo 의 2 절 정책 (full+BOTH → read 만, empty+BOTH → write 만)
    int                 lvl, n_ovf, n_udf;

    int                 err_cnt = 0;
    int                 chk_cnt = 0;

    function automatic void check(input string tag, input bit cond);
        chk_cnt++;
        if (!cond) begin
            err_cnt++;
            $display("[ex4_4] ERROR %s", tag);
        end
    endfunction

    // mailbox → rx_q (try_get 은 function 이라 function 안에서 쓸 수 있다)
    function automatic void drain();
        fifo_txn t;
        rx_q.delete();
        while (mbx.try_get(t)) rx_q.push_back(t);
    endfunction

    function automatic void model_reset();
        lvl   = 0;
        n_ovf = 0;
        n_udf = 0;
    endfunction

    function automatic void model_step(fifo_op_e op);
        bit wr, rd, wr_ok, rd_ok;
        wr    = (op == OP_PUSH) || (op == OP_BOTH);
        rd    = (op == OP_POP)  || (op == OP_BOTH);
        wr_ok = wr && (lvl != DEPTH);       // 판정은 "이번 사이클 전" 레벨로 (DUT 와 같음)
        rd_ok = rd && (lvl != 0);
        if (wr && !wr_ok) n_ovf++;
        if (rd && !rd_ok) n_udf++;
        lvl = lvl + int'(wr_ok) - int'(rd_ok);
    endfunction

    //==========================================================================
    // A. 기본 프로파일
    //==========================================================================
    task automatic test_a_default();
        int  bad_c = 0, bad_id = 0;
        real p;
        gen.run(N_DFLT);
        check("A mailbox 개수", mbx.num() == N_DFLT);
        drain();
        st.clear();
        foreach (rx_q[i]) begin
            st.add(rx_q[i]);
            if (rx_q[i].id != i) bad_id++;
            if (rx_q[i].idle_gap > rx_q[i].max_gap) bad_c++;
            if ((rx_q[i].op inside {OP_IDLE, OP_POP}) && rx_q[i].data != 8'h00) bad_c++;
        end
        $display("[A] 처음 3 개 : %s | %s | %s", rx_q[0].convert2string(),
                 rx_q[1].convert2string(), rx_q[2].convert2string());
        // 예 : #0 OP_PUSH data=5c gap=2 | #1  OP_POP data=00 gap=0 | #2 OP_BOTH data=ff gap=3
        st.print("A 기본 (seed 따라 숫자는 조금씩 다름)");
        //   (%7s / %7d 는 오른쪽 정렬, 막대 길이 = cnt*50/base 의 정수 나눗셈)
        //   op   OP_IDLE   203 ( 10.2%) #####
        //   op   OP_PUSH   792 ( 39.6%) ###################
        //   op    OP_POP   610 ( 30.5%) ###############
        //   op   OP_BOTH   395 ( 19.8%) #########
        //   gap        0   497 ( 24.9%) ############        (gap 1, 2, 3 도 약 25%)
        //   data      00   119 ( 10.0%) #####               (PUSH+BOTH = 792+395 = 1187 개 중)
        //   data      FF   121 ( 10.2%) #####
        //   data     mid   947 ( 79.8%) #######################################
        check("A constraint 위반 없음", bad_c == 0);
        check("A id 연속 0..N-1",       bad_id == 0);

        // 분포 검사 : N=2000 이면 표준편차 약 1.1% → ±5% 는 사실상 seed 무관
        p = real'(st.op_cnt(OP_PUSH)) / st.total;  check("A PUSH ~40%", p > 0.35 && p < 0.45);
        p = real'(st.op_cnt(OP_POP))  / st.total;  check("A POP  ~30%", p > 0.25 && p < 0.35);
        p = real'(st.op_cnt(OP_BOTH)) / st.total;  check("A BOTH ~20%", p > 0.15 && p < 0.25);
        p = real'(st.op_cnt(OP_IDLE)) / st.total;  check("A IDLE ~10%", p > 0.05 && p < 0.15);
        p = real'(st.data_cnt("00"))  / st.n_wdata; check("A data 00 ~10%", p > 0.05 && p < 0.15);
        p = real'(st.data_cnt("FF"))  / st.n_wdata; check("A data FF ~10%", p > 0.05 && p < 0.15);
    endtask

    //==========================================================================
    // B. inline directed : op 만 고정
    //==========================================================================
    task automatic test_b_inline();
        int bad = 0;
        gen.run_op(OP_PUSH, 20);
        drain();
        foreach (rx_q[i]) if (rx_q[i].op != OP_PUSH) bad++;
        $display("[B] run_op(PUSH, 20) → %0d 개, PUSH 아닌 것 %0d", rx_q.size(), bad);  // 20 개, 0
        check("B 전부 PUSH", rx_q.size() == 20 && bad == 0);
        // id 는 A 에 이어서 2000 부터
        check("B id 이어짐", rx_q[0].id == N_DFLT);
    endtask

    //==========================================================================
    // C. knob 변경 : 코드 수정 없이 프로파일 전환
    //   w_both=0, w_idle=0 : weight 0 인 값은 선택되지 않는다 (예상 0 개, 출력만)
    //   쓰고 나면 blueprint 를 새로 만들어 기본값으로 되돌린다 (knob 이 남아 있으면 다음 테스트 오염)
    //==========================================================================
    task automatic test_c_knob();
        int  bad_gap = 0, bad_data = 0;
        real p;
        gen.blueprint.w_push     = 90;
        gen.blueprint.w_pop      = 10;
        gen.blueprint.w_both     = 0;
        gen.blueprint.w_idle     = 0;
        gen.blueprint.max_gap    = 0;
        gen.blueprint.small_data = 1'b1;
        gen.run(N_KNOB);
        drain();
        st.clear();
        foreach (rx_q[i]) begin
            st.add(rx_q[i]);
            if (rx_q[i].idle_gap != 0) bad_gap++;
            if (rx_q[i].data >= 16)    bad_data++;
        end
        st.print("C PUSH 위주 / gap 0 / small data");
        //   op   OP_PUSH   903 ( 90.3%) #############################################
        //   op    OP_POP    97 (  9.7%) ####
        //   gap        0  1000 (100.0%) ##################################################
        //   data 00        ~615 ( 68%)  ← 기본(10%) 보다 훨씬 많다!
        //   data mid       ~288 ( 32%)     (PUSH 약 903 개 기준, FF 는 0 개)
        //   왜 00 이 68% 인가 :
        //     :/ 8 은 "원래 범위 01~FE 254 개" 에 8 을 나눈 것 → 값 하나당 8/254.
        //     small_data 로 01~0F 15 개만 남으면 그쪽 총 weight = 15 * 8/254 ≈ 0.47
        //     → 00 : 1 / (1 + 0.47) ≈ 68%,  mid : 32%
        //   교훈 : knob 으로 범위를 좁히면 dist 비율이 "의도와 다르게" 바뀐다. 히스토그램으로 꼭 확인.
        //   (dist 와 다른 constraint 가 겹칠 때의 정규화는 툴마다 조금 다를 수 있어 검사는 안 한다)
        p = real'(st.op_cnt(OP_PUSH)) / st.total;
        check("C PUSH >= 80%",    p >= 0.80);
        check("C gap 전부 0",     bad_gap == 0);
        check("C data < 16",      bad_data == 0);
        $display("[C] weight 0 인 BOTH=%0d IDLE=%0d", st.op_cnt(OP_BOTH), st.op_cnt(OP_IDLE));  // 0 0

        gen.blueprint = new();      // knob 기본값으로 복구
    endtask

    //==========================================================================
    // D. 확장 클래스로 에러 주입
    //   레벨 모델 (DEPTH=8, 빈 상태에서 시작)
    //     OVF 20 개 : 처음 8 개 저장, 나머지 12 개 overflow       → lvl=8, n_ovf=12
    //     UDF 20 개 : 처음 8 개 읽음, 나머지 12 개 underflow      → lvl=0, n_udf=12
    //==========================================================================
    task automatic test_d_err_inject();
        fifo_err_txn err_bp = new();
        fifo_err_txn e;
        int          bad_type = 0, bad_gap = 0;

        gen.blueprint = err_bp;             // 부모 핸들 ← 확장 객체 (generator 코드는 그대로)

        err_bp.err_kind = ERR_OVF;
        gen.run(20);
        err_bp.err_kind = ERR_UDF;
        gen.run(20);
        drain();

        model_reset();
        foreach (rx_q[i]) begin
            if (!$cast(e, rx_q[i])) bad_type++;     // clone 이 확장 객체를 만들었는가
            if (rx_q[i].idle_gap != 0) bad_gap++;
            model_step(rx_q[i].op);
        end
        $display("[D] %s", rx_q[0].convert2string());     // 예 : #3020 OP_PUSH data=a7 gap=0 [ERR ERR_OVF]
        $display("[D] %s", rx_q[39].convert2string());    // 예 : #3059  OP_POP data=00 gap=0 [ERR ERR_UDF]
        $display("[D] 레벨 모델 : lvl=%0d overflow=%0d underflow=%0d", lvl, n_ovf, n_udf);
        // lvl=0 overflow=12 underflow=12
        check("D clone 이 확장 타입",    bad_type == 0);
        check("D c_gap 재정의 (gap 0)",  bad_gap == 0);
        check("D 앞 20 개 PUSH",         rx_q[0].op == OP_PUSH && rx_q[19].op == OP_PUSH);
        check("D 뒤 20 개 POP",          rx_q[20].op == OP_POP && rx_q[39].op == OP_POP);
        check("D overflow 12 / underflow 12", n_ovf == 12 && n_udf == 12 && lvl == 0);

        gen.blueprint = new();              // 기본 blueprint 로 복구
    endtask

    //==========================================================================
    // E. 나쁜 예 : 같은 핸들을 3 번 put
    //   mailbox 에는 "객체" 가 아니라 "핸들(포인터)" 이 들어간다.
    //   → 세 칸 모두 같은 객체를 가리키고, 마지막 randomize 결과만 남는다.
    //==========================================================================
    task automatic test_e_bad_handle();
        fifo_txn t = new();
        for (int i = 0; i < 3; i++) begin
            void'(t.randomize());
            t.id = 100 + i;
            mbx.put(t);                     // 나쁜 예 : clone 없이 그대로
        end
        drain();
        $display("[E] 같은 핸들 3 번 put → id = %0d %0d %0d", rx_q[0].id, rx_q[1].id, rx_q[2].id);
        // id = 102 102 102  (100 101 102 가 아니다)
        check("E 같은 핸들 재사용 재현", rx_q[0].id == 102 && rx_q[1].id == 102 && rx_q[2] == rx_q[0]);
    endtask

    //==========================================================================
    // F. seed 재현성 : 두 generator 의 blueprint 에 같은 srandom
    //==========================================================================
    task automatic test_f_seed();
        fifo_gen g1 = new("g1", mbx);
        fifo_gen g2 = new("g2", mbx);
        fifo_txn q1[$];
        int      diff = 0;

        g1.blueprint.srandom(7);
        g1.run(50);
        drain();
        q1 = rx_q;                          // 큐 대입 = 핸들 목록 복사

        g2.blueprint.srandom(7);
        g2.run(50);
        drain();

        foreach (q1[i]) begin
            if (q1[i].op != rx_q[i].op || q1[i].data != rx_q[i].data ||
                q1[i].idle_gap != rx_q[i].idle_gap) diff++;
        end
        $display("[F] srandom(7) 두 generator 50 개 비교 diff=%0d", diff);     // diff=0
        check("F 같은 seed → 같은 스트림", q1.size() == 50 && rx_q.size() == 50 && diff == 0);
    endtask

    //==========================================================================
    // 실행 순서
    //==========================================================================
    initial begin
        $display("[ex4_4] ===== 4-4 랜덤 transaction 생성기 =====");
        gen = new("gen", mbx);
        test_a_default();
        test_b_inline();
        test_c_knob();
        test_d_err_inject();
        test_e_bad_handle();
        test_f_seed();

        if (err_cnt == 0) $display("[ex4_4] PASS  checks=%0d", chk_cnt);     // [ex4_4] PASS  checks=21
        else              $display("[ex4_4] FAIL  errors=%0d checks=%0d", err_cnt, chk_cnt);
        $finish;
    end

    // watchdog : 이 TB 는 시간이 흐르지 않지만, mailbox get() 같은 블로킹 호출을 추가했다가
    //            멈추는 경우를 대비해 둔다.
    initial begin
        #1ms;
        $display("[ex4_4] TIMEOUT");
        $finish;
    end

endmodule
