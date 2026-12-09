// =============================================================================
// NPU Package (Verilog-2001 Header) - Global parameters and utility functions
// Include inside modules that use saturate_i8 / requantize / sat_add_i32.
// =============================================================================
`ifndef NPU_PKG_VH
`define NPU_PKG_VH

    // =========================================================================
    // Data Widths & Configuration
    // =========================================================================
    localparam NUM_MACS      = 16 * 16; // 256
    localparam INTER_W       = 16;      // INT16 intermediates
    localparam AXI_DATA_W    = 128;     // AXI data bus width
    localparam AXI_ADDR_W    = 32;
    localparam AXI_STRB_W    = AXI_DATA_W / 8;
    localparam AXI_ID_W      = 4;
    localparam AXIL_DATA_W   = 32;
    localparam AXIL_ADDR_W   = 32;

    // =========================================================================
    // Utility Functions
    // =========================================================================

    // Saturate to signed 8-bit range
    function signed [7:0] saturate_i8;
        input signed [31:0] val;
        begin
            if (val > 32'sd127)
                saturate_i8 = 8'sd127;
            else if (val < -32'sd128)
                saturate_i8 = -8'sd128;
            else
                saturate_i8 = val[7:0];
        end
    endfunction

    function signed [15:0] saturate_i16;
        input signed [31:0] val;
        begin
            if (val > 32'sd32767)
                saturate_i16 = 16'sd32767;
            else if (val < -32'sd32768)
                saturate_i16 = -16'sd32768;
            else
                saturate_i16 = val[15:0];
        end
    endfunction

    // Requantize: (acc * scale) >> shift with round-to-nearest, clamp to int8
    function signed [7:0] requantize;
        input signed [31:0] acc;
        input        [7:0]  scale;
        input        [7:0]  shift;
        reg signed [63:0] product;
        reg signed [63:0] rounded;
        reg signed [31:0] shifted;
        begin
            product = {{32{acc[31]}}, acc} * {56'd0, scale};

            // Round-to-nearest: add (1 << (shift-1)) before shifting
            if (shift > 8'd0)
                rounded = product + (64'sd1 <<< (shift - 8'd1));
            else
                rounded = product;

            shifted = rounded >>> shift;
            requantize = saturate_i8(shifted);
        end
    endfunction

    // Saturating 32-bit add
    function signed [31:0] sat_add_i32;
        input signed [31:0] a;
        input signed [31:0] b;
        reg signed [32:0] sum;
        begin
            sum = {a[31], a} + {b[31], b};
            if (sum > 33'sd2147483647)
                sat_add_i32 = 32'sd2147483647;
            else if (sum < -33'sd2147483648)
                sat_add_i32 = -32'sd2147483648;
            else
                sat_add_i32 = sum[31:0];
        end
    endfunction

`endif
