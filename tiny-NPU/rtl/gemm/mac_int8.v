// =============================================================================
// INT8 Multiply-Accumulate Unit (2-stage pipeline) — Pure Verilog-2001
// =============================================================================
`default_nettype none

module mac_int8 #(
    parameter DATA_W = 8,
    parameter ACC_W  = 32
)(
    input  wire                        clk,
    input  wire                        rst_n,
    input  wire                        clear_acc,
    input  wire                        en,
    input  wire  signed [DATA_W-1:0]   a_in,
    input  wire  signed [DATA_W-1:0]   b_in,
    output wire  signed [ACC_W-1:0]    acc_out
);

    // Stage 1: signed multiply (INT8 x INT8 -> INT16)
    reg signed [2*DATA_W-1:0] product;
    reg                       en_d1;
    reg                       clear_d1;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            product  <= {(2*DATA_W){1'b0}};
            en_d1    <= 1'b0;
            clear_d1 <= 1'b0;
        end else begin
            en_d1    <= en;
            clear_d1 <= clear_acc;
            if (en)
                product <= a_in * b_in;
            else
                product <= {(2*DATA_W){1'b0}};
        end
    end

    // Stage 2: 32-bit saturating accumulate
    reg  signed [ACC_W-1:0] acc_reg;
    wire signed [ACC_W:0]   acc_ext;

    assign acc_ext = {acc_reg[ACC_W-1], acc_reg} +
                     {{(ACC_W - 2*DATA_W + 1){product[2*DATA_W-1]}}, product};

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            acc_reg <= {ACC_W{1'b0}};
        end else if (clear_d1) begin
            acc_reg <= {ACC_W{1'b0}};
        end else if (en_d1) begin
            // Signed overflow when bit [ACC_W] differs from bit [ACC_W-1]
            if (acc_ext[ACC_W] != acc_ext[ACC_W-1]) begin
                if (acc_ext[ACC_W])
                    acc_reg <= {1'b1, {(ACC_W-1){1'b0}}}; // -2^(ACC_W-1)
                else
                    acc_reg <= {1'b0, {(ACC_W-1){1'b1}}}; // +2^(ACC_W-1) - 1
            end else begin
                acc_reg <= acc_ext[ACC_W-1:0];
            end
        end
    end

    assign acc_out = acc_reg;

endmodule

`default_nettype wire
