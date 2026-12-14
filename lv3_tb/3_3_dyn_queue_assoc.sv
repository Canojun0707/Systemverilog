//==============================================================================
// 파일 : 3_3_dyn_queue_assoc.sv
// 주제 : [Lv.3 / 3-3] 동적 배열, queue, 연관 배열 + 배열 메서드
// 실행 : xrun -sv 3_3_dyn_queue_assoc.sv -top ex3_3
//        (xsim) xvlog -sv 3_3_dyn_queue_assoc.sv; xelab ex3_3 -s ex3_3; xsim ex3_3 -R
//------------------------------------------------------------------------------
// 핵심 요약
//   - 셋 다 TB 전용이다 (합성 불가). 크기가 "실행 중에" 정해지거나 바뀐다.
//   - 동적 배열 int da[]     : new[N] 으로 만든다. 크기 변경 = 새로 만들고 복사 (new[N](da)).
//   - queue     int q[$]     : 앞/뒤 넣고 빼기가 O(1). FIFO 참조 모델·스코어보드의 기본 재료.
//   - 연관 배열 int aa[key]  : 쓴 주소만 저장 (sparse). 큰 메모리 모델, ID 로 찾는 스코어보드.
//   - 배열은 "값" 이다 : b = a; 는 전체 복사 (class 핸들과 다름 — Lv.4).
//   - 배열 메서드 (find, sort, sum, min, unique ...) + with (item ...) 로 루프를 줄인다.
//       주의 : sum()/product() 결과 폭 = 원소 폭 (또는 with 식의 폭) → 넘치면 잘린다.
//   - streaming operator {>>{...}} / {<<N{...}} : 비트열 pack/unpack.
//       비트 반전, 바이트 스왑(엔디언), 큐 ↔ 정수 변환, 패킷 직렬화/파싱 (8-1 절).
//   - 마지막에 sync_fifo 를 queue 스코어보드로 검사하는 예제 TB (ex3_3).
//==============================================================================
`timescale 1ns/1ps


//------------------------------------------------------------------------------
// 1. 네 가지 배열 비교
//
//    | 종류        | 선언              | 크기 결정   | 인덱스          | 주 용도                       |
//    |-------------|-------------------|-------------|-----------------|-------------------------------|
//    | 고정 배열   | int fa[8]         | 컴파일 시   | 0..7            | RTL 메모리, 레지스터 파일     |
//    | 동적 배열   | int da[]          | new[N] 시   | 0..N-1          | 패킷 payload, 길이 가변 버퍼  |
//    | queue       | int q[$]          | 넣고 뺄 때  | 0..size-1, $=끝 | FIFO 모델, 기대값 줄 세우기   |
//    | 연관 배열   | int aa[int]       | 쓸 때마다   | 아무 키 (sparse)| 메모리 모델, ID 별 기대값     |
//
//    비용 감각 (시뮬레이터 구현에 따라 다르지만 대략)
//      - 동적 배열 : 인덱스 접근 O(1), 크기 변경은 전체 복사 O(N)
//      - queue     : push/pop 앞뒤 O(1), insert/delete(중간) O(N)
//      - 연관 배열 : 접근 O(log N) 또는 해시. 원소마다 키를 같이 저장 → 원소당 메모리가 큼
//
//    왜 합성이 안 되나 : 하드웨어는 플롭/RAM 개수가 고정이다. "실행 중 크기 변경" 을
//    만들 방법이 없다. RTL 파일에 쓰면 합성 툴이 에러를 낸다.
//------------------------------------------------------------------------------


//------------------------------------------------------------------------------
// 2. DUT : lv2_rtl/2_10_sync_fifo.sv 에서 복사 (설명 주석은 원본 참고)
//    - 레지스터 읽기 : iRD_EN 받아진 다음 사이클에 oRD_DATA/oRD_VALID
//    - full 에서 write, empty 에서 read 는 무시 + 에러 펄스
//------------------------------------------------------------------------------
module sync_fifo #(
    parameter int WIDTH    = 8,
    parameter int DEPTH    = 8,             // 2 의 거듭제곱, 2 이상
    parameter int AF_LEVEL = DEPTH - 2
) (
    input  logic                     iCLK,
    input  logic                     iRST_N,
    input  logic                     iWR_EN,
    input  logic [WIDTH-1:0]         iWR_DATA,
    input  logic                     iRD_EN,
    output logic [WIDTH-1:0]         oRD_DATA,
    output logic                     oRD_VALID,
    output logic                     oFULL,
    output logic                     oEMPTY,
    output logic                     oALMOST_FULL,
    output logic [$clog2(DEPTH):0]   oCOUNT,
    output logic                     oOVERFLOW,
    output logic                     oUNDERFLOW
);
    localparam int               AW    = $clog2(DEPTH);
    localparam int               CW    = AW + 1;
    localparam logic [CW-1:0]    AF_TH = CW'(AF_LEVEL);

    logic [WIDTH-1:0] mem [DEPTH];
    logic [AW:0]      wr_ptr, rd_ptr;
    logic [AW-1:0]    wr_addr, rd_addr;
    logic             wr_ok, rd_ok;

    assign wr_addr = wr_ptr[AW-1:0];
    assign rd_addr = rd_ptr[AW-1:0];

    always_comb begin
        oEMPTY       = (wr_ptr == rd_ptr);
        oFULL        = (wr_ptr[AW] != rd_ptr[AW]) && (wr_addr == rd_addr);
        oCOUNT       = wr_ptr - rd_ptr;
        oALMOST_FULL = (oCOUNT >= AF_TH);
        wr_ok        = iWR_EN && !oFULL;
        rd_ok        = iRD_EN && !oEMPTY;
    end

    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) begin
            wr_ptr <= '0;
            rd_ptr <= '0;
        end else begin
            if (wr_ok) wr_ptr <= wr_ptr + 1'b1;
            if (rd_ok) rd_ptr <= rd_ptr + 1'b1;
        end
    end

    always_ff @(posedge iCLK) begin
        if (wr_ok) mem[wr_addr] <= iWR_DATA;
    end

    always_ff @(posedge iCLK or negedge iRST_N) begin
        if (!iRST_N) begin
            oRD_DATA   <= '0;
            oRD_VALID  <= 1'b0;
            oOVERFLOW  <= 1'b0;
            oUNDERFLOW <= 1'b0;
        end else begin
            if (rd_ok) oRD_DATA <= mem[rd_addr];
            oRD_VALID  <= rd_ok;
            oOVERFLOW  <= iWR_EN && oFULL;
            oUNDERFLOW <= iRD_EN && oEMPTY;
        end
    end
endmodule


//------------------------------------------------------------------------------
// 3. 예제 TB
//    각 데모는 task automatic 하나. chk_i / chk_s 로 기대값과 비교한다.
//    기대값은 주석에도 그대로 적어 두었다 (손 계산).
//------------------------------------------------------------------------------
module ex3_3;

    //==========================================================================
    // 3-1. 공용 타입·카운터·헬퍼
    //   - 배열을 함수 인자로 넘기려면 typedef 를 두는 것이 깔끔하다.
    //   - 배열 인자는 기본이 "값 복사" (input). 큰 배열을 고치려면 ref 를 쓴다.
    //==========================================================================
    typedef int        int_q_t  [$];
    typedef int        int_da_t [];
    typedef string     str_q_t  [$];
    typedef logic [7:0] u8_q_t  [$];
    typedef bit [31:0] addr_t;

    typedef struct {
        int id;
        int len;
    } pkt_s;

    int     err_cnt = 0;
    int     chk_cnt = 0;
    string  err_log [$];            // 실패 메시지를 모았다가 마지막에 한꺼번에 출력

    function automatic void chk_i(string tag, int got, int expv);
        chk_cnt++;
        if (got !== expv) begin
            err_cnt++;
            err_log.push_back($sformatf("%s : got=%0d exp=%0d", tag, got, expv));
            $display("  ERROR %s : got=%0d exp=%0d", tag, got, expv);
        end else begin
            $display("  %s = %0d", tag, got);
        end
    endfunction

    function automatic void chk_s(string tag, string got, string expv);
        chk_cnt++;
        if (got != expv) begin
            err_cnt++;
            err_log.push_back($sformatf("%s : got=\"%s\" exp=\"%s\"", tag, got, expv));
            $display("  ERROR %s : got=\"%s\" exp=\"%s\"", tag, got, expv);
        end else begin
            $display("  %s = \"%s\"", tag, got);
        end
    endfunction

    // 배열 → "1 2 3" 문자열. (%p 도 되지만 출력 모양이 툴마다 조금씩 다르다)
    function automatic string q2s(int_q_t q);
        string s = "";
        foreach (q[i]) begin
            if (i != 0) s = {s, " "};
            s = {s, $sformatf("%0d", q[i])};
        end
        return s;
    endfunction

    function automatic string da2s(int_da_t d);
        string s = "";
        foreach (d[i]) begin
            if (i != 0) s = {s, " "};
            s = {s, $sformatf("%0d", d[i])};
        end
        return s;
    endfunction

    function automatic string sq2s(str_q_t q);
        string s = "";
        foreach (q[i]) begin
            if (i != 0) s = {s, " "};
            s = {s, q[i]};
        end
        return s;
    endfunction

    // 바이트 큐 → "de ad be ef" (16 진수, 공백 구분)
    function automatic string u8q2s(u8_q_t q);
        string s = "";
        foreach (q[i]) begin
            if (i != 0) s = {s, " "};
            s = {s, $sformatf("%h", q[i])};
        end
        return s;
    endfunction

    //==========================================================================
    // 4. 동적 배열 (dynamic array)
    //   - new[N]      : N 개 만들고 기본값(int 는 0, logic 은 x) 으로 채움
    //   - new[N](old) : N 개 만들고 old 의 앞부분을 복사 → 확장/축소
    //   - size()      : 원소 수,  delete() : 전부 지움 (size 0)
    //   - b = a       : 깊은 복사. b 를 고쳐도 a 는 그대로.
    //   나쁜 예 : da[da.size()] = 5;  → 범위 밖 쓰기는 무시 + 경고 (자동 확장 안 됨!)
    //             x = da[10];          → 범위 밖 읽기는 기본값(0) + 경고. 에러로 멈추지 않으니 위험.
    //==========================================================================
    task automatic demo_dyn();
        int da[];
        int db[];
        int m [][];                         // 2차원 동적 배열 : 행마다 길이가 달라도 된다

        $display("--- 4. dynamic array ---");
        chk_i("new 전 size", da.size(), 0);                         // 0

        da = new[4];
        chk_s("new[4]", da2s(da), "0 0 0 0");

        foreach (da[i]) da[i] = (i + 1) * 10;
        chk_s("값 채움", da2s(da), "10 20 30 40");

        da = new[6](da);                                            // 확장 : 뒤 2 개는 0
        chk_s("new[6](da)", da2s(da), "10 20 30 40 0 0");

        db    = da;                                                 // 값 복사
        db[0] = 99;
        chk_s("복사 후 da", da2s(da), "10 20 30 40 0 0");           // da 는 안 바뀜
        chk_s("복사 후 db", da2s(db), "99 20 30 40 0 0");

        da = new[2](da);                                            // 축소 : 앞 2 개만 남음
        chk_s("new[2](da)", da2s(da), "10 20");

        da = '{7, 8, 9};                                            // 리터럴 대입 → 크기 자동 3
        chk_i("리터럴 후 size", da.size(), 3);                      // 3

        da.delete();
        chk_i("delete 후 size", da.size(), 0);                      // 0

        // 들쭉날쭉한(jagged) 2차원 : 행 i 의 길이 = i+1
        m = new[3];
        foreach (m[i]) m[i] = new[i + 1];
        chk_i("m[2].size", m[2].size(), 3);                          // 3
        chk_i("m[0].size", m[0].size(), 1);                          // 1
    endtask

    //==========================================================================
    // 5. queue
    //   - push_back / push_front / pop_front / pop_back / insert(i, v) / delete(i) / delete()
    //   - q[0] = 맨 앞, q[$] = 맨 끝.  슬라이스 q[a:b] 는 새 queue (복사)
    //   - 이어붙이기 : q = {q, v};  q = {v, q};
    //   - bounded queue : int bq[$:3]; → 최대 4 개. 넘치게 넣으면 경고 + 버려짐
    //   나쁜 예 : x = q.pop_front();  (q 가 비었을 때) → 기본값 0 + 경고. 0 이 진짜 데이터인지 구분 불가
    //             → 반드시 if (q.size() != 0) 로 먼저 확인한다.
    //   나쁜 예 : foreach (q[i]) if (...) q.delete(i);  → 지우면서 인덱스가 밀려 원소를 건너뜀
    //             → 뒤에서부터 지우거나, find 로 "남길 것" 만 골라 다시 대입한다.
    //==========================================================================
    task automatic demo_queue();
        int q   [$];
        int tmp [$];
        int x, y;

        $display("--- 5. queue ---");
        q.push_back(1);
        q.push_back(2);
        q.push_front(0);
        chk_s("push", q2s(q), "0 1 2");

        q.insert(1, 9);                                             // 인덱스 1 앞에 끼움
        chk_s("insert(1,9)", q2s(q), "0 9 1 2");

        q.delete(1);                                                // 인덱스 1 삭제
        chk_s("delete(1)", q2s(q), "0 1 2");

        x = q.pop_front();
        y = q.pop_back();
        chk_i("pop_front", x, 0);                                   // 0
        chk_i("pop_back", y, 2);                                    // 2
        chk_s("pop 후", q2s(q), "1");

        q = '{10, 20, 30, 40, 50};
        chk_i("q[0]", q[0], 10);                                    // 10
        chk_i("q[$]", q[$], 50);                                    // 50  ($ = 마지막 인덱스 = size-1)

        tmp = q[1:3];
        chk_s("q[1:3]", q2s(tmp), "20 30 40");
        tmp = q[2:$];
        chk_s("q[2:$]", q2s(tmp), "30 40 50");

        q = {q, 60};                                                // 뒤에 붙이기 (= push_back)
        q = {5, q};                                                 // 앞에 붙이기 (= push_front)
        chk_s("concat", q2s(q), "5 10 20 30 40 50 60");

        q = q[1:$];                                                 // 맨 앞 하나 버리기
        chk_s("q[1:$]", q2s(q), "10 20 30 40 50 60");

        // 지우면서 순회 : 안전한 두 방법
        q = '{1, 2, 3, 4, 5, 6};
        for (int i = q.size() - 1; i >= 0; i--)                     // (a) 뒤에서부터
            if (q[i] % 2 == 0) q.delete(i);
        chk_s("짝수 삭제 (a)", q2s(q), "1 3 5");

        q = '{1, 2, 3, 4, 5, 6};
        q = q.find with (item % 2 != 0);                            // (b) 남길 것만 골라 재대입
        chk_s("짝수 삭제 (b)", q2s(q), "1 3 5");

        q.delete();                                                 // 전부 비우기 (q = {}; 도 같다)
        chk_i("delete() 후 size", q.size(), 0);                     // 0
    endtask

    //==========================================================================
    // 6. 연관 배열 (associative array)
    //   - 선언 : <원소타입> name [<키타입>];   키 : int, bit[N:0], string, enum, class 핸들
    //   - num() / size() : 원소 수,  exists(k) : 있으면 1
    //   - first(ref k) / next(ref k) / last / prev : 키 순서로 순회. 성공하면 1, 없으면 0
    //       정수 키는 오름차순, string 키는 사전순 (foreach 도 같은 순서)
    //   - delete(k) : 하나 삭제,  delete() : 전부 삭제
    //   - [*] (wildcard 키) 는 쓰지 않는다 : LRM 상 foreach 를 쓸 수 없고 키 타입이 불명확해
    //     거의 모든 코딩 가이드가 금지.
    //   - sort/rsort/reverse/shuffle 은 연관 배열에 쓸 수 없다 (순서가 키로 정해져 있으므로).
    //   나쁜 예 : x = mem_m[addr];  (없는 키) → 기본값 + 경고. 없는 주소 읽기를 놓친다
    //             → exists() 로 먼저 확인하고, 없으면 "의도된 기본값" 을 돌려준다 (mem_rd 참고)
    //
    //   왜 sparse 인가 : 32비트 주소 공간 전체를 고정 배열로 만들면 2^32 * 4B = 16GiB.
    //   연관 배열은 실제로 쓴 주소 3 개만 저장한다.
    //==========================================================================
    localparam bit [31:0] MEM_DEFAULT = 32'hBAD0_BAD0;    // 안 쓴 주소를 읽을 때 돌려줄 값

    bit [31:0] mem_m     [addr_t];      // sparse 메모리 모델
    int        reg_ofs   [string];      // 레지스터 이름 → 오프셋
    int        exp_by_id [int];         // out-of-order 스코어보드 : ID → 기대 데이터

    function automatic bit [31:0] mem_rd(addr_t addr);
        if (mem_m.exists(addr)) return mem_m[addr];
        return MEM_DEFAULT;
    endfunction

    task automatic demo_assoc();
        addr_t a;
        string n;
        string s;
        int    unexpected;

        $display("--- 6. associative array ---");
        mem_m[32'h0000_1000] = 32'hCAFE_F00D;               // 넣는 순서는 상관없다
        mem_m[32'h8000_0000] = 32'h1234_5678;
        mem_m[32'h0000_0000] = 32'hDEAD_BEEF;
        chk_i("num()", mem_m.num(), 3);                                 // 3
        chk_i("exists(1000)", mem_m.exists(32'h0000_1000), 1);          // 1
        chk_i("exists(2000)", mem_m.exists(32'h0000_2000), 0);          // 0
        chk_s("mem_rd(1000)", $sformatf("%08h", mem_rd(32'h0000_1000)), "cafef00d");
        chk_s("mem_rd(2000)", $sformatf("%08h", mem_rd(32'h0000_2000)), "bad0bad0"); // 기본값

        // first / next 순회 : 키 오름차순 (넣은 순서 아님)
        s = "";
        if (mem_m.first(a)) begin
            do begin
                if (s != "") s = {s, " "};
                s = {s, $sformatf("%08h", a)};
            end while (mem_m.next(a));
        end
        chk_s("first/next", s, "00000000 00001000 80000000");

        void'(mem_m.last(a));                                           // 반환값(성공 여부) 버림
        chk_s("last", $sformatf("%08h", a), "80000000");
        void'(mem_m.prev(a));
        chk_s("prev", $sformatf("%08h", a), "00001000");

        mem_m.delete(32'h0000_1000);
        s = "";
        foreach (mem_m[k]) begin                                        // foreach 도 키 순서
            if (s != "") s = {s, " "};
            s = {s, $sformatf("%08h", k)};
        end
        chk_s("delete(1000) 후", s, "00000000 80000000");

        // string 키 : 사전순으로 순회
        reg_ofs["CTRL"]   = 'h00;
        reg_ofs["STATUS"] = 'h04;
        reg_ofs["DATA"]   = 'h08;
        reg_ofs["IRQ"]    = 'h0C;
        s = "";
        foreach (reg_ofs[k]) begin
            if (s != "") s = {s, " "};
            s = {s, k};
        end
        chk_s("string 키 순서", s, "CTRL DATA IRQ STATUS");
        chk_i("reg_ofs[\"IRQ\"]", reg_ofs["IRQ"], 12);                  // 12 (0x0C)

        // out-of-order 스코어보드 : 응답이 ID 순서와 다르게 와도 ID 로 찾아 비교
        //   (AXI 처럼 ID 별로 순서가 섞이는 버스의 기본 패턴. 순서가 보장되면 queue 를 쓴다)
        exp_by_id[1] = 100;
        exp_by_id[2] = 200;
        exp_by_id[3] = 300;
        unexpected   = 0;
        // 응답 도착 : (id=2, 200) → (id=1, 100) → (id=7, 700 : 요청한 적 없음)
        if (exp_by_id.exists(2) && exp_by_id[2] == 200) exp_by_id.delete(2); else unexpected++;
        if (exp_by_id.exists(1) && exp_by_id[1] == 100) exp_by_id.delete(1); else unexpected++;
        if (exp_by_id.exists(7) && exp_by_id[7] == 700) exp_by_id.delete(7); else unexpected++;
        chk_i("unexpected 응답", unexpected, 1);                         // 1 (id=7)
        chk_i("남은 기대값 수", exp_by_id.num(), 1);                     // 1 (id=3 미도착)
        //  → 실제 TB 에서는 테스트 끝에 num() != 0 이면 "응답 누락" 에러를 낸다.
    endtask

    //==========================================================================
    // 7. 배열 메서드 + with
    //   (a) 찾기 (locator) : 결과는 항상 queue. 못 찾으면 빈 queue.
    //       find, find_index, find_first(_index), find_last(_index), min, max, unique
    //   (b) 줄이기 (reduction) : 값 하나. sum, product, and, or, xor
    //   (c) 순서 바꾸기 (in-place) : sort, rsort, reverse, shuffle  → 원본이 바뀐다
    //   with (식) : 각 원소를 item 으로 보고 식을 계산. item.index 는 그 원소의 인덱스.
    //               a.find(x) with (x > 4) 처럼 item 대신 이름을 정해도 된다.
    //
    //   ★ 폭 함정 : sum() 결과 폭 = 원소 폭.  byte 배열 합은 8비트에서 잘린다.
    //              with 를 쓰면 결과 폭 = with 식의 폭.
    //       나쁜 예 : a.sum() with (item > 4)     → (item > 4) 는 1비트 → 합도 1비트 (개수 % 2)
    //       좋은 예 : a.sum() with (int'(item > 4))
    //==========================================================================
    task automatic demo_methods();
        int          a  [];
        int          b  [];
        int          r  [$];
        byte unsigned bs [];
        pkt_s        pk [$];
        pkt_s        pr [$];
        string       s;

        $display("--- 7. array methods ---");
        a = '{5, 3, 8, 1, 9, 3, 7};
        //    idx 0  1  2  3  4  5  6

        r = a.find with (item > 4);
        chk_s("find >4", q2s(r), "5 8 9 7");
        r = a.find_index with (item == 3);
        chk_s("find_index ==3", q2s(r), "1 5");
        r = a.find_first with (item > 6);
        chk_s("find_first >6", q2s(r), "8");
        r = a.find_first_index with (item > 6);
        chk_s("find_first_index >6", q2s(r), "2");
        r = a.find_last with (item < 4);
        chk_s("find_last <4", q2s(r), "3");                         // 인덱스 5 의 3
        r = a.find_last_index with (item < 4);
        chk_s("find_last_index <4", q2s(r), "5");
        r = a.find_index with (item == 3 && item.index > 2);        // 인덱스 조건 같이 쓰기
        chk_s("find_index ==3 && idx>2", q2s(r), "5");
        r = a.find with (item > 100);
        chk_i("못 찾음 size", r.size(), 0);                         // 0 (빈 queue)

        r = a.min();
        chk_s("min", q2s(r), "1");                                  // queue 로 나온다 → r[0] 사용
        r = a.max();
        chk_s("max", q2s(r), "9");

        r = a.unique();                                             // 중복 제거. 결과 순서는 LRM 미규정
        r.sort();                                                   // → 비교 전에 정렬
        chk_s("unique+sort", q2s(r), "1 3 5 7 8 9");

        chk_i("sum", a.sum(), 36);                                  // 5+3+8+1+9+3+7 = 36
        chk_i("product", a.product(), 22680);                       // 5*3*8*1*9*3*7 = 22680
        chk_i("sum with 개수", a.sum() with (int'(item > 4)), 4);   // 5, 8, 9, 7 → 4 개
        chk_i("sum with 조건합", a.sum() with ((item > 4) ? item : 0), 29);  // 5+8+9+7 = 29

        // 폭 함정 : byte unsigned 합
        bs = '{200, 100, 50};
        chk_i("byte sum (8비트)", int'(bs.sum()), 94);              // 350 - 256 = 94  (잘림!)
        chk_i("byte sum with int", bs.sum() with (int'(item)), 350);// 350
        //   (참고) byte 는 signed : '{100, 100} 의 sum() 은 200 이 아니라 -56

        // 순서 바꾸기 : 원본이 바뀌므로 복사본 b 에서
        b = a;
        b.sort();
        chk_s("sort", da2s(b), "1 3 3 5 7 8 9");
        b.rsort();
        chk_s("rsort", da2s(b), "9 8 7 5 3 3 1");
        b.reverse();
        chk_s("reverse", da2s(b), "1 3 3 5 7 8 9");
        b.shuffle();
        $display("  shuffle = %s  (seed 에 따라 다름)", da2s(b));
        chk_i("shuffle 후 sum", b.sum(), 36);                       // 순서만 바뀌고 원소는 같다
        chk_s("a 원본 유지", da2s(a), "5 3 8 1 9 3 7");

        // struct 배열 : with 로 정렬 키 지정
        pk.push_back(pkt_s'{0, 64});
        pk.push_back(pkt_s'{1, 16});
        pk.push_back(pkt_s'{2, 128});
        pk.push_back(pkt_s'{3, 32});
        pk.sort() with (item.len);                                  // len 오름차순
        s = "";
        foreach (pk[i]) s = {s, $sformatf("%0d", pk[i].id)};
        chk_s("sort by len (id)", s, "1302");                        // len 16, 32, 64, 128
        pk.rsort() with (item.len);
        s = "";
        foreach (pk[i]) s = {s, $sformatf("%0d", pk[i].id)};
        chk_s("rsort by len (id)", s, "2031");
        pr = pk.find with (item.len >= 64);
        chk_i("len>=64 개수", pr.size(), 2);                        // id 2, 0
        pr = pk.min() with (item.len);
        chk_i("min len 의 id", pr[0].id, 1);                        // len 16 인 id=1
        //   주의 : sort 는 안정 정렬이 보장되지 않는다. 키가 같은 원소의 순서에 의존하지 말 것.
    endtask

    //==========================================================================
    // 8. string queue
    //   - 명령 목록, 테스트 이름 목록, 에러 메시지 모음 (err_log) 에 흔히 쓴다.
    //   - string 비교/정렬은 사전순 (ASCII). 대소문자 구분 : "Z" < "a"
    //==========================================================================
    task automatic demo_string_q();
        string cmds [$];
        string r    [$];
        int    ri   [$];

        $display("--- 8. string queue ---");
        cmds = '{"write", "read", "idle"};
        cmds.push_back("reset");
        cmds.push_front("init");
        chk_s("push", sq2s(cmds), "init write read idle reset");
        chk_i("size", cmds.size(), 5);                                      // 5

        r = cmds.find with (item.len() == 4);
        chk_s("len==4", sq2s(r), "init read idle");                          // 원래 순서 유지

        ri = cmds.find_index with (item == "reset");
        chk_s("index of reset", q2s(ri), "4");

        cmds.sort();
        chk_s("sort", sq2s(cmds), "idle init read reset write");            // "id" < "in", "rea" < "res"

        r = cmds.find with (item.substr(0, 1) == "re");                      // 접두어 검색
        chk_s("prefix re", sq2s(r), "read reset");

        chk_s("toupper", cmds[0].toupper(), "IDLE");
    endtask

    //==========================================================================
    // 8-1. streaming operator  {>>{...}} / {<<{...}}  — pack / unpack
    //   {>> [N] {a, b, ...}} : a, b, ... 를 왼쪽→오른쪽으로 이어 붙인 비트열 (= 일반 concat 순서)
    //   {<< [N] {a, b, ...}} : 이어 붙인 비트열을 N 비트 블록으로 잘라 "블록 순서" 를 뒤집는다
    //                          N 생략 = 1 → 비트 반전,  N = 8 (또는 타입 byte) → 바이트 스왑
    //   오른쪽(RHS) 에 쓰면 pack, 왼쪽(LHS) 에 쓰면 unpack.
    //   큐/동적 배열과 섞으면 크기가 자동으로 맞춰진다 → 패킷 직렬화·파싱의 기본 도구.
    //
    //   | 식                      | 입력         | 결과         | 용도          |
    //   |-------------------------|--------------|--------------|---------------|
    //   | {<<{8'b1100_0001}}      | 1100_0001    | 1000_0011    | 비트 반전     |
    //   | {<<4{8'hAB}}            | AB           | BA           | 니블 스왑     |
    //   | {<<8{32'h1122_3344}}    | 11 22 33 44  | 44 33 22 11  | 엔디언 변환   |
    //   | {>>{8'hAB, 8'hCD}}      | AB, CD       | ABCD         | concat 과 같음 |
    //
    //   주의 1 : 대상이 스트림보다 넓으면 "왼쪽 정렬 + 오른쪽 0 채움" (LRM 11.4.14).
    //            일반 대입(오른쪽 정렬, 왼쪽 0 확장) 과 반대다.
    //              logic [15:0] w = {>>{8'hAB}};   → 16'hAB00   (16'h00AB 아님)
    //   주의 2 : 스트림이 대상보다 길면 에러. 일반 대입처럼 잘라 주지 않는다.
    //   주의 3 : 고정 크기만 쓰면 RTL 에서도 합성된다 (비트 반전·바이트 스왑 = 배선만).
    //            큐/동적 배열이 들어가면 TB 전용.
    //   주의 4 : unpack 대상에 동적 배열/큐가 있으면 "첫 번째" 동적 항목이 남은 비트를 전부 가져간다.
    //            뒤에 오는 동적 항목은 빈 채로 남는다. 길이 필드로 자르려면 with [..] 를 쓴다(툴 지원 확인).
    //==========================================================================
    task automatic demo_streaming();
        logic [7:0]  b8;
        logic [15:0] w16;
        logic [31:0] w32;
        logic [7:0]  hi, lo;
        logic [7:0]  pkt_id, pkt_len;
        logic [7:0]  bq  [$];
        logic [7:0]  raw [$];
        logic [7:0]  pl  [];

        $display("--- 8-1. streaming operator ---");

        // (1) 고정 크기 : 비트 반전, 니블/바이트 스왑, concat, 좌측 정렬
        b8  = {<<{8'b1100_0001}};
        chk_s("<< 비트 반전",     $sformatf("%b", b8),  "10000011");
        b8  = {<<4{8'hAB}};
        chk_s("<<4 니블 스왑",    $sformatf("%h", b8),  "ba");
        w32 = {<<8{32'h1122_3344}};
        chk_s("<<8 바이트 스왑",  $sformatf("%h", w32), "44332211");
        w32 = {<<byte{32'h1122_3344}};                   // 블록 크기 자리에 타입을 써도 된다 (byte = 8 비트)
        chk_s("<<byte 바이트 스왑", $sformatf("%h", w32), "44332211");
        w16 = {>>{8'hAB, 8'hCD}};
        chk_s(">> concat",        $sformatf("%h", w16), "abcd");
        w16 = {>>{8'hAB}};                               // 주의 1 : 왼쪽 정렬
        chk_s(">> 좌측 정렬",     $sformatf("%h", w16), "ab00");

        // (2) pack : 바이트 큐 → 32 비트 정수
        bq  = '{8'h11, 8'h22, 8'h33, 8'h44};
        w32 = {>>{bq}};                                  // bq[0] 이 MSB (big-endian)
        chk_s("큐 → word (>>)",   $sformatf("%h", w32), "11223344");
        w32 = {<<8{bq}};                                 // bq[0] 이 LSB (little-endian)
        chk_s("큐 → word (<<8)",  $sformatf("%h", w32), "44332211");

        // (3) unpack (RHS 쪽 대입) : 32 비트 정수 → 바이트 큐. 대상 큐 크기가 자동으로 4 가 된다.
        bq  = {>>{32'hDEAD_BEEF}};
        chk_i("word → 큐 size",   bq.size(), 4);                         // 4
        chk_s("word → 큐 (>>)",   u8q2s(bq), "de ad be ef");
        bq  = {<<8{32'hDEAD_BEEF}};                      // LSB 바이트부터 → 버스로 LSB first 전송할 때
        chk_s("word → 큐 (<<8)",  u8q2s(bq), "ef be ad de");

        // (4) unpack (LHS 에 쓰기) : 비트열을 변수 여러 개로 쪼갠다
        {>>{hi, lo}} = 16'hABCD;
        chk_s("unpack hi",        $sformatf("%h", hi),  "ab");
        chk_s("unpack lo",        $sformatf("%h", lo),  "cd");

        // (5) 패킷 파싱 : [id][len][payload ...]  — 주의 4 : 동적 배열 pl 이 남은 3 바이트를 가져간다
        raw = '{8'hA5, 8'h03, 8'h10, 8'h20, 8'h30};
        {>>{pkt_id, pkt_len, pl}} = raw;
        chk_s("parse id",         $sformatf("%h", pkt_id), "a5");
        chk_i("parse payload size", pl.size(), 3);                       // 3 (= pkt_len)
        chk_s("parse payload[2]", $sformatf("%h", pl[2]), "30");

        // (6) 다시 직렬화 (pack) : 파싱의 역. 스코어보드에서 "기대 바이트열" 을 만들 때 쓴다.
        bq = {>>{pkt_id, pkt_len, pl}};
        chk_s("re-pack",          u8q2s(bq), "a5 03 10 20 30");
    endtask

    //==========================================================================
    // 9. queue 로 FIFO 스코어보드 (sync_fifo, DEPTH=4)
    //   모델 : sb_q.push_back = DUT 가 write 를 받아들임,  sb_q.pop_front = DUT 가 데이터를 내놓음
    //
    //   체커는 posedge 에서 "에지 직전 값" 을 본다 (자극은 negedge 에서만 바뀜 → race 없음).
    //     ① rd_valid==1 이면 rd_data 를 sb_q.pop_front() 와 비교
    //        (한 사이클 전에 받아들여진 read 의 결과가 지금 보이는 중)
    //     ② wr_en && !full 이면 wr_data 를 sb_q.push_back()
    //     ③ 크기 검사 : 에지 직전에 sb_q.size() == count + rd_valid
    //        (rd_valid=1 이면 FIFO 에선 이미 빠졌지만 sb_q 에선 아직 비교 전이라 1 개 더 있다)
    //
    //     edge     :  P1     P2     P3     P4
    //     rd_en    :  1      0      0
    //     rd_valid :  0      1      0              (P1 에서 받아들여짐 → P1~P2 사이 1)
    //     비교     :  -      ①      -              (P2 에서 pop_front 와 비교)
    //==========================================================================
    localparam int FW = 8;
    localparam int FD = 4;
    localparam int FC = $clog2(FD) + 1;

    logic          clk = 1'b0;
    logic          rst_n;
    logic          wr_en, rd_en;
    logic [FW-1:0] wr_data, rd_data;
    logic          rd_valid, full, empty, afull, ovf, udf;
    logic [FC-1:0] count;

    logic [FW-1:0] sb_q [$];
    logic [FW-1:0] sb_exp;
    int            sb_match = 0;

    sync_fifo #(
        .WIDTH    (FW    ),
        .DEPTH    (FD    ),
        .AF_LEVEL (FD - 2)
    ) dut (
    /*  input   */  .iCLK         (clk     ),
    /*  input   */  .iRST_N       (rst_n   ),
    /*  input   */  .iWR_EN       (wr_en   ),
    /*  input   */  .iWR_DATA     (wr_data ),
    /*  input   */  .iRD_EN       (rd_en   ),
    /*  output  */  .oRD_DATA     (rd_data ),
    /*  output  */  .oRD_VALID    (rd_valid),
    /*  output  */  .oFULL        (full    ),
    /*  output  */  .oEMPTY       (empty   ),
    /*  output  */  .oALMOST_FULL (afull   ),
    /*  output  */  .oCOUNT       (count   ),
    /*  output  */  .oOVERFLOW    (ovf     ),
    /*  output  */  .oUNDERFLOW   (udf     )
    );

    always #5 clk = ~clk;

    // 스코어보드 (모니터 + 비교를 한 블록에)
    always @(posedge clk) begin
        if (rst_n === 1'b1) begin
            // ③ 크기 검사 (pop/push 전에)
            if (sb_q.size() != int'(count) + int'(rd_valid)) begin
                err_cnt++;
                err_log.push_back($sformatf("%0t size mismatch sb=%0d count=%0d rv=%b",
                                            $time, sb_q.size(), count, rd_valid));
            end
            // ① 읽기 결과 비교
            if (rd_valid === 1'b1) begin
                if (sb_q.size() == 0) begin
                    err_cnt++;
                    err_log.push_back($sformatf("%0t rd_valid 인데 기대값 없음", $time));
                end else begin
                    sb_exp = sb_q.pop_front();
                    if (rd_data !== sb_exp) begin
                        err_cnt++;
                        err_log.push_back($sformatf("%0t rd_data=%h exp=%h", $time, rd_data, sb_exp));
                    end else begin
                        sb_match++;
                    end
                end
            end
            // ② 쓰기 받아들임 → 기대값 등록
            if (wr_en === 1'b1 && full === 1'b0) sb_q.push_back(wr_data);
        end
    end

    // 자극 : 한 번 호출 = 1 사이클 (negedge 에서 바꾸고 다음 negedge 까지 대기)
    task automatic drive(input logic wr, input logic rd, input logic [FW-1:0] data);
        wr_en   = wr;
        rd_en   = rd;
        wr_data = data;
        @(negedge clk);
    endtask

    //==========================================================================
    // 10. 메인 시퀀스
    //==========================================================================
    initial begin
        rst_n   = 1'b0;
        wr_en   = 1'b0;
        rd_en   = 1'b0;
        wr_data = '0;

        // 0 시간 데모 (클럭과 무관)
        demo_dyn();
        demo_queue();
        demo_assoc();
        demo_methods();
        demo_string_q();
        demo_streaming();

        // FIFO 스코어보드
        $display("--- 9. FIFO scoreboard ---");
        repeat (3) @(posedge clk);
        @(negedge clk) rst_n = 1'b1;

        // directed : 5 번 write (10~13 저장, 14 는 overflow) → 5 번 read (마지막은 underflow)
        for (int i = 0; i < FD + 1; i++) drive(1'b1, 1'b0, FW'(8'h10 + i));
        for (int i = 0; i < FD + 1; i++) drive(1'b0, 1'b1, '0);
        drive(1'b0, 1'b0, '0);
        chk_i("directed 비교 수", sb_match, 4);                     // 10, 11, 12, 13

        // random : 300 사이클, 매 사이클 wr/rd/데이터 변경 (최악 조건)
        repeat (300) drive($urandom_range(1, 0), $urandom_range(1, 0), FW'($urandom));
        // drain : 남은 것 다 빼고 마지막 rd_valid 까지 비교되게 idle 2 사이클
        for (int i = 0; i < FD + 2; i++) drive(1'b0, 1'b1, '0);
        drive(1'b0, 1'b0, '0);
        drive(1'b0, 1'b0, '0);
        $display("  random 포함 총 비교 수 = %0d  (seed 에 따라 다름)", sb_match);
        chk_i("drain 후 sb_q.size", sb_q.size(), 0);                // 0
        chk_i("drain 후 empty", int'(empty), 1);                    // 1

        //----------------------------------------------------------------------
        // 결과 : chk 호출 수
        //   demo_dyn 11 + demo_queue 15 + demo_assoc 13 + demo_methods 26
        //   + demo_string_q 7 + demo_streaming 17 + FIFO 3  = 92
        //----------------------------------------------------------------------
        if (err_cnt == 0) begin
            $display("[ex3_3] PASS  checks=%0d  fifo_matches=%0d", chk_cnt, sb_match);
                                                    // [ex3_3] PASS  checks=92  fifo_matches=(seed 의존)
        end else begin
            foreach (err_log[i]) $display("  log[%0d] %s", i, err_log[i]);
            $display("[ex3_3] FAIL  errors=%0d checks=%0d", err_cnt, chk_cnt);
        end
        $finish;
    end

    initial begin
        $dumpfile("ex3_3.vcd");
        $dumpvars(0, ex3_3);
    end

    initial begin
        #100us;
        $display("[ex3_3] TIMEOUT");
        $finish;
    end

endmodule
