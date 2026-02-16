// ============================================================================
// MODULE: eth_parser
// ============================================================================
// Description: Ethernet Frame Parser for Modbus/TCP Intrusion Detection System
//
// Purpose: This module parses incoming Ethernet frames to identify and extract
//          Modbus/TCP packets. It validates protocol layers (Ethernet -> IPv4 
//          -> TCP -> Modbus) and extracts critical Modbus fields needed for
//          intrusion detection.
//
// Author: Noe S Setenta Jr
// Project: Hardware-Accelerated Detection of Modbus/TCP Injection Attacks
// Date: February 2026
//
// ============================================================================

`timescale 1ns / 1ps

module eth_parser(
    // ========================================================================
    // INPUTS
    // ========================================================================
    input wire clk,              // System clock (e.g., 50 MHz from DE1-SoC)
    input wire rst_n,            // Active-low reset (0 = reset, 1 = normal)
    input wire [7:0] rx_byte,    // Current byte received from Ethernet interface
    input wire rx_valid,         // High when rx_byte contains valid data
    input wire frame_start,      // Pulse high at first byte of Ethernet frame
    input wire frame_end,        // Pulse high at last byte of Ethernet frame
    
    // ========================================================================
    // OUTPUTS - Extracted Modbus/TCP Fields
    // ========================================================================
    output reg [15:0] trans_id,         // Modbus Transaction ID (bytes 54-55)
    output reg [7:0]  unit_id,          // Modbus Unit Identifier (byte 60)
    output reg [7:0]  func_code,        // Modbus Function Code (byte 61)
    output reg [15:0] address,          // Modbus Starting Address (bytes 62-63)
    output reg [15:0] quantity,         // Modbus Quantity/Data (bytes 64-65)
    output reg     modbus_packet_valid, // Pulse high when valid Modbus packet detected
    
    // ========================================================================
    // DEBUG OUTPUTS
    // ========================================================================
    output reg [15:0] byte_counter,     // Current byte position in frame (0-indexed)
    output reg        parsing_active    // High when actively parsing a frame
);

    // ========================================================================
    // SECTION 1: BYTE POSITION DEFINITIONS
    // ========================================================================
    // These constants define the 0-based byte positions within an Ethernet frame
    // Reference: Section 3.4.1 of thesis (Modbus/TCP Frame Structure)
    //
    // Frame Structure:
    // [Ethernet Header: 14 bytes][IPv4 Header: 20 bytes][TCP Header: 20 bytes][Modbus/TCP: variable]
    // ========================================================================
    
    // --- Ethernet Header (14 bytes total) ---
    // Bytes 0-5:   Destination MAC
    // Bytes 6-11:  Source MAC
    // Bytes 12-13: EtherType (0x0800 for IPv4)
    localparam ETH_TYPE_HI_POS      = 12;  // EtherType high byte
    localparam ETH_TYPE_LO_POS      = 13;  // EtherType low byte (must be 0x0800 for IPv4)
    
    // --- IPv4 Header (starts at byte 14) ---
    // Byte 14:     Version + IHL
    // Byte 23:     Protocol field (0x06 for TCP)
    localparam IP_PROTO_POS         = 23;  // IP Protocol field
    
    // --- TCP Header (starts at byte 34) ---
    // Bytes 34-35: Source Port (TCP offset 0-1)
    // Bytes 36-37: Destination Port (TCP offset 2-3) - must be 502 for Modbus/TCP
    localparam TCP_DST_PORT_HI_POS  = 36;  // TCP Dest Port high byte
    localparam TCP_DST_PORT_LO_POS  = 37;  // TCP Dest Port low byte (must be 0x01F6 = 502)
    
    // --- Modbus/TCP Header (starts at byte 54) ---
    // Bytes 54-55: Transaction Identifier
    // Bytes 56-57: Protocol Identifier (must be 0x0000)
    // Bytes 58-59: Length
    // Byte 60:     Unit Identifier
    localparam MB_TRANS_ID_HI_POS   = 54;  // Transaction ID high byte
    localparam MB_TRANS_ID_LO_POS   = 55;  // Transaction ID low byte
    localparam MB_PROTO_ID_HI_POS   = 56;  // Protocol ID high byte (must be 0x00)
    localparam MB_PROTO_ID_LO_POS   = 57;  // Protocol ID low byte (must be 0x00)
    localparam MB_UNIT_ID_POS       = 60;  // Unit ID (slave address)
    
    // --- Modbus PDU (Protocol Data Unit) ---
    localparam MB_FUNC_CODE_POS     = 61;  // Function Code (1, 2, 3, 4, 5, 6, 15, 16, etc.)
    localparam MB_ADDR_HI_POS       = 62;  // Starting Address high byte
    localparam MB_ADDR_LO_POS       = 63;  // Starting Address low byte
    localparam MB_DATA_HI_POS       = 64;  // Quantity/Data high byte
    localparam MB_DATA_LO_POS       = 65;  // Quantity/Data low byte (final byte we parse)
    
    // ========================================================================
    // SECTION 2: EXPECTED PROTOCOL VALUES
    // ========================================================================
    // These are the values we expect to see for a valid Modbus/TCP packet
    // ========================================================================
    
    localparam ETH_IPV4_HI = 8'h08;  // EtherType for IPv4 = 0x0800 (high byte)
    localparam ETH_IPV4_LO = 8'h00;  // EtherType for IPv4 = 0x0800 (low byte)
    localparam IP_TCP      = 8'h06;  // IP Protocol = 6 (TCP)
    localparam MB_PORT_HI  = 8'h01;  // Modbus/TCP port = 502 = 0x01F6 (high byte)
    localparam MB_PORT_LO  = 8'hF6;  // Modbus/TCP port = 502 = 0x01F6 (low byte)
    localparam MB_PROTO_HI = 8'h00;  // Modbus Protocol ID = 0x0000 (high byte)
    localparam MB_PROTO_LO = 8'h00;  // Modbus Protocol ID = 0x0000 (low byte)
    
    // ========================================================================
    // SECTION 3: INTERNAL REGISTERS FOR PROTOCOL VALIDATION
    // ========================================================================
    // We store certain bytes as we encounter them, then check them later
    // when we have enough context to validate the protocol stack
    // ========================================================================
    
    reg [7:0] eth_type_hi_reg;   // Stores byte 12 (EtherType high)
    reg [7:0] eth_type_lo_reg;   // Stores byte 13 (EtherType low)
    reg [7:0] ip_proto_reg;      // Stores byte 23 (IP Protocol)
    reg [7:0] tcp_port_hi_reg;   // Stores byte 36 (TCP Dest Port high)
    reg [7:0] mb_proto_hi_reg;   // Stores byte 56 (Modbus Protocol ID high)
    
    // ========================================================================
    // SECTION 4: TWO-STAGE VALIDATION PIPELINE
    // ========================================================================
    // We perform validation in two stages to avoid race conditions:
    //
    // Stage 1 (at byte 37): Check if packet is TCP/502
    //   - EtherType == 0x0800 (IPv4)
    //   - IP Protocol == 0x06 (TCP)
    //   - TCP Dest Port == 502 (0x01F6)
    //
    // Stage 2 (at byte 57): Check if it's valid Modbus/TCP
    //   - Stage 1 passed AND
    //   - Modbus Protocol ID == 0x0000
    // ========================================================================
    
    reg packet_passed_port_check;   // Set at byte 37 if TCP/502
    reg packet_passed_proto_check;  // Set at byte 57 if valid Modbus Protocol ID
    
    // ========================================================================
    // SECTION 5: MAIN PARSING LOGIC
    // ========================================================================
    // This always block runs on every clock cycle and implements a byte-by-byte
    // state machine for parsing incoming Ethernet frames
    // ========================================================================
    
    always @(posedge clk or negedge rst_n) begin
        // --------------------------------------------------------------------
        // RESET CONDITION
        // --------------------------------------------------------------------
        // When reset is asserted (rst_n = 0), initialize all registers
        // --------------------------------------------------------------------
        if (!rst_n) begin
            // Reset counters and flags
            byte_counter              <= 16'd0;
            parsing_active            <= 1'b0;
            modbus_packet_valid       <= 1'b0;
            
            // Clear extracted Modbus fields
            trans_id                  <= 16'd0;
            unit_id                   <= 8'd0;
            func_code                 <= 8'd0;
            address                   <= 16'd0;
            quantity                  <= 16'd0;
            
            // Clear validation registers
            eth_type_hi_reg           <= 8'd0;
            eth_type_lo_reg           <= 8'd0;
            ip_proto_reg              <= 8'd0;
            tcp_port_hi_reg           <= 8'd0;
            mb_proto_hi_reg           <= 8'd0;
            
            // Clear validation flags
            packet_passed_port_check  <= 1'b0;
            packet_passed_proto_check <= 1'b0;
            
        end else begin
            // ----------------------------------------------------------------
            // DEFAULT: Clear the valid signal (it's only high for 1 cycle)
            // ----------------------------------------------------------------
            modbus_packet_valid <= 1'b0;
            
            // ----------------------------------------------------------------
            // CASE 1: NEW FRAME STARTING
            // ----------------------------------------------------------------
            // When frame_start is asserted, reset the parser for a new packet
            // ----------------------------------------------------------------
            if (frame_start) begin
                byte_counter              <= 16'd0;  // Start counting from byte 0
                parsing_active            <= 1'b1;   // Enable parsing
                packet_passed_port_check  <= 1'b0;   // Haven't validated yet
                packet_passed_proto_check <= 1'b0;   // Haven't validated yet
                
            // ----------------------------------------------------------------
            // CASE 2: FRAME ENDING
            // ----------------------------------------------------------------
            // When frame_end is asserted, stop parsing (clean termination)
            // ----------------------------------------------------------------
            end else if (frame_end) begin
                parsing_active <= 1'b0;  // Stop parsing until next frame_start
                
            // ----------------------------------------------------------------
            // CASE 3: ACTIVELY PARSING FRAME
            // ----------------------------------------------------------------
            // Only process bytes when rx_valid is high and we're parsing
            // ----------------------------------------------------------------
            end else if (rx_valid && parsing_active) begin
                
                // ============================================================
                // STEP 1: STORE PROTOCOL BYTES FOR LATER VALIDATION
                // ============================================================
                // As we encounter key protocol bytes, store them in registers
                // We'll use these later to validate the protocol stack
                // ============================================================
                
                if (byte_counter == ETH_TYPE_HI_POS)
                    eth_type_hi_reg <= rx_byte;  // Store EtherType high byte
                    
                if (byte_counter == ETH_TYPE_LO_POS)
                    eth_type_lo_reg <= rx_byte;  // Store EtherType low byte
                    
                if (byte_counter == IP_PROTO_POS)
                    ip_proto_reg <= rx_byte;     // Store IP Protocol field
                    
                if (byte_counter == TCP_DST_PORT_HI_POS)
                    tcp_port_hi_reg <= rx_byte;  // Store TCP Dest Port high byte
                    
                if (byte_counter == MB_PROTO_ID_HI_POS)
                    mb_proto_hi_reg <= rx_byte;  // Store Modbus Protocol ID high byte
                
                // ============================================================
                // STEP 2: STAGE 1 VALIDATION - TCP/502 CHECK (at byte 37)
                // ============================================================
                // At byte 37 (TCP Dest Port low byte), we have enough info to
                // determine if this is a TCP packet destined for port 502
                // ============================================================
                if (byte_counter == TCP_DST_PORT_LO_POS) begin
                    packet_passed_port_check <=
                        (eth_type_hi_reg == ETH_IPV4_HI) &&  // Is IPv4? (0x08)
                        (eth_type_lo_reg == ETH_IPV4_LO) &&  // Is IPv4? (0x00)
                        (ip_proto_reg    == IP_TCP)      &&  // Is TCP? (0x06)
                        (tcp_port_hi_reg == MB_PORT_HI)  &&  // Port high byte = 0x01?
                        (rx_byte         == MB_PORT_LO);     // Port low byte = 0xF6? (502 decimal)
                    
                    // If all conditions are true, this is a TCP/502 packet
                    // If any condition is false, this is NOT Modbus/TCP
                end
                
                // ============================================================
                // STEP 3: STAGE 2 VALIDATION - MODBUS PROTOCOL ID (at byte 57)
                // ============================================================
                // At byte 57 (Modbus Protocol ID low byte), verify the Modbus
                // Protocol Identifier is 0x0000 (as per Modbus/TCP spec)
                // ============================================================
                if (byte_counter == MB_PROTO_ID_LO_POS) begin
                    packet_passed_proto_check <=
                        packet_passed_port_check &&          // Only check if Stage 1 passed
                        (mb_proto_hi_reg == MB_PROTO_HI) &&  // Protocol ID high = 0x00?
                        (rx_byte         == MB_PROTO_LO);    // Protocol ID low = 0x00?
                    
                    // If both stages pass, this is a valid Modbus/TCP packet
                end
                
                // ============================================================
                // STEP 4: UNCONDITIONAL FIELD EXTRACTION
                // ============================================================
                // We extract Modbus fields from every packet, regardless of
                // whether it passes validation. This simplifies the logic.
                // The extracted fields are only meaningful if
                // modbus_packet_valid goes high at the end.
                // ============================================================
                
                // --- Transaction ID (2 bytes: 54-55) ---
                if (byte_counter == MB_TRANS_ID_HI_POS)
                    trans_id[15:8] <= rx_byte;  // High byte of Transaction ID
                else if (byte_counter == MB_TRANS_ID_LO_POS)
                    trans_id[7:0] <= rx_byte;   // Low byte of Transaction ID
                
                // --- Unit ID (1 byte: 60) ---
                else if (byte_counter == MB_UNIT_ID_POS)
                    unit_id <= rx_byte;         // Unit Identifier (slave address)
                
                // --- Function Code (1 byte: 61) ---
                // This is the critical field for attack detection!
                // Valid codes: 1, 2, 3, 4, 5, 6, 15, 16, etc.
                else if (byte_counter == MB_FUNC_CODE_POS)
                    func_code <= rx_byte;       // Modbus Function Code
                
                // --- Starting Address (2 bytes: 62-63) ---
                else if (byte_counter == MB_ADDR_HI_POS)
                    address[15:8] <= rx_byte;   // High byte of address
                else if (byte_counter == MB_ADDR_LO_POS)
                    address[7:0] <= rx_byte;    // Low byte of address
                
                // --- Quantity/Data (2 bytes: 64-65) ---
                else if (byte_counter == MB_DATA_HI_POS)
                    quantity[15:8] <= rx_byte;  // High byte of quantity/data
                    
                // --- FINAL BYTE: Trigger validation signal ---
                else if (byte_counter == MB_DATA_LO_POS) begin
                    quantity[7:0] <= rx_byte;   // Low byte of quantity/data
                    
                    // ====================================================
                    // FINAL VALIDATION OUTPUT
                    // ====================================================
                    // Assert modbus_packet_valid for ONE clock cycle if:
                    // 1. Packet passed port check (is TCP/502)
                    // 2. Packet passed protocol check (Modbus ID = 0x0000)
                    //
                    // This signal tells the FSM: "Valid Modbus packet ready!"
                    // ====================================================
                    modbus_packet_valid <= packet_passed_port_check && 
                                          packet_passed_proto_check;
                end
                
                // ============================================================
                // STEP 5: INCREMENT BYTE COUNTER
                // ============================================================
                // Move to the next byte position in the frame
                // This must happen LAST so all comparisons use the current
                // byte_counter value before it increments
                // ============================================================
                byte_counter <= byte_counter + 16'd1;
                
                // ============================================================
                // SAFETY: PREVENT OVERFLOW
                // ============================================================
                // Maximum Ethernet frame size is 1518 bytes (without VLAN tag)
                // If we exceed this, something is wrong - stop parsing
                // ============================================================
                if (byte_counter > 16'd1518)
                    parsing_active <= 1'b0;
                    
            end  // end if (rx_valid && parsing_active)
        end  // end else (not reset)
    end  // end always block
    
endmodule

// ============================================================================
// END OF MODULE
// ============================================================================
// 
// USAGE NOTES FOR THESIS IMPLEMENTATION:
// 
// 1. Connect this module to your Ethernet MAC or packet capture interface
// 2. Ensure frame_start pulses high for 1 cycle at the start of each frame
// 3. Ensure frame_end pulses high for 1 cycle at the end of each frame
// 4. rx_valid should be high only when rx_byte contains valid data
// 5. modbus_packet_valid will pulse high for 1 cycle when a valid packet is detected
// 6. Use the extracted fields (trans_id, func_code, address, etc.) as inputs to
//    your FSM detection logic (Week 2 deliverable)
//
// INTEGRATION WITH FSM (Week 2):
// 
// wire [7:0] detected_func_code;
// wire [15:0] detected_address;
// wire packet_ready;
// 
// eth_parser parser_inst (
//     .clk(clk),
//     .rst_n(rst_n),
//     // ... other connections ...
//     .func_code(detected_func_code),
//     .address(detected_address),
//     .modbus_packet_valid(packet_ready)
// );
// 
// modbus_fsm fsm_inst (
//     .clk(clk),
//     .rst_n(rst_n),
//     .packet_valid(packet_ready),
//     .func_code(detected_func_code),
//     .address(detected_address),
//     // ... whitelist connections ...
//     .alert_type(alert_output)
// );
//
// ============================================================================