// ============================================================================
// MODULE: modbus_fsm 
// ============================================================================
// Description: Finite State Machine for Modbus/TCP Injection Attack Detection

// Author: Noe S Setenta Jr
// ============================================================================

`timescale 1ns / 1ps

module modbus_fsm #(
    // ========================================================================
    // CONFIGURATION PARAMETERS
    // ========================================================================
    // Override these when instantiating to customize for different substations
    // Example: modbus_fsm #(.COIL_ADDR_END(16'h01FF)) fsm_inst (...);
    // ========================================================================
    
    parameter [15:0] COIL_ADDR_START = 16'h0000,  // Coil range start (default: 0)
    parameter [15:0] COIL_ADDR_END   = 16'h00FF,  // Coil range end (default: 255)
    parameter [15:0] REG_ADDR_START  = 16'h0000,  // Register range start (default: 0)
    parameter [15:0] REG_ADDR_END    = 16'h00FF   // Register range end (default: 255)
)(
    // ========================================================================
    // INPUTS
    // ========================================================================
    input wire clk,
    input wire rst_n,
    
    // Packet fields from eth_parser
    input wire        packet_valid,
    input wire [15:0] trans_id,
    input wire [7:0]  unit_id,
    input wire [7:0]  func_code,
    input wire [15:0] address,
    input wire [15:0] quantity,
    
    // Ground truth label (for testbench evaluation)
    // 1'b0 = Normal/Safe packet, 1'b1 = Malicious packet
    input wire        ground_truth_malicious,
    
    // ========================================================================
    // OUTPUTS
    // ========================================================================
    output reg [1:0] alert_type,
    output reg       alert_valid,
    
    // Complete confusion matrix counters (for Chapter 4)
    output reg [31:0] counter_true_positive,   // Attack correctly detected
    output reg [31:0] counter_true_negative,   // Normal correctly allowed
    output reg [31:0] counter_false_positive,  // Normal incorrectly flagged
    output reg [31:0] counter_false_negative,  // Attack missed
    
    // Legacy counters (keep for compatibility)
    output reg [31:0] packet_counter_total,
    output reg [31:0] packet_counter_safe,
    output reg [31:0] packet_counter_fc_alert,
    output reg [31:0] packet_counter_cmd_alert,
    
    // Debug outputs
    output reg [3:0] current_state,
    output reg [7:0] last_detected_fc,
    output reg [15:0] last_detected_addr
);

    // ========================================================================
    // STATE DEFINITIONS
    // ========================================================================
    localparam STATE_IDLE               = 4'd0;
    localparam STATE_EXTRACT_MODBUS     = 4'd3;
    localparam STATE_VALIDATE_FC        = 4'd4;
    localparam STATE_VALIDATE_ADDRESS   = 4'd5;
    localparam STATE_LOG_ALERT          = 4'd6;
    
    // ========================================================================
    // ALERT TYPE DEFINITIONS
    // ========================================================================
    localparam ALERT_NONE               = 2'b00;
    localparam ALERT_FC_INJECTION       = 2'b01;
    localparam ALERT_CMD_INJECTION      = 2'b10;
    
    // ========================================================================
    // FUNCTION CODE WHITELIST
    // ========================================================================
    localparam FC_READ_COILS            = 8'h01;
    localparam FC_READ_DISCRETE_INPUTS  = 8'h02;
    localparam FC_READ_HOLDING_REGS     = 8'h03;
    localparam FC_READ_INPUT_REGS       = 8'h04;
    localparam FC_WRITE_SINGLE_COIL     = 8'h05;
    localparam FC_WRITE_SINGLE_REG      = 8'h06;
    localparam FC_WRITE_MULTIPLE_COILS  = 8'h0F;
    localparam FC_WRITE_MULTIPLE_REGS   = 8'h10;
    localparam FC_READ_EXCEPTION_STATUS = 8'h07;
    localparam FC_DIAGNOSTICS           = 8'h08;
    localparam FC_READ_FIFO_QUEUE       = 8'h18;
    
    // ========================================================================
    // INTERNAL REGISTERS
    // ========================================================================
    reg [3:0] state, next_state;
    reg is_write_command, is_valid_fc, is_valid_address;
    reg [7:0]  latched_func_code;
    reg [15:0] latched_address, latched_quantity, latched_trans_id;
    reg        latched_ground_truth;  // Latched ground truth label
    
    // ========================================================================
    // FUNCTION CODE VALIDATION
    // ========================================================================
    always @(*) begin
        case (latched_func_code)
            FC_READ_COILS, FC_READ_DISCRETE_INPUTS, FC_READ_HOLDING_REGS,
            FC_READ_INPUT_REGS, FC_WRITE_SINGLE_COIL, FC_WRITE_SINGLE_REG,
            FC_WRITE_MULTIPLE_COILS, FC_WRITE_MULTIPLE_REGS,
            FC_READ_EXCEPTION_STATUS, FC_DIAGNOSTICS, FC_READ_FIFO_QUEUE:
                is_valid_fc = 1'b1;
            default:
                is_valid_fc = 1'b0;
        endcase
    end
    
    // ========================================================================
    // WRITE COMMAND DETECTION
    // ========================================================================
    always @(*) begin
        case (latched_func_code)
            FC_WRITE_SINGLE_COIL, FC_WRITE_SINGLE_REG,
            FC_WRITE_MULTIPLE_COILS, FC_WRITE_MULTIPLE_REGS:
                is_write_command = 1'b1;
            default:
                is_write_command = 1'b0;
        endcase
    end
    
    // ========================================================================
    // ADDRESS RANGE VALIDATION (WITH OVERFLOW PROTECTION)
    // ========================================================================
    // CRITICAL SECURITY FIX: Prevents integer wrap-around attacks
    // ========================================================================
    always @(*) begin
        is_valid_address = 1'b0;
        
        case (latched_func_code)
            FC_WRITE_SINGLE_COIL: begin
                if (latched_address >= COIL_ADDR_START && 
                    latched_address <= COIL_ADDR_END)
                    is_valid_address = 1'b1;
            end
            
            FC_WRITE_MULTIPLE_COILS: begin
                // OVERFLOW PROTECTION: 4 checks
                // 1. Quantity > 0
                // 2. Start address in range
                // 3. End address in range
                // 4. No integer overflow (address + quantity > address)
                if (latched_quantity > 16'd0 &&
                    latched_address >= COIL_ADDR_START &&
                    latched_address <= COIL_ADDR_END &&
                    (latched_address + latched_quantity - 16'd1) <= COIL_ADDR_END &&
                    (latched_address + latched_quantity) > latched_address)
                    is_valid_address = 1'b1;
            end
            
            FC_WRITE_SINGLE_REG: begin
                if (latched_address >= REG_ADDR_START && 
                    latched_address <= REG_ADDR_END)
                    is_valid_address = 1'b1;
            end
            
            FC_WRITE_MULTIPLE_REGS: begin
                // Same overflow protection as coils
                if (latched_quantity > 16'd0 &&
                    latched_address >= REG_ADDR_START &&
                    latched_address <= REG_ADDR_END &&
                    (latched_address + latched_quantity - 16'd1) <= REG_ADDR_END &&
                    (latched_address + latched_quantity) > latched_address)
                    is_valid_address = 1'b1;
            end
            
            default:
                is_valid_address = 1'b1;  // Non-write commands don't need validation
        endcase
    end
    
    // ========================================================================
    // STATE REGISTER
    // ========================================================================
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            state <= STATE_IDLE;
        else
            state <= next_state;
    end
    
    // ========================================================================
    // PACKET FIELD LATCHING
    // ========================================================================
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            latched_func_code    <= 8'd0;
            latched_address      <= 16'd0;
            latched_quantity     <= 16'd0;
            latched_trans_id     <= 16'd0;
            latched_ground_truth <= 1'b0;
        end else if (packet_valid) begin
            latched_func_code    <= func_code;
            latched_address      <= address;
            latched_quantity     <= quantity;
            latched_trans_id     <= trans_id;
            latched_ground_truth <= ground_truth_malicious;
        end
    end
    
    // ========================================================================
    // NEXT STATE LOGIC
    // ========================================================================
    always @(*) begin
        next_state = state;
        
        case (state)
            STATE_IDLE: begin
                if (packet_valid)
                    next_state = STATE_EXTRACT_MODBUS;
            end
            
            STATE_EXTRACT_MODBUS: begin
                next_state = STATE_VALIDATE_FC;
            end
            
            STATE_VALIDATE_FC: begin
                if (!is_valid_fc)
                    next_state = STATE_LOG_ALERT;
                else if (is_write_command)
                    next_state = STATE_VALIDATE_ADDRESS;
                else
                    next_state = STATE_IDLE;
            end
            
            STATE_VALIDATE_ADDRESS: begin
                if (!is_valid_address)
                    next_state = STATE_LOG_ALERT;
                else
                    next_state = STATE_IDLE;
            end
            
            STATE_LOG_ALERT: begin
                next_state = STATE_IDLE;
            end
            
            default:
                next_state = STATE_IDLE;
        endcase
    end
    
    // ========================================================================
    // OUTPUT LOGIC WITH PACKET COUNTERS
    // ========================================================================
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            alert_type               <= ALERT_NONE;
            alert_valid              <= 1'b0;
            current_state            <= 4'd0;
            last_detected_fc         <= 8'd0;
            last_detected_addr       <= 16'd0;
            
            // Initialize confusion matrix counters
            counter_true_positive    <= 32'd0;
            counter_true_negative    <= 32'd0;
            counter_false_positive   <= 32'd0;
            counter_false_negative   <= 32'd0;
            
            // Initialize legacy counters
            packet_counter_total     <= 32'd0;
            packet_counter_safe      <= 32'd0;
            packet_counter_fc_alert  <= 32'd0;
            packet_counter_cmd_alert <= 32'd0;
        end else begin
            current_state <= state;
            alert_valid   <= 1'b0;
            alert_type    <= ALERT_NONE;
            
            // Count total packets when entering EXTRACT state
            if (state == STATE_EXTRACT_MODBUS && current_state == STATE_IDLE)
                packet_counter_total <= packet_counter_total + 32'd1;
            
            case (state)
                STATE_LOG_ALERT: begin
                    alert_valid <= 1'b1;
                    
                    if (!is_valid_fc) begin
                        alert_type               <= ALERT_FC_INJECTION;
                        last_detected_fc         <= latched_func_code;
                        last_detected_addr       <= 16'd0;
                        packet_counter_fc_alert  <= packet_counter_fc_alert + 32'd1;
                        
                        // Confusion matrix: Alert was raised
                        if (latched_ground_truth) begin
                            // Ground truth says malicious → Correctly detected
                            counter_true_positive <= counter_true_positive + 32'd1;
                        end else begin
                            // Ground truth says normal → False alarm!
                            counter_false_positive <= counter_false_positive + 32'd1;
                        end
                        
                    end else if (!is_valid_address) begin
                        alert_type               <= ALERT_CMD_INJECTION;
                        last_detected_fc         <= latched_func_code;
                        last_detected_addr       <= latched_address;
                        packet_counter_cmd_alert <= packet_counter_cmd_alert + 32'd1;
                        
                        // Confusion matrix: Alert was raised
                        if (latched_ground_truth) begin
                            counter_true_positive <= counter_true_positive + 32'd1;
                        end else begin
                            counter_false_positive <= counter_false_positive + 32'd1;
                        end
                    end
                end
                
                STATE_IDLE: begin
                    // Count safe packets when transitioning from validation to IDLE
                    if (current_state == STATE_VALIDATE_FC && is_valid_fc && !is_write_command) begin
                        packet_counter_safe <= packet_counter_safe + 32'd1;
                        
                        // Confusion matrix: No alert was raised (passed validation)
                        if (latched_ground_truth) begin
                            // Ground truth says malicious but we allowed it → Missed attack!
                            counter_false_negative <= counter_false_negative + 32'd1;
                        end else begin
                            // Ground truth says normal and we allowed it → Correct!
                            counter_true_negative <= counter_true_negative + 32'd1;
                        end
                        
                    end else if (current_state == STATE_VALIDATE_ADDRESS && is_valid_address) begin
                        packet_counter_safe <= packet_counter_safe + 32'd1;
                        
                        // Confusion matrix: No alert for write command
                        if (latched_ground_truth) begin
                            counter_false_negative <= counter_false_negative + 32'd1;
                        end else begin
                            counter_true_negative <= counter_true_negative + 32'd1;
                        end
                    end
                end
            endcase
        end
    end
    
endmodule
