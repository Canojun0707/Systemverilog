//==============================================================================
// 파일 : 4_2_inheritance_polymorphism.sv
// 주제 : [Lv.4 / 4-2] 상속, 다형성, virtual 메서드
// 실행 : xrun -sv 4_2_inheritance_polymorphism.sv -top ex4_2
//        (xsim) xvlog -sv 4_2_inheritance_polymorphism.sv && xelab ex4_2 -s ex4_2 && xsim ex4_2 -R
//------------------------------------------------------------------------------
// 핵심 요약
//   - class B extends A : B 는 A 의 프로퍼티/메서드를 물려받고, 필요한 것만 추가·재정의.
//   - 자식 생성자 첫 줄은 super.new(...). 부모 → 자식 순서로 초기화된다.
//   - super.method() : 재정의한 메서드 안에서 부모 버전을 부른다 (덧붙이기).
//   - virtual 메서드 : 핸들 타입이 아니라 "실제 객체 타입" 의 메서드가 불린다 (동적 바인딩).
//     virtual 이 없으면 핸들 타입으로 정해진다 (정적 바인딩) → 다형성이 깨진다.
//   - 부모 핸들 = 자식 객체 : 그냥 대입 가능 (upcast).
//     자식 핸들 = 부모 핸들  : $cast 로만 가능 (downcast, 실행 중 타입 검사).
//   - virtual class + pure virtual : "틀" 만 정의. new 불가, 자식이 반드시 구현.
//   - interface class / implements : 다중 "규약" 상속 (메서드 목록만).
//   - UVM 의 copy/compare/print → do_copy/do_compare/convert2string 구조를 1 절(base_txn) 에서
//     만들고, 예제 TB 의 (6) 에서 확인한다.
//==============================================================================
// 지연(#) 을 쓰지 않는 파일이라 `timescale 을 두지 않았다.


