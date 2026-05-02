// =============================================================================
// hps_eth_bridge.c — HPS-side driver for Modbus/TCP IDS
//
// Two modes:
//   ./hps_eth_bridge          — synthetic test mode (self-contained, no PC needed)
//   ./hps_eth_bridge sniff    — real sniff mode (captures frames from eth0,
//                               forwards to FPGA; used with Python scripts on PC)
//
// Real flow (sniff mode):
//   Python PC → RJ45 → HPS eth0 → this program → FPGA bridge → eth_parser+fsm
//
// Register map (hps_bridge_rx.v, word-addressed × 4 bytes):
//   0x00  CTRL         [W]  bit0=frame_start  bit1=frame_end  bit2=data_valid
//   0x04  DATA         [W]  bits[7:0] = frame byte
//   0x08  STATUS       [R]  bit0=bridge_ready  bit1=frame_active
//   0x0C  WLIST        [W]  [31:16]=addr_end  [15:0]=addr_start
//   0x10  ALERT_STATUS [R]  bit0=pending  bit1=fc_inj  bit2=cmd_inj
//                           bits[15:8]=alert_fc  bits[31:16]=alert_addr
//   0x14  ALERT_CLR    [W]  write any to clear
//
// Compile: gcc -O2 -o hps_eth_bridge hps_eth_bridge.c
// Run:     sudo ./hps_eth_bridge          (test mode)
//          sudo ./hps_eth_bridge sniff    (sniff eth0)
//          sudo ./hps_eth_bridge sniff eth1   (sniff specific interface)
// =============================================================================

#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <signal.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/ioctl.h>
#include <net/if.h>
#include <net/ethernet.h>
#include <netpacket/packet.h>
#include <arpa/inet.h>

// ---------------------------------------------------------------------------
// H2F Lightweight AXI bridge
// ---------------------------------------------------------------------------
#define LW_BRIDGE_BASE   0xFF200000UL
#define LW_BRIDGE_SPAN   0x00001000UL

#define REG_CTRL         0x00
#define REG_DATA         0x04
#define REG_STATUS       0x08
#define REG_WLIST        0x0C
#define REG_ALERT_STATUS 0x10
#define REG_ALERT_CLR    0x14

#define CTRL_SOF         0x01
#define CTRL_DATA        0x04
#define CTRL_DATA_EOF    0x06

#define WL_START         0x0000u
#define WL_END           0x00FFu

#define FRAME_LEN        66     // synthetic test frame length

// Ethernet/IPv4 offsets checked by eth_parser (matches fixed-header layout)
#define OFF_ETHERTYPE_HI 12
#define OFF_ETHERTYPE_LO 13
#define OFF_IP_PROTO     23     // = ETH(14) + IPv4_offset(9)
#define OFF_TCP_DPORT_HI 36     // = ETH(14) + IPv4(20) + TCP_dport_offset(2)
#define OFF_TCP_DPORT_LO 37

static volatile uint32_t *g_base;
static volatile int       g_stop = 0;

// ---------------------------------------------------------------------------
// Register helpers
// ---------------------------------------------------------------------------
static inline void reg_wr(uint32_t off, uint32_t val) {
    *(volatile uint32_t *)((uint8_t *)g_base + off) = val;
}
static inline uint32_t reg_rd(uint32_t off) {
    return *(volatile uint32_t *)((uint8_t *)g_base + off);
}

static int wait_ready(void) {
    int i;
    for (i = 0; i < 2000000; i++)
        if (reg_rd(REG_STATUS) & 0x1) return 0;
    return -1;
}

// ---------------------------------------------------------------------------
// Send one frame to FPGA via hps_bridge_rx protocol
// ---------------------------------------------------------------------------
static void send_to_fpga(const uint8_t *buf, int len) {
    int i;
    reg_wr(REG_CTRL, CTRL_SOF);
    for (i = 0; i < len; i++) {
        reg_wr(REG_DATA, buf[i]);
        reg_wr(REG_CTRL, (i == len - 1) ? CTRL_DATA_EOF : CTRL_DATA);
    }
}

