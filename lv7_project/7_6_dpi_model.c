/*==============================================================================
 * 파일 : 7_6_dpi_model.c
 * 주제 : [Lv.7 / 선택] DPI-C 예제의 C 쪽 (7_6_optional_dpi_cdc_formal.sv 와 짝)
 * 실행 : xrun -sv 7_6_optional_dpi_cdc_formal.sv 7_6_dpi_model.c -top ex7_6
 *        (xsim) xsc 7_6_dpi_model.c
 *               xvlog -sv 7_6_optional_dpi_cdc_formal.sv
 *               xelab ex7_6 -sv_lib dpi -s ex7_6
 *               xsim ex7_6 -R
 *------------------------------------------------------------------------------
 * 핵심 요약
 *   - SV 가 import 한 함수 3 개를 C 로 구현한다.
 *       c_crc8       : pure function. CRC-8 (poly 0x07, init 0) 한 바이트 갱신
 *       c_uart_frame : pure function. 8N1 프레임 10 비트 {stop, data, start}
 *       c_model_task : context task.  SV 가 export 한 sv_log / sv_wait_cycles 를 부른다
 *   - 타입 대응 (IEEE 1800-2017 Annex H)
 *       SV int            ↔ C int
 *       SV int unsigned   ↔ C unsigned int
 *       SV byte unsigned  ↔ C unsigned char
 *       SV string (input) ↔ C const char*
 *       SV export task    ↔ C 에서는 int 를 돌려주는 함수 (disable 여부, 보통 0)
 *   - 헤더 자동 생성(xrun -dpiheader, xelab 의 dpi 헤더) 없이도 컴파일되도록 export 원형을
 *     아래에 직접 적었다. 실무에서는 생성 헤더를 include 해서 원형 불일치를 컴파일러가 잡게 한다.
 *============================================================================*/
#include <stdio.h>
#include "svdpi.h"

/*------------------------------------------------------------------------------
 * SV 가 export 한 루틴의 원형 (SV 쪽 선언과 반드시 일치해야 한다)
 *   export "DPI-C" function sv_log;          → function void sv_log(input string msg)
 *   export "DPI-C" task     sv_wait_cycles;  → task sv_wait_cycles(input int n)
 *----------------------------------------------------------------------------*/
extern void sv_log(const char* msg);
extern int  sv_wait_cycles(int n);

/*------------------------------------------------------------------------------
 * 1. CRC-8 한 바이트 갱신 (MSB 먼저, poly x^8 + x^2 + x + 1 = 0x07, init 0)
 *    "123456789" 9 바이트를 차례로 넣으면 0xF4 (CRC-8/SMBUS 의 check 값, Python 으로 확인)
 *----------------------------------------------------------------------------*/
unsigned int c_crc8(unsigned int crc, unsigned char data)
{
    unsigned int c;
    int          i;

    c = (crc ^ (unsigned int)data) & 0xFFu;
    for (i = 0; i < 8; i++) {
        if (c & 0x80u) c = ((c << 1) ^ 0x07u) & 0xFFu;
        else           c = (c << 1) & 0xFFu;
    }
    return c;
}

/*------------------------------------------------------------------------------
 * 2. 8N1 프레임 : bit0 = start(0), bit1~8 = data(LSB 먼저), bit9 = stop(1)
 *    예) 0x55 → 0x2AA,  0xA5 → 0x34A
 *----------------------------------------------------------------------------*/
int c_uart_frame(unsigned char data)
{
    return (1 << 9) | ((int)data << 1) | 0;
}

/*------------------------------------------------------------------------------
 * 3. context task : C 가 SV 의 시간을 소비하는 예
 *    - SV 쪽 import 에 "context" 가 있어야 export 루틴(sv_log, sv_wait_cycles)을 부를 수 있다.
 *    - sv_wait_cycles 는 SV task → 여기서 부르면 시뮬레이션 시간이 흐른 뒤 돌아온다.
 *    - n=3 이면 sv_log 3 번, 클럭 3 × 3 = 9 사이클 소비.
 *      step 0 : frame(0x00)=0x200 / step 1 : frame(0x11)=0x222 / step 2 : frame(0x22)=0x244
 *----------------------------------------------------------------------------*/
int c_model_task(int n)
{
    char          msg[80];
    int           i;
    unsigned char d;

    for (i = 0; i < n; i++) {
        d = (unsigned char)((i * 0x11) & 0xFF);
        snprintf(msg, sizeof(msg), "step %d : frame(0x%02X)=0x%03X", i, d, c_uart_frame(d));
        sv_log(msg);
        sv_wait_cycles(3);
    }
    return 0;   /* import task 의 반환값 : 0 = 정상 (disable 되지 않음) */
}
