#!/usr/bin/env python3
"""
============================================================================
Modbus/TCP PLC Simulator
============================================================================
Purpose : Simulates a Modbus/TCP slave (PLC) at 192.168.1.50:502
          Dual-mode operation:
            1. Scapy raw sniffer  — captures sendp() frames from existing
                                    traffic generators (no TCP handshake needed)
            2. TCP socket server  — handles proper Modbus/TCP connections
          Both threads classify each packet and log to the console.

          Requirements:
            pip install scapy
          On Windows: also install Npcap from https://npcap.com

Author  : Noe S Setenta Jr
Usage   : python plc_simulator.py
          python plc_simulator.py --iface "Ethernet" --ip 192.168.1.50
          python plc_simulator.py --no-sniffer     # TCP server only
          python plc_simulator.py --no-server      # Sniffer only
============================================================================
"""

import socket
import struct
import threading
import time
import argparse
import sys
from datetime import datetime

# ─── Scapy import (soft failure so TCP-server mode still works without Npcap) ─
try:
    from scapy.all import sniff, IP, TCP, Raw, conf as scapy_conf
    SCAPY_OK = True
except ImportError:
    SCAPY_OK = False

# ─── Network / Modbus configuration ─────────────────────────────────────────
DEFAULT_IFACE  = "Ethernet"       # Change to match your NIC name
DEFAULT_IP     = "0.0.0.0"        # Listen on all interfaces
MODBUS_PORT    = 502

# Whitelist (must match FPGA IDS configuration)
WLIST_START    = 0x0000
WLIST_END      = 0x00FF

# Valid Modbus function codes per proposal whitelist
VALID_FCS      = {0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x0F, 0x10, 0x18}
WRITE_SINGLE   = {0x05, 0x06}
WRITE_MULTI    = {0x0F, 0x10}

# ─── PLC data model (simulated coils and registers) ──────────────────────────
_coils = bytearray(0x10000)   # 1 byte per coil (0 or 1)
_regs  = [0] * 0x10000        # 16-bit registers
_data_lock = threading.Lock()

# ─── Shared stats ────────────────────────────────────────────────────────────
stats = {"total": 0, "normal": 0, "fc_inject": 0, "cmd_inject": 0}
_print_lock = threading.Lock()
_seen_raw   = set()   # deduplicate between sniffer and TCP server logs


# ═══════════════════════════════════════════════════════════════════════════════
#  MODBUS PARSING & CLASSIFICATION
# ═══════════════════════════════════════════════════════════════════════════════

def parse_modbus(payload: bytes):
    """
    Parse a raw TCP payload as Modbus/TCP.
    Returns dict with parsed fields, or None if too short / not Modbus.
    """
    if len(payload) < 8:
        return None

    try:
        trans_id, proto_id, length, unit_id = struct.unpack_from(">HHHB", payload, 0)
        if proto_id != 0:          # Modbus protocol ID must be 0
            return None
        if length < 2:
            return None

        func_code = payload[7]

        # Parse address and quantity for request PDUs
        addr = qty = None
        pdu_start = 8
        pdu_len   = len(payload) - pdu_start

        if func_code in (0x01, 0x02, 0x03, 0x04, 0x05, 0x06):
            if pdu_len >= 5:
                addr = struct.unpack_from(">H", payload, pdu_start + 1)[0]
                qty  = struct.unpack_from(">H", payload, pdu_start + 3)[0]
        elif func_code in (0x0F, 0x10):
            if pdu_len >= 5:
                addr = struct.unpack_from(">H", payload, pdu_start + 1)[0]
                qty  = struct.unpack_from(">H", payload, pdu_start + 3)[0]

        return {
            "trans_id":  trans_id,
            "unit_id":   unit_id,
            "func_code": func_code,
            "addr":      addr,
            "qty":       qty,
        }
    except struct.error:
        return None


