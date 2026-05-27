// =============================================================================
// hps_bridge_rx.v  
// HPS-to-FPGA Lightweight Bridge Receiver
//
// The DE1-SoC RJ45 Ethernet is connected exclusively to HPS via KSZ9021RN PHY.
// The C program (hps_eth_bridge.c) receives raw Ethernet frames in HPS Linux,
// then forwards each byte to the FPGA fabric via the H2F Lightweight AXI bridge
// mapped at physical address 0xFF200000.
//
// HPS C write protocol (per packet):
//   1. Write WLIST  once at startup: word addr 3 = {addr_end[15:0], addr_start[15:0]}
//   2. Write CTRL   = 0x1 (frame_start, no data)  -- signals SOF to eth_parser
//   3. For each byte N in frame:
//        Write DATA  = byte_value (word addr 1)
//        Write CTRL  = 0x4 (data_valid, normal byte)
//   4. For last byte:
//        Write DATA  = last_byte
//        Write CTRL  = 0x6 (data_valid | frame_end)
//   5. Poll STATUS (word addr 2) bit[0] until bridge_ready = 1 before next frame
//   6. Read ALERT_STATUS (word addr 4) for alert info after each frame
//
// Register map (word-addressed, each offset = 4 bytes):
//   Word 0  [W]  CTRL         bit0=frame_start, bit1=frame_end, bit2=data_valid
//   Word 1  [W]  DATA         bits[7:0] = current frame byte
//   Word 2  [R]  STATUS       bit0=bridge_ready, bit1=frame_active
//   Word 3  [W]  WLIST        [31:16]=addr_end, [15:0]=addr_start
//   Word 4  [R]  ALERT_STATUS bit0=alert_pending, bit1=fc_injection,
//                             bit2=cmd_injection, bits[15:8]=alert_fc,
//                             bits[31:16]=alert_addr
//   Word 5  [W]  ALERT_CLR    write any value to clear alert_pending
// =============================================================================

module hps_bridge_rx (
    input  wire        clk,
    input  wire        rst_n,

    // HPS Lightweight AXI bridge (Avalon-MM slave, word-addressed)
    input  wire        avs_write,
    input  wire [2:0]  avs_address,      // word index [2:0] covers 6 registers
    input  wire [31:0] avs_writedata,
    output reg  [31:0] avs_readdata,
    input  wire        avs_read,

    // Byte stream output to eth_parser
    output reg         rx_valid,
    output reg  [7:0]  rx_data,
    output reg         rx_sof,
    output reg         rx_eof,

    // Whitelist config output to modbus_fsm
    output reg  [15:0] whitelist_addr_start,
    output reg  [15:0] whitelist_addr_end,

    // Alert inputs from modbus_fsm (to expose to HPS via ALERT_STATUS)
    input  wire        alert_valid,
    input  wire        alert_fc_injection,
    input  wire        alert_cmd_injection,
    input  wire [7:0]  alert_fc,
    input  wire [15:0] alert_addr,

    // Status
    output reg         bridge_ready,
    output reg         frame_active
);

// ---------------------------------------------------------------------------
// Register address constants
// ---------------------------------------------------------------------------
localparam ADDR_CTRL         = 3'd0;
localparam ADDR_DATA         = 3'd1;
localparam ADDR_STATUS       = 3'd2;
localparam ADDR_WLIST        = 3'd3;
localparam ADDR_ALERT_STATUS = 3'd4;
localparam ADDR_ALERT_CLR    = 3'd5;
localparam ADDR_DET_CYCLES   = 3'd6;

// ---------------------------------------------------------------------------
// Internal staging registers
// ---------------------------------------------------------------------------
reg [7:0]  r_data;
reg        r_start, r_end, r_valid;

// Delayed EOF for bridge_ready re-arm
reg        rx_eof_d;

// Alert latch (readable by HPS)
reg        alert_pending;
reg        alert_latch_fc_inj;
reg        alert_latch_cmd_inj;
reg [7:0]  alert_latch_fc;
reg [15:0] alert_latch_addr;

// Detection latency counter (FPGA cycles from rx_eof to alert_valid)
reg [15:0] det_cnt;
reg [15:0] det_latch;
reg        det_counting;

