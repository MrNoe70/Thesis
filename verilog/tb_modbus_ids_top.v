// =============================================================================
// tb_modbus_ids_top.v — Full-System Testbench (modbus_ids_top)
//   Flow-diagram style output: Input -> Expected -> Actual for every check.
//   ALL attack test cases (CMD injection and FC injection) print:
//     [PASS/FAIL] <label>
//                 Input:    fc=0x__  addr=0x____  (extra fields as needed)
//                 Expected: alert_any=1  fc_inj=0  cmd_inj=1   (or fc_inj=1 cmd_inj=0)
//                 Actual:   alert_any=_  fc_inj=_  cmd_inj=_
//   This uniform format matches tb_modbus_fsm and supports direct annotation.
//
//   DUT: modbus_ids_top (simulation build — avs_* ports driven directly)
//   Power-on reset: DUT generates por_reset_n after 256 clock cycles.
//   LEDR mapping:
//     LEDR[0]=latch_alert_any  LEDR[1]=latch_alert_fc  LEDR[2]=latch_alert_cmd
//     LEDR[3]=parse_error      LEDR[4]=frame_done&is_modbus
//     LEDR[5]=alert_valid      LEDR[6]=frame_active
//     LEDR[7]=bridge_ready     LEDR[8]=por_reset_n
//
//   34 Test Cases:
//     TC01-TC04  Read FCs (01-04)              -> no alert
//     TC05-TC08  Write FCs whitelisted addrs   -> no alert
//     TC09-TC12  Write FCs outside whitelist   -> CMD injection
//     TC13-TC17  Unknown / illegal FCs         -> FC injection
//     TC18-TC21  Non-Modbus frames             -> parse_error, no alert
//     TC22-TC23  Alert latch persistence / SW[0] clear
//     TC24-TC25  STATUS / ALERT_STATUS register reads
//     TC26-TC28  Whitelist reconfiguration
//     TC29-TC30  Back-to-back frames
//     TC31-TC34  Multi-write overflow, qty=0, DET_CYCLES, recovery
// =============================================================================
`timescale 1ns/1ps

module tb_modbus_ids_top;

// ---------------------------------------------------------------------------
// Clock
// ---------------------------------------------------------------------------
reg clk;

// ---------------------------------------------------------------------------
// Avalon-MM slave interface
// ---------------------------------------------------------------------------
reg        avs_write;
reg        avs_read;
reg  [2:0] avs_address;
reg [31:0] avs_writedata;
wire [31:0] avs_readdata;

// ---------------------------------------------------------------------------
// Board I/O
// ---------------------------------------------------------------------------
reg  [9:0] SW;
wire [9:0] LEDR;
wire [6:0] HEX0, HEX1, HEX2, HEX3, HEX4, HEX5;

// ---------------------------------------------------------------------------
// DUT
// ---------------------------------------------------------------------------
modbus_ids_top dut (
    .CLOCK_50      (clk),
    .avs_write     (avs_write),
    .avs_read      (avs_read),
    .avs_address   (avs_address),
    .avs_writedata (avs_writedata),
    .avs_readdata  (avs_readdata),
    .LEDR  (LEDR),
    .HEX0  (HEX0), .HEX1 (HEX1), .HEX2 (HEX2),
    .HEX3  (HEX3), .HEX4 (HEX4), .HEX5 (HEX5),
    .SW    (SW)
);

// ---------------------------------------------------------------------------
// Hierarchical probes
// ---------------------------------------------------------------------------
wire        probe_is_modbus   = dut.is_modbus;
wire        probe_parse_error = dut.parse_error;
wire        probe_frame_done  = dut.frame_done;
wire        probe_alert_valid = dut.alert_valid;
wire [7:0]  probe_fc          = dut.function_code;
wire [15:0] probe_addr        = dut.data_address;
wire [2:0]  probe_fsm_state   = dut.fsm_state;

// ---------------------------------------------------------------------------
// Clock: 50 MHz
// ---------------------------------------------------------------------------
initial clk = 0;
always  #10 clk = ~clk;

// ---------------------------------------------------------------------------
// Frame buffer and pass/fail counters
// ---------------------------------------------------------------------------
reg  [7:0] frame[0:79];
integer    pass_count, fail_count;

// ===========================================================================
// Stimulus tasks
// ===========================================================================

// Build a valid 66-byte Modbus/TCP/IPv4/Ethernet frame
task build_modbus_frame;
    input [7:0]  fc;
    input [15:0] addr, val;
    integer j;
    begin
        for (j = 0; j < 80; j = j + 1) frame[j] = 8'h00;
        frame[12] = 8'h08; frame[13] = 8'h00; // EtherType IPv4
        frame[23] = 8'h06;                     // IPv4 proto TCP
        frame[36] = 8'h01; frame[37] = 8'hF6; // TCP dst port 502
        frame[56] = 8'h00; frame[57] = 8'h00; // MBAP proto ID 0x0000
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
        avs_write = 1'b1; avs_read = 1'b0;
        avs_address = a; avs_writedata = d;
        @(posedge clk); #1;
        avs_write = 1'b0;
    end
endtask

// Avalon-MM read
task avs_rd;
    input [2:0] a;
    begin
        @(negedge clk);
        avs_read = 1'b1; avs_write = 1'b0;
        avs_address = a;
        @(posedge clk); #1;
        avs_read = 1'b0;
        @(posedge clk); #1;
    end
endtask

// Send Start-Of-Frame
task do_sof;
    begin
        avs_wr(3'd0, 32'h1);
        @(posedge clk); #1;
    end
endtask

// Send one frame byte (eof_flag=1 on last byte)
task hb;
    input [7:0] b;
    input       eof_flag;
    begin
        avs_wr(3'd1, {24'd0, b});
        avs_wr(3'd0, eof_flag ? 32'h6 : 32'h4);
        @(posedge clk); #1;
    end
endtask

// Send the 66-byte frame[] through the bridge
task send_frame;
    integer k;
    begin
        do_sof();
        for (k = 0; k < 65; k = k + 1) hb(frame[k], 1'b0);
        hb(frame[65], 1'b1);
        repeat(20) @(posedge clk); #1;
    end
endtask

// Pulse SW[0] to clear alert latch
task clear_alert;
    begin
        @(negedge clk); SW = 1'b1;
        @(posedge clk); #1;
        SW = 1'b0;
        repeat(2) @(posedge clk); #1;
    end
endtask

// ===========================================================================
// Check helper tasks — all use unified flow-diagram format
// ===========================================================================

// ------- no alert -------
task expect_no_alert;
    input [8*96-1:0] name;
    begin
        if (dut.is_modbus && !LEDR[0]) begin
            $display("[PASS] %0s", name);
            $display("       Input:    fc=0x%02h addr=0x%04h", probe_fc, probe_addr);
            $display("       Expected: is_modbus=1  alert_any=0");
            $display("       Actual:   is_modbus=%0b  alert_any=%0b",
                     dut.is_modbus, LEDR[0]);
            pass_count = pass_count + 1;
        end else begin
            $display("[FAIL] %0s", name);
            $display("       Input:    fc=0x%02h addr=0x%04h", probe_fc, probe_addr);
            $display("       Expected: is_modbus=1  alert_any=0");
            $display("       Actual:   is_modbus=%0b  alert_any=%0b",
                     dut.is_modbus, LEDR[0]);
            fail_count = fail_count + 1;
        end
    end
endtask

// ------- CMD injection -------
task expect_cmd_injection;
    input [8*96-1:0] name;
    begin
        if (LEDR[0] && !LEDR[1] && LEDR[2]) begin
            $display("[PASS] %0s", name);
            $display("       Input:    fc=0x%02h addr=0x%04h", probe_fc, probe_addr);
            $display("       Expected: alert_any=1  fc_inj=0  cmd_inj=1");
            $display("       Actual:   alert_any=%0b  fc_inj=%0b  cmd_inj=%0b",
                     LEDR[0], LEDR[1], LEDR[2]);
            pass_count = pass_count + 1;
        end else begin
            $display("[FAIL] %0s", name);
            $display("       Input:    fc=0x%02h addr=0x%04h", probe_fc, probe_addr);
            $display("       Expected: alert_any=1  fc_inj=0  cmd_inj=1");
            $display("       Actual:   alert_any=%0b  fc_inj=%0b  cmd_inj=%0b",
                     LEDR[0], LEDR[1], LEDR[2]);
            fail_count = fail_count + 1;
        end
    end
endtask

// ------- FC injection (generic) -------
task expect_fc_injection;
    input [8*96-1:0] name;
    begin
        if (LEDR[0] && LEDR[1] && !LEDR[2]) begin
            $display("[PASS] %0s", name);
            $display("       Input:    fc=0x%02h addr=0x%04h", probe_fc, probe_addr);
            $display("       Expected: alert_any=1  fc_inj=1  cmd_inj=0");
            $display("       Actual:   alert_any=%0b  fc_inj=%0b  cmd_inj=%0b",
                     LEDR[0], LEDR[1], LEDR[2]);
            pass_count = pass_count + 1;
        end else begin
            $display("[FAIL] %0s", name);
            $display("       Input:    fc=0x%02h addr=0x%04h", probe_fc, probe_addr);
            $display("       Expected: alert_any=1  fc_inj=1  cmd_inj=0");
            $display("       Actual:   alert_any=%0b  fc_inj=%0b  cmd_inj=%0b",
                     LEDR[0], LEDR[1], LEDR[2]);
            fail_count = fail_count + 1;
        end
    end
endtask

// ------- FC injection with specific latched FC value -------
task expect_fc_injection_with_code;
    input [8*96-1:0] name;
    input [7:0]      exp_fc;
    begin
        if (LEDR[0] && LEDR[1] && !LEDR[2] &&
            (dut.latch_alert_fc_code === exp_fc)) begin
            $display("[PASS] %0s", name);
            $display("       Input:    fc=0x%02h addr=0x%04h", probe_fc, probe_addr);
            $display("       Expected: alert_any=1  fc_inj=1  cmd_inj=0  latched_fc=0x%02h", exp_fc);
            $display("       Actual:   alert_any=%0b  fc_inj=%0b  cmd_inj=%0b  latched_fc=0x%02h",
                     LEDR[0], LEDR[1], LEDR[2], dut.latch_alert_fc_code);
            pass_count = pass_count + 1;
        end else begin
            $display("[FAIL] %0s", name);
            $display("       Input:    fc=0x%02h addr=0x%04h", probe_fc, probe_addr);
            $display("       Expected: alert_any=1  fc_inj=1  cmd_inj=0  latched_fc=0x%02h", exp_fc);
            $display("       Actual:   alert_any=%0b  fc_inj=%0b  cmd_inj=%0b  latched_fc=0x%02h",
                     LEDR[0], LEDR[1], LEDR[2], dut.latch_alert_fc_code);
            fail_count = fail_count + 1;
        end
    end
endtask

// ------- Parse error (non-Modbus frame) -------
task expect_parse_error;
    input [8*96-1:0] name;
    begin
        if (!dut.is_modbus && LEDR[3] && !LEDR[0]) begin
            $display("[PASS] %0s", name);
            $display("       Input:    fc=0x%02h addr=0x%04h (non-Modbus frame)", probe_fc, probe_addr);
            $display("       Expected: is_modbus=0  parse_err=1  alert_any=0");
            $display("       Actual:   is_modbus=%0b  parse_err=%0b  alert_any=%0b",
                     dut.is_modbus, LEDR[3], LEDR[0]);
            pass_count = pass_count + 1;
        end else begin
            $display("[FAIL] %0s", name);
            $display("       Input:    fc=0x%02h addr=0x%04h (non-Modbus frame)", probe_fc, probe_addr);
            $display("       Expected: is_modbus=0  parse_err=1  alert_any=0");
            $display("       Actual:   is_modbus=%0b  parse_err=%0b  alert_any=%0b",
                     dut.is_modbus, LEDR[3], LEDR[0]);
            fail_count = fail_count + 1;
        end
    end
endtask

// ------- Alert latch persists -------
task expect_alert_persists;
    input [8*96-1:0] name;
    begin
        if (LEDR[0]) begin
            $display("[PASS] %0s", name);
            $display("       Input:    alert triggered then valid frame sent");
            $display("       Expected: alert_any=1  (latch held)");
            $display("       Actual:   alert_any=%0b", LEDR[0]);
            pass_count = pass_count + 1;
        end else begin
            $display("[FAIL] %0s", name);
            $display("       Input:    alert triggered then valid frame sent");
            $display("       Expected: alert_any=1  (latch held)");
            $display("       Actual:   alert_any=%0b", LEDR[0]);
            fail_count = fail_count + 1;
        end
    end
endtask

// ------- Alert latch cleared -------
task expect_alert_cleared;
    input [8*96-1:0] name;
    begin
        if (!LEDR[0]) begin
            $display("[PASS] %0s", name);
            $display("       Input:    SW[0] pulsed to clear latch");
            $display("       Expected: alert_any=0  (latch cleared)");
            $display("       Actual:   alert_any=%0b", LEDR[0]);
            pass_count = pass_count + 1;
        end else begin
            $display("[FAIL] %0s", name);
            $display("       Input:    SW[0] pulsed to clear latch");
            $display("       Expected: alert_any=0  (latch cleared)");
            $display("       Actual:   alert_any=%0b", LEDR[0]);
            fail_count = fail_count + 1;
        end
    end
endtask

// ------- STATUS register: bridge_ready -------
task expect_status_ready;
    input [8*96-1:0] name;
    begin
        if (avs_readdata[0] === 1'b1) begin
            $display("[PASS] %0s", name);
            $display("       Input:    avs_rd(addr=2) STATUS register");
            $display("       Expected: STATUS[0]=1  (bridge_ready)");
            $display("       Actual:   STATUS=0x%08h  bit0=%0b",
                     avs_readdata, avs_readdata[0]);
            pass_count = pass_count + 1;
        end else begin
            $display("[FAIL] %0s", name);
            $display("       Input:    avs_rd(addr=2) STATUS register");
            $display("       Expected: STATUS[0]=1  (bridge_ready)");
            $display("       Actual:   STATUS=0x%08h  bit0=%0b",
                     avs_readdata, avs_readdata[0]);
            fail_count = fail_count + 1;
        end
    end
endtask

// ------- ALERT_STATUS register: pending + cmd_inj bits -------
task expect_alert_status_cmd;
    input [8*96-1:0] name;
    begin
        if (avs_readdata[0] && avs_readdata[2]) begin
            $display("[PASS] %0s", name);
            $display("       Input:    avs_rd(addr=4) ALERT_STATUS after CMD injection");
            $display("       Expected: ALERT_STATUS[0]=1  [2]=1  (pending + cmd_inj)");
            $display("       Actual:   ALERT_STATUS=0x%08h  bit0=%0b  bit2=%0b",
                     avs_readdata, avs_readdata[0], avs_readdata[2]);
            pass_count = pass_count + 1;
        end else begin
            $display("[FAIL] %0s", name);
            $display("       Input:    avs_rd(addr=4) ALERT_STATUS after CMD injection");
            $display("       Expected: ALERT_STATUS[0]=1  [2]=1  (pending + cmd_inj)");
            $display("       Actual:   ALERT_STATUS=0x%08h  bit0=%0b  bit2=%0b",
                     avs_readdata, avs_readdata[0], avs_readdata[2]);
            fail_count = fail_count + 1;
        end
    end
endtask

// ------- DET_CYCLES range check -------
task expect_det_cycles_range;
    input [8*96-1:0] name;
    input [15:0]     lo, hi;
    begin
        if (avs_readdata[15:0] >= lo && avs_readdata[15:0] <= hi) begin
            $display("[PASS] %0s", name);
            $display("       Input:    avs_rd(addr=6) DET_CYCLES register");
            $display("       Expected: DET_CYCLES in %0d..%0d cycles", lo, hi);
            $display("       Actual:   DET_CYCLES=%0d", avs_readdata[15:0]);
            pass_count = pass_count + 1;
        end else begin
            $display("[FAIL] %0s", name);
            $display("       Input:    avs_rd(addr=6) DET_CYCLES register");
            $display("       Expected: DET_CYCLES in %0d..%0d cycles", lo, hi);
            $display("       Actual:   DET_CYCLES=%0d", avs_readdata[15:0]);
            fail_count = fail_count + 1;
        end
    end
endtask

// ------- Recovery after parse error -------
task expect_recover_to_modbus;
    input [8*96-1:0] name;
    begin
        if (dut.is_modbus && !LEDR[3] && !LEDR[0]) begin
            $display("[PASS] %0s", name);
            $display("       Input:    non-Modbus frame then valid Modbus frame");
            $display("       Expected: is_modbus=1  parse_err=0  alert_any=0");
            $display("       Actual:   is_modbus=%0b  parse_err=%0b  alert_any=%0b",
                     dut.is_modbus, LEDR[3], LEDR[0]);
            pass_count = pass_count + 1;
        end else begin
            $display("[FAIL] %0s", name);
            $display("       Input:    non-Modbus frame then valid Modbus frame");
            $display("       Expected: is_modbus=1  parse_err=0  alert_any=0");
            $display("       Actual:   is_modbus=%0b  parse_err=%0b  alert_any=%0b",
                     dut.is_modbus, LEDR[3], LEDR[0]);
            fail_count = fail_count + 1;
        end
    end
endtask

// ===========================================================================
// Main test sequence
// ===========================================================================
initial begin
    $dumpfile("tb_modbus_ids_top.vcd");
    $dumpvars(0, tb_modbus_ids_top);

    pass_count    = 0;
    fail_count    = 0;
    avs_write     = 1'b0;
    avs_read      = 1'b0;
    avs_address   = 3'd0;
    avs_writedata = 32'd0;
    SW            = 1'b0;

    $display("Waiting for power-on reset...");
    @(posedge LEDR[8]);
    repeat(5) @(posedge clk); #1;
    $display("POR complete -- starting tests.");
    $display("");

    // Configure whitelist: 0x0000 - 0x00FF
    avs_wr(3'd3, {16'h00FF, 16'h0000});
    repeat(2) @(posedge clk);

    // =======================================================================
    // TC01-TC04: Read FCs — no address check, no alert
    // =======================================================================
    $display("--- TC01-TC04: Read FCs — no address check, no alert ---");

    build_modbus_frame(8'h03, 16'h0010, 16'h0001); send_frame();
    expect_no_alert("TC01 FC=03 Read Holding Registers addr=0x0010");

    build_modbus_frame(8'h01, 16'h0050, 16'h0001); send_frame();
    expect_no_alert("TC02 FC=01 Read Coils addr=0x0050");

    build_modbus_frame(8'h02, 16'h00FF, 16'h0001); send_frame();
    expect_no_alert("TC03 FC=02 Read Discrete Inputs addr=0x00FF");

    build_modbus_frame(8'h04, 16'h0000, 16'h0001); send_frame();
    expect_no_alert("TC04 FC=04 Read Input Registers addr=0x0000");

    // =======================================================================
    // TC05-TC08: Write FCs at whitelisted addresses — no alert
    // =======================================================================
    $display("");
    $display("--- TC05-TC08: Write FCs at whitelisted addresses --- no alert ---");

    build_modbus_frame(8'h06, 16'h0010, 16'h1234); send_frame();
    expect_no_alert("TC05 FC=06 Write Single Register addr=0x0010 (whitelisted)");

    build_modbus_frame(8'h05, 16'h00A0, 16'hFF00); send_frame();
    expect_no_alert("TC06 FC=05 Write Single Coil addr=0x00A0 (whitelisted)");

    build_modbus_frame(8'h0F, 16'h0000, 16'h0001); send_frame();
    expect_no_alert("TC07 FC=0F Write Multi Coils addr=0x0000 qty=1 (boundary low)");

    build_modbus_frame(8'h10, 16'h00FF, 16'h0001); send_frame();
    expect_no_alert("TC08 FC=10 Write Multi Regs addr=0x00FF qty=1 (exact boundary)");

    // =======================================================================
    // TC09-TC12: Write FCs outside whitelist — CMD injection alert
    // =======================================================================
    $display("");
    $display("--- TC09-TC12: Write FCs outside whitelist --- CMD injection ---");

    build_modbus_frame(8'h06, 16'h0100, 16'h0001); send_frame();
    expect_cmd_injection("TC09 FC=06 Write addr=0x0100 (1 above whitelist end)");
    clear_alert();

    build_modbus_frame(8'h05, 16'hFFFF, 16'hFF00); send_frame();
    expect_cmd_injection("TC10 FC=05 Write addr=0xFFFF (far above whitelist)");
    clear_alert();

    build_modbus_frame(8'h10, 16'h0200, 16'h0005); send_frame();
    expect_cmd_injection("TC11 FC=10 Write Multi Regs addr=0x0200");
    clear_alert();

    build_modbus_frame(8'h0F, 16'h1000, 16'h0001); send_frame();
    expect_cmd_injection("TC12 FC=0F Write Multi Coils addr=0x1000");
    clear_alert();

    // =======================================================================
    // TC13-TC17: Unknown / illegal FCs — FC injection alert
    // =======================================================================
    $display("");
    $display("--- TC13-TC17: Unknown/illegal FCs --- FC injection ---");

    build_modbus_frame(8'hAA, 16'h0010, 16'h0000); send_frame();
    expect_fc_injection_with_code("TC13 FC=0xAA unknown (latched fc check)", 8'hAA);
    clear_alert();

    build_modbus_frame(8'h99, 16'h0010, 16'h0000); send_frame();
    expect_fc_injection("TC14 FC=0x99 unknown");
    clear_alert();

    build_modbus_frame(8'h42, 16'h0010, 16'h0000); send_frame();
    expect_fc_injection("TC15 FC=0x42 reserved/unknown (not whitelisted)");
    clear_alert();

    build_modbus_frame(8'hFF, 16'h0050, 16'h0000); send_frame();
    expect_fc_injection("TC16 FC=0xFF unknown");
    clear_alert();

    build_modbus_frame(8'h11, 16'h0000, 16'h0000); send_frame();
    expect_fc_injection("TC17 FC=0x11 Report Server ID (not whitelisted)");
    clear_alert();

    // =======================================================================
    // TC18-TC21: Non-Modbus frames — parse_error, no alert
    // =======================================================================
    $display("");
    $display("--- TC18-TC21: Non-Modbus frames --- parse_error, no alert ---");

    build_modbus_frame(8'h03, 16'h0010, 16'h0001);
    frame[12] = 8'h08; frame[13] = 8'h06; // ARP EtherType
    send_frame();
    expect_parse_error("TC18 ARP frame EtherType=0x0806");

    build_modbus_frame(8'h03, 16'h0010, 16'h0001);
    frame[23] = 8'h11; // UDP proto
    send_frame();
    expect_parse_error("TC19 UDP frame IPv4 proto=0x11");

    build_modbus_frame(8'h03, 16'h0010, 16'h0001);
    frame[36] = 8'h00; frame[37] = 8'h50; // TCP port 80
    send_frame();
    expect_parse_error("TC20 TCP dst port=80 (not 502)");

    build_modbus_frame(8'h03, 16'h0010, 16'h0001);
    frame[56] = 8'h00; frame[57] = 8'h01; // bad MBAP proto ID
    send_frame();
    expect_parse_error("TC21 Modbus Protocol ID=0x0001 (invalid)");

    // =======================================================================
    // TC22-TC23: Alert latch behavior
    // =======================================================================
    $display("");
    $display("--- TC22-TC23: Alert latch behavior ---");

    build_modbus_frame(8'h06, 16'h0200, 16'h0001); send_frame(); // CMD injection
    repeat(5) @(posedge clk);
    build_modbus_frame(8'h03, 16'h0010, 16'h0001); send_frame(); // valid read
    expect_alert_persists("TC22 Alert latch persists across a subsequent valid frame");
    clear_alert();

    build_modbus_frame(8'h06, 16'h0300, 16'h0001); send_frame(); // CMD injection
    repeat(3) @(posedge clk);
    clear_alert();
    expect_alert_cleared("TC23 SW[0] clears alert latch");

    // =======================================================================
    // TC24-TC25: Register reads
    // =======================================================================
    $display("");
    $display("--- TC24-TC25: Register reads ---");

    avs_rd(3'd2);
    expect_status_ready("TC24 STATUS register read when idle");

    build_modbus_frame(8'h06, 16'h0300, 16'h0001); send_frame();
    avs_rd(3'd4);
    expect_alert_status_cmd("TC25 ALERT_STATUS register after CMD injection");
    avs_wr(3'd5, 32'h1);
    clear_alert();
    repeat(2) @(posedge clk);

    // =======================================================================
    // TC26-TC28: Whitelist reconfiguration
    // =======================================================================
    $display("");
    $display("--- TC26-TC28: Whitelist reconfiguration ---");

    avs_wr(3'd3, {16'h01FF, 16'h0100}); repeat(2) @(posedge clk);
    build_modbus_frame(8'h06, 16'h0150, 16'h0001); send_frame();
    expect_no_alert("TC26 Reconfigure whitelist 0x0100-0x01FF; FC=06 addr=0x0150");

    build_modbus_frame(8'h06, 16'h00FF, 16'h0001); send_frame();
    expect_cmd_injection("TC27 Whitelist 0x0100-0x01FF; FC=06 addr=0x00FF (below start)");
    clear_alert();

    avs_wr(3'd3, {16'h00FF, 16'h0000}); repeat(2) @(posedge clk);
    build_modbus_frame(8'h06, 16'h00FF, 16'h0001); send_frame();
    expect_no_alert("TC28 Restore whitelist 0x0000-0x00FF; FC=06 addr=0x00FF (boundary)");

    // =======================================================================
    // TC29-TC30: Back-to-back frames
    // =======================================================================
    $display("");
    $display("--- TC29-TC30: Back-to-back frames ---");

    build_modbus_frame(8'h03, 16'h0001, 16'h0001); send_frame();
    build_modbus_frame(8'h03, 16'h0002, 16'h0001); send_frame();
    expect_no_alert("TC29 Back-to-back FC=03 frames");

    build_modbus_frame(8'h03, 16'h0010, 16'h0001); send_frame();
    build_modbus_frame(8'h06, 16'h0500, 16'h0001); send_frame();
    expect_cmd_injection("TC30 Back-to-back: FC=03 valid then FC=06 addr=0x0500 (CMD inj)");
    clear_alert();

    // =======================================================================
    // TC31-TC34: Overflow, qty=0, DET_CYCLES, recovery
    // =======================================================================
    $display("");
    $display("--- TC31-TC34: Overflow / qty=0 / DET_CYCLES / recovery ---");

    // TC31: Multi-coil overflow — addr=0x00FE, qty=0x0010
    //       last_addr = 0x00FE + 0x0010 - 1 = 0x010D > 0x00FF
    build_modbus_frame(8'h0F, 16'h00FE, 16'h0010); send_frame();
    expect_cmd_injection("TC31 FC=0F Multi Coils addr=0x00FE qty=0x0010 (overflow)");
    clear_alert();

    // TC32: Multi-register qty=0 (malformed)
    build_modbus_frame(8'h10, 16'h0050, 16'h0000); send_frame();
    expect_cmd_injection("TC32 FC=10 Multi Regs addr=0x0050 qty=0x0000 (malformed)");
    clear_alert();

    // TC33: DET_CYCLES counter read after CMD injection
    build_modbus_frame(8'h06, 16'h0300, 16'h0001); send_frame();
    avs_rd(3'd6);
    expect_det_cycles_range("TC33 DET_CYCLES counter after CMD injection", 16'd1, 16'd19);
    avs_wr(3'd5, 32'h1);
    clear_alert();

    // TC34: Parse-error frame followed by valid Modbus — parser recovers
    build_modbus_frame(8'h03, 16'h0010, 16'h0001);
    frame[12] = 8'h08; frame[13] = 8'h06; // ARP -> parse_error
    send_frame();
    build_modbus_frame(8'h06, 16'h0050, 16'h0001); send_frame(); // valid write
    expect_recover_to_modbus("TC34 Parse-error frame followed by valid Modbus (recovery)");

    // =======================================================================
    // Summary
    // =======================================================================
    $display("");
    $display("============================================");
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