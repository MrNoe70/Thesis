// =============================================================================
// tb_hps_bridge_rx.v
//   - VCD waveform dump (open with GTKWave / ModelSim / Questa)
//   - Original 7 tests preserved (T1..T7)
//   - Added: STATUS register direct read
//   - Added: ALERT_STATUS / second alert update (re-latches new info)
//   - Added: DET_CYCLES counter readback after a fake alert
//   - Added: read from an unmapped word returns 0xDEADBEEF
//   - Added: bridge_ready handshake across multiple frames (no leaks)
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
        @(negedge clk); // wait one more cycle for registered readdata to settle
    end
endtask

task check;
    input [63:0] got;
    input [63:0] exp;
    input [255:0] name;
    begin
        if (got===exp) begin
            $display("[PASS] %0s  expected=0x%0h  actual=0x%0h", name, exp, got);
            pass=pass+1;
        end else begin
            $display("[FAIL] %0s  expected=0x%0h  actual=0x%0h", name, exp, got);
            fail=fail+1;
        end
    end
endtask

// Push one byte through the bridge: DATA write then CTRL write
task push_byte;
    input [7:0] b;
    input       eof_flag;
    begin
        write_reg(3'd1, {24'd0, b});
        write_reg(3'd0, eof_flag ? 32'h6 : 32'h4);
    end
endtask

// Pulse a fake alert from the FSM side
task pulse_fake_alert;
    input        is_fc_inj;
    input        is_cmd_inj;
    input [7:0]  afc;
    input [15:0] aaddr;
    begin
        @(negedge clk);
        alert_valid=1; alert_fc_injection=is_fc_inj;
        alert_cmd_injection=is_cmd_inj;
        alert_fc=afc; alert_addr=aaddr;
        @(negedge clk);
        alert_valid=0;
    end
endtask

always #5 clk = ~clk;

initial begin
    // ------------------------------------------------------------------
    // Waveform dump
    // ------------------------------------------------------------------
    $dumpfile("tb_hps_bridge_rx.vcd");
    $dumpvars(0, tb_hps_bridge_rx);

    clk=0; rst_n=0; avs_write=0; avs_read=0;
    avs_address=0; avs_writedata=0;
    alert_valid=0; alert_fc_injection=0;
    alert_cmd_injection=0; alert_fc=0; alert_addr=0;
    repeat(4) @(negedge clk);
    rst_n=1;
    repeat(2) @(negedge clk);

    // ------------------------------------------------------------------
    // T1: bridge_ready = 1 after reset
    // ------------------------------------------------------------------
    check(bridge_ready, 1, "T1_bridge_ready_after_reset");

    // ------------------------------------------------------------------
    // T2: Write whitelist register
    // ------------------------------------------------------------------
    write_reg(3'd3, 32'h00FF_0010); // start=0x0010, end=0x00FF
    @(negedge clk);
    check(whitelist_addr_start, 16'h0010, "T2_wlist_start");
    check(whitelist_addr_end,   16'h00FF, "T2_wlist_end");

    // ------------------------------------------------------------------
    // T3: SOF — write CTRL=0x1 (frame_start, no data)
    // ------------------------------------------------------------------
    write_reg(3'd0, 32'h0000_0001);
    @(negedge clk);
    check(rx_sof, 1, "T3_sof_pulse");
    check(frame_active, 1, "T3_frame_active");
    check(bridge_ready, 0, "T3_bridge_not_ready");

    // ------------------------------------------------------------------
    // T4: Data byte — write DATA then CTRL=0x4
    // ------------------------------------------------------------------
    write_reg(3'd1, 32'h0000_00AB);
    write_reg(3'd0, 32'h0000_0004);
    @(negedge clk);
    check(rx_valid, 1, "T4_rx_valid");
    check(rx_data,  8'hAB, "T4_rx_data");

    // ------------------------------------------------------------------
    // T5: Last byte — CTRL=0x6 (data_valid | frame_end)
    // ------------------------------------------------------------------
    write_reg(3'd1, 32'h0000_00CD);
    write_reg(3'd0, 32'h0000_0006);
    @(negedge clk);
    check(rx_eof, 1, "T5_rx_eof");
    check(rx_data, 8'hCD, "T5_last_byte");
    repeat(3) @(negedge clk);
    check(bridge_ready, 1, "T5_bridge_ready_rearm");
    check(frame_active, 0, "T5_frame_inactive");

    // ------------------------------------------------------------------
    // T6: Alert latch — fake FC injection alert
    // ------------------------------------------------------------------
    pulse_fake_alert(1'b1, 1'b0, 8'h10, 16'h0200);
    @(negedge clk);
    read_reg(3'd4);
    check(avs_readdata[0],     1,         "T6_alert_pending");
    check(avs_readdata[1],     1,         "T6_fc_injection");
    check(avs_readdata[2],     0,         "T6_no_cmd_injection");
    check(avs_readdata[15:8],  8'h10,     "T6_alert_fc");
    check(avs_readdata[31:16], 16'h0200,  "T6_alert_addr");

    // ------------------------------------------------------------------
    // T7: Alert clear (write to ADDR_ALERT_CLR)
    // ------------------------------------------------------------------
    write_reg(3'd5, 32'h1);
    @(negedge clk);
    read_reg(3'd4);
    check(avs_readdata[0], 0, "T7_alert_cleared");

    // ------------------------------------------------------------------
    // T8: STATUS register direct read — bridge_ready=1, frame_active=0
    // ------------------------------------------------------------------
    read_reg(3'd2);
    check(avs_readdata[0], 1, "T8_status_bridge_ready");
    check(avs_readdata[1], 0, "T8_status_frame_inactive");

    // ------------------------------------------------------------------
    // T9: Default register read returns 0xDEADBEEF (unmapped index 7)
    // ------------------------------------------------------------------
    read_reg(3'd7);
    check(avs_readdata, 32'hDEADBEEF, "T9_default_read");

    // ------------------------------------------------------------------
    // T10: Second alert overwrites latched info (CMD injection variant)
    // ------------------------------------------------------------------
    pulse_fake_alert(1'b0, 1'b1, 8'h06, 16'h0500);
    @(negedge clk);
    read_reg(3'd4);
    check(avs_readdata[0],     1,         "T10_alert_pending2");
    check(avs_readdata[1],     0,         "T10_no_fc_inj");
    check(avs_readdata[2],     1,         "T10_cmd_injection");
    check(avs_readdata[15:8],  8'h06,     "T10_alert_fc2");
    check(avs_readdata[31:16], 16'h0500,  "T10_alert_addr2");
    write_reg(3'd5, 32'h1); // clear

    // ------------------------------------------------------------------
    // T11: DET_CYCLES counter — drive a short frame, then pulse an
    // alert a few cycles later, then read register 6.
    // ------------------------------------------------------------------
    // SOF
    write_reg(3'd0, 32'h0000_0001);
    // One data byte
    push_byte(8'h11, 1'b0);
    // Last byte with EOF — kicks off det_cnt = 1
    push_byte(8'h22, 1'b1);
    // Let a few cycles pass to simulate FSM latency
    repeat(4) @(negedge clk);
    pulse_fake_alert(1'b1, 1'b0, 8'hAA, 16'h0050);
    @(negedge clk);
    read_reg(3'd6);
    // det_latch should be > 0 and small (a handful of cycles)
    if (avs_readdata[15:0] > 16'd0 && avs_readdata[15:0] < 16'd20) begin
        $display("[PASS] T11_det_cycles_in_range  expected=1..19  actual=%0d",
                 avs_readdata[15:0]);
        pass=pass+1;
    end else begin
        $display("[FAIL] T11_det_cycles_in_range  expected=1..19  actual=%0d",
                 avs_readdata[15:0]);
        fail=fail+1;
    end
    write_reg(3'd5, 32'h1); // clear alert latch

    // ------------------------------------------------------------------
    // T12: bridge_ready handshake across two consecutive frames
    // ------------------------------------------------------------------
    write_reg(3'd0, 32'h0000_0001); // SOF
    push_byte(8'hAA, 1'b0);
    push_byte(8'hBB, 1'b1);         // EOF
    repeat(3) @(negedge clk);
    check(bridge_ready, 1, "T12a_ready_after_frame1");

    write_reg(3'd0, 32'h0000_0001); // second SOF
    push_byte(8'hCC, 1'b0);
    push_byte(8'hDD, 1'b1);         // EOF
    repeat(3) @(negedge clk);
    check(bridge_ready, 1, "T12b_ready_after_frame2");
    check(frame_active, 0, "T12b_inactive_after_frame2");

    $display("\n=== hps_bridge_rx: %0d PASS, %0d FAIL ===", pass, fail);
    $finish;
end

initial #50000 begin
    $display("TIMEOUT"); $finish;
end
endmodule