package ex4_2_pkg;

    //--------------------------------------------------------------------------
    // 0. 트랜잭션을 적용할 대상 : 간단한 메모리 모델 (256 바이트, 연관 배열)
    //    쓰지 않은 주소를 읽으면 00 을 돌려준다.
    //--------------------------------------------------------------------------
    class mem_model;
        bit [7:0] mem [bit [7:0]];

        function void write(bit [7:0] a, bit [7:0] d);
            mem[a] = d;
        endfunction

        function bit [7:0] read(bit [7:0] a);
            if (mem.exists(a)) return mem[a];
            return 8'h00;
        endfunction
    endclass


    //--------------------------------------------------------------------------
    // 1. 부모 클래스 : virtual class base_txn
    //
    //   virtual class (= 추상 클래스)
    //     - base_txn b = new(...);  → 컴파일 에러. 직접 객체를 못 만든다.
    //     - 핸들 선언은 된다 : base_txn b;  (자식 객체를 가리키는 용도)
    //     - "트랜잭션이면 반드시 이런 메서드가 있다" 는 규약을 강제할 때 쓴다.
    //
    //   pure virtual function ...;
    //     - 몸체 없이 원형만. endfunction 도 없다.
    //     - 자식이 구현하지 않으면 그 자식도 virtual class 여야 한다 (아니면 컴파일 에러).
    //
    //   virtual function (몸체 있음)
    //     - 기본 동작을 주되, 자식이 바꿀 수 있게 열어 둔다.
    //     - 부모에서 한 번 virtual 이면 자식에서 virtual 을 안 써도 계속 virtual.
    //       그래도 읽는 사람을 위해 자식에서도 virtual 을 쓴다.
    //     - 재정의(override) 할 때 인자 개수·타입·방향·이름을 부모와 똑같이 맞춘다.
    //       반환형은 같은 타입이어야 하고, 클래스 타입이면 그 자식 클래스 타입도 표준상 허용
    //       (공변 반환형, 1800-2012 8.20). 다만 툴 호환을 위해 이 파일과 UVM 은 같은 타입을 쓴다.
    //
    //   비 virtual 메서드 (who_static)
    //     - 자식이 같은 이름을 만들어도 "핸들 타입" 의 것이 불린다. 3 절에서 확인.
    //
    //   템플릿 메서드 패턴 (UVM 과 같은 구조)
    //     - print / copy / compare 는 비 virtual 로 "공통 틀" 을 고정하고,
    //       실제 내용은 virtual 인 convert2string / do_copy / do_compare 에 맡긴다.
    //       → null 검사 같은 공통 처리를 한 곳에만 쓴다.
    //--------------------------------------------------------------------------
    virtual class base_txn;
        static int  next_id = 0;        // ID 발급기 (모든 자식 클래스가 공유)
        static bit  trace   = 1'b0;     // 1 이면 생성자 호출 순서를 찍는다

        string      name;
        int         id;
        bit [7:0]   addr;

        function new(string name = "base_txn");
            this.name = name;
            id        = next_id;
            next_id   = next_id + 1;
            if (trace) $display("    base_txn::new     (%s) id=%0d", name, id);
        endfunction

        // 자식이 반드시 구현해야 하는 것
        pure virtual function string   kind();
        pure virtual function void     apply(mem_model m);
        pure virtual function base_txn clone();

        // 자식이 덧붙일 수 있는 것
        virtual function string convert2string();
            // kind() 는 virtual → 부모 메서드 안에서 불러도 자식 버전이 불린다
            return $sformatf("%s#%0d addr=%02h", kind(), id, addr);
        endfunction

        virtual function void do_copy(base_txn rhs);
            addr = rhs.addr;
        endfunction

        virtual function bit do_compare(base_txn rhs);
            // kind 까지 비교해야 wr.compare(burst) 와 burst.compare(wr) 결과가 같다
            return (kind() == rhs.kind()) && (addr == rhs.addr);
        endfunction

        // 비 virtual : 정적 바인딩 시연용
        function string who_static();
            return "base_txn::who_static";
        endfunction

        // 공통 틀 (비 virtual)
        function void print();
            $display("  [%s] %s", name, convert2string());
        endfunction

        function void copy(base_txn rhs);
            if (rhs == null) begin
                $display("  ERROR : %s.copy(null)", name);
                return;
            end
            do_copy(rhs);
        endfunction

        function bit compare(base_txn rhs);
            if (rhs == null) return 1'b0;
            return do_compare(rhs);
        endfunction
    endclass


    //--------------------------------------------------------------------------
    // 2. 자식 클래스 : wr_txn extends base_txn
    //
    //   super.new(name)
    //     - 자식 생성자의 "첫 문장" 이어야 한다.
    //     - 생략하면 컴파일러가 super.new() (인자 없음) 를 자동으로 넣는다.
    //       → 부모 new 의 인자에 기본값이 없으면 컴파일 에러.
    //
    //   do_copy / do_compare 의 $cast
    //     - 인자 타입은 부모와 같아야 하므로 base_txn rhs 로 받는다.
    //     - rhs.data 는 컴파일 에러 (base_txn 에 data 가 없다) → $cast 로 wr_txn 핸들을 얻는다.
    //     - 부모 몫(addr) 은 super.do_copy / super.do_compare 에 맡긴다.
    //       → 부모에 필드가 추가돼도 자식은 고칠 필요가 없다.
    //--------------------------------------------------------------------------
    class wr_txn extends base_txn;
        bit [7:0] data;

        function new(string name = "wr_txn");
            super.new(name);
            if (trace) $display("    wr_txn::new       (%s)", name);
        endfunction

        virtual function string kind();
            return "WR";
        endfunction

        virtual function void apply(mem_model m);
            m.write(addr, data);
        endfunction

        // 재정의 + super 로 부모 결과에 덧붙이기
        virtual function string convert2string();
            return $sformatf("%s data=%02h", super.convert2string(), data);
        endfunction

        virtual function void do_copy(base_txn rhs);
            wr_txn r;
            super.do_copy(rhs);
            if ($cast(r, rhs)) data = r.data;
            else               $display("  ERROR : %s.copy : rhs is not wr_txn", name);
        endfunction

        virtual function bit do_compare(base_txn rhs);
            wr_txn r;
            if (!$cast(r, rhs)) return 1'b0;
            return super.do_compare(rhs) && (data == r.data);
        endfunction

        // clone = 새로 만들기 + copy. 반환형은 부모와 같은 base_txn.
        virtual function base_txn clone();
            wr_txn t;
            t = new(name);
            t.copy(this);
            return t;
        endfunction

        // 비 virtual 메서드를 같은 이름으로 다시 만듦 (재정의가 아니라 "가리기")
        function string who_static();
            return "wr_txn::who_static";
        endfunction
    endclass


    //--------------------------------------------------------------------------
    // 3. rd_txn : 읽기 트랜잭션. apply 후 읽은 값이 rdata 에 남는다.
    //--------------------------------------------------------------------------
    class rd_txn extends base_txn;
        bit [7:0] rdata;

        function new(string name = "rd_txn");
            super.new(name);
            if (trace) $display("    rd_txn::new       (%s)", name);
        endfunction

        virtual function string kind();
            return "RD";
        endfunction

        virtual function void apply(mem_model m);
            rdata = m.read(addr);
        endfunction

        virtual function string convert2string();
            return $sformatf("%s rdata=%02h", super.convert2string(), rdata);
        endfunction

        virtual function void do_copy(base_txn rhs);
            rd_txn r;
            super.do_copy(rhs);
            if ($cast(r, rhs)) rdata = r.rdata;
        endfunction

        virtual function bit do_compare(base_txn rhs);
            rd_txn r;
            if (!$cast(r, rhs)) return 1'b0;
            return super.do_compare(rhs) && (rdata == r.rdata);
        endfunction

        virtual function base_txn clone();
            rd_txn t;
            t = new(name);
            t.copy(this);
            return t;
        endfunction
    endclass


    //--------------------------------------------------------------------------
    // 4. 손자 클래스 : wr_burst_txn extends wr_txn  (base → wr → wr_burst)
    //   - addr 부터 len 개 주소에 data, data+1, ... 을 쓴다.
    //   - super 는 바로 위(wr_txn) 만 가리킨다. super.super 는 없다.
    //     wr_txn 의 메서드가 다시 super 를 부르므로 사슬처럼 base 까지 올라간다.
    //   - 8'(i) : 8 비트로 캐스팅. addr + i 는 8 비트 안에서 wrap (FF → 00).
    //--------------------------------------------------------------------------
    class wr_burst_txn extends wr_txn;
        int len;

        function new(string name = "wr_burst_txn");
            super.new(name);
            len = 1;
            if (trace) $display("    wr_burst_txn::new (%s)", name);
        endfunction

        virtual function string kind();
            return "WRB";
        endfunction

        virtual function void apply(mem_model m);
            for (int i = 0; i < len; i++)
                m.write(addr + 8'(i), data + 8'(i));
        endfunction

        virtual function string convert2string();
            return $sformatf("%s len=%0d", super.convert2string(), len);
        endfunction

        virtual function void do_copy(base_txn rhs);
            wr_burst_txn r;
            super.do_copy(rhs);                 // wr_txn::do_copy → base_txn::do_copy
            if ($cast(r, rhs)) len = r.len;
        endfunction

        virtual function bit do_compare(base_txn rhs);
            wr_burst_txn r;
            if (!$cast(r, rhs)) return 1'b0;
            return super.do_compare(rhs) && (len == r.len);
        endfunction

        virtual function base_txn clone();
            wr_burst_txn t;
            t = new(name);
            t.copy(this);
            return t;
        endfunction
    endclass


    //--------------------------------------------------------------------------
    // 5. 나쁜 예 : 자식이 부모와 같은 이름의 프로퍼티를 다시 선언 (shadowing)
    //   - 객체 안에 v 가 두 개 생긴다 (부모 것, 자식 것).
    //   - 어느 v 가 보이는지가 핸들 타입에 따라 달라진다 → 버그의 원인.
    //   - 프로퍼티에는 virtual 이 없다. 다형성은 "메서드" 로만 된다.
    //--------------------------------------------------------------------------
    class parent_c;
        int v = 1;
        virtual function int get_v();
            return v;
        endfunction
    endclass

    class child_c extends parent_c;
        int v = 2;                              // 부모 v 를 가린다 (쓰지 말 것)
        virtual function int get_v();
            return v;                           // 자식 v
        endfunction
        function int get_parent_v();
            return super.v;                     // 가려진 부모 v
        endfunction
    endclass


    //--------------------------------------------------------------------------
    // 6. interface class / implements  (SV-2012)
    //   - 프로퍼티 없이 pure virtual 메서드(+typedef, parameter) 만 가진 "규약".
    //   - extends 는 하나만 되지만 implements 는 여러 개 된다 (자바의 interface 와 같은 개념).
    //   - 구현하는 메서드는 반드시 virtual.
    //   - 모듈의 interface (신호 묶음, 2-7) 와 이름만 같고 전혀 다른 것.
    //   - UVM 라이브러리 자체는 거의 쓰지 않는다. 알아만 두면 된다.
    //     (오래된 툴 버전은 지원하지 않을 수 있다.)
    //--------------------------------------------------------------------------
    interface class printable;
        pure virtual function string to_str();
    endclass

    interface class resettable;
        pure virtual function void reset();
    endclass

    class status_reg implements printable, resettable;
        bit [7:0] val;

        virtual function string to_str();
            return $sformatf("status_reg val=%02h", val);
        endfunction

        virtual function void reset();
            val = 8'h00;
        endfunction
    endclass

