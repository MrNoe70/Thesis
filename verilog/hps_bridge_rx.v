// ============================================================================
// MODULE: hps_bridge_rx  (AXI4 Slave — matches platform_designer.v exactly)
// ============================================================================
// The Lightweight HPS-to-FPGA bridge exposes a full AXI4 master interface.
// This module is an AXI4 slave that accepts write transactions from the HPS
// C program and converts each 64-bit write into a byte stream for eth_parser.
//
// The HPS C program writes one 64-bit word per byte:
//   Bits [63:32] = control flags
//     Bit [63] = frame_start  (1 = first byte of frame)
//     Bit [62] = frame_end    (1 = last byte of frame)
//   Bits [7:0]  = data byte
//
// AXI4 signals connected (from platform_designer):
//   AW channel: awid, awaddr, awlen, awsize, awburst, awlock, awcache,
//               awprot, awvalid → awready
//   W  channel: wid, wdata[63:0], wstrb, wlast, wvalid → wready
//   B  channel: bid, bresp, bvalid → bready
//   AR channel: arid, araddr, ... arvalid → arready
//   R  channel: rid, rdata, rresp, rlast, rvalid → rready
//
// Author: Noe S Setenta Jr
// Date: March 2026
// ============================================================================

`timescale 1ns / 1ps

module hps_bridge_rx (
    input  wire        clk,
    input  wire        rst_n,

    // =========================================================================
    // AXI4 Slave Interface — Write Address Channel
    // =========================================================================
    input  wire [11:0] s_awid,
    input  wire [29:0] s_awaddr,
    input  wire [3:0]  s_awlen,
    input  wire [2:0]  s_awsize,
    input  wire [1:0]  s_awburst,
    input  wire [1:0]  s_awlock,
    input  wire [3:0]  s_awcache,
    input  wire [2:0]  s_awprot,
    input  wire        s_awvalid,
    output reg         s_awready,

    // =========================================================================
    // AXI4 Slave Interface — Write Data Channel
    // =========================================================================
    input  wire [11:0] s_wid,
    input  wire [63:0] s_wdata,
    input  wire [7:0]  s_wstrb,
    input  wire        s_wlast,
    input  wire        s_wvalid,
    output reg         s_wready,

    // =========================================================================
    // AXI4 Slave Interface — Write Response Channel
    // =========================================================================
    output reg  [11:0] s_bid,
    output reg  [1:0]  s_bresp,
    output reg         s_bvalid,
    input  wire        s_bready,

    // =========================================================================
    // AXI4 Slave Interface — Read Address Channel (tie off — write only)
    // =========================================================================
    input  wire [11:0] s_arid,
    input  wire [29:0] s_araddr,
    input  wire [3:0]  s_arlen,
    input  wire [2:0]  s_arsize,
    input  wire [1:0]  s_arburst,
    input  wire [1:0]  s_arlock,
    input  wire [3:0]  s_arcache,
    input  wire [2:0]  s_arprot,
    input  wire        s_arvalid,
    output reg         s_arready,

    // =========================================================================
    // AXI4 Slave Interface — Read Data Channel (tie off)
    // =========================================================================
    output reg  [11:0] s_rid,
    output reg  [63:0] s_rdata,
    output reg  [1:0]  s_rresp,
    output reg         s_rlast,
    output reg         s_rvalid,
    input  wire        s_rready,

    // =========================================================================
    // Byte Stream Output → eth_parser
    // =========================================================================
    output reg  [7:0]  rx_byte,
    output reg         rx_valid,
    output reg         frame_start,
    output reg         frame_end
);

    // =========================================================================
    // AXI4 Write State Machine
    // States: IDLE → ACCEPT_ADDR → ACCEPT_DATA → SEND_RESP
    // =========================================================================
    localparam AXI_IDLE      = 2'd0;
    localparam AXI_ADDR      = 2'd1;
    localparam AXI_DATA      = 2'd2;
    localparam AXI_RESP      = 2'd3;

    reg [1:0]  axi_state;
    reg [11:0] saved_awid;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            axi_state   <= AXI_IDLE;
            s_awready   <= 1'b0;
            s_wready    <= 1'b0;
            s_bvalid    <= 1'b0;
            s_bid       <= 12'd0;
            s_bresp     <= 2'b00;
            saved_awid  <= 12'd0;
            rx_byte     <= 8'h00;
            rx_valid    <= 1'b0;
            frame_start <= 1'b0;
            frame_end   <= 1'b0;
            // Read channel — always not ready (write-only slave)
            s_arready   <= 1'b0;
            s_rvalid    <= 1'b0;
            s_rid       <= 12'd0;
            s_rdata     <= 64'd0;
            s_rresp     <= 2'b00;
            s_rlast     <= 1'b0;
        end else begin
            // Default — clear single-cycle pulses
            rx_valid    <= 1'b0;
            frame_start <= 1'b0;
            frame_end   <= 1'b0;

            case (axi_state)

                // ── IDLE: wait for write address ──────────────────────────
                AXI_IDLE: begin
                    s_awready <= 1'b1;   // Ready to accept address
                    s_wready  <= 1'b0;
                    s_bvalid  <= 1'b0;

                    if (s_awvalid && s_awready) begin
                        saved_awid <= s_awid;
                        s_awready  <= 1'b0;
                        axi_state  <= AXI_DATA;
                    end
                end

                // ── DATA: accept write data ────────────────────────────────
                AXI_DATA: begin
                    s_wready <= 1'b1;    // Ready to accept data

                    if (s_wvalid && s_wready) begin
                        // Extract byte and control flags from 64-bit word
                        // Bits [7:0]  = data byte
                        // Bit  [62]   = frame_end flag
                        // Bit  [63]   = frame_start flag
                        rx_byte     <= s_wdata[7:0];
                        rx_valid    <= 1'b1;
                        frame_start <= s_wdata[63];
                        frame_end   <= s_wdata[62];

                        s_wready  <= 1'b0;
                        axi_state <= AXI_RESP;
                    end
                end

                // ── RESP: send write response ──────────────────────────────
                AXI_RESP: begin
                    s_bvalid <= 1'b1;
                    s_bid    <= saved_awid;
                    s_bresp  <= 2'b00;   // OKAY

                    if (s_bvalid && s_bready) begin
                        s_bvalid  <= 1'b0;
                        axi_state <= AXI_IDLE;
                    end
                end

                default: axi_state <= AXI_IDLE;

            endcase

            // Read channel — immediately reject all read requests
            if (s_arvalid) begin
                s_arready <= 1'b1;
                s_rvalid  <= 1'b1;
                s_rid     <= s_arid;
                s_rdata   <= 64'd0;
                s_rresp   <= 2'b10;  // SLVERR — reads not supported
                s_rlast   <= 1'b1;
            end else begin
                s_arready <= 1'b0;
                if (s_rvalid && s_rready) begin
                    s_rvalid <= 1'b0;
                    s_rlast  <= 1'b0;
                end
            end
        end
    end

endmodule