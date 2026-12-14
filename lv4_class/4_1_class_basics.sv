//==============================================================================
// 파일 : 4_1_class_basics.sv
// 주제 : [Lv.4 / 4-1] class 기초 — 객체, 핸들, 생성자
// 실행 : xrun -sv 4_1_class_basics.sv -top ex4_1
//        (xsim) xvlog -sv 4_1_class_basics.sv && xelab ex4_1 -s ex4_1 && xsim ex4_1 -R
//------------------------------------------------------------------------------
// 핵심 요약
//   - class 는 "설계도", 객체(object) 는 new() 로 만든 "실체", 핸들(handle) 은 객체를 가리키는 "포인터".
//   - 핸들을 선언만 하면 null. new() 를 불러야 객체가 생긴다.
//   - h2 = h1 은 객체 복사가 아니라 핸들 복사 → 두 핸들이 같은 객체를 본다.
//   - h2 = new h1 은 얕은 복사(shallow copy) : 필드 값은 복사, 안에 든 핸들은 공유.
//     깊은 복사(deep copy) 는 copy() 메서드를 직접 만들어야 한다.
//   - static 멤버는 모든 객체가 하나를 공유한다 (객체 수 세기, ID 발급).
//   - local : 그 클래스 안에서만 / protected : 그 클래스 + 자식 클래스에서만 접근.
//   - extern 으로 선언만 클래스 안에 두고, 몸체는 class::method 로 밖에 쓴다.
//   - 소멸자(destructor) 가 없다. 아무 핸들도 가리키지 않는 객체는 자동 회수(GC).
//   - class stack #(type T) : 타입 파라미터 클래스. 특수화마다 static 멤버가 따로 생긴다.
//   - typedef class X; : 아직 정의 안 된 클래스를 먼저 이름만 알린다 (상호 참조).
//   - class 는 TB 전용. 합성 툴은 class 를 받지 않는다.
//==============================================================================
// 지연(#) 을 쓰지 않는 파일이라 `timescale 을 두지 않았다.


//------------------------------------------------------------------------------
// 0. struct 와 class 비교 (Lv.2 의 struct 를 알고 있다는 전제)
//
//      항목              struct                     class
//      ----------------  -------------------------  ------------------------------
//      메모리            변수 선언과 동시에 존재    new() 를 불러야 생김 (동적)
//      대입 a = b        값 전체 복사               핸들만 복사 (같은 객체 공유)
//      메서드            없음                       function / task 를 가짐
//      상속 / 다형성     없음                       extends, virtual (4-2)
//      랜덤화            제한적                     rand / constraint (4-3)
//      합성              가능 (packed struct)       불가 — TB 전용
//
//   검증에서 class 를 쓰는 이유 : 트랜잭션 하나를 "데이터 + 그 데이터를 다루는 동작"
//   으로 묶어서 만들고, 필요한 만큼 동적으로 만들고, 큐에 넣고, 버릴 수 있기 때문.
//------------------------------------------------------------------------------


