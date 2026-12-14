
`timescale 1ns/1ps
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
    // lớp interface
    input  wire                 clk,
    // Port A cổng giao tiếp đọc giữa gemm_ctrl và mem
    input  wire                 en_a,
    input  wire                 we_a,
    input  wire  [ADDR_W-1:0]   addr_a,
    input  wire  [WIDTH-1:0]    din_a,
    output wire  [WIDTH-1:0]    dout_a,
    // Port B (Write Port in gemm_top)
    input  wire                 en_b,
    input  wire                 we_b,
    input  wire  [ADDR_W-1:0]   addr_b,
    input  wire  [WIDTH-1:0]    din_b,
    output wire  [WIDTH-1:0]    dout_b
);

`ifdef USE_SRAM_MACRO
    // Thiết kế không đọc từ Port B , khóa cứng ngõ ra dout_b về 0
    assign dout_b = {WIDTH{1'b0}};
    wire [WIDTH-1:0] macro_dout_a;
`ifdef SYNTHESIS
    assign dout_a = macro_dout_a;
`else
    assign #0.1 dout_a = macro_dout_a;
`endif
    // tạo ra mạch phần cứng bên trong sram_dp để xử lý wrapper
    genvar gi;
    generate
        // u_sram0 (16384 x 8-bit = 16 KB): Ghép chiều sâu 4 khối 4096x8 
        // dây nội bộ bên trong U_sram0 để wrapper các Bank(4089x8)
        if (DEPTH == 16384 && WIDTH == 8) begin : gen_sram0_16kx8
            wire [1:0] wr_bank_sel = addr_b[13:12];
            wire [1:0] rd_bank_sel = addr_a[13:12];
            wire [7:0] bank_dout    [0:3]; // tạo 4 đây đẩy data của 4 bank 
            wire [7:0] unused_dout0 [0:3]; // ?
            // Chốt chỉ số bank vừa đọc trễ 1 nhịp clock để điều khiển Mux đầu ra 
            reg [1:0] rd_bank_q;// phải lưu vì nó dùng ở lớp wrapper bên ngoài các sram macro , để chọn Bank đi ra Bus
`ifndef SYNTHESIS
            initial rd_bank_q = 2'd0;
`endif
            always @(posedge clk) begin
                if (en_a)
                    rd_bank_q <= rd_bank_sel;
            end

            for (gi = 0; gi < 4; gi = gi + 1) begin : u_bank_4kx8
                localparam [1:0] BANK_ID = gi;
                wire wr_hit = en_b & we_b & (wr_bank_sel == BANK_ID);
                wire rd_hit = en_a & (~we_a) & (rd_bank_sel == BANK_ID);

                dpram_1rw_1r_4096x8 u_sram0_macro (
                    // Port 0 (RW): Dùng làm cổng Ghi (csb0, web0 tích cực mức thấp)
                    .clk0   (clk),
                    .csb0   (~wr_hit),
                    .web0   (~wr_hit),
                    .addr0  (addr_b[11:0]),
                    .din0   (din_b),
                    .dout0  (unused_dout0[gi]),
                    // Port 1 (R) : Dùng làm cổng Đọc (csb1 tích cực mức thấp)
                    .clk1   (clk),
                    .csb1   (~rd_hit),
                    .addr1  (addr_a[11:0]),
                    .dout1  (bank_dout[gi])
                );
            end

            assign macro_dout_a = bank_dout[rd_bank_q];
    // 2. u_acc_sram (256 x 32-bit = 1 KB): Ghép chiều rộng 4 khối 256x8
        end else if (DEPTH == 256 && WIDTH == 32) begin : gen_acc_256x32
            wire wr_act = en_b & we_b;
            wire rd_act = en_a & (~we_a);
            wire [7:0] unused_acc_dout0 [0:3];
            for (gi = 0; gi < 4; gi = gi + 1) begin : u_slice_256x8
                dpram_1rw_1r_256x8 u_acc_macro (
                    // Port 0 (RW): Dùng làm cổng Ghi
                    .clk0   (clk),
                    .csb0   (~wr_act),
                    .web0   (~wr_act),
                    .ADDR0  (addr_b[7:0]),
                    .DIN0   (din_b[gi*8 +: 8]),
                    .DOUT0  (unused_acc_dout0[gi]),
                    // Port 1 (R) : Dùng làm cổng Đọc
                    .clk1   (clk),
                    .csb1   (~rd_act),
                    .ADDR1  (addr_a[7:0]),
                    .DOUT1  (macro_dout_a[gi*8 +: 8])
                );
            end
        end
    endgenerate

`else
    // Mô hình Hành vi gốc (chạy khi không định nghĩa USE_SRAM_MACRO)
    (* ram_style = "block" *) reg [WIDTH-1:0] mem [0:DEPTH-1];
    reg [WIDTH-1:0] dout_a_r;
    reg [WIDTH-1:0] dout_b_r;
    assign dout_a = dout_a_r;
    assign dout_b = dout_b_r;
    // Port A
    always @(posedge clk) begin
        if (en_a) begin
            if (we_a) begin
                mem[addr_a] <= din_a;
                dout_a_r    <= din_a;
            end else begin
                dout_a_r <= mem[addr_a];
            end
        end
    end
    // Port B
    always @(posedge clk) begin
        if (en_b) begin
            if (we_b) begin
                mem[addr_b] <= din_b;
                dout_b_r    <= din_b;
            end else begin
                dout_b_r <= mem[addr_b];
            end
        end
    end
`ifndef SYNTHESIS
    integer idx;
    initial begin
        dout_a_r = {WIDTH{1'b0}};
        dout_b_r = {WIDTH{1'b0}};
        for (idx = 0; idx < DEPTH; idx = idx + 1) begin
            mem[idx] = {WIDTH{1'b0}};
        end
    end
    always @(posedge clk) begin
        if (en_a && (addr_a >= DEPTH)) begin
            $display("ERROR: SRAM Port A address out of bounds: %0d >= %0d", addr_a, DEPTH);
        end
        if (en_b && (addr_b >= DEPTH)) begin
            $display("ERROR: SRAM Port B address out of bounds: %0d >= %0d", addr_b, DEPTH);
        end
    end
`endif
`endif 
endmodule
`default_nettype wire
