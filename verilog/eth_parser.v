// =============================================================================
// eth_parser.v  (v4 - Quartus/DE1-SoC ready)
// Ethernet/IPv4/TCP/Modbus Packet Parser
//
// Receives raw byte stream from hps_bridge_rx and extracts Modbus/TCP fields.
// parse_error is now LATCHED (not a 1-cycle pulse) so the HPS C program can
// poll it reliably. It clears on the next rx_sof.
//
// Frame byte offsets (fixed-length headers assumed, IHL=5):
//   [0-5]   DST MAC        [6-11]  SRC MAC
//   [12-13] EtherType      [14]    IPv4 Ver+IHL
//   [23]    IPv4 Protocol  [36-37] TCP Dst Port
//   [54-55] Modbus Txn ID  [56-57] Modbus Protocol ID (must be 0x0000)
//   [58-59] Modbus Length  [60]    Unit ID
//   [61]    Function Code  [62-63] Data Address
//   [64-65] Data Value / Quantity
// =============================================================================

module eth_parser (
    input  wire        clk,
    input  wire        rst_n,

    // Byte stream from hps_bridge_rx
    input  wire        rx_valid,
    input  wire [7:0]  rx_data,
    input  wire        rx_sof,     // pulse: reset parser, no data this cycle
    input  wire        rx_eof,     // pulse: last byte of frame on rx_data

    // Parsed outputs (stable after frame_done pulses)
    output reg         frame_done,    // 1-cycle pulse when parsing complete
    output reg         is_modbus,     // 1 = valid Modbus/TCP frame
    output reg  [7:0]  unit_id,
    output reg  [7:0]  function_code,
    output reg  [15:0] data_address,
    output reg  [15:0] data_value,
    output reg         parse_error    // latched until next SOF
);

// ---------------------------------------------------------------------------
// Byte counter and MSB staging registers
// ---------------------------------------------------------------------------
reg [10:0] byte_cnt;
reg [7:0]  eth_msb;       // EtherType MSB
reg [7:0]  port_msb;      // TCP dst port MSB
reg [7:0]  mproto_msb;    // Modbus protocol ID MSB
reg [7:0]  addr_msb;      // Data address MSB
reg [7:0]  val_msb;       // Data value MSB

// ---------------------------------------------------------------------------
// Protocol detection flags (set as bytes arrive)
// ---------------------------------------------------------------------------
reg        flag_ipv4;
reg        flag_tcp;
reg        flag_port502;
reg        flag_modbus_proto;

// ---------------------------------------------------------------------------
// Staging registers for outputs
// ---------------------------------------------------------------------------
reg [7:0]  r_unit_id;
reg [7:0]  r_fc;
reg [15:0] r_addr;
reg [15:0] r_val;

// ---------------------------------------------------------------------------
// Delayed EOF: allows byte_cnt=65 non-blocking assignment to settle
// before we latch outputs on rx_eof_d
// ---------------------------------------------------------------------------
reg        rx_eof_d;
reg        valid_frame_d;  // flags snapshot at rx_eof, read at rx_eof_d

// ---------------------------------------------------------------------------
// Parser
// ---------------------------------------------------------------------------
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        byte_cnt          <= 11'd0;
        eth_msb           <= 8'd0;
        port_msb          <= 8'd0;
        mproto_msb        <= 8'd0;
        addr_msb          <= 8'd0;
        val_msb           <= 8'd0;
        flag_ipv4         <= 1'b0;
        flag_tcp          <= 1'b0;
        flag_port502      <= 1'b0;
        flag_modbus_proto <= 1'b0;
        r_unit_id         <= 8'd0;
        r_fc              <= 8'd0;
        r_addr            <= 16'd0;
        r_val             <= 16'd0;
        rx_eof_d          <= 1'b0;
        valid_frame_d     <= 1'b0;
        frame_done        <= 1'b0;
        is_modbus         <= 1'b0;
        unit_id           <= 8'd0;
        function_code     <= 8'd0;
        data_address      <= 16'd0;
        data_value        <= 16'd0;
        parse_error       <= 1'b0;
    end else begin
        // Default: deassert 1-cycle pulse
        frame_done <= 1'b0;

        // Delay EOF by 1 cycle for output latch
        rx_eof_d      <= rx_eof;
        valid_frame_d <= flag_ipv4 && flag_tcp && flag_port502 && flag_modbus_proto;

        // ------------------------------------------------------------------
        // SOF: reset all parser state. parse_error cleared here too.
        // ------------------------------------------------------------------
        if (rx_sof) begin
            byte_cnt          <= 11'd0;
            flag_ipv4         <= 1'b0;
            flag_tcp          <= 1'b0;
            flag_port502      <= 1'b0;
            flag_modbus_proto <= 1'b0;
            eth_msb           <= 8'd0;
            port_msb          <= 8'd0;
            mproto_msb        <= 8'd0;
            addr_msb          <= 8'd0;
            val_msb           <= 8'd0;
            r_unit_id         <= 8'd0;
            r_fc              <= 8'd0;
            r_addr            <= 16'd0;
            r_val             <= 16'd0;
            rx_eof_d          <= 1'b0;
            parse_error       <= 1'b0;  // clear latch for new frame
        end

        // ------------------------------------------------------------------
        // Byte capture (only when valid data, not during SOF cycle)
        // ------------------------------------------------------------------
        if (rx_valid && !rx_sof) begin
            case (byte_cnt)
                // Ethernet EtherType [12:13]
                8'd12: eth_msb       <= rx_data;
                8'd13: flag_ipv4     <= (eth_msb == 8'h08) && (rx_data == 8'h00);

                // IPv4 Protocol [23]
                8'd23: flag_tcp      <= (rx_data == 8'h06);

                // TCP Destination Port [36:37]
                8'd36: port_msb      <= rx_data;
                8'd37: flag_port502  <= (port_msb == 8'h01) && (rx_data == 8'hF6);

                // Modbus Protocol ID [56:57] (must be 0x0000)
                8'd56: mproto_msb    <= rx_data;
                8'd57: flag_modbus_proto <= (mproto_msb == 8'h00) && (rx_data == 8'h00);

                // Modbus fields
                8'd60: r_unit_id     <= rx_data;
                8'd61: r_fc          <= rx_data;
                8'd62: addr_msb      <= rx_data;
                8'd63: r_addr        <= {addr_msb, rx_data};
                8'd64: val_msb       <= rx_data;
                8'd65: r_val         <= {val_msb, rx_data};

                default: ;
            endcase
            byte_cnt <= byte_cnt + 11'd1;
        end

        // ------------------------------------------------------------------
        // Output latch: one cycle after EOF so byte_cnt=65 has settled
        // ------------------------------------------------------------------
        if (rx_eof_d) begin
            frame_done    <= 1'b1;
            unit_id       <= r_unit_id;
            function_code <= r_fc;
            data_address  <= r_addr;
            data_value    <= r_val;
            if (valid_frame_d) begin
                is_modbus   <= 1'b1;
                parse_error <= 1'b0;
            end else begin
                is_modbus   <= 1'b0;
                parse_error <= 1'b1;   // LATCHED — stays high until next SOF
            end
        end
    end
end

endmodule