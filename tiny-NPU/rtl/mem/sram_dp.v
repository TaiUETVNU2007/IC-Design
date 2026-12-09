// =============================================================================
// True Dual-Port SRAM - BRAM Inferred for Xilinx (Verilog-2001)
// =============================================================================
`default_nettype none

module sram_dp #(
    parameter DEPTH  = 4096,
    parameter WIDTH  = 8,
    parameter ADDR_W = (DEPTH <= 2)     ? 1  :
                       (DEPTH <= 4)     ? 2  :
                       (DEPTH <= 8)     ? 3  :
                       (DEPTH <= 16)    ? 4  :
                       (DEPTH <= 32)    ? 5  :
                       (DEPTH <= 64)    ? 6  :
                       (DEPTH <= 128)   ? 7  :
                       (DEPTH <= 256)   ? 8  :
                       (DEPTH <= 512)   ? 9  :
                       (DEPTH <= 1024)  ? 10 :
                       (DEPTH <= 2048)  ? 11 :
                       (DEPTH <= 4096)  ? 12 :
                       (DEPTH <= 8192)  ? 13 :
                       (DEPTH <= 16384) ? 14 :
                       (DEPTH <= 32768) ? 15 : 16
)(
    input  wire                 clk,
    // Port A
    input  wire                 en_a,
    input  wire                 we_a,
    input  wire  [ADDR_W-1:0]   addr_a,
    input  wire  [WIDTH-1:0]    din_a,
    output reg   [WIDTH-1:0]    dout_a,
    // Port B
    input  wire                 en_b,
    input  wire                 we_b,
    input  wire  [ADDR_W-1:0]   addr_b,
    input  wire  [WIDTH-1:0]    din_b,
    output reg   [WIDTH-1:0]    dout_b
);

    (* ram_style = "block" *) reg [WIDTH-1:0] mem [0:DEPTH-1];

    // Port A: write-first
    always @(posedge clk) begin
        if (en_a) begin
            if (we_a) begin
                mem[addr_a] <= din_a;
                dout_a      <= din_a;
            end else begin
                dout_a <= mem[addr_a];
            end
        end
    end

    // Port B: write-first
    always @(posedge clk) begin
        if (en_b) begin
            if (we_b) begin
                mem[addr_b] <= din_b;
                dout_b      <= din_b;
            end else begin
                dout_b <= mem[addr_b];
            end
        end
    end

`ifndef SYNTHESIS
    // Initialize memory to 0 in simulation to avoid 'X' propagation in SimVision
    integer idx;
    initial begin
        dout_a = {WIDTH{1'b0}};
        dout_b = {WIDTH{1'b0}};
        for (idx = 0; idx < DEPTH; idx = idx + 1) begin
            mem[idx] = {WIDTH{1'b0}};
        end
    end

    // Assertions
    always @(posedge clk) begin
        if (en_a && (addr_a >= DEPTH)) begin
            $display("ERROR: SRAM Port A address out of bounds: %0d >= %0d", addr_a, DEPTH);
        end
        if (en_b && (addr_b >= DEPTH)) begin
            $display("ERROR: SRAM Port B address out of bounds: %0d >= %0d", addr_b, DEPTH);
        end
    end
`endif

endmodule

`default_nettype wire
