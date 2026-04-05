// =============================================================================
// tb_modbus_ids_top.v  (v4 - matches modbus_ids_top v2)
// TC1 - Valid FC=03 Read (no alert)
// TC2 - FC=06 Write authorized addr (no alert)
// TC3 - FC=06 Write unauthorized addr (CMD injection)
// TC4 - Unknown FC=0xAA (FC injection, HEX shows AA)
// TC5 - ARP frame (parse_error latched, no FSM alert)
// TC6 - SW[0] clears alert latch
// =============================================================================
`timescale 1ns/1ps

module tb_modbus_ids_top;

reg        CLOCK_50, hps_fpga_reset_n;
reg        avs_s0_write, avs_s0_read;
reg [2:0]  avs_s0_address;
reg [31:0] avs_s0_writedata;
reg [0:0]  SW;

wire [31:0] avs_s0_readdata;
wire [9:0]  LEDR;
wire [6:0]  HEX0, HEX1, HEX2, HEX3, HEX4, HEX5;
wire [2:0]  probe_fsm_state;
wire        probe_frame_done, probe_is_modbus;
wire        probe_alert_valid;
wire [7:0]  probe_function_code;
wire [15:0] probe_data_address;

// Tie unused Platform Designer port
wire h2f_dummy = 1'b0;

modbus_ids_top dut (
    .CLOCK_50(CLOCK_50),
    .hps_fpga_reset_n(hps_fpga_reset_n),
    .h2f_lw_axi_master_awvalid(h2f_dummy),
    .avs_s0_write(avs_s0_write),
    .avs_s0_read(avs_s0_read),
    .avs_s0_address(avs_s0_address),
    .avs_s0_writedata(avs_s0_writedata),
    .avs_s0_readdata(avs_s0_readdata),
    .LEDR(LEDR),
    .HEX0(HEX0), .HEX1(HEX1), .HEX2(HEX2), .HEX3(HEX3),
    .HEX4(HEX4), .HEX5(HEX5),
    .SW(SW),
    .probe_fsm_state(probe_fsm_state),
    .probe_frame_done(probe_frame_done),
    .probe_is_modbus(probe_is_modbus),
    .probe_alert_valid(probe_alert_valid),
    .probe_function_code(probe_function_code),
    .probe_data_address(probe_data_address)
);

initial CLOCK_50 = 0;
always #10 CLOCK_50 = ~CLOCK_50;

reg [7:0] frame[0:79];

task build_modbus_frame;
    input [7:0] fc; input [15:0] addr, val;
    integer j;
    begin
        for(j=0;j<80;j=j+1) frame[j]=8'h00;
        frame[12]=8'h08; frame[13]=8'h00;
        frame[23]=8'h06;
        frame[36]=8'h01; frame[37]=8'hF6;
        frame[56]=8'h00; frame[57]=8'h00;
        frame[60]=8'h01; frame[61]=fc;
        frame[62]=addr[15:8]; frame[63]=addr[7:0];
        frame[64]=val[15:8];  frame[65]=val[7:0];
    end
endtask

task avs_wr;
    input [2:0] a; input [31:0] d;
    begin
        @(negedge CLOCK_50); avs_s0_write=1; avs_s0_read=0;
        avs_s0_address=a; avs_s0_writedata=d;
        @(posedge CLOCK_50); #1; avs_s0_write=0;
    end
endtask

task do_sof; begin avs_wr(3'd0,32'h1); @(posedge CLOCK_50);#1; end endtask
task hb; input [7:0] b; input eof;
    begin avs_wr(3'd1,{24'd0,b}); avs_wr(3'd0,eof?32'h6:32'h4); @(posedge CLOCK_50);#1; end
endtask

task send_frame;
    integer k;
    begin
        do_sof();
        for(k=0;k<65;k=k+1) hb(frame[k],0);
        hb(frame[65],1);
        repeat(15) @(posedge CLOCK_50); #1;
    end
endtask

initial begin
    $dumpfile("tb_modbus_ids_top.vcd");
    $dumpvars(0, tb_modbus_ids_top);
    hps_fpga_reset_n=0; SW=0;
    avs_s0_write=0; avs_s0_read=0; avs_s0_address=0; avs_s0_writedata=0;
    repeat(4) @(posedge CLOCK_50); hps_fpga_reset_n=1;
    repeat(2) @(posedge CLOCK_50);
    avs_wr(3'd3,{16'h00FF,16'h0000}); // whitelist 0x0000-0x00FF
    repeat(2) @(posedge CLOCK_50);

    // TC1: FC=03 Read (no alert)
    $display("\n=== TC1: FC=03 Read (no alert) ===");
    build_modbus_frame(8'h03,16'h0010,16'h0005);
    send_frame();
    $display("  is_modbus=%b LEDR[0](alert)=%b",probe_is_modbus,LEDR[0]);
    if (!LEDR[0]) $display("  PASS"); else $display("  FAIL");
    repeat(3) @(posedge CLOCK_50);

    // TC2: FC=06 Write authorized
    $display("\n=== TC2: FC=06 Write addr=0x0010 (authorized) ===");
    build_modbus_frame(8'h06,16'h0010,16'h0001);
    send_frame();
    $display("  LEDR[0]=%b LEDR[2]=%b",LEDR[0],LEDR[2]);
    if (!LEDR[0]) $display("  PASS"); else $display("  FAIL");
    repeat(3) @(posedge CLOCK_50);

    // TC3: FC=06 Write unauthorized (CMD injection)
    $display("\n=== TC3: FC=06 Write addr=0x0200 (CMD injection) ===");
    build_modbus_frame(8'h06,16'h0200,16'h0001);
    send_frame();
    $display("  LEDR[0](any)=%b LEDR[1](fc_inj)=%b LEDR[2](cmd_inj)=%b",
             LEDR[0],LEDR[1],LEDR[2]);
    if (LEDR[0] && !LEDR[1] && LEDR[2]) $display("  PASS"); else $display("  FAIL");

    // Clear latch with SW[0]
    @(negedge CLOCK_50); SW=1; @(posedge CLOCK_50); #1; SW=0;
    repeat(3) @(posedge CLOCK_50);

    // TC4: Unknown FC=0xAA (FC injection)
    $display("\n=== TC4: FC=0xAA (FC injection) ===");
    build_modbus_frame(8'hAA,16'h0010,16'h0000);
    send_frame();
    $display("  LEDR[0]=%b LEDR[1](fc_inj)=%b LEDR[2](cmd_inj)=%b HEX1=%07b HEX0=%07b",
             LEDR[0],LEDR[1],LEDR[2],HEX1,HEX0);
    if (LEDR[0] && LEDR[1] && !LEDR[2]) $display("  PASS"); else $display("  FAIL");

    // TC5: ARP frame (parse_error, no new alert)
    // First clear the TC4 alert latch
    $display("\n=== TC5: ARP frame (parse_error latched, no alert) ===");
    @(negedge CLOCK_50); SW=1; @(posedge CLOCK_50); #1; SW=0;
    repeat(2) @(posedge CLOCK_50);
    build_modbus_frame(8'h03,16'h0010,16'h0005);
    frame[12]=8'h08; frame[13]=8'h06; // ARP
    send_frame();
    $display("  is_modbus=%b parse_err(LEDR3)=%b LEDR[0](alert)=%b",
             probe_is_modbus,LEDR[3],LEDR[0]);
    if (!probe_is_modbus && LEDR[3] && !LEDR[0]) $display("  PASS");
    else $display("  FAIL");

    // TC6: SW[0] clears latch (test latch persistence then clear)
    $display("\n=== TC6: SW[0] clears alert latch ===");
    // Generate a fresh alert
    build_modbus_frame(8'h06,16'h0300,16'h0001);
    send_frame();
    repeat(3) @(posedge CLOCK_50);
    $display("  Before clear: LEDR[0]=%b",LEDR[0]);
    @(negedge CLOCK_50); SW=1; @(posedge CLOCK_50); #1; SW=0;
    repeat(2) @(posedge CLOCK_50);
    $display("  After  clear: LEDR[0]=%b",LEDR[0]);
    if (!LEDR[0]) $display("  PASS"); else $display("  FAIL");

    $display("\n=== Integration testbench complete ===");
    $finish;
end
initial begin #3000000; $display("TIMEOUT"); $finish; end
endmodule