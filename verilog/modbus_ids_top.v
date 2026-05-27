// =============================================================================
// modbus_ids_top.v — Hardware-Accelerated Modbus/TCP IDS for DE1-SoC
//
// We use Avalon-MM Pipeline Bridge in soc_system.qsys.
// AXI handshake is fully handled inside Platform Designer's interconnect.
// We now connect to clean Avalon-MM signals (mm_bridge_master_*).
//
// Memory map (HPS sees these at base 0xFF200000):
//   0xFF200000  word 0  CTRL         (W)
//   0xFF200004  word 1  DATA         (W)
//   0xFF200008  word 2  STATUS       (R)
//   0xFF20000C  word 3  WLIST        (W)
//   0xFF200010  word 4  ALERT_STATUS (R)
//   0xFF200014  word 5  ALERT_CLR    (W)
//   0xFF200018  word 6  DET_CYCLES   (R)  bits[15:0] = FPGA cycles from rx_eof to alert_valid
//
// Note: mm_bridge_master_address is in BYTE units (8-bit address width).
//       To get word index, shift right by 2: avs_address = address[4:2].
//
// Device: 5CSEMA5F31C6 (Cyclone V SoC), Quartus 18.1
// =============================================================================

module modbus_ids_top (
    input  wire        CLOCK_50,

    // HPS DDR3
    output wire [14:0] HPS_DDR3_ADDR,
    output wire [2:0]  HPS_DDR3_BA,
    output wire        HPS_DDR3_CAS_N,
    output wire        HPS_DDR3_CKE,
    output wire        HPS_DDR3_CK_N,
    output wire        HPS_DDR3_CK_P,
    output wire        HPS_DDR3_CS_N,
    output wire [3:0]  HPS_DDR3_DM,
    inout  wire [31:0] HPS_DDR3_DQ,
    inout  wire [3:0]  HPS_DDR3_DQS_N,
    inout  wire [3:0]  HPS_DDR3_DQS_P,
    output wire        HPS_DDR3_ODT,
    output wire        HPS_DDR3_RAS_N,
    output wire        HPS_DDR3_RESET_N,
    output wire        HPS_DDR3_WE_N,
    input  wire        HPS_DDR3_RZQ,

    // HPS Ethernet EMAC1
    output wire        HPS_ENET_GTX_CLK,
    inout  wire        HPS_ENET_MDIO,
    output wire        HPS_ENET_MDC,
    input  wire        HPS_ENET_RX_CLK,
    input  wire        HPS_ENET_RX_DATA0,
    input  wire        HPS_ENET_RX_DATA1,
    input  wire        HPS_ENET_RX_DATA2,
    input  wire        HPS_ENET_RX_DATA3,
    input  wire        HPS_ENET_RX_DV,
    output wire        HPS_ENET_TX_DATA0,
    output wire        HPS_ENET_TX_DATA1,
    output wire        HPS_ENET_TX_DATA2,
    output wire        HPS_ENET_TX_DATA3,
    output wire        HPS_ENET_TX_EN,

    // HPS SD Card
    output wire        HPS_SD_CLK,
    inout  wire        HPS_SD_CMD,
    inout  wire        HPS_SD_DATA0,
    inout  wire        HPS_SD_DATA1,
    inout  wire        HPS_SD_DATA2,
    inout  wire        HPS_SD_DATA3,

    // HPS UART
    input  wire        HPS_UART_RX,
    output wire        HPS_UART_TX,
    input  wire        HPS_UART_CTS,
    output wire        HPS_UART_RTS,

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
// HPS reset signals (used only for LEDR[9] status display)
// =============================================================================
wire hps_fpga_reset_n;
wire hps_cold_reset_n;
wire h2f_user0_clk_unused;

// =============================================================================
// Power-On Reset — independent of HPS
// Goes high after 256 CLOCK_50 cycles (~5us after FPGA programmed)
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
// Avalon-MM Pipeline Bridge signals (from soc_system mm_bridge_master)
//   Outputs from soc_system: writedata, address, write, read, byteenable,
//                            burstcount, debugaccess
//   Inputs to soc_system:    waitrequest, readdata, readdatavalid
// =============================================================================
wire [31:0] mm_writedata;
wire [7:0]  mm_address;
wire        mm_write;
wire        mm_read;
wire [3:0]  mm_byteenable;
wire [0:0]  mm_burstcount;
wire        mm_debugaccess;

reg         mm_waitrequest;
wire [31:0] mm_readdata;
reg         mm_readdatavalid;

// =============================================================================
// Convert byte-address to word-address for hps_bridge_rx
// =============================================================================
wire [2:0] avs_address;
assign avs_address = mm_address[4:2];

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
wire [31:0] avs_readdata_wire;

// =============================================================================
// Avalon-MM read response logic
// avs_readdata in hps_bridge_rx is already registered (1-cycle latency from
// avs_read). readdatavalid pulses one cycle after read, and readdata must be
// valid in that same cycle, so drive mm_readdata combinationally — NOT through
// another register, which would offset it by one extra cycle and make every
// HPS read return the PREVIOUS register's value.
// =============================================================================
assign mm_readdata = avs_readdata_wire;

always @(posedge fpga_clk or negedge rst_n) begin
    if (!rst_n) begin
        mm_waitrequest   <= 1'b0;
        mm_readdatavalid <= 1'b0;
    end else begin
        mm_waitrequest   <= 1'b0;
        mm_readdatavalid <= mm_read;       // pulse 1 cycle after read
    end
end

// =============================================================================
// Alert latch for LED/HEX display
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
// soc_system instantiation (with Avalon-MM Pipeline Bridge)
// =============================================================================
soc_system u_soc_system (
    .clk_clk_clk                            (CLOCK_50),
    .reset_reset_n_reset_n                  (1'b1),
    .hps_0_h2f_reset_n_reset_n              (hps_fpga_reset_n),
    .hps_0_h2f_cold_reset_reset_n           (hps_cold_reset_n),
    .hps_0_h2f_mpu_events_eventi            (1'b0),
    .hps_0_h2f_mpu_events_evento            (),
    .hps_0_h2f_mpu_events_standbywfe        (),
    .hps_0_h2f_mpu_events_standbywfi        (),
    .h2f_user0_clk_clk                      (h2f_user0_clk_unused),

    // Avalon-MM Pipeline Bridge master (exported)
    .mm_bridge_master_waitrequest           (mm_waitrequest),
    .mm_bridge_master_readdata              (mm_readdata),
    .mm_bridge_master_readdatavalid         (mm_readdatavalid),
    .mm_bridge_master_burstcount            (mm_burstcount),
    .mm_bridge_master_writedata             (mm_writedata),
    .mm_bridge_master_address               (mm_address),
    .mm_bridge_master_write                 (mm_write),
    .mm_bridge_master_read                  (mm_read),
    .mm_bridge_master_byteenable            (mm_byteenable),
    .mm_bridge_master_debugaccess           (mm_debugaccess),

    // HPS IO
    .hps_io_hps_io_emac1_inst_TX_CLK        (HPS_ENET_GTX_CLK),
    .hps_io_hps_io_emac1_inst_TXD0          (HPS_ENET_TX_DATA0),
    .hps_io_hps_io_emac1_inst_TXD1          (HPS_ENET_TX_DATA1),
    .hps_io_hps_io_emac1_inst_TXD2          (HPS_ENET_TX_DATA2),
    .hps_io_hps_io_emac1_inst_TXD3          (HPS_ENET_TX_DATA3),
    .hps_io_hps_io_emac1_inst_RXD0          (HPS_ENET_RX_DATA0),
    .hps_io_hps_io_emac1_inst_RXD1          (HPS_ENET_RX_DATA1),
    .hps_io_hps_io_emac1_inst_RXD2          (HPS_ENET_RX_DATA2),
    .hps_io_hps_io_emac1_inst_RXD3          (HPS_ENET_RX_DATA3),
    .hps_io_hps_io_emac1_inst_MDIO          (HPS_ENET_MDIO),
    .hps_io_hps_io_emac1_inst_MDC           (HPS_ENET_MDC),
    .hps_io_hps_io_emac1_inst_RX_CTL        (HPS_ENET_RX_DV),
    .hps_io_hps_io_emac1_inst_TX_CTL        (HPS_ENET_TX_EN),
    .hps_io_hps_io_emac1_inst_RX_CLK        (HPS_ENET_RX_CLK),
    .hps_io_hps_io_sdio_inst_CLK            (HPS_SD_CLK),
    .hps_io_hps_io_sdio_inst_CMD            (HPS_SD_CMD),
    .hps_io_hps_io_sdio_inst_D0             (HPS_SD_DATA0),
    .hps_io_hps_io_sdio_inst_D1             (HPS_SD_DATA1),
    .hps_io_hps_io_sdio_inst_D2             (HPS_SD_DATA2),
    .hps_io_hps_io_sdio_inst_D3             (HPS_SD_DATA3),
    .hps_io_hps_io_uart0_inst_RX            (HPS_UART_RX),
    .hps_io_hps_io_uart0_inst_TX            (HPS_UART_TX),
    .hps_io_hps_io_uart0_inst_CTS           (HPS_UART_CTS),
    .hps_io_hps_io_uart0_inst_RTS           (HPS_UART_RTS),
    .memory_mem_a                           (HPS_DDR3_ADDR),
    .memory_mem_ba                          (HPS_DDR3_BA),
    .memory_mem_ck                          (HPS_DDR3_CK_P),
    .memory_mem_ck_n                        (HPS_DDR3_CK_N),
    .memory_mem_cke                         (HPS_DDR3_CKE),
    .memory_mem_cs_n                        (HPS_DDR3_CS_N),
    .memory_mem_ras_n                       (HPS_DDR3_RAS_N),
    .memory_mem_cas_n                       (HPS_DDR3_CAS_N),
    .memory_mem_we_n                        (HPS_DDR3_WE_N),
    .memory_mem_reset_n                     (HPS_DDR3_RESET_N),
    .memory_mem_dq                          (HPS_DDR3_DQ),
    .memory_mem_dqs                         (HPS_DDR3_DQS_P),
    .memory_mem_dqs_n                       (HPS_DDR3_DQS_N),
    .memory_mem_odt                         (HPS_DDR3_ODT),
    .memory_mem_dm                          (HPS_DDR3_DM),
    .memory_oct_rzqin                       (HPS_DDR3_RZQ)
);

// =============================================================================
// hps_bridge_rx — connects directly to Avalon-MM Pipeline Bridge master
// =============================================================================
hps_bridge_rx u_bridge (
    .clk                  (fpga_clk),
    .rst_n                (rst_n),
    .avs_write            (mm_write),
    .avs_read             (mm_read),
    .avs_address          (avs_address),
    .avs_writedata        (mm_writedata),
    .avs_readdata         (avs_readdata_wire),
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
// LED assignments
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
assign LEDR[9] = hps_fpga_reset_n;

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