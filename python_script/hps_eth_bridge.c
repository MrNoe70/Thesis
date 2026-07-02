/*
 * hps_eth_bridge.c — FINAL WORKING VERSION
 * ============================================================================
 * Modbus IDS running on HPS ARM Cortex-A9.
 * 
 * Performs dual IDS evaluation: software detection (mirrors FPGA FSM) and
 * hardware detection (reads FPGA ALERT_STATUS register after each frame).
 * Reports side-by-side confusion matrices and measures HPS-to-FPGA bridge
 * transfer latency for thesis Chapter 4.
 *
 * Build: gcc -O2 -o hps_eth_bridge hps_eth_bridge.c -lrt
 * Run:   ./hps_eth_bridge 0   (ground truth = all normal,  use with normal_traffic.py)
 *        ./hps_eth_bridge 1   (ground truth = all attack,  use with fc_inject.py / cmd_inject.py)
 *        ./hps_eth_bridge 2   (mixed mode — no fixed GT,   use with mixed_traffic.py)
 *
 * Author: Noe S Setenta Jr — MSU-IIT Thesis 2026
 * ============================================================================
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>
#include <signal.h>
#include <stdint.h>
#include <time.h>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/ioctl.h>
#include <net/if.h>
#include <netpacket/packet.h>
#include <arpa/inet.h>
#include <linux/if_ether.h>

/* ============================================================================
 * AXI4 Bridge — kept for latency measurement only
 * We time the mmap write but use a safe non-blocking approach
 * ============================================================================ */
#define LW_BRIDGE_BASE  0xFF200000UL
#define LW_BRIDGE_SPAN  0x00200000UL
#define MAX_FRAME_SIZE  1518
#define MAX_SAMPLES     10000

/* Authorized Modbus address ranges (must match FPGA whitelist) */
#define COIL_ADDR_START  0x0000
#define COIL_ADDR_END    0x00FF
#define REG_ADDR_START   0x0000
#define REG_ADDR_END     0x00FF

/* Authorized function codes */
#define FC_READ_COILS           0x01
#define FC_READ_DISCRETE        0x02
#define FC_READ_HOLDING_REGS    0x03
#define FC_READ_INPUT_REGS      0x04
#define FC_WRITE_SINGLE_COIL    0x05
#define FC_WRITE_SINGLE_REG     0x06
#define FC_READ_EXCEPTION       0x07
#define FC_DIAGNOSTICS          0x08
#define FC_WRITE_MULTI_COILS    0x0F
#define FC_WRITE_MULTI_REGS     0x10
#define FC_READ_FIFO            0x18

volatile int running = 1;
volatile uint32_t *bridge_reg = NULL;
int bridge_available = 0;

/* Software IDS confusion matrix */
unsigned long tp = 0, tn = 0, fp_ = 0, fn = 0;

/* Hardware IDS confusion matrix (FPGA ALERT_STATUS readback) */
unsigned long tp_hw = 0, tn_hw = 0, fp_hw = 0, fn_hw = 0;

/* Per-type detection counts — used in all modes, essential for mixed mode */
unsigned long sw_normal_cnt = 0, sw_fc_cnt = 0, sw_cmd_cnt = 0;
unsigned long hw_normal_cnt = 0, hw_fc_cnt = 0, hw_cmd_cnt = 0;

/* Mixed mode (mode 2): SW as ground truth vs FPGA HW */
unsigned long mix_tp = 0, mix_tn = 0, mix_fp = 0, mix_fn = 0;
unsigned long mix_fc_correct = 0, mix_cmd_correct = 0;
unsigned long mix_fc_as_cmd  = 0, mix_cmd_as_fc   = 0;

int gt_mode = 0;

/* Bridge transfer latency samples */
long long lat[MAX_SAMPLES];
int lcnt = 0;

/* FPGA hardware-measured detection latency samples (cycle counts) */
uint16_t det_lat[MAX_SAMPLES];
int det_lcnt = 0;

void sigint(int s) { (void)s; running = 0; }

/* ============================================================================
 * Try to map the bridge — non-fatal if it fails or hangs
 * ============================================================================ */
