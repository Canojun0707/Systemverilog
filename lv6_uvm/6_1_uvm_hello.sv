//==============================================================================
// 파일 : 6_1_uvm_hello.sv
// 주제 : [Lv.6 / 6-1] UVM Hello World — uvm_test, `uvm_info, run_test, objection
// 실행 : xrun -uvm 6_1_uvm_hello.sv -top tb_top +UVM_TESTNAME=hello_test
//        xsim : xvlog -sv -L uvm 6_1_uvm_hello.sv
//               xelab tb_top -L uvm -s tb_top
//               xsim tb_top -R --testplusarg UVM_TESTNAME=hello_test
//------------------------------------------------------------------------------
// 핵심 요약
//   - UVM 테스트벤치의 시작점은 module 안의 run_test() 한 줄이다.
//     run_test 가 test 클래스를 factory 로 만들고 (이름 "uvm_test_top"), phase 를 돌리고,
//     끝나면 report summary 를 찍고 $finish 까지 한다.
//   - 어떤 test 를 돌릴지는 +UVM_TESTNAME=<클래스명> 으로 고른다. (재컴파일 없음)
//   - run_phase 는 objection 이 하나라도 올라가 있는 동안만 산다.
//     raise_objection 을 안 하면 run_phase 는 0ns 에 끝난다 (no_objection_test 참고).
//   - 메시지는 $display 대신 `uvm_info / `uvm_warning / `uvm_error / `uvm_fatal 을 쓴다.
//     → 파일/라인/시간/계층 이름이 자동으로 붙고, 개수가 summary 에 집계된다.
//   - 이 파일의 test 3 개 :
//       hello_test         : 정상 흐름 (PASS)
//       no_objection_test  : objection 없음 → run_phase 가 0ns 에 죽는 것 확인 (PASS)
//       error_test         : `uvm_error 1 개 → summary 에 UVM_ERROR : 1, FAIL 출력 (의도)
//==============================================================================
`timescale 1ns/1ps

//------------------------------------------------------------------------------
// 0. UVM 을 쓰기 위한 두 줄
//
//   `include "uvm_macros.svh"  : `uvm_info, `uvm_component_utils 같은 "매크로" 정의.
//                                매크로는 전처리 단계 텍스트라 import 로는 안 들어온다.
//   import uvm_pkg::*;         : uvm_test, uvm_phase 같은 "클래스/타입" 정의.
//
//   둘은 역할이 다르다. 하나만 쓰면 :
//     - include 만  → "uvm_test 를 모른다" 컴파일 에러
//     - import 만   → "`uvm_info 매크로 미정의" 컴파일 에러
//
//   uvm_macros.svh 경로는 툴이 잡아 준다 :
//     Xcelium : xrun -uvm            (다른 UVM 라이브러리는 -uvmhome <경로>)
//     xsim    : xvlog -sv -L uvm      (Vivado 내장 UVM 1.2)
//------------------------------------------------------------------------------
`include "uvm_macros.svh"


//------------------------------------------------------------------------------
// 1. 클래스는 package 안에 둔다
//
//   - 실무에서는 test/env/agent 클래스를 package 로 묶고, tb_top 에서 import 한다.
//   - package 는 쓰이기 전에 컴파일되어야 한다 → 이 파일에서도 tb_top 보다 위에 둔다.
//   - package 안에서 uvm_pkg 를 다시 import 해야 한다 (import 는 전이되지 않는다).
//------------------------------------------------------------------------------
package hello_pkg;

    import uvm_pkg::*;

    //--------------------------------------------------------------------------
    // 2. hello_test : 가장 작은 정상 test
    //
    //   [1] extends uvm_test           : test 는 uvm_test 를 상속한다 (uvm_component 의 자식)
    //   [2] `uvm_component_utils(...)  : factory 에 등록. 이게 있어야 +UVM_TESTNAME 으로
    //                                    "문자열 → 클래스" 생성이 된다.
    //   [3] new(name, parent)          : component 생성자는 인자 2 개. 기본값을 주지 않는 게 관례.
    //                                    (factory 가 항상 두 인자를 넘겨 준다)
    //   [4] phase 메서드 override       : build_phase(function), run_phase(task), report_phase(function)
    //--------------------------------------------------------------------------
    class hello_test extends uvm_test;

        `uvm_component_utils(hello_test)

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        // build_phase : 하위 component 를 만드는 곳. 여기서는 만들 게 없으니 메시지만.
        //   super.build_phase 를 부르는 습관을 들인다 (config_db 자동 적용이 여기서 일어남).
        virtual function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            `uvm_info("HELLO", "build_phase : 구조를 만드는 단계 (시간 0, 소모 없음)", UVM_LOW)
        endfunction

        // run_phase : 시간이 흐르는 유일한(기본) phase. task 라서 #지연, @이벤트 가능.
        virtual task run_phase(uvm_phase phase);
            // objection 올리기 : "나 아직 할 일 있다. run_phase 끝내지 마라"
            //   두 번째 인자는 디버그용 설명 문자열 (+UVM_OBJECTION_TRACE 로 볼 때 도움)
            phase.raise_objection(this, "hello_test 자극 시작");

            `uvm_info("HELLO", "Hello, UVM!", UVM_LOW)
            #10ns;
            `uvm_info("HELLO", $sformatf("10ns 지남 : $time=%0d", $time), UVM_LOW)   // $time=10
            #10ns;
            `uvm_info("HELLO", "MEDIUM 메시지 : 기본 verbosity(UVM_MEDIUM) 에서 보인다", UVM_MEDIUM)
            `uvm_info("HELLO", "HIGH 메시지   : +UVM_VERBOSITY=UVM_HIGH 일 때만 보인다", UVM_HIGH)

            // objection 내리기 : 모든 objection 이 0 이 되면 run_phase 종료 → extract/check/report
            phase.drop_objection(this, "hello_test 자극 끝");
        endtask

        // report_phase : 결과 판정. report server 에서 ERROR/FATAL 개수를 읽는다.
        virtual function void report_phase(uvm_phase phase);
            uvm_report_server svr;
            super.report_phase(phase);
            svr = uvm_report_server::get_server();
            if (svr.get_severity_count(UVM_ERROR) + svr.get_severity_count(UVM_FATAL) == 0)
                $display("[ex6_1] PASS  hello_test  end_time=%0d", $time);          // [ex6_1] PASS  hello_test  end_time=20
            else
                $display("[ex6_1] FAIL  hello_test  errors=%0d", svr.get_severity_count(UVM_ERROR));
        endfunction

    endclass


    //--------------------------------------------------------------------------
    // 3. no_objection_test : objection 을 빠뜨린 "나쁜 예" 를 일부러 돌려 본다
    //
    //   run_phase 는 "objection 이 0 이 되는 순간" 끝난다. 아무도 raise 하지 않으면
    //   시간 0 에서 바로 끝나고, run_phase task 는 강제 종료(kill) 된다.
    //   → #10ns 뒤의 메시지는 영원히 안 찍힌다. 초보자가 가장 많이 겪는 "아무 일도 안 일어남".
    //
    //   이 test 는 그 현상을 self-check 한다 :
    //     reached_after_delay 가 0 이고, report_phase 시점의 $time 이 0 이면 PASS.
    //--------------------------------------------------------------------------
    class no_objection_test extends uvm_test;

        `uvm_component_utils(no_objection_test)

        bit reached_after_delay;        // 클래스 멤버는 기본값 0 (bit 는 2-state)

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual task run_phase(uvm_phase phase);
            // 나쁜 예 : raise_objection 없음
            `uvm_info("NOOBJ", "run_phase 시작 (곧 kill 된다)", UVM_LOW)
            #10ns;
            reached_after_delay = 1'b1;                                     // 실행되지 않음
            `uvm_info("NOOBJ", "이 줄은 찍히지 않는다", UVM_LOW)
        endtask

        virtual function void report_phase(uvm_phase phase);
            super.report_phase(phase);
            if (reached_after_delay == 1'b0 && $time == 0)
                $display("[ex6_1] PASS  no_objection_test : run_phase 가 0ns 에 종료됨 (의도한 데모)");
            else
                $display("[ex6_1] FAIL  no_objection_test : reached=%0b time=%0d", reached_after_delay, $time);
        endfunction

    endclass


    //--------------------------------------------------------------------------
    // 4. error_test : `uvm_error 가 summary 에 어떻게 집계되는지 본다
    //
    //   - `uvm_error 는 시뮬레이션을 멈추지 않는다. 개수만 센다.
    //     (+UVM_MAX_QUIT_COUNT=N 을 주면 N 개째에서 멈춘다)
    //   - `uvm_fatal 은 즉시 종료 (summary 출력 후 $finish). 기본 action(UVM_EXIT)이면
    //     report_phase 는 돌지 않는다 → PASS/FAIL 줄 대신 summary 의 UVM_FATAL : 1 로 판정.
    //   - `uvm_warning 은 개수만 세고 PASS/FAIL 판정에는 보통 넣지 않는다.
    //   - 이 test 는 FAIL 을 찍는 게 정상이다.
    //--------------------------------------------------------------------------
    class error_test extends uvm_test;

        `uvm_component_utils(error_test)

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual task run_phase(uvm_phase phase);
            phase.raise_objection(this);
            #5ns;
            `uvm_warning("DEMO", "경고 1 개 (판정에는 안 들어감)")
            #5ns;
            `uvm_error("DEMO", "에러 1 개 (기대값 불일치를 흉내)")
            `uvm_info("DEMO", "에러 뒤에도 시뮬레이션은 계속된다", UVM_LOW)
            phase.drop_objection(this);
        endtask

        virtual function void report_phase(uvm_phase phase);
            uvm_report_server svr;
            super.report_phase(phase);
            svr = uvm_report_server::get_server();
            if (svr.get_severity_count(UVM_ERROR) + svr.get_severity_count(UVM_FATAL) == 0)
                $display("[ex6_1] PASS  error_test");
            else
                $display("[ex6_1] FAIL  error_test  errors=%0d warnings=%0d (의도한 FAIL)",   // errors=1 warnings=1
                         svr.get_severity_count(UVM_ERROR), svr.get_severity_count(UVM_WARNING));
        endfunction

    endclass

