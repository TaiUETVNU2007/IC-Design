// =============================================================================
// ISA Package (Verilog-2001 Header) - Microcode opcode and flag definitions
// =============================================================================
`ifndef ISA_PKG_VH
`define ISA_PKG_VH

    localparam INSTR_W = 128;

    // =========================================================================
    // Opcodes
    // =========================================================================
    localparam [7:0] OP_NOP       = 8'd0;
    localparam [7:0] OP_DMA_LOAD  = 8'd1;
    localparam [7:0] OP_DMA_STORE = 8'd2;
    localparam [7:0] OP_GEMM      = 8'd3;
    localparam [7:0] OP_VEC       = 8'd4;
    localparam [7:0] OP_SOFTMAX   = 8'd5;
    localparam [7:0] OP_LAYERNORM = 8'd6;
    localparam [7:0] OP_GELU      = 8'd7;
    localparam [7:0] OP_KV_APPEND = 8'd8;
    localparam [7:0] OP_KV_READ   = 8'd9;
    localparam [7:0] OP_BARRIER   = 8'd10;
    localparam [7:0] OP_RMSNORM   = 8'd11;
    localparam [7:0] OP_ROPE      = 8'd12;
    localparam [7:0] OP_SILU      = 8'd13;
    localparam [7:0] OP_END       = 8'd255;

    // =========================================================================
    // Flag Bits
    // =========================================================================
    localparam FLAG_TRANSPOSE_B = 0;
    localparam FLAG_BIAS_EN     = 1;
    localparam FLAG_REQUANT     = 2;
    localparam FLAG_RELU        = 3;
    localparam FLAG_CAUSAL_MASK = 4;
    localparam FLAG_ACCUMULATE  = 5;
    localparam FLAG_PINGPONG    = 6;

`endif
