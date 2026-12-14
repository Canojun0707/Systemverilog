//==============================================================================
// 파일 : 4_5_process_comm.sv
// 주제 : [Lv.4 / 4-5] 프로세스와 통신 — fork-join, mailbox, semaphore, event
// 실행 : xrun -sv 4_5_process_comm.sv -top ex4_5
//        (xsim) xvlog -sv 4_5_process_comm.sv && xelab ex4_5 -s ex4_5 && xsim ex4_5 -R
//------------------------------------------------------------------------------
// 핵심 요약
//   - fork ... join      : 자식 "전부" 끝나야 통과
//     fork ... join_any  : 자식 "하나" 끝나면 통과 (나머지는 계속 돈다)
//     fork ... join_none : 바로 통과. 자식은 부모가 block(#, @, wait, join...) 될 때 시작
//   - wait fork    : "현재 프로세스" 의 모든 자식을 기다린다 (앞에서 띄운 자식 포함)
//   - disable fork : "현재 프로세스" 의 모든 자식을 죽인다 (상관없는 백그라운드도!)
//                    → fork begin ... end join 격리 껍데기로 범위를 좁힌다.
//   - 루프 + join_none : 루프 변수를 자식에서 직접 쓰면 전부 "마지막 값".
//                        fork 안에 automatic int k = i; 로 복사해서 쓴다.
//   - mailbox #(T) : 프로세스 사이 FIFO. bounded 면 꽉 찼을 때 put 이 block → 흐름 제어.
//   - semaphore    : 열쇠 꾸러미. get 으로 열쇠를 받고 put 으로 돌려준다 → 공유 버스 상호 배제.
//   - event        : ->  (즉시 트리거), ->> (NBA 영역에서 트리거)
//                    @(ev)              : edge. 트리거 "후에" 기다리기 시작하면 영원히 놓친다.
//                    wait(ev.triggered) : 같은 time step 안이면 순서와 무관하게 잡는다.
//   - timeout      : fork 작업 ; #T ; join_any + disable fork (격리 껍데기 안에서)
//   - 전부 TB 전용 구문. 합성 툴은 받지 않는다.
//==============================================================================
`timescale 1ns/1ps


//------------------------------------------------------------------------------
// 0. 이 파일의 시간 출력 규칙
//
//   - 각 절 시작 시각을 t0 에 저장하고 "+상대시각" 을 %0d 로 찍는다.
//     → 앞 절이 길어져도 기대 출력 주석이 바뀌지 않는다.
//   - %t 를 쓰지 않는 이유 : %t 는 $timeformat 기준(기본 = 설계의 가장 작은 precision,
//     여기서는 1ps) 으로 바꿔 찍는다. $time=10 이 "10000" 으로 나와서 헷갈린다.
//     $time 은 이 모듈 시간 단위(1ns) 의 정수이므로 %0d 가 그대로 ns 값.
//   - 같은 시각 안에서 출력 순서가 LRM 으로 보장되지 않는 곳은 주석에 따로 적었다.
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 1. 클래스 (8 절의 미니 환경에서 사용)
//
//   msg_txn : 데이터 한 건 (transaction)
//   msg_gen : N 개를 만들어 mailbox 에 put  (generator)
//   msg_drv : mailbox 에서 get 해서 "구동"  (driver) — 다 받으면 done_ev 트리거
//
//   mailbox 핸들은 생성자로 "주입" 한다 → gen 과 drv 가 같은 mailbox 객체를 공유.
//   (4-7 계층형 TB 의 기본 골격과 같다)
//------------------------------------------------------------------------------
package ex4_5_pkg;

    class msg_txn;
        int       id;
        bit [7:0] data;

        function new(int id = 0, bit [7:0] data = 8'h00);
            this.id   = id;
            this.data = data;
        endfunction

        function string sprint();
            return $sformatf("id=%0d data=%0d", id, data);
        endfunction
    endclass

    class msg_gen;
        mailbox #(msg_txn) mbx;
        int                num;

        function new(mailbox #(msg_txn) mbx, int num);
            this.mbx = mbx;
            this.num = num;
        endfunction

        task run();
            msg_txn t;
            for (int i = 0; i < num; i++) begin
                t = new(i, 8'(i * 3 + 1));   // 매번 new → 핸들 공유 버그 없음 (5-D 참고)
                mbx.put(t);                  // bounded 라 꽉 차면 여기서 기다린다
            end
        endtask
    endclass

    class msg_drv;
        mailbox #(msg_txn) mbx;
        int                num;
        int                got_cnt;
        int                sum;
        event              done_ev;          // "N 개 다 처리했음" 알림

        function new(mailbox #(msg_txn) mbx, int num);
            this.mbx     = mbx;
            this.num     = num;
            this.got_cnt = 0;
            this.sum     = 0;
        endfunction

        // 실제 driver 처럼 forever 로 돈다 → 스스로 끝나지 않는다 (부르는 쪽이 정리)
        task run();
            msg_txn t;
            forever begin
                mbx.get(t);                  // 비어 있으면 여기서 기다린다
                #10;                         // 버스에 구동하는 데 10ns 걸린다고 가정
                sum += t.data;
                got_cnt++;
                if (got_cnt == num) -> done_ev;
            end
        endtask
    endclass

endpackage


//------------------------------------------------------------------------------
// TB : 절마다 task 하나. 메인 initial 이 차례로 부른다.
//   주의 : task 를 부르는 것은 새 프로세스를 만들지 않는다.
//          → 각 task 안의 fork 자식들은 전부 "메인 initial 프로세스" 의 자식이다.
//          → wait fork / disable fork 가 앞 절에서 남긴 자식까지 건드릴 수 있으므로
//            절마다 자식을 깨끗이 정리하고 끝낸다.
//------------------------------------------------------------------------------
module ex4_5;
    import ex4_5_pkg::*;

    localparam int N_TXN = 8;

    int   err_cnt = 0;
    int   chk_cnt = 0;

    event ev_a, ev_b, ev_c, ev_d;

    function automatic void check(input string tag, input int got, input int exp);
        chk_cnt++;
        if (got != exp) begin
            err_cnt++;
            $display("  ERROR %s got=%0d exp=%0d", tag, got, exp);
        end
    endfunction


    //==========================================================================
    // 1. fork-join / join_any / join_none
    //
    //   시간 →        0     10    20    30
    //   1-A join      |--A1--|           |      A1 #10
    //                 |-----A3----|      |      A3 #20
    //                 |-------A2--------|▶ 통과(+30)
    //   1-B join_any  |--B1--|▶ 통과(+10)       B2 는 계속 돈다 → wait fork 로 +30 까지 대기
    //   1-C join_none ▶ 즉시 통과(+0). 자식은 부모가 처음 block 될 때 시작
    //==========================================================================
    task automatic sec1_fork_join();
        time t0;

        t0 = $time;
        $display("[1-A] fork ... join");
        fork
            begin #10 $display("  +%0d A1 끝", $time - t0); end
            begin #30 $display("  +%0d A2 끝", $time - t0); end
            #20 $display("  +%0d A3 끝", $time - t0);   // begin-end 없는 문장 하나도 자식 하나
        join
        $display("  +%0d join 통과 (가장 늦은 A2 기준)", $time - t0);
        check("1-A join", int'($time - t0), 30);
        //   +10 A1 끝
        //   +20 A3 끝
        //   +30 A2 끝
        //   +30 join 통과 (가장 늦은 A2 기준)

        t0 = $time;
        $display("[1-B] fork ... join_any + wait fork");
        fork
            begin #10 $display("  +%0d B1 끝", $time - t0); end
            begin #30 $display("  +%0d B2 끝", $time - t0); end
        join_any
        $display("  +%0d join_any 통과 (B2 는 아직 실행 중)", $time - t0);
        check("1-B join_any", int'($time - t0), 10);
        wait fork;                                       // 남은 자식(B2) 을 기다린다
        $display("  +%0d wait fork 통과", $time - t0);
        check("1-B wait fork", int'($time - t0), 30);
        //   +10 B1 끝
        //   +10 join_any 통과 (B2 는 아직 실행 중)
        //   +30 B2 끝
        //   +30 wait fork 통과

        //----------------------------------------------------------------------
        // join_none : LRM 9.3.2 "자식은 부모가 blocking 문을 실행하거나 끝날 때까지
        //             시작하지 않는다" → 출력 순서가 결정적이다.
        //   #0 : 부모를 inactive 영역으로 보낸다. 자식(active 영역) 이 먼저 돈다.
        //----------------------------------------------------------------------
        t0 = $time;
        $display("[1-C] fork ... join_none");
        fork
            $display("  +%0d C1 자식 시작", $time - t0);
            begin #5 $display("  +%0d C2 자식 끝", $time - t0); end
        join_none
        $display("  +%0d join_none 통과 : 부모가 먼저 찍는다", $time - t0);
        #0;
        $display("  +%0d 부모가 #0 으로 양보한 뒤", $time - t0);
        wait fork;
        $display("  +%0d wait fork 통과", $time - t0);
        check("1-C wait fork", int'($time - t0), 5);
        //   +0 join_none 통과 : 부모가 먼저 찍는다
        //   +0 C1 자식 시작
        //   +0 부모가 #0 으로 양보한 뒤
        //   +5 C2 자식 끝
        //   +5 wait fork 통과
    endtask


    //==========================================================================
    // 2. 루프 + join_none 의 변수 캡처 (가장 흔한 버그)
    //
    //   for 루프 변수 i 는 루프 전체에 "하나" 뿐이다.
    //   join_none 자식은 부모가 block 될 때(여기서는 wait fork) 시작하는데,
    //   그때는 루프가 이미 끝나 i == 3. 세 자식이 모두 같은 i 를 본다.
    //
    //   해결 : fork 안에 automatic 변수를 선언하고 i 로 초기화.
    //          선언의 초기화는 "fork 문을 실행하는 순간" (= 부모가 루프를 도는 중) 에
    //          자식마다 따로 일어난다. (LRM 9.3.2 의 예제와 같은 패턴)
    //          static 문맥(module 의 initial) 에서는 automatic 키워드가 필수,
    //          이 task 는 automatic 이라 생략해도 되지만 습관적으로 쓴다.
    //
    //   나쁜 예 (같은 버그, 모양만 다름) :
    //       for (int i = 0; i < 3; i++) fork send(i); join_none
    //       → task 호출문 자체가 자식이라 인자 i 를 "자식이 시작할 때" 평가 → 전부 3.
    //   고친 예 :
    //       for (int i = 0; i < 3; i++) fork automatic int k = i; send(k); join_none
    //==========================================================================
    task automatic sec2_loop_capture();
        time t0;
        int  seen[$];

        t0 = $time;
        $display("[2-A] 나쁜 예 : 루프 변수 i 를 join_none 자식에서 직접 사용");
        for (int i = 0; i < 3; i++) begin
            fork
                begin
                    #(i);                                // i 를 읽는 시점 = 루프가 끝난 뒤
                    $display("  +%0d bad  i=%0d", $time - t0, i);
                    seen.push_back(i);
                end
            join_none
        end
        wait fork;
        check("2-A bad sum", seen.sum(), 9);             // 3 + 3 + 3
        //   +3 bad  i=3
        //   +3 bad  i=3
        //   +3 bad  i=3

        seen.delete();
        t0 = $time;
        $display("[2-B] 고친 예 : fork 안에서 automatic int k = i 로 복사");
        for (int i = 0; i < 3; i++) begin
            fork
                automatic int k = i;                     // 자식마다 자기 k
                begin
                    #(k);
                    $display("  +%0d good k=%0d", $time - t0, k);
                    seen.push_back(k);
                end
            join_none
        end
        wait fork;
        check("2-B good [0]", seen[0], 0);
        check("2-B good [1]", seen[1], 1);
        check("2-B good [2]", seen[2], 2);
        //   +0 good k=0
        //   +1 good k=1
        //   +2 good k=2
    endtask


    //==========================================================================
    // 3. disable fork 의 범위 위험
    //
    //   disable fork 는 "지금 이 프로세스의 모든 자식(과 그 자손)" 을 죽인다.
    //   방금 만든 fork 의 자식만이 아니다.
    //     → 앞에서 join_none 으로 띄워 둔 모니터/타이머까지 같이 죽는다.
    //
    //   해결 : 격리 껍데기
    //       fork
    //           begin                 ← 이 begin 이 새 부모 프로세스
    //               fork ... join_any
    //               disable fork;     ← 이 begin 의 자식만 죽는다
    //           end
    //       join
    //
    //   다른 방법 비교
    //     | 방법                     | 범위                           | 비고                        |
    //     |--------------------------|--------------------------------|-----------------------------|
    //     | disable fork (껍데기 없이) | 현재 프로세스의 모든 자식       | 위험                         |
    //     | disable fork + 껍데기     | 껍데기 안 자식만               | 추천                         |
    //     | disable 블록이름          | 그 블록의 "모든 인스턴스"       | 같은 task 를 여러 곳에서 부르면 |
    //     |                          |                                | 남의 것까지 죽인다 (클래스에서 위험) |
    //     | std::process 핸들 kill()  | 정확히 그 프로세스 하나         | 코드가 길다                   |
    //
    //   process 핸들 예 (참고)
    //       process p;
    //       fork begin p = process::self(); ... end join_none
    //       wait (p != null);
    //       p.kill();
    //
    //   추가 주의 : semaphore 열쇠를 들고 있는 프로세스를 죽이면 열쇠가 영영 반납되지 않는다.
    //==========================================================================
    task automatic sec3_disable_fork();
        time t0;
        bit  bg_done;
        bit  slow_done;

        t0        = $time;
        bg_done   = 1'b0;
        slow_done = 1'b0;
        $display("[3-A] 나쁜 예 : 껍데기 없이 disable fork");
        fork
            begin #40 bg_done = 1'b1; end                // 앞에서 띄워 둔 "백그라운드 모니터"
        join_none
        fork
            #10 $display("  +%0d fast 끝", $time - t0);
            begin #30 slow_done = 1'b1; end
        join_any
        disable fork;                                    // slow 뿐 아니라 bg 까지 죽는다
        #50;
        $display("  +%0d slow_done=%0d bg_done=%0d", $time - t0, slow_done, bg_done);
        check("3-A slow 죽음", slow_done, 0);
        check("3-A bg 도 죽음", bg_done, 0);
        //   +10 fast 끝
        //   +60 slow_done=0 bg_done=0     ← bg 는 +40 에 끝났어야 하는데 죽었다

        t0        = $time;
        bg_done   = 1'b0;
        slow_done = 1'b0;
        $display("[3-B] 고친 예 : 격리 껍데기 안에서 disable fork");
        fork
            begin #40 bg_done = 1'b1; end
        join_none
        fork
            begin : iso_shell
                fork
                    #10 $display("  +%0d fast 끝", $time - t0);
                    begin #30 slow_done = 1'b1; end
                join_any
                disable fork;                            // iso_shell 의 자식(slow) 만
            end
        join
        #50;
        $display("  +%0d slow_done=%0d bg_done=%0d", $time - t0, slow_done, bg_done);
        check("3-B slow 죽음", slow_done, 0);
        check("3-B bg 살아남음", bg_done, 1);
        //   +10 fast 끝
        //   +60 slow_done=0 bg_done=1
    endtask


    //==========================================================================
    // 4. timeout : 작업과 타이머를 경주시킨다
    //
    //   실제 작업 자리에는 @(ev), wait(sig === 1), mbx.get(t) 처럼 "언제 끝날지 모르는"
    //   대기가 들어간다. 여기서는 #job_ns 로 흉내.
    //
    //   주의
    //     - 작업과 타이머가 같은 시각에 끝나면 누가 먼저인지 LRM 이 정하지 않는다.
    //       → timeout 은 정상 지연보다 충분히 크게 잡는다.
    //     - 결과는 task 지역 변수 to 에 모아 두었다가 마지막에 output 으로 넘긴다.
    //       (fork-join_any / join_none 블록 안에서 ref 인자를 참조하는 것은 LRM 13.5.2 상 금지,
    //        output 인자/지역 변수는 가능)
    //==========================================================================
    task automatic wait_job(input int job_ns, input int timeout_ns, output bit timed_out);
        bit to;
        to = 1'b0;
        fork
            begin                                        // 격리 껍데기
                fork
                    #(job_ns);                           // 작업
                    begin #(timeout_ns); to = 1'b1; end  // 타이머
                join_any
                disable fork;                            // 진 쪽을 정리
            end
        join
        timed_out = to;
    endtask

    task automatic sec4_timeout();
        time t0;
        bit  to;

        $display("[4] fork join_any 로 timeout");
        t0 = $time;
        wait_job(20, 50, to);
        $display("  +%0d 작업 20ns / timeout 50ns → timed_out=%0d", $time - t0, to);
        check("4 정상 timed_out", to, 0);
        check("4 정상 시각", int'($time - t0), 20);
        //   +20 작업 20ns / timeout 50ns → timed_out=0

        t0 = $time;
        wait_job(80, 50, to);
        $display("  +%0d 작업 80ns / timeout 50ns → timed_out=%0d", $time - t0, to);
        check("4 초과 timed_out", to, 1);
        check("4 초과 시각", int'($time - t0), 50);
        //   +50 작업 80ns / timeout 50ns → timed_out=1
    endtask


    //==========================================================================
    // 5. mailbox
    //
    //   선언/생성
    //     mailbox #(msg_txn) mbx;  mbx = new();   // unbounded (크기 무제한)
    //     mailbox #(msg_txn) mbx;  mbx = new(2);  // bounded : 2 개까지
    //     mailbox            mbx;                 // 타입 없음 : 아무거나 넣을 수 있다
    //       → 꺼낼 때 타입이 틀리면 "실행 중" 에러. #(T) 를 쓰면 컴파일 때 잡힌다. 항상 #(T).
    //
    //   메서드
    //     | 메서드        | 비었을/찼을 때   | 반환                             |
    //     |---------------|-----------------|----------------------------------|
    //     | put(t)        | 꽉 차면 block    | 없음 (task)                      |
    //     | get(t)        | 비면 block       | 없음 (task), 꺼내서 지운다          |
    //     | peek(t)       | 비면 block       | 없음 (task), 꺼내지 않고 복사만     |
    //     | try_put(t)    | 즉시 반환        | 성공 양수 / 꽉 참 0                 |
    //     | try_get(t)    | 즉시 반환        | 성공 양수 / 비었음 0 / 타입 틀림 음수 |
    //     | try_peek(t)   | 즉시 반환        | try_get 과 같음 (지우지 않음)        |
    //     | num()         | -               | 현재 개수                          |
    //
    //   mailbox 는 "핸들" 을 넘긴다. 객체를 복사하지 않는다 → 5-D 의 버그.
    //   new() 를 안 부른 mailbox 핸들에 put 하면 null 핸들 접근 에러.
    //==========================================================================
    task automatic sec5_mailbox();
        time               t0;
        mailbox #(msg_txn) mbx;
        msg_txn            t;
        msg_txn            t2;
        int                ok;
        int                sum;
        int                got_ids[$];

        //----------------------------------------------------------------------
        // 5-B bounded(2) : producer 는 쉬지 않고 5 개 put, consumer 는 10ns 마다 get
        //   → producer 가 consumer 속도에 묶인다 (back-pressure)
        //
        //   시각  mailbox 안     사건
        //   +0    [0]           put 0
        //   +0    [0 1]         put 1, put 2 는 block
        //   +5    [1] → [1 2]   get 0 → put 2 풀림, put 3 block
        //   +15   [2 3]         get 1 → put 3
        //   +25   [3 4]         get 2 → put 4 (producer 끝)
        //   +35   [4]           get 3
        //   +45   []            get 4, consumer 는 #10 뒤 +55 에 끝
        //----------------------------------------------------------------------
        $display("[5-B] bounded mailbox(2) : producer / consumer");
        mbx = new(2);
        t0  = $time;
        fork
            begin : producer
                msg_txn p;
                for (int i = 0; i < 5; i++) begin
                    p = new(i, 8'(10 + i));
                    mbx.put(p);
                    $display("  +%0d put id=%0d (num=%0d)", $time - t0, i, mbx.num());
                end
            end
            begin : consumer
                msg_txn c;
                #5;
                repeat (5) begin
                    mbx.get(c);
                    $display("  +%0d get %s", $time - t0, c.sprint());
                    got_ids.push_back(c.id);
                    #10;
                end
            end
        join
        for (int i = 0; i < 5; i++) check("5-B 순서", got_ids[i], i);
        check("5-B 끝 시각", int'($time - t0), 55);
        //   +0 put id=0 (num=1)
        //   +0 put id=1 (num=2)
        //   +5 get id=0 data=10
        //   +5 put id=2 (num=2)
        //   +15 get id=1 data=11
        //   +15 put id=3 (num=2)
        //   +25 get id=2 data=12
        //   +25 put id=4 (num=2)
        //   +35 get id=3 data=13
        //   +45 get id=4 data=14
        //   (같은 시각의 get / put 두 줄 순서는 시뮬레이터에 따라 바뀔 수 있다.
        //    꺼내는 "순서(id)" 는 FIFO 라 항상 0,1,2,3,4)

        //----------------------------------------------------------------------
        // 5-C try_* / peek / num : 기다리지 않는 버전 (bounded 1)
        //----------------------------------------------------------------------
        $display("[5-C] try_put / try_get / peek / try_peek");
        mbx = new(1);
        t   = new(100, 8'd1);
        ok  = mbx.try_put(t);   check("5-C try_put 성공", int'(ok > 0), 1);
        t   = new(101, 8'd2);
        ok  = mbx.try_put(t);   check("5-C try_put 꽉 참", ok, 0);       // 101 은 버려짐
        check("5-C num", mbx.num(), 1);
        mbx.peek(t2);           check("5-C peek id", t2.id, 100);
        check("5-C peek 후 num", mbx.num(), 1);                          // peek 는 지우지 않음
        ok  = mbx.try_get(t2);  check("5-C try_get 성공", int'(ok > 0), 1);
        check("5-C try_get id", t2.id, 100);
        ok  = mbx.try_get(t2);  check("5-C try_get 빔", ok, 0);
        ok  = mbx.try_peek(t2); check("5-C try_peek 빔", ok, 0);
        $display("  try_* 결과 확인 끝 (num=%0d)", mbx.num());               // num=0

        //----------------------------------------------------------------------
        // 5-D 핸들 공유 버그
        //   나쁜 예 : 객체 하나를 만들어 두고 값만 바꿔 가며 put
        //     → mailbox 에는 "같은 객체 핸들" 이 3 개 들어간다. 꺼내 보면 전부 마지막 값.
        //   고친 예 : put 할 때마다 new
        //----------------------------------------------------------------------
        $display("[5-D] 같은 객체를 재사용해 put 하는 버그");
        mbx = new();
        t   = new(0, 8'd0);
        for (int i = 0; i < 3; i++) begin
            t.id = i;                                    // 나쁜 예
            mbx.put(t);
        end
        sum = 0;
        repeat (3) begin mbx.get(t2); sum += t2.id; end
        $display("  bad  : 꺼낸 id 합 = %0d", sum);        // bad  : 꺼낸 id 합 = 6 (2+2+2)
        check("5-D bad", sum, 6);

        for (int i = 0; i < 3; i++) begin
            t = new(i, 8'd0);                            // 고친 예 : 매번 새 객체
            mbx.put(t);
        end
        sum = 0;
        repeat (3) begin mbx.get(t2); sum += t2.id; end
        $display("  good : 꺼낸 id 합 = %0d", sum);        // good : 꺼낸 id 합 = 3 (0+1+2)
        check("5-D good", sum, 3);
    endtask


    //==========================================================================
    // 6. semaphore : 공유 버스 상호 배제
    //
    //   bus_key = new(1)  : 열쇠 1 개 → 한 번에 한 master 만 버스 사용
    //   get(n)  : 열쇠 n 개를 받을 때까지 block
    //   put(n)  : 열쇠 n 개 반납 (받은 적 없어도 늘어난다! 개수 검사 없음)
    //   try_get : 즉시 반환. 성공 양수 / 실패 0
    //   대기열은 FIFO (LRM 15.3) → 먼저 기다린 master 가 먼저 받는다.
    //
    //   m0 / m1 / m2 가 +0 / +1 / +2 에 요청, 각자 10ns 사용
    //     시각   0    5    10   20   30
    //     m0     [====]-----|                 사용 0~10
    //     m1      대기......[=========]        사용 10~20
    //     m2       대기...........[=========]  사용 20~30
    //     try_get(+5) → 0 (m0 사용 중)
    //
    //   나쁜 예
    //     - get 후 예외 경로(return, disable) 에서 put 을 빠뜨림 → 이후 모두 deadlock
    //     - get(1) 한 번에 put(2) → 열쇠가 2 개가 되어 상호 배제가 깨진다
    //==========================================================================
    task automatic sec6_semaphore();
        time      t0;
        semaphore bus_key;
        int       in_use;
        int       max_use;
        int       order[$];
        int       ok;

        $display("[6] semaphore : 버스 하나를 master 셋이 나눠 씀");
        bus_key = new(1);
        in_use  = 0;
        max_use = 0;
        t0      = $time;
        for (int m = 0; m < 3; m++) begin
            fork
                automatic int id = m;                    // 2 절의 캡처 규칙
                begin
                    #(id);                               // 요청 순서 m0 → m1 → m2 고정
                    bus_key.get(1);
                    in_use++;
                    if (in_use > max_use) max_use = in_use;
                    order.push_back(id);
                    $display("  +%0d m%0d 버스 획득", $time - t0, id);
                    #10;
                    in_use--;
                    $display("  +%0d m%0d 버스 반납", $time - t0, id);
                    bus_key.put(1);
                end
            join_none
        end
        #5;
        ok = bus_key.try_get(1);
        $display("  +%0d try_get = %0d (m0 사용 중)", $time - t0, ok);
        check("6 try_get 실패", ok, 0);
        wait fork;
        $display("  +%0d 모두 끝, 동시 사용 최대 = %0d", $time - t0, max_use);
        check("6 상호 배제", max_use, 1);
        check("6 순서 [0]", order[0], 0);
        check("6 순서 [1]", order[1], 1);
        check("6 순서 [2]", order[2], 2);
        check("6 끝 시각", int'($time - t0), 30);
        //   +0 m0 버스 획득
        //   +5 try_get = 0 (m0 사용 중)
        //   +10 m0 버스 반납
        //   +10 m1 버스 획득
        //   +20 m1 버스 반납
        //   +20 m2 버스 획득
        //   +30 m2 버스 반납
        //   +30 모두 끝, 동시 사용 최대 = 1
    endtask


    //==========================================================================
    // 7. event
    //
    //   | 구문               | 의미                                               |
    //   |--------------------|----------------------------------------------------|
    //   | -> ev              | 지금(active 영역) 트리거                            |
    //   | ->> ev             | 이 time step 의 NBA 영역에서 트리거                  |
    //   | @(ev)              | 이후의 트리거를 기다림 (edge). 이미 지난 트리거는 못 봄 |
    //   | wait(ev.triggered) | 이 time step 에 트리거됐으면 바로 통과 (level)        |
    //
    //   나쁜 예 (race) :
    //       fork  #10 -> ev;   #10 @(ev);  join
    //       → 같은 시각에 트리거가 먼저 돌면 @(ev) 는 영원히 기다린다. 시뮬레이터마다 다름.
    //   고친 예 : 기다리는 쪽을 wait(ev.triggered) 로 (7-C), 또는 트리거를 ->> 로 (7-D)
    //
    //   ev.triggered 는 그 time step 이 끝나면 다시 0 → "이미 끝났나?" 를 나중에 묻는
    //   용도로는 쓸 수 없다. 그럴 땐 bit done 플래그 + wait(done) 을 쓴다.
    //==========================================================================
    task automatic sec7_event();
        time t0;
        bit  hit;

        // 7-A 기본 : 먼저 기다리고, 나중에 트리거
        t0 = $time;
        $display("[7-A] -> 와 @");
        fork
            begin @(ev_a); $display("  +%0d @(ev_a) 깨어남", $time - t0); end
            begin #10 -> ev_a; end
        join
        check("7-A 시각", int'($time - t0), 10);
        //   +10 @(ev_a) 깨어남

        // 7-B 놓침 : 트리거(+10) 가 지난 뒤(+15) 에 @ 를 시작 → timeout 20ns 로 탈출
        //   안쪽 disable fork 는 이 begin 의 자식만 죽인다 (begin 자체가 격리 껍데기 역할)
        t0  = $time;
        hit = 1'b0;
        $display("[7-B] 트리거가 지난 뒤 @ → 놓침");
        fork
            begin #10 -> ev_b; end
            begin
                #15;
                fork
                    begin @(ev_b); hit = 1'b1; end
                    #20;
                join_any
                disable fork;
            end
        join
        $display("  +%0d hit=%0d (timeout 으로 빠져나옴)", $time - t0, hit);
        check("7-B 놓침", hit, 0);
        //   +35 hit=0 (timeout 으로 빠져나옴)

        // 7-C 같은 시각 : wait(ev.triggered) 는 누가 먼저 돌든 잡는다
        t0  = $time;
        hit = 1'b0;
        $display("[7-C] 같은 시각 트리거 + wait(ev.triggered)");
        fork
            begin #10 -> ev_c; end
            begin
                #10;
                fork
                    begin wait (ev_c.triggered); hit = 1'b1; end
                    #20;
                join_any
                disable fork;
            end
        join
        $display("  +%0d hit=%0d", $time - t0, hit);
        check("7-C 잡음", hit, 1);
        //   +10 hit=1

        // 7-D 같은 시각 : ->> 는 NBA 영역에서 트리거 → active 영역의 @ 가 먼저 걸린다
        t0  = $time;
        hit = 1'b0;
        $display("[7-D] 같은 시각 ->> + @");
        fork
            begin #10 ->> ev_d; end
            begin
                #10;
                fork
                    begin @(ev_d); hit = 1'b1; end
                    #20;
                join_any
                disable fork;
            end
        join
        $display("  +%0d hit=%0d", $time - t0, hit);
        check("7-D 잡음", hit, 1);
        //   +10 hit=1
    endtask


    //==========================================================================
    // 8. 종합 : generator → mailbox → driver, done 이벤트 + timeout
    //
    //   - gen.run 은 끝나지만 drv.run 은 forever → join_none 으로 띄운다.
    //   - 메인은 "done 이벤트 vs timeout" 을 격리 껍데기 안에서 경주시킨다.
    //     껍데기 덕분에 disable fork 가 gen/drv 를 건드리지 않는다.
    //   - 테스트가 끝나면 disable fork 로 driver 를 정리한다 (남은 자식이 이것뿐임을 확인한 뒤).
    //     정리하지 않고 나중에 wait fork 를 부르면 forever driver 때문에 영원히 멈춘다.
    //
    //   drv 는 +0 에 0 번을 받고 10ns 씩 처리 → 8 번째가 +80 에 끝나 done_ev
    //   data = 3*i + 1 → 합 = 1+4+7+10+13+16+19+22 = 92
    //==========================================================================
    task automatic sec8_mini_env();
        time               t0;
        mailbox #(msg_txn) mbx;
        msg_gen            gen;
        msg_drv            drv;
        bit                to;

        $display("[8] gen → mailbox → drv + done 이벤트 + timeout");
        mbx = new(2);
        gen = new(mbx, N_TXN);
        drv = new(mbx, N_TXN);
        t0  = $time;
        to  = 1'b0;

        fork
            gen.run();
            drv.run();
        join_none

        fork
            begin                                        // 격리 껍데기
                fork
                    @(drv.done_ev);                      // 메인이 +0 부터 기다리므로 놓치지 않음
                    begin #1000; to = 1'b1; end
                join_any
                disable fork;
            end
        join
        $display("  +%0d timed_out=%0d got=%0d sum=%0d", $time - t0, to, drv.got_cnt, drv.sum);
        check("8 timeout 없음", to, 0);
        check("8 끝 시각", int'($time - t0), 80);
        check("8 개수", drv.got_cnt, N_TXN);
        check("8 합", drv.sum, 92);
        //   +80 timed_out=0 got=8 sum=92

        disable fork;                                    // forever driver 정리
    endtask


    //==========================================================================
    // 메인
    //==========================================================================
    initial begin
        $display("==== ex4_5 시작 ====");
        sec1_fork_join();
        sec2_loop_capture();
        sec3_disable_fork();
        sec4_timeout();
        sec5_mailbox();
        sec6_semaphore();
        sec7_event();
        sec8_mini_env();

        // 검사 개수 : 1절 4 + 2절 4 + 3절 4 + 4절 4 + 5절 17 + 6절 6 + 7절 4 + 8절 4 = 47
        if (err_cnt == 0) $display("[ex4_5] PASS  checks=%0d", chk_cnt);   // [ex4_5] PASS  checks=47
        else              $display("[ex4_5] FAIL  errors=%0d checks=%0d", err_cnt, chk_cnt);
        $finish;
    end

    //==========================================================================
    // watchdog : deadlock(열쇠 미반납, 놓친 event 등) 이 나도 시뮬이 끝나게
    //==========================================================================
    initial begin
        #10us;
        $display("[ex4_5] TIMEOUT");
        $finish;
    end

endmodule
