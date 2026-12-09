// =============================================================================
// FP16 Utils (Verilog-2001 Header) - FP32 to FP16 conversion function
// =============================================================================
`ifndef FP16_UTILS_PKG_VH
`define FP16_UTILS_PKG_VH

    function [15:0] fp32_to_fp16;
        input [31:0] val;
        reg          sign;
        reg [7:0]    fp32_exp;
        reg [22:0]   fp32_mant;
        reg          is_nan, is_inf, is_zero;
        reg signed [8:0] unbiased_exp;
        reg signed [8:0] fp16_exp_s;
        reg [4:0]    fp16_exp;
        reg [9:0]    fp16_mant;
        reg          guard, round_bit, sticky_bit, round_up;
        begin
            sign      = val[31];
            fp32_exp  = val[30:23];
            fp32_mant = val[22:0];

            is_nan  = (fp32_exp == 8'hFF) && (fp32_mant != 23'h0);
            is_inf  = (fp32_exp == 8'hFF) && (fp32_mant == 23'h0);
            is_zero = (fp32_exp == 8'h00) && (fp32_mant == 23'h0);

            if (is_nan) begin
                fp32_to_fp16 = 16'h7FFF;
            end else if (is_inf) begin
                fp32_to_fp16 = {sign, 5'h1F, 10'h0};
            end else if (is_zero || (fp32_exp == 8'h00)) begin
                fp32_to_fp16 = {sign, 15'h0};
            end else begin
                unbiased_exp = $signed({1'b0, fp32_exp}) - 9'sd127;
                fp16_exp_s   = unbiased_exp + 9'sd15;

                if (fp16_exp_s >= 9'sd31) begin
                    fp32_to_fp16 = {sign, 5'h1F, 10'h0};
                end else if (fp16_exp_s <= 9'sd0) begin
                    fp32_to_fp16 = {sign, 15'h0};
                end else begin
                    fp16_exp   = fp16_exp_s[4:0];
                    guard      = fp32_mant[12];
                    round_bit  = fp32_mant[11];
                    sticky_bit = |fp32_mant[10:0];
                    round_up   = guard & (round_bit | sticky_bit | fp32_mant[13]);

                    fp16_mant = fp32_mant[22:13];
                    if (round_up) begin
                        if (fp16_mant == 10'h3FF) begin
                            fp16_mant = 10'h000;
                            fp16_exp  = fp16_exp + 5'd1;
                            if (fp16_exp == 5'h1F)
                                fp32_to_fp16 = {sign, 5'h1F, 10'h0};
                            else
                                fp32_to_fp16 = {sign, fp16_exp, fp16_mant};
                        end else begin
                            fp16_mant    = fp16_mant + 10'h001;
                            fp32_to_fp16 = {sign, fp16_exp, fp16_mant};
                        end
                    end else begin
                        fp32_to_fp16 = {sign, fp16_exp, fp16_mant};
                    end
                end
            end
        end
    endfunction

`endif
