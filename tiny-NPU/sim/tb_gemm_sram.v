// =============================================================================
// tb_gemm_sram.v — Standalone GEMM + SRAM Self-Checking Testbench (Verilog-2001)
//
// Sơ đồ kết nối kiểm chứng:
//   [mat_A.hex, mat_B.hex] --($readmemh)--> SRAM0 (64KB, 8-bit)
//                                              |  ^
//                                              v  |
//                  ACC SRAM (256x32b) <---> gemm_ctrl <---> systolic_array (16x16)
//                                              |
//                                              v
//   [mat_C_golden.hex] ----($readmemh)----> So khớp từng phần tử -> Xuất PASS/FAIL ra CMD
//
// Tham số dòng lệnh tùy chọn:
//   (mặc định) : chạy lần lượt cả 3 case (case1, case2, case3)
//   +CASE=1    : chỉ chạy Case 1 (4x4 * 4x4)
//   +CASE=2    : chỉ chạy Case 2 (10x14 * 14x12, odd single-tile + requant)
//   +CASE=3    : chỉ chạy Case 3 (36x50 * 50x28, multi-tile + multi-K ACC SRAM)
//   +CASE=custom : chạy bộ file gốc ../vectors/{mat_A.hex, mat_B.hex, mat_C_golden.hex}
// =============================================================================
`timescale 1ns/1ps
`default_nettype none

module tb_gemm_sram;
    `include "npu_pkg.vh"
    `include "isa_pkg.vh"

    // =========================================================================
    // 1. Clock & Reset (100 MHz -> chu kỳ 10ns)
    // =========================================================================
    reg clk;
    reg rst_n;

    initial clk = 1'b0;
    always #5 clk = ~clk;

    // =========================================================================
    // 2. Xuất dạng sóng (SHM cho Cadence SimVision, VCD cho trình mô phỏng khác)
    // =========================================================================
`ifdef CADENCE
    initial begin
        $shm_open("waves.shm");
        $shm_probe(tb_gemm_sram, "AS");
    end
`else
    initial begin
        $dumpfile("gemm_sim.vcd");
        $dumpvars(0, tb_gemm_sram);
    end
