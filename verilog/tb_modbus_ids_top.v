// =============================================================================
// tb_modbus_ids_top.v — Testbench for modbus_ids_top (simulation build)
//
// Instantiates modbus_ids_top directly.  soc_system and axi4_to_reg are
// commented out in the DUT, so we drive the Avalon-MM slave ports directly.
//
// The DUT generates its own power-on reset (por_reset_n) after 256 clock
// cycles.  The testbench waits for LEDR[8] (= por_reset_n) to go high
// before sending any frames.
//
// LEDR mapping (from modbus_ids_top):
//   LEDR[0] = latch_alert_any      LEDR[1] = latch_alert_fc
//   LEDR[2] = latch_alert_cmd      LEDR[3] = parse_error
//   LEDR[4] = frame_done & is_modbus
//   LEDR[5] = alert_valid          LEDR[6] = frame_active
//   LEDR[7] = bridge_ready         LEDR[8] = por_reset_n
//
// Each test prints:
//   [TCxx]  description
//     expected: <signals>
//     actual:   <signals>
//     [PASS] or [FAIL]
//
// 34 test cases:
//   TC01-TC04  Read FCs (01-04) — no alert
//   TC05-TC08  Write FCs (05,06,0F,10) at whitelisted addresses — no alert
//   TC09-TC12  Write FCs outside whitelist — CMD injection alert
//   TC13-TC17  Unknown FCs — FC injection alert
//   TC18-TC21  Non-Modbus frames — parse_error, no alert
//   TC22-TC23  Alert latch persistence and SW[0] clear
//   TC24-TC25  STATUS / ALERT_STATUS register reads
//   TC26-TC28  Whitelist reconfiguration
//   TC29-TC30  Back-to-back frames
//   TC31-TC34  Multi-write overflow, qty=0, DET_CYCLES, recovery
// =============================================================================
`timescale 1ns/1ps

module tb_modbus_ids_top;

// -------------------------------------------------------------------------
// Clock
// -------------------------------------------------------------------------
reg clk;

// -------------------------------------------------------------------------
// Avalon-MM slave interface (drives DUT avs_* ports directly)
// -------------------------------------------------------------------------
reg        avs_write;
reg        avs_read;
reg [2:0]  avs_address;
reg [31:0] avs_writedata;
wire [31:0] avs_readdata;

// -------------------------------------------------------------------------
// Board I/O
// -------------------------------------------------------------------------
reg  [9:0] SW;
wire [9:0] LEDR;
wire [6:0] HEX0, HEX1, HEX2, HEX3, HEX4, HEX5;

// -------------------------------------------------------------------------
// DUT
// -------------------------------------------------------------------------
modbus_ids_top dut (
    .CLOCK_50    (clk),
    .avs_write   (avs_write),
    .avs_read    (avs_read),
    .avs_address (avs_address),
    .avs_writedata (avs_writedata),
    .avs_readdata  (avs_readdata),
    .LEDR  (LEDR),
    .HEX0  (HEX0), .HEX1 (HEX1), .HEX2 (HEX2),
    .HEX3  (HEX3), .HEX4 (HEX4), .HEX5 (HEX5),
    .SW    (SW)
);

// -------------------------------------------------------------------------
// Hierarchical probes into DUT internals
// -------------------------------------------------------------------------
wire        probe_is_modbus   = dut.is_modbus;
wire        probe_parse_error = dut.parse_error;
wire        probe_frame_done  = dut.frame_done;
wire        probe_alert_valid = dut.alert_valid;
wire [7:0]  probe_fc          = dut.function_code;
wire [15:0] probe_addr        = dut.data_address;
wire [2:0]  probe_fsm_state   = dut.fsm_state;

// -------------------------------------------------------------------------
// Clock: 50 MHz (20 ns period)
// -------------------------------------------------------------------------
initial clk = 0;
always  #10 clk = ~clk;

// -------------------------------------------------------------------------
// Frame buffer
// -------------------------------------------------------------------------
reg [7:0] frame[0:79];

// -------------------------------------------------------------------------
// Pass / fail counters
// -------------------------------------------------------------------------
integer pass_count, fail_count;

// =========================================================================
// Stimulus tasks
// =========================================================================

// Build a valid Modbus/TCP/IPv4/Ethernet frame into frame[0..65]
task build_modbus_frame;
    input [7:0]  fc;
    input [15:0] addr, val;
    integer j;
    begin
        for (j = 0; j < 80; j = j + 1) frame[j] = 8'h00;
        frame[12] = 8'h08; frame[13] = 8'h00; // EtherType IPv4
        frame[23] = 8'h06;                     // IPv4 proto TCP
        frame[36] = 8'h01; frame[37] = 8'hF6; // TCP dst port 502
        frame[56] = 8'h00; frame[57] = 8'h00; // Modbus proto ID 0x0000
        frame[60] = 8'h01;                     // Unit ID
        frame[61] = fc;
        frame[62] = addr[15:8]; frame[63] = addr[7:0];
        frame[64] = val[15:8];  frame[65] = val[7:0];
    end
endtask

// Avalon-MM write
task avs_wr;
    input [2:0]  a;
    input [31:0] d;
    begin
        @(negedge clk);
        avs_write     = 1'b1;
        avs_read      = 1'b0;
        avs_address   = a;
        avs_writedata = d;
        @(posedge clk); #1;
        avs_write = 1'b0;
    end
endtask

// Avalon-MM read — result stable in avs_readdata after task returns
task avs_rd;
    input [2:0] a;
    begin
        @(negedge clk);
        avs_read    = 1'b1;
        avs_write   = 1'b0;
        avs_address = a;
        @(posedge clk); #1;
        avs_read = 1'b0;
        @(posedge clk); #1; // wait for registered readdata to settle
    end
endtask

// Send Start-Of-Frame: CTRL[0]=1 (frame_start, no data)
task do_sof;
    begin
        avs_wr(3'd0, 32'h1);
        @(posedge clk); #1;
    end
endtask

// Send one frame byte; eof_flag=1 asserts frame_end in CTRL
task hb;
    input [7:0] b;
    input       eof_flag;
    begin
        avs_wr(3'd1, {24'd0, b});
        avs_wr(3'd0, eof_flag ? 32'h6 : 32'h4);
        @(posedge clk); #1;
    end
endtask

// Send the 66-byte frame[] (bytes 0-65) through the bridge
task send_frame;
    integer k;
    begin
        do_sof();
        for (k = 0; k < 65; k = k + 1) hb(frame[k], 1'b0);
        hb(frame[65], 1'b1);
        repeat(20) @(posedge clk); #1;
    end
endtask

// Pulse SW[0] to clear the DUT alert latch
task clear_alert;
    begin
        @(negedge clk); SW = 1'b1;
        @(posedge clk); #1;
        SW = 1'b0;
        repeat(2) @(posedge clk); #1;
    end
endtask

// =========================================================================
// Expectation helper tasks — each one prints expected, actual, and PASS/FAIL
// =========================================================================

// Valid Modbus frame, no alert should fire
// (Uses dut.is_modbus directly because LEDR[4]=frame_done&is_modbus is a
//  1-cycle pulse, so it is 0 by the time we check 20 cycles after EOF.)
task expect_no_alert;
    begin
        $display("    expected: is_modbus=1  alert_any=0");
        $display("    actual:   is_modbus=%b  alert_any=%b", dut.is_modbus, LEDR[0]);
        if (dut.is_modbus && !LEDR[0]) begin
            $display("    [PASS]");
            pass_count = pass_count + 1;
        end else begin
            $display("    [FAIL] ***");
            fail_count = fail_count + 1;
        end
    end
endtask

// Write to out-of-range address — expect CMD injection alert
task expect_cmd_injection;
    begin
        $display("    expected: alert_any=1  fc_inj=0  cmd_inj=1");
        $display("    actual:   alert_any=%b  fc_inj=%b  cmd_inj=%b",
                 LEDR[0], LEDR[1], LEDR[2]);
        if (LEDR[0] && !LEDR[1] && LEDR[2]) begin
            $display("    [PASS]");
            pass_count = pass_count + 1;
        end else begin
            $display("    [FAIL] ***");
            fail_count = fail_count + 1;
        end
    end
endtask

// Unknown function code — expect FC injection alert (no specific FC check)
task expect_fc_injection;
    begin
        $display("    expected: alert_any=1  fc_inj=1  cmd_inj=0");
        $display("    actual:   alert_any=%b  fc_inj=%b  cmd_inj=%b",
                 LEDR[0], LEDR[1], LEDR[2]);
        if (LEDR[0] && LEDR[1] && !LEDR[2]) begin
            $display("    [PASS]");
            pass_count = pass_count + 1;
        end else begin
            $display("    [FAIL] ***");
            fail_count = fail_count + 1;
        end
    end
endtask

// FC injection with specific latched function code value
task expect_fc_injection_with_code;
    input [7:0] exp_fc;
    begin
        $display("    expected: alert_any=1  fc_inj=1  cmd_inj=0  latched_fc=0x%02h",
                 exp_fc);
        $display("    actual:   alert_any=%b  fc_inj=%b  cmd_inj=%b  latched_fc=0x%02h",
                 LEDR[0], LEDR[1], LEDR[2], dut.latch_alert_fc_code);
        if (LEDR[0] && LEDR[1] && !LEDR[2] && (dut.latch_alert_fc_code === exp_fc)) begin
            $display("    [PASS]");
            pass_count = pass_count + 1;
        end else begin
            $display("    [FAIL] ***");
            fail_count = fail_count + 1;
        end
    end
endtask

// Non-Modbus frame — parse error, no alert
task expect_parse_error;
    begin
        $display("    expected: is_modbus=0  parse_err=1  alert_any=0");
        $display("    actual:   is_modbus=%b  parse_err=%b  alert_any=%b",
                 dut.is_modbus, LEDR[3], LEDR[0]);
        if (!dut.is_modbus && LEDR[3] && !LEDR[0]) begin
            $display("    [PASS]");
            pass_count = pass_count + 1;
        end else begin
            $display("    [FAIL] ***");
            fail_count = fail_count + 1;
        end
    end
endtask

// Alert latch persists (after a follow-up legitimate frame)
task expect_alert_persists;
    begin
        $display("    expected: alert_any=1 (latch persists)");
        $display("    actual:   alert_any=%b", LEDR[0]);
        if (LEDR[0]) begin
            $display("    [PASS]");
            pass_count = pass_count + 1;
        end else begin
            $display("    [FAIL] ***");
            fail_count = fail_count + 1;
        end
    end
endtask

// Alert latch cleared by SW[0]
task expect_alert_cleared;
    begin
        $display("    expected: alert_any=0 (after SW[0] clear)");
        $display("    actual:   alert_any=%b", LEDR[0]);
        if (!LEDR[0]) begin
            $display("    [PASS]");
            pass_count = pass_count + 1;
        end else begin
            $display("    [FAIL] ***");
            fail_count = fail_count + 1;
        end
    end
endtask

// STATUS register read — bridge_ready bit set
task expect_status_ready;
    begin
        $display("    expected: STATUS[0] (bridge_ready) = 1");
        $display("    actual:   STATUS = 0x%08h  bit0 = %b",
                 avs_readdata, avs_readdata[0]);
        if (avs_readdata[0] === 1'b1) begin
            $display("    [PASS]");
            pass_count = pass_count + 1;
        end else begin
            $display("    [FAIL] ***");
            fail_count = fail_count + 1;
        end
    end
endtask

// ALERT_STATUS readback — pending + cmd_inj bits set
task expect_alert_status_cmd;
    begin
        $display("    expected: ALERT_STATUS[0]=1 (pending), [2]=1 (cmd_inj)");
        $display("    actual:   ALERT_STATUS = 0x%08h  bit0=%b  bit2=%b",
                 avs_readdata, avs_readdata[0], avs_readdata[2]);
        if (avs_readdata[0] && avs_readdata[2]) begin
            $display("    [PASS]");
            pass_count = pass_count + 1;
        end else begin
            $display("    [FAIL] ***");
            fail_count = fail_count + 1;
        end
    end
endtask

// DET_CYCLES counter within an expected range
task expect_det_cycles_range;
    input [15:0] lo, hi;
    begin
        $display("    expected: DET_CYCLES in range %0d..%0d cycles", lo, hi);
        $display("    actual:   DET_CYCLES = %0d cycles", avs_readdata[15:0]);
        if (avs_readdata[15:0] >= lo && avs_readdata[15:0] <= hi) begin
            $display("    [PASS]");
            pass_count = pass_count + 1;
        end else begin
            $display("    [FAIL] ***");
            fail_count = fail_count + 1;
        end
    end
endtask

// After parse-error frame followed by valid Modbus — recovery
task expect_recover_to_modbus;
    begin
        $display("    expected: is_modbus=1  parse_err=0 (cleared)  alert_any=0");
        $display("    actual:   is_modbus=%b  parse_err=%b  alert_any=%b",
                 dut.is_modbus, LEDR[3], LEDR[0]);
        if (dut.is_modbus && !LEDR[3] && !LEDR[0]) begin
            $display("    [PASS]");
            pass_count = pass_count + 1;
        end else begin
            $display("    [FAIL] ***");
            fail_count = fail_count + 1;
        end
    end
endtask

// =========================================================================
// Main test sequence
// =========================================================================
initial begin
    $dumpfile("tb_modbus_ids_top.vcd");
    $dumpvars(0, tb_modbus_ids_top);

    pass_count   = 0;
    fail_count   = 0;
    avs_write    = 1'b0;
    avs_read     = 1'b0;
    avs_address  = 3'd0;
    avs_writedata = 32'd0;
    SW           = 1'b0;

    // Wait for DUT power-on reset (LEDR[8] = por_reset_n goes high)
    $display("Waiting for power-on reset...");
    @(posedge LEDR[8]);
    repeat(5) @(posedge clk); #1;
    $display("POR complete -- starting tests.\n");

    // Configure whitelist: 0x0000 - 0x00FF
    avs_wr(3'd3, {16'h00FF, 16'h0000});
    repeat(2) @(posedge clk);

    // ------------------------------------------------------------------
    // TC01-TC04: Read FCs — no address check, no alert
    // ------------------------------------------------------------------

    $display("\n[TC01] FC=03 Read Holding Registers addr=0x0010");
    build_modbus_frame(8'h03, 16'h0010, 16'h0001);
    send_frame();
    expect_no_alert();

    $display("\n[TC02] FC=01 Read Coils addr=0x0050");
    build_modbus_frame(8'h01, 16'h0050, 16'h0001);
    send_frame();
    expect_no_alert();

    $display("\n[TC03] FC=02 Read Discrete Inputs addr=0x00FF");
    build_modbus_frame(8'h02, 16'h00FF, 16'h0001);
    send_frame();
    expect_no_alert();

    $display("\n[TC04] FC=04 Read Input Registers addr=0x0000");
    build_modbus_frame(8'h04, 16'h0000, 16'h0001);
    send_frame();
    expect_no_alert();

    // ------------------------------------------------------------------
    // TC05-TC08: Write FCs at whitelisted addresses — no alert
    // ------------------------------------------------------------------

    $display("\n[TC05] FC=06 Write Single Register addr=0x0010 (whitelisted)");
    build_modbus_frame(8'h06, 16'h0010, 16'h1234);
    send_frame();
    expect_no_alert();

    $display("\n[TC06] FC=05 Write Single Coil addr=0x00A0 (whitelisted)");
    build_modbus_frame(8'h05, 16'h00A0, 16'hFF00);
    send_frame();
    expect_no_alert();

    $display("\n[TC07] FC=0F Write Multiple Coils addr=0x0000 qty=1 (boundary low)");
    build_modbus_frame(8'h0F, 16'h0000, 16'h0001);
    send_frame();
    expect_no_alert();

    $display("\n[TC08] FC=10 Write Multiple Registers addr=0x00FF qty=1 (exact boundary)");
    build_modbus_frame(8'h10, 16'h00FF, 16'h0001);
    send_frame();
    expect_no_alert();

    // ------------------------------------------------------------------
    // TC09-TC12: Write FCs outside whitelist — CMD injection alert
    // ------------------------------------------------------------------

    $display("\n[TC09] FC=06 Write addr=0x0100 (1 above whitelist end)");
    build_modbus_frame(8'h06, 16'h0100, 16'h0001);
    send_frame();
    expect_cmd_injection();
    clear_alert();

    $display("\n[TC10] FC=05 Write addr=0xFFFF (far above whitelist)");
    build_modbus_frame(8'h05, 16'hFFFF, 16'hFF00);
    send_frame();
    expect_cmd_injection();
    clear_alert();

    $display("\n[TC11] FC=10 Write Multiple Regs addr=0x0200");
    build_modbus_frame(8'h10, 16'h0200, 16'h0005);
    send_frame();
    expect_cmd_injection();
    clear_alert();

    $display("\n[TC12] FC=0F Write Multiple Coils addr=0x1000");
    build_modbus_frame(8'h0F, 16'h1000, 16'h0001);
    send_frame();
    expect_cmd_injection();
    clear_alert();

    // ------------------------------------------------------------------
    // TC13-TC17: Unknown / illegal FCs — FC injection alert
    // ------------------------------------------------------------------

    $display("\n[TC13] FC=0xAA unknown (latched fc check)");
    build_modbus_frame(8'hAA, 16'h0010, 16'h0000);
    send_frame();
    expect_fc_injection_with_code(8'hAA);
    clear_alert();

    $display("\n[TC14] FC=0x99 unknown");
    build_modbus_frame(8'h99, 16'h0010, 16'h0000);
    send_frame();
    expect_fc_injection();
    clear_alert();

    $display("\n[TC15] FC=0x42 reserved/unknown (not whitelisted)");
    build_modbus_frame(8'h42, 16'h0010, 16'h0000);
    send_frame();
    expect_fc_injection();
    clear_alert();

    $display("\n[TC16] FC=0xFF unknown");
    build_modbus_frame(8'hFF, 16'h0050, 16'h0000);
    send_frame();
    expect_fc_injection();
    clear_alert();

    $display("\n[TC17] FC=0x11 Report Server ID (not whitelisted)");
    build_modbus_frame(8'h11, 16'h0000, 16'h0000);
    send_frame();
    expect_fc_injection();
    clear_alert();

    // ------------------------------------------------------------------
    // TC18-TC21: Non-Modbus frames — parse_error, no alert
    // ------------------------------------------------------------------

    $display("\n[TC18] ARP frame EtherType=0x0806");
    build_modbus_frame(8'h03, 16'h0010, 16'h0001);
    frame[12] = 8'h08; frame[13] = 8'h06;
    send_frame();
    expect_parse_error();

    $display("\n[TC19] UDP frame IPv4 proto=0x11");
    build_modbus_frame(8'h03, 16'h0010, 16'h0001);
    frame[23] = 8'h11;
    send_frame();
    expect_parse_error();

    $display("\n[TC20] TCP dst port=80 (not 502)");
    build_modbus_frame(8'h03, 16'h0010, 16'h0001);
    frame[36] = 8'h00; frame[37] = 8'h50;
    send_frame();
    expect_parse_error();

    $display("\n[TC21] Modbus Protocol ID=0x0001 (invalid)");
    build_modbus_frame(8'h03, 16'h0010, 16'h0001);
    frame[56] = 8'h00; frame[57] = 8'h01;
    send_frame();
    expect_parse_error();

    // ------------------------------------------------------------------
    // TC22-TC23: Alert latch behavior
    // ------------------------------------------------------------------

    $display("\n[TC22] Alert latch persists across a subsequent valid frame");
    build_modbus_frame(8'h06, 16'h0200, 16'h0001); // CMD injection
    send_frame();
    repeat(5) @(posedge clk);
    build_modbus_frame(8'h03, 16'h0010, 16'h0001); // valid read
    send_frame();
    expect_alert_persists();
    clear_alert();

    $display("\n[TC23] SW[0] clears alert latch");
    build_modbus_frame(8'h06, 16'h0300, 16'h0001); // CMD injection
    send_frame();
    repeat(3) @(posedge clk);
    clear_alert();
    expect_alert_cleared();

    // ------------------------------------------------------------------
    // TC24-TC25: Register reads
    // ------------------------------------------------------------------

    $display("\n[TC24] STATUS register read when idle");
    avs_rd(3'd2);
    expect_status_ready();

    $display("\n[TC25] ALERT_STATUS register after CMD injection");
    build_modbus_frame(8'h06, 16'h0300, 16'h0001);
    send_frame();
    avs_rd(3'd4);
    expect_alert_status_cmd();
    avs_wr(3'd5, 32'h1);
    clear_alert();
    repeat(2) @(posedge clk);

    // ------------------------------------------------------------------
    // TC26-TC28: Whitelist reconfiguration
    // ------------------------------------------------------------------

    $display("\n[TC26] Reconfigure whitelist to 0x0100-0x01FF; FC=06 addr=0x0150");
    avs_wr(3'd3, {16'h01FF, 16'h0100});
    repeat(2) @(posedge clk);
    build_modbus_frame(8'h06, 16'h0150, 16'h0001);
    send_frame();
    expect_no_alert();

    $display("\n[TC27] Whitelist 0x0100-0x01FF; FC=06 addr=0x00FF (below start)");
    build_modbus_frame(8'h06, 16'h00FF, 16'h0001);
    send_frame();
    expect_cmd_injection();
    clear_alert();

    $display("\n[TC28] Restore whitelist 0x0000-0x00FF; FC=06 addr=0x00FF (boundary)");
    avs_wr(3'd3, {16'h00FF, 16'h0000});
    repeat(2) @(posedge clk);
    build_modbus_frame(8'h06, 16'h00FF, 16'h0001);
    send_frame();
    expect_no_alert();

    // ------------------------------------------------------------------
    // TC29-TC30: Back-to-back frames
    // ------------------------------------------------------------------

    $display("\n[TC29] Back-to-back FC=03 frames");
    build_modbus_frame(8'h03, 16'h0001, 16'h0001);
    send_frame();
    build_modbus_frame(8'h03, 16'h0002, 16'h0001);
    send_frame();
    expect_no_alert();

    $display("\n[TC30] Back-to-back: FC=03 valid then FC=06 addr=0x0500 (CMD inj)");
    build_modbus_frame(8'h03, 16'h0010, 16'h0001);
    send_frame();
    build_modbus_frame(8'h06, 16'h0500, 16'h0001);
    send_frame();
    expect_cmd_injection();
    clear_alert();

    // ------------------------------------------------------------------
    // TC31-TC34: Additional validation (overflow, qty=0, det counter)
    // ------------------------------------------------------------------

    $display("\n[TC31] FC=0F Multi Coils addr=0x00FE qty=0x0010 (overflow)");
    build_modbus_frame(8'h0F, 16'h00FE, 16'h0010);
    send_frame();
    expect_cmd_injection();
    clear_alert();

    $display("\n[TC32] FC=10 Multi Regs addr=0x0050 qty=0x0000 (malformed)");
    build_modbus_frame(8'h10, 16'h0050, 16'h0000);
    send_frame();
    expect_cmd_injection();
    clear_alert();

    $display("\n[TC33] DET_CYCLES counter after CMD injection");
    build_modbus_frame(8'h06, 16'h0300, 16'h0001);
    send_frame();
    avs_rd(3'd6);
    expect_det_cycles_range(16'd1, 16'd19);
    avs_wr(3'd5, 32'h1);
    clear_alert();

    $display("\n[TC34] Parse-error frame followed by valid Modbus (recovery)");
    build_modbus_frame(8'h03, 16'h0010, 16'h0001);
    frame[12] = 8'h08; frame[13] = 8'h06; // ARP -> parse_error
    send_frame();
    build_modbus_frame(8'h06, 16'h0050, 16'h0001); // valid write
    send_frame();
    expect_recover_to_modbus();

    // ------------------------------------------------------------------
    // Summary
    // ------------------------------------------------------------------
    $display("\n============================================");
    $display("  Results: %0d PASS,  %0d FAIL  (of %0d)",
             pass_count, fail_count, pass_count + fail_count);
    $display("============================================");
    if (fail_count == 0)
        $display("  ALL TESTS PASSED");
    else
        $display("  %0d TEST(S) FAILED -- review output above", fail_count);
    $finish;
end

// Watchdog
initial begin
    #20_000_000;
    $display("TIMEOUT -- simulation exceeded budget");
    $finish;
end

endmodule
