// =============================================================================
// MxN Systolic Array (default 16x16 = 256 MACs, parameterizable to 24x24)
// Weight-stationary style: A flows east, B flows south
// Supports INT8 and FP16 data types via dtype_fp16 select
// (Verilog-2001 version: packed vector ports keeping original port names)
// =============================================================================
`default_nettype none

module systolic_array #(
    parameter M          = 16,   // rows (default 16, can override to 24)
    parameter N          = 16,   // cols (default 16, can override to 24)
    parameter DATA_W     = 8,
    parameter ACC_W      = 32,
    parameter PIPE_STAGE = 32    // disabled for now (must be > max(M,N) to avoid A/B desync)
)(
    input  wire                        clk,
    input  wire                        rst_n,
    input  wire                        clear_acc,
    input  wire                        en,
    input  wire                        dtype_fp16,
    // INT8 input: one column of A per row, one row of B per column (packed)
    input  wire  [M*DATA_W-1:0]        a_col,
    input  wire  [N*DATA_W-1:0]        b_row,
    // FP16 input (packed)
    input  wire  [M*16-1:0]            a_col_fp16,
    input  wire  [N*16-1:0]            b_row_fp16,
    // Output: MxN accumulator grid (packed row-major: (i*N + j)*ACC_W +: ACC_W)
    output wire  [M*N*ACC_W-1:0]       acc_out,
    output reg                         acc_valid
);

    // =========================================================================
    // Inter-PE wiring (flattened 1D arrays for Verilog-2001 compliance)
    // =========================================================================
    wire signed [DATA_W-1:0] a_wire      [0:M*(N+1)-1];
    wire signed [15:0]       a_wire_fp16 [0:M*(N+1)-1];

    wire signed [DATA_W-1:0] b_wire      [0:(M+1)*N-1];
    wire signed [15:0]       b_wire_fp16 [0:(M+1)*N-1];

    wire signed [DATA_W-1:0] a_pipe      [0:M*N-1];
    wire signed [15:0]       a_pipe_fp16 [0:M*N-1];

    wire signed [DATA_W-1:0] b_pipe      [0:M*N-1];
    wire signed [15:0]       b_pipe_fp16 [0:M*N-1];

    wire signed [ACC_W-1:0]  pe_acc      [0:M*N-1];

    // =========================================================================
    // Connect external inputs to wire arrays (column 0 for A, row 0 for B)
    // =========================================================================
    genvar gi, gj;
    generate
        for (gi = 0; gi < M; gi = gi + 1) begin : gen_a_input
            assign a_wire[gi*(N+1) + 0]      = $signed(a_col[gi*DATA_W +: DATA_W]);
            assign a_wire_fp16[gi*(N+1) + 0] = $signed(a_col_fp16[gi*16 +: 16]);
        end
        for (gj = 0; gj < N; gj = gj + 1) begin : gen_b_input
            assign b_wire[0*N + gj]          = $signed(b_row[gj*DATA_W +: DATA_W]);
            assign b_wire_fp16[0*N + gj]     = $signed(b_row_fp16[gj*16 +: 16]);
        end
    endgenerate

    // =========================================================================
    // A-flow pipeline registers (horizontal, at column boundaries)
    // =========================================================================
    generate
        for (gi = 0; gi < M; gi = gi + 1) begin : gen_a_pipe_row
            for (gj = 0; gj < N; gj = gj + 1) begin : gen_a_pipe_col
                if (gj != 0 && (gj % PIPE_STAGE == 0)) begin : a_pipe_reg
                    reg signed [DATA_W-1:0] r_a_pipe;
                    reg signed [15:0]       r_a_pipe_fp16;
                    always @(posedge clk or negedge rst_n) begin
                        if (!rst_n) begin
                            r_a_pipe      <= {DATA_W{1'b0}};
                            r_a_pipe_fp16 <= 16'd0;
                        end else if (en) begin
                            r_a_pipe      <= a_wire[gi*(N+1) + gj];
                            r_a_pipe_fp16 <= a_wire_fp16[gi*(N+1) + gj];
                        end
                    end
                    assign a_pipe[gi*N + gj]      = r_a_pipe;
                    assign a_pipe_fp16[gi*N + gj] = r_a_pipe_fp16;
                end else begin : a_pipe_thru
                    assign a_pipe[gi*N + gj]      = a_wire[gi*(N+1) + gj];
                    assign a_pipe_fp16[gi*N + gj] = a_wire_fp16[gi*(N+1) + gj];
                end
            end
        end
    endgenerate

    // =========================================================================
    // B-flow pipeline registers (vertical, at row boundaries)
    // =========================================================================
    generate
        for (gi = 0; gi < M; gi = gi + 1) begin : gen_b_pipe_row
            for (gj = 0; gj < N; gj = gj + 1) begin : gen_b_pipe_col
                if (gi != 0 && (gi % PIPE_STAGE == 0)) begin : b_pipe_reg
                    reg signed [DATA_W-1:0] r_b_pipe;
                    reg signed [15:0]       r_b_pipe_fp16;
                    always @(posedge clk or negedge rst_n) begin
                        if (!rst_n) begin
                            r_b_pipe      <= {DATA_W{1'b0}};
                            r_b_pipe_fp16 <= 16'd0;
                        end else if (en) begin
                            r_b_pipe      <= b_wire[gi*N + gj];
                            r_b_pipe_fp16 <= b_wire_fp16[gi*N + gj];
                        end
                    end
                    assign b_pipe[gi*N + gj]      = r_b_pipe;
                    assign b_pipe_fp16[gi*N + gj] = r_b_pipe_fp16;
                end else begin : b_pipe_thru
                    assign b_pipe[gi*N + gj]      = b_wire[gi*N + gj];
                    assign b_pipe_fp16[gi*N + gj] = b_wire_fp16[gi*N + gj];
                end
            end
        end
    endgenerate

    // =========================================================================
    // Instantiate MxN PE grid
    // =========================================================================
    generate
        for (gi = 0; gi < M; gi = gi + 1) begin : gen_row
            for (gj = 0; gj < N; gj = gj + 1) begin : gen_col
                pe #(
                    .DATA_W (DATA_W),
                    .ACC_W  (ACC_W)
                ) u_pe (
                    .clk         (clk),
                    .rst_n       (rst_n),
                    .clear_acc   (clear_acc),
                    .en          (en),
                    .dtype_fp16  (dtype_fp16),
                    .a_in        (a_pipe[gi*N + gj]),
                    .b_in        (b_pipe[gi*N + gj]),
                    .a_out       (a_wire[gi*(N+1) + gj + 1]),
                    .b_out       (b_wire[(gi+1)*N + gj]),
                    .a_in_fp16   (a_pipe_fp16[gi*N + gj]),
                    .b_in_fp16   (b_pipe_fp16[gi*N + gj]),
                    .a_out_fp16  (a_wire_fp16[gi*(N+1) + gj + 1]),
                    .b_out_fp16  (b_wire_fp16[(gi+1)*N + gj]),
                    .acc_out     (pe_acc[gi*N + gj])
                );
            end
        end
    endgenerate

    // =========================================================================
    // Output accumulator grid
    // =========================================================================
    generate
        for (gi = 0; gi < M; gi = gi + 1) begin : gen_acc_row
            for (gj = 0; gj < N; gj = gj + 1) begin : gen_acc_col
                assign acc_out[(gi*N + gj)*ACC_W +: ACC_W] = pe_acc[gi*N + gj];
            end
        end
    endgenerate

    // =========================================================================
    // acc_valid: assert after data has propagated through the entire array
    // =========================================================================
    localparam NUM_A_PIPES   = (N > 1) ? ((N - 1) / PIPE_STAGE) : 0;
    localparam NUM_B_PIPES   = (M > 1) ? ((M - 1) / PIPE_STAGE) : 0;
    localparam DRAIN_LATENCY = M + N + NUM_A_PIPES + NUM_B_PIPES;
    reg [15:0] valid_cnt;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            valid_cnt <= 16'd0;
            acc_valid <= 1'b0;
        end else if (clear_acc) begin
            valid_cnt <= 16'd0;
            acc_valid <= 1'b0;
        end else if (en) begin
            if (valid_cnt < DRAIN_LATENCY)
                valid_cnt <= valid_cnt + 16'd1;
            else
                acc_valid <= 1'b1;
        end
    end

endmodule

`default_nettype wire
