`timescale 1ns/1ps
module tb_modbus_fsm;
reg clk, rst_n, frame_valid;
reg [7:0] function_code;
reg [15:0] data_address, data_value;
reg [15:0] whitelist_addr_start, whitelist_addr_end;
wire alert_fc_injection, alert_cmd_injection, alert_valid;
wire [7:0] alert_fc;
wire [15:0] alert_addr;
wire [2:0] fsm_state;

modbus_fsm dut(
    .clk(clk),.rst_n(rst_n),.frame_valid(frame_valid),
    .function_code(function_code),.data_address(data_address),
    .data_value(data_value),.whitelist_addr_start(whitelist_addr_start),
    .whitelist_addr_end(whitelist_addr_end),
    .alert_fc_injection(alert_fc_injection),
    .alert_cmd_injection(alert_cmd_injection),
    .alert_valid(alert_valid),.alert_fc(alert_fc),.alert_addr(alert_addr),
    .fsm_state(fsm_state)
);

integer pass=0,fail=0,t;
reg got_alert, got_fc_inj, got_cmd_inj;
reg [7:0] got_afc;
reg [15:0] got_aaddr;

always #5 clk=~clk;

task check; input [63:0] g,e; input [127:0] n;
    begin if(g===e) begin $display("PASS: %s=0x%0h",n,g); pass=pass+1; end
    else begin $display("FAIL: %s got=0x%0h exp=0x%0h",n,g,e); fail=fail+1; end end
endtask

// Send frame and capture any alert within 10 cycles
task send_and_capture;
    input [7:0] fc;
    input [15:0] addr, val;
    begin
        got_alert=0; got_fc_inj=0; got_cmd_inj=0; got_afc=0; got_aaddr=0;
        @(negedge clk);
        frame_valid=1; function_code=fc; data_address=addr; data_value=val;
        @(negedge clk); frame_valid=0;
        // Wait up to 10 cycles, capture alert when it fires
        for(t=0;t<10;t=t+1) begin
            @(posedge clk);
            if(alert_valid) begin
                got_alert=1; got_fc_inj=alert_fc_injection;
                got_cmd_inj=alert_cmd_injection;
                got_afc=alert_fc; got_aaddr=alert_addr;
            end
        end
        // Wait for IDLE
        for(t=0;t<10;t=t+1) begin
            @(negedge clk);
            if(fsm_state==3'd0) t=99;
        end
    end
endtask

initial begin
    clk=0; rst_n=0; frame_valid=0;
    function_code=0; data_address=0; data_value=0;
    whitelist_addr_start=16'h0000; whitelist_addr_end=16'h00FF;
    repeat(4) @(negedge clk); rst_n=1; repeat(2) @(negedge clk);

    // T1: Read FC=0x03 → no alert
    send_and_capture(8'h03, 16'h0050, 16'h0001);
    check(got_alert, 0, "T1_read_no_alert");

    // T2: Unknown FC=0xAA → fc_injection
    send_and_capture(8'hAA, 16'h0050, 16'h0001);
    check(got_alert,   1,      "T2_alert");
    check(got_fc_inj,  1,      "T2_fc_injection");
    check(got_cmd_inj, 0,      "T2_no_cmd");
    check(got_afc,     8'hAA,  "T2_alert_fc");

    // T3: Write FC=0x06, addr in range → no alert
    send_and_capture(8'h06, 16'h0050, 16'h000A);
    check(got_alert, 0, "T3_write_inrange_no_alert");

    // T4: Write FC=0x06, addr OUT of range → cmd_injection
    send_and_capture(8'h06, 16'h0200, 16'h000A);
    check(got_alert,   1,       "T4_alert");
    check(got_fc_inj,  0,       "T4_no_fc_inj");
    check(got_cmd_inj, 1,       "T4_cmd_injection");
    check(got_aaddr,   16'h0200,"T4_alert_addr");

    // T5: Write FC=0x10, in range → no alert
    send_and_capture(8'h10, 16'h0010, 16'h0005);
    check(got_alert, 0, "T5_multi_write_inrange");

    // T6: Write FC=0x05, addr below range
    whitelist_addr_start=16'h0020;
    send_and_capture(8'h05, 16'h0010, 16'h0000);
    check(got_alert,   1, "T6_below_range_alert");
    check(got_cmd_inj, 1, "T6_cmd_inj");

    // T7: Read FC=0x02 → no alert
    send_and_capture(8'h02, 16'h0000, 16'h0000);
    check(got_alert, 0, "T7_read_fc02_no_alert");

    $display("\n=== modbus_fsm: %0d PASS, %0d FAIL ===",pass,fail);
    $finish;
end
initial #10000 begin $display("TIMEOUT"); $finish; end
endmodule
