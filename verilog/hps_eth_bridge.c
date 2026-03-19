/*
 * hps_eth_bridge.c
 * ============================================================================
 * Runs on HPS ARM Cortex-A9. Receives Ethernet frames on eth0 and forwards
 * each byte to the FPGA via the AXI4 Lightweight HPS-to-FPGA Bridge.
 *
 * Bridge interface: AXI4, 64-bit data bus (fpga_lwhps2fpga_wdata[63:0])
 * Data word format written per byte:
 *   Bit [63] = frame_start  (1 = first byte of frame)
 *   Bit [62] = frame_end    (1 = last byte of frame)
 *   Bits[7:0]= data byte
 *
 * Build: gcc -O2 -o hps_eth_bridge hps_eth_bridge.c
 * Run:   sudo ./hps_eth_bridge
 *
 * Author: Noe S Setenta Jr — MSU-IIT Thesis 2026
 * ============================================================================
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/ioctl.h>
#include <net/if.h>
#include <netpacket/packet.h>
#include <arpa/inet.h>
#include <signal.h>
#include <stdint.h>

/* ============================================================================
 * LIGHTWEIGHT HPS-TO-FPGA BRIDGE BASE ADDRESS (Cyclone V SoC — fixed)
 * ============================================================================ */
#define LW_BRIDGE_BASE   0xFF200000UL
#define LW_BRIDGE_SPAN   0x00200000UL
#define BRIDGE_OFFSET    0x00000000UL

/* AXI4 bridge uses 64-bit data — map as uint64_t */
#define MAX_FRAME_SIZE   1518
#define ETH_INTERFACE    "eth0"

volatile uint64_t *bridge_reg = NULL;
volatile int running = 1;

void handle_sigint(int sig) {
    (void)sig;
    running = 0;
    printf("\n[INFO] Stopping...\n");
}

int map_bridge(void) {
    int fd;
    void *mapped;

    fd = open("/dev/mem", O_RDWR | O_SYNC);
    if (fd < 0) {
        perror("[ERROR] Cannot open /dev/mem (run as root)");
        return -1;
    }

    mapped = mmap(NULL, LW_BRIDGE_SPAN,
                  PROT_READ | PROT_WRITE, MAP_SHARED,
                  fd, LW_BRIDGE_BASE);
    close(fd);

    if (mapped == MAP_FAILED) {
        perror("[ERROR] mmap failed");
        return -1;
    }

    bridge_reg = (volatile uint64_t *)((uint8_t *)mapped + BRIDGE_OFFSET);
    printf("[INFO] AXI4 Bridge mapped at 0x%08lX\n", (unsigned long)LW_BRIDGE_BASE);
    return 0;
}

/* Write one byte to FPGA via AXI4 bridge
 * 64-bit word format:
 *   Bit [63] = frame_start
 *   Bit [62] = frame_end
 *   Bits[7:0]= byte value                                                    */
static inline void write_byte(uint8_t val, int is_first, int is_last) {
    uint64_t word = (uint64_t)val;
    if (is_first) word |= (1ULL << 63);
    if (is_last)  word |= (1ULL << 62);
    *bridge_reg = word;
    usleep(2);  /* 2µs per byte — allows AXI4 handshake to complete */
}

void forward_frame(const uint8_t *frame, int length) {
    int i;
    for (i = 0; i < length; i++)
        write_byte(frame[i], (i == 0), (i == length - 1));
}

int open_raw_socket(void) {
    int sock;
    struct sockaddr_ll saddr;
    struct ifreq ifr;

    sock = socket(AF_PACKET, SOCK_RAW, htons(ETH_P_ALL));
    if (sock < 0) { perror("[ERROR] socket()"); return -1; }

    memset(&ifr, 0, sizeof(ifr));
    strncpy(ifr.ifr_name, ETH_INTERFACE, IFNAMSIZ - 1);
    if (ioctl(sock, SIOCGIFINDEX, &ifr) < 0) {
        perror("[ERROR] SIOCGIFINDEX"); close(sock); return -1;
    }

    memset(&saddr, 0, sizeof(saddr));
    saddr.sll_family   = AF_PACKET;
    saddr.sll_protocol = htons(ETH_P_ALL);
    saddr.sll_ifindex  = ifr.ifr_ifindex;

    if (bind(sock, (struct sockaddr *)&saddr, sizeof(saddr)) < 0) {
        perror("[ERROR] bind()"); close(sock); return -1;
    }

    printf("[INFO] Raw socket on %s\n", ETH_INTERFACE);
    return sock;
}

int is_modbus(const uint8_t *f, int len) {
    if (len < 54) return 0;
    if (f[12] != 0x08 || f[13] != 0x00) return 0;
    if (f[23] != 0x06) return 0;
    return (((uint16_t)f[36] << 8) | f[37]) == 502;
}

int main(void) {
    int sock;
    uint8_t buf[MAX_FRAME_SIZE];
    ssize_t len;
    unsigned long total = 0, modbus = 0;

    printf("=================================================\n");
    printf("  HPS AXI4 Ethernet Bridge — Modbus IDS\n");
    printf("  Noe S Setenta Jr · MSU-IIT · 2026\n");
    printf("=================================================\n\n");

    signal(SIGINT, handle_sigint);

    if (map_bridge() != 0) return EXIT_FAILURE;
    sock = open_raw_socket();
    if (sock < 0) return EXIT_FAILURE;

    printf("[INFO] Forwarding frames to FPGA. Press Ctrl+C to stop.\n\n");

    while (running) {
        len = recv(sock, buf, MAX_FRAME_SIZE, 0);
        if (len < 0) { if (errno == EINTR) continue; break; }
        if (len == 0) continue;

        total++;
        if (is_modbus(buf, (int)len)) {
            modbus++;
            printf("[MODBUS] #%lu: %zd bytes\n", total, len);
        }

        forward_frame(buf, (int)len);

        if (total % 100 == 0)
            printf("[STATS] Total: %lu | Modbus: %lu\n", total, modbus);
    }

    printf("\n[DONE] Total: %lu | Modbus: %lu\n", total, modbus);
    close(sock);
    return EXIT_SUCCESS;
}