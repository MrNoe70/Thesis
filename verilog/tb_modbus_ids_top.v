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
// 30 test cases:
//   TC01-TC04  Read FCs (01-04) — no alert
//   TC05-TC08  Write FCs (05,06,0F,10) at whitelisted addresses — no alert
//   TC09-TC12  Write FCs outside whitelist — CMD injection alert
//   TC13-TC17  Unknown FCs — FC injection alert
//   TC18-TC21  Non-Modbus frames — parse_error, no alert
//   TC22-TC23  Alert latch persistence and SW[0] clear
//   TC24-TC25  STATUS / ALERT_STATUS register reads
//   TC26-TC28  Whitelist reconfiguration
//   TC29-TC30  Back-to-back frames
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
reg  [0:0] SW;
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
// Tasks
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

// Print PASS / FAIL and update counters
task check;
    input condition;
    begin
        if (condition) begin
            $display("  --> PASS");
            pass_count = pass_count + 1;
        end else begin
            $display("  --> FAIL ***");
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

    // Wait for DUT power-on reset to complete (LEDR[8] = por_reset_n goes high)
    $display("Waiting for power-on reset...");
    @(posedge LEDR[8]);
    repeat(5) @(posedge clk); #1;
    $display("POR complete — starting tests.\n");

    // Configure whitelist: 0x0000 - 0x00FF
    avs_wr(3'd3, {16'h00FF, 16'h0000});
    repeat(2) @(posedge clk);

    // ------------------------------------------------------------------
    // TC01-TC04: Read FCs — no address check, no alert
    // ------------------------------------------------------------------

    $display("[TC01] FC=03 Read Holding Registers addr=0x0010 (expect: no alert)");
    build_modbus_frame(8'h03, 16'h0010, 16'h0001);
    send_frame();
    $display("  LEDR[4](is_modbus)=%b  LEDR[0](alert_any)=%b", LEDR[4], LEDR[0]);
    check(LEDR[4] && !LEDR[0]);

    $display("\n[TC02] FC=01 Read Coils addr=0x0050 (expect: no alert)");
    build_modbus_frame(8'h01, 16'h0050, 16'h0001);
    send_frame();
    $display("  LEDR[4]=%b  LEDR[0]=%b", LEDR[4], LEDR[0]);
    check(LEDR[4] && !LEDR[0]);

    $display("\n[TC03] FC=02 Read Discrete Inputs addr=0x00FF (expect: no alert)");
    build_modbus_frame(8'h02, 16'h00FF, 16'h0001);
    send_frame();
    $display("  LEDR[4]=%b  LEDR[0]=%b", LEDR[4], LEDR[0]);
    check(LEDR[4] && !LEDR[0]);

    $display("\n[TC04] FC=04 Read Input Registers addr=0x0000 (expect: no alert)");
    build_modbus_frame(8'h04, 16'h0000, 16'h0001);
    send_frame();
    $display("  LEDR[4]=%b  LEDR[0]=%b", LEDR[4], LEDR[0]);
    check(LEDR[4] && !LEDR[0]);

    // ------------------------------------------------------------------
    // TC05-TC08: Write FCs at whitelisted addresses — no alert
    // ------------------------------------------------------------------

    $display("\n[TC05] FC=06 Write Single Register addr=0x0010 (whitelisted, expect: no alert)");
    build_modbus_frame(8'h06, 16'h0010, 16'h1234);
    send_frame();
    $display("  LEDR[4]=%b  LEDR[0]=%b", LEDR[4], LEDR[0]);
    check(LEDR[4] && !LEDR[0]);

    $display("\n[TC06] FC=05 Write Single Coil addr=0x00A0 (whitelisted, expect: no alert)");
    build_modbus_frame(8'h05, 16'h00A0, 16'hFF00);
    send_frame();
    $display("  LEDR[4]=%b  LEDR[0]=%b", LEDR[4], LEDR[0]);
    check(LEDR[4] && !LEDR[0]);

    $display("\n[TC07] FC=0F Write Multiple Coils addr=0x0000 (boundary low, expect: no alert)");
    build_modbus_frame(8'h0F, 16'h0000, 16'h0001);
    send_frame();
    $display("  LEDR[4]=%b  LEDR[0]=%b", LEDR[4], LEDR[0]);
    check(LEDR[4] && !LEDR[0]);

    $display("\n[TC08] FC=10 Write Multiple Registers addr=0x00FF (boundary high, expect: no alert)");
    build_modbus_frame(8'h10, 16'h00FF, 16'h0005);
    send_frame();
    $display("  LEDR[4]=%b  LEDR[0]=%b", LEDR[4], LEDR[0]);
    check(LEDR[4] && !LEDR[0]);

    // ------------------------------------------------------------------
    // TC09-TC12: Write FCs outside whitelist — CMD injection alert
    // ------------------------------------------------------------------

    $display("\n[TC09] FC=06 Write addr=0x0100 (1 above whitelist end, expect: CMD injection)");
    build_modbus_frame(8'h06, 16'h0100, 16'h0001);
    send_frame();
    $display("  LEDR[0](any)=%b  LEDR[1](fc_inj)=%b  LEDR[2](cmd_inj)=%b",
             LEDR[0], LEDR[1], LEDR[2]);
    check(LEDR[0] && !LEDR[1] && LEDR[2]);
    clear_alert();

    $display("\n[TC10] FC=05 Write addr=0xFFFF (far above whitelist, expect: CMD injection)");
    build_modbus_frame(8'h05, 16'hFFFF, 16'hFF00);
    send_frame();
    $display("  LEDR[0]=%b  LEDR[1]=%b  LEDR[2]=%b", LEDR[0], LEDR[1], LEDR[2]);
    check(LEDR[0] && !LEDR[1] && LEDR[2]);
    clear_alert();

    $display("\n[TC11] FC=10 Write Multiple Regs addr=0x0200 (expect: CMD injection)");
    build_modbus_frame(8'h10, 16'h0200, 16'h0005);
    send_frame();
    $display("  LEDR[0]=%b  LEDR[1]=%b  LEDR[2]=%b", LEDR[0], LEDR[1], LEDR[2]);
    check(LEDR[0] && !LEDR[1] && LEDR[2]);
    clear_alert();

    $display("\n[TC12] FC=0F Write Multiple Coils addr=0x1000 (expect: CMD injection)");
    build_modbus_frame(8'h0F, 16'h1000, 16'h0001);
    send_frame();
    $display("  LEDR[0]=%b  LEDR[1]=%b  LEDR[2]=%b", LEDR[0], LEDR[1], LEDR[2]);
    check(LEDR[0] && !LEDR[1] && LEDR[2]);
    clear_alert();

    // ------------------------------------------------------------------
    // TC13-TC17: Unknown / illegal FCs — FC injection alert
    // ------------------------------------------------------------------

    $display("\n[TC13] FC=0xAA unknown (expect: FC injection, HEX1:HEX0 = 0xAA)");
    build_modbus_frame(8'hAA, 16'h0010, 16'h0000);
    send_frame();
    $display("  LEDR[0]=%b  LEDR[1](fc_inj)=%b  LEDR[2]=%b  fc_latch=%02h",
             LEDR[0], LEDR[1], LEDR[2], dut.latch_alert_fc_code);
    check(LEDR[0] && LEDR[1] && !LEDR[2] && dut.latch_alert_fc_code == 8'hAA);
    clear_alert();

    $display("\n[TC14] FC=0x99 unknown (expect: FC injection)");
    build_modbus_frame(8'h99, 16'h0010, 16'h0000);
    send_frame();
    $display("  LEDR[0]=%b  LEDR[1]=%b  LEDR[2]=%b", LEDR[0], LEDR[1], LEDR[2]);
    check(LEDR[0] && LEDR[1] && !LEDR[2]);
    clear_alert();

    $display("\n[TC15] FC=0x07 (not in whitelist, expect: FC injection)");
    build_modbus_frame(8'h07, 16'h0010, 16'h0000);
    send_frame();
    $display("  LEDR[0]=%b  LEDR[1]=%b  LEDR[2]=%b", LEDR[0], LEDR[1], LEDR[2]);
    check(LEDR[0] && LEDR[1] && !LEDR[2]);
    clear_alert();

    $display("\n[TC16] FC=0xFF unknown (expect: FC injection)");
    build_modbus_frame(8'hFF, 16'h0050, 16'h0000);
    send_frame();
    $display("  LEDR[0]=%b  LEDR[1]=%b  LEDR[2]=%b", LEDR[0], LEDR[1], LEDR[2]);
    check(LEDR[0] && LEDR[1] && !LEDR[2]);
    clear_alert();

    $display("\n[TC17] FC=0x11 Report Server ID (not whitelisted, expect: FC injection)");
    build_modbus_frame(8'h11, 16'h0000, 16'h0000);
    send_frame();
    $display("  LEDR[0]=%b  LEDR[1]=%b  LEDR[2]=%b", LEDR[0], LEDR[1], LEDR[2]);
    check(LEDR[0] && LEDR[1] && !LEDR[2]);
    clear_alert();

    // ------------------------------------------------------------------
    // TC18-TC21: Non-Modbus frames — parse_error, no alert
    // ------------------------------------------------------------------

    $display("\n[TC18] ARP frame EtherType=0x0806 (expect: parse_error=1, no alert)");
    build_modbus_frame(8'h03, 16'h0010, 16'h0001);
    frame[12] = 8'h08; frame[13] = 8'h06; // ARP
    send_frame();
    $display("  LEDR[4](is_modbus)=%b  LEDR[3](parse_err)=%b  LEDR[0](alert)=%b",
             LEDR[4], LEDR[3], LEDR[0]);
    check(!LEDR[4] && LEDR[3] && !LEDR[0]);

    $display("\n[TC19] UDP frame IPv4 proto=0x11 (expect: parse_error=1, no alert)");
    build_modbus_frame(8'h03, 16'h0010, 16'h0001);
    frame[23] = 8'h11; // UDP
    send_frame();
    $display("  LEDR[4]=%b  LEDR[3]=%b  LEDR[0]=%b", LEDR[4], LEDR[3], LEDR[0]);
    check(!LEDR[4] && LEDR[3] && !LEDR[0]);

    $display("\n[TC20] TCP dst port=80 (not 502, expect: parse_error=1)");
    build_modbus_frame(8'h03, 16'h0010, 16'h0001);
    frame[36] = 8'h00; frame[37] = 8'h50; // port 80
    send_frame();
    $display("  LEDR[4]=%b  LEDR[3]=%b  LEDR[0]=%b", LEDR[4], LEDR[3], LEDR[0]);
    check(!LEDR[4] && LEDR[3] && !LEDR[0]);

    $display("\n[TC21] Modbus Protocol ID=0x0001 (invalid, expect: parse_error=1)");
    build_modbus_frame(8'h03, 16'h0010, 16'h0001);
    frame[56] = 8'h00; frame[57] = 8'h01;
    send_frame();
    $display("  LEDR[4]=%b  LEDR[3]=%b  LEDR[0]=%b", LEDR[4], LEDR[3], LEDR[0]);
    check(!LEDR[4] && LEDR[3] && !LEDR[0]);

    // ------------------------------------------------------------------
    // TC22-TC23: Alert latch behavior
    // ------------------------------------------------------------------

    $display("\n[TC22] Alert latch persists after a subsequent valid frame (expect: still set)");
    build_modbus_frame(8'h06, 16'h0200, 16'h0001); // CMD injection
    send_frame();
    repeat(5) @(posedge clk);
    build_modbus_frame(8'h03, 16'h0010, 16'h0001); // valid read — no new alert
    send_frame();
    $display("  LEDR[0] after 2nd frame=%b (expect=1)", LEDR[0]);
    check(LEDR[0]);
    clear_alert();

    $display("\n[TC23] SW[0] clears alert latch");
    build_modbus_frame(8'h06, 16'h0300, 16'h0001); // CMD injection
    send_frame();
    repeat(3) @(posedge clk);
    $display("  Before clear: LEDR[0]=%b", LEDR[0]);
    clear_alert();
    $display("  After  clear: LEDR[0]=%b (expect=0)", LEDR[0]);
    check(!LEDR[0]);

    // ------------------------------------------------------------------
    // TC24-TC25: Register reads
    // ------------------------------------------------------------------

    $display("\n[TC24] STATUS register: bridge_ready=1 when idle");
    avs_rd(3'd2);
    $display("  STATUS=%08h  bit0(bridge_ready)=%b", avs_readdata, avs_readdata[0]);
    check(avs_readdata[0] == 1'b1);

    $display("\n[TC25] ALERT_STATUS register after CMD injection");
    build_modbus_frame(8'h06, 16'h0300, 16'h0001);
    send_frame();
    avs_rd(3'd4);
    $display("  ALERT_STATUS=%08h  bit0(pending)=%b  bit2(cmd_inj)=%b",
             avs_readdata, avs_readdata[0], avs_readdata[2]);
    check(avs_readdata[0] && avs_readdata[2]);
    avs_wr(3'd5, 32'h1); // ALERT_CLR
    clear_alert();
    repeat(2) @(posedge clk);

    // ------------------------------------------------------------------
    // TC26-TC28: Whitelist reconfiguration
    // ------------------------------------------------------------------

    $display("\n[TC26] Reconfigure whitelist to 0x0100-0x01FF; FC=06 addr=0x0150 (expect: no alert)");
    avs_wr(3'd3, {16'h01FF, 16'h0100});
    repeat(2) @(posedge clk);
    build_modbus_frame(8'h06, 16'h0150, 16'h0001);
    send_frame();
    $display("  LEDR[4]=%b  LEDR[0]=%b", LEDR[4], LEDR[0]);
    check(LEDR[4] && !LEDR[0]);

    $display("\n[TC27] Whitelist 0x0100-0x01FF; FC=06 addr=0x00FF (below start, CMD injection)");
    build_modbus_frame(8'h06, 16'h00FF, 16'h0001);
    send_frame();
    $display("  LEDR[0]=%b  LEDR[2](cmd_inj)=%b", LEDR[0], LEDR[2]);
    check(LEDR[0] && LEDR[2]);
    clear_alert();

    $display("\n[TC28] Restore whitelist 0x0000-0x00FF; FC=06 addr=0x00FF (boundary high, no alert)");
    avs_wr(3'd3, {16'h00FF, 16'h0000});
    repeat(2) @(posedge clk);
    build_modbus_frame(8'h06, 16'h00FF, 16'h0001);
    send_frame();
    $display("  LEDR[4]=%b  LEDR[0]=%b", LEDR[4], LEDR[0]);
    check(LEDR[4] && !LEDR[0]);

    // ------------------------------------------------------------------
    // TC29-TC30: Back-to-back frames
    // ------------------------------------------------------------------

    $display("\n[TC29] Back-to-back FC=03 frames (expect: is_modbus=1, no alerts)");
    build_modbus_frame(8'h03, 16'h0001, 16'h0001);
    send_frame();
    build_modbus_frame(8'h03, 16'h0002, 16'h0001);
    send_frame();
    $display("  LEDR[4]=%b  LEDR[0]=%b", LEDR[4], LEDR[0]);
    check(LEDR[4] && !LEDR[0]);

    $display("\n[TC30] Back-to-back: FC=03 valid then FC=06 addr=0x0500 (CMD injection)");
    build_modbus_frame(8'h03, 16'h0010, 16'h0001);
    send_frame();
    build_modbus_frame(8'h06, 16'h0500, 16'h0001); // unauthorized
    send_frame();
    $display("  LEDR[0]=%b  LEDR[2](cmd_inj)=%b", LEDR[0], LEDR[2]);
    check(LEDR[0] && LEDR[2]);
    clear_alert();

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
        $display("  %0d TEST(S) FAILED — review output above", fail_count);
    $finish;
end

// Watchdog
initial begin
    #20_000_000;
    $display("TIMEOUT — simulation exceeded budget");
    $finish;
end

endmodule