int try_map_bridge(void) {
    int fd = open("/dev/mem", O_RDWR|O_SYNC);
    if (fd < 0) return 0;
    void *m = mmap(NULL, LW_BRIDGE_SPAN,
                   PROT_READ|PROT_WRITE, MAP_SHARED, fd, LW_BRIDGE_BASE);
    close(fd);
    if (m == MAP_FAILED) return 0;
    bridge_reg = (volatile uint32_t *)m;
    return 1;
}

/* ============================================================================
 * Check if a function code is whitelisted
 * ============================================================================ */
int is_valid_fc(uint8_t fc) {
    switch (fc) {
        case FC_READ_COILS:
        case FC_READ_DISCRETE:
        case FC_READ_HOLDING_REGS:
        case FC_READ_INPUT_REGS:
        case FC_WRITE_SINGLE_COIL:
        case FC_WRITE_SINGLE_REG:
        case FC_READ_EXCEPTION:
        case FC_DIAGNOSTICS:
        case FC_WRITE_MULTI_COILS:
        case FC_WRITE_MULTI_REGS:
        case FC_READ_FIFO:
            return 1;
        default:
            return 0;
    }
}

/* ============================================================================
 * Check if address is in authorized range for write commands
 * ============================================================================ */
int is_valid_address(uint8_t fc, uint16_t addr, uint16_t qty) {
    switch (fc) {
        case FC_WRITE_SINGLE_COIL:
            return (addr >= COIL_ADDR_START && addr <= COIL_ADDR_END);
        case FC_WRITE_SINGLE_REG:
            return (addr >= REG_ADDR_START && addr <= REG_ADDR_END);
        case FC_WRITE_MULTI_COILS:
            return (qty > 0 &&
                    addr >= COIL_ADDR_START &&
                    addr <= COIL_ADDR_END &&
                    (addr + qty - 1) <= COIL_ADDR_END &&
                    (addr + qty) > addr);
        case FC_WRITE_MULTI_REGS:
            return (qty > 0 &&
                    addr >= REG_ADDR_START &&
                    addr <= REG_ADDR_END &&
                    (addr + qty - 1) <= REG_ADDR_END &&
                    (addr + qty) > addr);
        default:
            return 1; /* read commands — no address check needed */
    }
}

/* ============================================================================
 * classify_packet — software IDS classification mirroring the FPGA FSM.
 * Returns: 0 = NORMAL, 1 = FC_INJECTION, 2 = CMD_INJECTION
 * ============================================================================ */
int classify_packet(const uint8_t *frame, int len) {
    if (len < 62) return 0;
    uint8_t  fc   = frame[61];
    uint16_t addr = ((uint16_t)frame[62] << 8) | frame[63];
    uint16_t qty  = ((uint16_t)frame[64] << 8) | frame[65];

    if (!is_valid_fc(fc)) return 1;

    int is_write = (fc == FC_WRITE_SINGLE_COIL || fc == FC_WRITE_SINGLE_REG ||
                    fc == FC_WRITE_MULTI_COILS  || fc == FC_WRITE_MULTI_REGS);
    if (is_write && !is_valid_address(fc, addr, qty)) return 2;

    return 0;
}

/* Convenience wrapper — returns 1 if any attack type detected, 0 if normal */
int detect_attack(const uint8_t *frame, int len) {
    return classify_packet(frame, len) != 0;
}

/* ============================================================================
 * Check if frame is Modbus/TCP
 * ============================================================================ */
int is_modbus(const uint8_t *f, int len) {
    if (len < 54) return 0;
    if (f[12] != 0x08 || f[13] != 0x00) return 0;
    if (f[23] != 0x06) return 0;
    return (((uint16_t)f[36] << 8) | f[37]) == 502;
}

/* ============================================================================
 * Read FPGA hardware detection result from ALERT_STATUS (word 4).
 * Must be called after measure_transfer() has confirmed bridge_ready = 1.
 * The FSM takes at most 4 cycles (80 ns) after bridge_ready to latch an
 * alert; the H2F bridge read latency alone (~200 ns) covers this window.
 * Clears alert_pending via ALERT_CLR (word 5) so the next frame starts fresh.
 * Returns 1 = attack detected, 0 = clear, -1 = bridge unavailable.
 * ============================================================================ */
