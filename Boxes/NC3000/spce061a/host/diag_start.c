/* diag_start.c - why does a start command sometimes not reach the dispatcher?
 * Boots 061.dat, links, then walks: stop -> start -> chunks, printing the
 * firmware's own state so the timing/queueing becomes visible. */
#include <stdio.h>
#include <string.h>
#include "spce061a.h"
#include "nc3000_dsp.h"

extern const uint16_t firmware_061[];

static spce_t m;
static nc3000_link_t link;

static void state(const char *tag)
{
    printf("%-24s pc=%04X 04CE=%04X 0000=%04X 0714=%04X 0717=%04X "
           "cmdw=%04X cmdr=%04X fifo=%u iob=%04X dir=%04X ext=%04X "
           "recvd=%u to=%u steps=%u\n", tag, m.cpu.r[7],
           m.cpu.ram[0x04CE], m.cpu.ram[0x0000], m.cpu.ram[0x0714],
           m.cpu.ram[0x0717], m.cpu.ram[0x0763], m.cpu.ram[0x0764],
           (unsigned)(m.uart_rx_head - m.uart_rx_tail),
           m.port_b_data, m.port_b_dir, m.port_b_ext,
           (unsigned)link.recvd, (unsigned)link.timeouts, (unsigned)link.steps);
}

int main(void)
{
    int i, k;
    spce_init(&m, firmware_061, 0x8200u, 0x10000u);
    for (i = 0; i < 11; i++)
        m.cpu.vec_area[i] = firmware_061[0xFC00 + i - 0x8200];
    m.cpu.vec_loaded = 1;
    m.cpu.r[0] = 0x07FF;
    m.cpu.r[7] = 0xCB9Fu;
    n3_init(&link, &m, 40);

    for (i = 0; i < 4000000 && m.cpu.r[7] != 0x823Eu; i++) {
        spce_poll_irq(&m); unsp_step(&m.cpu); spce_tick(&m, 1);
    }
    printf("link %s at step %u\n", n3_link(&link) ? "OK" : "FAIL", (unsigned)link.steps);
    state("after link");

    /* A) start S480 with no data: the supervisor should block in 0xC437 but
     *    keep dispatching commands. */
    n3_start(&link, 0x20);
    for (k = 0; k < 4; k++) { n3_run_steps(&link, 5000); state("after start 0x20"); }

    /* B) stop it */
    n3_stop_ack(&link);
    for (k = 0; k < 4; k++) { n3_run_steps(&link, 5000); state("after stop"); }

    /* C) the NC3000's own recovery: sleep the chip, then wake it with the
     *    link handshake again, then start. */
    n3_sleep(&link);
    n3_run_steps(&link, 20000);
    state("after sleep");
    printf("re-link %s\n", n3_link(&link) ? "OK" : "FAIL");
    state("after re-link");
    n3_start(&link, 0x40);
    for (k = 0; k < 6; k++) {
        char tag[32];
        n3_run_steps(&link, 5000);
        snprintf(tag, sizeof tag, "after start 0x40 #%d", k);
        state(tag);
    }
    return 0;
}
