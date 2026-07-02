`timescale 1ns/1ps
// =============================================================================
// tb_hps_bridge_rx.v — HPS-to-FPGA Lightweight Bridge Receiver Testbench
//   Flow-diagram style output: Input -> Expected -> Actual for every check.
//   VCD waveform dump for GTKWave / ModelSim / Questa.
//
//   Register map under test (word-addressed):
//     Word 0 [W]  CTRL         bit0=frame_start  bit1=frame_end  bit2=data_valid
//     Word 1 [W]  DATA         bits[7:0]=frame_byte
//     Word 2 [R]  STATUS       bit0=bridge_ready  bit1=frame_active
//     Word 3 [W]  WLIST        [31:16]=addr_end  [15:0]=addr_start
//     Word 4 [R]  ALERT_STATUS bit0=alert_pending  bit1=fc_inj  bit2=cmd_inj
//                              bits[15:8]=alert_fc  bits[31:16]=alert_addr
//     Word 5 [W]  ALERT_CLR    any write clears alert_pending
//     Word 6 [R]  DET_CYCLES   bits[15:0]=FPGA cycles from rx_eof to alert_valid
//
//   Test Cases:
//     T1  : bridge_ready=1 after reset
//     T2  : Whitelist register write (start=0x0010, end=0x00FF)
//     T3  : SOF pulse — CTRL=0x1 asserts rx_sof, frame_active=1, bridge_ready=0
//     T4  : Data byte push — DATA=0xAB then CTRL=0x4 asserts rx_valid+rx_data
//     T5  : Last byte with EOF — CTRL=0x6 asserts rx_eof, bridge_ready re-arms
//     T6  : FC injection alert latch — ALERT_STATUS reflects fc_inj fields
//     T7  : Alert clear via ADDR_ALERT_CLR write — alert_pending cleared
//     T8  : STATUS register direct read — bridge_ready=1, frame_active=0
//     T9  : Unmapped register read returns 0xDEADBEEF (sentinel)
//     T10 : CMD injection alert overwrites existing latch contents
//     T11 : DET_CYCLES counter reads back correct cycle count after alert
//     T12 : bridge_ready handshake correct across two consecutive frames
// =============================================================================
module tb_hps_bridge_rx;

// ---------------------------------------------------------------------------
// DUT ports
// ---------------------------------------------------------------------------
reg        clk, rst_n;
reg        avs_write, avs_read;
reg  [2:0] avs_address;
reg [31:0] avs_writedata;
wire[31:0] avs_readdata;

wire        rx_valid, rx_sof, rx_eof;
wire [7:0]  rx_data;
wire [15:0] whitelist_addr_start, whitelist_addr_end;

reg         alert_valid, alert_fc_injection, alert_cmd_injection;
reg  [7:0]  alert_fc;
reg [15:0]  alert_addr;

wire        bridge_ready, frame_active;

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

// ---------------------------------------------------------------------------
// Clock and counters
// ---------------------------------------------------------------------------
integer pass = 0, fail = 0;
always #5 clk = ~clk;

// ---------------------------------------------------------------------------
// Flow-diagram check task
//   [PASS/FAIL] <signal_name>
//               Input:    <input_desc>
//               Expected: <value>
//               Actual:   <value>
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
// Avalon-MM write helper
// ---------------------------------------------------------------------------
task write_reg;
    input [2:0]  addr;
    input [31:0] data;
    begin
        @(negedge clk);
        avs_write = 1; avs_address = addr; avs_writedata = data;
        @(negedge clk);
        avs_write = 0;
    end
endtask

// ---------------------------------------------------------------------------
// Avalon-MM read helper (avs_readdata stable one cycle after task returns)
// ---------------------------------------------------------------------------
task read_reg;
    input [2:0] addr;
    begin
        @(negedge clk);
        avs_read = 1; avs_address = addr;
        @(negedge clk);
        avs_read = 0;
        @(negedge clk); // wait for registered readdata to settle
    end
endtask

// ---------------------------------------------------------------------------
// Push one data byte through the bridge
//   DATA write (word 1) then CTRL write (word 0)
//   eof_flag=1 sets CTRL=0x6 (data_valid | frame_end)
// ---------------------------------------------------------------------------
task push_byte;
    input [7:0] b;
    input       eof_flag;
    begin
        write_reg(3'd1, {24'd0, b});
        write_reg(3'd0, eof_flag ? 32'h6 : 32'h4);
    end
endtask

// ---------------------------------------------------------------------------
// Pulse a fake alert from the FSM side (1 clock cycle)
// ---------------------------------------------------------------------------
task pulse_fake_alert;
    input        is_fc_inj;
    input        is_cmd_inj;
    input [7:0]  afc;
    input [15:0] aaddr;
    begin
        @(negedge clk);
        alert_valid         = 1;
        alert_fc_injection  = is_fc_inj;
        alert_cmd_injection = is_cmd_inj;
        alert_fc            = afc;
        alert_addr          = aaddr;
        @(negedge clk);
        alert_valid = 0;
    end
endtask

// ===========================================================================
// Main test sequence
// ===========================================================================
initial begin
    $dumpfile("tb_hps_bridge_rx.vcd");
    $dumpvars(0, tb_hps_bridge_rx);

    clk = 0; rst_n = 0; avs_write = 0; avs_read = 0;
    avs_address = 0; avs_writedata = 0;
    alert_valid = 0; alert_fc_injection = 0;
    alert_cmd_injection = 0; alert_fc = 0; alert_addr = 0;
    repeat(4) @(negedge clk); rst_n = 1; repeat(2) @(negedge clk);

    // -----------------------------------------------------------------------
    // T1: bridge_ready = 1 after reset
    //     Expect: bridge_ready=1 (bridge is idle and ready to accept a frame)
    // -----------------------------------------------------------------------
    $display("");
    $display("=== T1: bridge_ready=1 after reset ===");
    $display("    [INPUT]  rst_n released after 4 clock cycles");
    $display("    [FLOW ]  Reset deasserted -> all regs initialise -> bridge_ready=1");
    check_flow(bridge_ready, 1, "T1 bridge_ready after reset", "rst_n released");

    // -----------------------------------------------------------------------
    // T2: Whitelist register write
    //     Write WLIST = 0x00FF_0010  ->  start=0x0010, end=0x00FF
    //     Expect: whitelist_addr_start=0x0010, whitelist_addr_end=0x00FF
    // -----------------------------------------------------------------------
    $display("");
    $display("=== T2: Whitelist register write ===");
    $display("    [INPUT]  avs_wr(addr=3, data=0x00FF0010)");
    $display("    [FLOW ]  WLIST[15:0]=addr_start=0x0010  WLIST[31:16]=addr_end=0x00FF");
    write_reg(3'd3, 32'h00FF_0010);
    @(negedge clk);
    check_flow(whitelist_addr_start, 16'h0010, "T2 whitelist_addr_start",
               "avs_wr(addr=3 data=0x00FF0010)");
    check_flow(whitelist_addr_end,   16'h00FF, "T2 whitelist_addr_end",
               "avs_wr(addr=3 data=0x00FF0010)");

    // -----------------------------------------------------------------------
    // T3: SOF pulse — CTRL=0x1 (frame_start=1, data_valid=0)
    //     Expect: rx_sof=1, frame_active=1, bridge_ready=0
    // -----------------------------------------------------------------------
    $display("");
    $display("=== T3: SOF pulse — CTRL=0x1 (frame_start) ===");
    $display("    [INPUT]  avs_wr(addr=0, data=0x1)  bit0=frame_start");
    $display("    [FLOW ]  r_start=1 -> rx_sof pulses 1 cycle -> frame_active=1  bridge_ready=0");
    write_reg(3'd0, 32'h0000_0001);
    @(negedge clk);
    check_flow(rx_sof,       1, "T3 rx_sof asserted",      "CTRL=0x1 frame_start");
    check_flow(frame_active, 1, "T3 frame_active=1",        "CTRL=0x1 frame_start");
    check_flow(bridge_ready, 0, "T3 bridge_ready=0 (busy)", "CTRL=0x1 frame_start");

    // -----------------------------------------------------------------------
    // T4: Data byte — write DATA=0xAB then CTRL=0x4 (data_valid=1)
    //     Expect: rx_valid=1, rx_data=0xAB
    // -----------------------------------------------------------------------
    $display("");
    $display("=== T4: Data byte push — DATA=0xAB, CTRL=0x4 (data_valid) ===");
    $display("    [INPUT]  avs_wr(addr=1, data=0xAB)  then avs_wr(addr=0, data=0x4)");
    $display("    [FLOW ]  r_data=0xAB  r_valid=1 -> rx_valid pulses  rx_data=0xAB");
    write_reg(3'd1, 32'h0000_00AB);
    write_reg(3'd0, 32'h0000_0004);
    @(negedge clk);
    check_flow(rx_valid, 1,     "T4 rx_valid asserted", "DATA=0xAB CTRL=0x4");
    check_flow(rx_data,  8'hAB, "T4 rx_data=0xAB",      "DATA=0xAB CTRL=0x4");

    // -----------------------------------------------------------------------
    // T5: Last byte with EOF — DATA=0xCD, CTRL=0x6 (data_valid | frame_end)
    //     Expect immediately: rx_eof=1, rx_data=0xCD
    //     Expect after 3 cycles: bridge_ready=1, frame_active=0
    // -----------------------------------------------------------------------
    $display("");
    $display("=== T5: Last byte with EOF — DATA=0xCD, CTRL=0x6 (data_valid | frame_end) ===");
    $display("    [INPUT]  avs_wr(addr=1, data=0xCD)  then avs_wr(addr=0, data=0x6)");
    $display("    [FLOW ]  r_end=1 r_valid=1 -> rx_eof=1 -> 1-cycle delay -> bridge_ready re-arms");
    write_reg(3'd1, 32'h0000_00CD);
    write_reg(3'd0, 32'h0000_0006);
    @(negedge clk);
    check_flow(rx_eof,  1,     "T5 rx_eof asserted",     "DATA=0xCD CTRL=0x6");
    check_flow(rx_data, 8'hCD, "T5 rx_data=0xCD (last byte)", "DATA=0xCD CTRL=0x6");
    repeat(3) @(negedge clk);
    check_flow(bridge_ready, 1, "T5 bridge_ready re-armed after EOF", "3 cycles after rx_eof");
    check_flow(frame_active, 0, "T5 frame_active=0 after EOF",        "3 cycles after rx_eof");

    // -----------------------------------------------------------------------
    // T6: FC injection alert latch
    //     Pulse alert_valid=1 with fc_inj=1, cmd_inj=0, fc=0x10, addr=0x0200
    //     Then read ALERT_STATUS (word 4)
    //     Expect: bit0=1 (pending), bit1=1 (fc_inj), bit2=0, [15:8]=0x10, [31:16]=0x0200
    // -----------------------------------------------------------------------
    $display("");
    $display("=== T6: FC injection alert latch -> ALERT_STATUS readback ===");
    $display("    [INPUT]  alert_valid=1  fc_inj=1  cmd_inj=0  fc=0x10  addr=0x0200");
    $display("    [FLOW ]  alert_valid -> latch captures -> avs_rd(addr=4) returns ALERT_STATUS");
    pulse_fake_alert(1'b1, 1'b0, 8'h10, 16'h0200);
    @(negedge clk);
    read_reg(3'd4);
    check_flow(avs_readdata[0],     1,        "T6 alert_pending=1",   "fc_inj alert fc=0x10 addr=0x0200");
    check_flow(avs_readdata[1],     1,        "T6 fc_injection=1",    "fc_inj alert fc=0x10 addr=0x0200");
    check_flow(avs_readdata[2],     0,        "T6 cmd_injection=0",   "fc_inj alert fc=0x10 addr=0x0200");
    check_flow(avs_readdata[15:8],  8'h10,    "T6 alert_fc=0x10",     "fc_inj alert fc=0x10 addr=0x0200");
    check_flow(avs_readdata[31:16], 16'h0200, "T6 alert_addr=0x0200", "fc_inj alert fc=0x10 addr=0x0200");

    // -----------------------------------------------------------------------
    // T7: Alert clear via ADDR_ALERT_CLR (word 5)
    //     Write any value to word 5 -> alert_pending clears
    //     Expect: ALERT_STATUS[0]=0 on next read
    // -----------------------------------------------------------------------
    $display("");
    $display("=== T7: Alert clear via ADDR_ALERT_CLR (word 5) ===");
    $display("    [INPUT]  avs_wr(addr=5, data=0x1)  write clears alert_pending");
    $display("    [FLOW ]  ALERT_CLR write -> alert_pending=0 -> ALERT_STATUS[0]=0");
    write_reg(3'd5, 32'h1);
    @(negedge clk);
    read_reg(3'd4);
    check_flow(avs_readdata[0], 0, "T7 alert_pending cleared", "avs_wr(addr=5 data=0x1)");

    // -----------------------------------------------------------------------
    // T8: STATUS register direct read
    //     Read word 2 while bridge is idle (no frame in progress)
    //     Expect: STATUS[0]=1 (bridge_ready), STATUS[1]=0 (frame_active)
    // -----------------------------------------------------------------------
    $display("");
    $display("=== T8: STATUS register read (bridge idle) ===");
    $display("    [INPUT]  avs_rd(addr=2)  bridge is idle after T7");
    $display("    [FLOW ]  STATUS = {30'd0, frame_active, bridge_ready}");
    read_reg(3'd2);
    check_flow(avs_readdata[0], 1, "T8 STATUS bridge_ready=1",   "avs_rd(addr=2) idle");
    check_flow(avs_readdata[1], 0, "T8 STATUS frame_active=0",   "avs_rd(addr=2) idle");

    // -----------------------------------------------------------------------
    // T9: Unmapped register read returns 0xDEADBEEF (word 7)
    //     Expect: avs_readdata=0xDEADBEEF (default case in read mux)
    // -----------------------------------------------------------------------
    $display("");
    $display("=== T9: Unmapped register read returns sentinel 0xDEADBEEF ===");
    $display("    [INPUT]  avs_rd(addr=7)  unmapped word address");
    $display("    [FLOW ]  default case in read mux -> avs_readdata=0xDEADBEEF");
    read_reg(3'd7);
    check_flow(avs_readdata, 32'hDEADBEEF, "T9 unmapped read=0xDEADBEEF",
               "avs_rd(addr=7) no register mapped here");

    // -----------------------------------------------------------------------
    // T10: CMD injection alert overwrites FC injection latch
    //      Pulse alert_valid=1 with fc_inj=0, cmd_inj=1, fc=0x06, addr=0x0500
    //      Expect: ALERT_STATUS reflects the new CMD injection info
    // -----------------------------------------------------------------------
    $display("");
    $display("=== T10: CMD injection alert overwrites existing latch ===");
    $display("    [INPUT]  alert_valid=1  fc_inj=0  cmd_inj=1  fc=0x06  addr=0x0500");
    $display("    [FLOW ]  New alert_valid -> latch overwritten -> avs_rd(addr=4) returns new data");
    pulse_fake_alert(1'b0, 1'b1, 8'h06, 16'h0500);
    @(negedge clk);
    read_reg(3'd4);
    check_flow(avs_readdata[0],     1,        "T10 alert_pending=1",       "cmd_inj alert fc=0x06 addr=0x0500");
    check_flow(avs_readdata[1],     0,        "T10 fc_injection=0",         "cmd_inj alert fc=0x06 addr=0x0500");
    check_flow(avs_readdata[2],     1,        "T10 cmd_injection=1",        "cmd_inj alert fc=0x06 addr=0x0500");
    check_flow(avs_readdata[15:8],  8'h06,    "T10 alert_fc=0x06",          "cmd_inj alert fc=0x06 addr=0x0500");
    check_flow(avs_readdata[31:16], 16'h0500, "T10 alert_addr=0x0500",      "cmd_inj alert fc=0x06 addr=0x0500");
    write_reg(3'd5, 32'h1); // clear for next test

    // -----------------------------------------------------------------------
    // T11: DET_CYCLES counter readback
    //      Send a short frame (SOF -> 0x11 -> 0x22 EOF), wait 4 cycles,
    //      then pulse a fake alert. Read DET_CYCLES (word 6).
    //      Expect: DET_CYCLES in range 1..19 (small, non-zero)
    // -----------------------------------------------------------------------
    $display("");
    $display("=== T11: DET_CYCLES counter readback after alert ===");
    $display("    [INPUT]  SOF -> DATA=0x11 -> DATA=0x22 EOF, wait 4 cycles, then alert_valid=1");
    $display("    [FLOW ]  rx_eof -> det_cnt starts at 1 -> alert_valid captures det_latch -> avs_rd(addr=6)");
    write_reg(3'd0, 32'h0000_0001); // SOF
    push_byte(8'h11, 1'b0);
    push_byte(8'h22, 1'b1);         // EOF — starts det_cnt = 1
    repeat(4) @(negedge clk);
    pulse_fake_alert(1'b1, 1'b0, 8'hAA, 16'h0050);
    @(negedge clk);
    read_reg(3'd6);
    if (avs_readdata[15:0] > 16'd0 && avs_readdata[15:0] < 16'd20) begin
        $display("[PASS] T11 DET_CYCLES in expected range");
        $display("       Input:    SOF->0x11->0x22 EOF, 4-cycle delay, then alert");
        $display("       Expected: DET_CYCLES in 1..19 cycles");
        $display("       Actual:   DET_CYCLES=%0d", avs_readdata[15:0]);
        pass = pass + 1;
    end else begin
        $display("[FAIL] T11 DET_CYCLES out of expected range");
        $display("       Input:    SOF->0x11->0x22 EOF, 4-cycle delay, then alert");
        $display("       Expected: DET_CYCLES in 1..19 cycles");
        $display("       Actual:   DET_CYCLES=%0d", avs_readdata[15:0]);
        fail = fail + 1;
    end
    write_reg(3'd5, 32'h1); // clear alert latch

    // -----------------------------------------------------------------------
    // T12: bridge_ready handshake across two consecutive frames
    //      Frame 1: SOF -> 0xAA -> 0xBB EOF
    //      Frame 2: SOF -> 0xCC -> 0xDD EOF
    //      Expect: bridge_ready=1 and frame_active=0 after each EOF settles
    // -----------------------------------------------------------------------
    $display("");
    $display("=== T12: bridge_ready handshake across two consecutive frames ===");
    $display("    [INPUT]  Frame1: SOF->0xAA->0xBB(EOF)  Frame2: SOF->0xCC->0xDD(EOF)");
    $display("    [FLOW ]  Each EOF -> rx_eof_d -> frame_active=0  bridge_ready=1 (no state leak)");

    write_reg(3'd0, 32'h0000_0001); // SOF frame 1
    push_byte(8'hAA, 1'b0);
    push_byte(8'hBB, 1'b1);         // EOF frame 1
    repeat(3) @(negedge clk);
    check_flow(bridge_ready, 1, "T12a bridge_ready=1 after frame 1 EOF",
               "Frame1 SOF->0xAA->0xBB EOF");
    check_flow(frame_active, 0, "T12a frame_active=0 after frame 1 EOF",
               "Frame1 SOF->0xAA->0xBB EOF");

    write_reg(3'd0, 32'h0000_0001); // SOF frame 2
    push_byte(8'hCC, 1'b0);
    push_byte(8'hDD, 1'b1);         // EOF frame 2
    repeat(3) @(negedge clk);
    check_flow(bridge_ready, 1, "T12b bridge_ready=1 after frame 2 EOF",
               "Frame2 SOF->0xCC->0xDD EOF");
    check_flow(frame_active, 0, "T12b frame_active=0 after frame 2 EOF",
               "Frame2 SOF->0xCC->0xDD EOF");

    // -----------------------------------------------------------------------
    // Summary
    // -----------------------------------------------------------------------
    $display("");
    $display("=== hps_bridge_rx: %0d PASS,  %0d FAIL ===", pass, fail);
    $finish;
end

initial #50000 begin $display("TIMEOUT"); $finish; end

endmodule