/* hw_fc_out  = 1 if FPGA flagged FC injection  (ALERT_STATUS bit[1])
 * hw_cmd_out = 1 if FPGA flagged CMD injection (ALERT_STATUS bit[2])
 * det_cycles_out = FPGA cycles from rx_eof to alert_valid (word 6)
 * All output pointers are only meaningful when return value is 1. */
int read_fpga_alert(uint16_t *det_cycles_out, int *hw_fc_out, int *hw_cmd_out) {
    if (!bridge_available || !bridge_reg) {
        if (det_cycles_out) *det_cycles_out = 0;
        if (hw_fc_out)      *hw_fc_out      = 0;
        if (hw_cmd_out)     *hw_cmd_out     = 0;
        return -1;
    }
    volatile uint32_t *reg = (volatile uint32_t *)bridge_reg;
    uint32_t status = reg[4];  /* ALERT_STATUS */
    uint32_t cycles = reg[6];  /* DET_CYCLES   */
    reg[5] = 0x1;              /* ALERT_CLR    */
    if (det_cycles_out) *det_cycles_out = (uint16_t)(cycles & 0xFFFF);
    if (hw_fc_out)      *hw_fc_out      = (status >> 1) & 0x1;
    if (hw_cmd_out)     *hw_cmd_out     = (status >> 2) & 0x1;
    return (status & 0x1) ? 1 : 0;
}

/* ============================================================================
 * Measure HPS-to-FPGA bridge transfer latency for one Modbus frame.
 * When the bridge is mapped: writes the full frame byte stream using the
 * hps_bridge_rx register protocol, then polls STATUS until bridge_ready.
 * Falls back to an HPS memory-scan proxy when bridge is unavailable.
 * ============================================================================ */
long long measure_transfer(const uint8_t *frame, int len) {
    struct timespec t1, t2;

    if (bridge_available && bridge_reg) {
        volatile uint32_t *reg = (volatile uint32_t *)bridge_reg;
        int i, timeout;

        clock_gettime(CLOCK_MONOTONIC, &t1);

        /* SOF: signal frame start, no data byte this cycle */
        reg[0] = 0x1;  /* CTRL: frame_start */

        /* Middle bytes: data_valid only */
        for (i = 0; i < len - 1; i++) {
            reg[1] = (uint32_t)frame[i];
            reg[0] = 0x4;  /* CTRL: data_valid */
        }

        /* Last byte: data_valid | frame_end */
        reg[1] = (uint32_t)frame[len - 1];
        reg[0] = 0x6;  /* CTRL: data_valid | frame_end */

        /* Poll STATUS bit[0] = bridge_ready; timeout prevents hang */
        timeout = 100000;
        while (!(reg[2] & 0x1) && --timeout > 0);

        clock_gettime(CLOCK_MONOTONIC, &t2);
    } else {
        /* Fallback: HPS memory scan latency as proxy */
        volatile uint8_t sink = 0;
        int i;
        clock_gettime(CLOCK_MONOTONIC, &t1);
        for (i = 0; i < len; i++) sink ^= frame[i];
        (void)sink;
        clock_gettime(CLOCK_MONOTONIC, &t2);
    }

    return (t2.tv_sec - t1.tv_sec) * 1000000000LL + (t2.tv_nsec - t1.tv_nsec);
}

/* ============================================================================
 * Print final results
 * ============================================================================ */
