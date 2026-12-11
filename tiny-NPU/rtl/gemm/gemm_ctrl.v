// =============================================================================
// GEMM Controller - Tiled data flow for systolic array (Verilog-2001)
// Loads A and B matrices from SRAM into internal buffers, then streams
// staggered data into the systolic array and stores requantized results.
// Supports M/N/K tiling for dimensions exceeding the 16x16 systolic array.
// K-tiling uses an external ACC SRAM to accumulate int32 partial sums
// across K-tiles before final requantization.
// Supports INT8 and FP16 data types.
// =============================================================================
`default_nettype none

module gemm_ctrl #(
    parameter ARRAY_M     = 16,
    parameter ARRAY_N     = 16,
    parameter DATA_W      = 8,
    parameter ACC_W       = 32,
    parameter SRAM_ADDR_W = 16
)(
    input  wire                              clk,
    input  wire                              rst_n,
    // giao tiep giua cpu va IP core gemm
    // Command interface
    input  wire                              cmd_valid,
    input  wire  [15:0]                      cmd_src0,
    input  wire  [15:0]                      cmd_src1,
    input  wire  [15:0]                      cmd_dst,
    input  wire  [15:0]                      cmd_M,
    input  wire  [15:0]                      cmd_N,
    input  wire  [15:0]                      cmd_K,
    input  wire  [7:0]                       cmd_flags,
    input  wire  [15:0]                      cmd_imm,
    input  wire                              cmd_dtype,    // 0=INT8, 1=FP16
    // giao tiep giua SRAM va gemm_ctrl
    // SRAM read port (one byte per cycle, 1-cycle read latency)
    output reg                               sram_rd_en,
    output reg   [SRAM_ADDR_W-1:0]           sram_rd_addr,
    input  wire  [DATA_W-1:0]                sram_rd_data,
    // SRAM write port (one byte per cycle, no latency)
    output reg                               sram_wr_en,
    output reg   [SRAM_ADDR_W-1:0]           sram_wr_addr,
    output reg   [DATA_W-1:0]                sram_wr_data,

    // ACC SRAM interface (for K-tiling accumulation)
    output reg                               acc_rd_en,
    output reg   [7:0]                       acc_rd_addr,
    input  wire  signed [ACC_W-1:0]          acc_rd_data,
    output reg                               acc_wr_en,
    output reg   [7:0]                       acc_wr_addr,
    output reg   signed [ACC_W-1:0]          acc_wr_data,
    // khi su dung verilog 2001 , phai dai phang sang day 1D 
    // Systolic array interface (packed Verilog-2001 ports keeping original names)
    output reg                               sa_clear,
    output reg                               sa_en,
    // sa_a_col , sa_a_row khoảng 16x8 bit ( 16 byte tương đương 16 ô)
    // sử dụng để đẩy data sang bên lề trái và lề trên 
    output reg   [ARRAY_M*DATA_W-1:0]        sa_a_col,
    output reg   [ARRAY_N*DATA_W-1:0]        sa_b_row,
    // 256x32 bit của systoclic array , là input 
    input  wire  [ARRAY_M*ARRAY_N*ACC_W-1:0] sa_acc,

    // FP16 systolic array interface
    output wire                              dtype_fp16,
    output reg   [ARRAY_M*16-1:0]            sa_a_col_fp16,
    output reg   [ARRAY_N*16-1:0]            sa_b_row_fp16,

    // Status
    output reg                               busy,
    output reg                               done
);

    `include "npu_pkg.vh"
    `include "isa_pkg.vh"
    `include "fp16_utils_pkg.vh"

    // =========================================================================
    // State machine
    // =========================================================================
    localparam [3:0]
        ST_IDLE       = 4'd0,
        ST_SETUP      = 4'd1,
        ST_TILE_SETUP = 4'd2,
        ST_LOAD_A     = 4'd3,
        ST_LOAD_B     = 4'd4,
        ST_CLEAR      = 4'd5,
        ST_STREAM     = 4'd6,
        ST_STORE      = 4'd7,
        ST_TILE_NEXT  = 4'd8,
        ST_DONE       = 4'd9;

    reg [3:0] state, state_next;

    // =========================================================================
    // Registered command fields
    // =========================================================================
    reg [15:0] r_src0, r_src1, r_dst;
    reg [15:0] r_M, r_N, r_K;
    reg        r_transpose_b;
    reg        r_do_requant;
    reg [7:0]  r_scale, r_shift;

    // Effective dimensions for current tile (clamped to array size)
    reg [4:0]  m_eff, n_eff, k_eff;

    // =========================================================================
    // Tile counters (optimized: widened from 4-bit to 8-bit to support dims >= 256)
    // =========================================================================
    reg [7:0]  m_tile_r, n_tile_r, k_tile_r;     // current tile indices
    reg [7:0]  m_tiles_r, n_tiles_r, k_tiles_r;  // total tiles per dimension

    // Tile base addresses (precomputed in ST_TILE_SETUP)
    reg [15:0] a_tile_base, b_tile_base, c_tile_base;

    // Store phase for 2-phase ACC read-modify-write
    reg        store_phase;

    // =========================================================================
    // Internal buffers: A[ARRAY_M][ARRAY_N], B[ARRAY_N][ARRAY_N] (flattened 1D)
    // =========================================================================
    reg signed [DATA_W-1:0] buf_a [0:ARRAY_M*ARRAY_N-1];
    reg signed [DATA_W-1:0] buf_b [0:ARRAY_N*ARRAY_N-1];

    // FP16 buffers
    reg signed [15:0] buf_a_fp16 [0:ARRAY_M*ARRAY_N-1];
    reg signed [15:0] buf_b_fp16 [0:ARRAY_N*ARRAY_N-1];

    // FP16 mode register
    reg        r_dtype;    // 0=INT8, 1=FP16
    reg        load_byte;  // 0=low byte, 1=high byte (FP16 mode)
    reg        store_byte; // 0=low byte, 1=high byte (FP16 store)
    reg [7:0]  lo_byte;    // temp storage for low byte during FP16 load
    // Counters
    reg [4:0]  load_row, load_col;  // row/col for LOAD_A and LOAD_B
    reg        load_phase;          // 0=issue read, 1=capture data
    reg [5:0]  stream_cnt;          // streaming cycle counter
    reg [5:0]  stream_total;        // k_eff + m_eff + n_eff - 1
    reg [4:0]  store_row, store_col;

    // =========================================================================
    // State register
    // =========================================================================
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            state <= ST_IDLE;
        else
            state <= state_next;
    end

    // =========================================================================
    // Helper: does this GEMM need multi-K-tile accumulation?
    // =========================================================================
    wire multi_k      = (k_tiles_r > 8'd1);
    wire last_k_tile  = (k_tile_r == k_tiles_r - 8'd1);
    wire first_k_tile = (k_tile_r == 8'd0);

    // =========================================================================
    // Next-state logic
    // =========================================================================
    always @(*) begin
        state_next = state;

        case (state)
            ST_IDLE: begin
                if (cmd_valid)
                    state_next = ST_SETUP;
            end

            ST_SETUP: begin
                state_next = ST_TILE_SETUP;
            end

            ST_TILE_SETUP: begin
                state_next = ST_LOAD_A;
            end

            ST_LOAD_A: begin
                if (r_dtype) begin
                    if (load_phase && load_byte && load_row == m_eff - 5'd1 && load_col == k_eff - 5'd1)
                        state_next = ST_LOAD_B;
                end else begin
                    if (load_phase && load_row == m_eff - 5'd1 && load_col == k_eff - 5'd1)
                        state_next = ST_LOAD_B;
                end
            end

            ST_LOAD_B: begin
                if (r_dtype) begin
                    if (load_phase && load_byte && load_row == k_eff - 5'd1 && load_col == n_eff - 5'd1)
                        state_next = ST_CLEAR;
                end else begin
                    if (load_phase && load_row == k_eff - 5'd1 && load_col == n_eff - 5'd1)
                        state_next = ST_CLEAR;
                end
            end

            ST_CLEAR: begin
                state_next = ST_STREAM;
            end

            ST_STREAM: begin
                if (stream_cnt == stream_total)
                    state_next = ST_STORE;
            end

            ST_STORE: begin
                if (!multi_k) begin
                    if (r_dtype) begin
                        if (store_byte && store_row == m_eff - 5'd1 && store_col == n_eff - 5'd1)
                            state_next = ST_TILE_NEXT;
                    end else begin
                        if (store_row == m_eff - 5'd1 && store_col == n_eff - 5'd1)
                            state_next = ST_TILE_NEXT;
                    end
                end else begin
                    if (first_k_tile) begin
                        if (store_row == m_eff - 5'd1 && store_col == n_eff - 5'd1)
                            state_next = ST_TILE_NEXT;
                    end else begin
                        if (r_dtype) begin
                            if (last_k_tile) begin
                                if (store_phase && store_byte && store_row == m_eff - 5'd1 && store_col == n_eff - 5'd1)
                                    state_next = ST_TILE_NEXT;
                            end else begin
                                if (store_phase && store_row == m_eff - 5'd1 && store_col == n_eff - 5'd1)
                                    state_next = ST_TILE_NEXT;
                            end
                        end else begin
                            if (store_phase && store_row == m_eff - 5'd1 && store_col == n_eff - 5'd1)
                                state_next = ST_TILE_NEXT;
                        end
                    end
                end
            end

            ST_TILE_NEXT: begin
                // Advance tile counters: inner=k, middle=n, outer=m
                if (k_tile_r < k_tiles_r - 8'd1)
                    state_next = ST_TILE_SETUP;
                else if (n_tile_r < n_tiles_r - 8'd1)
                    state_next = ST_TILE_SETUP;
                else if (m_tile_r < m_tiles_r - 8'd1)
                    state_next = ST_TILE_SETUP;
                else
                    state_next = ST_DONE;
            end

            ST_DONE: begin
                state_next = ST_IDLE;
            end

            default: state_next = ST_IDLE;
        endcase
    end

    // =========================================================================
    // ACC SRAM address & selected PE accumulator for current store element
    // =========================================================================
    wire [7:0] acc_elem_addr = {3'b0, store_row} * {3'b0, n_eff} + {3'b0, store_col};
    wire [7:0] store_pe_idx  = {store_row[3:0], 4'b0} + {4'b0, store_col[3:0]};
    wire signed [ACC_W-1:0] cur_sa_acc = $signed(sa_acc[store_pe_idx*ACC_W +: ACC_W]);

    // Drive dtype_fp16 directly from registered r_dtype (avoids false combinational loop via sa_acc)
    assign dtype_fp16 = r_dtype;

    // =========================================================================
    // Output logic (active-low reset defaults)
    // =========================================================================
    integer i, j;
    integer idx_a, idx_b;
    integer stream_cnt_i, m_eff_i, n_eff_i, k_eff_i;
    reg [15:0] fp16_val;
    reg [31:0] acc_sum;

    always @(*) begin
        // Defaults
        idx_a         = 0;
        idx_b         = 0;
        stream_cnt_i  = stream_cnt;
        m_eff_i       = m_eff;
        n_eff_i       = n_eff;
        k_eff_i       = k_eff;
        fp16_val      = 16'd0;
        acc_sum       = 32'd0;

        sram_rd_en    = 1'b0;
        sram_rd_addr  = {SRAM_ADDR_W{1'b0}};
        sram_wr_en    = 1'b0;
        sram_wr_addr  = {SRAM_ADDR_W{1'b0}};
        sram_wr_data  = {DATA_W{1'b0}};
        sa_clear      = 1'b0;
        sa_en         = 1'b0;
        busy          = (state != ST_IDLE);
        done          = 1'b0;

        acc_rd_en     = 1'b0;
        acc_rd_addr   = 8'd0;
        acc_wr_en     = 1'b0;
        acc_wr_addr   = 8'd0;
        acc_wr_data   = {ACC_W{1'b0}};

        sa_a_col      = {(ARRAY_M*DATA_W){1'b0}};
        sa_b_row      = {(ARRAY_N*DATA_W){1'b0}};
        sa_a_col_fp16 = {(ARRAY_M*16){1'b0}};
        sa_b_row_fp16 = {(ARRAY_N*16){1'b0}};

        case (state)
            ST_IDLE: begin
                busy = 1'b0;
            end

            ST_LOAD_A: begin
                if (!load_phase) begin
                    sram_rd_en = 1'b1;
                    if (r_dtype)
                        sram_rd_addr = a_tile_base + {11'b0, load_row} * (r_K << 1) + ({11'b0, load_col} << 1) + {15'b0, load_byte};
                    else
                        sram_rd_addr = a_tile_base + {11'b0, load_row} * r_K + {11'b0, load_col};
                end
            end

            ST_LOAD_B: begin
                if (!load_phase) begin
                    sram_rd_en = 1'b1;
                    if (r_dtype) begin
                        if (r_transpose_b)
                            sram_rd_addr = b_tile_base + {11'b0, load_col} * (r_K << 1) + ({11'b0, load_row} << 1) + {15'b0, load_byte};
                        else
                            sram_rd_addr = b_tile_base + {11'b0, load_row} * (r_N << 1) + ({11'b0, load_col} << 1) + {15'b0, load_byte};
                    end else begin
                        if (r_transpose_b)
                            sram_rd_addr = b_tile_base + {11'b0, load_col} * r_K + {11'b0, load_row};
                        else
                            sram_rd_addr = b_tile_base + {11'b0, load_row} * r_N + {11'b0, load_col};
                    end
                end
            end

            ST_CLEAR: begin
                sa_clear = 1'b1;
            end

            ST_STREAM: begin
                sa_en = 1'b1;
                // INT8 streaming
                for (i = 0; i < ARRAY_M; i = i + 1) begin
                    idx_a = stream_cnt_i - i;
                    if (idx_a >= 0 && idx_a < k_eff_i && i < m_eff_i)
                        sa_a_col[i*DATA_W +: DATA_W] = buf_a[i*ARRAY_N + idx_a];
                    else
                        sa_a_col[i*DATA_W +: DATA_W] = {DATA_W{1'b0}};
                end
                for (j = 0; j < ARRAY_N; j = j + 1) begin
                    idx_b = stream_cnt_i - j;
                    if (idx_b >= 0 && idx_b < k_eff_i && j < n_eff_i)
                        sa_b_row[j*DATA_W +: DATA_W] = buf_b[idx_b*ARRAY_N + j];
                    else
                        sa_b_row[j*DATA_W +: DATA_W] = {DATA_W{1'b0}};
                end
                // FP16 streaming (parallel)
                for (i = 0; i < ARRAY_M; i = i + 1) begin
                    idx_a = stream_cnt_i - i;
                    if (idx_a >= 0 && idx_a < k_eff_i && i < m_eff_i)
                        sa_a_col_fp16[i*16 +: 16] = buf_a_fp16[i*ARRAY_N + idx_a];
                    else
                        sa_a_col_fp16[i*16 +: 16] = 16'd0;
                end
                for (j = 0; j < ARRAY_N; j = j + 1) begin
                    idx_b = stream_cnt_i - j;
                    if (idx_b >= 0 && idx_b < k_eff_i && j < n_eff_i)
                        sa_b_row_fp16[j*16 +: 16] = buf_b_fp16[idx_b*ARRAY_N + j];
                    else
                        sa_b_row_fp16[j*16 +: 16] = 16'd0;
                end
            end

            ST_STORE: begin
                if (!multi_k) begin
                    // === Single K-tile ===
                    sram_wr_en = 1'b1;
                    if (r_dtype) begin
                        fp16_val     = fp32_to_fp16(cur_sa_acc);
                        sram_wr_addr = c_tile_base + ({11'b0, store_row} * (r_N << 1)) + ({11'b0, store_col} << 1) + {15'b0, store_byte};
                        sram_wr_data = store_byte ? fp16_val[15:8] : fp16_val[7:0];
                    end else begin
                        sram_wr_addr = c_tile_base + {11'b0, store_row} * r_N + {11'b0, store_col};
                        if (r_do_requant)
                            sram_wr_data = requantize(cur_sa_acc, r_scale, r_shift);
                        else
                            sram_wr_data = saturate_i8(cur_sa_acc);
                    end
                end else if (first_k_tile) begin
                    // === First K-tile of multi-K: write partial sum to ACC SRAM ===
                    acc_wr_en   = 1'b1;
                    acc_wr_addr = acc_elem_addr;
                    acc_wr_data = cur_sa_acc;
                end else begin
                    // === Middle or last K-tile: read-modify-write ACC SRAM ===
                    if (!store_phase) begin
                        acc_rd_en   = 1'b1;
                        acc_rd_addr = acc_elem_addr;
                    end else begin
                        if (last_k_tile) begin
                            if (r_dtype) begin
                                acc_sum      = acc_rd_data + cur_sa_acc;
                                fp16_val     = fp32_to_fp16(acc_sum);
                                sram_wr_en   = 1'b1;
                                sram_wr_addr = c_tile_base + ({11'b0, store_row} * (r_N << 1)) + ({11'b0, store_col} << 1) + {15'b0, store_byte};
                                sram_wr_data = store_byte ? fp16_val[15:8] : fp16_val[7:0];
                            end else begin
                                sram_wr_en   = 1'b1;
                                sram_wr_addr = c_tile_base + {11'b0, store_row} * r_N + {11'b0, store_col};
                                if (r_do_requant)
                                    sram_wr_data = requantize(acc_rd_data + cur_sa_acc, r_scale, r_shift);
                                else
                                    sram_wr_data = saturate_i8(acc_rd_data + cur_sa_acc);
                            end
                        end else begin
                            acc_wr_en   = 1'b1;
                            acc_wr_addr = acc_elem_addr;
                            acc_wr_data = acc_rd_data + cur_sa_acc;
                        end
                    end
                end
            end

            ST_DONE: begin
                done = 1'b1;
            end

            default: ;
        endcase
    end

    // Combinational helpers for remaining elements per dimension
    wire [15:0] m_remain_w   = r_M - {8'b0, m_tile_r} * 16'd16;
    wire [15:0] n_remain_w   = r_N - {8'b0, n_tile_r} * 16'd16;
    wire [15:0] k_remain_w   = r_K - {8'b0, k_tile_r} * 16'd16;
    wire [15:0] m_tiles_calc = (r_M + 16'd15) >> 4;
    wire [15:0] n_tiles_calc = (r_N + 16'd15) >> 4;
    wire [15:0] k_tiles_calc = (r_K + 16'd15) >> 4;

    // =========================================================================
    // Sequential: command capture, tile setup, counters, buffer loading
    // =========================================================================
    integer rst_idx;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            r_src0        <= 16'd0;
            r_src1        <= 16'd0;
            r_dst         <= 16'd0;
            r_M           <= 16'd0;
            r_N           <= 16'd0;
            r_K           <= 16'd0;
            r_transpose_b <= 1'b0;
            r_do_requant  <= 1'b0;
            r_scale       <= 8'd0;
            r_shift       <= 8'd0;
            r_dtype       <= 1'b0;
            m_eff         <= 5'd0;
            n_eff         <= 5'd0;
            k_eff         <= 5'd0;
            m_tile_r      <= 8'd0;
            n_tile_r      <= 8'd0;
            k_tile_r      <= 8'd0;
            m_tiles_r     <= 8'd0;
            n_tiles_r     <= 8'd0;
            k_tiles_r     <= 8'd0;
            a_tile_base   <= 16'd0;
            b_tile_base   <= 16'd0;
            c_tile_base   <= 16'd0;
            store_phase   <= 1'b0;
            load_row      <= 5'd0;
            load_col      <= 5'd0;
            load_phase    <= 1'b0;
            load_byte     <= 1'b0;
            store_byte    <= 1'b0;
            lo_byte       <= 8'd0;
            stream_cnt    <= 6'd0;
            stream_total  <= 6'd0;
            store_row     <= 5'd0;
            store_col     <= 5'd0;
            for (rst_idx = 0; rst_idx < ARRAY_M * ARRAY_N; rst_idx = rst_idx + 1) begin
                buf_a[rst_idx]      <= {DATA_W{1'b0}};
                buf_a_fp16[rst_idx] <= 16'd0;
            end
            for (rst_idx = 0; rst_idx < ARRAY_N * ARRAY_N; rst_idx = rst_idx + 1) begin
                buf_b[rst_idx]      <= {DATA_W{1'b0}};
                buf_b_fp16[rst_idx] <= 16'd0;
            end
        end else begin
            case (state)
                ST_IDLE: begin
                    if (cmd_valid) begin
                        r_src0        <= cmd_src0;
                        r_src1        <= cmd_src1;
                        r_dst         <= cmd_dst;
                        r_M           <= cmd_M;
                        r_N           <= cmd_N;
                        r_K           <= cmd_K;
                        r_transpose_b <= cmd_flags[FLAG_TRANSPOSE_B];
                        r_do_requant  <= cmd_flags[FLAG_REQUANT];
                        r_scale       <= cmd_imm[7:0];
                        r_shift       <= cmd_imm[15:8];
                        r_dtype       <= cmd_dtype;
                    end
                end

                ST_SETUP: begin
                    // Compute tile counts (8-bit supports up to 255 tiles = 4080 dim)
                    // max , min
                    m_tiles_r <= m_tiles_calc[7:0];
                    n_tiles_r <= n_tiles_calc[7:0];
                    k_tiles_r <= k_tiles_calc[7:0];
                    // Reset tile counters
                    // reset để đếm 
                    m_tile_r  <= 8'd0;
                    n_tile_r  <= 8'd0;
                    k_tile_r  <= 8'd0;
                end
                // wire [15:0] m_remain_w   = r_M - {8'b0, m_tile_r} * 16'd16;
                // wire [15:0] m_remain_w   = r_M - {8'b0, m_tile_r} * 16'd16;
    // wire [15:0] n_remain_w   = r_N - {8'b0, n_tile_r} * 16'd16;
    // wire [15:0] k_remain_w   = r_K - {8'b0, k_tile_r} * 16'd16;
    // wire [15:0] m_tiles_calc = (r_M + 16'd15) >> 4;
    // wire [15:0] n_tiles_calc = (r_N + 16'd15) >> 4;
    // wire [15:0] k_tiles_calc = (r_K + 16'd15) >> 4;
                ST_TILE_SETUP: begin
                    // Compute per-tile effective dimensions
                    // tính m_eff tại mỗi một ma trận khối đi vào
                    m_eff <= (m_remain_w < 16'd16) ? m_remain_w[4:0] : 5'd16;
                    n_eff <= (n_remain_w < 16'd16) ? n_remain_w[4:0] : 5'd16;
                    k_eff <= (k_remain_w < 16'd16) ? k_remain_w[4:0] : 5'd16;

                    // Compute tile base addresses
                    if (r_dtype) begin
                        // FP16: 2 bytes per element
                        a_tile_base <= r_src0 + ({4'b0, m_tile_r, 4'b0} * (r_K << 1)) + ({4'b0, k_tile_r, 4'b0} << 1);

                        if (r_transpose_b)
                            b_tile_base <= r_src1 + ({4'b0, n_tile_r, 4'b0} * (r_K << 1)) + ({4'b0, k_tile_r, 4'b0} << 1);
                        else
                            b_tile_base <= r_src1 + ({4'b0, k_tile_r, 4'b0} * (r_N << 1)) + ({4'b0, n_tile_r, 4'b0} << 1);

                        c_tile_base <= r_dst + ({4'b0, m_tile_r, 4'b0} * (r_N << 1)) + ({4'b0, n_tile_r, 4'b0} << 1);
                    end else begin
                        // INT8: 1 byte per element
                        a_tile_base <= r_src0 + {4'b0, m_tile_r, 4'b0} * r_K + {4'b0, k_tile_r, 4'b0};

                        if (r_transpose_b)
                            b_tile_base <= r_src1 + {4'b0, n_tile_r, 4'b0} * r_K + {4'b0, k_tile_r, 4'b0};
                        else
                            b_tile_base <= r_src1 + {4'b0, k_tile_r, 4'b0} * r_N + {4'b0, n_tile_r, 4'b0};

                        c_tile_base <= r_dst + {4'b0, m_tile_r, 4'b0} * r_N + {4'b0, n_tile_r, 4'b0};
                    end

                    // Reset load/store counters
                    load_row    <= 5'd0;
                    load_col    <= 5'd0;
                    load_phase  <= 1'b0;
                    load_byte   <= 1'b0;
                    lo_byte     <= 8'd0;
                    stream_cnt  <= 6'd0;
                    store_row   <= 5'd0;
                    store_col   <= 5'd0;
                    store_phase <= 1'b0;
                    store_byte  <= 1'b0;
                end

                ST_LOAD_A: begin
                    if (!load_phase) begin
                        load_phase <= 1'b1;
                    end else begin
                        if (r_dtype) begin
                            if (!load_byte) begin
                                lo_byte    <= sram_rd_data;
                                load_byte  <= 1'b1;
                                load_phase <= 1'b0;
                            end else begin
                                buf_a_fp16[load_row * ARRAY_N + load_col] <= $signed({sram_rd_data, lo_byte});
                                load_byte  <= 1'b0;
                                load_phase <= 1'b0;
                                if (load_col == k_eff - 5'd1) begin
                                    load_col <= 5'd0;
                                    if (load_row == m_eff - 5'd1) begin
                                        load_row <= 5'd0;
                                        load_col <= 5'd0;
                                    end else begin
                                        load_row <= load_row + 5'd1;
                                    end
                                end else begin
                                    load_col <= load_col + 5'd1;
                                end
                            end
                        end else begin
                            buf_a[load_row * ARRAY_N + load_col] <= $signed(sram_rd_data);
                            load_phase <= 1'b0;
                            if (load_col == k_eff - 5'd1) begin
                                load_col <= 5'd0;
                                if (load_row == m_eff - 5'd1) begin
                                    load_row <= 5'd0;
                                    load_col <= 5'd0;
                                end else begin
                                    load_row <= load_row + 5'd1;
                                end
                            end else begin
                                load_col <= load_col + 5'd1;
                            end
                        end
                    end
                end

                ST_LOAD_B: begin
                    if (!load_phase) begin
                        load_phase <= 1'b1;
                    end else begin
                        if (r_dtype) begin
                            if (!load_byte) begin
                                lo_byte    <= sram_rd_data;
                                load_byte  <= 1'b1;
                                load_phase <= 1'b0;
                            end else begin
                                buf_b_fp16[load_row * ARRAY_N + load_col] <= $signed({sram_rd_data, lo_byte});
                                load_byte  <= 1'b0;
                                load_phase <= 1'b0;
                                if (load_col == n_eff - 5'd1) begin
                                    load_col <= 5'd0;
                                    if (load_row == k_eff - 5'd1) begin
                                        load_row <= 5'd0;
                                        load_col <= 5'd0;
                                    end else begin
                                        load_row <= load_row + 5'd1;
                                    end
                                end else begin
                                    load_col <= load_col + 5'd1;
                                end
                            end
                        end else begin
                            buf_b[load_row * ARRAY_N + load_col] <= $signed(sram_rd_data);
                            load_phase <= 1'b0;
                            if (load_col == n_eff - 5'd1) begin
                                load_col <= 5'd0;
                                if (load_row == k_eff - 5'd1) begin
                                    load_row <= 5'd0;
                                    load_col <= 5'd0;
                                end else begin
                                    load_row <= load_row + 5'd1;
                                end
                            end else begin
                                load_col <= load_col + 5'd1;
                            end
                        end
                    end
                end

                ST_CLEAR: begin
                    stream_cnt   <= 6'd0;
                    stream_total <= {1'b0, k_eff} + {1'b0, m_eff} + {1'b0, n_eff} - 6'd1;
                end

                ST_STREAM: begin
                    stream_cnt <= stream_cnt + 6'd1;
                end

                ST_STORE: begin
                    if (!multi_k) begin
                        if (r_dtype) begin
                            if (!store_byte) begin
                                store_byte <= 1'b1;
                            end else begin
                                store_byte <= 1'b0;
                                if (store_col == n_eff - 5'd1) begin
                                    store_col <= 5'd0;
                                    store_row <= store_row + 5'd1;
                                end else begin
                                    store_col <= store_col + 5'd1;
                                end
                            end
                        end else begin
                            if (store_col == n_eff - 5'd1) begin
                                store_col <= 5'd0;
                                store_row <= store_row + 5'd1;
                            end else begin
                                store_col <= store_col + 5'd1;
                            end
                        end
                    end else if (first_k_tile) begin
                        if (store_col == n_eff - 5'd1) begin
                            store_col <= 5'd0;
                            store_row <= store_row + 5'd1;
                        end else begin
                            store_col <= store_col + 5'd1;
                        end
                    end else begin
                        if (!store_phase) begin
                            store_phase <= 1'b1;
                        end else begin
                            if (r_dtype && last_k_tile) begin
                                if (!store_byte) begin
                                    store_byte <= 1'b1;
                                end else begin
                                    store_byte  <= 1'b0;
                                    store_phase <= 1'b0;
                                    if (store_col == n_eff - 5'd1) begin
                                        store_col <= 5'd0;
                                        store_row <= store_row + 5'd1;
                                    end else begin
                                        store_col <= store_col + 5'd1;
                                    end
                                end
                            end else begin
                                store_phase <= 1'b0;
                                if (store_col == n_eff - 5'd1) begin
                                    store_col <= 5'd0;
                                    store_row <= store_row + 5'd1;
                                end else begin
                                    store_col <= store_col + 5'd1;
                                end
                            end
                        end
                    end
                end

                ST_TILE_NEXT: begin
                    // Advance tile counters: inner=k, middle=n, outer=m
                    if (k_tile_r < k_tiles_r - 8'd1) begin
                        k_tile_r <= k_tile_r + 8'd1;
                    end else begin
                        k_tile_r <= 8'd0;
                        if (n_tile_r < n_tiles_r - 8'd1) begin
                            n_tile_r <= n_tile_r + 8'd1;
                        end else begin
                            n_tile_r <= 8'd0;
                            if (m_tile_r < m_tiles_r - 8'd1) begin
                                m_tile_r <= m_tile_r + 8'd1;
                            end
                        end
                    end
                end

                default: ;
            endcase
        end
    end

endmodule

`default_nettype wire
