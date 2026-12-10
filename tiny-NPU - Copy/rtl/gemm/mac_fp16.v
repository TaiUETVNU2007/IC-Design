// =============================================================================
// FP16 Multiply-Accumulate Unit (2-stage pipeline) — Pure Verilog-2001
//   Stage 1: FP16 x FP16 -> FP32 product
//   Stage 2: FP32 accumulate (product + acc_reg)
// =============================================================================
`default_nettype none

module mac_fp16 #(
    parameter DATA_W = 16,
    parameter ACC_W  = 32
)(
    input  wire                clk,
    input  wire                rst_n,
    input  wire                clear_acc,
    input  wire                en,
    input  wire  [DATA_W-1:0]  a_in,
    input  wire  [DATA_W-1:0]  b_in,
    output wire  [ACC_W-1:0]   acc_out
);

    wire       a_sign    = a_in[15];
    wire [4:0] a_exp     = a_in[14:10];
    wire [9:0] a_mant    = a_in[9:0];
    wire       b_sign    = b_in[15];
    wire [4:0] b_exp     = b_in[14:10];
    wire [9:0] b_mant    = b_in[9:0];

    wire       a_is_zero = (a_exp == 5'h00) && (a_mant == 10'h000);
    wire       b_is_zero = (b_exp == 5'h00) && (b_mant == 10'h000);
    wire       a_is_inf  = (a_exp == 5'h1F) && (a_mant == 10'h000);
    wire       b_is_inf  = (b_exp == 5'h1F) && (b_mant == 10'h000);
    wire       a_is_nan  = (a_exp == 5'h1F) && (a_mant != 10'h000);
    wire       b_is_nan  = (b_exp == 5'h1F) && (b_mant != 10'h000);

    // =========================================================================
    // Verilog-2001 Function: FP16 multiply -> FP32 result (no SV `return`)
    // =========================================================================
    function [31:0] fp16_mul;
        input        sa;
        input [4:0]  ea;
        input [9:0]  ma;
        input        sb;
        input [4:0]  eb;
        input [9:0]  mb;
        input        a_zero;
        input        b_zero;
        input        a_inf;
        input        b_inf;
        input        a_nan;
        input        b_nan;

        reg          res_sign;
        reg [21:0]   mant_prod;
        reg [10:0]   full_ma;
        reg [10:0]   full_mb;
        reg signed [8:0] raw_exp;
        reg [7:0]    fp32_exp;
        reg [22:0]   fp32_mant;
        reg          prod_overflow;
        reg [4:0]    eff_ea;
        reg [4:0]    eff_eb;
        begin
            res_sign = sa ^ sb;
            if (a_nan || b_nan) begin
                fp16_mul = {1'b0, 8'hFF, 23'h400000};
            end else if ((a_inf && b_zero) || (b_inf && a_zero)) begin
                fp16_mul = {1'b0, 8'hFF, 23'h400000};
            end else if (a_inf || b_inf) begin
                fp16_mul = {res_sign, 8'hFF, 23'h000000};
            end else if (a_zero || b_zero) begin
                fp16_mul = {res_sign, 31'h00000000};
            end else begin
                full_ma   = (ea != 5'h00) ? {1'b1, ma} : {1'b0, ma};
                full_mb   = (eb != 5'h00) ? {1'b1, mb} : {1'b0, mb};
                mant_prod = full_ma * full_mb;

                eff_ea  = (ea != 5'h00) ? ea : 5'h01;
                eff_eb  = (eb != 5'h00) ? eb : 5'h01;
                raw_exp = $signed({4'b0, eff_ea}) + $signed({4'b0, eff_eb}) - 9'sd15;

                if (mant_prod[21]) begin
                    prod_overflow = 1'b1;
                    raw_exp       = raw_exp + 9'sd1;
                end else begin
                    prod_overflow = 1'b0;
                end

                raw_exp = raw_exp + 9'sd112;

                if (raw_exp <= 9'sd0) begin
                    fp16_mul = {res_sign, 31'h00000000};
                end else if (raw_exp >= 9'sd255) begin
                    fp16_mul = {res_sign, 8'hFF, 23'h000000};
                end else begin
                    fp32_exp = raw_exp[7:0];
                    if (prod_overflow)
                        fp32_mant = {mant_prod[20:0], 2'b00};
                    else
                        fp32_mant = {mant_prod[19:0], 3'b000};
                    fp16_mul = {res_sign, fp32_exp, fp32_mant};
                end
            end
        end
    endfunction

    // =========================================================================
    // Verilog-2001 Function: FP32 addition (no SV `return`)
    // =========================================================================
    function [31:0] fp32_add;
        input [31:0] x;
        input [31:0] y;

        reg        sx, sy, sr;
        reg [7:0]  ex, ey, er;
        reg [22:0] mx, my;
        reg [26:0] wx, wy;
        reg [27:0] wsum;
        reg        x_zero, y_zero;
        reg        x_inf,  y_inf;
        reg        x_nan,  y_nan;
        reg [7:0]  exp_diff;
        reg        swap;
        reg        sl, ss;
        reg [7:0]  el, es;
        reg [26:0] wl, ws;
        reg [4:0]  lzc;
        integer    i;
        reg        sticky;
        reg        guard, round_bit, sticky_bit, round_up;
        reg        done_flag;
        begin
            sx = x[31]; ex = x[30:23]; mx = x[22:0];
            sy = y[31]; ey = y[30:23]; my = y[22:0];

            x_zero = (ex == 8'h00) && (mx == 23'h0);
            y_zero = (ey == 8'h00) && (my == 23'h0);
            x_inf  = (ex == 8'hFF) && (mx == 23'h0);
            y_inf  = (ey == 8'hFF) && (my == 23'h0);
            x_nan  = (ex == 8'hFF) && (mx != 23'h0);
            y_nan  = (ey == 8'hFF) && (my != 23'h0);

            done_flag = 1'b0;
            fp32_add  = 32'h00000000;

            if (x_nan || y_nan) begin
                fp32_add  = {1'b0, 8'hFF, 23'h400000};
                done_flag = 1'b1;
            end else if (x_inf && y_inf) begin
                if (sx != sy)
                    fp32_add = {1'b0, 8'hFF, 23'h400000};
                else
                    fp32_add = x;
                done_flag = 1'b1;
            end else if (x_inf) begin
                fp32_add  = x;
                done_flag = 1'b1;
            end else if (y_inf) begin
                fp32_add  = y;
                done_flag = 1'b1;
            end else if (x_zero && y_zero) begin
                fp32_add  = {sx & sy, 31'h0};
                done_flag = 1'b1;
            end else if (x_zero) begin
                fp32_add  = y;
                done_flag = 1'b1;
            end else if (y_zero) begin
                fp32_add  = x;
                done_flag = 1'b1;
            end

            if (!done_flag) begin
                wx = {1'b1, mx, 3'b000};
                wy = {1'b1, my, 3'b000};

                swap = (ey > ex) || ((ey == ex) && (my > mx));
                if (swap) begin
                    sl = sy; el = ey; wl = wy;
                    ss = sx; es = ex; ws = wx;
                end else begin
                    sl = sx; el = ex; wl = wx;
                    ss = sy; es = ey; ws = wy;
                end

                exp_diff = el - es;
                sticky   = 1'b0;
                if (exp_diff > 8'd27) begin
                    sticky = |ws;
                    ws     = 27'd0;
                end else begin
                    for (i = 0; i < 27; i = i + 1) begin
                        if (i < exp_diff)
                            sticky = sticky | ws[i];
                    end
                    ws = ws >> exp_diff;
                end
                ws[0] = ws[0] | sticky;

                if (sl == ss) begin
                    wsum = {1'b0, wl} + {1'b0, ws};
                    sr   = sl;
                end else begin
                    wsum = {1'b0, wl} - {1'b0, ws};
                    sr   = sl;
                    if (wsum == 28'd0) begin
                        fp32_add  = 32'h00000000;
                        done_flag = 1'b1;
                    end
                end
            end

            if (!done_flag) begin
                er = el;
                if (wsum[27]) begin
                    sticky  = wsum[0];
                    wsum    = wsum >> 1;
                    wsum[0] = wsum[0] | sticky;
                    er      = er + 8'd1;
                    if (er == 8'hFF) begin
                        fp32_add  = {sr, 8'hFF, 23'h000000};
                        done_flag = 1'b1;
                    end
                end
            end

            if (!done_flag) begin
                lzc = 5'd0;
                for (i = 26; i >= 0; i = i - 1) begin
                    if (!wsum[i] && ({27'b0, lzc} == (26 - i)))
                        lzc = lzc + 5'd1;
                end

                if (lzc > 5'd0) begin
                    if ({3'b0, lzc} >= er) begin
                        fp32_add  = {sr, 31'h0};
                        done_flag = 1'b1;
                    end else begin
                        wsum = wsum << lzc;
                        er   = er - {3'b0, lzc};
                    end
                end
            end

            if (!done_flag) begin
                guard      = wsum[2];
                round_bit  = wsum[1];
                sticky_bit = wsum[0];
                round_up   = guard & (round_bit | sticky_bit | wsum[3]);
                if (round_up) begin
                    wsum[27:3] = wsum[27:3] + 25'd1;
                    if (wsum[27]) begin
                        wsum = wsum >> 1;
                        er   = er + 8'd1;
                        if (er == 8'hFF) begin
                            fp32_add  = {sr, 8'hFF, 23'h000000};
                            done_flag = 1'b1;
                        end
                    end
                end
                if (!done_flag) begin
                    fp32_add = {sr, er, wsum[25:3]};
                end
            end
        end
    endfunction

    // Stage 1: FP16 multiply -> FP32 product
    reg [ACC_W-1:0] product_fp32;
    reg             en_d1;
    reg             clear_d1;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            product_fp32 <= 32'h00000000;
            en_d1        <= 1'b0;
            clear_d1     <= 1'b0;
        end else begin
            en_d1    <= en;
            clear_d1 <= clear_acc;
            if (en) begin
                product_fp32 <= fp16_mul(
                    a_sign, a_exp, a_mant,
                    b_sign, b_exp, b_mant,
                    a_is_zero, b_is_zero,
                    a_is_inf,  b_is_inf,
                    a_is_nan,  b_is_nan
                );
            end else begin
                product_fp32 <= 32'h00000000;
            end
        end
    end

    // Stage 2: FP32 accumulate
    reg [ACC_W-1:0] acc_reg;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            acc_reg <= 32'h00000000;
        end else if (clear_d1) begin
            acc_reg <= 32'h00000000;
        end else if (en_d1) begin
            acc_reg <= fp32_add(product_fp32, acc_reg);
        end
    end

    assign acc_out = acc_reg;

endmodule

`default_nettype wire
