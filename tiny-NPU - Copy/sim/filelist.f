// =============================================================================
// Filelist tối giản cho Standalone GEMM Verification trên Cadence Xcelium (Verilog-2001)
// Chạy từ thư mục sim/ :  xrun -64bit -access +rwc -define CADENCE -f filelist.f
// =============================================================================

// 1. Include directory for Verilog-2001 package headers (npu_pkg.vh, isa_pkg.vh, fp16_utils_pkg.vh)
+incdir+../rtl/pkg

// 2. On-chip Dual-Port SRAM (dùng cho SRAM0 64KB & ACC SRAM 256x32b)
../rtl/mem/sram_dp.v

// 3. GEMM Engine Core (MAC -> PE -> 16x16 Systolic Array -> Tiling Controller)
../rtl/gemm/mac_int8.v
../rtl/gemm/mac_fp16.v
../rtl/gemm/pe.v
../rtl/gemm/systolic_array.v
../rtl/gemm/gemm_ctrl.v

// 4. Self-checking Testbench (đọc mat_A.hex, mat_B.hex, mat_C_golden.hex bằng $readmemh)
tb_gemm_sram.v
