`timescale 1ns/1ps
// =============================================================================
// tb_eth_parser.v — Ethernet Parser Testbench
//   Flow-diagram style output: Input -> Expected -> Actual for every check.
//   VCD waveform dump for GTKWave / ModelSim / Questa.
//
//   Test Cases:
//     T1  : Good Modbus/TCP frame  (fc=0x06, addr=0x0064, val=0x0003)
//     T2  : Bad EtherType (0x0900 instead of 0x0800)
//     T3  : SOF clears parse_error latch
//     T4  : Bad IP protocol byte (UDP=0x11 instead of TCP=0x06)
//     T5  : Bad TCP destination port (80 instead of 502)
//     T6  : Bad MBAP Protocol ID (0x0001 instead of 0x0000)
//     T7a : Back-to-back good frame 1 (fc=0x03)
//     T7b : Back-to-back good frame 2 (fc=0x10) — verify no state leak
// =============================================================================
module tb_eth_parser;

// ---------------------------------------------------------------------------
// DUT ports
// ---------------------------------------------------------------------------
reg  clk, rst_n, rx_valid, rx_sof, rx_eof;
reg  [7:0] rx_data;
wire frame_done, is_modbus, parse_error;
wire [7:0]  unit_id, function_code;
wire [15:0] data_address, data_value;

eth_parser dut(
    .clk(clk), .rst_n(rst_n), .rx_valid(rx_valid), .rx_data(rx_data),
    .rx_sof(rx_sof), .rx_eof(rx_eof), .frame_done(frame_done),
    .is_modbus(is_modbus), .unit_id(unit_id), .function_code(function_code),
    .data_address(data_address), .data_value(data_value),
    .parse_error(parse_error)
);

// ---------------------------------------------------------------------------
// Clock and counters
// ---------------------------------------------------------------------------
integer pass = 0, fail = 0;
always #5 clk = ~clk;

// ---------------------------------------------------------------------------
// Flow-diagram check task
//   Prints:  [PASS/FAIL] <name>
//            Input:    <label>
//            Expected: <value>
//            Actual:   <value>
// ---------------------------------------------------------------------------
task check_named;
    input [63:0]  got;
    input [63:0]  exp;
    input [255:0] signal_name;
    input [255:0] input_desc;
    begin
        if (got === exp) begin
            $display("[PASS] %0s", signal_name);
            $display("       Input:    %0s", input_desc);
            $display("       Expected: 0x%0h", exp);
            $display("       Actual:   0x%0h", got);
            pass = pass + 1;
        end else begin
            $display("[FAIL] %0s", signal_name);
            $display("       Input:    %0s", input_desc);
            $display("       Expected: 0x%0h", exp);
            $display("       Actual:   0x%0h", got);
            fail = fail + 1;
        end
    end
endtask

// ---------------------------------------------------------------------------
// Frame sender
//   kind: 0=valid Modbus/TCP  1=bad EtherType  2=bad IP proto (UDP)
//         3=bad TCP port (80)  4=bad MBAP proto ID
// ---------------------------------------------------------------------------
task send_frame_kind;
    input [2:0]  kind;
    input [7:0]  fc;
    input [15:0] addr, val;
    integer j;
    reg [7:0] b;
    begin
        @(negedge clk); rx_sof = 1; rx_valid = 0; rx_eof = 0;
        @(negedge clk); rx_sof = 0;
        for (j = 0; j < 66; j = j + 1) begin
            case (j)
                // EtherType bytes [12:13] — IPv4=0x0800 or corrupted
                12: b = (kind == 1) ? 8'h09 : 8'h08;
                13: b = 8'h00;
                // IPv4 protocol byte [23] — TCP=0x06, UDP=0x11
                23: b = (kind == 2) ? 8'h11 : 8'h06;
                // TCP destination port bytes [36:37] — 502=0x01F6, 80=0x0050
                36: b = (kind == 3) ? 8'h00 : 8'h01;
                37: b = (kind == 3) ? 8'h50 : 8'hF6;
                // MBAP Protocol ID bytes [56:57] — Modbus=0x0000, bad=0x0001
                56: b = 8'h00;
                57: b = (kind == 4) ? 8'h01 : 8'h00;
                // Modbus application layer
                60: b = 8'h01;        // Unit ID
                61: b = fc;           // Function Code
                62: b = addr[15:8];   // Start Address hi
                63: b = addr[7:0];    // Start Address lo
                64: b = val[15:8];    // Quantity / Value hi
                65: b = val[7:0];     // Quantity / Value lo
                default: b = 8'h00;
            endcase
            @(negedge clk);
            rx_valid = 1; rx_data = b; rx_eof = (j == 65);
            @(negedge clk);
            rx_valid = 0; rx_eof  = 0;
        end
    end
endtask

// ===========================================================================
// Main stimulus
// ===========================================================================
initial begin
    $dumpfile("tb_eth_parser.vcd");
    $dumpvars(0, tb_eth_parser);

    clk = 0; rst_n = 0; rx_valid = 0; rx_sof = 0; rx_eof = 0; rx_data = 0;
    repeat(4) @(negedge clk); rst_n = 1; repeat(2) @(negedge clk);

    // -----------------------------------------------------------------------
    // T1: Valid Modbus/TCP frame
    //     Expect: is_modbus=1, unit_id=0x01, fc=0x06, addr=0x0064,
    //             val=0x0003, parse_error=0
    // -----------------------------------------------------------------------
    $display("");
    $display("=== T1: Valid Modbus/TCP frame ===");
    $display("    [INPUT]  kind=good_modbus  fc=0x06  addr=0x0064  val=0x0003");
    $display("             EtherType=0x0800  IP_proto=0x06  TCP_dport=502  MBAP_proto=0x0000");
    send_frame_kind(3'd0, 8'h06, 16'h0064, 16'h0003);
    repeat(10) @(negedge clk);
    check_named(is_modbus,     1,        "T1 is_modbus",     "kind=good fc=0x06 addr=0x0064 val=0x0003");
    check_named(unit_id,       8'h01,    "T1 unit_id",       "kind=good fc=0x06 addr=0x0064 val=0x0003");
    check_named(function_code, 8'h06,    "T1 function_code", "kind=good fc=0x06 addr=0x0064 val=0x0003");
    check_named(data_address,  16'h0064, "T1 data_address",  "kind=good fc=0x06 addr=0x0064 val=0x0003");
    check_named(data_value,    16'h0003, "T1 data_value",    "kind=good fc=0x06 addr=0x0064 val=0x0003");
    check_named(parse_error,   0,        "T1 no parse_error","kind=good fc=0x06 addr=0x0064 val=0x0003");

    // -----------------------------------------------------------------------
    // T2: Bad EtherType (0x0900 — not IPv4)
    //     Expect: is_modbus=0, parse_error=1
    // -----------------------------------------------------------------------
    repeat(4) @(negedge clk);
    $display("");
    $display("=== T2: Bad EtherType (0x0900 instead of 0x0800) ===");
    $display("    [INPUT]  kind=bad_ethertype  fc=0x06  addr=0x0064  val=0x0003");
    $display("             EtherType=0x0900  (corrupted — parser should reject)");
    send_frame_kind(3'd1, 8'h06, 16'h0064, 16'h0003);
    repeat(10) @(negedge clk);
    check_named(is_modbus,   0, "T2 not_modbus (bad EtherType)", "EtherType=0x0900 fc=0x06 addr=0x0064");
    check_named(parse_error, 1, "T2 parse_error asserted",       "EtherType=0x0900 fc=0x06 addr=0x0064");

    // -----------------------------------------------------------------------
    // T3: SOF pulse clears parse_error latch
    //     Expect: parse_error=0 immediately after rx_sof
    // -----------------------------------------------------------------------
    $display("");
    $display("=== T3: SOF clears parse_error latch ===");
    $display("    [INPUT]  rx_sof pulsed (parse_error latch was set from T2)");
    @(negedge clk); rx_sof = 1; @(negedge clk); rx_sof = 0;
    @(negedge clk);
    check_named(parse_error, 0, "T3 parse_error cleared by SOF", "rx_sof pulsed after T2 error");

    // -----------------------------------------------------------------------
    // T4: Bad IP protocol (UDP = 0x11 instead of TCP = 0x06)
    //     Expect: is_modbus=0, parse_error=1
    // -----------------------------------------------------------------------
    $display("");
    $display("=== T4: Bad IP protocol byte (UDP=0x11, should be TCP=0x06) ===");
    $display("    [INPUT]  kind=bad_ip_proto  fc=0x03  addr=0x0010  val=0x0001");
    $display("             IPv4_proto=0x11  (UDP — not TCP, parser must reject)");
    send_frame_kind(3'd2, 8'h03, 16'h0010, 16'h0001);
    repeat(10) @(negedge clk);
    check_named(is_modbus,   0, "T4 not_modbus (UDP proto)",  "IPv4_proto=0x11 fc=0x03 addr=0x0010");
    check_named(parse_error, 1, "T4 parse_error (UDP proto)", "IPv4_proto=0x11 fc=0x03 addr=0x0010");

    // Clear latch before next test
    @(negedge clk); rx_sof = 1; @(negedge clk); rx_sof = 0; @(negedge clk);

    // -----------------------------------------------------------------------
    // T5: Bad TCP destination port (80 instead of 502)
    //     Expect: is_modbus=0, parse_error=1
    // -----------------------------------------------------------------------
    $display("");
    $display("=== T5: Wrong TCP destination port (80 instead of 502) ===");
    $display("    [INPUT]  kind=bad_tcp_port  fc=0x03  addr=0x0010  val=0x0001");
    $display("             TCP_dport=80  (HTTP — Modbus uses port 502 only)");
    send_frame_kind(3'd3, 8'h03, 16'h0010, 16'h0001);
    repeat(10) @(negedge clk);
    check_named(is_modbus,   0, "T5 not_modbus (port 80)",  "TCP_dport=80 fc=0x03 addr=0x0010");
    check_named(parse_error, 1, "T5 parse_error (port 80)", "TCP_dport=80 fc=0x03 addr=0x0010");

    @(negedge clk); rx_sof = 1; @(negedge clk); rx_sof = 0; @(negedge clk);

    // -----------------------------------------------------------------------
    // T6: Bad MBAP Protocol ID (0x0001 instead of 0x0000)
    //     Expect: is_modbus=0, parse_error=1
    // -----------------------------------------------------------------------
    $display("");
    $display("=== T6: Bad MBAP Protocol ID (0x0001 instead of 0x0000) ===");
    $display("    [INPUT]  kind=bad_mbap_proto  fc=0x03  addr=0x0010  val=0x0001");
    $display("             MBAP_proto=0x0001  (Modbus requires exactly 0x0000)");
    send_frame_kind(3'd4, 8'h03, 16'h0010, 16'h0001);
    repeat(10) @(negedge clk);
    check_named(is_modbus,   0, "T6 not_modbus (bad MBAP ID)",  "MBAP_proto=0x0001 fc=0x03 addr=0x0010");
    check_named(parse_error, 1, "T6 parse_error (bad MBAP ID)", "MBAP_proto=0x0001 fc=0x03 addr=0x0010");

    @(negedge clk); rx_sof = 1; @(negedge clk); rx_sof = 0; @(negedge clk);

    // -----------------------------------------------------------------------
    // T7a: Back-to-back valid frame 1
    //      Expect: is_modbus=1, fc=0x03, addr=0x00AA, val=0x0007
    // -----------------------------------------------------------------------
    $display("");
    $display("=== T7a: Back-to-back valid frame 1 ===");
    $display("    [INPUT]  kind=good  fc=0x03  addr=0x00AA  val=0x0007");
    $display("             (First of two sequential frames — check no state leak)");
    send_frame_kind(3'd0, 8'h03, 16'h00AA, 16'h0007);
    repeat(10) @(negedge clk);
    check_named(is_modbus,     1,        "T7a is_modbus",    "kind=good fc=0x03 addr=0x00AA val=0x0007");
    check_named(function_code, 8'h03,    "T7a function_code","kind=good fc=0x03 addr=0x00AA val=0x0007");
    check_named(data_address,  16'h00AA, "T7a data_address", "kind=good fc=0x03 addr=0x00AA val=0x0007");
    check_named(data_value,    16'h0007, "T7a data_value",   "kind=good fc=0x03 addr=0x00AA val=0x0007");

    // -----------------------------------------------------------------------
    // T7b: Back-to-back valid frame 2
    //      Expect: is_modbus=1, fc=0x10, addr=0x0050, val=0x0005
    //      (Fields must not be contaminated by frame 1)
    // -----------------------------------------------------------------------
    $display("");
    $display("=== T7b: Back-to-back valid frame 2 ===");
    $display("    [INPUT]  kind=good  fc=0x10  addr=0x0050  val=0x0005");
    $display("             (Second sequential frame — fc/addr/val must update to new values)");
    send_frame_kind(3'd0, 8'h10, 16'h0050, 16'h0005);
    repeat(10) @(negedge clk);
    check_named(is_modbus,     1,        "T7b is_modbus",    "kind=good fc=0x10 addr=0x0050 val=0x0005");
    check_named(function_code, 8'h10,    "T7b function_code","kind=good fc=0x10 addr=0x0050 val=0x0005");
    check_named(data_address,  16'h0050, "T7b data_address", "kind=good fc=0x10 addr=0x0050 val=0x0005");
    check_named(data_value,    16'h0005, "T7b data_value",   "kind=good fc=0x10 addr=0x0050 val=0x0005");

    // -----------------------------------------------------------------------
    // Summary
    // -----------------------------------------------------------------------
    $display("");
    $display("=== eth_parser: %0d PASS,  %0d FAIL ===", pass, fail);
    $finish;
end

initial #200000 begin $display("TIMEOUT"); $finish; end

endmodule