void print_results(unsigned long mcnt) {
    unsigned long tot    = tp    + tn    + fp_   + fn;
    unsigned long tot_hw = tp_hw + tn_hw + fp_hw + fn_hw;

    printf("\n================================================\n");
    printf("  FINAL RESULTS SUMMARY\n");
    printf("================================================\n\n");

    /* ---- Bridge transfer latency ---- */
    printf("[LATENCY — %s]\n",
           bridge_available ? "HPS-to-FPGA Bridge Transfer per Modbus Packet"
                            : "HPS Memory Proxy per Modbus Packet (bridge unavailable)");
    if (lcnt > 0) {
        long long mn = lat[0], mx = lat[0], sm = 0;
        int i;
        for (i = 0; i < lcnt; i++) {
            sm += lat[i];
            if (lat[i] < mn) mn = lat[i];
            if (lat[i] > mx) mx = lat[i];
        }
        printf("  Samples : %d packets\n", lcnt);
        printf("  Min     : %lld ns (%.1f us)\n", mn, mn/1000.0);
        printf("  Max     : %lld ns (%.1f us)\n", mx, mx/1000.0);
        printf("  Average : %lld ns (%.1f us)\n", sm/lcnt, (sm/lcnt)/1000.0);
    } else {
        printf("  No latency samples collected.\n");
    }

    /* ---- FPGA detection latency: hardware-measured ---- */
    printf("\n[FPGA DETECTION LATENCY — Hardware-Measured (FPGA cycle counter)]\n");
    if (bridge_available && det_lcnt > 0) {
        uint16_t mn = det_lat[0], mx = det_lat[0];
        unsigned long sm = 0;
        int i;
        for (i = 0; i < det_lcnt; i++) {
            sm += det_lat[i];
            if (det_lat[i] < mn) mn = det_lat[i];
            if (det_lat[i] > mx) mx = det_lat[i];
        }
        double avg = (double)sm / det_lcnt;
        printf("  Clock     : 50 MHz (20 ns/cycle)\n");
        printf("  Samples   : %d alert events\n", det_lcnt);
        printf("  Min       : %u cycles (%.3f us)\n", mn, mn * 20.0 / 1000.0);
        printf("  Max       : %u cycles (%.3f us)\n", mx, mx * 20.0 / 1000.0);
        printf("  Average   : %.1f cycles (%.3f us)\n", avg, avg * 20.0 / 1000.0);
    } else if (!bridge_available) {
        printf("  Not available (bridge was not mapped)\n");
    } else {
        printf("  No detection events recorded.\n");
    }

    /* ---- Per-type detection counts (all modes) ---- */
    printf("\n[DETECTION COUNTS — Software IDS]\n");
    printf("  Normal        : %lu\n", sw_normal_cnt);
    printf("  FC Injection  : %lu\n", sw_fc_cnt);
    printf("  CMD Injection : %lu\n", sw_cmd_cnt);
    printf("  Total Modbus  : %lu\n", mcnt);

    printf("\n[DETECTION COUNTS — FPGA Hardware IDS]\n");
    if (bridge_available) {
        printf("  Normal        : %lu\n", hw_normal_cnt);
        printf("  FC Injection  : %lu\n", hw_fc_cnt);
        printf("  CMD Injection : %lu\n", hw_cmd_cnt);
        printf("  Total Modbus  : %lu\n", mcnt);
    } else {
        printf("  Not available (bridge was not mapped)\n");
    }

    /* ---- Confusion matrix + metrics: modes 0 and 1 only ---- */
    if (gt_mode != 2) {
        printf("\n[CONFUSION MATRIX — Software IDS]\n");
        printf("  True Positive  (TP): %lu\n", tp);
        printf("  True Negative  (TN): %lu\n", tn);
        printf("  False Positive (FP): %lu\n", fp_);
        printf("  False Negative (FN): %lu\n", fn);
        if (tot > 0) {
            double acc  = 100.0*(tp+tn)/tot;
            double prec = (tp+fp_)>0  ? 100.0*tp/(tp+fp_) : 0.0;
            double rec  = (tp+fn)>0   ? 100.0*tp/(tp+fn)  : 0.0;
            double f1   = (prec+rec)>0 ? 2.0*prec*rec/(prec+rec) : 0.0;
            printf("\n[METRICS — Software IDS]\n");
            printf("  Accuracy  : %.2f%%\n", acc);
            printf("  Precision : %.2f%%\n", prec);
            printf("  Recall    : %.2f%%\n", rec);
            printf("  F1-Score  : %.2f%%\n", f1);
        }

        printf("\n[CONFUSION MATRIX — FPGA Hardware IDS]\n");
        if (bridge_available) {
            printf("  True Positive  (TP): %lu\n", tp_hw);
            printf("  True Negative  (TN): %lu\n", tn_hw);
            printf("  False Positive (FP): %lu\n", fp_hw);
            printf("  False Negative (FN): %lu\n", fn_hw);
            if (tot_hw > 0) {
                double acc  = 100.0*(tp_hw+tn_hw)/tot_hw;
                double prec = (tp_hw+fp_hw)>0  ? 100.0*tp_hw/(tp_hw+fp_hw) : 0.0;
                double rec  = (tp_hw+fn_hw)>0  ? 100.0*tp_hw/(tp_hw+fn_hw) : 0.0;
                double f1   = (prec+rec)>0 ? 2.0*prec*rec/(prec+rec) : 0.0;
                printf("\n[METRICS — FPGA Hardware IDS]\n");
                printf("  Accuracy  : %.2f%%\n", acc);
                printf("  Precision : %.2f%%\n", prec);
                printf("  Recall    : %.2f%%\n", rec);
                printf("  F1-Score  : %.2f%%\n", f1);
            }
        } else {
            printf("  Not available (bridge was not mapped)\n");
        }
    }

    /* ---- Mixed mode confusion matrix: SW as ground truth vs FPGA HW ---- */
    if (gt_mode == 2) {
        printf("\n[CONFUSION MATRIX — FPGA HW vs SW (SW = ground truth, mode 2)]\n");
        if (bridge_available) {
            unsigned long mix_tot = mix_tp + mix_tn + mix_fp + mix_fn;
            printf("  True Positive  (TP) SW=atk  HW=atk  : %lu\n", mix_tp);
            printf("  True Negative  (TN) SW=norm HW=norm : %lu\n", mix_tn);
            printf("  False Positive (FP) SW=norm HW=atk  : %lu\n", mix_fp);
            printf("  False Negative (FN) SW=atk  HW=norm : %lu\n", mix_fn);
            if (mix_tot > 0) {
                double acc  = 100.0*(mix_tp+mix_tn)/mix_tot;
                double prec = (mix_tp+mix_fp)>0 ? 100.0*mix_tp/(mix_tp+mix_fp) : 0.0;
                double rec  = (mix_tp+mix_fn)>0 ? 100.0*mix_tp/(mix_tp+mix_fn) : 0.0;
                double f1   = (prec+rec)>0 ? 2.0*prec*rec/(prec+rec) : 0.0;
                printf("\n[METRICS — FPGA HW IDS (mixed mode)]\n");
                printf("  Accuracy  : %.2f%%\n", acc);
                printf("  Precision : %.2f%%\n", prec);
                printf("  Recall    : %.2f%%\n", rec);
                printf("  F1-Score  : %.2f%%\n", f1);
            }
            printf("\n[ATTACK TYPE AGREEMENT — SW vs FPGA HW (among TP packets)]\n");
            printf("  FC  correct  (SW=FC,  HW=FC)  : %lu\n", mix_fc_correct);
            printf("  CMD correct  (SW=CMD, HW=CMD) : %lu\n", mix_cmd_correct);
            printf("  FC  as CMD   (SW=FC,  HW=CMD) : %lu\n", mix_fc_as_cmd);
            printf("  CMD as FC    (SW=CMD, HW=FC)  : %lu\n", mix_cmd_as_fc);
        } else {
            printf("  Not available (bridge was not mapped)\n");
        }
    }

    printf("\n================================================\n");
}

