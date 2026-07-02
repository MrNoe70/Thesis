
"""
============================================================================
Mixed Modbus/TCP Traffic Generator
============================================================================
Purpose : Sends a randomized mix of normal, FC injection, and command
          injection packets in a single stream. Each packet is chosen
          randomly so no fixed pattern exists, simulating realistic
          attack-mixed traffic conditions.

Author  : Noe S Setenta Jr
Usage   : python mixed_traffic.py -n 100
          python mixed_traffic.py -n 1000 -d 0.3
          python mixed_traffic.py -n 500 --ratio 60 20 20
          python mixed_traffic.py -n 100 --seed 42
============================================================================
"""

from scapy.all import sendp, Ether, IP, TCP, Raw
import struct
import time
import argparse
import random

# ===========================================================================
# Network configuration
# ===========================================================================
PLC_IP      = "192.168.1.50"
SOURCE_IP   = "192.168.1.100"
PLC_PORT    = 502
SOURCE_PORT = 50000
DST_MAC     = "12:34:56:78:90:12"
SRC_MAC     = "11:22:33:44:55:66"
IFACE       = "Ethernet 2"

# ===========================================================================
# Whitelist boundaries -- must match FPGA hps_bridge_rx
# ===========================================================================
WLIST_START = 0x0000
WLIST_END   = 0x00FF

# Invalid function codes for FC injection
INVALID_FCS = [0x99, 0xAB, 0xFF, 0x20, 0x7F, 0x90, 0xCC, 0xDD, 0xEE, 0x55]

# Unauthorized addresses for CMD injection (outside whitelist)
BAD_ADDRS   = [0x0100, 0x0200, 0xFFFF, 0x1000, 0x0500,
               0x0150, 0x0300, 0x8000, 0x0F00, 0x7FFF]

# ===========================================================================
# Packet builders
# ===========================================================================

def _base():
    return (Ether(dst=DST_MAC, src=SRC_MAC) /
            IP(src=SOURCE_IP, dst=PLC_IP) /
            TCP(sport=SOURCE_PORT, dport=PLC_PORT, flags="PA"))

def _mbap(tid, pdu):
    return struct.pack(">HHHB", tid, 0, 1 + len(pdu), 0x01) + pdu


def build_normal(tid):
    # Exercises all eleven whitelisted function codes (must match FPGA FSM):
    #   reads 01-04, write-single 05/06, status/diagnostic reads 07/08/18,
    #   and multi-element writes 0F/10.
    choice = random.randint(0, 4)

    if choice == 0:
        # Read request (FC 01-04)
        fc   = random.choice([0x01, 0x02, 0x03, 0x04])
        addr = random.randint(WLIST_START, WLIST_END)
        qty  = random.randint(1, 10)
        pdu  = struct.pack(">BHH", fc, addr, qty)

    elif choice == 1:
        # Write single coil or register to authorized address
        fc   = random.choice([0x05, 0x06])
        addr = random.randint(WLIST_START, WLIST_END)
        val  = 0xFF00 if fc == 0x05 else random.randint(0, 0xFFFF)
        pdu  = struct.pack(">BHH", fc, addr, val)

    elif choice == 2:
        # Write multiple coils within whitelist
        qty  = random.randint(1, 8)
        addr = random.randint(WLIST_START, max(WLIST_START, WLIST_END - qty + 1))
        bc   = (qty + 7) // 8
        pdu  = struct.pack(">BHHB", 0x0F, addr, qty, bc) + b'\xFF' * bc

    elif choice == 3:
        # Write multiple registers within whitelist
        qty  = random.randint(1, 4)
        addr = random.randint(WLIST_START, max(WLIST_START, WLIST_END - qty + 1))
        bc   = qty * 2
        vals = struct.pack(">" + "H" * qty, *([0x1234] * qty))
        pdu  = struct.pack(">BHHB", 0x10, addr, qty, bc) + vals

    else:
        # Status / diagnostic reads with no whitelist address field (FC 07, 08, 18).
        # These are whitelisted non-write codes, so they classify as NORMAL.
        fc = random.choice([0x07, 0x08, 0x18])
        if fc == 0x07:
            # Read Exception Status: function code only, no data field
            pdu = struct.pack(">B", 0x07)
        elif fc == 0x08:
            # Diagnostics: sub-function (0x0000 = Return Query Data) + data word
            pdu = struct.pack(">BHH", 0x08, 0x0000, random.randint(0, 0xFFFF))
        else:
            # Read FIFO Queue: FIFO pointer address within the whitelist range
            pdu = struct.pack(">BH", 0x18, random.randint(WLIST_START, WLIST_END))

    return _base() / Raw(load=_mbap(tid, pdu))


def build_fc_injection(tid):
    fc   = random.choice(INVALID_FCS)
    addr = random.randint(0, 0xFFFF)
    qty  = random.randint(1, 10)
    pdu  = struct.pack(">BHH", fc, addr, qty)
    return _base() / Raw(load=_mbap(tid, pdu))


