#!/usr/bin/env python3
"""
============================================================================
Normal Modbus/TCP Traffic Generator
============================================================================
Purpose: Generate legitimate Modbus/TCP packets for testing IDS
Author: Noe S Setenta Jr
Usage: python normal_traffic.py
============================================================================
"""

from scapy.all import sendp, Ether, IP, TCP, Raw, conf
import struct
import time
import argparse
conf.iface = "Ethernet 2"

# Configuration
PLC_IP = "192.168.1.50"        # Target PLC simulator IP
PLC_PORT = 502                  # Modbus/TCP port
SOURCE_IP = "192.168.1.100"    # SCADA master IP
SOURCE_PORT = 50000            # Random high port

# Authorized address ranges (must match FPGA whitelist)
COIL_START = 0x0000
COIL_END = 0x00FF
REG_START = 0x0000
REG_END = 0x00FF

def create_modbus_packet(transaction_id, unit_id, func_code, address, quantity):
    """
    Create a valid Modbus/TCP packet
    
    Args:
        transaction_id: Modbus transaction ID (0-65535)
        unit_id: Modbus unit identifier (slave address)
        func_code: Modbus function code
        address: Starting address
        quantity: Number of coils/registers or data value
    
    Returns:
        Scapy packet ready to send
    """
    
    # Build Ethernet layer
    eth = Ether(dst="12:34:56:78:90:12", src="11:22:33:44:55:66")
    
    # Build IP layer
    ip = IP(src=SOURCE_IP, dst=PLC_IP)
    
    # Build TCP layer
    tcp = TCP(sport=SOURCE_PORT, dport=PLC_PORT, flags="PA")
    
    # Build Modbus PDU first so we can calculate the correct MBAP Length
    if func_code in [0x01, 0x02, 0x03, 0x04]:  # Read functions
        # Format: [Function Code][Address][Quantity]
        pdu = struct.pack('>BHH', func_code, address, quantity)
    
    elif func_code == 0x05:  # Write Single Coil
        # Format: [Function Code][Address][Value]
        # Value: 0xFF00 = ON, 0x0000 = OFF
        pdu = struct.pack('>BHH', func_code, address, quantity)
    
    elif func_code == 0x06:  # Write Single Register
        # Format: [Function Code][Address][Value]
        pdu = struct.pack('>BHH', func_code, address, quantity)
    
    elif func_code == 0x0F:  # Write Multiple Coils
        # Format: [Function Code][Address][Quantity][Byte Count][Values...]
        byte_count = (quantity + 7) // 8  # Round up to bytes
        values = b'\xFF' * byte_count     # All coils ON
        pdu = struct.pack('>BHHB', func_code, address, quantity, byte_count) + values
    
    elif func_code == 0x10:  # Write Multiple Registers
        # Format: [Function Code][Address][Quantity][Byte Count][Values...]
        byte_count = quantity * 2
        values = struct.pack('>' + 'H' * quantity, *([0x1234] * quantity))
        pdu = struct.pack('>BHHB', func_code, address, quantity, byte_count) + values

    elif func_code == 0x07:  # Read Exception Status
        # Format: [Function Code] only — no address or data field
        pdu = struct.pack('>B', func_code)

    elif func_code == 0x08:  # Diagnostics
        # Format: [Function Code][Sub-function][Data]
        # Sub-function 0x0000 = Return Query Data; 'address'/'quantity' reused
        pdu = struct.pack('>BHH', func_code, address, quantity)

    elif func_code == 0x18:  # Read FIFO Queue
        # Format: [Function Code][FIFO Pointer Address]
        pdu = struct.pack('>BH', func_code, address)

    else:
        raise ValueError(f"Unsupported function code: {func_code}")
    
    # Build Modbus/TCP MBAP Header AFTER PDU so Length is correct
    # MBAP Length = 1 (Unit ID) + len(PDU)
    # FIX: was hardcoded to 6 which is wrong for FC=0F and FC=10
    mbap_length = 1 + len(pdu)
    mbap_header = struct.pack('>HHHB',
                              transaction_id,  # Transaction ID
                              0,               # Protocol ID (always 0)
                              mbap_length,     # Length: Unit ID byte + PDU bytes
                              unit_id)         # Unit Identifier
    
    # Combine MBAP + PDU
    modbus_payload = mbap_header + pdu
    
    # Assemble complete packet
    packet = eth / ip / tcp / Raw(load=modbus_payload)
    
    return packet


