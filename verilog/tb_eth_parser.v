// ============================================================================
// TESTBENCH: tb_eth_parser
// ============================================================================
// Description: Testbench for Ethernet Parser Module (Day 7 Deliverable)
//
// Purpose: Verify that eth_parser.v correctly:
//   1. Identifies valid Modbus/TCP packets
//   2. Rejects non-Modbus packets (wrong port, protocol, etc.)
//   3. Extracts Transaction ID, Unit ID, Function Code, Address, Quantity
//
// Test Cases:
//   - Test 1: Valid Modbus/TCP Read Coils (FC=01)
//   - Test 2: Valid Modbus/TCP Write Single Register (FC=06)
//   - Test 3: Non-TCP packet (UDP instead of TCP)
//   - Test 4: Wrong port (not 502)
//   - Test 5: Invalid Modbus Protocol ID
//
// Author: Noe S Setenta Jr
// Week 1 Day 7: Simulation and Verification
// ============================================================================

`timescale 1ns / 1ps

module tb_eth_parser;

    // ========================================================================
    // TESTBENCH SIGNALS
    // ========================================================================
    reg clk;
    reg rst_n;
    reg [7:0] rx_byte;
    reg rx_valid;
    reg frame_start;
    reg frame_end;
    
    wire [15:0] trans_id;
    wire [7:0]  unit_id;
    wire [7:0]  func_code;
    wire [15:0] address;
    wire [15:0] quantity;
    wire        modbus_packet_valid;
    wire [15:0] byte_counter;
    wire        parsing_active;
    
    // Capture register to hold the valid signal
    reg packet_was_valid;
    reg [15:0] captured_trans_id;
    reg [7:0]  captured_unit_id;
    reg [7:0]  captured_func_code;
    reg [15:0] captured_address;
    reg [15:0] captured_quantity;
    
    // ========================================================================
    // INSTANTIATE DEVICE UNDER TEST (DUT)
    // ========================================================================
    eth_parser dut (
        .clk(clk),
        .rst_n(rst_n),
        .rx_byte(rx_byte),
        .rx_valid(rx_valid),
        .frame_start(frame_start),
        .frame_end(frame_end),
        .trans_id(trans_id),
        .unit_id(unit_id),
        .func_code(func_code),
        .address(address),
        .quantity(quantity),
        .modbus_packet_valid(modbus_packet_valid),
        .byte_counter(byte_counter),
        .parsing_active(parsing_active)
    );
    
    // ========================================================================
    // CLOCK GENERATION (50 MHz = 20ns period)
    // ========================================================================
    initial begin
        clk = 0;
        forever #10 clk = ~clk;  // Toggle every 10ns -> 20ns period
    end
    
    // ========================================================================
    // TEST PACKET STORAGE
    // ========================================================================
    // We'll store complete Ethernet frames as byte arrays
    reg [7:0] packet_memory [0:1023];  // Storage for packet bytes
    integer packet_length;              // Length of current packet
    
    // ========================================================================
    // TASK: SEND_PACKET
    // ========================================================================
    // Sends a complete Ethernet frame byte-by-byte to the DUT
    // ========================================================================
    task send_packet;
        input integer length;
        integer i;
        begin
            $display("================================================");
            $display("Sending packet (%0d bytes)...", length);
            $display("================================================");
            
            // Clear the capture register before sending new packet
            packet_was_valid = 0;
            
            // Assert frame_start for 1 clock cycle
            frame_start = 1;
            rx_valid = 0;
            @(posedge clk);
            frame_start = 0;
            
            // Send each byte with rx_valid high
            for (i = 0; i < length; i = i + 1) begin
                rx_byte = packet_memory[i];
                rx_valid = 1;
                
                // Debug output every 10 bytes
                if (i % 10 == 0)
                    $display("  Byte %3d: 0x%02h", i, packet_memory[i]);
                
                @(posedge clk);
            end
            
            // Assert frame_end for 1 clock cycle
            rx_valid = 0;
            frame_end = 1;
            @(posedge clk);
            frame_end = 0;
            
            // Wait a few cycles for processing
            repeat(5) @(posedge clk);
            
            $display("Packet transmission complete.\n");
        end
    endtask
    
    // ========================================================================
    // TASK: BUILD_MODBUS_PACKET
    // ========================================================================
    // Constructs a valid Modbus/TCP packet in packet_memory
    // 
    // Parameters:
    //   - trans_id_val: Transaction ID (16-bit)
    //   - unit_id_val: Unit Identifier (8-bit)
    //   - func_code_val: Function Code (8-bit)
    //   - addr_val: Starting Address (16-bit)
    //   - qty_val: Quantity/Data (16-bit)
    // ========================================================================
    task build_modbus_packet;
        input [15:0] trans_id_val;
        input [7:0]  unit_id_val;
        input [7:0]  func_code_val;
        input [15:0] addr_val;
        input [15:0] qty_val;
        integer idx;
        begin
            idx = 0;
            
            // ----------------------------------------------------------------
            // ETHERNET HEADER (14 bytes)
            // ----------------------------------------------------------------
            // Destination MAC: AA:BB:CC:DD:EE:FF
            packet_memory[idx] = 8'hAA; idx = idx + 1;
            packet_memory[idx] = 8'hBB; idx = idx + 1;
            packet_memory[idx] = 8'hCC; idx = idx + 1;
            packet_memory[idx] = 8'hDD; idx = idx + 1;
            packet_memory[idx] = 8'hEE; idx = idx + 1;
            packet_memory[idx] = 8'hFF; idx = idx + 1;
            
            // Source MAC: 11:22:33:44:55:66
            packet_memory[idx] = 8'h11; idx = idx + 1;
            packet_memory[idx] = 8'h22; idx = idx + 1;
            packet_memory[idx] = 8'h33; idx = idx + 1;
            packet_memory[idx] = 8'h44; idx = idx + 1;
            packet_memory[idx] = 8'h55; idx = idx + 1;
            packet_memory[idx] = 8'h66; idx = idx + 1;
            
            // EtherType: 0x0800 (IPv4)
            packet_memory[idx] = 8'h08; idx = idx + 1;  // Byte 12
            packet_memory[idx] = 8'h00; idx = idx + 1;  // Byte 13
            
            // ----------------------------------------------------------------
            // IPv4 HEADER (20 bytes minimum, no options)
            // ----------------------------------------------------------------
            packet_memory[idx] = 8'h45; idx = idx + 1;  // Version=4, IHL=5
            packet_memory[idx] = 8'h00; idx = idx + 1;  // DSCP/ECN
            packet_memory[idx] = 8'h00; idx = idx + 1;  // Total Length (high)
            packet_memory[idx] = 8'h3C; idx = idx + 1;  // Total Length (low) = 60 bytes
            packet_memory[idx] = 8'h00; idx = idx + 1;  // Identification (high)
            packet_memory[idx] = 8'h01; idx = idx + 1;  // Identification (low)
            packet_memory[idx] = 8'h00; idx = idx + 1;  // Flags/Fragment (high)
            packet_memory[idx] = 8'h00; idx = idx + 1;  // Flags/Fragment (low)
            packet_memory[idx] = 8'h40; idx = idx + 1;  // TTL = 64
            packet_memory[idx] = 8'h06; idx = idx + 1;  // Protocol = 6 (TCP) - Byte 23
            packet_memory[idx] = 8'h00; idx = idx + 1;  // Header Checksum (high)
            packet_memory[idx] = 8'h00; idx = idx + 1;  // Header Checksum (low)
            
            // Source IP: 192.168.1.100
            packet_memory[idx] = 8'hC0; idx = idx + 1;
            packet_memory[idx] = 8'hA8; idx = idx + 1;
            packet_memory[idx] = 8'h01; idx = idx + 1;
            packet_memory[idx] = 8'h64; idx = idx + 1;
            
            // Destination IP: 192.168.1.10
            packet_memory[idx] = 8'hC0; idx = idx + 1;
            packet_memory[idx] = 8'hA8; idx = idx + 1;
            packet_memory[idx] = 8'h01; idx = idx + 1;
            packet_memory[idx] = 8'h0A; idx = idx + 1;
            
            // ----------------------------------------------------------------
            // TCP HEADER (20 bytes minimum, no options)
            // ----------------------------------------------------------------
            // Source Port: 50000 (0xC350)
            packet_memory[idx] = 8'hC3; idx = idx + 1;  // Byte 34
            packet_memory[idx] = 8'h50; idx = idx + 1;  // Byte 35
            
            // Destination Port: 502 (0x01F6) - MODBUS/TCP
            packet_memory[idx] = 8'h01; idx = idx + 1;  // Byte 36
            packet_memory[idx] = 8'hF6; idx = idx + 1;  // Byte 37
            
            // Sequence Number
            packet_memory[idx] = 8'h00; idx = idx + 1;
            packet_memory[idx] = 8'h00; idx = idx + 1;
            packet_memory[idx] = 8'h00; idx = idx + 1;
            packet_memory[idx] = 8'h01; idx = idx + 1;
            
            // Acknowledgment Number
            packet_memory[idx] = 8'h00; idx = idx + 1;
            packet_memory[idx] = 8'h00; idx = idx + 1;
            packet_memory[idx] = 8'h00; idx = idx + 1;
            packet_memory[idx] = 8'h00; idx = idx + 1;
            
            // Data Offset (5 << 4 = 0x50), Flags (PSH+ACK = 0x18)
            packet_memory[idx] = 8'h50; idx = idx + 1;
            packet_memory[idx] = 8'h18; idx = idx + 1;
            
            // Window Size
            packet_memory[idx] = 8'hFF; idx = idx + 1;
            packet_memory[idx] = 8'hFF; idx = idx + 1;
            
            // Checksum
            packet_memory[idx] = 8'h00; idx = idx + 1;
            packet_memory[idx] = 8'h00; idx = idx + 1;
            
            // Urgent Pointer
            packet_memory[idx] = 8'h00; idx = idx + 1;
            packet_memory[idx] = 8'h00; idx = idx + 1;
            
            // ----------------------------------------------------------------
            // MODBUS/TCP HEADER (7 bytes)
            // ----------------------------------------------------------------
            // Transaction Identifier (2 bytes)
            packet_memory[idx] = trans_id_val[15:8]; idx = idx + 1;  // Byte 54
            packet_memory[idx] = trans_id_val[7:0];  idx = idx + 1;  // Byte 55
            
            // Protocol Identifier (2 bytes) - Always 0x0000 for Modbus
            packet_memory[idx] = 8'h00; idx = idx + 1;  // Byte 56
            packet_memory[idx] = 8'h00; idx = idx + 1;  // Byte 57
            
            // Length (2 bytes) - Number of following bytes (Unit ID + PDU)
            packet_memory[idx] = 8'h00; idx = idx + 1;  // Byte 58
            packet_memory[idx] = 8'h06; idx = idx + 1;  // Byte 59 (6 bytes follow)
            
            // Unit Identifier (1 byte)
            packet_memory[idx] = unit_id_val; idx = idx + 1;  // Byte 60
            
            // ----------------------------------------------------------------
            // MODBUS PDU (Protocol Data Unit)
            // ----------------------------------------------------------------
            // Function Code (1 byte)
            packet_memory[idx] = func_code_val; idx = idx + 1;  // Byte 61
            
            // Starting Address (2 bytes)
            packet_memory[idx] = addr_val[15:8]; idx = idx + 1;  // Byte 62
            packet_memory[idx] = addr_val[7:0];  idx = idx + 1;  // Byte 63
            
            // Quantity / Data (2 bytes)
            packet_memory[idx] = qty_val[15:8]; idx = idx + 1;  // Byte 64
            packet_memory[idx] = qty_val[7:0];  idx = idx + 1;  // Byte 65
            
            packet_length = idx;
            
            $display("Built Modbus/TCP packet:");
            $display("  Transaction ID: 0x%04h", trans_id_val);
            $display("  Unit ID: 0x%02h", unit_id_val);
            $display("  Function Code: 0x%02h", func_code_val);
            $display("  Address: 0x%04h", addr_val);
            $display("  Quantity: 0x%04h", qty_val);
            $display("  Total length: %0d bytes\n", packet_length);
        end
    endtask
    
    // ========================================================================
    // TASK: CHECK_RESULT
    // ========================================================================
    // Verifies that the parser outputs match expected values
    // ========================================================================
    task check_result;
        input [15:0] exp_trans_id;
        input [7:0]  exp_unit_id;
        input [7:0]  exp_func_code;
        input [15:0] exp_address;
        input [15:0] exp_quantity;
        input        exp_valid;
        begin
            $display("------------------------------------------------");
            $display("VERIFICATION:");
            $display("------------------------------------------------");
            
            if (packet_was_valid !== exp_valid) begin
                $display("❌ FAIL: modbus_packet_valid = %b, expected %b", 
                         packet_was_valid, exp_valid);
            end else if (exp_valid) begin
                $display("✅ PASS: modbus_packet_valid = %b", packet_was_valid);
                
                // Only check extracted fields if packet was valid
                if (captured_trans_id !== exp_trans_id)
                    $display("❌ FAIL: trans_id = 0x%04h, expected 0x%04h", 
                             captured_trans_id, exp_trans_id);
                else
                    $display("✅ PASS: trans_id = 0x%04h", captured_trans_id);
                
                if (captured_unit_id !== exp_unit_id)
                    $display("❌ FAIL: unit_id = 0x%02h, expected 0x%02h", 
                             captured_unit_id, exp_unit_id);
                else
                    $display("✅ PASS: unit_id = 0x%02h", captured_unit_id);
                
                if (captured_func_code !== exp_func_code)
                    $display("❌ FAIL: func_code = 0x%02h, expected 0x%02h", 
                             captured_func_code, exp_func_code);
                else
                    $display("✅ PASS: func_code = 0x%02h", captured_func_code);
                
                if (captured_address !== exp_address)
                    $display("❌ FAIL: address = 0x%04h, expected 0x%04h", 
                             captured_address, exp_address);
                else
                    $display("✅ PASS: address = 0x%04h", captured_address);
                
                if (captured_quantity !== exp_quantity)
                    $display("❌ FAIL: quantity = 0x%04h, expected 0x%04h", 
                             captured_quantity, exp_quantity);
                else
                    $display("✅ PASS: quantity = 0x%04h", captured_quantity);
            end else begin
                $display("✅ PASS: Packet correctly rejected (modbus_packet_valid = 0)");
            end
            
            $display("================================================\n");
        end
    endtask
    
    // ========================================================================
    // MAIN TEST SEQUENCE
    // ========================================================================
    initial begin
        // Initialize waveform dump (for viewing in ModelSim/GTKWave)
        $dumpfile("tb_eth_parser.vcd");
        $dumpvars(0, tb_eth_parser);
        
        // Initialize signals
        rst_n = 0;
        rx_byte = 0;
        rx_valid = 0;
        frame_start = 0;
        frame_end = 0;
        packet_was_valid = 0;
        captured_trans_id = 0;
        captured_unit_id = 0;
        captured_func_code = 0;
        captured_address = 0;
        captured_quantity = 0;
        
        // Apply reset
        $display("\n");
        $display("========================================");
        $display("TESTBENCH START: eth_parser");
        $display("========================================\n");
        
        repeat(5) @(posedge clk);
        rst_n = 1;
        repeat(2) @(posedge clk);
        
        // ====================================================================
        // TEST 1: Valid Modbus/TCP - Read Coils (FC=01)
        // ====================================================================
        $display("\n");
        $display("****************************************");
        $display("TEST 1: Valid Modbus/TCP (FC=01 Read Coils)");
        $display("****************************************");
        build_modbus_packet(16'h0001, 8'h11, 8'h01, 16'h0000, 16'h0010);
        send_packet(packet_length);
        check_result(16'h0001, 8'h11, 8'h01, 16'h0000, 16'h0010, 1'b1);
        
        // ====================================================================
        // TEST 2: Valid Modbus/TCP - Write Single Register (FC=06)
        // ====================================================================
        $display("\n");
        $display("****************************************");
        $display("TEST 2: Valid Modbus/TCP (FC=06 Write Single Register)");
        $display("****************************************");
        build_modbus_packet(16'h0002, 8'h01, 8'h06, 16'h0100, 16'h1234);
        send_packet(packet_length);
        check_result(16'h0002, 8'h01, 8'h06, 16'h0100, 16'h1234, 1'b1);
        
        // ====================================================================
        // TEST 3: Invalid - Wrong IP Protocol (UDP instead of TCP)
        // ====================================================================
        $display("\n");
        $display("****************************************");
        $display("TEST 3: Invalid Packet (UDP instead of TCP)");
        $display("****************************************");
        build_modbus_packet(16'h0003, 8'h01, 8'h03, 16'h0000, 16'h000A);
        // Modify IP Protocol field to UDP (0x11) instead of TCP (0x06)
        packet_memory[23] = 8'h11;  // Change Protocol to UDP
        send_packet(packet_length);
        check_result(16'h0000, 8'h00, 8'h00, 16'h0000, 16'h0000, 1'b0);
        
        // ====================================================================
        // TEST 4: Invalid - Wrong Destination Port (not 502)
        // ====================================================================
        $display("\n");
        $display("****************************************");
        $display("TEST 4: Invalid Packet (Wrong Port - 80 instead of 502)");
        $display("****************************************");
        build_modbus_packet(16'h0004, 8'h01, 8'h03, 16'h0000, 16'h000A);
        // Change TCP Dest Port to 80 (HTTP) instead of 502
        packet_memory[36] = 8'h00;  // Port high byte
        packet_memory[37] = 8'h50;  // Port low byte (80)
        send_packet(packet_length);
        check_result(16'h0000, 8'h00, 8'h00, 16'h0000, 16'h0000, 1'b0);
        
        // ====================================================================
        // TEST 5: Invalid - Wrong Modbus Protocol ID
        // ====================================================================
        $display("\n");
        $display("****************************************");
        $display("TEST 5: Invalid Packet (Wrong Modbus Protocol ID)");
        $display("****************************************");
        build_modbus_packet(16'h0005, 8'h01, 8'h05, 16'h0050, 16'hFF00);
        // Change Modbus Protocol ID from 0x0000 to 0x0001
        packet_memory[56] = 8'h00;
        packet_memory[57] = 8'h01;  // Invalid Protocol ID
        send_packet(packet_length);
        check_result(16'h0000, 8'h00, 8'h00, 16'h0000, 16'h0000, 1'b0);
        
        // ====================================================================
        // TEST 6: Valid Modbus/TCP - Write Multiple Registers (FC=16)
        // ====================================================================
        $display("\n");
        $display("****************************************");
        $display("TEST 6: Valid Modbus/TCP (FC=16 Write Multiple Registers)");
        $display("****************************************");
        build_modbus_packet(16'hABCD, 8'hFF, 8'h10, 16'h1000, 16'h0005);
        send_packet(packet_length);
        check_result(16'hABCD, 8'hFF, 8'h10, 16'h1000, 16'h0005, 1'b1);
        
        // ====================================================================
        // END OF TESTS
        // ====================================================================
        repeat(10) @(posedge clk);
        
        $display("\n");
        $display("========================================");
        $display("TESTBENCH COMPLETE");
        $display("========================================\n");
        $display("Review the results above.");
        $display("All ✅ PASS means eth_parser.v is working correctly!\n");
        
        $finish;
    end
    
    // ========================================================================
    // MONITOR: Capture when modbus_packet_valid goes high
    // ========================================================================
    always @(posedge clk) begin
        if (modbus_packet_valid) begin
            $display(">>> MODBUS PACKET DETECTED at time %0t ns", $time);
            $display("    Transaction ID: 0x%04h", trans_id);
            $display("    Unit ID: 0x%02h", unit_id);
            $display("    Function Code: 0x%02h", func_code);
            $display("    Address: 0x%04h", address);
            $display("    Quantity: 0x%04h", quantity);
            
            // Capture the values for later verification
            packet_was_valid <= 1'b1;
            captured_trans_id <= trans_id;
            captured_unit_id <= unit_id;
            captured_func_code <= func_code;
            captured_address <= address;
            captured_quantity <= quantity;
        end
    end
    
endmodule

// ============================================================================
// END OF TESTBENCH
// ============================================================================
//
// HOW TO RUN THIS TESTBENCH:
//
// 1. In ModelSim:
//    vlog eth_parser.v tb_eth_parser.v
//    vsim -novopt tb_eth_parser
//    run -all
//
// 2. In Icarus Verilog:
//    iverilog -o tb_eth_parser.vvp eth_parser.v tb_eth_parser.v
//    vvp tb_eth_parser.vvp
//    gtkwave tb_eth_parser.vcd
//
// 3. Expected Output:
//    - Tests 1, 2, 6: Should PASS (valid Modbus packets detected)
//    - Tests 3, 4, 5: Should PASS (invalid packets correctly rejected)
//
// 4. Waveform Verification:
//    - Look for modbus_packet_valid pulse at end of valid packets
//    - Verify byte_counter increments from 0 to 65
//    - Check that extracted fields match input values
//
// ============================================================================