// =============================================================================
// tb_hps_bridge_rx.v — Testbench for hps_bridge_rx
// Tests: reset, WLIST write, SOF, byte stream, EOF, alert latch, alert clear
// =============================================================================
`timescale 1ns/1ps
module tb_hps_bridge_rx;

reg        clk, rst_n;
reg        avs_write, avs_read;
reg [2:0]  avs_address;
reg [31:0] avs_writedata;
wire[31:0] avs_readdata;
wire       rx_valid, rx_sof, rx_eof;
wire[7:0]  rx_data;
wire[15:0] whitelist_addr_start, whitelist_addr_end;
reg        alert_valid, alert_fc_injection, alert_cmd_injection;
reg [7:0]  alert_fc;
reg [15:0] alert_addr;
wire       bridge_ready, frame_active;

hps_bridge_rx dut (
    .clk(clk), .rst_n(rst_n),
    .avs_write(avs_write), .avs_read(avs_read),
    .avs_address(avs_address), .avs_writedata(avs_writedata),
    .avs_readdata(avs_readdata),
    .rx_valid(rx_valid), .rx_data(rx_data),
    .rx_sof(rx_sof), .rx_eof(rx_eof),
    .whitelist_addr_start(whitelist_addr_start),
    .whitelist_addr_end(whitelist_addr_end),
    .alert_valid(alert_valid),
    .alert_fc_injection(alert_fc_injection),
    .alert_cmd_injection(alert_cmd_injection),
    .alert_fc(alert_fc), .alert_addr(alert_addr),
    .bridge_ready(bridge_ready), .frame_active(frame_active)
);

integer pass=0, fail=0;

task write_reg;
    input [2:0] addr;
    input [31:0] data;
    begin
        @(negedge clk);
        avs_write=1; avs_address=addr; avs_writedata=data;
        @(negedge clk);
        avs_write=0;
    end
endtask

task read_reg;
    input [2:0] addr;
    begin
        @(negedge clk);
        avs_read=1; avs_address=addr;
        @(negedge clk);
        avs_read=0;
    end
endtask

task check;
    input [63:0] got;
    input [63:0] exp;
    input [127:0] name;
    begin
        if (got===exp) begin
            $display("PASS: %s = 0x%0h", name, got);
            pass=pass+1;
        end else begin
            $display("FAIL: %s got 0x%0h expected 0x%0h", name, got, exp);
            fail=fail+1;
        end
    end
endtask

always #5 clk = ~clk;

initial begin
    clk=0; rst_n=0; avs_write=0; avs_read=0;
    avs_address=0; avs_writedata=0;
    alert_valid=0; alert_fc_injection=0;
    alert_cmd_injection=0; alert_fc=0; alert_addr=0;
    repeat(4) @(negedge clk);
    rst_n=1;
    repeat(2) @(negedge clk);

    // Test 1: bridge_ready=1 after reset
    check(bridge_ready, 1, "T1_bridge_ready_after_reset");

    // Test 2: Write whitelist
    write_reg(3'd3, 32'h00FF_0010); // start=0x0010, end=0x00FF
    @(negedge clk);
    check(whitelist_addr_start, 16'h0010, "T2_wlist_start");
    check(whitelist_addr_end,   16'h00FF, "T2_wlist_end");

    // Test 3: SOF — write CTRL=0x1 (frame_start, no data)
    write_reg(3'd0, 32'h0000_0001);
    @(negedge clk);
    check(rx_sof, 1, "T3_sof_pulse");
    check(frame_active, 1, "T3_frame_active");
    check(bridge_ready, 0, "T3_bridge_not_ready");

    // Test 4: Data byte — write DATA then CTRL=0x4
    write_reg(3'd1, 32'h0000_00AB);
    write_reg(3'd0, 32'h0000_0004);
    @(negedge clk);
    check(rx_valid, 1, "T4_rx_valid");
    check(rx_data,  8'hAB, "T4_rx_data");

    // Test 5: Last byte — CTRL=0x6 (data_valid | frame_end)
    write_reg(3'd1, 32'h0000_00CD);
    write_reg(3'd0, 32'h0000_0006);
    @(negedge clk);
    check(rx_eof, 1, "T5_rx_eof");
    check(rx_data, 8'hCD, "T5_last_byte");
    // After eof_d, bridge_ready re-arms
    repeat(3) @(negedge clk);
    check(bridge_ready, 1, "T5_bridge_ready_rearm");
    check(frame_active, 0, "T5_frame_inactive");

    // Test 6: Alert latch
    @(negedge clk);
    alert_valid=1; alert_fc_injection=1; alert_cmd_injection=0;
    alert_fc=8'h10; alert_addr=16'h0200;
    @(negedge clk);
    alert_valid=0;
    @(negedge clk);
    read_reg(3'd4);
    @(negedge clk);
    check(avs_readdata[0],   1, "T6_alert_pending");
    check(avs_readdata[1],   1, "T6_fc_injection");
    check(avs_readdata[15:8], 8'h10, "T6_alert_fc");
    check(avs_readdata[31:16], 16'h0200, "T6_alert_addr");

    // Test 7: Alert clear
    write_reg(3'd5, 32'h1);
    @(negedge clk);
    read_reg(3'd4);
    @(negedge clk);
    check(avs_readdata[0], 0, "T7_alert_cleared");

    $display("\n=== hps_bridge_rx: %0d PASS, %0d FAIL ===", pass, fail);
    $finish;
end

initial #5000 begin
    $display("TIMEOUT"); $finish;
end
endmodule
