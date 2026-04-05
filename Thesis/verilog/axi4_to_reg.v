// =============================================================================
// axi4_to_reg.v  
// AXI4 Lightweight Master → Simple Register Interface Adapter
//
// Fix: reg_address was driven by both write and read always blocks.
// Solution: separate wr_address and rd_address registers, muxed on output.
// =============================================================================

module axi4_to_reg (
    input  wire        clk,
    input  wire        rst_n,

    // AXI4 Write Address Channel
    input  wire [20:0] awaddr,
    input  wire        awvalid,
    output reg         awready,

    // AXI4 Write Data Channel
    input  wire [31:0] wdata,
    input  wire        wvalid,
    output reg         wready,

    // AXI4 Write Response Channel
    output reg  [11:0] bid,
    output reg  [1:0]  bresp,
    output reg         bvalid,
    input  wire        bready,

    // AXI4 Read Address Channel
    input  wire [20:0] araddr,
    input  wire        arvalid,
    output reg         arready,

    // AXI4 Read Data Channel
    output reg  [11:0] rid,
    output reg  [31:0] rdata,
    output reg  [1:0]  rresp,
    output reg         rlast,
    output reg         rvalid,
    input  wire        rready,

    // Simple register interface output
    output reg         reg_write,
    output reg         reg_read,
    output reg  [2:0]  reg_address,  // muxed from wr/rd address
    output reg  [31:0] reg_wdata,
    input  wire [31:0] reg_rdata
);

// ---------------------------------------------------------------------------
// Separate address registers for write and read paths
// ---------------------------------------------------------------------------
reg [2:0] wr_addr_lat;   // latched write word address
reg [2:0] rd_addr_lat;   // latched read word address

// ---------------------------------------------------------------------------
// Write state machine
// ---------------------------------------------------------------------------
localparam WR_IDLE = 2'd0;
localparam WR_DATA = 2'd1;
localparam WR_RESP = 2'd2;

reg [1:0] wr_state;

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        wr_state    <= WR_IDLE;
        wr_addr_lat <= 3'd0;
        awready     <= 1'b0;
        wready      <= 1'b0;
        bvalid      <= 1'b0;
        bresp       <= 2'b00;
        bid         <= 12'd0;
        reg_write   <= 1'b0;
        reg_wdata   <= 32'd0;
    end else begin
        reg_write <= 1'b0;
        awready   <= 1'b0;
        wready    <= 1'b0;

        case (wr_state)
            WR_IDLE: begin
                if (awvalid) begin
                    awready     <= 1'b1;
                    wr_addr_lat <= awaddr[4:2];
                    wr_state    <= WR_DATA;
                end
            end

            WR_DATA: begin
                if (wvalid) begin
                    wready    <= 1'b1;
                    reg_write <= 1'b1;
                    reg_wdata <= wdata;
                    bvalid    <= 1'b1;
                    bresp     <= 2'b00;
                    wr_state  <= WR_RESP;
                end
            end

            WR_RESP: begin
                wready <= 1'b0;
                if (bready && bvalid) begin
                    bvalid   <= 1'b0;
                    wr_state <= WR_IDLE;
                end
            end

            default: wr_state <= WR_IDLE;
        endcase
    end
end

// ---------------------------------------------------------------------------
// Read state machine
// ---------------------------------------------------------------------------
localparam RD_IDLE = 2'd0;
localparam RD_WAIT = 2'd1;
localparam RD_DATA = 2'd2;

reg [1:0] rd_state;

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        rd_state    <= RD_IDLE;
        rd_addr_lat <= 3'd0;
        arready     <= 1'b0;
        rvalid      <= 1'b0;
        rlast       <= 1'b0;
        rresp       <= 2'b00;
        rid         <= 12'd0;
        rdata       <= 32'd0;
        reg_read    <= 1'b0;
    end else begin
        reg_read <= 1'b0;
        arready  <= 1'b0;

        case (rd_state)
            RD_IDLE: begin
                if (arvalid) begin
                    arready     <= 1'b1;
                    rd_addr_lat <= araddr[4:2];
                    reg_read    <= 1'b1;
                    rd_state    <= RD_WAIT;
                end
            end

            // Wait one cycle for reg_rdata to be valid
            RD_WAIT: begin
                rdata    <= reg_rdata;
                rvalid   <= 1'b1;
                rlast    <= 1'b1;
                rresp    <= 2'b00;
                rd_state <= RD_DATA;
            end

            RD_DATA: begin
                if (rvalid && rready) begin
                    rvalid   <= 1'b0;
                    rlast    <= 1'b0;
                    rd_state <= RD_IDLE;
                end
            end

            default: rd_state <= RD_IDLE;
        endcase
    end
end

// ---------------------------------------------------------------------------
// Mux reg_address: write path takes priority when both active (rare)
// ---------------------------------------------------------------------------
always @(*) begin
    if (reg_write)
        reg_address = wr_addr_lat;
    else
        reg_address = rd_addr_lat;
end

endmodule