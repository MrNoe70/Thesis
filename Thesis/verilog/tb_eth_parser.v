`timescale 1ns/1ps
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
task check; input [63:0] g,e; input [127:0] n;
    begin if(g===e) begin $display("PASS: %s=0x%0h",n,g); pass=pass+1; end
    else begin $display("FAIL: %s got=0x%0h exp=0x%0h",n,g,e); fail=fail+1; end end
endtask

// Send a complete frame: good=1 → IPv4/TCP/502, good=0 → bad EtherType
task send_frame; input good;
integer j; reg [7:0] b;
begin
    @(negedge clk); rx_sof=1; rx_valid=0; rx_eof=0;
    @(negedge clk); rx_sof=0;
    for(j=0;j<66;j=j+1) begin
        case(j)
            12: b = good ? 8'h08 : 8'h09;
            13: b = 8'h00;
            23: b = 8'h06;
            36: b = 8'h01;
            37: b = 8'hF6;
            56: b = 8'h00;
            57: b = 8'h00;
            60: b = 8'h01;
            61: b = 8'h06;
            62: b = 8'h00;
            63: b = 8'h64;
            64: b = 8'h00;
            65: b = 8'h03;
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
    clk=0; rst_n=0; rx_valid=0; rx_sof=0; rx_eof=0; rx_data=0;
    repeat(4) @(negedge clk); rst_n=1; repeat(2) @(negedge clk);

    send_frame(1);
    repeat(10) @(negedge clk);
    check(is_modbus,     1,        "T1_is_modbus");
    check(unit_id,       8'h01,    "T1_unit_id");
    check(function_code, 8'h06,    "T1_fc");
    check(data_address,  16'h0064, "T1_addr");
    check(data_value,    16'h0003, "T1_val");
    check(parse_error,   0,        "T1_no_error");

    repeat(4) @(negedge clk);
    send_frame(0);
    repeat(10) @(negedge clk);
    check(is_modbus,   0, "T2_not_modbus");
    check(parse_error, 1, "T2_parse_error");

    @(negedge clk); rx_sof=1; @(negedge clk); rx_sof=0;
    @(negedge clk);
    check(parse_error, 0, "T3_error_cleared");

    $display("\n=== eth_parser: %0d PASS, %0d FAIL ===",pass,fail);
    $finish;
end
initial #60000 begin $display("TIMEOUT"); $finish; end
endmodule
