`timescale 1ns/1ps
// =============================================================================
// tb_modbus_fsm.v — Modbus FSM Testbench
//   Flow-diagram style output: Input -> Expected -> Actual for every check.
//   Attack test cases print: alert_any, fc_inj, cmd_inj — same format as
//   tb_modbus_ids_top for easy cross-annotation.
//   VCD waveform dump for GTKWave / ModelSim / Questa.
//
//   Whitelist (default): addr_start=0x0000, addr_end=0x00FF
//   Whitelisted FCs    : 0x01 0x02 0x03 0x04 0x05 0x06 0x07 0x08 0x0F 0x10 0x18
//
//   Test Cases:
//     T1  : Read FC=0x03                              -> no alert
//     T2  : Unknown FC=0xAA                           -> FC injection
//     T3  : Write FC=0x06 addr in whitelist           -> no alert
//     T4  : Write FC=0x06 addr outside whitelist      -> CMD injection
//     T5  : Multi-write FC=0x10 in-range qty=5        -> no alert
//     T6  : Write FC=0x05 below reconfigured start    -> CMD injection
//     T7  : Read FC=0x02                              -> no alert
//     T8  : Multi-coil FC=0x0F addr=0x00FE qty=0x0010 (overflow) -> CMD injection
//     T9  : Multi-write FC=0x10 addr=0x0000 qty=0x0100 (exact boundary) -> no alert
//     T10 : Multi-write FC=0x10 addr=0x0000 qty=0x0101 (one past end)   -> CMD injection
//     T11 : Multi-write FC=0x0F addr=0x0050 qty=0x0000 (malformed)      -> CMD injection
//     T12 : Single-write FC=0x06 addr=0x00FF (upper boundary)           -> no alert
//     T13 : Single-write FC=0x06 addr=0x0000 (lower boundary)           -> no alert
//     T14 : Single-write FC=0x06 addr=0x0100 (one above end)            -> CMD injection
//     T15 : Race/latch test — FC changes after frame_valid pulse         -> FC injection (latched 0xAA)
// =============================================================================
module tb_modbus_fsm;

// ---------------------------------------------------------------------------
// DUT ports
// ---------------------------------------------------------------------------
reg  clk, rst_n, frame_valid;
reg  [7:0]  function_code;
reg  [15:0] data_address, data_value;
reg  [15:0] whitelist_addr_start, whitelist_addr_end;

wire alert_fc_injection, alert_cmd_injection, alert_valid;
wire [7:0]  alert_fc;
wire [15:0] alert_addr;
wire [2:0]  fsm_state;

modbus_fsm dut(
    .clk(clk), .rst_n(rst_n), .frame_valid(frame_valid),
    .function_code(function_code), .data_address(data_address),
    .data_value(data_value),
    .whitelist_addr_start(whitelist_addr_start),
    .whitelist_addr_end(whitelist_addr_end),
    .alert_fc_injection(alert_fc_injection),
    .alert_cmd_injection(alert_cmd_injection),
    .alert_valid(alert_valid),
    .alert_fc(alert_fc), .alert_addr(alert_addr),
    .fsm_state(fsm_state)
);

// ---------------------------------------------------------------------------
// Clock and captured alert registers
// ---------------------------------------------------------------------------
integer pass = 0, fail = 0, t;
reg got_alert, got_fc_inj, got_cmd_inj;
reg [7:0]  got_afc;
reg [15:0] got_aaddr;

always #5 clk = ~clk;

// ---------------------------------------------------------------------------
// Check task — flow-diagram output style
// ---------------------------------------------------------------------------
task check_flow;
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
// NO-ALERT check — prints alert_any=0 in the shared format
// ---------------------------------------------------------------------------
task check_no_alert;
    input [255:0] label;
    input [255:0] input_desc;
    begin
        if (got_alert === 1'b0) begin
            $display("[PASS] %0s", label);
            $display("       Input:    %0s", input_desc);
            $display("       Expected: alert_any=0");
            $display("       Actual:   alert_any=%0b", got_alert);
            pass = pass + 1;
        end else begin
            $display("[FAIL] %0s", label);
            $display("       Input:    %0s", input_desc);
            $display("       Expected: alert_any=0");
            $display("       Actual:   alert_any=%0b  fc_inj=%0b  cmd_inj=%0b",
                     got_alert, got_fc_inj, got_cmd_inj);
            fail = fail + 1;
        end
    end
endtask

// ---------------------------------------------------------------------------
// ATTACK check — prints alert_any / fc_inj / cmd_inj in the shared format
// Used for ALL attack test cases (FC injection and CMD injection)
// ---------------------------------------------------------------------------
task check_attack;
    input [255:0] label;
    input [255:0] input_desc;
    input         exp_fc_inj;
    input         exp_cmd_inj;
    begin
        if (got_alert    === 1'b1       &&
            got_fc_inj   === exp_fc_inj &&
            got_cmd_inj  === exp_cmd_inj) begin
            $display("[PASS] %0s", label);
            $display("       Input:    %0s", input_desc);
            $display("       Expected: alert_any=1  fc_inj=%0b  cmd_inj=%0b",
                     exp_fc_inj, exp_cmd_inj);
            $display("       Actual:   alert_any=%0b  fc_inj=%0b  cmd_inj=%0b",
                     got_alert, got_fc_inj, got_cmd_inj);
            pass = pass + 1;
        end else begin
            $display("[FAIL] %0s", label);
            $display("       Input:    %0s", input_desc);
            $display("       Expected: alert_any=1  fc_inj=%0b  cmd_inj=%0b",
                     exp_fc_inj, exp_cmd_inj);
            $display("       Actual:   alert_any=%0b  fc_inj=%0b  cmd_inj=%0b",
                     got_alert, got_fc_inj, got_cmd_inj);
            fail = fail + 1;
        end
    end
endtask

// ---------------------------------------------------------------------------
// Send one frame and capture any alert within 10 clock cycles
// ---------------------------------------------------------------------------
task send_and_capture;
    input [7:0]  fc;
    input [15:0] addr, val;
    begin
        got_alert = 0; got_fc_inj = 0; got_cmd_inj = 0;
        got_afc = 0; got_aaddr = 0;
        @(negedge clk);
        frame_valid = 1; function_code = fc;
        data_address = addr; data_value = val;
        @(negedge clk); frame_valid = 0;
        for (t = 0; t < 10; t = t + 1) begin
            @(posedge clk);
            if (alert_valid) begin
                got_alert   = 1;
                got_fc_inj  = alert_fc_injection;
                got_cmd_inj = alert_cmd_injection;
                got_afc     = alert_fc;
                got_aaddr   = alert_addr;
            end
        end
        // Wait for FSM to return to IDLE
        for (t = 0; t < 10; t = t + 1) begin
            @(negedge clk);
            if (fsm_state == 3'd0) t = 99;
        end
    end
endtask

// ===========================================================================
// Main test sequence
// ===========================================================================
initial begin
    $dumpfile("tb_modbus_fsm.vcd");
    $dumpvars(0, tb_modbus_fsm);

    clk = 0; rst_n = 0; frame_valid = 0;
    function_code = 0; data_address = 0; data_value = 0;
    whitelist_addr_start = 16'h0000; whitelist_addr_end = 16'h00FF;
    repeat(4) @(negedge clk); rst_n = 1; repeat(2) @(negedge clk);

    // -----------------------------------------------------------------------
    // T1: Read FC=0x03 — no address check needed, no alert
    //     FSM path: IDLE -> VALIDATE_FC -> IDLE
    // -----------------------------------------------------------------------
    $display("");
    $display("=== T1: Read FC=0x03 -> no alert ===");
    $display("    [INPUT]  fc=0x03  addr=0x0050  qty=0x0001  whitelist=0x0000-0x00FF");
    $display("    [FLOW ]  IDLE -> VALIDATE_FC -> IDLE  (read FC skips VALIDATE_ADDR)");
    send_and_capture(8'h03, 16'h0050, 16'h0001);
    check_no_alert("T1 Read FC=0x03 no alert", "fc=0x03 addr=0x0050 qty=0x0001");

    // -----------------------------------------------------------------------
    // T2: Unknown FC=0xAA -> FC injection
    //     FSM path: IDLE -> VALIDATE_FC -> LOG_ALERT -> IDLE
    // -----------------------------------------------------------------------
    $display("");
    $display("=== T2: Unknown FC=0xAA -> FC injection ===");
    $display("    [INPUT]  fc=0xAA  addr=0x0050  qty=0x0001  whitelist=0x0000-0x00FF");
    $display("    [FLOW ]  IDLE -> VALIDATE_FC -> LOG_ALERT -> IDLE");
    send_and_capture(8'hAA, 16'h0050, 16'h0001);
    check_attack("T2 FC=0xAA FC injection",
                 "fc=0xaa addr=0x0050 qty=0x0001",
                 1'b1, 1'b0);
    check_flow(got_afc, 8'hAA,
               "T2 alert_fc latched value",
               "fc=0xaa addr=0x0050 qty=0x0001");

    // -----------------------------------------------------------------------
    // T3: Write FC=0x06, address inside whitelist — no alert
    //     FSM path: IDLE -> VALIDATE_FC -> VALIDATE_ADDR -> IDLE
    // -----------------------------------------------------------------------
    $display("");
    $display("=== T3: Write FC=0x06 addr in whitelist -> no alert ===");
    $display("    [INPUT]  fc=0x06  addr=0x0050  val=0x000A  whitelist=0x0000-0x00FF");
    $display("    [FLOW ]  IDLE -> VALIDATE_FC -> VALIDATE_ADDR -> IDLE  (addr in range)");
    send_and_capture(8'h06, 16'h0050, 16'h000A);
    check_no_alert("T3 Write FC=0x06 in-range no alert", "fc=0x06 addr=0x0050 val=0x000a");

    // -----------------------------------------------------------------------
    // T4: Write FC=0x06, address OUTSIDE whitelist -> CMD injection
    //     FSM path: IDLE -> VALIDATE_FC -> VALIDATE_ADDR -> LOG_ALERT -> IDLE
    // -----------------------------------------------------------------------
    $display("");
    $display("=== T4: Write FC=0x06 addr outside whitelist -> CMD injection ===");
    $display("    [INPUT]  fc=0x06  addr=0x0200  val=0x000A  whitelist=0x0000-0x00FF");
    $display("    [FLOW ]  IDLE -> VALIDATE_FC -> VALIDATE_ADDR -> LOG_ALERT -> IDLE");
    send_and_capture(8'h06, 16'h0200, 16'h000A);
    check_attack("T4 FC=0x06 addr=0x0200 CMD injection",
                 "fc=0x06 addr=0x0200 val=0x000a",
                 1'b0, 1'b1);
    check_flow(got_aaddr, 16'h0200,
               "T4 alert_addr latched value",
               "fc=0x06 addr=0x0200 val=0x000a");

    // -----------------------------------------------------------------------
    // T5: Multi-register write FC=0x10, addr+qty within whitelist — no alert
    //     last_addr = 0x0010 + 0x0005 - 1 = 0x0014 <= 0x00FF
    // -----------------------------------------------------------------------
    $display("");
    $display("=== T5: Multi-write FC=0x10 in-range -> no alert ===");
    $display("    [INPUT]  fc=0x10  addr=0x0010  qty=0x0005  whitelist=0x0000-0x00FF");
    $display("    [FLOW ]  last_addr=0x0014 <= 0x00FF -> IDLE (no alert)");
    send_and_capture(8'h10, 16'h0010, 16'h0005);
    check_no_alert("T5 Multi-write FC=0x10 in-range no alert", "fc=0x10 addr=0x0010 qty=0x0005");

    // -----------------------------------------------------------------------
    // T6: Write FC=0x05, address below reconfigured whitelist start -> CMD injection
    //     Whitelist temporarily changed to 0x0020-0x00FF
    // -----------------------------------------------------------------------
    $display("");
    $display("=== T6: Write FC=0x05 below reconfigured whitelist start -> CMD injection ===");
    $display("    [INPUT]  fc=0x05  addr=0x0010  val=0x0000  whitelist=0x0020-0x00FF (reconfigured)");
    $display("    [FLOW ]  addr=0x0010 < whitelist_start=0x0020 -> LOG_ALERT -> IDLE");
    whitelist_addr_start = 16'h0020;
    send_and_capture(8'h05, 16'h0010, 16'h0000);
    check_attack("T6 FC=0x05 addr=0x0010 below reconfigured start CMD injection",
                 "fc=0x05 addr=0x0010 val=0x0000 whitelist=0x0020-0x00ff",
                 1'b0, 1'b1);
    whitelist_addr_start = 16'h0000; // restore

    // -----------------------------------------------------------------------
    // T7: Read FC=0x02 — no alert
    //     FSM path: IDLE -> VALIDATE_FC -> IDLE
    // -----------------------------------------------------------------------
    $display("");
    $display("=== T7: Read FC=0x02 -> no alert ===");
    $display("    [INPUT]  fc=0x02  addr=0x0000  qty=0x0000  whitelist=0x0000-0x00FF");
    $display("    [FLOW ]  IDLE -> VALIDATE_FC -> IDLE  (read FC, no address check)");
    send_and_capture(8'h02, 16'h0000, 16'h0000);
    check_no_alert("T7 Read FC=0x02 no alert", "fc=0x02 addr=0x0000 qty=0x0000");

    // -----------------------------------------------------------------------
    // T8: Multi-coil overflow — FC=0x0F, addr=0x00FE, qty=0x0010
    //     last_addr = 0x00FE + 0x0010 - 1 = 0x010D > 0x00FF -> CMD injection
    //     FSM path: IDLE -> VALIDATE_FC -> VALIDATE_ADDR -> LOG_ALERT -> IDLE
    // -----------------------------------------------------------------------
    $display("");
    $display("=== T8: Multi-coil FC=0x0F addr=0x00FE qty=0x0010 (overflow) -> CMD injection ===");
    $display("    [INPUT]  fc=0x0f  addr=0x00fe  qty=0x0010  whitelist=0x0000-0x00FF");
    $display("    [FLOW ]  last_addr=0x010D > 0x00FF -> LOG_ALERT -> IDLE");
    send_and_capture(8'h0F, 16'h00FE, 16'h0010);
    check_attack("T8 FC=0x0F addr=0x00FE qty=0x0010 overflow CMD injection",
                 "fc=0x0f addr=0x00fe qty=0x0010",
                 1'b0, 1'b1);

    // -----------------------------------------------------------------------
    // T9: Multi-write exact boundary — FC=0x10, addr=0x0000, qty=0x0100
    //     last_addr = 0x0000 + 0x0100 - 1 = 0x00FF == whitelist_end -> NO alert
    // -----------------------------------------------------------------------
    $display("");
    $display("=== T9: Multi-write FC=0x10 addr=0x0000 qty=0x0100 (exact boundary) -> no alert ===");
    $display("    [INPUT]  fc=0x10  addr=0x0000  qty=0x0100  whitelist=0x0000-0x00FF");
    $display("    [FLOW ]  last_addr=0x00FF == whitelist_end=0x00FF -> IDLE (exactly in range)");
    send_and_capture(8'h10, 16'h0000, 16'h0100);
    check_no_alert("T9 Multi-write exact boundary no alert", "fc=0x10 addr=0x0000 qty=0x0100");

    // -----------------------------------------------------------------------
    // T10: Multi-write one past end — FC=0x10, addr=0x0000, qty=0x0101
    //      last_addr = 0x0000 + 0x0101 - 1 = 0x0100 > 0x00FF -> CMD injection
    // -----------------------------------------------------------------------
    $display("");
    $display("=== T10: Multi-write FC=0x10 addr=0x0000 qty=0x0101 (one past end) -> CMD injection ===");
    $display("    [INPUT]  fc=0x10  addr=0x0000  qty=0x0101  whitelist=0x0000-0x00FF");
    $display("    [FLOW ]  last_addr=0x0100 > 0x00FF -> LOG_ALERT -> IDLE");
    send_and_capture(8'h10, 16'h0000, 16'h0101);
    check_attack("T10 FC=0x10 addr=0x0000 qty=0x0101 one-past-end CMD injection",
                 "fc=0x10 addr=0x0000 qty=0x0101",
                 1'b0, 1'b1);

    // -----------------------------------------------------------------------
    // T11: Multi-write qty=0 (malformed) — FC=0x0F, addr=0x0050, qty=0x0000
    //      qty=0 is illegal per Modbus spec; treated as CMD injection
    // -----------------------------------------------------------------------
    $display("");
    $display("=== T11: Multi-write FC=0x0F addr=0x0050 qty=0x0000 (malformed qty=0) -> CMD injection ===");
    $display("    [INPUT]  fc=0x0f  addr=0x0050  qty=0x0000  whitelist=0x0000-0x00FF");
    $display("    [FLOW ]  qty=0 is illegal per Modbus spec -> LOG_ALERT -> IDLE");
    send_and_capture(8'h0F, 16'h0050, 16'h0000);
    check_attack("T11 FC=0x0F qty=0 malformed CMD injection",
                 "fc=0x0f addr=0x0050 qty=0x0000",
                 1'b0, 1'b1);

    // -----------------------------------------------------------------------
    // T12: Single-write at exact upper boundary — FC=0x06, addr=0x00FF
    //      addr == whitelist_end -> no alert
    // -----------------------------------------------------------------------
    $display("");
    $display("=== T12: Single-write FC=0x06 addr=0x00FF (upper boundary) -> no alert ===");
    $display("    [INPUT]  fc=0x06  addr=0x00ff  val=0x1234  whitelist=0x0000-0x00FF");
    $display("    [FLOW ]  addr=0x00FF == whitelist_end=0x00FF -> IDLE (boundary inclusive)");
    send_and_capture(8'h06, 16'h00FF, 16'h1234);
    check_no_alert("T12 Single-write upper boundary no alert", "fc=0x06 addr=0x00ff val=0x1234");

    // -----------------------------------------------------------------------
    // T13: Single-write at exact lower boundary — FC=0x06, addr=0x0000
    //      addr == whitelist_start -> no alert
    // -----------------------------------------------------------------------
    $display("");
    $display("=== T13: Single-write FC=0x06 addr=0x0000 (lower boundary) -> no alert ===");
    $display("    [INPUT]  fc=0x06  addr=0x0000  val=0x0001  whitelist=0x0000-0x00FF");
    $display("    [FLOW ]  addr=0x0000 == whitelist_start=0x0000 -> IDLE (boundary inclusive)");
    send_and_capture(8'h06, 16'h0000, 16'h0001);
    check_no_alert("T13 Single-write lower boundary no alert", "fc=0x06 addr=0x0000 val=0x0001");

    // -----------------------------------------------------------------------
    // T14: Single-write one above end — FC=0x06, addr=0x0100 -> CMD injection
    //      addr = 0x0100 > 0x00FF
    // -----------------------------------------------------------------------
    $display("");
    $display("=== T14: Single-write FC=0x06 addr=0x0100 (one above end) -> CMD injection ===");
    $display("    [INPUT]  fc=0x06  addr=0x0100  val=0x0001  whitelist=0x0000-0x00FF");
    $display("    [FLOW ]  addr=0x0100 > whitelist_end=0x00FF -> LOG_ALERT -> IDLE");
    send_and_capture(8'h06, 16'h0100, 16'h0001);
    check_attack("T14 FC=0x06 addr=0x0100 one-above-end CMD injection",
                 "fc=0x06 addr=0x0100 val=0x0001",
                 1'b0, 1'b1);

    // -----------------------------------------------------------------------
    // T15: Race / latch test
    //      frame_valid asserted with FC=0xAA; on the very next cycle, live
    //      inputs are changed to FC=0x03. FSM must alert on the latched 0xAA.
    // -----------------------------------------------------------------------
    $display("");
    $display("=== T15: Race/latch test -> FSM must use latched FC=0xAA, not new FC=0x03 ===");
    $display("    [INPUT]  fc=0xAA at frame_valid edge; fc changed to 0x03 one cycle later");
    $display("    [FLOW ]  FSM latches fc on frame_valid -> VALIDATE_FC sees r_fc=0xAA -> LOG_ALERT");
    got_alert = 0; got_fc_inj = 0; got_cmd_inj = 0; got_afc = 0;
    @(negedge clk);
    frame_valid = 1; function_code = 8'hAA;
    data_address = 16'h0050; data_value = 16'h0000;
    @(negedge clk);
    // Change live inputs — FSM must ignore these and use its latched copy
    frame_valid = 0; function_code = 8'h03;
    data_address = 16'h0010; data_value = 16'h0001;
    for (t = 0; t < 10; t = t + 1) begin
        @(posedge clk);
        if (alert_valid) begin
            got_alert  = 1; got_fc_inj = alert_fc_injection;
            got_cmd_inj = alert_cmd_injection; got_afc = alert_fc;
        end
    end
    check_attack("T15 Race/latch: alert fires on latched FC=0xAA",
                 "fc=0xaa at frame_valid then fc changed to 0x03",
                 1'b1, 1'b0);
    check_flow(got_afc, 8'hAA,
               "T15 alert_fc = latched 0xAA (not the new 0x03)",
               "fc=0xaa at frame_valid then fc changed to 0x03");

    // Settle back to IDLE
    for (t = 0; t < 10; t = t + 1) begin
        @(negedge clk);
        if (fsm_state == 3'd0) t = 99;
    end

    // -----------------------------------------------------------------------
    // Summary
    // -----------------------------------------------------------------------
    $display("");
    $display("=== modbus_fsm: %0d PASS,  %0d FAIL ===", pass, fail);
    $finish;
end

initial #50000 begin $display("TIMEOUT"); $finish; end

endmodule