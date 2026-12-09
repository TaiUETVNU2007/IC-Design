#!/usr/bin/env bash
# =============================================================================
# Script chạy Simulation & mở SimVision trên Cadence Xcelium (Linux Server)
# (Bản thuần Verilog-2001, giữ nguyên form & cách gọi như bản cũ)
#
# Cách dùng (đứng tại thư mục sim/ hoặc gốc tiny-NPU/):
#   ./run_xcelium.sh              # Chạy cả 3 case (batch), in PASS/FAIL ra CMD + tạo waves.shm
#   ./run_xcelium.sh all          # Giống trên (chạy cả 3 case)
#   ./run_xcelium.sh 1            # Chỉ chạy Case 1 (4x4) ở chế độ batch
#   ./run_xcelium.sh 2            # Chỉ chạy Case 2 (10x14x12)
#   ./run_xcelium.sh 3            # Chỉ chạy Case 3 (36x50x28 multi-tile)
#   ./run_xcelium.sh custom       # Chạy bộ vector gốc tại ../vectors/{mat_A,mat_B,mat_C_golden}.hex
#   ./run_xcelium.sh gui          # Mở SimVision GUI chạy cả 3 case
#   ./run_xcelium.sh gui 1        # Mở SimVision GUI chỉ chạy Case 1 (dễ soi sóng nhất!)
#   ./run_xcelium.sh view         # Mở lại file sóng waves.shm đã chạy trước đó
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

MODE="${1:-all}"
SUBCASE="${2:-all}"

if [ "$MODE" = "view" ]; then
    echo "=== Opening waves.shm in SimVision ==="
    simvision waves.shm &
    exit 0
fi

# Nếu chưa có file vector thì tự gọi Python sinh trước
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
    -timescale 1ns/1ps
    -top tb_gemm_sram
    -f filelist.f
    -l xrun.log
)

echo "=== Launching Cadence Xcelium (mode=$MODE) ==="
xrun "${XRUN_OPTS[@]}" "${PLUSARGS[@]}" "${GUI_ARGS[@]}"

if [ "$MODE" != "gui" ]; then
    echo ""
    echo "=== Waveform saved to sim/waves.shm | Log saved to sim/xrun.log ==="
    echo "=== To inspect waveforms in SimVision: simvision waves.shm &    ==="
fi