def classify(fc, addr, qty) -> str:
    """
    Returns 'NORMAL', 'FC_INJECT', or 'CMD_INJECT'.
    Mirrors the FPGA FSM logic exactly.
    """
    if fc not in VALID_FCS:
        return "FC_INJECT"

    if fc in WRITE_SINGLE and addr is not None:
        if addr < WLIST_START or addr > WLIST_END:
            return "CMD_INJECT"

    if fc in WRITE_MULTI and addr is not None and qty is not None:
        if addr < WLIST_START or addr > WLIST_END:
            return "CMD_INJECT"
        if (addr + qty - 1) > WLIST_END:
            return "CMD_INJECT"

    return "NORMAL"


# ═══════════════════════════════════════════════════════════════════════════════
#  LOGGING
# ═══════════════════════════════════════════════════════════════════════════════

COLORS = {
    "NORMAL":     "\033[92m",   # green
    "FC_INJECT":  "\033[91m",   # red
    "CMD_INJECT": "\033[93m",   # yellow
    "RESET":      "\033[0m",
    "HEADER":     "\033[96m",   # cyan
    "DIM":        "\033[90m",   # grey
}

def _color(text, key):
    return COLORS.get(key, "") + text + COLORS["RESET"]

def log_packet(source: str, src_ip: str, src_port: int, parsed: dict):
    """Thread-safe console log for one Modbus packet."""
    fc       = parsed["func_code"]
    addr     = parsed["addr"]
    qty      = parsed["qty"]
    category = classify(fc, addr, qty)

    with _print_lock:
        stats["total"] += 1
        stats[category.lower()] += 1

        ts    = datetime.now().strftime("%H:%M:%S.%f")[:-3]
        label = _color(f"[{category:<10}]", category)
        src   = f"{src_ip}:{src_port}"
        addr_s = f"0x{addr:04X}" if addr is not None else "  N/A  "
        qty_s  = f"0x{qty:04X}" if qty  is not None else "  N/A  "
        tid    = parsed["trans_id"]

        line = (f"{_color(ts, 'DIM')} {label} "
                f"{_color(source, 'DIM')} "
                f"src={src:<22} "
                f"TID={tid:5d}  "
                f"FC=0x{fc:02X}  "
                f"Addr={addr_s}  Qty={qty_s}")
        print(line)


def print_stats():
    """Periodically print a stats summary."""
    while True:
        time.sleep(30)
        with _print_lock:
            t  = stats["total"]
            if t == 0:
                continue
            n  = stats["normal"]
            fc = stats["fc_inject"]
            cm = stats["cmd_inject"]
            print()
            print(_color("─" * 70, "HEADER"))
            print(_color(f"  STATS │ Total:{t:6d}  "
                         f"Normal:{n:5d} ({100*n//t:3d}%)  "
                         f"FC_Inj:{fc:4d} ({100*fc//t:3d}%)  "
                         f"CMD_Inj:{cm:4d} ({100*cm//t:3d}%)", "HEADER"))
            print(_color("─" * 70, "HEADER"))
            print()


# ═══════════════════════════════════════════════════════════════════════════════
#  MODBUS RESPONSE BUILDER
# ═══════════════════════════════════════════════════════════════════════════════

