//==============================================================================
// 파일 : 6_2_component_object_phasing.sv
// 주제 : [Lv.6 / 6-2] uvm_object 와 uvm_component, utils/field 매크로, phasing, objection, verbosity
// 실행 : xrun -uvm 6_2_component_object_phasing.sv -top tb_top +UVM_TESTNAME=phase_test
//        xsim : xvlog -sv -L uvm 6_2_component_object_phasing.sv
//               xelab tb_top -L uvm -s tb_top
//               xsim tb_top -R --testplusarg UVM_TESTNAME=phase_test
//------------------------------------------------------------------------------
// 핵심 요약
//   - uvm_object    : 데이터 (transaction, config). 아무 때나 만들고 버린다. parent 없음.
//                     생성자 new(string name = "..."), 등록은 `uvm_object_utils.
//   - uvm_component : 구조 (test, env, agent, driver ...). build_phase 에서 한 번 만들고
//                     시뮬레이션 끝까지 산다. 트리(parent-child)를 이룬다.
//                     생성자 new(string name, uvm_component parent), 등록은 `uvm_component_utils.
//   - 생성은 new 대신 <클래스>::type_id::create(...) → factory override 가 가능해진다 (6-6).
//   - field 매크로(`uvm_field_*)는 copy/compare/print 를 자동으로 만들지만 무겁고 디버그가 어렵다.
//     많은 팀이 do_copy / do_compare / convert2string / do_print 를 직접 쓴다 (2 절 비교).
//   - phase 순서 : build(↓) → connect(↑) → end_of_elaboration(↑) → start_of_simulation(↑)
//                  → run(병렬, 시간 소모) → extract(↑) → check(↑) → report(↑) → final(↓)
//                  ↓ = top-down (부모 먼저), ↑ = bottom-up (자식 먼저)
//   - run_phase 는 objection 이 모두 내려가면 끝난다. 끝나기 직전 phase_ready_to_end 로
//     "잠깐, 아직 남았다" 고 연장할 수 있다.
//   - `uvm_info 의 verbosity 가 +UVM_VERBOSITY 이하일 때만 출력된다.
//==============================================================================
`timescale 1ns/1ps

`include "uvm_macros.svh"


