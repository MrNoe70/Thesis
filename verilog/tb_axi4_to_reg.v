`timescale 1ns/1ps
module tb_axi4_to_reg;
reg clk, rst_n;
reg [20:0] awaddr, araddr;
reg awvalid, wvalid, bready, arvalid, rready;
reg [31:0] wdata, reg_rdata;
wire awready, wready, bvalid, arready, rvalid, rlast;
wire [11:0] bid, rid; wire [1:0] bresp, rresp;
wire [31:0] rdata;
wire reg_write, reg_read;
wire [2:0] reg_address;
wire [31:0] reg_wdata;

axi4_to_reg dut(
    .clk(clk),.rst_n(rst_n),
    .awaddr(awaddr),.awvalid(awvalid),.awready(awready),
    .wdata(wdata),.wvalid(wvalid),.wready(wready),
    .bid(bid),.bresp(bresp),.bvalid(bvalid),.bready(bready),
    .araddr(araddr),.arvalid(arvalid),.arready(arready),
    .rid(rid),.rdata(rdata),.rresp(rresp),.rlast(rlast),
    .rvalid(rvalid),.rready(rready),
    .reg_write(reg_write),.reg_read(reg_read),
    .reg_address(reg_address),.reg_wdata(reg_wdata),.reg_rdata(reg_rdata)
);

integer pass=0,fail=0,t;
// Capture reg interface signals when they pulse
reg cap_write, cap_read;
reg [2:0] cap_waddr, cap_raddr;
reg [31:0] cap_wdata;

always @(posedge clk) begin
    if(reg_write) begin cap_write<=1; cap_waddr<=reg_address; cap_wdata<=reg_wdata; end
    if(reg_read)  begin cap_read<=1;  cap_raddr<=reg_address; end
end

always #5 clk=~clk;
task check; input [63:0] g,e; input [127:0] n;
    begin if(g===e) begin $display("PASS: %s=0x%0h",n,g); pass=pass+1; end
    else begin $display("FAIL: %s got=0x%0h exp=0x%0h",n,g,e); fail=fail+1; end end
endtask

task axi_write; input [20:0] addr; input [31:0] data;
begin
    cap_write=0;
    @(negedge clk); awaddr=addr; awvalid=1;
    for(t=0;t<50;t=t+1) begin @(negedge clk); if(awready) begin awvalid=0; t=99; end end
    wdata=data; wvalid=1;
    for(t=0;t<50;t=t+1) begin @(negedge clk); if(wready) begin wvalid=0; t=99; end end
    bready=1;
    for(t=0;t<50;t=t+1) begin @(negedge clk); if(!bvalid) begin bready=0; t=99; end end
end endtask

task axi_read; input [20:0] addr;
begin
    cap_read=0;
    @(negedge clk); araddr=addr; arvalid=1;
    for(t=0;t<50;t=t+1) begin @(negedge clk); if(arready) begin arvalid=0; t=99; end end
    rready=1;
    for(t=0;t<50;t=t+1) begin @(negedge clk); if(rvalid) begin rready=0; t=99; end end
    repeat(3) @(negedge clk);
end endtask

initial begin
    clk=0; rst_n=0; awaddr=0; awvalid=0; wdata=0; wvalid=0; bready=0;
    araddr=0; arvalid=0; rready=0; reg_rdata=0;
    cap_write=0; cap_read=0; cap_waddr=0; cap_raddr=0; cap_wdata=0;
    repeat(4) @(negedge clk); rst_n=1; repeat(2) @(negedge clk);

    // T1: Write word addr 1
    axi_write(21'h00004, 32'hDEADCAFE);
    repeat(2) @(negedge clk);
    check(cap_write, 1,            "T1_reg_write_fired");
    check(cap_waddr, 3'd1,         "T1_reg_addr=1");
    check(cap_wdata, 32'hDEADCAFE, "T1_wdata");

    // T2: Write word addr 3
    axi_write(21'h0000C, 32'hBEEF1234);
    repeat(2) @(negedge clk);
    check(cap_waddr, 3'd3,         "T2_addr=3");
    check(cap_wdata, 32'hBEEF1234, "T2_wdata");

    // T3: Read word addr 2
    reg_rdata=32'hABCDEF01;
    axi_read(21'h00008);
    check(cap_read,  1,            "T3_reg_read_fired");
    check(cap_raddr, 3'd2,         "T3_addr=2");
    check(rdata,     32'hABCDEF01, "T3_rdata");
    check(rresp,     2'b00,        "T3_rresp");

    // T4: Write word addr 0
    axi_write(21'h00000, 32'h00000001);
    repeat(2) @(negedge clk);
    check(cap_waddr, 3'd0, "T4_addr=0");
    check(cap_wdata, 32'h1,"T4_ctrl");

    $display("\n=== axi4_to_reg: %0d PASS, %0d FAIL ===",pass,fail);
    $finish;
end
initial #20000 begin $display("TIMEOUT"); $finish; end
endmodule