def build_response(parsed: dict) -> bytes:
    """
    Build a minimal valid Modbus/TCP response PDU for the given request.
    Returns bytes for the full TCP payload (MBAP + response PDU).
    """
    fc   = parsed["func_code"]
    addr = parsed["addr"] or 0
    qty  = parsed["qty"]  or 1
    tid  = parsed["trans_id"]
    uid  = parsed["unit_id"]

    with _data_lock:
        if fc == 0x01:   # Read Coils
            qty = min(qty, 2000)
            bc  = (qty + 7) // 8
            data = bytearray(bc)
            for i in range(qty):
                if _coils[addr + i]:
                    data[i // 8] |= (1 << (i % 8))
            pdu = struct.pack(">BB", fc, bc) + bytes(data)

        elif fc == 0x02:   # Read Discrete Inputs
            qty = min(qty, 2000)
            bc  = (qty + 7) // 8
            pdu = struct.pack(">BB", fc, bc) + bytes(bc)

        elif fc == 0x03:   # Read Holding Registers
            qty = min(qty, 125)
            bc  = qty * 2
            data = struct.pack(">" + "H" * qty, *[_regs[addr + i] for i in range(qty)])
            pdu  = struct.pack(">BB", fc, bc) + data

        elif fc == 0x04:   # Read Input Registers
            qty = min(qty, 125)
            bc  = qty * 2
            pdu = struct.pack(">BB", fc, bc) + bytes(bc)

        elif fc == 0x05:   # Write Single Coil
            _coils[addr] = (qty == 0xFF00)
            pdu = struct.pack(">BHH", fc, addr, qty)

        elif fc == 0x06:   # Write Single Register
            _regs[addr] = qty & 0xFFFF
            pdu = struct.pack(">BHH", fc, addr, qty)

        elif fc == 0x0F:   # Write Multiple Coils
            pdu = struct.pack(">BHH", fc, addr, qty)

        elif fc == 0x10:   # Write Multiple Registers
            pdu = struct.pack(">BHH", fc, addr, qty)

        else:
            # Return exception for unsupported / illegal FC
            pdu = struct.pack(">BB", fc | 0x80, 0x01)

    # Wrap in MBAP header
    mbap = struct.pack(">HHHB", tid, 0, 1 + len(pdu), uid)
    return mbap + pdu


# ═══════════════════════════════════════════════════════════════════════════════
#  TCP SERVER THREAD
# ═══════════════════════════════════════════════════════════════════════════════

def handle_client(conn: socket.socket, addr):
    """Handle one Modbus/TCP client connection."""
    src_ip, src_port = addr
    try:
        while True:
            # Read at least 8 bytes (MBAP header)
            data = b""
            while len(data) < 8:
                chunk = conn.recv(256)
                if not chunk:
                    return
                data += chunk

            parsed = parse_modbus(data)
            if not parsed:
                continue

            log_packet("[TCP]   ", src_ip, src_port, parsed)

            # Only respond to valid (in-scope) FC codes
            if parsed["func_code"] in VALID_FCS:
                response = build_response(parsed)
                try:
                    conn.sendall(response)
                except OSError:
                    return
    except (ConnectionResetError, OSError):
        pass
    finally:
        conn.close()


def tcp_server(listen_ip: str, port: int):
    """Blocking TCP server — runs in its own thread."""
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    try:
        srv.bind((listen_ip, port))
    except PermissionError:
        with _print_lock:
            print(f"[!] Cannot bind to port {port}. "
                  "On Windows, run as Administrator.")
        return
    except OSError as e:
        with _print_lock:
            print(f"[!] TCP bind error: {e}")
        return

    srv.listen(10)
    with _print_lock:
        print(_color(f"[TCP]    Listening on {listen_ip}:{port}", "HEADER"))

    while True:
        try:
            conn, addr = srv.accept()
            t = threading.Thread(target=handle_client, args=(conn, addr), daemon=True)
            t.start()
        except OSError:
            break


# ═══════════════════════════════════════════════════════════════════════════════
#  SCAPY SNIFFER THREAD  (captures raw sendp() frames — no TCP handshake needed)
# ═══════════════════════════════════════════════════════════════════════════════

def scapy_packet_handler(pkt):
    """Called by Scapy for every matching packet."""
    if not (pkt.haslayer(IP) and pkt.haslayer(TCP) and pkt.haslayer(Raw)):
        return

    payload = bytes(pkt[Raw].load)
    parsed  = parse_modbus(payload)
    if not parsed:
        return

    src_ip   = pkt[IP].src
    src_port = pkt[TCP].sport
    log_packet("[RAW]   ", src_ip, src_port, parsed)


def scapy_sniffer(iface: str, port: int):
    """Blocking Scapy sniffer — runs in its own thread."""
    if not SCAPY_OK:
        with _print_lock:
            print("[!] Scapy not available. Sniffer disabled.")
        return

    with _print_lock:
        print(_color(f"[Scapy]  Sniffing port {port} on iface='{iface}'", "HEADER"))

    try:
        sniff(
            iface=iface,
            filter=f"tcp port {port}",
            prn=scapy_packet_handler,
            store=False,
        )
    except Exception as e:
        with _print_lock:
            print(f"[!] Scapy sniffer error: {e}")
            print("    Make sure Npcap is installed and run as Administrator.")


# ═══════════════════════════════════════════════════════════════════════════════
#  MAIN
# ═══════════════════════════════════════════════════════════════════════════════

def print_banner(args):
    print()
    print(_color("=" * 70, "HEADER"))
    print(_color("  Modbus/TCP PLC SIMULATOR  —  Thesis IDS Test Bed", "HEADER"))
    print(_color("=" * 70, "HEADER"))
    print(f"  Listen IP    : {args.ip}:{args.port}")
    print(f"  Interface    : {args.iface}")
    print(f"  Whitelist    : 0x{WLIST_START:04X} – 0x{WLIST_END:04X}")
    print(f"  TCP server   : {'enabled' if not args.no_server  else 'disabled'}")
    print(f"  Raw sniffer  : {'enabled' if not args.no_sniffer else 'disabled'}")
    print(_color("  Legend: ", "HEADER")
          + _color("NORMAL ", "NORMAL")
          + _color("FC_INJECT ", "FC_INJECT")
          + _color("CMD_INJECT", "CMD_INJECT"))
    print(_color("─" * 70, "HEADER"))
    print()


def main():
    parser = argparse.ArgumentParser(
        description="Modbus/TCP PLC Simulator for FPGA IDS testing",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="""
Examples:
  python plc_simulator.py
  python plc_simulator.py --iface "Ethernet 2" --ip 192.168.1.50
  python plc_simulator.py --no-sniffer     # TCP mode only
  python plc_simulator.py --no-server      # Sniffer (raw capture) only
        """,
    )
    parser.add_argument("--ip",         default=DEFAULT_IP,    help="IP to bind TCP server (default: 0.0.0.0)")
    parser.add_argument("--port",       default=MODBUS_PORT, type=int, help="Modbus port (default: 502)")
    parser.add_argument("--iface",      default=DEFAULT_IFACE, help="Network interface for Scapy sniffer")
    parser.add_argument("--no-sniffer", action="store_true",   help="Disable Scapy raw sniffer")
    parser.add_argument("--no-server",  action="store_true",   help="Disable TCP socket server")
    parser.add_argument("--wlist-end",  default=0x00FF, type=lambda x: int(x, 0),
                        help="Whitelist end address (default: 0x00FF)")
    args = parser.parse_args()

    global WLIST_END
    WLIST_END = args.wlist_end

    print_banner(args)

    threads = []

    if not args.no_server:
        t = threading.Thread(target=tcp_server, args=(args.ip, args.port), daemon=True)
        t.start()
        threads.append(t)

    if not args.no_sniffer:
        t = threading.Thread(target=scapy_sniffer, args=(args.iface, args.port), daemon=True)
        t.start()
        threads.append(t)

    if not threads:
        print("[!] Both modes disabled. Nothing to do.")
        sys.exit(1)

    # Stats printer
    st = threading.Thread(target=print_stats, daemon=True)
    st.start()

    try:
        while True:
            time.sleep(1)
    except KeyboardInterrupt:
        print()
        print(_color("=" * 70, "HEADER"))
        print(_color("  FINAL STATISTICS", "HEADER"))
        print(_color("=" * 70, "HEADER"))
        t = stats["total"]
        if t > 0:
            n  = stats["normal"]
            fc = stats["fc_inject"]
            cm = stats["cmd_inject"]
            print(f"  Total packets  : {t}")
            print(f"  Normal         : {n}  ({100*n/t:.1f}%)")
            print(f"  FC Injection   : {fc}  ({100*fc/t:.1f}%)")
            print(f"  CMD Injection  : {cm}  ({100*cm/t:.1f}%)")
        else:
            print("  No packets received.")
        print(_color("=" * 70, "HEADER"))
        print()


if __name__ == "__main__":
    main()