def build_cmd_injection(tid):
    choice = random.randint(0, 1)
    if choice == 0:
        # Write single to unauthorized address
        fc   = random.choice([0x05, 0x06])
        addr = random.choice(BAD_ADDRS)
        val  = 0xFF00 if fc == 0x05 else random.randint(0, 0xFFFF)
        pdu  = struct.pack(">BHH", fc, addr, val)
    else:
        # Write multiple coils that overflow the whitelist
        addr = random.randint(WLIST_END - 5, WLIST_END)
        qty  = random.randint(10, 32)
        bc   = (qty + 7) // 8
        pdu  = struct.pack(">BHHB", 0x0F, addr, qty, bc) + b'\xFF' * bc

    return _base() / Raw(load=_mbap(tid, pdu))


# ===========================================================================
# Main
# ===========================================================================

def run(num_packets, delay, w_normal, w_fc, w_cmd, seed, iface, target_ip):
    if seed is not None:
        random.seed(seed)
        print("[INFO] Seed fixed: {} (reproducible run)".format(seed))
    else:
        s = random.randint(0, 0xFFFFFF)
        random.seed(s)
        print("[INFO] Random seed: {} (save to reproduce)".format(s))

    print()
    print("=" * 70)
    print("  MIXED MODBUS/TCP TRAFFIC GENERATOR")
    print("=" * 70)
    print("  Target     : {}:{}".format(target_ip, PLC_PORT))
    print("  Interface  : {}".format(iface))
    print("  Packets    : {}".format(num_packets))
    print("  Delay      : {} s".format(delay))
    print("  Weights    : Normal={}  FC_Inj={}  CMD_Inj={}".format(
          w_normal, w_fc, w_cmd))
    print("=" * 70)
    print()

    cnt  = {"NORMAL": 0, "FC_INJ": 0, "CMD_INJ": 0}
    tid  = random.randint(1, 1000)
    cats = ["NORMAL", "FC_INJ", "CMD_INJ"]
    wts  = [w_normal, w_fc, w_cmd]

    # Override global PLC_IP for packet building
    global PLC_IP
    original_ip = PLC_IP
    PLC_IP = target_ip

    for i in range(1, num_packets + 1):
        cat = random.choices(cats, weights=wts, k=1)[0]
        cnt[cat] += 1

        if   cat == "NORMAL":  pkt = build_normal(tid)
        elif cat == "FC_INJ":  pkt = build_fc_injection(tid)
        else:                  pkt = build_cmd_injection(tid)

        sendp(pkt, iface=iface, verbose=False)

        print("[{:>5}/{}]  {}".format(i, num_packets, cat))

        tid = (tid % 65535) + 1
        if i < num_packets:
            time.sleep(delay)

    # Restore original IP
    PLC_IP = original_ip

    print()
    print("=" * 70)
    print("  TRANSMISSION COMPLETE")
    print("=" * 70)
    print("  Normal        : {} ({:.1f}%)".format(
          cnt["NORMAL"],  100 * cnt["NORMAL"]  / num_packets))
    print("  FC Injection  : {} ({:.1f}%)".format(
          cnt["FC_INJ"],  100 * cnt["FC_INJ"]  / num_packets))
    print("  CMD Injection : {} ({:.1f}%)".format(
          cnt["CMD_INJ"], 100 * cnt["CMD_INJ"] / num_packets))
    print("=" * 70)


def main():
    global PLC_IP  # Declare global at the start of main

    parser = argparse.ArgumentParser(
        description="Mixed Modbus/TCP traffic generator for FPGA IDS",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="""
Examples:
  python mixed_traffic.py -n 100
  python mixed_traffic.py -n 1000 -d 0.2
  python mixed_traffic.py -n 500 --ratio 60 20 20
  python mixed_traffic.py -n 100 --seed 42
  python mixed_traffic.py -n 200 --iface eth0
        """)

    parser.add_argument("-n", "--num-packets", type=int, default=100,
        help="Total packets to send (default: 100)")
    parser.add_argument("-d", "--delay", type=float, default=0.5,
        help="Delay in seconds between packets (default: 0.5)")
    parser.add_argument("--ratio", nargs=3, type=int,
        default=[60, 20, 20], metavar=("NORMAL", "FC", "CMD"),
        help="Weights for each packet type (default: 60 20 20)")
    parser.add_argument("--seed", type=int, default=None,
        help="Fix random seed for reproducible runs")
    parser.add_argument("--target", type=str, default=PLC_IP,
        help="Target PLC IP (default: {})".format(PLC_IP))
    parser.add_argument("--iface", type=str, default=IFACE,
        help="Network interface (default: {})".format(IFACE))

    args = parser.parse_args()

    PLC_IP = args.target

    print()
    print("  IMPORTANT: On the DE1-SoC terminal, run first:")
    print("    ./hps_eth_bridge mixed")
    print("  Wait for the READY banner, then press Enter here.")
    print()
    input("  Press Enter to begin...")
    print()

    try:
        w = args.ratio
        run(args.num_packets, args.delay, w[0], w[1], w[2],
            args.seed, args.iface, args.target)
    except KeyboardInterrupt:
        print("\n[!] Interrupted.")
    except Exception as e:
        print("\n[!] Error: {}".format(e))
        import traceback
        traceback.print_exc()


if __name__ == "__main__":
    main()