// ---------------------------------------------------------------------------
// Main logic
// ---------------------------------------------------------------------------
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        r_data               <= 8'd0;
        r_start              <= 1'b0;
        r_end                <= 1'b0;
        r_valid              <= 1'b0;
        whitelist_addr_start <= 16'h0000;
        whitelist_addr_end   <= 16'h00FF;
        rx_valid             <= 1'b0;
        rx_data              <= 8'd0;
        rx_sof               <= 1'b0;
        rx_eof               <= 1'b0;
        rx_eof_d             <= 1'b0;
        bridge_ready         <= 1'b1;
        frame_active         <= 1'b0;
        avs_readdata         <= 32'd0;
        alert_pending        <= 1'b0;
        alert_latch_fc_inj   <= 1'b0;
        alert_latch_cmd_inj  <= 1'b0;
        alert_latch_fc       <= 8'd0;
        alert_latch_addr     <= 16'd0;
    end else begin
        // Default: deassert one-cycle strobes
        rx_valid <= 1'b0;
        rx_sof   <= 1'b0;
        rx_eof   <= 1'b0;
        rx_eof_d <= rx_eof;

        // ------------------------------------------------------------------
        // Latch alert from modbus_fsm (holds until HPS clears it)
        // ------------------------------------------------------------------
        if (alert_valid) begin
            alert_pending       <= 1'b1;
            alert_latch_fc_inj  <= alert_fc_injection;
            alert_latch_cmd_inj <= alert_cmd_injection;
            alert_latch_fc      <= alert_fc;
            alert_latch_addr    <= alert_addr;
        end

        // ------------------------------------------------------------------
        // HPS register writes
        // ------------------------------------------------------------------
        if (avs_write) begin
            case (avs_address)
                ADDR_DATA: r_data <= avs_writedata[7:0];

                ADDR_CTRL: begin
                    r_start <= avs_writedata[0];
                    r_end   <= avs_writedata[1];
                    r_valid <= avs_writedata[2];
                end

                ADDR_WLIST: begin
                    whitelist_addr_start <= avs_writedata[15:0];
                    whitelist_addr_end   <= avs_writedata[31:16];
                end

                ADDR_ALERT_CLR: begin
                    alert_pending       <= 1'b0;
                    alert_latch_fc_inj  <= 1'b0;
                    alert_latch_cmd_inj <= 1'b0;
                end

                default: ;
            endcase
        end

        // ------------------------------------------------------------------
        // HPS register reads
        // ------------------------------------------------------------------
        if (avs_read) begin
            case (avs_address)
                ADDR_STATUS:
                    avs_readdata <= {30'd0, frame_active, bridge_ready};

                ADDR_ALERT_STATUS:
                    avs_readdata <= {alert_latch_addr,
                                     alert_latch_fc,
                                     5'd0,
                                     alert_latch_cmd_inj,
                                     alert_latch_fc_inj,
                                     alert_pending};
                ADDR_DET_CYCLES:
                    avs_readdata <= {16'd0, det_latch};
                default:
                    avs_readdata <= 32'hDEADBEEF;
            endcase
        end

        // ------------------------------------------------------------------
        // Emit SOF pulse: CTRL frame_start=1, data_valid=0
        // ------------------------------------------------------------------
        if (r_start && !r_valid) begin
            rx_sof       <= 1'b1;
            rx_valid     <= 1'b0;
            r_start      <= 1'b0;
            frame_active <= 1'b1;
            bridge_ready <= 1'b0;
        end

        // ------------------------------------------------------------------
        // Emit data byte: CTRL data_valid=1
        // ------------------------------------------------------------------
        if (r_valid) begin
            rx_data      <= r_data;
            rx_valid     <= 1'b1;
            rx_sof       <= r_start;  // safe: r_start=0 here unless combined
            rx_eof       <= r_end;
            r_valid      <= 1'b0;
            r_start      <= 1'b0;
            r_end        <= 1'b0;
        end

        // ------------------------------------------------------------------
        // Bridge ready re-arm: one cycle after EOF passes downstream
        // ------------------------------------------------------------------
        if (rx_eof_d) begin
            frame_active <= 1'b0;
            bridge_ready <= 1'b1;
        end
    end
end

// ---------------------------------------------------------------------------
// Detection latency counter — FPGA cycles from rx_eof to alert_valid.
// Counter initialises to 1 on rx_eof so det_latch equals the exact
// cycle distance (e.g. 3 cycles for FC injection, 4 for CMD injection).
// Only latches on a real alert; stale value persists between alerts.
// ---------------------------------------------------------------------------
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        det_cnt      <= 16'd0;
        det_latch    <= 16'd0;
        det_counting <= 1'b0;
    end else begin
        if (rx_eof) begin
            det_cnt      <= 16'd1;   // start at 1 so count equals cycle distance
            det_counting <= 1'b1;
        end else if (det_counting) begin
            det_cnt <= det_cnt + 16'd1;
        end

        if (alert_valid && det_counting) begin
            det_latch    <= det_cnt; // capture current count when alert fires
            det_counting <= 1'b0;
        end
    end
end

endmodule