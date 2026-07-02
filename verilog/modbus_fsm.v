// =============================================================================
// modbus_fsm.v  (v2 - Quartus/DE1-SoC ready)
// Modbus/TCP Injection Detection Finite State Machine
//
// States (matching thesis Figure 6):
//   IDLE -> VALIDATE_FC -> VALIDATE_ADDR -> LOG_ALERT -> IDLE
//                       -> IDLE (valid non-write FC)
//
// Fix v2: FC whitelist check uses latched r_fc (not live input) to avoid
//         stale-input race if a new frame_valid arrives during processing.
//
// Whitelisted Function Codes:
//   0x01 Read Coils
//   0x02 Read Discrete Inputs
//   0x03 Read Holding Registers
//   0x04 Read Input Registers
//   0x05 Write Single Coil        (write -> address check)
//   0x06 Write Single Register    (write -> address check)
//   0x0F Write Multiple Coils     (write -> address check)
//   0x10 Write Multiple Registers (write -> address check)
// =============================================================================

module modbus_fsm (
    input  wire        clk,
    input  wire        rst_n,

    // Trigger from eth_parser (frame_done & is_modbus)
    input  wire        frame_valid,
    input  wire [7:0]  function_code,
    input  wire [15:0] data_address,
    input  wire [15:0] data_value,

    // Whitelist address range (configured by HPS at startup)
    input  wire [15:0] whitelist_addr_start,
    input  wire [15:0] whitelist_addr_end,

    // Alert outputs (alert_valid pulses 1 cycle)
    output reg         alert_fc_injection,
    output reg         alert_cmd_injection,
    output reg         alert_valid,
    output reg  [7:0]  alert_fc,
    output reg  [15:0] alert_addr,

    // FSM state for SignalTap debug
    output reg  [2:0]  fsm_state
);

// ---------------------------------------------------------------------------
// State encoding
// ---------------------------------------------------------------------------
localparam S_IDLE          = 3'd0;
localparam S_VALIDATE_FC   = 3'd1;
localparam S_VALIDATE_ADDR = 3'd2;
localparam S_LOG_ALERT     = 3'd3;

// ---------------------------------------------------------------------------
// Latched frame fields (captured on frame_valid to avoid race with next frame)
// ---------------------------------------------------------------------------
reg [2:0]  state;
reg [7:0]  r_fc;
reg [15:0] r_addr;
reg [15:0] r_val;
reg        r_alert_fc;
reg        r_alert_cmd;

// ---------------------------------------------------------------------------
// FC classification — use LATCHED r_fc, not live input
// ---------------------------------------------------------------------------
wire r_fc_is_whitelisted;
wire r_fc_is_write;

assign r_fc_is_whitelisted = (r_fc == 8'h01) ||  // Read Coils
                              (r_fc == 8'h02) ||  // Read Discrete Inputs
                              (r_fc == 8'h03) ||  // Read Holding Registers
                              (r_fc == 8'h04) ||  // Read Input Registers
                              (r_fc == 8'h05) ||  // Write Single Coil
                              (r_fc == 8'h06) ||  // Write Single Register
                              (r_fc == 8'h07) ||  // Read Exception Status
                              (r_fc == 8'h08) ||  // Diagnostics
                              (r_fc == 8'h0F) ||  // Write Multiple Coils
                              (r_fc == 8'h10) ||  // Write Multiple Registers
                              (r_fc == 8'h18);    // Read FIFO Queue

assign r_fc_is_write       = (r_fc == 8'h05) ||
                              (r_fc == 8'h06) ||
                              (r_fc == 8'h0F) ||
                              (r_fc == 8'h10);

// Multi-element writes (FC=0x0F coils, 0x10 registers) carry a quantity in
// r_val. A start address inside the whitelist can still address an extent
// (addr..addr+qty-1) that overflows past whitelist_addr_end — this is the
// "overflow" CMD injection variant. 17-bit arithmetic avoids 16-bit wrap.
wire        r_fc_is_multi_write = (r_fc == 8'h0F) || (r_fc == 8'h10);
wire [16:0] r_last_addr_ext     = {1'b0, r_addr} + {1'b0, r_val} - 17'd1;
wire        r_multi_addr_bad    = r_fc_is_multi_write &&
                                  ((r_val == 16'd0) ||
                                   (r_last_addr_ext > {1'b0, whitelist_addr_end}));

// ---------------------------------------------------------------------------
// FSM
// ---------------------------------------------------------------------------
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        state               <= S_IDLE;
        fsm_state           <= S_IDLE;
        r_fc                <= 8'd0;
        r_addr              <= 16'd0;
        r_val               <= 16'd0;
        r_alert_fc          <= 1'b0;
        r_alert_cmd         <= 1'b0;
        alert_fc_injection  <= 1'b0;
        alert_cmd_injection <= 1'b0;
        alert_valid         <= 1'b0;
        alert_fc            <= 8'd0;
        alert_addr          <= 16'd0;
    end else begin
        alert_valid         <= 1'b0;
        alert_fc_injection  <= 1'b0;
        alert_cmd_injection <= 1'b0;

        case (state)

            // -----------------------------------------------------------------
            S_IDLE: begin
                fsm_state <= S_IDLE;
                if (frame_valid) begin
                    r_fc        <= function_code;
                    r_addr      <= data_address;
                    r_val       <= data_value;
                    r_alert_fc  <= 1'b0;
                    r_alert_cmd <= 1'b0;
                    state       <= S_VALIDATE_FC;
                end
            end

            // -----------------------------------------------------------------
            // All checks use r_fc (latched) NOT the live function_code input
            // -----------------------------------------------------------------
            S_VALIDATE_FC: begin
                fsm_state <= S_VALIDATE_FC;
                if (!r_fc_is_whitelisted) begin
                    r_alert_fc <= 1'b1;
                    state      <= S_LOG_ALERT;
                end else if (r_fc_is_write) begin
                    state <= S_VALIDATE_ADDR;
                end else begin
                    // Valid read FC — no further check
                    state <= S_IDLE;
                end
            end

            // -----------------------------------------------------------------
            S_VALIDATE_ADDR: begin
                fsm_state <= S_VALIDATE_ADDR;
                if ((r_addr < whitelist_addr_start) ||
                    (r_addr > whitelist_addr_end) ||
                    r_multi_addr_bad) begin
                    r_alert_cmd <= 1'b1;
                    state       <= S_LOG_ALERT;
                end else begin
                    state <= S_IDLE;
                end
            end

            // -----------------------------------------------------------------
            S_LOG_ALERT: begin
                fsm_state           <= S_LOG_ALERT;
                alert_valid         <= 1'b1;
                alert_fc            <= r_fc;
                alert_addr          <= r_addr;
                alert_fc_injection  <= r_alert_fc;
                alert_cmd_injection <= r_alert_cmd;
                state               <= S_IDLE;
            end

            default: state <= S_IDLE;

        endcase
    end
end

endmodule