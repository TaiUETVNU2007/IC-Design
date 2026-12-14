// =============================================================================
// Filelist chạy RTL Simulation với SRAM Macro (Bước 4 - FreePDK45 OpenRAM)
// Chạy từ thư mục sim/ :  ./run_xcelium_macro.sh
// =============================================================================

// 1. Include directory for Verilog-2001 package headers
+incdir+../rtl/pkg

// 2. OpenRAM Verilog Simulation Models (4x 4096x8 cho SRAM0 & 4x 256x8 cho ACC SRAM)
../sram_macros/dpram_1rw_1r_4096x8.v
../sram_macros/dpram_1rw_1r_256x8.v

// 3. SRAM Wrapper (khi có +define+USE_SRAM_MACRO sẽ ghép các khối Macro ở trên)
../rtl/mem/sram_dp.v

// 4. GEMM Engine Core (MAC -> PE -> 16x16 Systolic Array -> Tiling Controller)
../rtl/gemm/mac_int8.v
../rtl/gemm/mac_fp16.v
../rtl/gemm/pe.v
../rtl/gemm/systolic_array.v
../rtl/gemm/gemm_ctrl.v

// 5. Self-checking Testbench
tb_gemm_sram.v