package ex4_1_pkg;

    //--------------------------------------------------------------------------
    // 1. 가장 단순한 클래스 : header
    //
    //   class 이름;
    //       프로퍼티 (변수)
    //       메서드  (function / task)
    //   endclass
    //
    //   - new() 는 생성자. 반환형을 쓰지 않는다. 안 만들면 툴이 빈 new() 를 넣어준다.
    //   - 인자에 기본값을 주면 new() 처럼 인자 없이도 부를 수 있다.
    //   - this : "지금 이 객체". 인자 이름이 프로퍼티 이름과 같을 때 구별에 쓴다.
    //       this.ch = ch;   → 왼쪽 = 프로퍼티, 오른쪽 = 인자
    //       ch = ch;        → 나쁜 예 : 둘 다 인자(가장 가까운 이름) → 프로퍼티는 그대로 0
    //   - 클래스 안의 메서드는 기본이 automatic (Lv.2 의 module function 과 다름).
    //--------------------------------------------------------------------------
    class header;
        bit [3:0] ch;
        bit [7:0] tag;

        function new(bit [3:0] ch = 4'd0, bit [7:0] tag = 8'h00);
            this.ch  = ch;
            this.tag = tag;
        endfunction

        // 깊은 복사용 : 같은 값을 가진 "새" header 객체를 돌려준다
        function header copy();
            header h;
            h = new(ch, tag);
            return h;
        endfunction

        function string to_str();
            return $sformatf("ch=%0d tag=%02h", ch, tag);
        endfunction
    endclass


    //--------------------------------------------------------------------------
    // 2. packet : static / local / protected / extern / 포함 객체
    //
    //   static int count
    //     - 객체마다 따로가 아니라 클래스에 하나. packet::count 로 접근.
    //     - 객체 핸들로도 접근 가능 (p.count) 하지만 읽는 사람이 헷갈리므로 :: 를 쓴다.
    //     - static 메서드는 this 가 없다 → 일반(비 static) 프로퍼티를 못 건드린다.
    //
    //   local / protected
    //     - 기본(아무것도 안 붙임) 은 public : 밖에서 p.addr 로 마음대로 읽고 쓴다.
    //     - local   int secret : 밖에서 p.secret 쓰면 컴파일 에러. 자식 클래스도 못 씀.
    //     - protected int prot_val : 밖에서는 못 쓰고, 자식 클래스(4-2) 에서는 쓸 수 있다.
    //     - 주의 : local 은 "클래스 단위" 다. 같은 packet 클래스의 메서드라면
    //       다른 packet 객체의 secret 도 읽을 수 있다 (copy() 에서 p.secret = secret).
    //     - UVM 에서는 거의 public 으로 쓴다. 캡슐화가 필요한 라이브러리 코드에서 쓴다.
    //
    //   extern
    //     - 클래스 안에는 원형(prototype) 만, 몸체는 클래스 밖에 packet::이름 으로.
    //     - 클래스 선언이 짧아져서 "무엇을 하는 클래스인지" 한눈에 보인다.
    //     - 몸체는 클래스와 같은 범위(여기서는 같은 package) 에 있어야 한다.
    //     - 기본 인자값은 원형에만 쓰고 몸체에서는 뺀다 (UVM 라이브러리도 이 방식).
    //--------------------------------------------------------------------------
    class packet;
        // public 프로퍼티
        bit [7:0]     addr;
        bit [31:0]    data;
        header        hdr;          // 다른 객체에 대한 핸들 (포함 관계, has-a)
        int           id;

        // 모든 packet 이 공유
        static int    count = 0;

        // 접근 제한
        local     int secret;
        protected int prot_val;

        // 원형만 선언
        extern function new(bit [7:0] addr = 8'h00, bit [31:0] data = 32'h0);
        extern function string to_str();
        extern function packet copy();
        extern static function int get_count();

        // 짧은 메서드는 안에 바로 써도 된다
        function void set_secret(int v);
            secret = v;
        endfunction

        function int get_secret();
            return secret;
        endfunction
    endclass

    // 생성자 몸체 : 반환형 없이 packet::new
    function packet::new(bit [7:0] addr, bit [31:0] data);
        this.addr = addr;
        this.data = data;
        hdr       = new();          // 포함 객체도 생성자에서 만든다 (안 하면 hdr == null)
        count++;                    // static : 모든 객체가 같은 count 를 올린다
        id        = count;          // 1, 2, 3 ... 순서대로 ID 발급
        secret    = 0;
        prot_val  = 0;
    endfunction

    function string packet::to_str();
        return $sformatf("id=%0d addr=%02h data=%08h hdr(%s)", id, addr, data, hdr.to_str());
    endfunction

    // 깊은 복사 : 새 packet 을 만들고, 포함 객체(hdr) 도 새로 만들어 복사
    //   - new() 를 거치므로 count 가 오르고 새 id 를 받는다 (이 파일의 선택).
    //     UVM 의 copy() 는 "이미 있는 객체에 값을 덮어쓰기", clone() 은 "새로 만들고 복사".
    //   - new() 가 만든 빈 hdr 는 아래 p.hdr = hdr.copy() 로 버려진다 → 자동 회수.
    function packet packet::copy();
        packet p;
        p          = new(addr, data);
        p.hdr      = hdr.copy();
        p.secret   = secret;        // 같은 클래스 안이라 다른 객체의 local 도 접근 가능
        p.prot_val = prot_val;
        return p;
    endfunction

    // static 메서드 몸체에는 static 을 다시 쓰지 않는다
    function int packet::get_count();
        return count;
        // return id;   // 나쁜 예 : static 메서드에는 this 가 없어 id 에 접근 불가 → 컴파일 에러
    endfunction


    //--------------------------------------------------------------------------
    // 3. 파라미터 클래스 : class stack #(type T = int, int DEPTH = 4)
    //
    //   - Lv.2 의 module #(parameter) 와 같은 생각. 타입까지 파라미터로 받는다.
    //   - stack #(int, 4) 와 stack #(string, 2) 는 "서로 다른 클래스" 다.
    //     → static 멤버(inst_cnt) 도 특수화마다 따로 있다.
    //   - typedef 로 이름을 붙여 쓰면 #(...) 를 반복하지 않아도 된다.
    //   - UVM 의 uvm_driver #(REQ), uvm_sequencer #(REQ) 가 바로 이 방식.
    //--------------------------------------------------------------------------
    class stack #(type T = int, int DEPTH = 4);
        local T     items[$];       // 큐 : 크기가 변하는 배열
        static int  inst_cnt = 0;

        function new();
            inst_cnt++;
        endfunction

        // 가득 차 있으면 0 을 돌려주고 무시
        function bit push(T v);
            if (items.size() >= DEPTH) return 1'b0;
            items.push_back(v);
            return 1'b1;
        endfunction

        // 비어 있으면 0. 값은 output 인자로 (LIFO : 마지막에 넣은 것이 먼저 나온다)
        function bit pop(output T v);
            if (items.size() == 0) return 1'b0;
            v = items.pop_back();
            return 1'b1;
        endfunction

        function int size();
            return items.size();
        endfunction
    endclass

    typedef stack #(int,    4) int_stack_t;
    typedef stack #(string, 2) str_stack_t;


    //--------------------------------------------------------------------------
    // 4. typedef class : 전방 선언 (forward declaration)
    //
    //   req_c 안에 rsp_c 핸들이 있고, rsp_c 안에 req_c 핸들이 있다 (상호 참조).
    //   컴파일러는 위에서 아래로 읽으므로 req_c 를 읽을 때 rsp_c 를 모른다.
    //   → typedef class rsp_c; 로 "이런 클래스가 뒤에 나온다" 고 먼저 알린다.
    //   (UVM 소스에도 typedef class uvm_component; 같은 줄이 많다.)
    //--------------------------------------------------------------------------
    typedef class rsp_c;

    class req_c;
        int   tag;
        rsp_c rsp;                  // 여기서 rsp_c 는 아직 이름만 알려진 상태

        function new(int tag);
            this.tag = tag;
        endfunction
    endclass

    class rsp_c;
        int   status;
        req_c req;

        function new(req_c req);
            this.req = req;
            status   = req.tag * 2;
            req.rsp  = this;        // 요청 객체에 "나" 를 연결 → 양방향 연결 완성
        endfunction
    endclass

