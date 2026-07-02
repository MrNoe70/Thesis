// =============================================================================
// tb_ids_pipeline.v — Standalone Pipeline Wrapper Testbench
//
// Wraps and directly connects the three core IDS pipeline modules:
//
//   hps_bridge_rx  -->  eth_parser  -->  modbus_fsm
//         ^                                   |
//         |___________ alert feedback _________|
//
// No dependency on modbus_ids_top.v, soc_system.v, or axi4_to_reg.v.
// Compatible with ModelSim, Icarus Verilog, and Quartus Simulation.
//
// The Avalon-MM (avs_*) slave interface is driven by tasks that mimic the
// HPS C program write protocol defined in hps_bridge_rx.v:
//   1. Write WLIST  (addr 3) once to set whitelist range
//   2. Write CTRL   (addr 0) = 0x1  — Start-Of-Frame
//   3. Per byte: Write DATA (addr 1) = byte, then CTRL (addr 0) = 0x4
//   4. Last byte:   Write DATA, then CTRL = 0x6 (data_valid | frame_end)
//   5. Read ALERT_STATUS (addr 4) to inspect alerts
//   6. Write ALERT_CLR   (addr 5) to clear alert_pending
//
// 35 Test Cases:
//   TC01-TC04  Read FCs (01,02,03,04)           — no alert expected
//   TC05-TC08  Write FCs (05,06,0F,10), in-range — no alert expected
//   TC09-TC12  Write FCs, address out-of-range   — CMD injection alert
//   TC13-TC17  Unknown / illegal FCs             — FC injection alert
//   TC18-TC21  Non-Modbus frames                 — parse_error, no alert
//   TC22-TC23  Alert latch persistence and clear
//   TC24-TC25  STATUS / ALERT_STATUS register reads
//   TC26-TC28  Dynamic whitelist reconfiguration
//   TC29-TC30  Back-to-back frames
//   TC31-TC35  Inclusive address boundary conditions
// =============================================================================
`timescale 1ns/1ps

module tb_ids_pipeline;

// ---------------------------------------------------------------------------
// Clock and reset
// ---------------------------------------------------------------------------
reg clk;
reg rst_n;

// ---------------------------------------------------------------------------
// Avalon-MM slave interface drives hps_bridge_rx
// ---------------------------------------------------------------------------
reg         avs_write;
reg         avs_read;
reg  [2:0]  avs_address;
reg  [31:0] avs_writedata;
wire [31:0] avs_readdata;

// ---------------------------------------------------------------------------
// Pipeline interconnects (hps_bridge_rx outputs)
// ---------------------------------------------------------------------------
wire        rx_valid, rx_sof, rx_eof;
wire [7:0]  rx_data;
wire [15:0] whitelist_addr_start, whitelist_addr_end;
wire        bridge_ready, frame_active;

// eth_parser outputs
wire        frame_done, is_modbus, parse_error;
wire [7:0]  unit_id, function_code;
wire [15:0] data_address, data_value;

// modbus_fsm outputs (alert feedback loops back to hps_bridge_rx)
wire        alert_valid, alert_fc_injection, alert_cmd_injection;
wire [7:0]  alert_fc;
wire [15:0] alert_addr;
wire [2:0]  fsm_state;

// ===========================================================================
// DUT instantiations
// ===========================================================================

hps_bridge_rx u_bridge (
    .clk                  (clk),
    .rst_n                (rst_n),
    .avs_write            (avs_write),
    .avs_read             (avs_read),
    .avs_address          (avs_address),
    .avs_writedata        (avs_writedata),
    .avs_readdata         (avs_readdata),
    .rx_valid             (rx_valid),
    .rx_data              (rx_data),
    .rx_sof               (rx_sof),
    .rx_eof               (rx_eof),
    .whitelist_addr_start (whitelist_addr_start),
    .whitelist_addr_end   (whitelist_addr_end),
    .alert_valid          (alert_valid),
    .alert_fc_injection   (alert_fc_injection),
    .alert_cmd_injection  (alert_cmd_injection),
    .alert_fc             (alert_fc),
    .alert_addr           (alert_addr),
    .bridge_ready         (bridge_ready),
    .frame_active         (frame_active)
);

eth_parser u_parser (
    .clk           (clk),
    .rst_n         (rst_n),
    .rx_valid      (rx_valid),
    .rx_data       (rx_data),
    .rx_sof        (rx_sof),
    .rx_eof        (rx_eof),
    .frame_done    (frame_done),
    .is_modbus     (is_modbus),
    .unit_id       (unit_id),
    .function_code (function_code),
    .data_address  (data_address),
    .data_value    (data_value),
    .parse_error   (parse_error)
);

modbus_fsm u_fsm (
    .clk                  (clk),
    .rst_n                (rst_n),
    .frame_valid          (frame_done & is_modbus),
    .function_code        (function_code),
    .data_address         (data_address),
    .data_value           (data_value),
    .whitelist_addr_start (whitelist_addr_start),
    .whitelist_addr_end   (whitelist_addr_end),
    .alert_fc_injection   (alert_fc_injection),
    .alert_cmd_injection  (alert_cmd_injection),
    .alert_valid          (alert_valid),
    .alert_fc             (alert_fc),
    .alert_addr           (alert_addr),
    .fsm_state            (fsm_state)
);

// ---------------------------------------------------------------------------
// Clock: 50 MHz (20 ns period)
// ---------------------------------------------------------------------------
initial clk = 0;
always  #10 clk = ~clk;

// ---------------------------------------------------------------------------
// Frame buffer and pass/fail counters
// ---------------------------------------------------------------------------
reg [7:0]  frame [0:79];
integer    pass_count, fail_count;

// ---------------------------------------------------------------------------
// Testbench alert latch
// Captures the 1-cycle alert_valid pulse so tests can check it after
// send_frame() returns.  Cleared explicitly by clear_alert task.
// Using blocking assignments (= not <=) so the initial-block clear at
// posedge+1ps always overrides the always-block set at posedge.
// ---------------------------------------------------------------------------
reg        tb_alert_seen;
reg        tb_alert_fc_inj;
reg        tb_alert_cmd_inj;
reg [7:0]  tb_alert_fc_val;
reg [15:0] tb_alert_addr_val;

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        tb_alert_seen     = 1'b0;
        tb_alert_fc_inj   = 1'b0;
        tb_alert_cmd_inj  = 1'b0;
        tb_alert_fc_val   = 8'd0;
        tb_alert_addr_val = 16'd0;
    end else if (alert_valid) begin
        tb_alert_seen     = 1'b1;
        tb_alert_fc_inj   = alert_fc_injection;
        tb_alert_cmd_inj  = alert_cmd_injection;
        tb_alert_fc_val   = alert_fc;
        tb_alert_addr_val = alert_addr;
    end
end

// ===========================================================================
// Tasks
// ===========================================================================

// Build a valid Modbus/TCP/IPv4/Ethernet frame into frame[0..65].
// All other bytes (MAC, IP addresses, etc.) are left as 0x00.
task build_modbus_frame;
    input [7:0]  fc;
    input [15:0] addr, val;
    integer j;
    begin
        for (j = 0; j < 80; j = j + 1) frame[j] = 8'h00;
        frame[12] = 8'h08; frame[13] = 8'h00; // EtherType = 0x0800 (IPv4)
        frame[23] = 8'h06;                     // IPv4 Protocol = 0x06 (TCP)
        frame[36] = 8'h01; frame[37] = 8'hF6; // TCP dst port = 502
        frame[56] = 8'h00; frame[57] = 8'h00; // Modbus Protocol ID = 0x0000
        frame[60] = 8'h01;                     // Unit ID
        frame[61] = fc;
        frame[62] = addr[15:8]; frame[63] = addr[7:0];
        frame[64] = val[15:8];  frame[65] = val[7:0];
    end
endtask

// Avalon-MM write: asserts avs_write for one clock cycle.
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

// Avalon-MM read: avs_readdata is stable when task returns.
task avs_rd;
    input [2:0] a;
    begin
        @(negedge clk);
        avs_read    = 1'b1;
        avs_write   = 1'b0;
        avs_address = a;
        @(posedge clk); #1;
        avs_read = 1'b0;
        @(posedge clk); #1;
    end
endtask

// Send Start-Of-Frame: CTRL word, bit0 = frame_start.
task do_sof;
    begin
        avs_wr(3'd0, 32'h1);
        @(posedge clk); #1;
    end
endtask

// Send one byte. eof_flag=1 marks the last byte of the frame.
task hb;
    input [7:0] b;
    input       eof_flag;
    begin
        avs_wr(3'd1, {24'd0, b});                       // DATA register
        avs_wr(3'd0, eof_flag ? 32'h6 : 32'h4);        // CTRL: data_valid [+frame_end]
        @(posedge clk); #1;
    end
endtask

// Drive the complete 66-byte frame[] through hps_bridge_rx.
task send_frame;
    integer k;
    begin
        do_sof();
        for (k = 0; k < 65; k = k + 1) hb(frame[k], 1'b0);
        hb(frame[65], 1'b1);
        repeat(20) @(posedge clk); #1;   // wait for FSM to finish
    end
endtask

// Clear the testbench alert latch and hps_bridge_rx ALERT_STATUS register.
task clear_alert;
    begin
        @(posedge clk); #1;
        tb_alert_seen    = 1'b0;
        tb_alert_fc_inj  = 1'b0;
        tb_alert_cmd_inj = 1'b0;
        avs_wr(3'd5, 32'h1);            // ALERT_CLR register
        repeat(2) @(posedge clk); #1;
    end
endtask

// Print PASS or FAIL and update counters.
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

// ===========================================================================
// Main test sequence
// ===========================================================================
initial begin
    $dumpfile("tb_ids_pipeline.vcd");
    $dumpvars(0, tb_ids_pipeline);

    // Initialise signals
    pass_count    = 0;
    fail_count    = 0;
    avs_write     = 1'b0;
    avs_read      = 1'b0;
    avs_address   = 3'd0;
    avs_writedata = 32'd0;
    rst_n         = 1'b0;

    // Apply reset for 10 cycles then release
    repeat(10) @(posedge clk); #1;
    rst_n = 1'b1;
    repeat(5)  @(posedge clk); #1;

    $display("=============================================================");
    $display("  tb_ids_pipeline: Modbus IDS Pipeline Testbench");
    $display("  bridge_ready after reset = %b  (expect 1)", bridge_ready);
    $display("=============================================================\n");

    // Set whitelist: 0x0000 - 0x00FF (default startup range)
    avs_wr(3'd3, {16'h00FF, 16'h0000});
    repeat(2) @(posedge clk);

    // =========================================================================
    // TC01-TC04: Whitelisted Read FCs — no address check, no alert
    // =========================================================================

    $display("[TC01] FC=03 Read Holding Registers addr=0x0010 (expect: is_modbus=1, no alert)");
    build_modbus_frame(8'h03, 16'h0010, 16'h0001);
    send_frame();
    $display("  is_modbus=%b  parse_error=%b  alert_seen=%b",
             is_modbus, parse_error, tb_alert_seen);
    check(is_modbus && !parse_error && !tb_alert_seen);

    $display("\n[TC02] FC=01 Read Coils addr=0x0050 (expect: is_modbus=1, no alert)");
    build_modbus_frame(8'h01, 16'h0050, 16'h0001);
    send_frame();
    $display("  is_modbus=%b  parse_error=%b  alert_seen=%b",
             is_modbus, parse_error, tb_alert_seen);
    check(is_modbus && !parse_error && !tb_alert_seen);

    $display("\n[TC03] FC=02 Read Discrete Inputs addr=0x00FF (expect: is_modbus=1, no alert)");
    build_modbus_frame(8'h02, 16'h00FF, 16'h0001);
    send_frame();
    $display("  is_modbus=%b  parse_error=%b  alert_seen=%b",
             is_modbus, parse_error, tb_alert_seen);
    check(is_modbus && !parse_error && !tb_alert_seen);

    $display("\n[TC04] FC=04 Read Input Registers addr=0x0000 (expect: is_modbus=1, no alert)");
    build_modbus_frame(8'h04, 16'h0000, 16'h0001);
    send_frame();
    $display("  is_modbus=%b  parse_error=%b  alert_seen=%b",
             is_modbus, parse_error, tb_alert_seen);
    check(is_modbus && !parse_error && !tb_alert_seen);

    // =========================================================================
    // TC05-TC08: Write FCs at whitelisted addresses — no alert
    // =========================================================================

    $display("\n[TC05] FC=06 Write Single Register addr=0x0010 (whitelisted, no alert)");
    build_modbus_frame(8'h06, 16'h0010, 16'h1234);
    send_frame();
    $display("  is_modbus=%b  alert_seen=%b", is_modbus, tb_alert_seen);
    check(is_modbus && !tb_alert_seen);

    $display("\n[TC06] FC=05 Write Single Coil addr=0x00A0 (whitelisted, no alert)");
    build_modbus_frame(8'h05, 16'h00A0, 16'hFF00);
    send_frame();
    $display("  is_modbus=%b  alert_seen=%b", is_modbus, tb_alert_seen);
    check(is_modbus && !tb_alert_seen);

    $display("\n[TC07] FC=0F Write Multiple Coils addr=0x0000 (lower boundary, no alert)");
    build_modbus_frame(8'h0F, 16'h0000, 16'h0001);
    send_frame();
    $display("  is_modbus=%b  alert_seen=%b", is_modbus, tb_alert_seen);
    check(is_modbus && !tb_alert_seen);

    $display("\n[TC08] FC=10 Write Multiple Registers addr=0x00FF qty=1 (upper boundary, no alert)");
    build_modbus_frame(8'h10, 16'h00FF, 16'h0001);
    send_frame();
    $display("  is_modbus=%b  alert_seen=%b", is_modbus, tb_alert_seen);
    check(is_modbus && !tb_alert_seen);

    // =========================================================================
    // TC09-TC12: Write FCs outside whitelist — CMD injection alert
    // =========================================================================

    $display("\n[TC09] FC=06 addr=0x0100 (1 above whitelist end, expect CMD injection)");
    build_modbus_frame(8'h06, 16'h0100, 16'h0001);
    send_frame();
    $display("  alert_seen=%b  fc_inj=%b  cmd_inj=%b  alert_addr=%04h",
             tb_alert_seen, tb_alert_fc_inj, tb_alert_cmd_inj, tb_alert_addr_val);
    check(tb_alert_seen && !tb_alert_fc_inj && tb_alert_cmd_inj &&
          tb_alert_addr_val == 16'h0100);
    clear_alert();

    $display("\n[TC10] FC=05 addr=0xFFFF (far above whitelist, expect CMD injection)");
    build_modbus_frame(8'h05, 16'hFFFF, 16'hFF00);
    send_frame();
    $display("  alert_seen=%b  fc_inj=%b  cmd_inj=%b  alert_addr=%04h",
             tb_alert_seen, tb_alert_fc_inj, tb_alert_cmd_inj, tb_alert_addr_val);
    check(tb_alert_seen && !tb_alert_fc_inj && tb_alert_cmd_inj &&
          tb_alert_addr_val == 16'hFFFF);
    clear_alert();

    $display("\n[TC11] FC=10 Write Multiple Registers addr=0x0200 (expect CMD injection)");
    build_modbus_frame(8'h10, 16'h0200, 16'h0005);
    send_frame();
    $display("  alert_seen=%b  fc_inj=%b  cmd_inj=%b",
             tb_alert_seen, tb_alert_fc_inj, tb_alert_cmd_inj);
    check(tb_alert_seen && !tb_alert_fc_inj && tb_alert_cmd_inj);
    clear_alert();

    $display("\n[TC12] FC=0F Write Multiple Coils addr=0x1000 (expect CMD injection)");
    build_modbus_frame(8'h0F, 16'h1000, 16'h0001);
    send_frame();
    $display("  alert_seen=%b  fc_inj=%b  cmd_inj=%b",
             tb_alert_seen, tb_alert_fc_inj, tb_alert_cmd_inj);
    check(tb_alert_seen && !tb_alert_fc_inj && tb_alert_cmd_inj);
    clear_alert();

    // =========================================================================
    // TC13-TC17: Unknown / illegal FCs — FC injection alert
    // =========================================================================

    $display("\n[TC13] FC=0xAA unknown (expect FC injection, alert_fc=0xAA)");
    build_modbus_frame(8'hAA, 16'h0010, 16'h0000);
    send_frame();
    $display("  alert_seen=%b  fc_inj=%b  cmd_inj=%b  alert_fc=%02h",
             tb_alert_seen, tb_alert_fc_inj, tb_alert_cmd_inj, tb_alert_fc_val);
    check(tb_alert_seen && tb_alert_fc_inj && !tb_alert_cmd_inj &&
          tb_alert_fc_val == 8'hAA);
    clear_alert();

    $display("\n[TC14] FC=0x99 unknown (expect FC injection, alert_fc=0x99)");
    build_modbus_frame(8'h99, 16'h0010, 16'h0000);
    send_frame();
    $display("  alert_seen=%b  fc_inj=%b  alert_fc=%02h",
             tb_alert_seen, tb_alert_fc_inj, tb_alert_fc_val);
    check(tb_alert_seen && tb_alert_fc_inj && tb_alert_fc_val == 8'h99);
    clear_alert();

    $display("\n[TC15] FC=0x07 (not whitelisted, expect FC injection)");
    build_modbus_frame(8'h07, 16'h0010, 16'h0000);
    send_frame();
    $display("  alert_seen=%b  fc_inj=%b  alert_fc=%02h",
             tb_alert_seen, tb_alert_fc_inj, tb_alert_fc_val);
    check(tb_alert_seen && tb_alert_fc_inj && tb_alert_fc_val == 8'h07);
    clear_alert();

    $display("\n[TC16] FC=0xFF unknown (expect FC injection, alert_fc=0xFF)");
    build_modbus_frame(8'hFF, 16'h0050, 16'h0000);
    send_frame();
    $display("  alert_seen=%b  fc_inj=%b  alert_fc=%02h",
             tb_alert_seen, tb_alert_fc_inj, tb_alert_fc_val);
    check(tb_alert_seen && tb_alert_fc_inj && tb_alert_fc_val == 8'hFF);
    clear_alert();

    $display("\n[TC17] FC=0x11 (Report Server ID, not whitelisted, expect FC injection)");
    build_modbus_frame(8'h11, 16'h0000, 16'h0000);
    send_frame();
    $display("  alert_seen=%b  fc_inj=%b  alert_fc=%02h",
             tb_alert_seen, tb_alert_fc_inj, tb_alert_fc_val);
    check(tb_alert_seen && tb_alert_fc_inj && tb_alert_fc_val == 8'h11);
    clear_alert();

    // =========================================================================
    // TC18-TC21: Non-Modbus / malformed frames — parse_error, no alert
    // =========================================================================

    $display("\n[TC18] ARP frame EtherType=0x0806 (expect parse_error=1, no alert)");
    build_modbus_frame(8'h03, 16'h0010, 16'h0001);
    frame[12] = 8'h08; frame[13] = 8'h06;      // ARP EtherType
    send_frame();
    $display("  is_modbus=%b  parse_error=%b  alert_seen=%b",
             is_modbus, parse_error, tb_alert_seen);
    check(!is_modbus && parse_error && !tb_alert_seen);

    $display("\n[TC19] UDP frame IPv4 proto=0x11 (expect parse_error=1, no alert)");
    build_modbus_frame(8'h03, 16'h0010, 16'h0001);
    frame[23] = 8'h11;                          // UDP protocol
    send_frame();
    $display("  is_modbus=%b  parse_error=%b  alert_seen=%b",
             is_modbus, parse_error, tb_alert_seen);
    check(!is_modbus && parse_error && !tb_alert_seen);

    $display("\n[TC20] TCP dst port=80 (not 502, expect parse_error=1)");
    build_modbus_frame(8'h03, 16'h0010, 16'h0001);
    frame[36] = 8'h00; frame[37] = 8'h50;      // port 80
    send_frame();
    $display("  is_modbus=%b  parse_error=%b  alert_seen=%b",
             is_modbus, parse_error, tb_alert_seen);
    check(!is_modbus && parse_error && !tb_alert_seen);

    $display("\n[TC21] Modbus protocol ID=0x0001 (invalid, expect parse_error=1)");
    build_modbus_frame(8'h03, 16'h0010, 16'h0001);
    frame[56] = 8'h00; frame[57] = 8'h01;
    send_frame();
    $display("  is_modbus=%b  parse_error=%b  alert_seen=%b",
             is_modbus, parse_error, tb_alert_seen);
    check(!is_modbus && parse_error && !tb_alert_seen);

    // =========================================================================
    // TC22-TC23: Alert latch behavior
    // =========================================================================

    $display("\n[TC22] Alert latch persists after a subsequent benign frame");
    build_modbus_frame(8'h06, 16'h0200, 16'h0001); // triggers CMD injection
    send_frame();
    repeat(5) @(posedge clk);
    build_modbus_frame(8'h03, 16'h0010, 16'h0001); // valid read — no new alert
    send_frame();
    $display("  tb_alert_seen after 2nd frame=%b (expect 1)", tb_alert_seen);
    check(tb_alert_seen);
    clear_alert();

    $display("\n[TC23] ALERT_CLR register clears alert_pending in hps_bridge_rx");
    build_modbus_frame(8'h06, 16'h0300, 16'h0001); // CMD injection
    send_frame();
    avs_rd(3'd4);
    $display("  Before clear: ALERT_STATUS=%08h  pending=%b",
             avs_readdata, avs_readdata[0]);
    avs_wr(3'd5, 32'h1);                           // ALERT_CLR
    repeat(2) @(posedge clk); #1;
    avs_rd(3'd4);
    $display("  After  clear: ALERT_STATUS=%08h  pending=%b (expect 0)",
             avs_readdata, avs_readdata[0]);
    check(!avs_readdata[0]);
    @(posedge clk); #1; tb_alert_seen = 1'b0;

    // =========================================================================
    // TC24-TC25: Register interface reads
    // =========================================================================

    $display("\n[TC24] STATUS register: bridge_ready=1 when idle");
    avs_rd(3'd2);
    $display("  STATUS=%08h  bit0(bridge_ready)=%b  bit1(frame_active)=%b",
             avs_readdata, avs_readdata[0], avs_readdata[1]);
    check(avs_readdata[0] == 1'b1 && avs_readdata[1] == 1'b0);

    $display("\n[TC25] ALERT_STATUS after FC injection — check register fields");
    build_modbus_frame(8'hAB, 16'h0010, 16'h0000); // unknown FC 0xAB
    send_frame();
    avs_rd(3'd4);
    $display("  ALERT_STATUS=%08h  pending=%b  fc_inj=%b  alert_fc=%02h  alert_addr=%04h",
             avs_readdata, avs_readdata[0], avs_readdata[1],
             avs_readdata[15:8], avs_readdata[31:16]);
    check(avs_readdata[0] &&
          avs_readdata[1] &&
          avs_readdata[15:8] == 8'hAB);
    avs_wr(3'd5, 32'h1);
    @(posedge clk); #1; tb_alert_seen = 1'b0;
    repeat(2) @(posedge clk);

    // =========================================================================
    // TC26-TC28: Dynamic whitelist reconfiguration
    // =========================================================================

    $display("\n[TC26] Reconfigure whitelist to 0x0100-0x01FF; FC=06 addr=0x0150 (no alert)");
    avs_wr(3'd3, {16'h01FF, 16'h0100});
    repeat(2) @(posedge clk);
    build_modbus_frame(8'h06, 16'h0150, 16'h0001);
    send_frame();
    $display("  is_modbus=%b  alert_seen=%b", is_modbus, tb_alert_seen);
    check(is_modbus && !tb_alert_seen);

    $display("\n[TC27] Whitelist 0x0100-0x01FF; FC=06 addr=0x00FF (below start, CMD injection)");
    build_modbus_frame(8'h06, 16'h00FF, 16'h0001);
    send_frame();
    $display("  alert_seen=%b  cmd_inj=%b  alert_addr=%04h",
             tb_alert_seen, tb_alert_cmd_inj, tb_alert_addr_val);
    check(tb_alert_seen && tb_alert_cmd_inj);
    clear_alert();

    $display("\n[TC28] Restore whitelist 0x0000-0x00FF; FC=06 addr=0x00FF (boundary, no alert)");
    avs_wr(3'd3, {16'h00FF, 16'h0000});
    repeat(2) @(posedge clk);
    build_modbus_frame(8'h06, 16'h00FF, 16'h0001);
    send_frame();
    $display("  is_modbus=%b  alert_seen=%b", is_modbus, tb_alert_seen);
    check(is_modbus && !tb_alert_seen);

    // =========================================================================
    // TC29-TC30: Back-to-back frames
    // =========================================================================

    $display("\n[TC29] Two consecutive FC=03 frames (expect: is_modbus=1, no alert)");
    build_modbus_frame(8'h03, 16'h0001, 16'h0001);
    send_frame();
    build_modbus_frame(8'h03, 16'h0002, 16'h0001);
    send_frame();
    $display("  is_modbus=%b  alert_seen=%b", is_modbus, tb_alert_seen);
    check(is_modbus && !tb_alert_seen);

    $display("\n[TC30] FC=03 (valid) then FC=06 addr=0x0500 (CMD injection)");
    build_modbus_frame(8'h03, 16'h0010, 16'h0001);
    send_frame();
    build_modbus_frame(8'h06, 16'h0500, 16'h0001); // out of range
    send_frame();
    $display("  alert_seen=%b  cmd_inj=%b", tb_alert_seen, tb_alert_cmd_inj);
    check(tb_alert_seen && tb_alert_cmd_inj);
    clear_alert();

    // =========================================================================
    // TC31-TC35: Inclusive address boundary conditions
    // Whitelist set to 0x1000-0x1FFF for clear boundary testing
    // =========================================================================

    $display("\n--- Boundary tests: whitelist 0x1000-0x1FFF ---");
    avs_wr(3'd3, {16'h1FFF, 16'h1000});
    repeat(2) @(posedge clk);

    $display("\n[TC31] FC=06 addr=0x1000 (= whitelist_start, inclusive, no alert)");
    build_modbus_frame(8'h06, 16'h1000, 16'h0001);
    send_frame();
    $display("  is_modbus=%b  alert_seen=%b", is_modbus, tb_alert_seen);
    check(is_modbus && !tb_alert_seen);

    $display("\n[TC32] FC=06 addr=0x1FFF (= whitelist_end, inclusive, no alert)");
    build_modbus_frame(8'h06, 16'h1FFF, 16'h0001);
    send_frame();
    $display("  is_modbus=%b  alert_seen=%b", is_modbus, tb_alert_seen);
    check(is_modbus && !tb_alert_seen);

    $display("\n[TC33] FC=06 addr=0x0FFF (= start-1, expect CMD injection)");
    build_modbus_frame(8'h06, 16'h0FFF, 16'h0001);
    send_frame();
    $display("  alert_seen=%b  cmd_inj=%b  alert_addr=%04h",
             tb_alert_seen, tb_alert_cmd_inj, tb_alert_addr_val);
    check(tb_alert_seen && tb_alert_cmd_inj && tb_alert_addr_val == 16'h0FFF);
    clear_alert();

    $display("\n[TC34] FC=06 addr=0x2000 (= end+1, expect CMD injection)");
    build_modbus_frame(8'h06, 16'h2000, 16'h0001);
    send_frame();
    $display("  alert_seen=%b  cmd_inj=%b  alert_addr=%04h",
             tb_alert_seen, tb_alert_cmd_inj, tb_alert_addr_val);
    check(tb_alert_seen && tb_alert_cmd_inj && tb_alert_addr_val == 16'h2000);
    clear_alert();

    $display("\n[TC35] FC=05 addr=0x1800 (mid-range, no alert)");
    build_modbus_frame(8'h05, 16'h1800, 16'hFF00);
    send_frame();
    $display("  is_modbus=%b  alert_seen=%b", is_modbus, tb_alert_seen);
    check(is_modbus && !tb_alert_seen);

    // =========================================================================
    // Summary
    // =========================================================================
    $display("\n=============================================================");
    $display("  RESULTS: %0d PASS,  %0d FAIL  (of %0d total)",
             pass_count, fail_count, pass_count + fail_count);
    $display("=============================================================");
    if (fail_count == 0)
        $display("  ALL TESTS PASSED");
    else
        $display("  %0d TEST(S) FAILED — see output above", fail_count);

    $finish;
end

// Watchdog: abort if simulation hangs
initial begin
    #25_000_000;
    $display("TIMEOUT — simulation exceeded 25 ms budget");
    $finish;
end

endmodule