// ---------------------------------------------------------------------------
// Read ALERT_STATUS and print result. Returns 1 if alert detected.
// ---------------------------------------------------------------------------
static int read_and_print_alert(const char *label) {
    uint32_t status;
    int pending, fc_inj, cmd_inj;
    uint8_t  a_fc;
    uint16_t a_addr;

    if (wait_ready() < 0) {
        printf("  [TIMEOUT] %s\n", label);
        return 0;
    }
    usleep(200);   // let FSM latch settle (well within usleep resolution)

    status  = reg_rd(REG_ALERT_STATUS);
    pending = (status >> 0) & 1;
    fc_inj  = (status >> 1) & 1;
    cmd_inj = (status >> 2) & 1;
    a_fc    = (status >> 8)  & 0xFF;
    a_addr  = (status >> 16) & 0xFFFF;

    if (label)
        printf("  pending=%d  fc_inj=%d  cmd_inj=%d  FC=0x%02X  addr=0x%04X  | %s\n",
               pending, fc_inj, cmd_inj, a_fc, a_addr, label);
    else
        printf("  pending=%d  fc_inj=%d  cmd_inj=%d  FC=0x%02X  addr=0x%04X\n",
               pending, fc_inj, cmd_inj, a_fc, a_addr);

    reg_wr(REG_ALERT_CLR, 1);
    return pending;
}

// ===========================================================================
// MODE 1: SYNTHETIC TEST (no network, sends hard-coded frames)
// ===========================================================================
static void build_frame(uint8_t *buf, uint8_t fc,
                        uint16_t addr, uint8_t ethertype_lsb) {
    memset(buf, 0, FRAME_LEN);
    buf[12] = 0x08;
    buf[13] = ethertype_lsb;
    buf[23] = 0x06;
    buf[36] = 0x01;
    buf[37] = 0xF6;
    buf[60] = 0x01;
    buf[61] = fc;
    buf[62] = (addr >> 8) & 0xFF;
    buf[63] =  addr       & 0xFF;
    buf[65] = 0x01;
}

static void run_test_mode(void) {
    uint8_t frame[FRAME_LEN];
    int pass = 0, total = 0;

    printf("========================================\n");
    printf(" Modbus/TCP IDS — Synthetic Test Mode\n");
    printf(" LW bridge @ 0x%08lX\n", (unsigned long)LW_BRIDGE_BASE);
    printf("========================================\n\n");

    if (wait_ready() < 0) {
        fprintf(stderr, "ERROR: bridge not ready. Check FPGA bitstream loaded.\n"
                "  LEDR[7] and LEDR[8] should both be ON.\n");
        return;
    }
    printf("Bridge ready. Starting tests...\n\n");

    reg_wr(REG_WLIST, ((uint32_t)WL_END << 16) | WL_START);
    printf("Whitelist: 0x%04X - 0x%04X\n\n", WL_START, WL_END);

#define T(label, expect) do { \
    send_to_fpga(frame, FRAME_LEN); \
    { \
        int r = read_and_print_alert(label); \
        if (r == (expect)) pass++; \
        total++; \
    } \
} while(0)

    printf("--- Legitimate (expect no alert) ---\n");
    build_frame(frame, 0x03, 0x0010, 0x00); T("FC=03 Read Hold Reg  addr=0x0010", 0);
    build_frame(frame, 0x01, 0x0050, 0x00); T("FC=01 Read Coils     addr=0x0050", 0);
    build_frame(frame, 0x02, 0x0000, 0x00); T("FC=02 Read Discrete  addr=0x0000", 0);
    build_frame(frame, 0x04, 0x00FF, 0x00); T("FC=04 Read Input Reg addr=0x00FF", 0);
    build_frame(frame, 0x05, 0x0080, 0x00); T("FC=05 Write Coil     addr=0x0080", 0);
    build_frame(frame, 0x06, 0x0050, 0x00); T("FC=06 Write Reg      addr=0x0050", 0);
    build_frame(frame, 0x10, 0x00A0, 0x00); T("FC=10 Write Multi    addr=0x00A0", 0);

    printf("\n--- CMD Injection (expect alert, cmd_inj=1) ---\n");
    build_frame(frame, 0x06, 0x0200, 0x00); T("FC=06 Write Reg   addr=0x0200 (ATTACK)", 1);
    build_frame(frame, 0x0F, 0x1000, 0x00); T("FC=0F Multi Coil  addr=0x1000 (ATTACK)", 1);
    build_frame(frame, 0x10, 0x0100, 0x00); T("FC=10 Multi Reg   addr=0x0100 (ATTACK)", 1);
    build_frame(frame, 0x05, 0xFFFF, 0x00); T("FC=05 Write Coil  addr=0xFFFF (ATTACK)", 1);

    printf("\n--- FC Injection (expect alert, fc_inj=1) ---\n");
    build_frame(frame, 0xAA, 0x0010, 0x00); T("FC=0xAA unknown (ATTACK)", 1);
    build_frame(frame, 0xFF, 0x0010, 0x00); T("FC=0xFF unknown (ATTACK)", 1);
    build_frame(frame, 0x07, 0x0010, 0x00); T("FC=0x07 unknown (ATTACK)", 1);

    printf("\n--- Parse Error (ARP, expect no modbus alert) ---\n");
    build_frame(frame, 0x03, 0x0010, 0x06); T("ARP EtherType=0x0806 (parse error)", 0);