def send_normal_read_coils(trans_id):
    """Send FC=01 Read Coils - Normal operation"""
    print(f"[+] Sending FC=01 Read Coils (Trans ID: {trans_id})")
    packet = create_modbus_packet(
        transaction_id=trans_id,
        unit_id=0x01,
        func_code=0x01,      # Read Coils
        address=0x0000,      # Start address (within range)
        quantity=0x0010      # Read 16 coils
    )
    sendp(packet, verbose=False)
    print(f"    Address: 0x0000, Quantity: 16 coils")
    return packet


def send_normal_read_holding_registers(trans_id):
    """Send FC=03 Read Holding Registers - Normal operation"""
    print(f"[+] Sending FC=03 Read Holding Registers (Trans ID: {trans_id})")
    packet = create_modbus_packet(
        transaction_id=trans_id,
        unit_id=0x01,
        func_code=0x03,      # Read Holding Registers
        address=0x0050,      # Start address
        quantity=0x000A      # Read 10 registers
    )
    sendp(packet, verbose=False)
    print(f"    Address: 0x0050, Quantity: 10 registers")
    return packet


def send_normal_write_single_coil(trans_id):
    """Send FC=05 Write Single Coil - Normal operation"""
    print(f"[+] Sending FC=05 Write Single Coil (Trans ID: {trans_id})")
    packet = create_modbus_packet(
        transaction_id=trans_id,
        unit_id=0x01,
        func_code=0x05,      # Write Single Coil
        address=0x0080,      # Within authorized range
        quantity=0xFF00      # Turn coil ON
    )
    sendp(packet, verbose=False)
    print(f"    Address: 0x0080 (AUTHORIZED)")
    return packet


def send_normal_write_single_register(trans_id):
    """Send FC=06 Write Single Register - Normal operation"""
    print(f"[+] Sending FC=06 Write Single Register (Trans ID: {trans_id})")
    packet = create_modbus_packet(
        transaction_id=trans_id,
        unit_id=0x01,
        func_code=0x06,      # Write Single Register
        address=0x0040,      # Within authorized range
        quantity=0x1234      # Data value
    )
    sendp(packet, verbose=False)
    print(f"    Address: 0x0040, Value: 0x1234 (AUTHORIZED)")
    return packet


def send_normal_write_multiple_coils(trans_id):
    """Send FC=15 Write Multiple Coils - Normal operation"""
    print(f"[+] Sending FC=0F Write Multiple Coils (Trans ID: {trans_id})")
    packet = create_modbus_packet(
        transaction_id=trans_id,
        unit_id=0x01,
        func_code=0x0F,      # Write Multiple Coils
        address=0x0000,      # Start address
        quantity=0x0010      # 16 coils (within range 0x0000-0x00FF)
    )
    sendp(packet, verbose=False)
    print(f"    Address: 0x0000-0x000F (AUTHORIZED RANGE)")
    return packet


def send_normal_write_multiple_registers(trans_id):
    """Send FC=16 Write Multiple Registers - Normal operation"""
    print(f"[+] Sending FC=10 Write Multiple Registers (Trans ID: {trans_id})")
    packet = create_modbus_packet(
        transaction_id=trans_id,
        unit_id=0x01,
        func_code=0x10,      # Write Multiple Registers
        address=0x0060,      # Start address
        quantity=0x0008      # 8 registers (within range)
    )
    sendp(packet, verbose=False)
    print(f"    Address: 0x0060-0x0067 (AUTHORIZED RANGE)")
    return packet


def send_normal_read_discrete_inputs(trans_id):
    """Send FC=02 Read Discrete Inputs - Normal operation"""
    print(f"[+] Sending FC=02 Read Discrete Inputs (Trans ID: {trans_id})")
    packet = create_modbus_packet(
        transaction_id=trans_id,
        unit_id=0x01,
        func_code=0x02,      # Read Discrete Inputs
        address=0x0020,      # Start address (within range)
        quantity=0x0008      # Read 8 inputs
    )
    sendp(packet, verbose=False)
    print(f"    Address: 0x0020, Quantity: 8 inputs")
    return packet


def send_normal_read_input_registers(trans_id):
    """Send FC=04 Read Input Registers - Normal operation"""
    print(f"[+] Sending FC=04 Read Input Registers (Trans ID: {trans_id})")
    packet = create_modbus_packet(
        transaction_id=trans_id,
        unit_id=0x01,
        func_code=0x04,      # Read Input Registers
        address=0x0070,      # Start address (within range)
        quantity=0x0006      # Read 6 registers
    )
    sendp(packet, verbose=False)
    print(f"    Address: 0x0070, Quantity: 6 registers")
    return packet


