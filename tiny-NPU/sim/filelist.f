// =============================================================================
// Filelist tối giản cho Standalone GEMM Verification trên Cadence Xcelium
// Chạy từ thư mục sim/ :  xrun -64bit -sv -access +rwc -define CADENCE -f filelist.f
// =============================================================================

// 1. Packages (constants, flags, requantize, fp16 helpers)
../rtl/pkg/npu_pkg.sv
../rtl/pkg/isa_pkg.sv
../rtl/pkg/fp16_utils_pkg.sv

// 2. On-chip Dual-Port SRAM (dùng cho SRAM0 64KB & ACC SRAM 256x32b)
../rtl/mem/sram_dp.sv

// 3. GEMM Engine Core (MAC -> PE -> 16x16 Systolic Array -> Tiling Controller)
../rtl/gemm/mac_int8.sv
../rtl/gemm/mac_fp16.sv
../rtl/gemm/pe.sv
../rtl/gemm/systolic_array.sv
../rtl/gemm/gemm_ctrl.sv

// 4. Self-checking Testbench (đọc mat_A.hex, mat_B.hex, mat_C_golden.hex bằng $readmemh)
tb_gemm_sram.sv
