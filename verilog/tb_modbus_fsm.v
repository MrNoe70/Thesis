`timescale 1ns/1ps
// =============================================================================
// tb_modbus_fsm.v 
//   - VCD waveform dump (open with GTKWave / ModelSim / Questa)
//   - Original 7 directed cases preserved (T1..T7)
//   - Added: multi-write overflow (FC=0x0F / 0x10 with qty causing wrap)
//   - Added: quantity = 0 case for multi-write
//   - Added: exact whitelist boundary tests (start and end)
//   - Added: back-to-back frame_valid to verify the latched r_fc protects
//            the FSM from changing inputs mid-processing
// =============================================================================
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

task check; input [63:0] g,e; input [255:0] n;
    begin if(g===e) begin $display("[PASS] %0s  expected=0x%0h  actual=0x%0h",n,e,g); pass=pass+1; end
    else begin $display("[FAIL] %0s  expected=0x%0h  actual=0x%0h",n,e,g); fail=fail+1; end end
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
        for(t=0;t<10;t=t+1) begin
            @(posedge clk);
            if(alert_valid) begin
                got_alert=1; got_fc_inj=alert_fc_injection;
                got_cmd_inj=alert_cmd_injection;
                got_afc=alert_fc; got_aaddr=alert_addr;
            end
        end
        for(t=0;t<10;t=t+1) begin
            @(negedge clk);
            if(fsm_state==3'd0) t=99;
        end
    end
endtask

initial begin
    // ------------------------------------------------------------------
    // Waveform dump
    // ------------------------------------------------------------------
    $dumpfile("tb_modbus_fsm.vcd");
    $dumpvars(0, tb_modbus_fsm);

    clk=0; rst_n=0; frame_valid=0;
    function_code=0; data_address=0; data_value=0;
    whitelist_addr_start=16'h0000; whitelist_addr_end=16'h00FF;
    repeat(4) @(negedge clk); rst_n=1; repeat(2) @(negedge clk);

    // ------------------------------------------------------------------
    // T1: Read FC=0x03 -> no alert
    // ------------------------------------------------------------------
    send_and_capture(8'h03, 16'h0050, 16'h0001);
    check(got_alert, 0, "T1_read_no_alert");

    // ------------------------------------------------------------------
    // T2: Unknown FC=0xAA -> FC injection
    // ------------------------------------------------------------------
    send_and_capture(8'hAA, 16'h0050, 16'h0001);
    check(got_alert,   1,      "T2_alert");
    check(got_fc_inj,  1,      "T2_fc_injection");
    check(got_cmd_inj, 0,      "T2_no_cmd");
    check(got_afc,     8'hAA,  "T2_alert_fc");

    // ------------------------------------------------------------------
    // T3: Write FC=0x06, addr in range -> no alert
    // ------------------------------------------------------------------
    send_and_capture(8'h06, 16'h0050, 16'h000A);
    check(got_alert, 0, "T3_write_inrange_no_alert");

    // ------------------------------------------------------------------
    // T4: Write FC=0x06, addr OUT of range -> CMD injection
    // ------------------------------------------------------------------
    send_and_capture(8'h06, 16'h0200, 16'h000A);
    check(got_alert,   1,       "T4_alert");
    check(got_fc_inj,  0,       "T4_no_fc_inj");
    check(got_cmd_inj, 1,       "T4_cmd_injection");
    check(got_aaddr,   16'h0200,"T4_alert_addr");

    // ------------------------------------------------------------------
    // T5: Multi-register write FC=0x10, addr in range -> no alert
    // ------------------------------------------------------------------
    send_and_capture(8'h10, 16'h0010, 16'h0005);
    check(got_alert, 0, "T5_multi_write_inrange");

    // ------------------------------------------------------------------
    // T6: Write FC=0x05, addr below reconfigured whitelist -> CMD inj
    // ------------------------------------------------------------------
    whitelist_addr_start=16'h0020;
    send_and_capture(8'h05, 16'h0010, 16'h0000);
    check(got_alert,   1, "T6_below_range_alert");
    check(got_cmd_inj, 1, "T6_cmd_inj");
    whitelist_addr_start=16'h0000;

    // ------------------------------------------------------------------
    // T7: Read FC=0x02 -> no alert
    // ------------------------------------------------------------------
    send_and_capture(8'h02, 16'h0000, 16'h0000);
    check(got_alert, 0, "T7_read_fc02_no_alert");

    // ------------------------------------------------------------------
    // T8: Multi-coil overflow — FC=0x0F, addr=0x00FE, qty=0x0010
    // Last addr = 0x00FE + 0x0010 - 1 = 0x010D (above 0x00FF) -> CMD inj
    // ------------------------------------------------------------------
    send_and_capture(8'h0F, 16'h00FE, 16'h0010);
    check(got_alert,   1, "T8_multi_overflow_alert");
    check(got_cmd_inj, 1, "T8_multi_overflow_cmd");
    check(got_fc_inj,  0, "T8_multi_overflow_no_fc");

    // ------------------------------------------------------------------
    // T9: Multi-register overflow — FC=0x10, addr=0x0000, qty=0x0100
    // Last addr = 0x0000 + 0x0100 - 1 = 0x00FF (== end) -> NO alert
    // ------------------------------------------------------------------
    send_and_capture(8'h10, 16'h0000, 16'h0100);
    check(got_alert, 0, "T9_multi_exact_boundary");

    // ------------------------------------------------------------------
    // T10: Multi-register overflow — addr=0x0000, qty=0x0101
    // Last addr = 0x0100 (one past end) -> CMD inj
    // ------------------------------------------------------------------
    send_and_capture(8'h10, 16'h0000, 16'h0101);
    check(got_alert,   1, "T10_multi_one_past_end");
    check(got_cmd_inj, 1, "T10_multi_cmd_inj");

    // ------------------------------------------------------------------
    // T11: Quantity = 0 on multi-write — malformed, should alert
    // ------------------------------------------------------------------
    send_and_capture(8'h0F, 16'h0050, 16'h0000);
    check(got_alert,   1, "T11_qty_zero_alert");
    check(got_cmd_inj, 1, "T11_qty_zero_cmd");

    // ------------------------------------------------------------------
    // T12: Single-write at exact upper boundary — FC=0x06, addr=0x00FF
    // ------------------------------------------------------------------
    send_and_capture(8'h06, 16'h00FF, 16'h1234);
    check(got_alert, 0, "T12_upper_boundary_ok");

    // ------------------------------------------------------------------
    // T13: Single-write at exact lower boundary — FC=0x06, addr=0x0000
    // ------------------------------------------------------------------
    send_and_capture(8'h06, 16'h0000, 16'h0001);
    check(got_alert, 0, "T13_lower_boundary_ok");

    // ------------------------------------------------------------------
    // T14: Single-write one above end — FC=0x06, addr=0x0100 -> CMD inj
    // ------------------------------------------------------------------
    send_and_capture(8'h06, 16'h0100, 16'h0001);
    check(got_alert,   1, "T14_one_above_end_alert");
    check(got_cmd_inj, 1, "T14_one_above_end_cmd");

    // ------------------------------------------------------------------
    // T15: Race / latch test — assert frame_valid with FC=0xAA, then
    // immediately drive function_code to a "good" 0x03 on the very next
    // cycle. The FSM must still alert based on the latched r_fc=0xAA.
    // ------------------------------------------------------------------
    got_alert=0; got_fc_inj=0; got_cmd_inj=0; got_afc=0;
    @(negedge clk);
    frame_valid=1; function_code=8'hAA; data_address=16'h0050; data_value=16'h0000;
    @(negedge clk);
    // Now change the live inputs while the FSM is processing the latched copy
    frame_valid=0; function_code=8'h03; data_address=16'h0010; data_value=16'h0001;
    for(t=0;t<10;t=t+1) begin
        @(posedge clk);
        if(alert_valid) begin
            got_alert=1; got_fc_inj=alert_fc_injection;
            got_cmd_inj=alert_cmd_injection;
            got_afc=alert_fc;
        end
    end
    check(got_alert,  1,     "T15_race_alert_fired");
    check(got_fc_inj, 1,     "T15_race_fc_inj");
    check(got_afc,    8'hAA, "T15_race_used_latched_fc");

    // Settle back to IDLE
    for(t=0;t<10;t=t+1) begin
        @(negedge clk);
        if(fsm_state==3'd0) t=99;
    end

    $display("\n=== modbus_fsm: %0d PASS, %0d FAIL ===",pass,fail);
    $finish;
end
initial #50000 begin $display("TIMEOUT"); $finish; end
endmodule
