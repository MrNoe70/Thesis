// =============================================================================
// modbus_ids_top.v — Hardware-Accelerated Modbus/TCP IDS for DE1-SoC
// Device: 5CSEMA5F31C6 (Cyclone V)
// IMPORTANT: All HPS_DDR3_* and HPS_ENET_* pin locations/IO standards are
//            handled automatically by soc_system.qip. Do NOT assign them in QSF.
// =============================================================================

module modbus_ids_top (
    // -------------------------------------------------------------------------
    // FPGA Clock
    // -------------------------------------------------------------------------
    input  wire        CLOCK_50,

    // -------------------------------------------------------------------------
    // HPS DDR3 Memory — must appear at top level for partition boundary
    // Locations auto-assigned by soc_system.qip
    // -------------------------------------------------------------------------
    output wire [12:0] HPS_DDR3_ADDR,
    output wire [2:0]  HPS_DDR3_BA,
    output wire        HPS_DDR3_CAS_N,
    output wire        HPS_DDR3_CKE,
    output wire        HPS_DDR3_CK_N,
    output wire        HPS_DDR3_CK_P,
    output wire        HPS_DDR3_CS_N,
    output wire        HPS_DDR3_DM,
    inout  wire [7:0]  HPS_DDR3_DQ,
    inout  wire        HPS_DDR3_DQS_N,
    inout  wire        HPS_DDR3_DQS_P,
    output wire        HPS_DDR3_ODT,
    output wire        HPS_DDR3_RAS_N,
    output wire        HPS_DDR3_RESET_N,
    output wire        HPS_DDR3_WE_N,
    input  wire        HPS_DDR3_RZQ,

    // -------------------------------------------------------------------------
    // HPS Ethernet (KSZ9021RN PHY via RGMII)
    // -------------------------------------------------------------------------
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

    // -------------------------------------------------------------------------
    // FPGA I/O — user peripherals
    // -------------------------------------------------------------------------
    output wire [9:0]  LEDR,
    output wire [6:0]  HEX0,
    output wire [6:0]  HEX1,
    output wire [6:0]  HEX2,
    output wire [6:0]  HEX3,
    output wire [6:0]  HEX4,
    output wire [6:0]  HEX5,
    input  wire [0:0]  SW
);

// =============================================================================
// Internal wires
// =============================================================================

// AXI4 Lightweight bridge master bus
wire [11:0] axi_awid;
wire [20:0] axi_awaddr;
wire [3:0]  axi_awlen;
wire [2:0]  axi_awsize;
wire [1:0]  axi_awburst;
wire [1:0]  axi_awlock;
wire [3:0]  axi_awcache;
wire [2:0]  axi_awprot;
wire        axi_awvalid;
wire        axi_awready;
wire [11:0] axi_wid;
wire [31:0] axi_wdata;
wire [3:0]  axi_wstrb;
wire        axi_wlast;
wire        axi_wvalid;
wire        axi_wready;
wire [11:0] axi_bid;
wire [1:0]  axi_bresp;
wire        axi_bvalid;
wire        axi_bready;
wire [11:0] axi_arid;
wire [20:0] axi_araddr;
wire [3:0]  axi_arlen;
wire [2:0]  axi_arsize;
wire [1:0]  axi_arburst;
wire [1:0]  axi_arlock;
wire [3:0]  axi_arcache;
wire [2:0]  axi_arprot;
wire        axi_arvalid;
wire        axi_arready;
wire [11:0] axi_rid;
wire [31:0] axi_rdata;
wire [1:0]  axi_rresp;
wire        axi_rlast;
wire        axi_rvalid;
wire        axi_rready;

// HPS reset
wire        hps_fpga_reset_n;

// Register interface
wire        reg_write, reg_read;
wire [2:0]  reg_address;
wire [31:0] reg_writedata, reg_readdata;

// Datapath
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
// Alert latch (holds until SW[0] pressed)
// =============================================================================
reg        latch_alert_any;
reg        latch_alert_fc;
reg        latch_alert_cmd;
reg [7:0]  latch_alert_fc_code;
reg [15:0] latch_alert_addr_val;