#undef T

    printf("\n========================================\n");
    printf(" Results: %d PASS, %d FAIL  (of %d)\n", pass, total - pass, total);
    printf(pass == total ? " ALL TESTS PASSED\n" : " SOME TESTS FAILED\n");
    printf("========================================\n");
}

// ===========================================================================
// MODE 2: REAL SNIFF — capture frames from network, forward to FPGA
// ===========================================================================
static void sig_handler(int s) { (void)s; g_stop = 1; }

static void run_sniff_mode(const char *ifname) {
    int sock;
    struct ifreq ifr;
    struct packet_mreq mreq;
    uint8_t buf[2048];
    int frame_count = 0, alert_count = 0;

    // Open raw socket (all EtherTypes)
    sock = socket(AF_PACKET, SOCK_RAW, htons(ETH_P_ALL));
    if (sock < 0) {
        perror("socket AF_PACKET");
        fprintf(stderr, "Hint: run as root (sudo)\n");
        return;
    }

    // Bind to named interface
    memset(&ifr, 0, sizeof(ifr));
    strncpy(ifr.ifr_name, ifname, IFNAMSIZ - 1);
    if (ioctl(sock, SIOCGIFINDEX, &ifr) < 0) {
        perror("ioctl SIOCGIFINDEX");
        fprintf(stderr, "Check interface name (e.g. eth0, eth1)\n");
        close(sock);
        return;
    }

    struct sockaddr_ll sll;
    memset(&sll, 0, sizeof(sll));
    sll.sll_family   = AF_PACKET;
    sll.sll_ifindex  = ifr.ifr_ifindex;
    sll.sll_protocol = htons(ETH_P_ALL);
    if (bind(sock, (struct sockaddr *)&sll, sizeof(sll)) < 0) {
        perror("bind");
        close(sock);
        return;
    }

    // Enable promiscuous mode so we see all frames
    memset(&mreq, 0, sizeof(mreq));
    mreq.mr_ifindex = ifr.ifr_ifindex;
    mreq.mr_type    = PACKET_MR_PROMISC;
    setsockopt(sock, SOL_PACKET, PACKET_ADD_MEMBERSHIP, &mreq, sizeof(mreq));

    // Suppress HPS from RST-ing incoming TCP connections to port 502
    system("iptables -A OUTPUT -p tcp --tcp-flags RST RST -d 192.168.1.100 -j DROP 2>/dev/null");

    signal(SIGINT,  sig_handler);
    signal(SIGTERM, sig_handler);

    printf("========================================\n");
    printf(" Modbus/TCP IDS — Sniff Mode\n");
    printf(" Interface : %s\n", ifname);
    printf(" Whitelist : 0x%04X - 0x%04X\n", WL_START, WL_END);
    printf(" Ctrl+C to stop\n");
    printf("========================================\n\n");

    reg_wr(REG_WLIST, ((uint32_t)WL_END << 16) | WL_START);

    while (!g_stop) {
        int len = recv(sock, buf, sizeof(buf), 0);
        if (len < 0) {
            if (errno == EINTR) break;
            perror("recv");
            break;
        }

        // Minimum frame check: need at least up to Modbus payload start (byte 65)
        if (len < 60) continue;

        // Only forward IPv4/TCP frames on port 502 (let FPGA decide parse_error)
        // This avoids flooding the bridge with ARP, ICMP, etc. from the HPS itself.
        // Remove this filter if you want to test parse_error with the Python scripts.
        uint16_t ethertype = ((uint16_t)buf[12] << 8) | buf[13];
        if (ethertype != 0x0800) continue;   // not IPv4 → skip
        if (buf[23] != 0x06) continue;        // not TCP  → skip
        uint16_t dport = ((uint16_t)buf[36] << 8) | buf[37];
        if (dport != 502) continue;           // not port 502 → skip

        frame_count++;

        // Forward to FPGA
        if (wait_ready() < 0) {
            fprintf(stderr, "[WARN] Bridge timeout before frame %d\n", frame_count);
            continue;
        }

        send_to_fpga(buf, len);

        // Read result
        if (wait_ready() < 0) {
            fprintf(stderr, "[WARN] Bridge timeout after frame %d\n", frame_count);
            continue;
        }
        usleep(200);

        uint32_t status = reg_rd(REG_ALERT_STATUS);
        int pending = (status >> 0) & 1;
        int fc_inj  = (status >> 1) & 1;
        int cmd_inj = (status >> 2) & 1;
        uint8_t  a_fc   = (status >> 8)  & 0xFF;
        uint16_t a_addr = (status >> 16) & 0xFFFF;

        if (pending) {
            alert_count++;
            printf("[ALERT #%d] Frame #%d  %s  FC=0x%02X  addr=0x%04X\n",
                   alert_count, frame_count,
                   fc_inj ? "FC_INJECTION " : "CMD_INJECTION",
                   a_fc, a_addr);
            reg_wr(REG_ALERT_CLR, 1);
        } else {
            printf("[OK]        Frame #%d  FC=0x%02X  addr=0x%04X\n",
                   frame_count, buf[61], ((uint16_t)buf[62] << 8) | buf[63]);
        }
        fflush(stdout);
    }

    // Restore iptables
    system("iptables -D OUTPUT -p tcp --tcp-flags RST RST -d 192.168.1.100 -j DROP 2>/dev/null");
    close(sock);
    printf("\n--- Sniff stopped: %d frames, %d alerts ---\n", frame_count, alert_count);
}