endpackage


//==============================================================================
// 7. 예제 TB : ex4_2
//==============================================================================
module ex4_2;
    import ex4_2_pkg::*;

    int err_cnt = 0;
    int chk_cnt = 0;

    base_txn     b;
    base_txn     q[$];                  // 다형성 큐 : 어떤 트랜잭션이든 담는다
    wr_txn       w, w1, w2, w3;
    rd_txn       r, r1, r2, rr;
    wr_burst_txn wb, wb2;
    parent_c     pc;
    child_c      c;
    mem_model    mm;
    status_reg   sreg;
    printable    pr;
    resettable   rs_h;
    int          n_wr, n_rd, k;
    bit          ok;
    bit [7:0]    exp_rd [4] = '{8'hA1, 8'h31, 8'hB2, 8'h00};

    function automatic void check(bit cond, string msg);
        chk_cnt++;
        if (!cond) begin
            err_cnt++;
            $display("  ERROR : %s", msg);
        end
    endfunction

    // 트랜잭션 생성 도우미
    function automatic wr_txn make_wr(string nm, bit [7:0] a, bit [7:0] d);
        wr_txn t;
        t      = new(nm);
        t.addr = a;
        t.data = d;
        return t;
    endfunction

    function automatic wr_burst_txn make_wrb(string nm, bit [7:0] a, bit [7:0] d, int n);
        wr_burst_txn t;
        t      = new(nm);
        t.addr = a;
        t.data = d;
        t.len  = n;
        return t;
    endfunction

    function automatic rd_txn make_rd(string nm, bit [7:0] a);
        rd_txn t;
        t      = new(nm);
        t.addr = a;
        return t;
    endfunction

    initial begin
        //----------------------------------------------------------------------
        // (1) 상속과 생성자 순서
        //     super.new 가 첫 줄이므로 부모 → 자식 → 손자 순서로 찍힌다.
        //----------------------------------------------------------------------
        $display("--- (1) inheritance / constructor chain ---");
        base_txn::trace = 1'b1;
        wb = new("wb0");
        //     base_txn::new     (wb0) id=0
        //     wr_txn::new       (wb0)
        //     wr_burst_txn::new (wb0)
        base_txn::trace = 1'b0;
        wb.addr = 8'h20;                        // base_txn 에서 물려받은 프로퍼티
        wb.data = 8'h30;                        // wr_txn 에서 물려받은 프로퍼티
        wb.len  = 3;                            // 자기 프로퍼티
        wb.print();                             //   [wb0] WRB#0 addr=20 data=30 len=3
        check(wb.id == 0 && wb.kind() == "WRB", "inherited fields");
        // b = new("x");   // 나쁜 예 : virtual class 는 new 불가 → 컴파일 에러

        //----------------------------------------------------------------------
        // (2) 재정의(override) 와 super.method
        //     wr_txn::convert2string = base_txn::convert2string + " data=.."
        //----------------------------------------------------------------------
        $display("--- (2) override + super ---");
        w = make_wr("w0", 8'h10, 8'hA1);
        w.print();                              //   [w0] WR#1 addr=10 data=a1
        check(w.convert2string() == "WR#1 addr=10 data=a1", "super.convert2string chain");

        //----------------------------------------------------------------------
        // (3) 부모 핸들 → 자식 객체, virtual vs 비 virtual
        //
        //       호출                핸들 타입   객체 타입   불리는 것
        //       ------------------  ----------  ----------  ----------------------
        //       b.convert2string()  base_txn    wr_txn      wr_txn 의 것 (virtual)
        //       b.who_static()      base_txn    wr_txn      base_txn 의 것 (비 virtual)
        //       w.who_static()      wr_txn      wr_txn      wr_txn 의 것
        //
        //     b.data 는 컴파일 에러 : 컴파일러는 핸들 타입(base_txn) 의 멤버만 안다.
        //----------------------------------------------------------------------
        $display("--- (3) virtual dispatch ---");
        b = w;                                  // upcast : 그냥 대입
        $display("  b.convert2string() = %s", b.convert2string());   // b.convert2string() = WR#1 addr=10 data=a1
        $display("  b.who_static()     = %s", b.who_static());       // b.who_static()     = base_txn::who_static
        $display("  w.who_static()     = %s", w.who_static());       // w.who_static()     = wr_txn::who_static
        check(b.kind() == "WR",                         "virtual -> object type");
        check(b.who_static() == "base_txn::who_static", "non-virtual -> handle type");
        check(w.who_static() == "wr_txn::who_static",   "non-virtual on derived handle");

        b = wb;                                 // 같은 핸들, 다른 객체
        $display("  b.convert2string() = %s", b.convert2string());   // b.convert2string() = WRB#0 addr=20 data=30 len=3
        check(b.kind() == "WRB", "virtual -> grandchild");
        // b.data = 8'h00;  // 나쁜 예 : 컴파일 에러 (base_txn 에 data 없음)

        //----------------------------------------------------------------------
        // (4) $cast : downcast
        //
        //   함수형  ok = $cast(dst, src);  실패하면 0, dst 는 그대로 → 분기에 쓴다
        //   태스크형     $cast(dst, src);  실패하면 런타임 에러 → "반드시 성공" 일 때만
        //   w2 = b;  → 나쁜 예 : 부모 → 자식 직접 대입은 컴파일 에러
        //
        //   성공 조건 : src 가 가리키는 "실제 객체" 가 dst 타입이거나 그 자식.
        //     wr_burst 객체 → wr_txn 핸들  : 성공 (burst 는 wr 의 일종, is-a)
        //     wr 객체       → wr_burst 핸들 : 실패 (len 이 없는 객체)
        //     rd 객체       → wr_txn 핸들  : 실패
        //----------------------------------------------------------------------
        $display("--- (4) $cast ---");
        r  = make_rd("r0", 8'h10);              // id=2
        w2 = null;
        b  = wb;
        ok = $cast(w2, b);
        $display("  wr_burst -> wr_txn : ok=%0d data=%02h", ok, w2.data);    // wr_burst -> wr_txn : ok=1 data=30
        check(ok == 1'b1 && w2 == wb, "cast grandchild to child");

        b  = w;
        ok = $cast(wb2, b);
        $display("  wr -> wr_burst     : ok=%0d", ok);                       // wr -> wr_burst     : ok=0
        check(ok == 1'b0 && wb2 == null, "cast parent object to child fails");

        b  = r;
        w2 = null;
        ok = $cast(w2, b);
        $display("  rd -> wr_txn       : ok=%0d (w2 null=%0d)", ok, w2 == null); // rd -> wr_txn       : ok=0 (w2 null=1)
        check(ok == 1'b0 && w2 == null, "cast to sibling fails");

        $cast(r2, b);                           // 태스크형 : 여기서는 성공이 확실
        check(r2 == r, "task form cast");

        //----------------------------------------------------------------------
        // (5) 나쁜 예 : 프로퍼티 가리기 (shadowing)
        //----------------------------------------------------------------------
        $display("--- (5) property shadowing ---");
        c  = new();
        pc = c;
        $display("  pc.v=%0d c.v=%0d pc.get_v()=%0d c.get_parent_v()=%0d",
                 pc.v, c.v, pc.get_v(), c.get_parent_v());
                                                // pc.v=1 c.v=2 pc.get_v()=2 c.get_parent_v()=1
        check(pc.v == 1 && c.v == 2, "property is not virtual");
        check(pc.get_v() == 2,       "method is virtual");

        //----------------------------------------------------------------------
        // (6) copy / compare / clone  (UVM 과 같은 구조)
        //   copy  : 이미 있는 객체에 값 덮어쓰기 (name, id 는 그대로)
        //   clone : 새 객체 + copy. 반환은 base_txn 핸들 → 필요하면 $cast
        //   compare : kind 가 다르면 0, 같으면 필드 비교 (id, name 은 비교 안 함)
        //----------------------------------------------------------------------
        $display("--- (6) copy / compare / clone ---");
        base_txn::next_id = 10;                 // 출력 보기 쉽게 ID 를 10 부터
        w1 = make_wr("w1", 8'h40, 8'h5A);       // id=10
        b  = w1.clone();                        // id=11 (clone 안의 new)
        b.print();                              //   [w1] WR#11 addr=40 data=5a
        ok = b.compare(w1);
        $display("  clone.compare(w1)        = %0d", ok);   // clone.compare(w1)        = 1
        check(ok == 1'b1, "clone equals original");

        $cast(w2, b);                           // clone 결과는 wr_txn 이 확실
        w2.data = 8'h00;
        ok = b.compare(w1);
        $display("  modified.compare(w1)     = %0d", ok);   // modified.compare(w1)     = 0
        check(ok == 1'b0, "modified clone differs");
        check(w1.data == 8'h5A, "clone is independent");

        w3 = new("w3");                         // id=12
        w3.copy(w1);
        w3.print();                             //   [w3] WR#12 addr=40 data=5a
        check(w3.compare(w1) == 1'b1, "copy then compare");

        r1      = new("r1");                    // id=13
        r1.addr = 8'h40;
        ok      = w1.compare(r1);
        $display("  wr.compare(rd)           = %0d", ok);   // wr.compare(rd)           = 0
        check(ok == 1'b0, "different type compare");

        b = wb.clone();                         // id=14, 손자 클래스도 같은 방식
        b.print();                              //   [wb0] WRB#14 addr=20 data=30 len=3
        check(b.compare(wb) == 1'b1, "burst clone compare");
        check(w2.compare(wb) == 1'b0 && wb.compare(w1) == 1'b0, "wr vs burst compare (symmetric)");

        //----------------------------------------------------------------------
        // (7) 다형성 큐 : 종류가 다른 트랜잭션을 한 큐에 넣고 같은 코드로 처리
        //     foreach 안에는 if (WR) ... else if (RD) ... 가 없다.
        //     새 트랜잭션 종류가 생겨도 이 루프는 고칠 필요가 없다 → 다형성의 이점.
        //----------------------------------------------------------------------
        $display("--- (7) polymorphic queue ---");
        base_txn::next_id = 0;
        mm = new();
        q.delete();
        q.push_back(make_wr ("t0", 8'h10, 8'hA1));         // 자식 핸들 → base_txn 큐 : upcast
        q.push_back(make_wr ("t1", 8'h11, 8'hB2));
        q.push_back(make_wrb("t2", 8'h20, 8'h30, 3));      // 20:30, 21:31, 22:32
        q.push_back(make_rd ("t3", 8'h10));
        q.push_back(make_rd ("t4", 8'h21));
        q.push_back(make_rd ("t5", 8'h11));
        q.push_back(make_rd ("t6", 8'h99));                // 쓴 적 없는 주소 → 00

        foreach (q[i]) begin
            q[i].apply(mm);                     // 객체 타입에 따라 write / burst / read
            q[i].print();
        end
        //   [t0] WR#0 addr=10 data=a1
        //   [t1] WR#1 addr=11 data=b2
        //   [t2] WRB#2 addr=20 data=30 len=3
        //   [t3] RD#3 addr=10 rdata=a1
        //   [t4] RD#4 addr=21 rdata=31
        //   [t5] RD#5 addr=11 rdata=b2
        //   [t6] RD#6 addr=99 rdata=00

        // $cast 로 종류별로 골라내기 (wr_burst 도 wr_txn 으로 잡힌다)
        n_wr = 0;
        n_rd = 0;
        k    = 0;
        foreach (q[i]) begin
            if ($cast(w2, q[i])) n_wr++;
            if ($cast(rr, q[i])) begin
                n_rd++;
                check(rr.rdata == exp_rd[k], $sformatf("read %s", rr.name));
                k++;
            end
        end
        $display("  n_wr=%0d n_rd=%0d mem entries=%0d", n_wr, n_rd, mm.mem.num());
                                                // n_wr=3 n_rd=4 mem entries=5
        check(n_wr == 3 && n_rd == 4, "kind count");
        check(mm.mem.num() == 5,      "memory entries");

        //----------------------------------------------------------------------
        // (8) interface class
        //     같은 객체를 서로 다른 "규약" 핸들로 본다.
        //----------------------------------------------------------------------
        $display("--- (8) interface class ---");
        sreg     = new();
        sreg.val = 8'h3C;
        pr       = sreg;                        // printable 로 보기
        rs_h     = sreg;                        // resettable 로 보기
        $display("  %s", pr.to_str());          //   status_reg val=3c
        rs_h.reset();
        $display("  %s", pr.to_str());          //   status_reg val=00
        check(sreg.val == 8'h00, "interface class dispatch");

        //----------------------------------------------------------------------
        // 결과
        //----------------------------------------------------------------------
        if (err_cnt == 0) $display("[ex4_2] PASS  checks=%0d", chk_cnt);       // [ex4_2] PASS  checks=26
        else              $display("[ex4_2] FAIL  errors=%0d checks=%0d", err_cnt, chk_cnt);
        $finish;
    end

endmodule
