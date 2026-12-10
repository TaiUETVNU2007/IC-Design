// =============================================================================
// npu_defs.vh — Common Verilog-2001 Constants & Flag Definitions
// Pure IEEE 1364-2001 Verilog (no SystemVerilog packages or types)
// =============================================================================
`ifndef NPU_DEFS_VH
`define NPU_DEFS_VH

// Systolic Array Default Dimensions
`define NPU_ARRAY_M       16
`define NPU_ARRAY_N       16
`define NPU_DATA_W        8
`define NPU_ACC_W         32
`define NPU_SRAM_ADDR_W   16

// GEMM Command Flag Bit Positions (in cmd_flags[7:0])
`define FLAG_TRANSPOSE_B  0
`define FLAG_BIAS_EN      1
`define FLAG_REQUANT      2
`define FLAG_RELU         3
`define FLAG_CAUSAL_MASK  4
`define FLAG_ACCUMULATE   5
`define FLAG_PINGPONG     6

`endif // NPU_DEFS_VH
