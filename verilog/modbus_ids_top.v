// ============================================================================
// MODULE: modbus_ids_top (FINAL VERSION)
// ============================================================================
// Description: Complete Integration of Modbus/TCP Intrusion Detection System
//              with Confusion Matrix Support for Chapter 4 Results
//
// Integrates:
//   1. eth_parser - Ethernet frame parser and Modbus field extraction
//   2. modbus_fsm - Attack detection with confusion matrix counters
//
// Author: Noe S Setenta Jr
// Date: February 2026
// Version: Final (with metrics collection)
// ============================================================================

`timescale 1ns / 1ps

module modbus_ids_top #(
    // Configurable address ranges (can be customized per deployment)
    parameter [15:0] COIL_ADDR_START = 16'h0000,
    parameter [15:0] COIL_ADDR_END   = 16'h00FF,
    parameter [15:0] REG_ADDR_START  = 16'h0000,
    parameter [15:0] REG_ADDR_END    = 16'h00FF
)(
    // ========================================================================
    // SYSTEM INPUTS
    // ========================================================================
    input wire clk,                 // 50 MHz clock from DE1-SoC
    input wire rst_n,               // Active-low reset (KEY[0])
    
    // ========================================================================
    // ETHERNET INTERFACE
    // ========================================================================
    // These come from your Ethernet MAC or packet capture interface
    input wire [7:0] rx_byte,       // Byte stream from Ethernet
    input wire       rx_valid,      // High when rx_byte is valid
    input wire       frame_start,   // Pulse at start of frame
    input wire       frame_end,     // Pulse at end of frame
    
    // ========================================================================
    // GROUND TRUTH INPUT (for testing/validation)
    // ========================================================================
    // Connect to switches (SW[0]) during testing
    // Set HIGH for attack packets, LOW for normal packets
    input wire       ground_truth_malicious,
    
    // ========================================================================
    // ALERT OUTPUTS
    // ========================================================================
    output wire [1:0] alert_type,   // 00=None, 01=FC_Inj, 10=Cmd_Inj
    output wire       alert_valid,  // Pulse when alert generated
    
    // ========================================================================
    // CONFUSION MATRIX OUTPUTS (for SignalTap/debugging)
    // ========================================================================
    output wire [31:0] counter_true_positive,
    output wire [31:0] counter_true_negative,
    output wire [31:0] counter_false_positive,
    output wire [31:0] counter_false_negative,
    output wire [31:0] packet_counter_total,
    
    // ========================================================================
    // LED OUTPUTS (DE1-SoC LEDR[9:0])
    // ========================================================================
    output wire [9:0] leds,
    
    // ========================================================================
    // DEBUG OUTPUTS (for SignalTap Logic Analyzer)
    // ========================================================================
    output wire        parsing_active,
    output wire [15:0] byte_counter,
    output wire        modbus_detected,
    output wire [3:0]  fsm_state,
    output wire [7:0]  current_func_code,
    output wire [15:0] current_address
);

    // ========================================================================
    // INTERNAL WIRING BETWEEN MODULES
    // ========================================================================
    
    // Parser → FSM signals
    wire        packet_valid;
    wire [15:0] trans_id;
    wire [7:0]  unit_id;
    wire [7:0]  func_code;
    wire [15:0] address;
    wire [15:0] quantity;
    
    // FSM debug signals
    wire [7:0]  last_detected_fc;
    wire [15:0] last_detected_addr;
    wire [31:0] packet_counter_safe;
    wire [31:0] packet_counter_fc_alert;
    wire [31:0] packet_counter_cmd_alert;
    
    // ========================================================================
    // MODULE 1: ETHERNET PARSER
    // ========================================================================
    // Parses Ethernet frames and extracts Modbus/TCP fields
    // ========================================================================
    
    eth_parser parser_inst (
        // System
        .clk(clk),
        .rst_n(rst_n),
        
        // Ethernet interface
        .rx_byte(rx_byte),
        .rx_valid(rx_valid),
        .frame_start(frame_start),
        .frame_end(frame_end),
        
        // Extracted Modbus fields → FSM
        .trans_id(trans_id),
        .unit_id(unit_id),
        .func_code(func_code),
        .address(address),
        .quantity(quantity),
        .modbus_packet_valid(packet_valid),
        
        // Debug
        .byte_counter(byte_counter),
        .parsing_active(parsing_active)
    );
    
    // ========================================================================
    // MODULE 2: MODBUS FSM (with Confusion Matrix)
    // ========================================================================
    // Detects attacks and maintains performance counters
    // ========================================================================
    
    modbus_fsm #(
        .COIL_ADDR_START(COIL_ADDR_START),
        .COIL_ADDR_END(COIL_ADDR_END),
        .REG_ADDR_START(REG_ADDR_START),
        .REG_ADDR_END(REG_ADDR_END)
    ) fsm_inst (
        // System
        .clk(clk),
        .rst_n(rst_n),
        
        // Packet inputs from parser
        .packet_valid(packet_valid),
        .trans_id(trans_id),
        .unit_id(unit_id),
        .func_code(func_code),
        .address(address),
        .quantity(quantity),
        
        // Ground truth (from switch during testing)
        .ground_truth_malicious(ground_truth_malicious),
        
        // Alert outputs
        .alert_type(alert_type),
        .alert_valid(alert_valid),
        
        // Confusion matrix counters → SignalTap
        .counter_true_positive(counter_true_positive),
        .counter_true_negative(counter_true_negative),
        .counter_false_positive(counter_false_positive),
        .counter_false_negative(counter_false_negative),
        
        // Legacy counters
        .packet_counter_total(packet_counter_total),
        .packet_counter_safe(packet_counter_safe),
        .packet_counter_fc_alert(packet_counter_fc_alert),
        .packet_counter_cmd_alert(packet_counter_cmd_alert),
        
        // Debug
        .current_state(fsm_state),
        .last_detected_fc(last_detected_fc),
        .last_detected_addr(last_detected_addr)
    );
    
    // ========================================================================
    // LED MAPPING FOR VISUAL FEEDBACK
    // ========================================================================
    // LEDR[0] - Heartbeat (parser active)
    // LEDR[1] - Valid Modbus packet detected
    // LEDR[2] - Function Code Injection alert (RED)
    // LEDR[3] - Command Injection alert (RED)
    // LEDR[4] - Any alert active
    // LEDR[5] - Ground truth indicator (shows current label)
    // LEDR[9:6] - FSM state (binary)
    // ========================================================================
    
    assign leds[0] = parsing_active;
    assign leds[1] = packet_valid;
    assign leds[2] = (alert_valid && alert_type == 2'b01);  // FC injection
    assign leds[3] = (alert_valid && alert_type == 2'b10);  // Cmd injection
    assign leds[4] = alert_valid;
    assign leds[5] = ground_truth_malicious;  // Shows what packet SHOULD be
    assign leds[9:6] = fsm_state;
    
    // ========================================================================
    // DEBUG SIGNAL ASSIGNMENTS
    // ========================================================================
    
    assign modbus_detected = packet_valid;
    assign current_func_code = last_detected_fc;
    assign current_address = last_detected_addr;
    
endmodule

// ============================================================================
// PIN ASSIGNMENTS FOR QUARTUS (add to .qsf file)
// ============================================================================
//
// # Clock and Reset
// set_location_assignment PIN_AF14 -to clk
// set_location_assignment PIN_AA14 -to rst_n
//
// # Ground Truth Switch (for testing)
// set_location_assignment PIN_AB12 -to ground_truth_malicious  # SW[0]
//
// # LEDs
// set_location_assignment PIN_V16 -to leds[0]   # LEDR[0]
// set_location_assignment PIN_W16 -to leds[1]   # LEDR[1]
// set_location_assignment PIN_V17 -to leds[2]   # LEDR[2]
// set_location_assignment PIN_V18 -to leds[3]   # LEDR[3]
// set_location_assignment PIN_W17 -to leds[4]   # LEDR[4]
// set_location_assignment PIN_W19 -to leds[5]   # LEDR[5]
// set_location_assignment PIN_Y19 -to leds[6]   # LEDR[6]
// set_location_assignment PIN_W20 -to leds[7]   # LEDR[7]
// set_location_assignment PIN_W21 -to leds[8]   # LEDR[8]
// set_location_assignment PIN_Y21 -to leds[9]   # LEDR[9]
//
// ============================================================================