always @(posedge CLOCK_50 or negedge hps_fpga_reset_n) begin
    if (!hps_fpga_reset_n) begin
        latch_alert_any      <= 1'b0;
        latch_alert_fc       <= 1'b0;
        latch_alert_cmd      <= 1'b0;
        latch_alert_fc_code  <= 8'd0;
        latch_alert_addr_val <= 16'd0;
    end else if (SW[0]) begin
        // Clear latch when switch is pressed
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
// soc_system — HPS + LW AXI bridge
// =============================================================================
soc_system u_soc_system (
    // Clock & reset
    .clk_clk                         (CLOCK_50),
    .reset_reset_n                   (1'b1),

    // HPS reset output to FPGA
    .hps_fpga_reset_n_reset_n        (hps_fpga_reset_n),

    // HPS MPU events (tie off unused)
    .h2f_mpu_events_eventi           (1'b0),
    .h2f_mpu_events_evento           (),
    .h2f_mpu_events_standbywfe       (),
    .h2f_mpu_events_standbywfi       (),

    // H2F Lightweight AXI4 master
    .avs_s0_awid                     (axi_awid),
    .avs_s0_awaddr                   (axi_awaddr),
    .avs_s0_awlen                    (axi_awlen),
    .avs_s0_awsize                   (axi_awsize),
    .avs_s0_awburst                  (axi_awburst),
    .avs_s0_awlock                   (axi_awlock),
    .avs_s0_awcache                  (axi_awcache),
    .avs_s0_awprot                   (axi_awprot),
    .avs_s0_awvalid                  (axi_awvalid),
    .avs_s0_awready                  (axi_awready),
    .avs_s0_wid                      (axi_wid),
    .avs_s0_wdata                    (axi_wdata),
    .avs_s0_wstrb                    (axi_wstrb),
    .avs_s0_wlast                    (axi_wlast),
    .avs_s0_wvalid                   (axi_wvalid),
    .avs_s0_wready                   (axi_wready),
    .avs_s0_bid                      (axi_bid),
    .avs_s0_bresp                    (axi_bresp),
    .avs_s0_bvalid                   (axi_bvalid),
    .avs_s0_bready                   (axi_bready),
    .avs_s0_arid                     (axi_arid),
    .avs_s0_araddr                   (axi_araddr),
    .avs_s0_arlen                    (axi_arlen),
    .avs_s0_arsize                   (axi_arsize),
    .avs_s0_arburst                  (axi_arburst),
    .avs_s0_arlock                   (axi_arlock),
    .avs_s0_arcache                  (axi_arcache),
    .avs_s0_arprot                   (axi_arprot),
    .avs_s0_arvalid                  (axi_arvalid),
    .avs_s0_arready                  (axi_arready),
    .avs_s0_rid                      (axi_rid),
    .avs_s0_rdata                    (axi_rdata),
    .avs_s0_rresp                    (axi_rresp),
    .avs_s0_rlast                    (axi_rlast),
    .avs_s0_rvalid                   (axi_rvalid),
    .avs_s0_rready                   (axi_rready),

    // HPS Ethernet
    .hps_io_hps_io_emac0_inst_TX_CLK (HPS_ENET_GTX_CLK),
    .hps_io_hps_io_emac0_inst_TXD0   (HPS_ENET_TX_DATA0),
    .hps_io_hps_io_emac0_inst_TXD1   (HPS_ENET_TX_DATA1),
    .hps_io_hps_io_emac0_inst_TXD2   (HPS_ENET_TX_DATA2),
    .hps_io_hps_io_emac0_inst_TXD3   (HPS_ENET_TX_DATA3),
    .hps_io_hps_io_emac0_inst_RXD0   (HPS_ENET_RX_DATA0),
    .hps_io_hps_io_emac0_inst_RXD1   (HPS_ENET_RX_DATA1),
    .hps_io_hps_io_emac0_inst_RXD2   (HPS_ENET_RX_DATA2),
    .hps_io_hps_io_emac0_inst_RXD3   (HPS_ENET_RX_DATA3),
    .hps_io_hps_io_emac0_inst_RX_CTL (HPS_ENET_RX_DV),
    .hps_io_hps_io_emac0_inst_TX_CTL (HPS_ENET_TX_EN),
    .hps_io_hps_io_emac0_inst_RX_CLK (HPS_ENET_RX_CLK),
    .hps_io_hps_io_emac0_inst_MDIO   (HPS_ENET_MDIO),
    .hps_io_hps_io_emac0_inst_MDC    (HPS_ENET_MDC),

    // HPS DDR3
    .memory_mem_a                    (HPS_DDR3_ADDR),
    .memory_mem_ba                   (HPS_DDR3_BA),
    .memory_mem_ck                   (HPS_DDR3_CK_P),
    .memory_mem_ck_n                 (HPS_DDR3_CK_N),
    .memory_mem_cke                  (HPS_DDR3_CKE),
    .memory_mem_cs_n                 (HPS_DDR3_CS_N),
    .memory_mem_ras_n                (HPS_DDR3_RAS_N),
    .memory_mem_cas_n                (HPS_DDR3_CAS_N),
    .memory_mem_we_n                 (HPS_DDR3_WE_N),
    .memory_mem_reset_n              (HPS_DDR3_RESET_N),
    .memory_mem_dq                   (HPS_DDR3_DQ),
    .memory_mem_dqs                  (HPS_DDR3_DQS_P),
    .memory_mem_dqs_n                (HPS_DDR3_DQS_N),
    .memory_mem_odt                  (HPS_DDR3_ODT),
    .memory_mem_dm                   (HPS_DDR3_DM),
    .memory_oct_rzqin                (HPS_DDR3_RZQ)
);

// AXI IDs (single-transaction, always 0)
assign axi_awid = 12'd0;
assign axi_wid  = 12'd0;
assign axi_arid = 12'd0;

// =============================================================================
// AXI4-to-Register Adapter
// =============================================================================
axi4_to_reg u_axi4_to_reg (
    .clk         (CLOCK_50),
    .rst_n       (hps_fpga_reset_n),
    .awaddr      (axi_awaddr),
    .awvalid     (axi_awvalid),
    .awready     (axi_awready),
    .wdata       (axi_wdata),
    .wvalid      (axi_wvalid),
    .wready      (axi_wready),
    .bid         (axi_bid),
    .bresp       (axi_bresp),
    .bvalid      (axi_bvalid),
    .bready      (axi_bready),
    .araddr      (axi_araddr),
    .arvalid     (axi_arvalid),
    .arready     (axi_arready),
    .rid         (axi_rid),
    .rdata       (axi_rdata),
    .rresp       (axi_rresp),
    .rlast       (axi_rlast),
    .rvalid      (axi_rvalid),
    .rready      (axi_rready),
    .reg_write   (reg_write),
    .reg_read    (reg_read),
    .reg_address (reg_address),
    .reg_wdata   (reg_writedata),
    .reg_rdata   (reg_readdata)
);

// =============================================================================
// HPS Bridge Receiver
// =============================================================================
hps_bridge_rx u_bridge (
    .clk                 (CLOCK_50),
    .rst_n               (hps_fpga_reset_n),
    .avs_write           (reg_write),
    .avs_read            (reg_read),
    .avs_address         (reg_address),
    .avs_writedata       (reg_writedata),
    .avs_readdata        (reg_readdata),
    .rx_valid            (rx_valid),
    .rx_data             (rx_data),
    .rx_sof              (rx_sof),
    .rx_eof              (rx_eof),
    .whitelist_addr_start(whitelist_addr_start),
    .whitelist_addr_end  (whitelist_addr_end),
    .alert_valid         (alert_valid),
    .alert_fc_injection  (alert_fc_injection),
    .alert_cmd_injection (alert_cmd_injection),
    .alert_fc            (alert_fc),
    .alert_addr          (alert_addr),
    .bridge_ready        (bridge_ready),
    .frame_active        (frame_active)
);

// =============================================================================
// Ethernet / Modbus Parser
// =============================================================================
eth_parser u_parser (
    .clk          (CLOCK_50),
    .rst_n        (hps_fpga_reset_n),
    .rx_valid     (rx_valid),
    .rx_data      (rx_data),
    .rx_sof       (rx_sof),
    .rx_eof       (rx_eof),
    .frame_done   (frame_done),
    .is_modbus    (is_modbus),
    .unit_id      (unit_id),
    .function_code(function_code),
    .data_address (data_address),
    .data_value   (data_value),
    .parse_error  (parse_error)
);

// =============================================================================
// Modbus FSM
// =============================================================================
modbus_fsm u_fsm (
    .clk                 (CLOCK_50),
    .rst_n               (hps_fpga_reset_n),
    .frame_valid         (frame_done & is_modbus),
    .function_code       (function_code),
    .data_address        (data_address),
    .data_value          (data_value),
    .whitelist_addr_start(whitelist_addr_start),
    .whitelist_addr_end  (whitelist_addr_end),
    .alert_fc_injection  (alert_fc_injection),
    .alert_cmd_injection (alert_cmd_injection),
    .alert_valid         (alert_valid),
    .alert_fc            (alert_fc),
    .alert_addr          (alert_addr),
    .fsm_state           (fsm_state)
);

// =============================================================================
// LED assignments
// LEDR[0] = any alert latched        LEDR[1] = FC injection alert
// LEDR[2] = CMD injection alert      LEDR[3] = parse error
// LEDR[4] = Modbus frame received    LEDR[5] = alert pulse (live)
// LEDR[6] = frame active             LEDR[7] = bridge ready
// LEDR[8] = GND                      LEDR[9] = HPS reset OK
// =============================================================================
assign LEDR[0] = latch_alert_any;
assign LEDR[1] = latch_alert_fc;
assign LEDR[2] = latch_alert_cmd;
assign LEDR[3] = parse_error;
assign LEDR[4] = frame_done & is_modbus;
assign LEDR[5] = alert_valid;
assign LEDR[6] = frame_active;
assign LEDR[7] = bridge_ready;
assign LEDR[8] = 1'b0;
assign LEDR[9] = hps_fpga_reset_n;

// =============================================================================
// 7-Segment displays
// HEX0 = alert FC  low nibble        HEX1 = alert FC  high nibble
// HEX2 = alert addr low nibble       HEX3 = alert addr high nibble
// HEX4/5 = blank
// =============================================================================
seg7 u_hex0 (.val(latch_alert_fc_code[3:0]),   .seg(HEX0));
seg7 u_hex1 (.val(latch_alert_fc_code[7:4]),   .seg(HEX1));
seg7 u_hex2 (.val(latch_alert_addr_val[3:0]),  .seg(HEX2));
seg7 u_hex3 (.val(latch_alert_addr_val[7:4]),  .seg(HEX3));
assign HEX4 = 7'b1111111;  // blank
assign HEX5 = 7'b1111111;  // blank

endmodule

// =============================================================================
// seg7: 4-bit hex → 7-segment (active-low segments)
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