/* ============================================================================
 * main
 * ============================================================================ */
int main(int argc, char *argv[]) {
    uint8_t buf[MAX_FRAME_SIZE];
    ssize_t len;
    unsigned long mcnt = 0;

    if (argc < 2 || atoi(argv[1]) < 0 || atoi(argv[1]) > 2) {
        fprintf(stderr, "Usage: %s <0|1|2>\n", argv[0]);
        fprintf(stderr, "  0 = normal   (use with normal_traffic.py)\n");
        fprintf(stderr, "  1 = attack   (use with fc_inject.py / cmd_inject.py)\n");
        fprintf(stderr, "  2 = mixed    (use with mixed_traffic.py)\n");
        return 1;
    }
    gt_mode = atoi(argv[1]);

    static const char *gt_labels[] = {
        "NORMAL — all packets expected clean",
        "ATTACK — all packets expected malicious",
        "MIXED  — no fixed ground truth (use detection counts to verify)"
    };

    printf("=================================================\n");
    printf("  HPS AXI4 Ethernet Bridge - Modbus IDS\n");
    printf("  Noe S Setenta Jr . MSU-IIT . 2026\n");
    printf("=================================================\n\n");
    printf("[INFO] Mode %d: %s\n", gt_mode, gt_labels[gt_mode]);
    printf("[INFO] Press Ctrl+C to stop and print results.\n\n");

    signal(SIGINT, sigint);

    /* Try bridge — non-fatal */
    bridge_available = try_map_bridge();
    if (bridge_available) {
        volatile uint32_t *reg = (volatile uint32_t *)bridge_reg;
        printf("[INFO] AXI4 Bridge mapped at 0x%08lX\n", LW_BRIDGE_BASE);
        /* Initialize FPGA whitelist: addr_end[31:16] | addr_start[15:0] */
        reg[3] = ((uint32_t)(REG_ADDR_END) << 16) | (uint32_t)(REG_ADDR_START);
        printf("[INFO] FPGA whitelist set: 0x%04X – 0x%04X\n",
               REG_ADDR_START, REG_ADDR_END);
        reg[5] = 0x1;  /* ALERT_CLR — discard any stale alert from a previous run */
    } else {
        printf("[INFO] AXI4 Bridge not available — running software IDS mode\n");
    }

    /* Open raw socket */
    int sock = socket(AF_PACKET, SOCK_RAW, htons(ETH_P_ALL));
    if (sock < 0) { perror("[ERROR] socket"); return 1; }

    struct ifreq ifr;
    memset(&ifr, 0, sizeof(ifr));
    strncpy(ifr.ifr_name, "eth0", IFNAMSIZ-1);
    ioctl(sock, SIOCGIFINDEX, &ifr);

    struct sockaddr_ll sa;
    memset(&sa, 0, sizeof(sa));
    sa.sll_family   = AF_PACKET;
    sa.sll_protocol = htons(ETH_P_ALL);
    sa.sll_ifindex  = ifr.ifr_ifindex;
    bind(sock, (struct sockaddr*)&sa, sizeof(sa));

    struct timeval tv = {1, 0};
    setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));

    int bufsize = 4*1024*1024;
    setsockopt(sock, SOL_SOCKET, SO_RCVBUF, &bufsize, sizeof(bufsize));

    printf("[INFO] Raw socket on eth0\n");
    printf("[INFO] Forwarding frames to FPGA...\n\n");

    /* CSV log of per-packet measurements (for histogram/analysis on the PC) */
    FILE *csv = fopen("bridge_latency.csv", "w");
    if (csv) {
        fprintf(csv, "index,bytes,bridge_ns,det_cycles,sw_label,hw_label\n");
        printf("[INFO] Logging per-packet data to bridge_latency.csv\n");
    } else {
        perror("[WARN] could not open bridge_latency.csv");
    }

    while (running) {
        len = recv(sock, buf, MAX_FRAME_SIZE, 0);
        if (len < 0) {
            if (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR)
                continue;
            break;
        }
        if (len == 0) continue;
        if (!is_modbus(buf, (int)len)) continue;

        mcnt++;

        /* Measure bridge transfer latency */
        long long ns = measure_transfer(buf, (int)len);

        /* Hardware detection — ALERT_STATUS bits + detection cycle count */
        uint16_t det_cycles = 0;
        int hw_fc = 0, hw_cmd = 0;
        int hw_alert = read_fpga_alert(&det_cycles, &hw_fc, &hw_cmd);

        /* Software classification: 0=NORMAL, 1=FC_INJ, 2=CMD_INJ */
        int sw_type = classify_packet(buf, (int)len);
        int alert   = (sw_type != 0);

        /* Per-type SW counts (all modes) */
        if      (sw_type == 0) sw_normal_cnt++;
        else if (sw_type == 1) sw_fc_cnt++;
        else                   sw_cmd_cnt++;

        /* Per-type HW counts (all modes, bridge only) */
        if (hw_alert >= 0) {
            if      (hw_alert == 0) hw_normal_cnt++;
            else if (hw_fc)         hw_fc_cnt++;
            else                    hw_cmd_cnt++;  /* hw_cmd=1, or no type bit — label = CMD_INJ */
        }

        /* SW confusion matrix (modes 0 and 1 only) */
        if (gt_mode != 2) {
            if      (gt_mode == 1 && alert == 1) tp++;
            else if (gt_mode == 0 && alert == 0) tn++;
            else if (gt_mode == 0 && alert == 1) fp_++;
            else if (gt_mode == 1 && alert == 0) fn++;
        }

        /* HW confusion matrix (modes 0 and 1, bridge only) */
        if (gt_mode != 2 && hw_alert >= 0) {
            if      (gt_mode == 1 && hw_alert == 1) tp_hw++;
            else if (gt_mode == 0 && hw_alert == 0) tn_hw++;
            else if (gt_mode == 0 && hw_alert == 1) fp_hw++;
            else if (gt_mode == 1 && hw_alert == 0) fn_hw++;
        }

        /* Mixed mode (mode 2): SW as ground truth vs FPGA HW */
        if (gt_mode == 2 && hw_alert >= 0) {
            int sw_attack = (sw_type != 0);
            int hw_attack = (hw_alert == 1);
            if      ( sw_attack &&  hw_attack) mix_tp++;
            else if (!sw_attack && !hw_attack) mix_tn++;
            else if (!sw_attack &&  hw_attack) mix_fp++;
            else                               mix_fn++;

            /* Per-type agreement when both agree it's an attack */
            if (sw_attack && hw_attack) {
                if      (sw_type == 1 && hw_fc)  mix_fc_correct++;
                else if (sw_type == 2 && !hw_fc) mix_cmd_correct++;
                else if (sw_type == 1 && !hw_fc) mix_fc_as_cmd++;
                else if (sw_type == 2 && hw_fc)  mix_cmd_as_fc++;
            }
        }

        /* Store latency samples */
        if (lcnt < MAX_SAMPLES) lat[lcnt++] = ns;
        if (hw_alert == 1 && det_lcnt < MAX_SAMPLES)
            det_lat[det_lcnt++] = det_cycles;

        /* Per-packet log */
        const char *sw_lbl = sw_type == 0 ? "NORMAL " :
                             sw_type == 1 ? "FC_INJ " : "CMD_INJ";
        const char *hw_lbl = hw_alert <  0 ? "N/A    " :
                             hw_alert == 0 ? "NORMAL " :
                             hw_fc         ? "FC_INJ " : "CMD_INJ";

        if (gt_mode != 2)
            printf("[MODBUS] #%lu | %zd bytes | %lld ns (%.1f us) | SW:%s HW:%s | GT:%s\n",
                   mcnt, len, ns, ns/1000.0, sw_lbl, hw_lbl,
                   gt_mode == 1 ? "ATTACK" : "normal");
        else
            printf("[MODBUS] #%lu | %zd bytes | %lld ns (%.1f us) | SW:%s HW:%s\n",
                   mcnt, len, ns, ns/1000.0, sw_lbl, hw_lbl);
        fflush(stdout);

        /* One row per packet in the CSV log */
        if (csv)
            fprintf(csv, "%lu,%zd,%lld,%u,%s,%s\n",
                    mcnt, len, ns, det_cycles, sw_lbl, hw_lbl);
    }

    if (csv) {
        fclose(csv);
        printf("[INFO] Saved per-packet data to bridge_latency.csv\n");
    }

    print_results(mcnt);
    close(sock);
    return 0;
}