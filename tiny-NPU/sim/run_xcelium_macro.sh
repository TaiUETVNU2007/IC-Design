#!/usr/bin/env bash
# =============================================================================
# Script chạy RTL Simulation Lần 2 với khối SRAM Macro (Bước 4 - Cadence Xcelium)
# Cách dùng (tại thư mục sim/):
#   ./run_xcelium_macro.sh          # Chạy cả 3 case với SRAM Macro (4x 4096x8 + 4x 256x8)
#   ./run_xcelium_macro.sh 1        # Chạy riêng Case 1
#   ./run_xcelium_macro.sh gui 1    # Mở SimVision GUI soi sóng chân SRAM Macro ở Case 1
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

MODE="${1:-all}"
SUBCASE="${2:-all}"

if [ ! -f "../vectors/case1/mat_A.hex" ]; then
    echo "=== Generating hex test vectors via Python golden model ==="
    python3 ../python/gen_test_vectors.py
fi

PLUSARGS=()
GUI_ARGS=()

if [ "$MODE" = "gui" ]; then
    GUI_ARGS=(-linedebug -gui)
    if [ "$SUBCASE" != "all" ]; then
        PLUSARGS=("+CASE=$SUBCASE")
    fi
elif [ "$MODE" != "all" ]; then
    PLUSARGS=("+CASE=$MODE")
fi

XRUN_OPTS=(
    -64bit
    -clean
    -access +rwc
    -define CADENCE
    -define USE_SRAM_MACRO
    -timescale 1ns/1ps
    -top tb_gemm_sram
    -f filelist_macro.f
    -l xrun_macro.log
)

echo "=== Launching Cadence Xcelium WITH SRAM MACROS (mode=$MODE) ==="
xrun "${XRUN_OPTS[@]}" "${PLUSARGS[@]}" "${GUI_ARGS[@]}"

if [ "$MODE" != "gui" ]; then
    echo ""
    echo "=== Waveform saved to sim/waves.shm | Log saved to sim/xrun_macro.log ==="
fi