endpackage


//==============================================================================
// 5. 예제 TB : ex4_1
//   - 클래스 핸들은 모두 모듈 레벨에 선언한다
//     (static initial 블록 안에서 초기값 있는 변수 선언을 피하는 규칙).
//==============================================================================
module ex4_1;
    import ex4_1_pkg::*;

    int err_cnt = 0;
    int chk_cnt = 0;

    packet      p1, p2, p3, p4;
    int_stack_t s_int_a, s_int_b;
    str_stack_t s_str;
    req_c       rq;
    rsp_c       rs;
    int         iv;
    string      str_v;
    bit         ok;

    function automatic void check(bit cond, string msg);
        chk_cnt++;
        if (!cond) begin
            err_cnt++;
            $display("  ERROR : %s", msg);
        end
    endfunction

    initial begin
        //----------------------------------------------------------------------
        // (1) null 핸들
        //     선언만 한 핸들은 null. 이 상태에서 p1.addr 에 접근하면 런타임 에러
        //     (Xcelium : null object access / xsim : FATAL_ERROR ... null).
        //     → 의심되면 if (p1 != null) 로 먼저 확인.
        //----------------------------------------------------------------------
        $display("--- (1) null handle ---");
        $display("  p1 == null : %0d", p1 == null);                 // p1 == null : 1
        check(p1 == null, "default handle is null");
        // p1.addr = 8'h01;    // 나쁜 예 : null 핸들 접근 → 런타임 에러로 시뮬 중단

        //----------------------------------------------------------------------
        // (2) new() : 기본값 / 위치 인자 / 이름 인자
        //----------------------------------------------------------------------
        $display("--- (2) new ---");
        p1 = new();                                 // addr=00, data=0 (기본값)
        p2 = new(8'h10, 32'hCAFE_0001);             // 위치로 전달
        p3 = new(.data(32'h55));                    // 이름으로 전달, addr 은 기본값
        $display("  p1 : %s", p1.to_str());         // p1 : id=1 addr=00 data=00000000 hdr(ch=0 tag=00)
        $display("  p2 : %s", p2.to_str());         // p2 : id=2 addr=10 data=cafe0001 hdr(ch=0 tag=00)
        $display("  p3 : %s", p3.to_str());         // p3 : id=3 addr=00 data=00000055 hdr(ch=0 tag=00)
        $display("  packet::count = %0d", packet::count);   // packet::count = 3
        check(p2.addr == 8'h10 && p2.data == 32'hCAFE_0001, "new with args");
        check(p3.addr == 8'h00 && p3.data == 32'h55,        "new with named arg");
        check(packet::count == 3,                           "static count after 3 new");

        //----------------------------------------------------------------------
        // (3) 핸들 대입 : 객체는 그대로 하나, 핸들만 둘
        //
        //       p2 ──┐
        //            ├──> [packet id=2]
        //       p4 ──┘
        //----------------------------------------------------------------------
        $display("--- (3) handle assignment ---");
        p4      = p2;
        p4.addr = 8'h20;                            // p4 로 바꿨는데 ...
        $display("  p2.addr = %02h", p2.addr);      // p2.addr = 20   (p2 도 바뀜)
        check(p2.addr == 8'h20, "handle copy shares object");
        check(p4 == p2,         "same object");     // == 는 핸들(주소) 비교
        check(packet::count == 3, "no new object by handle copy");

        //----------------------------------------------------------------------
        // (4) 얕은 복사 : p4 = new p2;
        //     - 새 packet 객체를 만들고 p2 의 프로퍼티를 비트 그대로 복사.
        //     - 생성자를 부르지 않는다 → count 그대로, id 도 2 로 같다.
        //     - hdr 는 "핸들" 이라 핸들 값만 복사 → 두 packet 이 같은 header 를 공유!
        //
        //       p2 ──> [packet id=2 addr=20] ──┐
        //                                      ├──> [header]
        //       p4 ──> [packet id=2 addr=30] ──┘
        //----------------------------------------------------------------------
        $display("--- (4) shallow copy ---");
        p4         = new p2;
        p4.addr    = 8'h30;                         // 값 필드 : 따로 → p2 영향 없음
        p4.hdr.tag = 8'hAA;                         // 핸들 필드 : 공유 → p2.hdr.tag 도 AA
        $display("  p2 : %s", p2.to_str());         // p2 : id=2 addr=20 data=cafe0001 hdr(ch=0 tag=aa)
        $display("  p4 : %s", p4.to_str());         // p4 : id=2 addr=30 data=cafe0001 hdr(ch=0 tag=aa)
        check(p4 != p2,             "shallow copy is a new object");
        check(p2.addr == 8'h20,     "value field independent");
        check(p4.hdr == p2.hdr,     "shallow copy shares nested object");
        check(packet::count == 3,   "shallow copy does not call new()");

        //----------------------------------------------------------------------
        // (5) 깊은 복사 : p4 = p2.copy();
        //     - 포함 객체까지 새로 만들므로 서로 영향이 없다.
        //     - 앞 (4) 에서 만든 객체는 이제 아무도 안 가리킨다 → 자동 회수 대상.
        //----------------------------------------------------------------------
        $display("--- (5) deep copy ---");
        p4         = p2.copy();
        p4.hdr.tag = 8'h55;
        $display("  p2 : %s", p2.to_str());         // p2 : id=2 addr=20 data=cafe0001 hdr(ch=0 tag=aa)
        $display("  p4 : %s", p4.to_str());         // p4 : id=4 addr=20 data=cafe0001 hdr(ch=0 tag=55)
        check(p4.hdr != p2.hdr,     "deep copy has own nested object");
        check(p2.hdr.tag == 8'hAA,  "original not affected");
        check(packet::count == 4,   "deep copy calls new()");

        //----------------------------------------------------------------------
        // (6) static 멤버 / static 메서드
        //----------------------------------------------------------------------
        $display("--- (6) static ---");
        $display("  packet::get_count() = %0d", packet::get_count());   // packet::get_count() = 4
        $display("  p1.count            = %0d", p1.count);              // p1.count            = 4
        check(p1.count == p3.count, "static shared by all objects");

        //----------------------------------------------------------------------
        // (7) local / protected
        //     밖에서는 set_secret / get_secret 같은 공개 메서드로만 접근한다.
        //----------------------------------------------------------------------
        $display("--- (7) local ---");
        // p1.secret   = 7;    // 나쁜 예 : local 멤버 → 컴파일 에러
        // p1.prot_val = 7;    // 나쁜 예 : protected 멤버 → 컴파일 에러 (자식 클래스 안에서는 가능)
        p1.set_secret(7);
        $display("  p1.get_secret() = %0d", p1.get_secret());           // p1.get_secret() = 7
        p2.set_secret(9);
        p3 = p2.copy();                              // copy 가 secret 도 복사 (id=5)
        $display("  p3 : %s secret=%0d", p3.to_str(), p3.get_secret());
                                // p3 : id=5 addr=20 data=cafe0001 hdr(ch=0 tag=aa) secret=9
        check(p1.get_secret() == 7, "local via public method");
        check(p3.get_secret() == 9, "copy() copies local member");

        //----------------------------------------------------------------------
        // (8) 가비지 컬렉션 (GC)
        //     - SV 에는 delete / free / 소멸자가 없다.
        //     - 객체를 가리키는 핸들이 하나도 없으면 시뮬레이터가 알아서 회수한다.
        //     - p1 = null; → id=1 객체는 아무도 안 가리킴 → 회수 대상.
        //     - static count 는 줄지 않는다 (소멸 시점에 호출되는 코드가 없으므로).
        //       "지금 살아 있는 객체 수" 가 필요하면 직접 관리해야 한다.
        //     - 큐에 넣어 둔 핸들도 참조다. 수만 개 트랜잭션을 큐에 쌓아 두기만 하면
        //       메모리가 계속 는다 → 비교가 끝난 항목은 pop 해서 버린다.
        //----------------------------------------------------------------------
        $display("--- (8) garbage collection ---");
        p1 = null;
        $display("  p1 == null : %0d, packet::count = %0d", p1 == null, packet::count);
                                                     // p1 == null : 1, packet::count = 5
        check(packet::count == 5, "count not decremented");

        //----------------------------------------------------------------------
        // (9) 파라미터 클래스 stack
        //----------------------------------------------------------------------
        $display("--- (9) parameterized class ---");
        s_int_a = new();
        s_int_b = new();
        s_str   = new();
        for (int i = 1; i <= 5; i++) begin
            ok = s_int_a.push(i);
            $display("  int push(%0d) -> %0d size=%0d", i, ok, s_int_a.size());
        end
        //   int push(1) -> 1 size=1
        //   int push(2) -> 1 size=2
        //   int push(3) -> 1 size=3
        //   int push(4) -> 1 size=4
        //   int push(5) -> 0 size=4      ← DEPTH=4 를 넘어서 거절
        check(ok == 1'b0, "push to full stack rejected");
        ok = s_int_a.pop(iv);
        $display("  int pop -> %0d (ok=%0d)", iv, ok);         // int pop -> 4 (ok=1)
        check(iv == 4, "LIFO pop");

        ok = s_str.push("A");
        ok = s_str.push("B");
        ok = s_str.push("C");                                   // DEPTH=2 → 거절
        check(ok == 1'b0, "string stack depth 2");
        ok = s_str.pop(str_v);
        $display("  str pop -> %s", str_v);                     // str pop -> B
        check(str_v == "B", "string stack pop");

        // 특수화마다 static 이 따로 : int 쪽 2개, string 쪽 1개
        $display("  int_stack_t::inst_cnt = %0d, str_stack_t::inst_cnt = %0d",
                 int_stack_t::inst_cnt, str_stack_t::inst_cnt);
                                                // int_stack_t::inst_cnt = 2, str_stack_t::inst_cnt = 1
        check(int_stack_t::inst_cnt == 2, "static per specialization (int)");
        check(str_stack_t::inst_cnt == 1, "static per specialization (string)");

        //----------------------------------------------------------------------
        // (10) typedef class 로 만든 상호 참조
        //      rq.rsp.req 는 다시 rq 자신. 서로 가리키는 고리가 있어도,
        //      바깥에서 둘 다 놓으면(rq = null; rs = null;) 툴이 회수한다
        //      (회수 방식은 표준이 정하지 않음 — 툴 구현).
        //----------------------------------------------------------------------
        $display("--- (10) forward typedef ---");
        rq = new(5);
        rs = new(rq);
        $display("  rq.rsp.status = %0d, rs.req.tag = %0d", rq.rsp.status, rs.req.tag);
                                                // rq.rsp.status = 10, rs.req.tag = 5
        check(rq.rsp == rs,     "req -> rsp link");
        check(rq.rsp.req == rq, "round trip link");

        //----------------------------------------------------------------------
        // 결과
        //----------------------------------------------------------------------
        if (err_cnt == 0) $display("[ex4_1] PASS  checks=%0d", chk_cnt);       // [ex4_1] PASS  checks=26
        else              $display("[ex4_1] FAIL  errors=%0d checks=%0d", err_cnt, chk_cnt);
        $finish;
    end

endmodule