package phasing_pkg;

    import uvm_pkg::*;

    //--------------------------------------------------------------------------
    // 1. uvm_object vs uvm_component 한눈에
    //
    //   항목            uvm_object                       uvm_component
    //   --------------  -------------------------------  -----------------------------------
    //   용도            transaction, config, 시퀀스      test, env, agent, driver, monitor, scb
    //   수명            필요할 때 만들고 버림 (동적)     build_phase 에 만들고 끝까지 (정적)
    //   생성자          new(string name = "obj")         new(string name, uvm_component parent)
    //   등록 매크로     `uvm_object_utils(T)             `uvm_component_utils(T)
    //   계층 이름       get_full_name() == get_name()    "uvm_test_top.env.agent.drv" 형태
    //   phase           없음                             build ~ final 콜백을 받음
    //   clone()         가능                             불가 (에러) — 구조물은 복제하지 않는다
    //   report 메서드   전역 reporter 사용                자기 이름으로 메시지 (uvm_report_object)
    //
    //   상속 관계 (일부) :
    //     uvm_void
    //      └ uvm_object
    //         ├ uvm_transaction ─ uvm_sequence_item ─ uvm_sequence_base ─ uvm_sequence
    //         └ uvm_report_object
    //            └ uvm_component
    //               ├ uvm_test, uvm_env, uvm_agent, uvm_driver, uvm_monitor, uvm_scoreboard
    //               └ uvm_sequencer ...
    //     → uvm_component 도 uvm_object 다. 그래서 둘 다 get_name, get_type_name 이 있다.
    //
    //   나쁜 예 :
    //     - transaction 을 uvm_component 로 만듦       → parent 가 필요하고 build 뒤엔 못 만든다
    //     - `uvm_object_utils 를 component 에 씀         → 생성자 인자 수가 안 맞아 컴파일 에러
    //     - run_phase 에서 component 를 create           → "build 이후 child 추가 불가" UVM_FATAL/ERROR
    //--------------------------------------------------------------------------


    //--------------------------------------------------------------------------
    // 2-A. field 매크로를 쓰는 transaction (짧지만 무겁다)
    //
    //   `uvm_object_utils_begin(T) ... `uvm_object_utils_end 사이에 필드를 나열하면
    //   copy / compare / print / pack / record 가 자동으로 생긴다.
    //
    //   플래그 :
    //     UVM_ALL_ON      : 모든 동작에 포함
    //     UVM_NOCOMPARE   : compare 에서 제외 (타임스탬프처럼 비교하면 안 되는 필드)
    //     UVM_NOPRINT, UVM_NOCOPY, UVM_NOPACK ...
    //     UVM_HEX / UVM_DEC / UVM_BIN : print 할 때 진법
    //
    //   많은 팀이 field 매크로를 피하는 이유 :
    //     1) 매크로 한 줄이 수십~수백 줄 코드로 펼쳐진다 → 컴파일/시뮬 속도 저하
    //     2) 펼쳐진 코드를 볼 수 없어 디버그가 어렵다 (에러 라인이 매크로 줄로만 나옴)
    //     3) 동작이 숨겨져 있다 (deep/shallow copy, 객체 필드 처리 방식 등)
    //     4) 라이브러리 버전(1.2 ↔ 1800.2)에 따라 내부 구현이 바뀌었다
    //   → 학습/프로토타입에는 편하고, 큰 환경에서는 2-B 방식을 권장하는 가이드가 많다.
    //--------------------------------------------------------------------------
    class pkt_macro extends uvm_object;

        rand bit [7:0]   addr;
        rand bit [31:0]  data;
        rand bit         wr;
        int unsigned     stamp;      // 생성 시각 같은 메타 정보 : 비교 제외

        `uvm_object_utils_begin(pkt_macro)
            `uvm_field_int(addr,  UVM_ALL_ON | UVM_HEX)
            `uvm_field_int(data,  UVM_ALL_ON | UVM_HEX)
            `uvm_field_int(wr,    UVM_ALL_ON | UVM_BIN)
            `uvm_field_int(stamp, UVM_ALL_ON | UVM_NOCOMPARE | UVM_DEC)
        `uvm_object_utils_end

        // object 생성자 : 인자 하나, 기본값 필수
        //   (`uvm_object_utils 가 만드는 create()/factory 경로에 new() 를 인자 없이 부르는 곳이 있다.
        //    기본값이 없으면 "인자 부족" 컴파일 에러)
        function new(string name = "pkt_macro");
            super.new(name);
        endfunction

    endclass


    //--------------------------------------------------------------------------
    // 2-B. 직접 구현하는 transaction (권장 스타일)
    //
    //   override 하는 것은 do_* 훅이다. 사용자는 copy/compare/print/sprint 를 부르고,
    //   UVM 이 내부에서 do_copy/do_compare/do_print 를 호출한다.
    //
    //     사용자가 부르는 것     UVM 이 부르는 훅      내가 override
    //     -------------------   -------------------   ---------------------------
    //     a.copy(b)             a.do_copy(b)          do_copy
    //     b.clone()             create + do_copy      (do_copy 로 충분)
    //     a.compare(b)          a.do_compare(b, ..)   do_compare
    //     a.print() / sprint()  a.do_print(printer)   do_print
    //     a.convert2string()    (훅 없음, 직접)        convert2string  ← 로그용 한 줄 문자열
    //
    //   나쁜 예 : copy() 자체를 override → UVM 내부 처리(재귀 방지 등)를 깨뜨린다. do_copy 를 쓴다.
    //   나쁜 예 : field 매크로와 do_copy 를 둘 다 → 같은 필드를 두 번 복사/비교한다.
    //--------------------------------------------------------------------------
    class pkt_manual extends uvm_object;

        `uvm_object_utils(pkt_manual)

        rand bit [7:0]   addr;
        rand bit [31:0]  data;
        rand bit         wr;
        int unsigned     stamp;      // 비교 제외 필드

        function new(string name = "pkt_manual");
            super.new(name);
        endfunction

        // do_copy : rhs 의 필드를 this 로 복사. 반드시 super.do_copy 먼저 (부모 클래스 필드).
        virtual function void do_copy(uvm_object rhs);
            pkt_manual rhs_;
            super.do_copy(rhs);
            if (!$cast(rhs_, rhs)) begin
                `uvm_fatal("CAST", "do_copy : rhs 가 pkt_manual 이 아님")
            end
            addr  = rhs_.addr;
            data  = rhs_.data;
            wr    = rhs_.wr;
            stamp = rhs_.stamp;
        endfunction

        // do_compare : 같으면 1. stamp 는 의도적으로 빼서 UVM_NOCOMPARE 와 같은 효과.
        //   불일치 필드 이름까지 로그로 남기고 싶으면 comparer.compare_field_int("addr", ...) 를 쓴다.
        virtual function bit do_compare(uvm_object rhs, uvm_comparer comparer);
            pkt_manual rhs_;
            if (!$cast(rhs_, rhs)) return 1'b0;
            return super.do_compare(rhs, comparer) &&
                   (addr == rhs_.addr) &&
                   (data == rhs_.data) &&
                   (wr   == rhs_.wr  );
        endfunction

        // convert2string : `uvm_info 에 한 줄로 넣기 좋은 형태
        virtual function string convert2string();
            return $sformatf("addr=0x%02h data=0x%08h wr=%0b stamp=%0d", addr, data, wr, stamp);
        endfunction

        // do_print : print()/sprint() 의 표에 필드를 추가. 폭은 $bits 로 유도 (매직 넘버 금지)
        virtual function void do_print(uvm_printer printer);
            super.do_print(printer);
            printer.print_field_int("addr",  addr,  $bits(addr),  UVM_HEX);
            printer.print_field_int("data",  data,  $bits(data),  UVM_HEX);
            printer.print_field_int("wr",    wr,    $bits(wr),    UVM_BIN);
            printer.print_field_int("stamp", stamp, $bits(stamp), UVM_DEC);
        endfunction

    endclass


    //--------------------------------------------------------------------------
    // 3. phase_logger : 모든 phase 에서 자기 이름을 찍는 component 베이스
    //
    //   phase 별 종류와 방향 :
    //
    //     phase                 종류       방향        하는 일
    //     --------------------  ---------  ----------  ----------------------------------------
    //     build_phase           function   top-down    child component 생성, config_db get
    //     connect_phase         function   bottom-up   TLM 포트 연결 (6-7)
    //     end_of_elaboration    function   bottom-up   구조 확정. topology 출력, 설정 점검
    //     start_of_simulation   function   bottom-up   시작 직전 배너, 초기 상태 출력
    //     run_phase             task       병렬        자극/관찰. 시간이 흐르는 곳
    //     extract_phase         function   bottom-up   결과 데이터 모으기 (커버리지 등)
    //     check_phase           function   bottom-up   기대값 최종 점검 (남은 큐가 비었나)
    //     report_phase          function   bottom-up   결과 출력, PASS/FAIL
    //     final_phase           function   top-down    파일 닫기 등 마무리
    //
    //   왜 build 는 top-down 인가 : 부모가 build 해야 자식이 존재한다 (부모 build 안에서 create).
    //   왜 connect 는 bottom-up 인가 : 자식 내부 연결이 끝난 뒤 부모가 자식끼리 잇는다.
    //   형제(sibling) 순서 : 같은 부모 밑 자식은 "이름의 사전순" 으로 방문된다
    //                        (UVM 이 자식을 이름 키의 연관 배열로 관리하기 때문). 생성 순서가 아님.
    //
    //   function phase 는 시간을 쓰지 못한다 (#, @, wait 불가 — function 이므로 컴파일 에러).
    //   run_phase 와 병렬로 12 개의 run-time phase (reset/configure/main/shutdown 등) 도 있지만
    //   입문 단계에서는 run_phase 하나만 쓰는 것을 권장한다.
    //
    //   order_q : build ~ start_of_simulation 의 방문 순서를 기록 → test 의 check_phase 에서
    //             기대 순서와 자동 비교한다 (self-check).
    //--------------------------------------------------------------------------
    class phase_logger extends uvm_component;

        `uvm_component_utils(phase_logger)

        static string order_q[$];   // 모든 component 가 공유하는 방문 기록

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void log_phase(string ph, bit record);
            `uvm_info("PHASE", $sformatf("%s  t=%0d", ph, $time), UVM_LOW)
            if (record) order_q.push_back({ph, ":", get_full_name()});
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            log_phase("build_phase", 1'b1);
        endfunction

        virtual function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            log_phase("connect_phase", 1'b1);
        endfunction

        virtual function void end_of_elaboration_phase(uvm_phase phase);
            super.end_of_elaboration_phase(phase);
            log_phase("end_of_elaboration_phase", 1'b1);
        endfunction

        virtual function void start_of_simulation_phase(uvm_phase phase);
            super.start_of_simulation_phase(phase);
            log_phase("start_of_simulation_phase", 1'b1);
        endfunction

        virtual task run_phase(uvm_phase phase);
            log_phase("run_phase start", 1'b0);
        endtask

        virtual function void extract_phase(uvm_phase phase);
            super.extract_phase(phase);
            log_phase("extract_phase", 1'b0);
        endfunction

        virtual function void check_phase(uvm_phase phase);
            super.check_phase(phase);
            log_phase("check_phase", 1'b0);
        endfunction

        virtual function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            log_phase("report_phase", 1'b0);
        endfunction

        virtual function void final_phase(uvm_phase phase);
            super.final_phase(phase);
            log_phase("final_phase", 1'b0);
        endfunction

    endclass


    //--------------------------------------------------------------------------
    // 4. comp_a : objection 없이 영원히 도는 run_phase
    //
    //   forever 루프만 있고 objection 을 올리지 않는다 → 이 component 혼자서는 run 을
    //   붙잡지 못한다. 다른 누군가가 objection 을 모두 내리는 순간 이 task 는 kill 된다.
    //   monitor 가 보통 이런 모양이다 (forever 로 버스 관찰, objection 없음).
    //
    //   heartbeat 출력 시각 : 40, 80, 120 (run 이 130 에 끝나므로 160 은 안 찍힘)
    //--------------------------------------------------------------------------
    class comp_a extends phase_logger;

        `uvm_component_utils(comp_a)

        localparam int HEARTBEAT_NS = 40;

        int unsigned beat_cnt;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual task run_phase(uvm_phase phase);
            super.run_phase(phase);
            forever begin
                #(HEARTBEAT_NS * 1ns);
                beat_cnt++;
                `uvm_info("BEAT", $sformatf("heartbeat %0d  t=%0d", beat_cnt, $time), UVM_MEDIUM)
            end
        endtask

    endclass


    //--------------------------------------------------------------------------
    // 5. comp_b : objection 사용 + phase_ready_to_end 로 run 연장
    //
    //   run_phase : t=0 raise → t=50 drop. (test 가 t=100 까지 잡고 있으므로 run 은 계속)
    //   pending   : "아직 처리 못 한 일" 이 1 건 남았다고 가정.
    //
    //   phase_ready_to_end(phase) :
    //     모든 objection 이 0 이 되어 phase 가 "끝나려는 순간" 모든 component 에 호출된다.
    //     여기서 다시 raise 하면 phase 가 연장된다. drop 하면 다시 ready_to_end 가 호출된다
    //     (최대 반복 횟수 제한 있음, 기본 20) → 무한 연장되지 않게 플래그로 한 번만.
    //   쓰임새 : scoreboard 가 "아직 비교 못 한 transaction 이 큐에 남았다" 며 잠깐 기다릴 때.
    //
    //   function 안에서는 시간을 못 쓰므로 fork ... join_none 으로 task 를 띄운다
    //   (function 안 fork 는 join_none 만 허용).
    //
    //   타임라인 :
    //     t=0    comp_b raise (count: test 1 + comp_b 1 = 2)
    //     t=50   comp_b drop  (count 1)
    //     t=100  test drop    (count 0) → phase_ready_to_end 호출 → comp_b 가 raise (count 1)
    //     t=130  comp_b drop  (count 0) → ready_to_end 재호출 (플래그로 무시) → run 종료
    //     t=130  extract → check → report → final
    //--------------------------------------------------------------------------
    class comp_b extends phase_logger;

        `uvm_component_utils(comp_b)

        localparam int WORK_NS  = 50;
        localparam int DRAIN_NS = 30;

        int unsigned pending  = 1;
        bit          extended;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual task run_phase(uvm_phase phase);
            super.run_phase(phase);
            phase.raise_objection(this, "comp_b work");
            #(WORK_NS * 1ns);
            `uvm_info("WORK", $sformatf("주 작업 끝, pending=%0d  t=%0d", pending, $time), UVM_LOW)
            phase.drop_objection(this, "comp_b work");
        endtask

        virtual function void phase_ready_to_end(uvm_phase phase);
            super.phase_ready_to_end(phase);
            if (phase.get_name() != "run") return;          // run 외의 phase 는 무시
            if (pending == 0 || extended) return;
            extended = 1'b1;
            `uvm_info("RTE", $sformatf("run 이 끝나려 함 : pending=%0d → %0dns 연장  t=%0d",
                                       pending, DRAIN_NS, $time), UVM_LOW)
            phase.raise_objection(this, "drain pending");
            fork
                begin
                    #(DRAIN_NS * 1ns);
                    pending = 0;
                    `uvm_info("RTE", $sformatf("pending 처리 완료  t=%0d", $time), UVM_LOW)
                    phase.drop_objection(this, "drain pending");
                end
            join_none
        endfunction

    endclass


    //--------------------------------------------------------------------------
    // 6. my_env : 자식 두 개를 build_phase 에서 create
    //
    //   type_id::create("이름", this) :
    //     - "이름" 은 계층 이름의 한 마디 (uvm_test_top.env.comp_a 의 comp_a). 변수명과 같게 두는 관례.
    //     - this 가 parent. 이걸로 트리가 만들어진다.
    //   나쁜 예 : u_a = new("comp_a", this);  → factory override 가 안 먹힌다 (6-6).
    //   나쁜 예 : super.build_phase 생략       → config_db 자동 필드 적용이 빠진다.
    //--------------------------------------------------------------------------
    class my_env extends phase_logger;

        `uvm_component_utils(my_env)

        comp_a u_a;
        comp_b u_b;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);                       // 로그 : env build
            u_a = comp_a::type_id::create("comp_a", this);
            u_b = comp_b::type_id::create("comp_b", this);
        endfunction

    endclass


    //--------------------------------------------------------------------------
    // 7. phase_test : 전체 흐름 + object 데모 + verbosity 데모 + self-check
    //--------------------------------------------------------------------------
    class phase_test extends uvm_test;

        `uvm_component_utils(phase_test)

        localparam int RUN_NS = 100;

        my_env       env;
        int unsigned chk_cnt;
        int unsigned err_cnt;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        // test 는 phase_logger 를 상속하지 않았으므로 같은 기능을 따로 둔다
        function void log_phase(string ph, bit record);
            `uvm_info("PHASE", $sformatf("%s  t=%0d", ph, $time), UVM_LOW)
            if (record) phase_logger::order_q.push_back({ph, ":", get_full_name()});
        endfunction

        // 판정 헬퍼. 이름을 check() 로 짓지 않는다 :
        //   UVM 1.x 의 uvm_component 에는 OVM 호환용 deprecated 메서드 virtual check()/report()/run() 등이
        //   남아 있을 수 있어, 같은 이름에 다른 인자로 선언하면 "virtual 메서드 프로토타입 불일치" 컴파일 에러.
        function void chk(bit cond, string what);
            chk_cnt++;
            if (!cond) begin
                err_cnt++;
                `uvm_error("CHK", {"실패 : ", what})
            end
        endfunction

        //----------------------------------------------------------------------
        // function phases (run 이전)
        //----------------------------------------------------------------------
        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            log_phase("build_phase", 1'b1);
            env = my_env::type_id::create("env", this);
        endfunction

        virtual function void connect_phase(uvm_phase phase);
            super.connect_phase(phase);
            log_phase("connect_phase", 1'b1);
        endfunction

        virtual function void end_of_elaboration_phase(uvm_phase phase);
            super.end_of_elaboration_phase(phase);
            log_phase("end_of_elaboration_phase", 1'b1);
            // 구조가 확정된 시점 → 트리 출력. (uvm_top 전역 변수 대신 uvm_root::get() 권장)
            uvm_root::get().print_topology();
        endfunction

        virtual function void start_of_simulation_phase(uvm_phase phase);
            super.start_of_simulation_phase(phase);
            log_phase("start_of_simulation_phase", 1'b1);
        endfunction

        //----------------------------------------------------------------------
        // run_phase
        //----------------------------------------------------------------------
        virtual task run_phase(uvm_phase phase);
            phase.raise_objection(this, "phase_test main");
            log_phase("run_phase start", 1'b0);

            object_demo();
            verbosity_demo();

            #(RUN_NS * 1ns);
            `uvm_info("TEST", $sformatf("test 자극 끝 → drop  t=%0d", $time), UVM_LOW)   // t=100
            phase.drop_objection(this, "phase_test main");
            // drop 뒤에 코드를 두지 않는다 : run 이 끝나면 이 task 도 kill 될 수 있다.
        endtask

        //----------------------------------------------------------------------
        // object 데모 : create / clone / copy / compare / 핸들 대입의 차이
        //----------------------------------------------------------------------
        function void object_demo();
            pkt_manual p1, p2, p3, p4;
            pkt_macro  m1, m2;

            // (1) create : factory 로 만든 object. parent 없음 → full_name == name
            p1 = pkt_manual::type_id::create("p1");
            p1.addr  = 8'h10;
            p1.data  = 32'hDEAD_BEEF;
            p1.wr    = 1'b1;
            p1.stamp = 7;
            `uvm_info("OBJ", {"p1 : ", p1.convert2string()}, UVM_LOW)     // p1 : addr=0x10 data=0xdeadbeef wr=1 stamp=7
            chk(p1.get_type_name() == "pkt_manual", "get_type_name");
            chk(p1.get_full_name() == "p1",         "object full_name == name");

            // (2) clone : 새 객체 + 내용 복사. 반환형이 uvm_object 라서 $cast 필요.
            //     clone 의 이름은 원본과 같다("p1") → 로그 구분을 위해 set_name.
            if (!$cast(p2, p1.clone())) `uvm_fatal("CAST", "clone 실패")
            p2.set_name("p2");
            chk(p2 != p1,          "clone 은 다른 핸들");
            chk(p2.compare(p1),    "clone 직후 compare == 1");

            // (3) 비교 제외 필드(stamp) 만 바꾸면 여전히 같다
            p2.stamp = 99;
            chk(p2.compare(p1),    "stamp 는 compare 에서 제외");

            // (4) 비교 대상 필드를 바꾸면 다르다
            //     (라이브러리에 따라 MISCMP 정보 메시지가 함께 찍힐 수 있다)
            p2.data = 32'h0000_0001;
            chk(!p2.compare(p1),   "data 다르면 compare == 0");

            // (5) copy : 이미 있는 객체에 내용만 덮어쓰기
            p3 = pkt_manual::type_id::create("p3");
            p3.copy(p1);
            chk(p3.compare(p1),    "copy 후 compare == 1");
            chk(p3.stamp == 7,     "copy 는 stamp 도 복사");

            // (6) 핸들 대입은 복사가 아니다 (Lv.4 복습) — 같은 객체를 두 이름으로 가리킬 뿐
            p4 = p1;
            p4.addr = 8'h20;
            chk(p1.addr == 8'h20,  "핸들 대입 : p1 도 바뀜");
            p1.addr = 8'h10;         // 원복

            // (7) print : do_print 가 채운 표. 형식은 라이브러리마다 조금씩 다르다.
            //   ---------------------------------------
            //   Name     Type        Size  Value
            //   ---------------------------------------
            //   p1       pkt_manual  -     @<id>
            //     addr   integral    8     'h10
            //     data   integral    32    'hdeadbeef
            //     wr     integral    1     'b1
            //     stamp  integral    32    'd7
            //   ---------------------------------------
            p1.print();

            // (8) field 매크로 버전 : 코드 없이 같은 동작
            m1 = pkt_macro::type_id::create("m1");
            m1.addr  = 8'hA5;
            m1.data  = 32'h1234_5678;
            m1.wr    = 1'b0;
            m1.stamp = 1;
            if (!$cast(m2, m1.clone())) `uvm_fatal("CAST", "clone 실패")
            m2.stamp = 2;                                      // UVM_NOCOMPARE 필드
            chk(m2.compare(m1),    "macro : NOCOMPARE 필드는 무시");
            m2.addr = 8'h00;
            chk(!m2.compare(m1),   "macro : addr 다르면 0");
            `uvm_info("OBJ", {"m1 (sprint)\n", m1.sprint()}, UVM_MEDIUM)
        endfunction

        //----------------------------------------------------------------------
        // verbosity 데모
        //   UVM_NONE(0) < UVM_LOW(100) < UVM_MEDIUM(200) < UVM_HIGH(300) < UVM_FULL(400) < UVM_DEBUG(500)
        //   메시지 verbosity <= 설정 verbosity 이면 출력. 기본 설정은 UVM_MEDIUM.
        //
        //   설정 방법 :
        //     +UVM_VERBOSITY=UVM_HIGH                         : 전체
        //     +uvm_set_verbosity=uvm_test_top.env.*,_ALL_,UVM_HIGH,time,0 : 일부 계층만
        //     코드 : env.set_report_verbosity_level_hier(UVM_HIGH)
        //
        //   `uvm_warning/`uvm_error/`uvm_fatal 은 verbosity 와 무관하게 항상 출력 (UVM_NONE 취급).
        //   팁 : 정상 동작 로그는 MEDIUM 이상, "반드시 봐야 하는 것" 만 LOW 로.
        //--------------------------------------------------------------------------
        function void verbosity_demo();
            `uvm_info("VERB", "UVM_NONE   : 항상 보임",                      UVM_NONE)
            `uvm_info("VERB", "UVM_LOW    : 기본에서 보임",                  UVM_LOW)
            `uvm_info("VERB", "UVM_MEDIUM : 기본에서 보임",                  UVM_MEDIUM)
            `uvm_info("VERB", "UVM_HIGH   : +UVM_VERBOSITY=UVM_HIGH 이상",   UVM_HIGH)
            `uvm_info("VERB", "UVM_DEBUG  : +UVM_VERBOSITY=UVM_DEBUG",       UVM_DEBUG)
            chk(uvm_report_enabled(UVM_LOW, UVM_INFO, "VERB"), "UVM_LOW enabled (설정 verbosity >= UVM_LOW 일 때. +UVM_VERBOSITY=UVM_NONE 이면 FAIL)");
        endfunction

        //----------------------------------------------------------------------
        // function phases (run 이후)
        //----------------------------------------------------------------------
        virtual function void extract_phase(uvm_phase phase);
            super.extract_phase(phase);
            log_phase("extract_phase", 1'b0);
        endfunction

        // check_phase : phase 방문 순서 self-check. 자식들의 check 는 이미 끝났다(bottom-up).
        virtual function void check_phase(uvm_phase phase);
            string exp_q[$];
            super.check_phase(phase);
            log_phase("check_phase", 1'b0);

            // build : top-down. 형제는 이름 사전순 (comp_a < comp_b)
            exp_q.push_back("build_phase:uvm_test_top");
            exp_q.push_back("build_phase:uvm_test_top.env");
            exp_q.push_back("build_phase:uvm_test_top.env.comp_a");
            exp_q.push_back("build_phase:uvm_test_top.env.comp_b");
            // connect : bottom-up
            exp_q.push_back("connect_phase:uvm_test_top.env.comp_a");
            exp_q.push_back("connect_phase:uvm_test_top.env.comp_b");
            exp_q.push_back("connect_phase:uvm_test_top.env");
            exp_q.push_back("connect_phase:uvm_test_top");
            // end_of_elaboration : bottom-up
            exp_q.push_back("end_of_elaboration_phase:uvm_test_top.env.comp_a");
            exp_q.push_back("end_of_elaboration_phase:uvm_test_top.env.comp_b");
            exp_q.push_back("end_of_elaboration_phase:uvm_test_top.env");
            exp_q.push_back("end_of_elaboration_phase:uvm_test_top");
            // start_of_simulation : bottom-up
            exp_q.push_back("start_of_simulation_phase:uvm_test_top.env.comp_a");
            exp_q.push_back("start_of_simulation_phase:uvm_test_top.env.comp_b");
            exp_q.push_back("start_of_simulation_phase:uvm_test_top.env");
            exp_q.push_back("start_of_simulation_phase:uvm_test_top");

            chk(phase_logger::order_q.size() == exp_q.size(), "phase 기록 개수 16");
            foreach (exp_q[i]) begin
                if (i < phase_logger::order_q.size())
                    chk(phase_logger::order_q[i] == exp_q[i],
                          $sformatf("order[%0d] 기대=%s 실제=%s", i, exp_q[i], phase_logger::order_q[i]));
            end

            // run 종료 시각 : test drop(100) + comp_b 연장(30) = 130
            chk($time == 130,           $sformatf("run 종료 시각 130 (실제 %0d)", $time));
            chk(env.u_a.beat_cnt == 3,  $sformatf("heartbeat 3 회 (실제 %0d)", env.u_a.beat_cnt));
            chk(env.u_b.pending == 0,   "comp_b pending 처리 완료");
        endfunction

        virtual function void report_phase(uvm_phase phase);
            uvm_report_server svr;
            super.report_phase(phase);
            log_phase("report_phase", 1'b0);
            svr = uvm_report_server::get_server();
            if (err_cnt == 0 && svr.get_severity_count(UVM_ERROR) + svr.get_severity_count(UVM_FATAL) == 0)
                $display("[ex6_2] PASS  checks=%0d", chk_cnt);      // [ex6_2] PASS  checks=32
            else
                $display("[ex6_2] FAIL  errors=%0d checks=%0d", err_cnt, chk_cnt);
        endfunction

        virtual function void final_phase(uvm_phase phase);
            super.final_phase(phase);
            log_phase("final_phase", 1'b0);
        endfunction

    endclass

endpackage : phasing_pkg


//------------------------------------------------------------------------------
// 8. tb_top
//------------------------------------------------------------------------------
module tb_top;

    import uvm_pkg::*;
    import phasing_pkg::*;

    initial begin
        $timeformat(-9, 0, " ns", 0);
        run_test("phase_test");
    end

    initial begin
        #1ms;
        $display("[ex6_2] TIMEOUT");
        $finish;
    end

endmodule


//------------------------------------------------------------------------------
// 9. 기대 출력 (기본 verbosity, 줄 머리의 "UVM_INFO 파일(라인) @ 시간:" 은 생략)
//
//   uvm_test_top            [PHASE] build_phase                t=0
//   uvm_test_top.env        [PHASE] build_phase                t=0
//   uvm_test_top.env.comp_a [PHASE] build_phase                t=0
//   uvm_test_top.env.comp_b [PHASE] build_phase                t=0
//   uvm_test_top.env.comp_a [PHASE] connect_phase              t=0
//   uvm_test_top.env.comp_b [PHASE] connect_phase              t=0
//   uvm_test_top.env        [PHASE] connect_phase              t=0
//   uvm_test_top            [PHASE] connect_phase              t=0
//   (end_of_elaboration 4 줄 : comp_a, comp_b, env, test 순)
//   print_topology 표 :  uvm_test_top(phase_test) → env(my_env) → comp_a(comp_a), comp_b(comp_b)
//   (start_of_simulation 4 줄 : comp_a, comp_b, env, test 순)
//
//   --- run_phase (t=0 에 4 개 동시 시작. 아래 줄들의 상대 순서는 툴/라이브러리 의존) ---
//   [PHASE] run_phase start  t=0   (test, env, comp_a, comp_b)
//   uvm_test_top [OBJ] p1 : addr=0x10 data=0xdeadbeef wr=1 stamp=7
//   (p1.print() 표, [VERB] NONE/LOW/MEDIUM 3 줄)
//   uvm_test_top.env.comp_a [BEAT] heartbeat 1  t=40
//   uvm_test_top.env.comp_b [WORK] 주 작업 끝, pending=1  t=50
//   uvm_test_top.env.comp_a [BEAT] heartbeat 2  t=80
//   uvm_test_top            [TEST] test 자극 끝 → drop  t=100
//   uvm_test_top.env.comp_b [RTE] run 이 끝나려 함 : pending=1 → 30ns 연장  t=100
//   uvm_test_top.env.comp_a [BEAT] heartbeat 3  t=120
//   uvm_test_top.env.comp_b [RTE] pending 처리 완료  t=130
//
//   --- run 이후 (모두 t=130) ---
//   extract : comp_a, comp_b, env, test   (bottom-up)
//   check   : comp_a, comp_b, env, test
//   report  : comp_a, comp_b, env, test
//   [ex6_2] PASS  checks=32
//   final   : test, env, comp_a, comp_b   (top-down)
//   --- UVM Report Summary --- (UVM_ERROR : 0, UVM_FATAL : 0. UVM_INFO 개수는 라이브러리 의존)
//
//   checks 개수 :
//     object_demo  : type_name, full_name, 핸들 다름, clone compare, stamp 제외, data 다름,
//                    copy compare, copy stamp, 핸들 대입, macro NOCOMPARE, macro addr   = 11
//     verbosity    : 1
//     check_phase  : 개수 1 + 순서 16 + (종료 시각, heartbeat, pending) 3              = 20
//     합계 32
//
//   +UVM_VERBOSITY=UVM_LOW 로 돌리면 :
//     [BEAT] (MEDIUM), [VERB] MEDIUM, [OBJ] m1 sprint (MEDIUM) 줄이 사라진다.
//     heartbeat 는 안 보여도 beat_cnt 는 3 → PASS 는 그대로.
//   +UVM_VERBOSITY=UVM_DEBUG 로 돌리면 :
//     [VERB] HIGH, DEBUG 줄 추가. UVM 내부 디버그 메시지도 섞여 나올 수 있다.
//------------------------------------------------------------------------------
