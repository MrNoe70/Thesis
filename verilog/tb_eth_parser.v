`timescale 1ns/1ps
// =============================================================================
// tb_eth_parser.v 
//   - VCD waveform dump (open with GTKWave / ModelSim / Questa)
//   - Original good/bad-EtherType cases preserved
//   - Added: wrong IP protocol (UDP), wrong TCP port, wrong MBAP proto ID
//   - Added: back-to-back valid frames with different field values
// =============================================================================
module tb_eth_parser;
reg clk, rst_n, rx_valid, rx_sof, rx_eof;
reg [7:0] rx_data;
wire frame_done, is_modbus, parse_error;
wire [7:0] unit_id, function_code;
wire [15:0] data_address, data_value;

eth_parser dut(
    .clk(clk),.rst_n(rst_n),.rx_valid(rx_valid),.rx_data(rx_data),
    .rx_sof(rx_sof),.rx_eof(rx_eof),.frame_done(frame_done),
    .is_modbus(is_modbus),.unit_id(unit_id),.function_code(function_code),
    .data_address(data_address),.data_value(data_value),.parse_error(parse_error)
);
integer pass=0,fail=0;
always #5 clk=~clk;
task check; input [63:0] g,e; input [255:0] n;
    begin if(g===e) begin $display("[PASS] %0s  expected=0x%0h  actual=0x%0h",n,e,g); pass=pass+1; end
    else begin $display("[FAIL] %0s  expected=0x%0h  actual=0x%0h",n,e,g); fail=fail+1; end end
endtask

// Send a complete 66-byte Modbus/TCP frame with parameterized fields.
// kind: 0=good Modbus, 1=bad EtherType, 2=bad IP proto (UDP),
//       3=bad TCP port (80), 4=bad MBAP proto ID
task send_frame_kind;
input [2:0] kind;
input [7:0] fc;
input [15:0] addr, val;
integer j; reg [7:0] b;
begin
    @(negedge clk); rx_sof=1; rx_valid=0; rx_eof=0;
    @(negedge clk); rx_sof=0;
    for(j=0;j<66;j=j+1) begin
        case(j)
            12: b = (kind==1) ? 8'h09 : 8'h08;
            13: b = 8'h00;
            23: b = (kind==2) ? 8'h11 : 8'h06;
            36: b = (kind==3) ? 8'h00 : 8'h01;
            37: b = (kind==3) ? 8'h50 : 8'hF6;
            56: b = 8'h00;
            57: b = (kind==4) ? 8'h01 : 8'h00;
            60: b = 8'h01;
            61: b = fc;
            62: b = addr[15:8];
            63: b = addr[7:0];
            64: b = val[15:8];
            65: b = val[7:0];
            default: b = 8'h00;
        endcase
        @(negedge clk);
        rx_valid=1; rx_data=b; rx_eof=(j==65);
        @(negedge clk);
        rx_valid=0; rx_eof=0;
    end
end
endtask

initial begin
    // ------------------------------------------------------------------
    // Waveform dump
    // ------------------------------------------------------------------
    $dumpfile("tb_eth_parser.vcd");
    $dumpvars(0, tb_eth_parser);

    clk=0; rst_n=0; rx_valid=0; rx_sof=0; rx_eof=0; rx_data=0;
    repeat(4) @(negedge clk); rst_n=1; repeat(2) @(negedge clk);

    // ------------------------------------------------------------------
    // T1: Good Modbus/TCP frame, FC=0x06, addr=0x0064, val=0x0003
    // ------------------------------------------------------------------
    send_frame_kind(3'd0, 8'h06, 16'h0064, 16'h0003);
    repeat(10) @(negedge clk);
    check(is_modbus,     1,        "T1_is_modbus");
    check(unit_id,       8'h01,    "T1_unit_id");
    check(function_code, 8'h06,    "T1_fc");
    check(data_address,  16'h0064, "T1_addr");
    check(data_value,    16'h0003, "T1_val");
    check(parse_error,   0,        "T1_no_error");

    // ------------------------------------------------------------------
    // T2: Bad EtherType (0x0900 instead of 0x0800)
    // ------------------------------------------------------------------
    repeat(4) @(negedge clk);
    send_frame_kind(3'd1, 8'h06, 16'h0064, 16'h0003);
    repeat(10) @(negedge clk);
    check(is_modbus,   0, "T2_not_modbus");
    check(parse_error, 1, "T2_parse_error");

    // ------------------------------------------------------------------
    // T3: SOF clears the parse_error latch
    // ------------------------------------------------------------------
    @(negedge clk); rx_sof=1; @(negedge clk); rx_sof=0;
    @(negedge clk);
    check(parse_error, 0, "T3_error_cleared");

    // ------------------------------------------------------------------
    // T4: Bad IP protocol (UDP, 0x11) — should not be flagged as Modbus
    // ------------------------------------------------------------------
    send_frame_kind(3'd2, 8'h03, 16'h0010, 16'h0001);
    repeat(10) @(negedge clk);
    check(is_modbus,   0, "T4_udp_not_modbus");
    check(parse_error, 1, "T4_udp_parse_err");

    // SOF to clear latch
    @(negedge clk); rx_sof=1; @(negedge clk); rx_sof=0;
    @(negedge clk);

    // ------------------------------------------------------------------
    // T5: Bad TCP destination port (80 instead of 502)
    // ------------------------------------------------------------------
    send_frame_kind(3'd3, 8'h03, 16'h0010, 16'h0001);
    repeat(10) @(negedge clk);
    check(is_modbus,   0, "T5_port80_not_modbus");
    check(parse_error, 1, "T5_port80_parse_err");

    @(negedge clk); rx_sof=1; @(negedge clk); rx_sof=0;
    @(negedge clk);

    // ------------------------------------------------------------------
    // T6: Bad MBAP protocol ID (0x0001 instead of 0x0000)
    // ------------------------------------------------------------------
    send_frame_kind(3'd4, 8'h03, 16'h0010, 16'h0001);
    repeat(10) @(negedge clk);
    check(is_modbus,   0, "T6_mbap_not_modbus");
    check(parse_error, 1, "T6_mbap_parse_err");

    @(negedge clk); rx_sof=1; @(negedge clk); rx_sof=0;
    @(negedge clk);

    // ------------------------------------------------------------------
    // T7: Back-to-back good frames with different fields — verify no
    // state leaks from frame 1 into frame 2.
    // ------------------------------------------------------------------
    send_frame_kind(3'd0, 8'h03, 16'h00AA, 16'h0007);
    repeat(10) @(negedge clk);
    check(is_modbus,     1,        "T7a_is_modbus");
    check(function_code, 8'h03,    "T7a_fc");
    check(data_address,  16'h00AA, "T7a_addr");
    check(data_value,    16'h0007, "T7a_val");

    send_frame_kind(3'd0, 8'h10, 16'h0050, 16'h0005);
    repeat(10) @(negedge clk);
    check(is_modbus,     1,        "T7b_is_modbus");
    check(function_code, 8'h10,    "T7b_fc");
    check(data_address,  16'h0050, "T7b_addr");
    check(data_value,    16'h0005, "T7b_val");

    $display("\n=== eth_parser: %0d PASS, %0d FAIL ===",pass,fail);
    $finish;
end
initial #200000 begin $display("TIMEOUT"); $finish; end
endmodule
