// =============================================================================
// modbus_ids_top_sim.v — Simulation-only top level
//
// This is a stripped-down version of modbus_ids_top.v with:
//   - soc_system instantiation removed (no Cyclone V IP libraries needed)
//   - All HPS_* physical pins removed
//   - The Avalon-MM slave signals (avs_write, avs_read, avs_address,
//     avs_writedata, avs_readdata) exposed directly as module ports so
//     that the testbench can drive them
//
// Use this file in simulation only.  For synthesis on the real DE1-SoC
// board, use the unmodified modbus_ids_top.v.
//
// Wire it up in the testbench as:
//
//     modbus_ids_top dut (
//         .CLOCK_50    (clk),
//         .avs_write   (avs_write),
//         .avs_read    (avs_read),
//         .avs_address (avs_address),
//         .avs_writedata (avs_writedata),
//         .avs_readdata  (avs_readdata),
//         .LEDR (LEDR),
//         .HEX0 (HEX0), .HEX1 (HEX1), .HEX2 (HEX2),
//         .HEX3 (HEX3), .HEX4 (HEX4), .HEX5 (HEX5),
//         .SW   (SW)
//     );
// =============================================================================

module modbus_ids_top (
    input  wire        CLOCK_50,

    // Avalon-MM slave interface (driven by the testbench)
    input  wire        avs_write,
    input  wire        avs_read,
    input  wire [2:0]  avs_address,
    input  wire [31:0] avs_writedata,
    output wire [31:0] avs_readdata,

    // FPGA User I/O
    output wire [9:0]  LEDR,
    output wire [6:0]  HEX0,
    output wire [6:0]  HEX1,
    output wire [6:0]  HEX2,
    output wire [6:0]  HEX3,
    output wire [6:0]  HEX4,
    output wire [6:0]  HEX5,
    input  wire [9:0]  SW
);

// =============================================================================
// Clock
// =============================================================================
wire fpga_clk;
assign fpga_clk = CLOCK_50;

// =============================================================================
// Power-On Reset — same as synthesis build
// Goes high after 256 CLOCK_50 cycles
// =============================================================================
reg [7:0] por_count   = 8'd0;
reg       por_reset_n = 1'b0;