def send_normal_read_exception_status(trans_id):
    """Send FC=07 Read Exception Status - Normal operation (no data field)"""
    print(f"[+] Sending FC=07 Read Exception Status (Trans ID: {trans_id})")
    packet = create_modbus_packet(
        transaction_id=trans_id,
        unit_id=0x01,
        func_code=0x07,      # Read Exception Status
        address=0x0000,      # Unused for FC=07
        quantity=0x0000      # Unused for FC=07
    )
    sendp(packet, verbose=False)
    print(f"    Function-code-only request (no address/data)")
    return packet


def send_normal_diagnostics(trans_id):
    """Send FC=08 Diagnostics - Normal operation (Return Query Data)"""
    print(f"[+] Sending FC=08 Diagnostics (Trans ID: {trans_id})")
    packet = create_modbus_packet(
        transaction_id=trans_id,
        unit_id=0x01,
        func_code=0x08,      # Diagnostics
        address=0x0000,      # Sub-function 0x0000 = Return Query Data
        quantity=0x1234      # Diagnostic data word
    )
    sendp(packet, verbose=False)
    print(f"    Sub-function: 0x0000 (Return Query Data)")
    return packet


def send_normal_read_fifo_queue(trans_id):
    """Send FC=18 Read FIFO Queue - Normal operation"""
    print(f"[+] Sending FC=18 Read FIFO Queue (Trans ID: {trans_id})")
    packet = create_modbus_packet(
        transaction_id=trans_id,
        unit_id=0x01,
        func_code=0x18,      # Read FIFO Queue
        address=0x0010,      # FIFO pointer address (within range)
        quantity=0x0000      # Unused for FC=18
    )
    sendp(packet, verbose=False)
    print(f"    FIFO pointer address: 0x0010 (AUTHORIZED RANGE)")
    return packet


def run_normal_traffic_sequence(num_packets=10, delay=1.0):
    """
    Send sequence of normal Modbus packets
    
    Args:
        num_packets: How many packets to send
        delay: Delay between packets (seconds)
    """
    print("\n" + "="*70)
    print("NORMAL MODBUS/TCP TRAFFIC GENERATOR")
    print("="*70)
    print(f"Target: {PLC_IP}:{PLC_PORT}")
    print(f"Source: {SOURCE_IP}:{SOURCE_PORT}")
    print(f"Packets to send: {num_packets}")
    print(f"Delay: {delay} seconds")
    print("="*70 + "\n")
    
    # List of normal operations — all eleven whitelisted function codes
    # (must match the FPGA FSM whitelist: 01,02,03,04,05,06,07,08,0F,10,18)
    operations = [
        send_normal_read_coils,              # FC 01
        send_normal_read_discrete_inputs,    # FC 02
        send_normal_read_holding_registers,  # FC 03
        send_normal_read_input_registers,    # FC 04
        send_normal_write_single_coil,       # FC 05
        send_normal_write_single_register,   # FC 06
        send_normal_read_exception_status,   # FC 07
        send_normal_diagnostics,             # FC 08
        send_normal_write_multiple_coils,    # FC 0F
        send_normal_write_multiple_registers,# FC 10
        send_normal_read_fifo_queue          # FC 18
    ]
    
    trans_id = 1
    
    for i in range(num_packets):
        print(f"\n--- Packet {i+1}/{num_packets} ---")
        
        # Cycle through different operations
        operation = operations[i % len(operations)]
        operation(trans_id)
        
        trans_id += 1
        
        if i < num_packets - 1:  # Don't delay after last packets
            time.sleep(delay)
    
    print("\n" + "="*70)
    print(f"✓ Sent {num_packets} normal packets successfully!")
    print("="*70)


def main():
    global PLC_IP
    parser = argparse.ArgumentParser(description='Generate normal Modbus/TCP traffic')
    parser.add_argument('-n', '--num-packets', type=int, default=10,
                       help='Number of packets to send (default: 10)')
    parser.add_argument('-d', '--delay', type=float, default=1.0,
                       help='Delay between packets in seconds (default: 1.0)')
    parser.add_argument('--target-ip', type=str, default=PLC_IP,
                       help=f'Target PLC IP (default: {PLC_IP})')
    
    args = parser.parse_args()
    
    # Update global config
    
    PLC_IP = args.target_ip
    
    print("\n⚠️  IMPORTANT: Before running:")
    print("   1. Set SW[0] = 0 on DE1-SoC (keeps alert LEDs visible)")
    print("   2. Run on HPS: ./hps_eth_bridge 0")
    print("   3. Press Enter to begin...")
    input()
    
    try:
        run_normal_traffic_sequence(args.num_packets, args.delay)
    except KeyboardInterrupt:
        print("\n\n[!] Interrupted by user")
    except Exception as e:
        print(f"\n[!] Error: {e}")
        import traceback
        traceback.print_exc()


if __name__ == "__main__":
    main()