// ===========================================================================
// main
// ===========================================================================
int main(int argc, char *argv[]) {
    int fd;
    void *map;
    int sniff = 0;
    const char *ifname = "eth0";

    // Parse arguments
    if (argc >= 2) {
        if (strcmp(argv[1], "sniff") == 0 || strcmp(argv[1], "1") == 0) {
            sniff = 1;
            if (argc >= 3) ifname = argv[2];
        }
    }

    // Map LW bridge
    fd = open("/dev/mem", O_RDWR | O_SYNC);
    if (fd < 0) {
        perror("open /dev/mem");
        fprintf(stderr, "Run as root: sudo ./hps_eth_bridge\n");
        return 1;
    }
    map = mmap(NULL, LW_BRIDGE_SPAN, PROT_READ | PROT_WRITE,
               MAP_SHARED, fd, (off_t)LW_BRIDGE_BASE);
    if (map == MAP_FAILED) {
        perror("mmap");
        close(fd);
        return 1;
    }
    g_base = (volatile uint32_t *)map;

    // Verify bridge is up
    if (wait_ready() < 0) {
        fprintf(stderr,
            "ERROR: FPGA bridge not ready.\n"
            "Checks:\n"
            "  1. Bitstream loaded: dd if=modbus_ids.rbf of=/dev/fpga0 bs=1M\n"
            "  2. LEDR[8] is ON (por_reset_n)\n"
            "  3. LEDR[7] is ON (bridge_ready)\n"
            "  4. MSEL[4:0] = 01010 (SW10: 1=OFF 2=ON 3=OFF 4=ON)\n");
        munmap(map, LW_BRIDGE_SPAN);
        close(fd);
        return 1;
    }

    if (sniff)
        run_sniff_mode(ifname);
    else
        run_test_mode();

    munmap(map, LW_BRIDGE_SPAN);
    close(fd);
    return 0;
}