endpackage : hello_pkg


//------------------------------------------------------------------------------
// 5. tb_top : UVM 테스트벤치의 최상위 module
//
//   - 실제 환경에서는 여기에 clock/reset 생성, DUT 인스턴스(dut), interface 인스턴스,
//     uvm_config_db 로 virtual interface 넘기기가 들어간다 (6-4, 6-6 에서).
//   - 이번에는 DUT 없이 run_test 만 부른다.
//
//   run_test("hello_test") :
//     - 인자는 "기본 test 이름". +UVM_TESTNAME 이 있으면 그쪽이 이긴다.
//     - run_test() 처럼 인자 없이 부르고 +UVM_TESTNAME 도 없으면
//       UVM_FATAL [NOCOMP] "No components instantiated. ... use +UVM_TESTNAME ..." 가 난다
//       (문구는 라이브러리 버전마다 조금 다르다).
//       회귀(regression)에서는 인자 없이 쓰고 test 이름을 항상 plusarg 로 주는 팀도 많다.
//     - 끝나면 자동으로 $finish (finish_on_completion = 1 이 기본).
//
//   나쁜 예 :
//     initial begin
//         hello_test t = new("t", null);   // factory 를 우회하고 직접 new
//         t.run_phase(...);                // phase 를 손으로 부름 → phasing 엔진이 안 돈다
//     end
//------------------------------------------------------------------------------
module tb_top;

    import uvm_pkg::*;
    import hello_pkg::*;

    initial begin
        // UVM 메시지의 "@ <시간>" 표시를 ns 단위로 보기 좋게 (없으면 ps 숫자로 찍힐 수 있다)
        $timeformat(-9, 0, " ns", 0);
        run_test("hello_test");
    end

    // 안전장치 : run_phase 가 objection 을 영원히 안 내리면 여기서 끊는다.
    //   UVM 자체에도 +UVM_TIMEOUT=<시간>,<YES|NO> 와 uvm_root::get().set_timeout() 이 있다.
    initial begin
        #1ms;
        $display("[ex6_1] TIMEOUT");
        $finish;
    end

