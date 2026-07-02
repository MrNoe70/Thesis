#!/usr/bin/env python3
"""
============================================================================
Function Code Injection Attack Generator
============================================================================
Purpose: Generate Modbus/TCP packets with INVALID function codes
         to test IDS function code injection detection
Author: Noe S Setenta Jr
Usage: python fc_inject.py -n 100
============================================================================
"""

from scapy.all import sendp, Ether, IP, TCP, Raw, conf
import struct
import time
import argparse
conf.iface = "Ethernet 2"

# Configuration
PLC_IP = "192.168.1.50"
PLC_PORT = 502
SOURCE_IP = "192.168.1.100"
SOURCE_PORT = 50000

INVALID_FUNCTION_CODES = [
    0x99, 0xAB, 0xFF, 0x20, 0x7F, 0x90,
]

def create_fc_injection_packet(transaction_id, invalid_fc):
    eth  = Ether(dst="12:34:56:78:90:12", src="11:22:33:44:55:66")
    ip   = IP(src=SOURCE_IP, dst=PLC_IP)
    tcp  = TCP(sport=SOURCE_PORT, dport=PLC_PORT, flags="PA")
    mbap = struct.pack('>HHHB', transaction_id, 0, 6, 0x01)
    pdu  = struct.pack('>BHH', invalid_fc, 0x0000, 0x0001)
    return eth / ip / tcp / Raw(load=mbap + pdu)

def send_mixed_fc_attacks(num_attacks, delay=0.5):
    print("\n" + "="*70)
    print("FUNCTION CODE INJECTION ATTACKS")
    print("="*70)
    print(f"Target  : {PLC_IP}:{PLC_PORT}")
    print(f"Packets : {num_attacks}")
    print(f"Delay   : {delay}s")
    print("="*70 + "\n")

    for i in range(num_attacks):
        fc = INVALID_FUNCTION_CODES[i % len(INVALID_FUNCTION_CODES)]
        sendp(create_fc_injection_packet(1000 + i, fc), verbose=False)
        print(f"[{i+1:4d}/{num_attacks}] FC=0x{fc:02X} injected")
        if i < num_attacks - 1:
            time.sleep(delay)

    print("\n" + "="*70)
    print(f"✓ Sent {num_attacks} FC injection attack packets")
    print("="*70)

def send_fc_injection_attack(trans_id, fc_list=None):
    if fc_list is None:
        fc_list = INVALID_FUNCTION_CODES
    print("\n" + "="*70)
    print("FUNCTION CODE INJECTION ATTACK")
    print("="*70)
    print(f"Target: {PLC_IP}:{PLC_PORT}")
    print(f"FCs   : {[hex(fc) for fc in fc_list]}")
    print("="*70 + "\n")
    for i, fc in enumerate(fc_list):
        print(f"[{i+1}/{len(fc_list)}] FC=0x{fc:02X}")
        sendp(create_fc_injection_packet(trans_id + i, fc), verbose=False)
        print("  ✓ Sent")
        time.sleep(0.5)
    print("\n✓ Done")

def main():
    global PLC_IP
    parser = argparse.ArgumentParser(description='FC Injection Attack Generator')
    parser.add_argument('-n', '--num-attacks', type=int, default=None,
                        help='Number of attack packets to send (e.g. -n 100)')
    parser.add_argument('-d', '--delay', type=float, default=0.5,
                        help='Delay between packets in seconds (default: 0.5)')
    parser.add_argument('--fc', nargs='+', type=lambda x: int(x, 0),
                        help='Specific FCs to inject (hex, e.g. --fc 0x99 0xAB)')
    parser.add_argument('--target-ip', type=str, default=PLC_IP,
                        help=f'Target IP (default: {PLC_IP})')
    args = parser.parse_args()
    PLC_IP = args.target_ip

    print("\n⚠️  IMPORTANT: Before running:")
    print("   1. Set SW[0] = 0 on DE1-SoC (keeps alert LEDs visible)")
    print("   2. Run on HPS: ./hps_eth_bridge 1")
    print("   3. Press Enter to begin...")
    input()

    try:
        if args.num_attacks:
            send_mixed_fc_attacks(args.num_attacks, args.delay)
        elif args.fc:
            send_fc_injection_attack(1, args.fc)
        else:
            send_fc_injection_attack(1)
    except KeyboardInterrupt:
        print("\n[!] Interrupted")
    except Exception as e:
        print(f"\n[!] Error: {e}")
        import traceback; traceback.print_exc()

if __name__ == "__main__":
    main()