`endif

    // =========================================================================
    // 3. Khai báo tín hiệu kết nối SRAM0, ACC SRAM, gemm_ctrl, systolic_array
    // =========================================================================
    localparam SRAM0_DEPTH = 16384; // 16KB
    localparam SRAM0_AW    = 14;

    // Địa chỉ phân vùng trong SRAM0
    localparam [15:0] BASE_A = 16'h0000; // Vùng chứa ma trận A (4KB: 0x0000..0x0FFF)
    localparam [15:0] BASE_B = 16'h1000; // Vùng chứa ma trận B (4KB: 0x1000..0x1FFF)
    localparam [15:0] BASE_C = 16'h2000; // Vùng chứa kết quả C (8KB: 0x2000..0x3FFF)

    // Giao tiếp lệnh điều khiển vào gemm_ctrl
    reg         cmd_valid;
    reg  [15:0] cmd_src0, cmd_src1, cmd_dst;
    reg  [15:0] cmd_M, cmd_N, cmd_K;
    reg  [7:0]  cmd_flags;
    reg  [15:0] cmd_imm;
    reg         cmd_dtype;
    wire        gm_busy, gm_done;

    // Giao tiếp gemm_ctrl <-> SRAM0
    wire        gm_rd_en, gm_wr_en;
    wire [SRAM0_AW-1:0] gm_rd_addr, gm_wr_addr;
    wire [7:0]  gm_rd_data, gm_wr_data;

    // Giao tiếp Testbench <-> SRAM0 (chỉ kích hoạt khi gm_busy == 0)
    reg         tb_rd_en, tb_wr_en;
    reg  [15:0] tb_rd_addr, tb_wr_addr;
    reg  [7:0]  tb_wr_data;
    wire [7:0]  sram0_dout_a;

    // Bộ ghép kênh (Mux) cổng truy cập SRAM0
    reg                 sram0_en_a;
    reg  [SRAM0_AW-1:0] sram0_addr_a;
    reg                 sram0_en_b, sram0_we_b;
    reg  [SRAM0_AW-1:0] sram0_addr_b;
    reg  [7:0]          sram0_din_b;

    always @(*) begin
        if (gm_busy) begin
            sram0_en_a   = gm_rd_en;
            sram0_addr_a = gm_rd_addr;
            sram0_en_b   = gm_wr_en;
            sram0_we_b   = gm_wr_en;
            sram0_addr_b = gm_wr_addr;
            sram0_din_b  = gm_wr_data;
        end else begin
            sram0_en_a   = tb_rd_en;
            sram0_addr_a = tb_rd_addr[SRAM0_AW-1:0];
            sram0_en_b   = tb_wr_en;
            sram0_we_b   = tb_wr_en;
            sram0_addr_b = tb_wr_addr[SRAM0_AW-1:0];
            sram0_din_b  = tb_wr_data;
        end
    end
    assign gm_rd_data = sram0_dout_a;

    // Giao tiếp gemm_ctrl <-> ACC SRAM (256 x 32-bit)
    wire               acc_rd_en, acc_wr_en;
    wire [7:0]         acc_rd_addr, acc_wr_addr;
    wire signed [31:0] acc_rd_data, acc_wr_data;

    // Giao tiếp gemm_ctrl <-> systolic_array (16x16, packed Verilog-2001 buses)
    wire               sa_clear, sa_en;
    wire               sa_dtype_fp16;
    wire [16*8-1:0]    sa_a_col;
    wire [16*8-1:0]    sa_b_row;
    wire [16*16-1:0]   sa_a_col_fp16;
    wire [16*16-1:0]   sa_b_row_fp16;
    wire [16*16*32-1:0] sa_acc;
    wire               sa_acc_valid;

    // =========================================================================
    // 4. Khởi tạo các Module Phần cứng (DUT)
    // =========================================================================
    sram_dp #(
        .DEPTH (SRAM0_DEPTH),
        .WIDTH (8)
    ) u_sram0 (
        .clk    (clk),
        .en_a   (sram0_en_a),
        .we_a   (1'b0),
        .addr_a (sram0_addr_a),
        .din_a  (8'd0),
        .dout_a (sram0_dout_a),
        .en_b   (sram0_en_b),
        .we_b   (sram0_we_b),
        .addr_b (sram0_addr_b),
        .din_b  (sram0_din_b),
        .dout_b ()
    );

    sram_dp #(
        .DEPTH (256),
        .WIDTH (32)
    ) u_acc_sram (
        .clk    (clk),
        .en_a   (acc_rd_en),
        .we_a   (1'b0),
        .addr_a (acc_rd_addr),
        .din_a  (32'd0),
        .dout_a (acc_rd_data),
        .en_b   (acc_wr_en),
        .we_b   (acc_wr_en),
        .addr_b (acc_wr_addr),
        .din_b  (acc_wr_data),
        .dout_b ()
    );

    gemm_ctrl #(
        .ARRAY_M     (16),
        .ARRAY_N     (16),
        .DATA_W      (8),
        .ACC_W       (32),
        .SRAM_ADDR_W (SRAM0_AW)
    ) u_gemm_ctrl (
        .clk           (clk),
        .rst_n         (rst_n),
        .cmd_valid     (cmd_valid),
        .cmd_src0      (cmd_src0),
        .cmd_src1      (cmd_src1),
        .cmd_dst       (cmd_dst),
        .cmd_M         (cmd_M),
        .cmd_N         (cmd_N),
        .cmd_K         (cmd_K),
        .cmd_flags     (cmd_flags),
        .cmd_imm       (cmd_imm),
        .cmd_dtype     (cmd_dtype),
        .sram_rd_en    (gm_rd_en),
        .sram_rd_addr  (gm_rd_addr),
        .sram_rd_data  (gm_rd_data),
        .sram_wr_en    (gm_wr_en),
        .sram_wr_addr  (gm_wr_addr),
        .sram_wr_data  (gm_wr_data),
        .acc_rd_en     (acc_rd_en),
        .acc_rd_addr   (acc_rd_addr),
        .acc_rd_data   (acc_rd_data),
        .acc_wr_en     (acc_wr_en),
        .acc_wr_addr   (acc_wr_addr),
        .acc_wr_data   (acc_wr_data),
        .sa_clear      (sa_clear),
        .sa_en         (sa_en),
        .sa_a_col      (sa_a_col),
        .sa_b_row      (sa_b_row),
        .sa_acc        (sa_acc),
        .dtype_fp16    (sa_dtype_fp16),
        .sa_a_col_fp16 (sa_a_col_fp16),
        .sa_b_row_fp16 (sa_b_row_fp16),
        .busy          (gm_busy),
        .done          (gm_done)
    );

    systolic_array #(
        .M      (16),
        .N      (16),
        .DATA_W (8),
        .ACC_W  (32)
    ) u_systolic (
        .clk        (clk),
        .rst_n      (rst_n),
        .clear_acc  (sa_clear),
        .en         (sa_en),
        .dtype_fp16 (sa_dtype_fp16),
        .a_col      (sa_a_col),
        .b_row      (sa_b_row),
        .a_col_fp16 (sa_a_col_fp16),
        .b_row_fp16 (sa_b_row_fp16),
        .acc_out    (sa_acc),
        .acc_valid  (sa_acc_valid)
    );

    // =========================================================================
    // 5. Tín hiệu Debug đặt sẵn ở top để kéo nhanh vào cửa sổ SimVision
    // =========================================================================
    wire [3:0]         dbg_fsm_state  = u_gemm_ctrl.state;
    wire [7:0]         dbg_m_tile     = u_gemm_ctrl.m_tile_r;
    wire [7:0]         dbg_n_tile     = u_gemm_ctrl.n_tile_r;
    wire [7:0]         dbg_k_tile     = u_gemm_ctrl.k_tile_r;
    wire [4:0]         dbg_m_eff      = u_gemm_ctrl.m_eff;
    wire [4:0]         dbg_n_eff      = u_gemm_ctrl.n_eff;
    wire [4:0]         dbg_k_eff      = u_gemm_ctrl.k_eff;
    wire [5:0]         dbg_stream_cnt = u_gemm_ctrl.stream_cnt;
    wire signed [7:0]  dbg_a_row0     = $signed(sa_a_col[0*8 +: 8]);
    wire signed [7:0]  dbg_a_row1     = $signed(sa_a_col[1*8 +: 8]);
    wire signed [7:0]  dbg_b_col0     = $signed(sa_b_row[0*8 +: 8]);
    wire signed [7:0]  dbg_b_col1     = $signed(sa_b_row[1*8 +: 8]);
    wire signed [31:0] dbg_pe00_acc   = $signed(sa_acc[(0*16 + 0)*32 +: 32]);
    wire signed [31:0] dbg_pe01_acc   = $signed(sa_acc[(0*16 + 1)*32 +: 32]);
    wire signed [31:0] dbg_pe10_acc   = $signed(sa_acc[(1*16 + 0)*32 +: 32]);
    wire signed [31:0] dbg_pe11_acc   = $signed(sa_acc[(1*16 + 1)*32 +: 32]);

    // =========================================================================
    // 6. Bộ đệm trung gian dùng cho $readmemh đọc file từ Python
    // =========================================================================
    localparam MAX_ELEMS = 16384; // Đủ cho ma trận tới 128x128 = 16KB
    reg [15:0]       cfg_words      [0:5];
    reg [7:0]        hex_mat_A      [0:MAX_ELEMS-1];
    reg [7:0]        hex_mat_B      [0:MAX_ELEMS-1];
    reg [7:0]        hex_mat_C_gold [0:MAX_ELEMS-1];
    reg signed [7:0] dut_mat_C      [0:MAX_ELEMS-1];

    integer total_cases_run;
    integer total_cases_pass;
    integer total_cases_fail;

    // =========================================================================
    // 7. Task đọc / ghi 1 byte trên SRAM0 qua cổng Testbench
    // =========================================================================
    task sram0_write_byte;
        input [15:0] addr;
        input [7:0]  data;
        begin
            @(negedge clk);
            tb_wr_en   = 1'b1;
            tb_wr_addr = addr;
            tb_wr_data = data;
            @(posedge clk);
            #1;
            tb_wr_en   = 1'b0;
        end
    endtask

    task sram0_read_byte;
        input  [15:0] addr;
        output [7:0]  data;
        begin
            @(negedge clk);
            tb_rd_en   = 1'b1;
            tb_rd_addr = addr;
            @(posedge clk);
            // Chờ qua sườn âm + DELAY=3ns của model OpenRAM (vẫn nằm trong cùng chu kỳ đọc 10ns)
            @(negedge clk);
            #4;
            data       = sram0_dout_a;
            tb_rd_en   = 1'b0;
        end
    endtask

    // =========================================================================
    // 8. Task chạy 1 kịch bản test từ thư mục chứa mat_A.hex, mat_B.hex, mat_C_golden.hex
    // =========================================================================
    task run_vector_case;
        input [8*64-1:0] case_label;
        input [8*24-1:0] vec_dir;

        integer M, N, K;
        reg transpose_b, do_requant;
        reg [15:0] imm_val;
        reg [7:0] scale_val, shift_val;
        integer num_a, num_b, num_c;
        integer idx, r, c;
        integer cyc_cnt;
        integer mismatch_cnt;
        integer max_abs_err;
        integer diff;
        reg [7:0] rd_val;
        reg signed [7:0] got_s, exp_s;
        integer show_r, show_c;
        reg case_aborted;
        begin
            total_cases_run = total_cases_run + 1;
            case_aborted    = 1'b0;

            // Bước 1: Đọc thông số cấu hình ma trận từ config.hex
            for (idx = 0; idx < 6; idx = idx + 1) cfg_words[idx] = 16'h0000;
            if (vec_dir == "../vectors/case1")
                $readmemh("../vectors/case1/config.hex", cfg_words, 0, 5);
            else if (vec_dir == "../vectors/case2")
                $readmemh("../vectors/case2/config.hex", cfg_words, 0, 5);
            else if (vec_dir == "../vectors/case3")
                $readmemh("../vectors/case3/config.hex", cfg_words, 0, 5);
            else
                $readmemh("../vectors/config.hex", cfg_words, 0, 5);

            M           = cfg_words[0];
            N           = cfg_words[1];
            K           = cfg_words[2];
            transpose_b = cfg_words[3][0];
            do_requant  = cfg_words[4][0];
            imm_val     = cfg_words[5];
            scale_val   = imm_val[7:0];
            shift_val   = imm_val[15:8];

            num_a = M * K;
            num_b = K * N;
            num_c = M * N;

            $display("");
            $display("------------------------------------------------------------------------");
            $display("[TEST CASE %0d] %0s", total_cases_run, case_label);
            $display("  Vector Files : %0s/{mat_A.hex, mat_B.hex, mat_C_golden.hex}", vec_dir);
            $display("  Matrix Shape : A[%0dx%0d] * %s[%0dx%0d] -> C[%0dx%0d]",
                     M, K, transpose_b ? "B^T" : "B", K, N, M, N);
            $display("  Tiling Grid  : m_tiles=%0d, n_tiles=%0d, k_tiles=%0d (Total 16x16 runs = %0d)",
                     (M + 15) / 16, (N + 15) / 16, (K + 15) / 16,
                     ((M + 15) / 16) * ((N + 15) / 16) * ((K + 15) / 16));
            $display("  Post-Process : do_requant=%0d, scale=%0d, shift=%0d",
                     do_requant, scale_val, shift_val);

            if (M <= 0 || N <= 0 || K <= 0 || num_a > MAX_ELEMS || num_b > MAX_ELEMS || num_c > MAX_ELEMS) begin
                $display("  [FAIL] Kich thuoc khong hop le hoac chua doc duoc config.hex (M=%0d, N=%0d, K=%0d)!", M, N, K);
                total_cases_fail = total_cases_fail + 1;
                case_aborted     = 1'b1;
            end

            if (!case_aborted) begin
                // Bước 2: Dùng $readmemh đọc 3 file mat_A.hex, mat_B.hex, mat_C_golden.hex
                if (vec_dir == "../vectors/case1") begin
                    $readmemh("../vectors/case1/mat_A.hex",        hex_mat_A,      0, num_a - 1);
                    $readmemh("../vectors/case1/mat_B.hex",        hex_mat_B,      0, num_b - 1);
                    $readmemh("../vectors/case1/mat_C_golden.hex", hex_mat_C_gold, 0, num_c - 1);
                end else if (vec_dir == "../vectors/case2") begin
                    $readmemh("../vectors/case2/mat_A.hex",        hex_mat_A,      0, num_a - 1);
                    $readmemh("../vectors/case2/mat_B.hex",        hex_mat_B,      0, num_b - 1);
                    $readmemh("../vectors/case2/mat_C_golden.hex", hex_mat_C_gold, 0, num_c - 1);
                end else if (vec_dir == "../vectors/case3") begin
                    $readmemh("../vectors/case3/mat_A.hex",        hex_mat_A,      0, num_a - 1);
                    $readmemh("../vectors/case3/mat_B.hex",        hex_mat_B,      0, num_b - 1);
                    $readmemh("../vectors/case3/mat_C_golden.hex", hex_mat_C_gold, 0, num_c - 1);
                end else begin
                    $readmemh("../vectors/mat_A.hex",        hex_mat_A,      0, num_a - 1);
                    $readmemh("../vectors/mat_B.hex",        hex_mat_B,      0, num_b - 1);
                    $readmemh("../vectors/mat_C_golden.hex", hex_mat_C_gold, 0, num_c - 1);
                end

                // Bước 3: Nạp A (0x0000) và B (0x4000) vào SRAM0; xóa vùng C (0x8000) bằng 0xAA
                for (idx = 0; idx < num_a; idx = idx + 1)
                    sram0_write_byte(BASE_A + idx, hex_mat_A[idx]);
                for (idx = 0; idx < num_b; idx = idx + 1)
                    sram0_write_byte(BASE_B + idx, hex_mat_B[idx]);
                for (idx = 0; idx < num_c; idx = idx + 1)
                    sram0_write_byte(BASE_C + idx, 8'hAA); // poison value chống ăn may trùng 0

                // Bước 4: Phát xung lệnh GEMM sang gemm_ctrl
                @(negedge clk);
                cmd_valid = 1'b1;
                cmd_src0  = BASE_A;
                cmd_src1  = BASE_B;
                cmd_dst   = BASE_C;
                cmd_M     = M;
                cmd_N     = N;
                cmd_K     = K;
                cmd_flags = 8'd0;
                cmd_flags[FLAG_TRANSPOSE_B] = transpose_b;
                cmd_flags[FLAG_REQUANT]     = do_requant;
                cmd_imm   = imm_val;
                cmd_dtype = 1'b0; // INT8 mode
                @(posedge clk);
                @(negedge clk);
                cmd_valid = 1'b0;

                // Bước 5: Chờ phần cứng tính xong (gm_done == 1) và đếm số chu kỳ clock
                cyc_cnt = 0;
                while (!gm_done && cyc_cnt < 500000) begin
                    @(posedge clk);
                    cyc_cnt = cyc_cnt + 1;
                end

                if (!gm_done) begin
                    $display("  [FAIL] TIMEOUT sau %0d clock cycles (gm_done khong len 1)!", cyc_cnt);
                    total_cases_fail = total_cases_fail + 1;
                    case_aborted     = 1'b1;
                end
            end

            if (!case_aborted) begin
                // Chờ 2 nhịp để FSM trở về ST_IDLE và nhả bus SRAM0 cho Testbench
                repeat (2) @(posedge clk);

                // Bước 6: Đọc kết quả từ SRAM0 (BASE_C) và đối chiếu từng phần tử với mat_C_golden.hex
                mismatch_cnt = 0;
                max_abs_err  = 0;
                for (idx = 0; idx < num_c; idx = idx + 1) begin
                    sram0_read_byte(BASE_C + idx, rd_val);
                    got_s = $signed(rd_val);
                    exp_s = $signed(hex_mat_C_gold[idx]);
                    dut_mat_C[idx] = got_s;

                    diff = got_s - exp_s;
                    if (diff < 0) diff = -diff;
                    if (diff > max_abs_err) max_abs_err = diff;

                    if (rd_val !== hex_mat_C_gold[idx]) begin
                        r = idx / N;
                        c = idx % N;
                        if (mismatch_cnt < 10) begin
                            $display("  [MISMATCH] C[%0d][%0d] (addr=0x%04h): RTL_DUT=%0d (0x%02h) != GOLDEN=%0d (0x%02h)",
                                     r, c, BASE_C + idx, got_s, rd_val, exp_s, hex_mat_C_gold[idx]);
                        end
                        mismatch_cnt = mismatch_cnt + 1;
                    end
                end

                // Bước 7: In trích đoạn ma trận kết quả ra CMD để trực tiếp kiểm soát
                show_r = (M <= 6) ? M : 4;
                show_c = (N <= 12) ? N : 8;
                $display("  Preview C_DUT from SRAM0 (showing %0dx%0d of %0dx%0d):", show_r, show_c, M, N);
                for (r = 0; r < show_r; r = r + 1) begin
                    $write("    row %2d: [", r);
                    for (c = 0; c < show_c; c = c + 1) begin
                        $write("%4d", dut_mat_C[r * N + c]);
                        if (c < show_c - 1) $write(" ");
                    end
                    if (N > show_c) $write(" ...");
                    $write("]\n");
                end

                // Bước 8: Kết luận PASS / FAIL cho kịch bản hiện tại
                if (mismatch_cnt == 0) begin
                    $display("  >>> [PASS] %0s | Matched %0d/%0d elements (max_err=0) | Latency = %0d cycles",
                             case_label, num_c, num_c, cyc_cnt);
                    total_cases_pass = total_cases_pass + 1;
                end else begin
                    $display("  >>> [FAIL] %0s | Mismatched %0d/%0d elements (max_err=%0d) | Latency = %0d cycles",
                             case_label, mismatch_cnt, num_c, max_abs_err, cyc_cnt);
                    total_cases_fail = total_cases_fail + 1;
                end
            end
        end
    endtask

    // =========================================================================
    // 9. Luồng chạy chính (Main Stimulus)
    // =========================================================================
    reg [8*16-1:0] selected_case;

    initial begin
        total_cases_run  = 0;
        total_cases_pass = 0;
        total_cases_fail = 0;

        rst_n      = 1'b0;
        cmd_valid  = 1'b0;
        cmd_src0   = 16'd0;
        cmd_src1   = 16'd0;
        cmd_dst    = 16'd0;
        cmd_M      = 16'd0;
        cmd_N      = 16'd0;
        cmd_K      = 16'd0;
        cmd_flags  = 8'd0;
        cmd_imm    = 16'd0;
        cmd_dtype  = 1'b0;
        tb_rd_en   = 1'b0;
        tb_wr_en   = 1'b0;
        tb_rd_addr = 16'd0;
        tb_wr_addr = 16'd0;
        tb_wr_data = 8'd0;

        // Giữ Reset trong 5 chu kỳ clock
        repeat (5) @(posedge clk);
        rst_n = 1'b1;
        repeat (3) @(posedge clk);

        $display("========================================================================");
        $display("  STANDALONE GEMM + SRAM RTL VERIFICATION (Cadence Xcelium / SimVision)");
        $display("  Golden Reference : python/golden/gemm_ref.py ($readmemh)");
        $display("========================================================================");

        selected_case = {16{8'd0}};
        if ($value$plusargs("CASE=%s", selected_case)) begin
            if (selected_case == "1")
                run_vector_case("Case 1: Small 4x4 * 4x4 (Single Tile)", "../vectors/case1");
            else if (selected_case == "2")
                run_vector_case("Case 2: Odd 10x14 * 14x12 (Single Tile + Requant)", "../vectors/case2");
            else if (selected_case == "3")
                run_vector_case("Case 3: Large 36x50 * 50x28 (Multi-Tile + Multi-K ACC SRAM)", "../vectors/case3");
            else if (selected_case == "custom")
                run_vector_case("Custom Matrix from ../vectors/", "../vectors");
            else begin
                $display("[ERROR] Unknown +CASE=%0s (use 1, 2, 3, or custom)", selected_case);
                total_cases_fail = total_cases_fail + 1;
            end
        end else begin
            // Mặc định chạy đủ cả 3 trường hợp ma trận từ nhỏ đến lớn
            run_vector_case("Case 1: Small 4x4 * 4x4 (Single Tile)", "../vectors/case1");
            run_vector_case("Case 2: Odd 10x14 * 14x12 (Single Tile + Requant)", "../vectors/case2");
            run_vector_case("Case 3: Large 36x50 * 50x28 (Multi-Tile + Multi-K ACC SRAM)", "../vectors/case3");
        end

        $display("");
        $display("========================================================================");
        $display("  FINAL VERIFICATION SUMMARY");
        $display("    Total Cases Run : %0d", total_cases_run);
        $display("    Passed          : %0d", total_cases_pass);
        $display("    Failed          : %0d", total_cases_fail);
        if (total_cases_fail == 0 && total_cases_pass > 0)
            $display("  >>> OVERALL STATUS: ALL GEMM MATRIX TESTS PASSED! <<<");
        else
            $display("  >>> OVERALL STATUS: VERIFICATION FAILED! <<<");
        $display("========================================================================");

        repeat (5) @(posedge clk);
        $finish;
    end

endmodule

`default_nettype wire