always @(posedge CLOCK_50) begin
    if (!por_reset_n) begin
        if (por_count == 8'hFF)
            por_reset_n <= 1'b1;
        else
            por_count <= por_count + 8'd1;
    end
end

wire rst_n = por_reset_n;

// =============================================================================
// Detection pipeline signals
// =============================================================================
wire        rx_valid, rx_sof, rx_eof;
wire [7:0]  rx_data;
wire [15:0] whitelist_addr_start, whitelist_addr_end;
wire        bridge_ready, frame_active;
wire        frame_done, is_modbus, parse_error;
wire [7:0]  unit_id, function_code;
wire [15:0] data_address, data_value;
wire        alert_valid, alert_fc_injection, alert_cmd_injection;
wire [7:0]  alert_fc;
wire [15:0] alert_addr;
wire [2:0]  fsm_state;

// =============================================================================
// Alert latch for LED/HEX display — identical to synthesis build
// =============================================================================
reg        latch_alert_any;
reg        latch_alert_fc;
reg        latch_alert_cmd;
reg [7:0]  latch_alert_fc_code;
reg [15:0] latch_alert_addr_val;

always @(posedge CLOCK_50 or negedge rst_n) begin
    if (!rst_n) begin
        latch_alert_any      <= 1'b0;
        latch_alert_fc       <= 1'b0;
        latch_alert_cmd      <= 1'b0;
        latch_alert_fc_code  <= 8'd0;
        latch_alert_addr_val <= 16'd0;
    end else if (SW[0]) begin
        latch_alert_any <= 1'b0;
        latch_alert_fc  <= 1'b0;
        latch_alert_cmd <= 1'b0;
    end else if (alert_valid) begin
        latch_alert_any      <= 1'b1;
        latch_alert_fc       <= alert_fc_injection;
        latch_alert_cmd      <= alert_cmd_injection;
        latch_alert_fc_code  <= alert_fc;
        latch_alert_addr_val <= alert_addr;
    end
end

// =============================================================================
// hps_bridge_rx — driven directly by the testbench's avs_* signals
// =============================================================================
hps_bridge_rx u_bridge (
    .clk                  (fpga_clk),
    .rst_n                (rst_n),
    .avs_write            (avs_write),
    .avs_read             (avs_read),
    .avs_address          (avs_address),
    .avs_writedata        (avs_writedata),
    .avs_readdata         (avs_readdata),
    .rx_valid             (rx_valid),
    .rx_data              (rx_data),
    .rx_sof               (rx_sof),
    .rx_eof               (rx_eof),
    .whitelist_addr_start (whitelist_addr_start),
    .whitelist_addr_end   (whitelist_addr_end),
    .alert_valid          (alert_valid),
    .alert_fc_injection   (alert_fc_injection),
    .alert_cmd_injection  (alert_cmd_injection),
    .alert_fc             (alert_fc),
    .alert_addr           (alert_addr),
    .bridge_ready         (bridge_ready),
    .frame_active         (frame_active)
);

// =============================================================================
// eth_parser
// =============================================================================
eth_parser u_parser (
    .clk           (fpga_clk),
    .rst_n         (rst_n),
    .rx_valid      (rx_valid),
    .rx_data       (rx_data),
    .rx_sof        (rx_sof),
    .rx_eof        (rx_eof),
    .frame_done    (frame_done),
    .is_modbus     (is_modbus),
    .unit_id       (unit_id),
    .function_code (function_code),
    .data_address  (data_address),
    .data_value    (data_value),
    .parse_error   (parse_error)
);

// =============================================================================
// modbus_fsm
// =============================================================================
modbus_fsm u_fsm (
    .clk                  (fpga_clk),
    .rst_n                (rst_n),
    .frame_valid          (frame_done & is_modbus),
    .function_code        (function_code),
    .data_address         (data_address),
    .data_value           (data_value),
    .whitelist_addr_start (whitelist_addr_start),
    .whitelist_addr_end   (whitelist_addr_end),
    .alert_fc_injection   (alert_fc_injection),
    .alert_cmd_injection  (alert_cmd_injection),
    .alert_valid          (alert_valid),
    .alert_fc             (alert_fc),
    .alert_addr           (alert_addr),
    .fsm_state            (fsm_state)
);

// =============================================================================
// LED assignments — same as synthesis build (LEDR[9] tied to 1 since no HPS)
// =============================================================================
assign LEDR[0] = latch_alert_any;
assign LEDR[1] = latch_alert_fc;
assign LEDR[2] = latch_alert_cmd;
assign LEDR[3] = parse_error;
assign LEDR[4] = frame_done & is_modbus;
assign LEDR[5] = alert_valid;
assign LEDR[6] = frame_active;
assign LEDR[7] = bridge_ready;
assign LEDR[8] = por_reset_n;
assign LEDR[9] = 1'b1;  // synth version monitors HPS reset; sim has no HPS

// =============================================================================
// 7-Segment displays
// =============================================================================
seg7 u_hex0 (.val(latch_alert_fc_code[3:0]),  .seg(HEX0));
seg7 u_hex1 (.val(latch_alert_fc_code[7:4]),  .seg(HEX1));
seg7 u_hex2 (.val(latch_alert_addr_val[3:0]), .seg(HEX2));
seg7 u_hex3 (.val(latch_alert_addr_val[7:4]), .seg(HEX3));
assign HEX4 = 7'b1111111;
assign HEX5 = 7'b1111111;

endmodule

// =============================================================================
// seg7: 4-bit hex to 7-segment decoder (active-low, common anode)
// =============================================================================
module seg7 (
    input  wire [3:0] val,
    output reg  [6:0] seg
);
always @(*) begin
    case (val)
        4'h0: seg = 7'b1000000;
        4'h1: seg = 7'b1111001;
        4'h2: seg = 7'b0100100;
        4'h3: seg = 7'b0110000;
        4'h4: seg = 7'b0011001;
        4'h5: seg = 7'b0010010;
        4'h6: seg = 7'b0000010;
        4'h7: seg = 7'b1111000;
        4'h8: seg = 7'b0000000;
        4'h9: seg = 7'b0010000;
        4'hA: seg = 7'b0001000;
        4'hB: seg = 7'b0000011;
        4'hC: seg = 7'b1000110;
        4'hD: seg = 7'b0100001;
        4'hE: seg = 7'b0000110;
        4'hF: seg = 7'b0001110;
        default: seg = 7'b1111111;
    endcase
end
endmodule
