//==============================================================================
// 파일 : 6_3_seq_item_sequence.sv
// 주제 : [Lv.6 / 6-3] transaction(sequence item)과 sequence
// 실행 : xrun -uvm 6_3_seq_item_sequence.sv -top tb_top +UVM_TESTNAME=seq_demo_test
//        (xsim) xvlog -sv -L uvm 6_3_seq_item_sequence.sv
//               xelab tb_top -L uvm -s tb_top
//               xsim tb_top -R --testplusarg UVM_TESTNAME=seq_demo_test
//------------------------------------------------------------------------------
// 핵심 요약
//   - sequence item(transaction) = "버스 동작 한 번" 을 담은 데이터 객체. 시간 개념이 없다.
//   - rand 필드 + constraint 로 "합법적인 랜덤" 범위를 정하고,
//     do_copy / do_compare / convert2string 은 직접 구현한다 (field 매크로보다 빠르고 명확).
//   - sequence = item 을 "만들어 보내는 순서" (body task). 시간은 driver 가 소비한다.
//   - 보내는 4 단계 : create → start_item → randomize → finish_item
//       (start_item 뒤에 randomize = late randomization : grant 받은 시점의 상태 반영 가능)
//   - `uvm_do 계열 매크로는 짧지만 숨은 동작이 많다 → 이 폴더는 명시적 4 단계를 추천.
//   - 응답 : (a) driver 가 req 를 직접 고침(in-place)  (b) 별도 rsp 객체 → get_response
//   - sequence 안에서 sequence 를 실행(nested) : child.start(m_sequencer, this)
//   - 이 파일은 DUT 없이 "출력만 찍는 dummy driver" 로 돈다. agent 로 묶는 건 6-4.
//==============================================================================
`timescale 1ns/1ps


//------------------------------------------------------------------------------
// 1. 큰 그림 : item 이 흘러가는 길
//
//    test ──seq.start(sqr)──▶ sequence ──item──▶ sequencer ──item──▶ driver ──핀──▶ (DUT)
//
//    sequence 와 driver 의 handshake (사이클이 아니라 "호출 순서" 표)
//
//      | 순서 | sequence                 | sequencer            | driver                         |
//      |------|--------------------------|----------------------|--------------------------------|
//      | 1    | start_item(tx) 호출,블록 | 중재(arbitration)    | get_next_item(req) 에서 대기   |
//      | 2    | grant → 리턴             |                      |                                |
//      | 3    | tx.randomize()           |                      |                                |
//      | 4    | finish_item(tx) 호출,블록| tx 를 driver 로 전달 | get_next_item 리턴 (req == tx) |
//      | 5    |   (블록 중)              |                      | 핀 구동, 시간 소비             |
//      | 6    | finish_item 리턴         |                      | item_done()                    |
//
//    - req 와 tx 는 "같은 객체" (handle 전달). 그래서 driver 가 req.rdata 를 채우면
//      finish_item 리턴 후 sequence 가 tx.rdata 로 바로 읽을 수 있다 (in-place 응답).
//    - 시간(#, @)은 driver 에만 있다. sequence 는 "무엇을", driver 는 "어떻게/언제".
//      → 같은 sequence 를 다른 버스(다른 driver)에 재사용할 수 있는 이유.
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 2. package : item, sequence, dummy driver, test
//    - uvm_pkg import 와 매크로 include 는 package 안에서 한다.
//      ($unit 전역에 import 하면 파일 여러 개를 컴파일할 때 이름 충돌이 생기기 쉽다)
//------------------------------------------------------------------------------
package ex6_3_pkg;
    import uvm_pkg::*;
    `include "uvm_macros.svh"

    typedef enum bit {
        OP_READ  = 1'b0,
        OP_WRITE = 1'b1
    } op_e;

    //--------------------------------------------------------------------------
    // 2-1. sequence item : 간단한 메모리 버스 한 번 (read 또는 write)
    //
    //   필드 분류 (중요)
    //     | 종류       | 예              | rand | compare 대상 | 누가 채우나         |
    //     |------------|-----------------|------|--------------|---------------------|
    //     | 요청       | op, addr, data  | O    | O            | sequence (randomize)|
    //     | 제어 노브  | delay, need_rsp | O/X  | X            | sequence            |
    //     | 응답       | rdata           | X    | O            | driver / monitor    |
    //   delay 는 "자극을 어떻게 줄지" 정하는 값이라 monitor 가 관찰할 수 없다
    //   → compare 에 넣으면 monitor 가 만든 item 과 비교할 때 항상 틀린다.
    //
    //   constraint
    //     c_align : 4 바이트 정렬 (하드 제약 — 절대 깨지면 안 되는 프로토콜 규칙)
    //     c_range : 기본 주소 범위 0x00~0x3F (soft — inline with 로 덮어쓸 수 있음)
    //     c_delay : 0 이 60%, 1~3 이 합쳐서 40%
    //
    //   나쁜 예 : constraint c_range { addr < 8'h40; }   (soft 없이)
    //     → 테스트에서 randomize() with { addr == 8'h80; } 하면 충돌 → randomize 실패.
    //       "기본값" 성격의 제약은 soft 로, "규칙" 은 하드로 둔다.
    //--------------------------------------------------------------------------
    class bus_txn extends uvm_sequence_item;
        // 요청 필드
        rand op_e          op;
        rand bit [7:0]     addr;
        rand bit [31:0]    data;        // write 데이터
        // 제어 노브
        rand int unsigned  delay;       // driver 가 처리 전에 쉬는 시간 (x 10ns)
        bit                need_rsp;    // 1 이면 driver 가 별도 rsp 객체로 응답 (rand 아님)
        // 응답 필드 (driver 가 채움)
        bit [31:0]         rdata;

        constraint c_align { addr[1:0] == 2'b00; }
        constraint c_range { soft addr < 8'h40; }
        constraint c_delay { delay dist { 0 := 6, [1:3] :/ 4 }; }
        constraint c_op    { op dist { OP_WRITE := 1, OP_READ := 1 }; }

        `uvm_object_utils(bus_txn)

        function new(string name = "bus_txn");
            super.new(name);
        endfunction

        //----------------------------------------------------------------------
        // do_copy : copy()/clone() 가 내부에서 부른다. 모든 필드를 복사.
        //   - 인자는 uvm_object 라서 $cast 로 내 타입으로 바꿔야 필드에 접근 가능.
        //   - super.do_copy 를 꼭 부른다 (상속 계층 위쪽 필드도 복사되도록).
        //----------------------------------------------------------------------
        virtual function void do_copy(uvm_object rhs);
            bus_txn rhs_;
            if (!$cast(rhs_, rhs)) begin
                `uvm_fatal("DO_COPY", "rhs 가 bus_txn 이 아님")
            end
            super.do_copy(rhs);
            op       = rhs_.op;
            addr     = rhs_.addr;
            data     = rhs_.data;
            delay    = rhs_.delay;
            need_rsp = rhs_.need_rsp;
            rdata    = rhs_.rdata;
        endfunction

        //----------------------------------------------------------------------
        // do_compare : compare() 가 부른다. "관찰 가능한" 필드만 비교 (delay/need_rsp 제외).
        //   write 면 data, read 면 rdata 가 의미 있는 값이지만 단순하게 둘 다 비교한다.
        //----------------------------------------------------------------------
        virtual function bit do_compare(uvm_object rhs, uvm_comparer comparer);
            bus_txn rhs_;
            if (!$cast(rhs_, rhs)) return 1'b0;
            return super.do_compare(rhs, comparer) &&
                   (op    == rhs_.op   ) &&
                   (addr  == rhs_.addr ) &&
                   (data  == rhs_.data ) &&
                   (rdata == rhs_.rdata);
        endfunction

        //----------------------------------------------------------------------
        // convert2string : `uvm_info 로 한 줄 찍을 때 쓴다 (print() 보다 짧고 grep 하기 좋음)
        //----------------------------------------------------------------------
        virtual function string convert2string();
            return $sformatf("%s addr=%02h data=%08h rdata=%08h delay=%0d",
                             op.name(), addr, data, rdata, delay);
        endfunction
    endclass

    //  (참고) field 매크로 방식
    //    `uvm_object_utils_begin(bus_txn)
    //        `uvm_field_enum(op_e, op, UVM_ALL_ON)
    //        `uvm_field_int (addr,     UVM_ALL_ON)
    //        ...
    //    `uvm_object_utils_end
    //    → copy/compare/print 를 자동 생성. 코드는 짧지만
    //      | 항목        | field 매크로                 | do_* 직접 구현            |
    //      |-------------|------------------------------|---------------------------|
    //      | 코드 양     | 적음                         | 많음                      |
    //      | 속도        | 느림 (문자열/플래그 처리)    | 빠름                      |
    //      | 디버깅      | 매크로 안이라 추적 어려움    | 그냥 SV 코드              |
    //      | 비교 제외   | UVM_NOCOMPARE 플래그         | 안 쓰면 끝                |
    //    추천 : do_* 직접 구현. (팀 규칙이 매크로면 따르되, 혼용은 하지 않는다)

    typedef uvm_sequencer #(bus_txn) bus_sequencer;


    //--------------------------------------------------------------------------
    // 3. 기본 sequence : 명시적 4 단계를 helper task 로 감싼다
    //
    //   uvm_sequence #(REQ, RSP=REQ)
    //     - 멤버 req (REQ), rsp (RSP), m_sequencer (실행 중인 sequencer) 가 이미 있다.
    //     - body() 가 본체. start(sqr) 를 부르면 pre_body → body → post_body 순서로 실행.
    //
    //   inline 제약의 이름 찾기 규칙 (함정)
    //     tx.randomize() with { addr == a; }
    //       → with 안의 이름은 "tx 의 멤버" 를 먼저 찾고, 없으면 바깥(이 task) 을 찾는다.
    //     나쁜 예 : task send(bit [7:0] addr); ... with { addr == addr; }
    //       → 둘 다 tx.addr 로 해석 → 항상 참 → 주소가 무시되고 랜덤이 된다 (에러도 안 남).
    //       → 인자 이름을 다르게 짓는다 (a, d ...). local::addr 문법도 있지만 툴 지원 편차가 있다.
    //
    //   chk_cnt : 모든 sequence 가 공유하는 static 카운터 (test 가 마지막에 읽는다)
    //--------------------------------------------------------------------------
    class bus_base_seq extends uvm_sequence #(bus_txn);
        `uvm_object_utils(bus_base_seq)

        static int unsigned chk_cnt = 0;

        function new(string name = "bus_base_seq");
            super.new(name);
        endfunction

        // write 1 개 : create → start_item → randomize → finish_item
        task send_write(input bit [7:0] a, input bit [31:0] d);
            bus_txn tx;
            tx = bus_txn::type_id::create("tx");
            start_item(tx);
            if (!tx.randomize() with { op == OP_WRITE; addr == a; data == d; }) begin
                `uvm_fatal("RAND", "send_write randomize 실패")
            end
            finish_item(tx);
        endtask

        // read 1 개 : finish_item 리턴 후 tx.rdata 에 driver 가 채운 값이 있다 (in-place)
        task send_read(input bit [7:0] a, output bit [31:0] rd);
            bus_txn tx;
            tx = bus_txn::type_id::create("tx");
            start_item(tx);
            if (!tx.randomize() with { op == OP_READ; addr == a; }) begin
                `uvm_fatal("RAND", "send_read randomize 실패")
            end
            finish_item(tx);
            rd = tx.rdata;
        endtask

        function void check_eq(input string tag, input bit [31:0] got, input bit [31:0] exp);
            chk_cnt++;
            if (got !== exp) begin
                `uvm_error("SEQ_CHK", $sformatf("%s got=%08h exp=%08h", tag, got, exp))
            end else begin
                `uvm_info("SEQ_CHK", $sformatf("%s OK (%08h)", tag, got), UVM_HIGH)
            end
        endfunction
    endclass


    //--------------------------------------------------------------------------
    // 3-1. wr_rd_seq : 고정 값 write 4 개 → read back 4 개 + 안 쓴 주소 read 1 개
    //   driver 의 가짜 메모리는 안 쓴 주소를 읽으면 32'hDEAD_0000 | addr 를 돌려준다.
    //   기대 driver 로그 (delay 는 seed 의존, 값은 고정)
    //     OP_WRITE addr=00 data=cafe0000 ... / 04 cafe0004 / 08 cafe0008 / 0c cafe000c
    //     OP_READ  addr=00 ... rdata=cafe0000 ... (04, 08, 0c 도 같은 패턴)
    //     OP_READ  addr=30 ... rdata=dead0030
    //--------------------------------------------------------------------------
    class wr_rd_seq extends bus_base_seq;
        `uvm_object_utils(wr_rd_seq)

        function new(string name = "wr_rd_seq");
            super.new(name);
        endfunction

        virtual task body();
            bit [31:0] rd;
            bit [7:0]  a;
            for (int i = 0; i < 4; i++) begin
                a = 8'(4 * i);
                send_write(a, 32'hCAFE_0000 | 32'(a));
            end
            for (int i = 0; i < 4; i++) begin
                a = 8'(4 * i);
                send_read(a, rd);
                check_eq($sformatf("wr_rd addr=%02h", a), rd, 32'hCAFE_0000 | 32'(a));
            end
            send_read(8'h30, rd);
            check_eq("wr_rd 빈 주소", rd, 32'hDEAD_0030);
        endtask
    endclass


    //--------------------------------------------------------------------------
    // 3-2. macro_seq : `uvm_do 계열 매크로 방식 (비교용)
    //
    //   `uvm_do_with(req, { 제약 })  ≈  create + start_item + randomize with + finish_item
    //
    //   | 항목            | `uvm_do 매크로                     | 명시적 4 단계                 |
    //   |-----------------|------------------------------------|-------------------------------|
    //   | 코드 길이       | 1 줄                               | 4~6 줄                        |
    //   | randomize 실패  | 경고만 찍고 그냥 보냄 (조용히 진행)| 직접 fatal/error 처리         |
    //   | 중간에 값 수정  | 불가 (매크로 안에서 끝남)          | randomize 후 필드 수정 가능   |
    //   | 디버깅          | 매크로 전개를 봐야 함              | 보이는 그대로                 |
    //   | UVM 버전 차이   | 1.2 ↔ 1800.2 에서 인자 형식 바뀜   | 없음                          |
    //   추천 : 명시적 4 단계. 매크로는 남의 코드를 읽을 때 의미만 알면 된다.
    //
    //   매크로 함정 : 매크로는 "req 에 새 객체를 create 해서 넣는다".
    //     나쁜 예 : req = bus_txn::type_id::create("req"); req.need_rsp = 1;  `uvm_do(req)
    //     → 미리 만든 객체와 설정은 버려지고 새 객체가 나간다 (need_rsp=0).
    //       명시적 방식은 내가 만든 객체가 그대로 나가므로 이런 일이 없다.
    //   (참고) 제약 안의 쉼표 : SV-2009 부터 {} [] () 안의 쉼표는 매크로 인자 구분자가 아니다.
    //     `uvm_do_with(req, { addr inside {8'h10, 8'h14}; }) 는 표준상 문제없다.
    //--------------------------------------------------------------------------
    class macro_seq extends bus_base_seq;
        `uvm_object_utils(macro_seq)

        function new(string name = "macro_seq");
            super.new(name);
        endfunction

        virtual task body();
            // soft 제약(addr < 0x40)을 inline 으로 덮어씀 → 0x80 허용
            `uvm_do_with(req, { op == OP_WRITE; addr == 8'h80; data == 32'h0000_00AA; })
            `uvm_do_with(req, { op == OP_READ;  addr == 8'h80; })
            // 매크로가 req 에 새 객체를 만들어 넣었으므로 req.rdata 가 방금 read 결과
            check_eq("macro read 80", req.rdata, 32'h0000_00AA);
            // 완전 랜덤 2 개 (addr 0x00~0x3C, op/data/delay seed 의존)
            repeat (2) begin
                `uvm_do(req)
            end
        endtask
    endclass


    //--------------------------------------------------------------------------
    // 3-3. rsp_seq : 별도 응답 객체 + get_response
    //
    //   driver 쪽 :  rsp = req.clone();  rsp.set_id_info(req);  item_done(rsp);
    //   sequence 쪽 : finish_item(tx);  get_response(rsp);
    //
    //   - set_id_info : req 의 sequence_id / transaction_id 를 rsp 에 복사.
    //     sequencer 는 이 id 로 "어느 sequence 의 응답 큐" 에 넣을지 정한다. 빠뜨리면 응답 분실.
    //   - 응답 큐 기본 깊이 8. get_response 를 안 부르고 응답만 쌓이면 overflow 에러.
    //     → driver 가 응답을 보낼지 말지(need_rsp) 와 sequence 가 받을지를 반드시 맞춘다.
    //   - 언제 쓰나 : 파이프라인 버스처럼 요청과 응답 순서/시점이 다를 때 (AXI 의 out-of-order 등).
    //     단순 버스는 in-place 가 더 간단하다.
    //   기대 : rdata=12345678, transaction_id 일치, rsp 와 tx 는 다른 객체
    //--------------------------------------------------------------------------
    class rsp_seq extends bus_base_seq;
        `uvm_object_utils(rsp_seq)

        function new(string name = "rsp_seq");
            super.new(name);
        endfunction

        virtual task body();
            bus_txn tx;
            send_write(8'h84, 32'h1234_5678);

            tx = bus_txn::type_id::create("tx");
            start_item(tx);
            if (!tx.randomize() with { op == OP_READ; addr == 8'h84; }) begin
                `uvm_fatal("RAND", "rsp_seq randomize 실패")
            end
            tx.need_rsp = 1'b1;             // rand 아닌 필드는 randomize 뒤에 직접 설정
            finish_item(tx);
            get_response(rsp);              // rsp : uvm_sequence 가 가진 RSP 타입 멤버

            `uvm_info("RSP", $sformatf("응답 : %s (tid=%0d)", rsp.convert2string(),
                                       rsp.get_transaction_id()), UVM_MEDIUM)
            check_eq("rsp rdata",    rsp.rdata, 32'h1234_5678);
            check_eq("rsp tid 일치", rsp.get_transaction_id(), tx.get_transaction_id());
            check_eq("rsp 별도 객체", (rsp != tx), 1);
        endtask
    endclass


    //--------------------------------------------------------------------------
    // 3-4. burst_seq : sequence 자신도 rand 필드를 가질 수 있다 (상위에서 randomize)
    //   base_addr 부터 n 개 write → 같은 주소 n 개 read 하며 검사.
    //   data = 32'hB0B0_0000 | addr
    //--------------------------------------------------------------------------
    class burst_seq extends bus_base_seq;
        `uvm_object_utils(burst_seq)

        rand bit [7:0]     base_addr;
        rand int unsigned  n;

        constraint c_n    { n inside {[1:4]}; }
        constraint c_base { base_addr[1:0] == 2'b00; soft base_addr < 8'h40; }

        function new(string name = "burst_seq");
            super.new(name);
        endfunction

        virtual task body();
            bit [31:0] rd;
            bit [7:0]  a;
            for (int i = 0; i < n; i++) begin
                a = base_addr + 8'(4 * i);
                send_write(a, 32'hB0B0_0000 | 32'(a));
            end
            for (int i = 0; i < n; i++) begin
                a = base_addr + 8'(4 * i);
                send_read(a, rd);
                check_eq($sformatf("%s addr=%02h", get_name(), a), rd, 32'hB0B0_0000 | 32'(a));
            end
        endtask
    endclass


    //--------------------------------------------------------------------------
    // 3-5. nested_top_seq : sequence 안에서 sequence 실행
    //
    //   child.start(m_sequencer, this)
    //     - 첫 인자 : 같은 sequencer 에서 실행 (m_sequencer = 지금 내가 도는 sequencer)
    //     - 둘째 인자 this : parent. 로그 경로/우선순위/lock 계층이 이어진다.
    //   `uvm_do(child) 로도 되지만 그 경우 child 의 pre_body/post_body 는 호출되지 않는다
    //   (매크로가 call_pre_post=0 으로 start 함) — 또 하나의 "숨은 동작".
    //
    //   fork 로 두 child 를 동시에 돌리면 sequencer 가 중재(기본 SEQ_ARB_FIFO)해서
    //   두 sequence 의 item 이 섞여서 driver 로 간다. 주소 영역이 겹치지 않으니 검사는 그대로 통과.
    //
    //   실행 순서와 driver 로그
    //     b0 : A0, A4 write → read          (4 item, 순차)
    //     b1 : C0, C4, C8 write → read      (6 item, 순차)
    //     bA(D0, D4) ∥ bB(E0, E4)           (8 item, 대략 교대로 섞임)
    //--------------------------------------------------------------------------
    class nested_top_seq extends bus_base_seq;
        `uvm_object_utils(nested_top_seq)

        function new(string name = "nested_top_seq");
            super.new(name);
        endfunction

        virtual task body();
            burst_seq b0, b1, ba, bb;

            b0 = burst_seq::type_id::create("b0");
            if (!b0.randomize() with { base_addr == 8'hA0; n == 2; }) begin
                `uvm_fatal("RAND", "b0 randomize 실패")
            end
            b0.start(m_sequencer, this);

            b1 = burst_seq::type_id::create("b1");
            if (!b1.randomize() with { base_addr == 8'hC0; n == 3; }) begin
                `uvm_fatal("RAND", "b1 randomize 실패")
            end
            b1.start(m_sequencer, this);

            ba = burst_seq::type_id::create("bA");
            bb = burst_seq::type_id::create("bB");
            if (!ba.randomize() with { base_addr == 8'hD0; n == 2; }) begin
                `uvm_fatal("RAND", "bA randomize 실패")
            end
            if (!bb.randomize() with { base_addr == 8'hE0; n == 2; }) begin
                `uvm_fatal("RAND", "bB randomize 실패")
            end
            fork
                ba.start(m_sequencer, this);
                bb.start(m_sequencer, this);
            join
        endtask
    endclass


    //--------------------------------------------------------------------------
    // 3-6. rand_lib_seq : "간이 sequence library" — randcase 로 sequence 를 골라 실행
    //
    //   UVM 에는 uvm_sequence_library 클래스가 있다 (sequence 들을 등록해 두고
    //   RANDOM / RANDC / USER 모드로 골라 실행). 하지만 등록 매크로, 설정 방식이 번거롭고
    //   실무에서는 이렇게 randcase 나 가상(virtual) sequence 로 직접 고르는 경우가 많다.
    //   어떤 sequence 가 몇 번 뽑히는지는 seed 의존. 검사(burst read back)는 항상 통과해야 한다.
    //--------------------------------------------------------------------------
    class rand_lib_seq extends bus_base_seq;
        `uvm_object_utils(rand_lib_seq)

        rand int unsigned num;
        constraint c_num { num inside {[3:5]}; }

        function new(string name = "rand_lib_seq");
            super.new(name);
        endfunction

        virtual task body();
            burst_seq b;
            rsp_seq   r;
            bus_txn   tx;
            for (int k = 0; k < num; k++) begin
                randcase
                    2 : begin                       // 랜덤 burst (0x00~0x3F 영역)
                        b = burst_seq::type_id::create($sformatf("lib_burst%0d", k));
                        if (!b.randomize()) begin
                            `uvm_fatal("RAND", "lib burst randomize 실패")
                        end
                        b.start(m_sequencer, this);
                    end
                    1 : begin                       // 랜덤 item 1 개 (명시적 방식)
                        tx = bus_txn::type_id::create("tx");
                        start_item(tx);
                        if (!tx.randomize()) begin
                            `uvm_fatal("RAND", "lib item randomize 실패")
                        end
                        finish_item(tx);
                    end
                    1 : begin                       // 응답 sequence 재사용
                        r = rsp_seq::type_id::create($sformatf("lib_rsp%0d", k));
                        r.start(m_sequencer, this);
                    end
                endcase
            end
        endtask
    endclass


    //--------------------------------------------------------------------------
    // 4. dummy driver : DUT 없이 item 을 소비하고 가짜 메모리로 응답만 만든다
    //   - write : mem[addr] = data
    //   - read  : req.rdata = mem[addr] (없으면 32'hDEAD_0000 | addr)  ← in-place 응답
    //   - need_rsp=1 이면 clone 으로 별도 rsp 를 만들어 item_done(rsp) 로 돌려준다
    //   - 버스 동작 시간 흉내 : 10 * (delay + 1) ns
    //   get_next_item / item_done 짝은 반드시 맞춘다. item_done 을 빼먹으면 sequence 의
    //   finish_item 이 영원히 리턴하지 않아 시뮬이 멈춘다 (→ TIMEOUT).
    //--------------------------------------------------------------------------
    class bus_dummy_driver extends uvm_driver #(bus_txn);
        `uvm_component_utils(bus_dummy_driver)

        bit [31:0]   mem [bit [7:0]];       // associative array = 희소 메모리
        int unsigned item_cnt = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual task run_phase(uvm_phase phase);
            bus_txn rsp_tx;
            forever begin
                seq_item_port.get_next_item(req);
                #(10 * (req.delay + 1));
                if (req.op == OP_WRITE) begin
                    mem[req.addr] = req.data;
                end else begin
                    req.rdata = mem.exists(req.addr) ? mem[req.addr] : (32'hDEAD_0000 | 32'(req.addr));
                end
                item_cnt++;
                `uvm_info("DRV", $sformatf("#%0d %s", item_cnt, req.convert2string()), UVM_MEDIUM)

                if (req.need_rsp) begin
                    if (!$cast(rsp_tx, req.clone())) begin
                        `uvm_fatal("DRV", "clone 실패")
                    end
                    rsp_tx.set_id_info(req);
                    seq_item_port.item_done(rsp_tx);
                end else begin
                    seq_item_port.item_done();
                end
            end
        endtask
    endclass


    //--------------------------------------------------------------------------
    // 5. test : sequencer + driver 를 직접 들고 sequence 들을 차례로 실행
    //   (6-4 부터는 sequencer/driver/monitor 를 agent 로 묶고 env 아래에 둔다)
    //
    //   objection : run_phase 는 "누군가 raise 해 둔 objection 이 남아 있는 동안" 계속된다.
    //     test 에서 raise → sequence 실행 → drop 이 표준.
    //   나쁜 예 : sequence 안에서 starting_phase.raise_objection(...)
    //     → UVM 1.2 에서 starting_phase 는 deprecated, IEEE 1800.2 에서는 제거되었다.
    //       (대체 API 는 get_starting_phase / set_automatic_phase_objection 이지만,
    //        objection 은 test 한 곳에서 관리하는 쪽이 읽기 쉽고 버전 차이도 없다.)
    //--------------------------------------------------------------------------
    class seq_demo_test extends uvm_test;
        `uvm_component_utils(seq_demo_test)

        bus_sequencer     sqr;
        bus_dummy_driver  drv;
        int unsigned      chk_cnt = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            sqr = bus_sequencer::type_id::create("sqr", this);
            drv = bus_dummy_driver::type_id::create("drv", this);
        endfunction

        virtual function void connect_phase(uvm_phase phase);
            drv.seq_item_port.connect(sqr.seq_item_export);
        endfunction

        function void check_item(input string tag, input bit ok);
            chk_cnt++;
            if (!ok) begin
                `uvm_error("ITEM_CHK", tag)
            end
        endfunction

        //----------------------------------------------------------------------
        // 5-1. item 자체 다루기 : randomize / clone / compare / copy / 제약 제어
        //----------------------------------------------------------------------
        task item_demo();
            bus_txn t1, t2, t3;
            bit     ok;

            t1 = bus_txn::type_id::create("t1");
            ok = t1.randomize();
            `uvm_info("ITEM", $sformatf("t1 랜덤 : %s", t1.convert2string()), UVM_MEDIUM)  // 값은 seed 의존
            check_item("t1 randomize", ok);
            check_item("t1 제약 (정렬, <0x40, delay<=3)",
                  (t1.addr[1:0] == 2'b00) && (t1.addr < 8'h40) && (t1.delay <= 3));

            // clone = create + copy. 새 객체 → handle 비교는 다르고 내용 비교는 같다
            if (!$cast(t2, t1.clone())) begin
                `uvm_fatal("ITEM", "clone 실패")
            end
            check_item("clone 내용 같음", t1.compare(t2) == 1'b1);                // compare=1
            t2.data = ~t2.data;
            check_item("data 바꾸면 다름", t1.compare(t2) == 1'b0);               // compare=0

            // copy : 이미 있는 객체에 덮어쓰기. delay 가 달라도 compare 는 같다 (비교 제외 필드)
            t3 = bus_txn::type_id::create("t3");
            t3.copy(t1);
            t3.delay = t1.delay + 1;
            check_item("copy 후 같음 (delay 무시)", t1.compare(t3) == 1'b1);      // compare=1

            // inline 제약 : soft(addr<0x40) 를 이김
            ok = t3.randomize() with { op == OP_WRITE; addr == 8'h80; };
            check_item("soft 덮어쓰기", ok && (t3.addr == 8'h80) && (t3.op == OP_WRITE));

            // 하드 제약과 충돌 → randomize 실패(0), 필드는 이전 값 유지.
            // 시뮬레이터가 solver 경고를 한 번 찍는다 (의도된 경고).
            ok = t3.randomize() with { addr == 8'h03; };
            check_item("하드 충돌 → 실패, 값 유지", (ok == 1'b0) && (t3.addr == 8'h80));

            // constraint_mode(0) : 제약 하나를 끈다 (에러 주입 테스트 등에서 사용)
            t3.c_align.constraint_mode(0);
            ok = t3.randomize() with { addr == 8'h03; };
            check_item("c_align 끄면 성공", ok && (t3.addr == 8'h03));
            t3.c_align.constraint_mode(1);

            // rand_mode(0) : 필드 하나를 랜덤 대상에서 뺀다 (값 고정)
            t3.data.rand_mode(0);
            t3.data = 32'h5555_5555;
            ok = t3.randomize();
            check_item("rand_mode(0) 값 고정", ok && (t3.data == 32'h5555_5555));
            t3.data.rand_mode(1);
            // 여기까지 test 체크 9 개
        endtask

        virtual task run_phase(uvm_phase phase);
            wr_rd_seq       s_wr_rd;
            macro_seq       s_macro;
            rsp_seq         s_rsp;
            nested_top_seq  s_nest;
            rand_lib_seq    s_lib;

            phase.raise_objection(this, "seq_demo_test 시작");

            item_demo();

            s_wr_rd = wr_rd_seq::type_id::create("s_wr_rd");
            s_wr_rd.start(sqr);                         // driver item #1~#9

            s_macro = macro_seq::type_id::create("s_macro");
            s_macro.start(sqr);                         // #10~#13

            s_rsp = rsp_seq::type_id::create("s_rsp");
            s_rsp.start(sqr);                           // #14~#15

            s_nest = nested_top_seq::type_id::create("s_nest");
            s_nest.start(sqr);                          // #16~#33

            s_lib = rand_lib_seq::type_id::create("s_lib");
            if (!s_lib.randomize()) begin
                `uvm_fatal("RAND", "s_lib randomize 실패")
            end
            s_lib.start(sqr);                           // #34~ (개수는 seed 의존)

            phase.drop_objection(this, "seq_demo_test 끝");
        endtask

        //----------------------------------------------------------------------
        // 5-2. 결과 : UVM_ERROR/FATAL 개수로 PASS/FAIL 판정
        //   checks = test 9 + sequence (wr_rd 5 + macro 1 + rsp 3 + nested 9 = 18) + lib(seed 의존)
        //   → lib 를 빼면 27, lib 포함 총합은 seed 에 따라 달라진다.
        //----------------------------------------------------------------------
        virtual function void report_phase(uvm_phase phase);
            uvm_report_server svr;
            int               n_err;
            svr   = uvm_report_server::get_server();
            n_err = svr.get_severity_count(UVM_ERROR) + svr.get_severity_count(UVM_FATAL);
            $display("[ex6_3] driver items=%0d  checks=%0d (test %0d + seq %0d)",
                     drv.item_cnt, chk_cnt + bus_base_seq::chk_cnt, chk_cnt, bus_base_seq::chk_cnt);
            if (n_err == 0) $display("[ex6_3] PASS");
            else            $display("[ex6_3] FAIL  errors=%0d", n_err);
        endfunction
    endclass

endpackage


//------------------------------------------------------------------------------
// 6. tb_top : DUT 가 없으므로 클럭도 없다. run_test 만 부른다.
//   - run_test("seq_demo_test") : +UVM_TESTNAME 이 없으면 이 이름의 test 를 만든다.
//   - 모든 phase 가 끝나면 run_test 가 UVM report summary 를 찍고 $finish 한다.
//   - 기대 출력 (마지막 부분)
//       [ex6_3] driver items=NN  checks=NN (test 9 + seq NN)    ← NN 은 seed 의존
//       [ex6_3] PASS
//       --- UVM Report Summary ---  UVM_ERROR : 0  UVM_FATAL : 0
//   - 조용히 보고 싶으면 +UVM_VERBOSITY=UVM_LOW (DRV/ITEM 로그가 사라짐)
//------------------------------------------------------------------------------
module tb_top;
    import uvm_pkg::*;
    import ex6_3_pkg::*;

    initial begin
        run_test("seq_demo_test");
    end

    // watchdog : item_done 누락 등으로 멈추면 여기서 끝낸다
    initial begin
        #1ms;
        $display("[ex6_3] TIMEOUT");
        $finish;
    end
endmodule
