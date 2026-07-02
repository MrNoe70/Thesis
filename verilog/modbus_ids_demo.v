// =============================================================================
// modbus_ids_demo.v — HPS-Free FPGA Demo for Modbus/TCP IDS
//
// Replaces modbus_ids_top.v for on-board demonstration without HPS.
// Instantiates frame_injector → eth_parser → modbus_fsm.
// Results are shown on LEDR and HEX displays.
//
// Board controls (DE1-SoC):
//
//   SW[2:0]  Frame type selector:
//              000 = FC=03 Read Holding Regs  addr=0x0010  (LEGITIMATE)
//              001 = FC=01 Read Coils         addr=0x0050  (LEGITIMATE)
//              010 = FC=06 Write Reg          addr=0x0050  (LEGITIMATE)
//              011 = FC=06 Write Reg          addr=0x0200  (CMD INJECTION)
//              100 = FC=0F Write Multi Coils  addr=0x1000  (CMD INJECTION)
//              101 = FC=0xAA unknown                       (FC  INJECTION)
//              110 = FC=0xFF unknown                       (FC  INJECTION)
//              111 = ARP frame EtherType=0x0806            (PARSE ERROR)
//
//   SW[8]    Auto-send mode: cycles through all 8 frame types automatically
//              (~0.67 s per frame).  SW[2:0] is ignored in this mode.
//
//   SW[9]    Clear alert latches (hold high to reset LEDR[0:2] and HEX)
//
//   KEY[0]   Manual send trigger (active-low, press once = send one frame)
//              Ignored while SW[8]=1.
//
// LED indicators (LEDR):
//   [0]  Any injection or parse error detected (latched)
//   [1]  FC injection latched    (unknown function code)
//   [2]  CMD injection latched   (write address outside whitelist)
//   [3]  parse_error             (not a valid Modbus/TCP frame)
//   [4]  is_modbus               (last frame was valid Modbus/TCP)
//   [5]  busy                    (frame_injector is sending)
//   [6]  alert_valid             (live 1-cycle pulse from modbus_fsm)
//   [7]  1                       (always on — alive indicator)
//   [8]  por_reset_n             (power-on reset done; always on after ~5 µs)
//   [9]  0                       (unused)
//
// 7-Segment display:
//   HEX1:HEX0  Alert function code   (hex, e.g. "AA" for FC injection 0xAA)
//   HEX3:HEX2  Alert address[7:0]    (hex, lower byte of offending address)
//   HEX4       Alert type            (0=none, 1=FC inj, 2=CMD inj, 3=parse err)
//   HEX5       Frame type selected   (0-7, matches SW[2:0] or auto cycle)
//
// Whitelist hardcoded: 0x0000–0x00FF
// Device: 5CSEMA5F31C6  (Cyclone V SoC, DE1-SoC)
// =============================================================================
`timescale 1ns/1ps

module modbus_ids_demo (
    input  wire        CLOCK_50,
    input  wire [9:0]  SW,
    input  wire [3:0]  KEY,       // active-low push buttons
    output wire [9:0]  LEDR,
    output wire [6:0]  HEX0, HEX1, HEX2, HEX3, HEX4, HEX5
);

// =============================================================================
// Power-on reset — same approach as modbus_ids_top:
// Goes high after 256 CLOCK_50 cycles (~5 µs) independently of HPS.
// =============================================================================
reg [7:0] por_count   = 8'd0;
reg       por_reset_n = 1'b0;

always @(posedge CLOCK_50) begin
    if (!por_reset_n) begin
        if (por_count == 8'hFF) por_reset_n <= 1'b1;
        else                    por_count   <= por_count + 8'd1;
    end
end

wire rst_n = por_reset_n;

// =============================================================================
// KEY[0] falling-edge detector (active-low button → press = 1→0 transition)
// =============================================================================
reg key0_r;
always @(posedge CLOCK_50 or negedge rst_n)
    if (!rst_n) key0_r <= 1'b1;
    else        key0_r <= KEY[0];

wire key0_press = key0_r && !KEY[0];   // 1-cycle pulse on button press

// =============================================================================
// Auto-send mode (SW[8]=1): cycles frame types 0-7, fires every ~0.67 s
// =============================================================================
reg [24:0] auto_cnt;
always @(posedge CLOCK_50 or negedge rst_n)
    if (!rst_n) auto_cnt <= 25'd0;
    else        auto_cnt <= auto_cnt + 25'd1;

wire auto_tick = (auto_cnt == 25'd0);  // fires every 2^25 = ~33.5 M cycles

reg [2:0] auto_sel;
always @(posedge CLOCK_50 or negedge rst_n)
    if (!rst_n) auto_sel <= 3'd0;
    else if (SW[8] && auto_tick) auto_sel <= auto_sel + 3'd1;

wire [2:0] frame_sel = SW[8] ? auto_sel   : SW[2:0];
wire       trigger   = SW[8] ? auto_tick  : key0_press;

// =============================================================================
// Pipeline signals
// =============================================================================
wire        rx_valid, rx_sof, rx_eof;
wire [7:0]  rx_data;
wire        busy;

wire        frame_done, is_modbus, parse_error;
wire [7:0]  unit_id, function_code;
wire [15:0] data_address, data_value;

wire        alert_valid, alert_fc_injection, alert_cmd_injection;
wire [7:0]  alert_fc;
wire [15:0] alert_addr;
wire [2:0]  fsm_state;

// Whitelist: 0x0000–0x00FF (matches the 3 CMD injection scenarios in the demo)
wire [15:0] wl_start = 16'h0000;
wire [15:0] wl_end   = 16'h00FF;

// =============================================================================
// Module instantiations
// =============================================================================
frame_injector u_injector (
    .clk       (CLOCK_50),
    .rst_n     (rst_n),
    .frame_sel (frame_sel),
    .trigger   (trigger),
    .rx_valid  (rx_valid),
    .rx_data   (rx_data),
    .rx_sof    (rx_sof),
    .rx_eof    (rx_eof),
    .busy      (busy)
);

eth_parser u_parser (
    .clk           (CLOCK_50),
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

modbus_fsm u_fsm (
    .clk                  (CLOCK_50),
    .rst_n                (rst_n),
    .frame_valid          (frame_done & is_modbus),
    .function_code        (function_code),
    .data_address         (data_address),
    .data_value           (data_value),
    .whitelist_addr_start (wl_start),
    .whitelist_addr_end   (wl_end),
    .alert_fc_injection   (alert_fc_injection),
    .alert_cmd_injection  (alert_cmd_injection),
    .alert_valid          (alert_valid),
    .alert_fc             (alert_fc),
    .alert_addr           (alert_addr),
    .fsm_state            (fsm_state)
);

// =============================================================================
// Alert latches — persist until SW[9] is held high
// =============================================================================
reg        latch_alert_any;
reg        latch_alert_fc;
reg        latch_alert_cmd;
reg [7:0]  latch_fc_code;
reg [15:0] latch_addr_val;

always @(posedge CLOCK_50 or negedge rst_n) begin
    if (!rst_n) begin
        latch_alert_any <= 1'b0;
        latch_alert_fc  <= 1'b0;
        latch_alert_cmd <= 1'b0;
        latch_fc_code   <= 8'd0;
        latch_addr_val  <= 16'd0;
    end else if (SW[9]) begin
        latch_alert_any <= 1'b0;
        latch_alert_fc  <= 1'b0;
        latch_alert_cmd <= 1'b0;
    end else if (alert_valid) begin
        latch_alert_any <= 1'b1;
        latch_alert_fc  <= alert_fc_injection;
        latch_alert_cmd <= alert_cmd_injection;
        latch_fc_code   <= alert_fc;
        latch_addr_val  <= alert_addr;
    end
end

// =============================================================================
// LED assignments
// =============================================================================
assign LEDR[0] = latch_alert_any;
assign LEDR[1] = latch_alert_fc;
assign LEDR[2] = latch_alert_cmd;
assign LEDR[3] = parse_error;
assign LEDR[4] = is_modbus;
assign LEDR[5] = busy;
assign LEDR[6] = alert_valid;
assign LEDR[7] = 1'b1;           // alive
assign LEDR[8] = por_reset_n;    // on ~5 µs after power-up
assign LEDR[9] = 1'b0;

// =============================================================================
// 7-Segment display — inline decoder (avoids duplicate seg7 module)
// Common-anode display, active-low segment drive
// =============================================================================
function [6:0] seg7;
    input [3:0] v;
    begin
        case (v)
            4'h0: seg7 = 7'b1000000;
            4'h1: seg7 = 7'b1111001;
            4'h2: seg7 = 7'b0100100;
            4'h3: seg7 = 7'b0110000;
            4'h4: seg7 = 7'b0011001;
            4'h5: seg7 = 7'b0010010;
            4'h6: seg7 = 7'b0000010;
            4'h7: seg7 = 7'b1111000;
            4'h8: seg7 = 7'b0000000;
            4'h9: seg7 = 7'b0010000;
            4'hA: seg7 = 7'b0001000;
            4'hB: seg7 = 7'b0000011;
            4'hC: seg7 = 7'b1000110;
            4'hD: seg7 = 7'b0100001;
            4'hE: seg7 = 7'b0000110;
            4'hF: seg7 = 7'b0001110;
            default: seg7 = 7'b1111111; // blank
        endcase
    end
endfunction

// Alert type encoding for HEX4:
//   0 = no alert   1 = FC injection   2 = CMD injection   3 = parse error
wire [3:0] alert_type =
    latch_alert_any ? (latch_alert_fc ? 4'd1 : 4'd2) :
    parse_error     ? 4'd3 : 4'd0;

assign HEX0 = seg7(latch_fc_code[3:0]);     // alert FC  low nibble
assign HEX1 = seg7(latch_fc_code[7:4]);     // alert FC  high nibble
assign HEX2 = seg7(latch_addr_val[3:0]);    // alert addr low nibble
assign HEX3 = seg7(latch_addr_val[7:4]);    // alert addr high nibble
assign HEX4 = seg7(alert_type);             // 0=ok 1=fc_inj 2=cmd_inj 3=parse_err
assign HEX5 = seg7({1'b0, frame_sel});      // current frame type (0-7)

endmodule