endmodule


//------------------------------------------------------------------------------
// 6. 기대 출력 (hello_test, 기본 verbosity). 파일 라인 번호, 배너 문구는 라이브러리마다 다르다.
//
//   UVM_INFO @ 0 ns: reporter [RNTST] Running test hello_test...
//   UVM_INFO 6_1_uvm_hello.sv(..) @ 0 ns: uvm_test_top [HELLO] build_phase : 구조를 만드는 단계 ...
//   UVM_INFO 6_1_uvm_hello.sv(..) @ 0 ns: uvm_test_top [HELLO] Hello, UVM!
//   UVM_INFO 6_1_uvm_hello.sv(..) @ 10 ns: uvm_test_top [HELLO] 10ns 지남 : $time=10
//   UVM_INFO 6_1_uvm_hello.sv(..) @ 20 ns: uvm_test_top [HELLO] MEDIUM 메시지 : ...
//       (HIGH 메시지는 +UVM_VERBOSITY=UVM_HIGH 를 줬을 때만 이 자리에 나온다)
//   [ex6_1] PASS  hello_test  end_time=20
//   --- UVM Report Summary ---
//   ** Report counts by severity
//   UVM_INFO :    N      (N 은 라이브러리 배너 메시지 수에 따라 다름)
//   UVM_WARNING : 0
//   UVM_ERROR :   0
//   UVM_FATAL :   0
//   ** Report counts by id
//   [HELLO]  4  ...
//
//   읽는 법 : "UVM_INFO <파일>(<라인>) @ <시간>: <component 계층 이름> [<ID>] <메시지>"
//     - uvm_test_top : run_test 가 만든 test 인스턴스의 고정 이름
//     - reporter     : component 밖(전역)에서 보낸 메시지
//
//   no_objection_test :
//     ... uvm_test_top [NOOBJ] run_phase 시작 (곧 kill 된다)
//     [ex6_1] PASS  no_objection_test : run_phase 가 0ns 에 종료됨 (의도한 데모)
//
//   error_test :
//     UVM_WARNING ... @ 5 ns: uvm_test_top [DEMO] 경고 1 개 ...
//     UVM_ERROR   ... @ 10 ns: uvm_test_top [DEMO] 에러 1 개 ...
//     UVM_INFO    ... @ 10 ns: uvm_test_top [DEMO] 에러 뒤에도 ...
//     [ex6_1] FAIL  error_test  errors=1 warnings=1 (의도한 FAIL)
//     summary : UVM_WARNING : 1, UVM_ERROR : 1
//
//   verbosity 실험 :
//     xrun -uvm 6_1_uvm_hello.sv -top tb_top +UVM_TESTNAME=hello_test +UVM_VERBOSITY=UVM_HIGH
//     xsim tb_top -R --testplusarg UVM_TESTNAME=hello_test --testplusarg UVM_VERBOSITY=UVM_HIGH
//     → HIGH 메시지가 추가로 보인다. UVM_LOW 로 낮추면 MEDIUM 메시지가 사라진다.
//------------------------------------------------------------------------------
