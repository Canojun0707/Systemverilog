//==============================================================================
// 파일 : 3_8_file_io_systasks.sv
// 주제 : [Lv.3 / 3-8] 파일 입출력과 시스템 태스크
// 실행 : xrun -sv 3_8_file_io_systasks.sv -top ex3_8 +SEED=7 +TEST=smoke +VERBOSE
//        (xsim) xvlog -sv 3_8_file_io_systasks.sv; xelab ex3_8 -s ex3_8;
//               xsim ex3_8 -R -testplusarg SEED=7 -testplusarg TEST=smoke -testplusarg VERBOSE
//------------------------------------------------------------------------------
// 핵심 요약
//   - 파일 : fd = $fopen(name, "w"/"r"/"a") → $fdisplay/$fwrite/$fscanf/$fgets → $fclose(fd)
//            fd == 0 이면 열기 실패. 쓰고 나서 다시 읽으려면 먼저 $fclose (버퍼 flush).
//   - 메모리 : $readmemh/$readmemb 로 배열 초기화, $writememh 로 배열 내용 덤프.
//   - 문자열 : $sformatf 가 가장 많이 쓰인다 (파일 이름, 로그 메시지, 비교용 문자열).
//   - 실행 인자 : $value$plusargs("SEED=%d", v), $test$plusargs("VERBOSE")
//   - 시간 : $time(정수, 반올림) / $realtime(실수) / $timeformat 으로 %t 형식 지정
//   - 심각도 : $info < $warning < $error (계속 진행) < $fatal (즉시 종료)
//   - 난수 : $random 은 signed (나쁜 예 : $random % 10 은 음수가 나온다).
//            $urandom / $urandom_range(max, min) 을 쓰고, seed 는 실행 옵션으로 준다.
//   - 비트 검사 : $countones, $onehot, $onehot0, $isunknown (assertion 에서 자주 씀)
//   - 이 예제는 자기가 파일을 먼저 만들고 다시 읽는다 → 외부 파일 없이 혼자 돈다.
//     실행 디렉터리에 ex3_8_*.txt / *.hex / ex3_8.vcd 가 생긴다.
//==============================================================================
`timescale 1ns/1ps


//------------------------------------------------------------------------------
// 1. $fopen 모드와 반환값
//
//    | 모드 | 의미                          | 파일 없을 때   |
//    |------|-------------------------------|----------------|
//    | "r"  | 읽기                          | 실패 (fd = 0)  |
//    | "w"  | 쓰기, 기존 내용 지움           | 새로 만듦      |
//    | "a"  | 뒤에 덧붙이기                  | 새로 만듦      |
//    | "r+" | 읽기+쓰기                      | 실패           |
//
//    반환값 두 종류
//      fd  = $fopen(name, mode) : file descriptor. MSB(bit 31) = 1. 파일 하나만 가리킴.
//      mcd = $fopen(name)       : multi-channel descriptor (모드 없이 열면). MSB = 0.
//            비트 하나 = 채널 하나. bit 0 은 항상 stdout → $fdisplay(mcd | 1, ...) 은
//            파일과 화면에 동시에 출력. (fd 는 OR 로 묶을 수 없다)
//
//    | 출력 태스크  | 줄바꿈 | 비고                               |
//    |--------------|--------|------------------------------------|
//    | $fdisplay    | 있음   | $display 의 파일 버전              |
//    | $fwrite      | 없음   | 한 줄을 여러 번에 나눠 쓸 때        |
//    | $fstrobe     | 있음   | 그 시간대 끝에 (NBA 갱신 후) 값    |
//    | $fmonitor    | 있음   | 값 바뀔 때마다                     |
//
//    | 입력 함수            | 반환                                   |
//    |----------------------|----------------------------------------|
//    | $fscanf(fd, fmt,...) | 읽은 항목 수, 파일 끝이면 -1 (EOF)     |
//    | $fgets(str, fd)      | 읽은 글자 수 (줄바꿈 포함), 끝이면 0   |
//    | $sscanf(str, fmt,...)| $fscanf 와 같고 입력이 문자열          |
//    | $feof(fd)            | 끝을 "지나서 읽으려 한 뒤" 에 0 이 아님|
//
//    나쁜 예 : while (!$feof(fd)) begin $fscanf(...); 처리; end
//      → 마지막 줄을 읽은 직후에는 아직 EOF 가 아니다. 한 번 더 돌면서 $fscanf 가 실패하고
//        이전 값으로 "유령 한 줄" 을 처리한다. 반드시 $fscanf 의 반환값으로 판단한다.
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 2. 덤프 예제용 아주 작은 DUT : 8비트 카운터
//------------------------------------------------------------------------------
module cnt8 (
    input  logic       iCLK,
    input  logic       iRST_N,
    output logic [7:0] oCNT
);
    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) oCNT <= '0;
        else         oCNT <= oCNT + 8'd1;
    end
endmodule


//------------------------------------------------------------------------------
// 3. 예제 TB
//------------------------------------------------------------------------------
module ex3_8;

    //==========================================================================
    // 3-1. 선언 (모두 모듈 레벨 — initial 안에서 초기화 선언을 하지 않는다)
    //==========================================================================
    localparam string VEC_FILE  = "ex3_8_vec.txt";
    localparam string CFG_FILE  = "ex3_8_cfg.txt";
    localparam string LOG_FILE  = "ex3_8_log.txt";
    localparam string MEMW_FILE = "ex3_8_mem_w.hex";
    localparam string MEMH_FILE = "ex3_8_mem_h.hex";
    localparam string MEMS_FILE = "ex3_8_mem_s.hex";
    localparam int    NVEC      = 8;

    int          err_cnt = 0;
    int          chk_cnt = 0;

    int          fd;
    int          mcd;
    int          n;

    logic [15:0] mem_w [0:7];           // $writememh 원본
    logic [15:0] mem_r [0:7];           // $readmemh 로 다시 읽은 것
    logic [7:0]  mem_h [0:15];          // @주소 가 들어간 sparse 초기화 파일
    logic [7:0]  mem_s [0:15];          // start/end 주소를 준 $readmemh

    string       cfg   [string];        // 설정 파일 key → value (3-3 의 연관 배열)

    int          seed_arg;
    string       test_name;
    bit          verbose;

    integer      s1;                    // $random(seed) 의 seed 는 inout 변수 (integer 로)
    int          r1 [3];
    int          r2 [3];

    logic        clk = 1'b0;
    logic        rst_n;
    logic [7:0]  cnt;

    //==========================================================================
    // 3-2. 체크 헬퍼
    //==========================================================================
    function automatic void chk_i(string tag, longint got, longint expv);
        chk_cnt++;
        if (got !== expv) begin
            err_cnt++;
            $display("  ERROR %s : got=%0d exp=%0d", tag, got, expv);
        end else begin
            $display("  %s = %0d", tag, got);
        end
    endfunction

    function automatic void chk_s(string tag, string got, string expv);
        chk_cnt++;
        if (got != expv) begin
            err_cnt++;
            $display("  ERROR %s : got=\"%s\" exp=\"%s\"", tag, got, expv);
        end else begin
            $display("  %s = \"%s\"", tag, got);
        end
    endfunction

    //==========================================================================
    // 3-3. DUT (덤프 예제용)
    //==========================================================================
    cnt8 dut (
    /*  input   */  .iCLK   (clk  ),
    /*  input   */  .iRST_N (rst_n),
    /*  output  */  .oCNT   (cnt  )
    );

    always #5 clk = ~clk;

    //==========================================================================
    // 4. $value$plusargs / $test$plusargs
    //   - 실행할 때 +NAME=값 으로 넘긴 인자를 읽는다. 다시 컴파일할 필요 없음.
    //   - 반환값 : 찾으면 1, 없으면 0 → 없을 때 기본값을 꼭 정한다.
    //   - 형식 : %d %h %b %o %s %f (%s 는 string 변수로)
    //   나쁜 예 : $test$plusargs("VERB") 도 +VERBOSE 와 맞는다 (접두어 일치!).
    //             이름이 서로 접두어가 되지 않게 짓는다 (+DBG 와 +DBG_LVL 같은 조합 피하기).
    //==========================================================================
    task automatic demo_plusargs();
        $display("--- 4. plusargs ---");
        if (!$value$plusargs("SEED=%d", seed_arg)) seed_arg = 1;
        if (!$value$plusargs("TEST=%s", test_name)) test_name = "default";
        verbose = $test$plusargs("VERBOSE");
        $display("  SEED=%0d TEST=%s VERBOSE=%0d", seed_arg, test_name, verbose);
        //  인자 없이 실행  : SEED=1 TEST=default VERBOSE=0
        //  헤더의 명령으로 : SEED=7 TEST=smoke VERBOSE=1
    endtask

    //==========================================================================
    // 5. $time / $realtime / $timeformat
    //   - $time     : 64비트 정수, "이 모듈의 timescale 단위" 로 반올림
    //   - $realtime : 실수, 단위는 같지만 소수점 유지
    //   - $stime    : $time 의 하위 32비트
    //   - $timeformat(단위지수, 소수자리, 접미어, 최소폭) : %t 출력 형식. 시뮬레이션 전체에 적용.
    //   나쁜 예 : timescale 이 1ns 인 모듈에서 #1.5 후 $time 을 찍고 "1.5ns" 를 기대 → 2 가 나온다.
    //   주의 : 같은 시각이라도 timescale 이 다른 모듈에서 $time 을 부르면 숫자가 다르다.
    //          → 로그에는 %t 를 쓴다 ($timeformat 하나로 전부 같은 단위로 맞춰짐).
    //==========================================================================
    task automatic demo_time();
        $display("--- 5. time ---");
        #1.5;                                                   // 시각 0 → 1.5ns (1500ps)
        chk_i("$time", $time, 2);                               // 1.5 → 반올림 2
        chk_s("$realtime", $sformatf("%0.1f", $realtime), "1.5");
        $timeformat(-9, 3, " ns", 0);                           // ns 단위, 소수 3자리
        chk_s("%t realtime", $sformatf("%0t", $realtime), "1.500 ns");
        $timeformat(-12, 0, " ps", 0);                          // ps 단위, 소수 없음
        chk_s("%t realtime(ps)", $sformatf("%0t", $realtime), "1500 ps");
        $timeformat(-9, 1, " ns", 10);                          // 이후 로그 형식 (폭 10, 오른쪽 정렬)
        $display("  %t : 폭 10 으로 오른쪽 정렬", $realtime);   // "  " + "    1.5 ns" (접미어 포함 10 글자)
    endtask

    //==========================================================================
    // 6. $sformatf — 형식 지정자 정리
    //   | 지정자 | 의미                          | 예                         |
    //   |--------|-------------------------------|----------------------------|
    //   | %d     | 10진, 변수 폭의 최대 자릿수로 패딩 | 8'd5 → "  5" (255 → 3칸)   |
    //   | %0d    | 패딩 없음                     | "5"                        |
    //   | %h %x  | 16진, 폭만큼 0 채움           | 8'h0f → "0f"               |
    //   | %b %o  | 2진, 8진                      |                            |
    //   | %Nd    | 최소 N 칸 오른쪽 정렬         | %5d 42 → "   42"           |
    //   | %c %s  | 문자, 문자열                  |                            |
    //   | %f %e  | 실수 (%0.3f : 소수 3자리)     |                            |
    //   | %t     | 시간 ($timeformat 따름)       |                            |
    //   | %m     | 현재 계층 이름 (인자 없음)    | 로그에 "어디서" 를 남길 때 |
    //   | %p     | 배열·struct 통째 (모양은 툴마다 다름) |                    |
    //   $sformat(s, fmt, ...) 은 같은 일을 하는 task 형태 (결과를 첫 인자로).
    //==========================================================================
    task automatic demo_fmt();
        string s;
        $display("--- 6. sformatf ---");
        chk_s("%08h",   $sformatf("%08h", 32'hBEEF),         "0000beef");
        chk_s("%h",     $sformatf("%h", 8'h0F),              "0f");
        chk_s("%0h",    $sformatf("%0h", 8'h0F),             "f");
        chk_s("%d 8b",  $sformatf("%d", 8'd5),               "  5");     // 8비트 → 3칸
        chk_s("%0d",    $sformatf("%0d", 8'd5),              "5");
        chk_s("%5d",    $sformatf("%5d|", 42),               "   42|");
        chk_s("%0d neg",$sformatf("%0d", -5),                "-5");
        chk_s("%b",     $sformatf("%b", 4'b1010),            "1010");
        chk_s("%0b",    $sformatf("%0b", 8'b0000_0101),      "101");
        chk_s("%o",     $sformatf("%o", 6'o17),              "17");
        chk_s("%c",     $sformatf("%c", 8'h41),              "A");
        chk_s("%0.3f",  $sformatf("%0.3f", 3.14159),         "3.142");
        chk_s("%h x",   $sformatf("%h", 8'bxxxx_0011),       "x3");      // 니블 단위로 x 표시
        chk_s("file",   $sformatf("ex3_8_ch%0d.txt", 3),     "ex3_8_ch3.txt");
        $sformat(s, "%0d-%0d", 1, 2);
        chk_s("$sformat", s, "1-2");
        // string → 숫자 (plusarg 를 %s 로 받았을 때 등). 메서드는 string "변수" 에만 쓸 수 있다
        //   나쁜 예 : "42".atoi()  → 리터럴은 string 객체가 아니라 컴파일 에러 (툴에 따라)
        s = "42";
        chk_i("atoi",   s.atoi(),   42);
        s = "1f";
        chk_i("atohex", s.atohex(), 31);
        $display("  %%m = %m");                              // 계층 이름 (예 : ex3_8.demo_fmt), 툴마다 표기 차이
    endtask

    //==========================================================================
    // 7. 텍스트 파일 쓰기 → 읽기
    //   (a) 숫자 벡터 파일 : $fdisplay 로 "addr data" 쓰고 $fscanf 로 읽기
    //   (b) 설정 파일      : 주석·빈 줄 포함. $fgets 로 한 줄씩 읽고 $sscanf 로 나누기
    //   (c) MCD 로 화면 + 로그 파일 동시 출력
    //==========================================================================
    task automatic write_vec_file();
        fd = $fopen(VEC_FILE, "w");
        if (fd == 0) $fatal(1, "cannot open %s", VEC_FILE);
        for (int i = 0; i < NVEC; i++)
            $fdisplay(fd, "%h %h", 8'(i * 4), 16'(16'h1000 + i * 16'h0111));
        $fclose(fd);
        // 파일 내용 :  00 1000 / 04 1111 / 08 1222 / ... / 1c 1777  (8 줄)
    endtask

    task automatic read_vec_file();
        logic [7:0]  a;
        logic [15:0] d;
        int          cnt_rd  = 0;
        int          bad     = 0;
        int          sum     = 0;

        fd = $fopen(VEC_FILE, "r");
        if (fd == 0) $fatal(1, "cannot open %s", VEC_FILE);
        forever begin
            n = $fscanf(fd, "%h %h", a, d);                     // 공백·줄바꿈은 알아서 건너뜀
            if (n != 2) break;                                  // 끝이면 -1, 형식이 틀리면 0/1
            if (a !== 8'(cnt_rd * 4) || d !== 16'(16'h1000 + cnt_rd * 16'h0111)) bad++;
            sum += d;
            cnt_rd++;
        end
        chk_i("vec 줄 수", cnt_rd, NVEC);                       // 8
        chk_i("vec 불일치", bad, 0);                            // 0
        chk_i("vec data 합", sum, 40412);                       // 0x1000*8 + 0x111*28 = 40412
        chk_i("$feof", ($feof(fd) != 0), 1);                    // 끝을 지나 읽으려 했으므로 1
        $fclose(fd);
    endtask

    task automatic write_cfg_file();
        fd = $fopen(CFG_FILE, "w");
        if (fd == 0) $fatal(1, "cannot open %s", CFG_FILE);
        $fdisplay(fd, "# ex3_8 config (generated)");
        $fdisplay(fd, "DEPTH 16");
        $fdisplay(fd, "WIDTH 8");
        $fdisplay(fd, "");                                      // 빈 줄
        $fwrite  (fd, "MODE ");                                 // $fwrite : 줄바꿈 없음
        $fwrite  (fd, "burst\n");                               //   → 두 번 써서 "MODE burst" 한 줄
        $fdisplay(fd, "# end");
        $fclose(fd);
    endtask

    task automatic read_cfg_file();
        string line;
        string key;
        string val;
        int    nline = 0;

        fd = $fopen(CFG_FILE, "r");
        if (fd == 0) $fatal(1, "cannot open %s", CFG_FILE);
        while ($fgets(line, fd) != 0) begin                     // 0 = 더 읽을 게 없음
            nline++;
            // line 끝에는 "\n" 이 붙어 있다. 첫 글자로 주석/빈 줄 거르기
            if (line.len() == 0)       continue;
            if (line.getc(0) == "#")   continue;
            if (line.getc(0) == "\n")  continue;
            if ($sscanf(line, "%s %s", key, val) == 2) cfg[key] = val;
        end
        $fclose(fd);
        chk_i("cfg 전체 줄 수", nline, 6);                      // 주석 2 + 설정 3 + 빈 줄 1
        chk_i("cfg 항목 수", cfg.num(), 3);                     // DEPTH, WIDTH, MODE
        chk_i("DEPTH", cfg["DEPTH"].atoi(), 16);                // 16
        chk_s("MODE", cfg["MODE"], "burst");
    endtask

    task automatic demo_mcd();
        mcd = $fopen(LOG_FILE);                                 // 모드 없음 → MCD
        if (mcd == 0) $fatal(1, "cannot open %s", LOG_FILE);
        $fdisplay(mcd | 1, "  [mcd] 이 줄은 화면과 %s 에 동시에 기록된다", LOG_FILE);
        $fdisplay(mcd, "  [mcd] 이 줄은 파일에만");
        $fclose(mcd);
        chk_i("MCD bit31", mcd[31], 0);                         // MCD 는 MSB 0 (fd 는 1)
        fd = $fopen("ex3_8_no_such_file.txt", "r");             // 없는 파일 읽기 → 0
        chk_i("없는 파일 fd", fd, 0);
        //  실패 이유는 $ferror(fd, str) 로 문자열을 얻을 수 있다 (툴마다 메시지 다름)
    endtask

    //==========================================================================
    // 8. $readmemh / $writememh
    //   - 파일 형식 : 공백/줄바꿈으로 구분된 16진 값. // 와 /* */ 주석 허용.
    //                 @주소 를 만나면 그 주소부터 이어서 채운다.
    //   - $readmemh(file, mem)            : mem 의 첫 주소부터
    //     $readmemh(file, mem, start, end): start~end 구간만
    //   - 파일에 없는 주소는 "그대로" 둔다 → logic 배열이면 x 로 남는다 ($isunknown 으로 확인).
    //   - $readmemb 는 2진 형식.
    //   - $writememh(file, mem) : 배열 → 파일. 형식(주소 주석 포함 여부)은 툴마다 조금 다르지만
    //     $readmemh 로는 항상 다시 읽힌다.
    //   RTL 관점 : FPGA 툴(Vivado 등)은 ROM/BRAM 초기값으로 initial $readmemh 를 합성해 준다.
    //             ASIC 에서는 의미 없음. 팀 규칙(RTL 에 initial 금지)과 충돌하면 예외로 문서화할 것.
    //==========================================================================
    task automatic demo_mem();
        int same = 0;

        $display("--- 8. readmemh / writememh ---");
        // (a) writememh → readmemh 왕복
        foreach (mem_w[i]) mem_w[i] = 16'(16'hA000 + i * 16'h0101);   // a000 a101 ... a707
        $writememh(MEMW_FILE, mem_w);
        $readmemh(MEMW_FILE, mem_r);
        foreach (mem_r[i]) if (mem_r[i] === mem_w[i]) same++;
        chk_i("왕복 일치 수", same, 8);                         // 8
        chk_s("mem_r[7]", $sformatf("%h", mem_r[7]), "a707");

        // (b) @주소 가 있는 sparse 초기화 파일을 TB 가 직접 만든다
        fd = $fopen(MEMH_FILE, "w");
        if (fd == 0) $fatal(1, "cannot open %s", MEMH_FILE);
        $fdisplay(fd, "// sparse init (generated by ex3_8)");
        $fdisplay(fd, "@2");
        $fdisplay(fd, "aa");
        $fdisplay(fd, "bb");
        $fdisplay(fd, "@8");
        $fdisplay(fd, "cc");
        $fclose(fd);
        $readmemh(MEMH_FILE, mem_h);
        chk_s("mem_h[2]", $sformatf("%h", mem_h[2]), "aa");
        chk_s("mem_h[3]", $sformatf("%h", mem_h[3]), "bb");
        chk_s("mem_h[8]", $sformatf("%h", mem_h[8]), "cc");
        chk_i("mem_h[0] unknown", $isunknown(mem_h[0]), 1);    // 파일에 없음 → x 그대로
        chk_i("mem_h[4] unknown", $isunknown(mem_h[4]), 1);

        // (c) start/end 지정 : 파일의 첫 값이 mem_s[4] 로
        fd = $fopen(MEMS_FILE, "w");
        if (fd == 0) $fatal(1, "cannot open %s", MEMS_FILE);
        $fdisplay(fd, "11 22 33 44");                           // 한 줄에 여러 값도 된다
        $fclose(fd);
        $readmemh(MEMS_FILE, mem_s, 4, 7);
        chk_s("mem_s[4..7]", $sformatf("%h %h %h %h", mem_s[4], mem_s[5], mem_s[6], mem_s[7]),
              "11 22 33 44");
        chk_i("mem_s[3] unknown", $isunknown(mem_s[3]), 1);
    endtask

    //==========================================================================
    // 9. 비트 검사 함수
    //   | 함수            | 의미                                 | x/z 처리               |
    //   |-----------------|--------------------------------------|------------------------|
    //   | $countones(v)   | 1 인 비트 수                         | x/z 는 세지 않음       |
    //   | $onehot(v)      | 정확히 1 비트만 1                    |                        |
    //   | $onehot0(v)     | 1 인 비트가 0 개 또는 1 개           |                        |
    //   | $isunknown(v)   | x 나 z 가 하나라도 있으면 1          |                        |
    //   | $clog2(v)       | ceil(log2(v)) : 주소 폭 계산         | 상수식이면 합성 가능   |
    //   | $bits(v)        | 비트 수                              | 상수                   |
    //   - $onehot/$onehot0 은 FSM one-hot 상태, grant 신호 assertion 에 쓴다.
    //       예 : assert property (@(posedge clk) $onehot0(grant));
    //   - $isunknown 은 시뮬 전용 개념 (하드웨어엔 x 가 없다). 출력 x 검사 체커에 쓴다.
    //   - (SV-2012) $countbits(v, '1, 'x) 처럼 특정 값의 비트를 세는 함수도 있다.
    //==========================================================================
    task automatic demo_bitfunc();
        $display("--- 9. bit functions ---");
        chk_i("$countones(1011_0010)", $countones(8'b1011_0010), 4);
        chk_i("$countones(1x1z)",      $countones(4'b1x1z),      2);   // x, z 는 제외
        chk_i("$onehot(0100)",         $onehot(4'b0100),         1);
        chk_i("$onehot(0110)",         $onehot(4'b0110),         0);
        chk_i("$onehot(0000)",         $onehot(4'b0000),         0);
        chk_i("$onehot0(0000)",        $onehot0(4'b0000),        1);
        chk_i("$isunknown(10x1)",      $isunknown(4'b10x1),      1);
        chk_i("$isunknown(z000)",      $isunknown(4'bz000),      1);
        chk_i("$isunknown(1011)",      $isunknown(4'b1011),      0);
        chk_i("$clog2(9)",             $clog2(9),                4);
        chk_i("$clog2(8)",             $clog2(8),                3);
        chk_i("$bits(mem_w[0])",       $bits(mem_w[0]),          16);
    endtask

    //==========================================================================
    // 10. 난수 : $random vs $urandom vs $urandom_range
    //   | 함수                     | 결과            | seed                              |
    //   |--------------------------|-----------------|-----------------------------------|
    //   | $random / $random(s)     | 32비트 signed   | s 는 inout 변수 (호출마다 갱신)    |
    //   | $urandom / $urandom(s)   | 32비트 unsigned | 스레드(프로세스)별 RNG             |
    //   | $urandom_range(max, min) | [min, max]      | max<min 이면 자동으로 바꿔 줌     |
    //   - 실제 TB 는 seed 를 실행 옵션으로 준다 : xrun -svseed 7 (또는 random),  xsim -sv_seed 7
    //     실패하면 로그의 seed 로 똑같이 재현한다 → seed 를 반드시 로그에 찍을 것.
    //   - $urandom 계열은 SV random stability 를 따른다 : 다른 initial/스레드를 추가해도
    //     기존 스레드의 수열이 덜 흔들린다. $random 은 전역 하나라 코드 변경에 민감.
    //   나쁜 예 : idx = $random % 10;   → -9 ~ 9 (signed 나머지). 배열 인덱스로 쓰면 범위 밖.
    //   좋은 예 : idx = $urandom_range(9, 0);  또는 $urandom % 10
    //==========================================================================
    task automatic demo_random();
        int neg = 0;
        int oor = 0;
        int v;
        int vmin = 100;
        int vmax = -1;
        int u1, u2, w1, w2;

        $display("--- 10. random ---");
        // (a) 같은 seed → 같은 수열 (값 자체는 알고리즘에 따라 정해짐)
        s1 = 5;
        foreach (r1[i]) r1[i] = $random(s1);
        s1 = 5;
        foreach (r2[i]) r2[i] = $random(s1);
        chk_i("$random 재현", (r1 == r2), 1);                   // 1
        $display("  $random(5) x3 = %0d %0d %0d", r1[0], r1[1], r1[2]);   // 값은 알고리즘이 정함

        // (b) $random % 10 은 음수가 나온다
        repeat (100) if (($random % 10) < 0) neg++;
        $display("  $random %% 10 음수 개수 / 100 = %0d  (seed 에 따라 다름, 대략 절반)", neg);

        // (c) $urandom_range 범위 : 1000 번 뽑아 [3,7] 밖이 0 개인지
        repeat (1000) begin
            v = $urandom_range(7, 3);
            if (v < 3 || v > 7) oor++;
            if (v < vmin) vmin = v;
            if (v > vmax) vmax = v;
        end
        chk_i("urandom_range 범위 밖", oor, 0);                 // 0
        $display("  관측 min/max = %0d/%0d  (거의 항상 3/7)", vmin, vmax);
        v = $urandom_range(3, 7);                               // 인자 순서 바뀜 → 그래도 [3,7]
        chk_i("인자 반대 범위 OK", (v >= 3 && v <= 7), 1);

        // (d) $urandom(seed) 는 현재 스레드 RNG 를 seed 로 다시 맞춘다 → 이후 수열 재현
        u1 = $urandom(seed_arg);
        u2 = $urandom;
        w1 = $urandom(seed_arg);
        w2 = $urandom;
        $display("  $urandom(seed) 재현 : %0d  (LRM 상 1 기대, 참고 출력)", (u1 == w1 && u2 == w2));
    endtask

    //==========================================================================
    // 11. 심각도 태스크와 종료
    //   | 태스크               | 진행   | 용도                                      |
    //   |----------------------|--------|-------------------------------------------|
    //   | $info(fmt, ...)      | 계속   | 참고 메시지                               |
    //   | $warning(fmt, ...)   | 계속   | 이상하지만 치명적이지 않음                |
    //   | $error(fmt, ...)     | 계속   | 검사 실패. 툴이 에러 개수를 센다          |
    //   | $fatal(n, fmt, ...)  | 종료   | 더 진행할 의미 없음 (파일 못 엶, 설정 오류)|
    //   - 출력에 시각·파일·줄 번호가 자동으로 붙는다 ($display 보다 디버그가 쉬움). 형식은 툴마다 다름.
    //   - 회귀 스크립트는 로그에서 "Error"/"Fatal" 을 찾는 경우가 많다 → 데모 에러는 옵션으로만.
    //   - $fatal 의 첫 인자 n 은 $finish(n) 과 같다 (0: 조용히, 1: 시각·위치, 2: + 메모리/CPU 통계).
    //   - UVM 에서는 `uvm_info / `uvm_error / `uvm_fatal 로 대체 (Lv.5).
    //
    //   $stop vs $finish
    //     $finish : 시뮬레이션 종료. 배치(회귀) 실행의 정상 끝.
    //     $stop   : 일시 정지. GUI/대화형에서 그 자리에서 파형·값을 보며 디버그 → 이어서 run.
    //               배치 실행에서는 툴에 따라 입력을 기다리며 멈추거나 종료한다 → 회귀에는 쓰지 않는다.
    //==========================================================================
    task automatic demo_severity();
        $display("--- 11. severity ---");
        $info("info 예시 : TEST=%s", test_name);
        $warning("warning 예시 : 계속 진행한다");
        if ($test$plusargs("ERR_DEMO"))   $error("error 예시 (+ERR_DEMO) : 계속 진행한다");
        if ($test$plusargs("FATAL_DEMO")) $fatal(1, "fatal 예시 (+FATAL_DEMO) : 여기서 끝, PASS 줄 없음");
    endtask

    //==========================================================================
    // 12. 파형 덤프 제어 (VCD)
    //   $dumpfile(name)       : 파일 이름 (첫 $dumpvars 전에)
    //   $dumpvars(level, 대상) : level 0 = 아래 계층 전부, 1 = 그 모듈 신호만. 대상은 모듈 또는 신호
    //   $dumpoff / $dumpon    : 기록 끄기/켜기 (긴 초기화·idle 구간을 빼서 파일 크기 절약)
    //   $dumpflush            : 버퍼를 파일에 지금 쓰기 (시뮬이 죽어도 여기까지는 남음)
    //   $dumplimit(bytes)     : 파일 크기 상한
    //   - string, queue, 연관 배열, class 는 VCD 에 들어가지 않는다 → 신호만 골라서 덤프.
    //   - 툴 고유 파형(xrun 의 SHM, xsim 의 WDB) 이 더 빠르고 SV 타입도 보인다.
    //     VCD 는 툴 상관없이 열리는 공통 형식이라 남겨 둔다.
    //==========================================================================
    initial begin
        $dumpfile("ex3_8.vcd");
        $dumpvars(0, clk, rst_n, cnt);
    end

    //==========================================================================
    // 13. 메인 시퀀스
    //==========================================================================
    initial begin
        rst_n = 1'b0;

        demo_plusargs();
        demo_time();                    // 여기서 #1.5 → 시각 1.5ns (다른 데모보다 먼저 : 시각 0 기준)

        demo_fmt();

        $display("--- 7. file I/O ---");
        write_vec_file();
        read_vec_file();
        write_cfg_file();
        read_cfg_file();
        demo_mcd();

        demo_mem();
        demo_bitfunc();
        demo_random();
        demo_severity();

        //----------------------------------------------------------------------
        // 덤프 on/off : 카운터 10 사이클 기록 → 50 사이클 끔 → 10 사이클 기록
        //----------------------------------------------------------------------
        $display("--- 12. dump ---");
        repeat (2) @(posedge clk);
        @(negedge clk) rst_n = 1'b1;
        repeat (10) @(negedge clk);
        $dumpoff;                                           // 이 구간 cnt 변화는 파형에 없음
        repeat (50) @(negedge clk);
        $dumpon;
        repeat (10) @(negedge clk);
        $dumpflush;
        chk_i("cnt 70 사이클 후", cnt, 70);                 // 10 + 50 + 10 = 70 (덤프와 무관하게 동작)

        //----------------------------------------------------------------------
        // 결과 : 체크 수
        //   time 4 + fmt 17 + vec 4 + cfg 4 + mcd 2 + mem 9 + bit 12 + random 3 + dump 1 = 56
        //----------------------------------------------------------------------
        if (err_cnt == 0) $display("[ex3_8] PASS  checks=%0d", chk_cnt);   // [ex3_8] PASS  checks=56
        else              $display("[ex3_8] FAIL  errors=%0d checks=%0d", err_cnt, chk_cnt);
        $finish;
    end

    initial begin
        #1ms;
        $display("[ex3_8] TIMEOUT");
        $finish;
    end

endmodule
