#!/usr/bin/env python3
"""
Test Vector Generator for Standalone GEMM RTL Verification (Cadence Xcelium).

- Calls `golden.gemm_ref.gemm_int8()` directly when NumPy is installed.
- Automatically falls back to a bit-identical pure-Python implementation of
  `gemm_ref.py` + `quant.py` if NumPy is not installed on the lab server.
- Generates for each test case:
    * mat_A.hex        : Input matrix A [M x K] in 2-digit two's complement hex (row-major)
    * mat_B.hex        : Input matrix B [K x N] (or [N x K] if transpose_b) in hex
    * mat_C_golden.hex : Expected output C [M x N] in 2-digit hex
    * config.hex       : 6 x 16-bit hex words [M, N, K, transpose_b, do_requant, (shift<<8)|scale]
    * mat_info.txt     : Human-readable decimal matrices & tiling breakdown for inspection

Usage:
    # Generate all 3 default test cases (case1, case2, case3):
    python3 python/gen_test_vectors.py

    # Generate a custom matrix test case into vectors/custom/ (and vectors/):
    python3 python/gen_test_vectors.py --custom -M 24 -K 48 -N 20 --scale 1 --shift 5
"""

import argparse
import os
import random
import sys

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
ROOT_DIR = os.path.dirname(SCRIPT_DIR)
sys.path.insert(0, SCRIPT_DIR)

# -----------------------------------------------------------------------------
# Import official golden model `gemm_ref.py` (with pure-Python fallback if no numpy)
# -----------------------------------------------------------------------------
USING_NUMPY_GOLDEN = False
try:
    import numpy as np
    from golden.gemm_ref import gemm_int8 as _np_gemm_int8
    USING_NUMPY_GOLDEN = True
except ImportError:
    np = None
    _np_gemm_int8 = None


def _pure_requantize(acc: int, scale: int, shift: int) -> int:
    """Bit-exact mirror of golden/quant.py::requantize & npu_pkg.sv::requantize."""
    product = int(acc) * int(scale)
    if shift > 0:
        product += 1 << (shift - 1)
    shifted = product >> shift
    if shifted > 127:
        return 127
    if shifted < -128:
        return -128
    return int(shifted)


def compute_gemm_golden(A_rows, B_rows, M, N, K, scale=1, shift=0, transpose_b=False, do_requant=True):
    """
    Calls `golden.gemm_ref.gemm_int8` directly when NumPy is available,
    otherwise uses the bit-identical pure-Python reference.
    """
    eff_scale = scale if do_requant else 1
    eff_shift = shift if do_requant else 0

    if USING_NUMPY_GOLDEN:
        A_np = np.array(A_rows, dtype=np.int8)
        B_np = np.array(B_rows, dtype=np.int8)
        C_np = _np_gemm_int8(
            A_np,
            B_np,
            bias=None,
            scale=eff_scale,
            shift=eff_shift,
            transpose_b=transpose_b,
            relu=False,
        )
        return C_np.tolist()

    # Pure-Python bit-exact mirror of golden/gemm_ref.py
    INT32_MIN = -(1 << 31)
    INT32_MAX = (1 << 31) - 1
    C_rows = []
    for i in range(M):
        row_out = []
        for j in range(N):
            acc = 0
            for k in range(K):
                b_val = B_rows[j][k] if transpose_b else B_rows[k][j]
                acc += int(A_rows[i][k]) * int(b_val)
            if acc > INT32_MAX:
                acc = INT32_MAX
            elif acc < INT32_MIN:
                acc = INT32_MIN
            row_out.append(_pure_requantize(acc, eff_scale, eff_shift))
        C_rows.append(row_out)
    return C_rows


def int8_to_hex(val: int) -> str:
    """Convert signed int8 [-128..127] to 2-digit lowercase hex."""
    assert -128 <= val <= 127, f"Out of int8 range: {val}"
    return f"{(val & 0xFF):02x}"


def write_hex_matrix(filepath: str, matrix_2d) -> None:
    os.makedirs(os.path.dirname(filepath), exist_ok=True)
    with open(filepath, "w", encoding="utf-8", newline="\n") as f:
        for row in matrix_2d:
            for val in row:
                f.write(int8_to_hex(int(val)) + "\n")


def write_config_hex(filepath: str, M: int, N: int, K: int, transpose_b: bool, do_requant: bool, scale: int, shift: int) -> None:
    imm = ((shift & 0xFF) << 8) | (scale & 0xFF)
    words = [
        M & 0xFFFF,
        N & 0xFFFF,
        K & 0xFFFF,
        1 if transpose_b else 0,
        1 if do_requant else 0,
        imm & 0xFFFF,
    ]
    with open(filepath, "w", encoding="utf-8", newline="\n") as f:
        for w in words:
            f.write(f"{w:04x}\n")


def format_matrix_preview(name: str, mat, max_rows: int = 12, max_cols: int = 12) -> str:
    rows = len(mat)
    cols = len(mat[0]) if rows > 0 else 0
    lines = [f"{name} (shape {rows}x{cols}, signed int8):"]
    r_show = min(rows, max_rows)
    c_show = min(cols, max_cols)
    for r in range(r_show):
        vals = " ".join(f"{int(mat[r][c]):4d}" for c in range(c_show))
        suffix = "  ..." if cols > max_cols else ""
        lines.append(f"  row {r:2d}: [{vals}{suffix}]")
    if rows > max_rows:
        lines.append(f"  ... ({rows - max_rows} more rows omitted in preview; full data in .hex)")
    return "\n".join(lines)


def generate_case(
    out_dir: str,
    title: str,
    M: int,
    K: int,
    N: int,
    do_requant: bool,
    scale: int,
    shift: int,
    transpose_b: bool,
    seed: int,
    val_range=(-16, 16),
    fixed_A=None,
    fixed_B=None,
):
    rng = random.Random(seed)
    lo, hi = val_range

    if fixed_A is not None:
        A = fixed_A
    else:
        A = [[rng.randint(lo, hi) for _ in range(K)] for _ in range(M)]

    if fixed_B is not None:
        B = fixed_B
    else:
        b_rows = N if transpose_b else K
        b_cols = K if transpose_b else N
        B = [[rng.randint(lo, hi) for _ in range(b_cols)] for _ in range(b_rows)]

    C = compute_gemm_golden(
        A, B, M=M, N=N, K=K, scale=scale, shift=shift, transpose_b=transpose_b, do_requant=do_requant
    )

    os.makedirs(out_dir, exist_ok=True)
    path_a = os.path.join(out_dir, "mat_A.hex")
    path_b = os.path.join(out_dir, "mat_B.hex")
    path_c = os.path.join(out_dir, "mat_C_golden.hex")
    path_cfg = os.path.join(out_dir, "config.hex")
    path_info = os.path.join(out_dir, "mat_info.txt")

    write_hex_matrix(path_a, A)
    write_hex_matrix(path_b, B)
    write_hex_matrix(path_c, C)
    write_config_hex(path_cfg, M, N, K, transpose_b, do_requant, scale, shift)

    m_tiles = (M + 15) // 16
    n_tiles = (N + 15) // 16
    k_tiles = (K + 15) // 16

    info_lines = [
        "=" * 72,
        f"Test Case : {title}",
        f"Backend   : {'golden/gemm_ref.py (NumPy)' if USING_NUMPY_GOLDEN else 'golden/gemm_ref.py mirror (Pure Python)'}",
        f"Operation : C[{M}x{N}] = A[{M}x{K}] * {'B^T' if transpose_b else 'B'}[{K}x{N}]",
        f"Requant   : do_requant={int(do_requant)}, scale={scale}, shift={shift}",
        f"Tiling    : m_tiles={m_tiles}, n_tiles={n_tiles}, k_tiles={k_tiles} (Total 16x16 runs = {m_tiles * n_tiles * k_tiles})",
        f"Files     : mat_A.hex ({M*K} bytes), mat_B.hex ({K*N} bytes), mat_C_golden.hex ({M*N} bytes)",
        "=" * 72,
        "",
        format_matrix_preview("Matrix A", A),
        "",
        format_matrix_preview("Matrix B" + (" (stored [N x K])" if transpose_b else ""), B),
        "",
        format_matrix_preview("Golden Output Matrix C", C),
        "",
    ]
    with open(path_info, "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(info_lines))

    print(f"[GENERATED] {title}")
    print(f"            Dir   : {os.path.relpath(out_dir, ROOT_DIR)}")
    print(f"            Shape : A[{M}x{K}] * B[{K}x{N}] -> C[{M}x{N}] | tiles={m_tiles}x{n_tiles}x{k_tiles} | scale={scale}, shift={shift}")


def copy_case_to_root_vectors(src_dir: str, vec_root: str) -> None:
    for fname in ("mat_A.hex", "mat_B.hex", "mat_C_golden.hex", "config.hex", "mat_info.txt"):
        with open(os.path.join(src_dir, fname), "rb") as fin:
            data = fin.read()
        with open(os.path.join(vec_root, fname), "wb") as fout:
            fout.write(data)


def main():
    parser = argparse.ArgumentParser(description="Generate hex test vectors using gemm_ref.py")
    parser.add_argument("--custom", action="store_true", help="Generate a single custom matrix test case")
    parser.add_argument("-M", type=int, default=16, help="Rows of A and C")
    parser.add_argument("-K", type=int, default=16, help="Cols of A / Rows of B")
    parser.add_argument("-N", type=int, default=16, help="Cols of B and C")
    parser.add_argument("--scale", type=int, default=1, help="Requantize scale (uint8, 1..127)")
    parser.add_argument("--shift", type=int, default=4, help="Requantize right shift (0..31)")
    parser.add_argument("--no-requant", action="store_true", help="Disable requantize (saturate int32 -> int8 only)")
    parser.add_argument("--transpose-b", action="store_true", help="Store B as [N x K] and set TRANSPOSE_B flag")
    parser.add_argument("--seed", type=int, default=2026, help="Random seed")
    args = parser.parse_args()

    vec_root = os.path.join(ROOT_DIR, "vectors")
    print("=" * 72)
    if USING_NUMPY_GOLDEN:
        print("Golden Reference Engine: python/golden/gemm_ref.py (NumPy active)")
    else:
        print("Golden Reference Engine: Pure-Python mirror of gemm_ref.py (NumPy not installed)")
    print("=" * 72)

    if args.custom:
        custom_dir = os.path.join(vec_root, "custom")
        generate_case(
            out_dir=custom_dir,
            title=f"Custom Matrix ({args.M}x{args.K} * {args.K}x{args.N})",
            M=args.M,
            K=args.K,
            N=args.N,
            do_requant=not args.no_requant,
            scale=args.scale,
            shift=args.shift,
            transpose_b=args.transpose_b,
            seed=args.seed,
            val_range=(-16, 16),
        )
        copy_case_to_root_vectors(custom_dir, vec_root)
        print(f"\nCopied custom vectors to {os.path.relpath(vec_root, ROOT_DIR)}/ (mat_A.hex, mat_B.hex, mat_C_golden.hex)")
        return

    # -------------------------------------------------------------------------
    # Case 1: Small 4x4 * 4x4 (Single Tile, no requant, easy manual check)
    # -------------------------------------------------------------------------
    fixed_A_c1 = [
        [ 1,  2, -1,  3],
        [ 0, -2,  4,  1],
        [ 3,  1,  2, -2],
        [-1,  3,  0,  2],
    ]
    fixed_B_c1 = [
        [ 2, -1,  0,  3],
        [ 1,  4, -2,  1],
        [-3,  2,  1,  0],
        [ 2,  0,  3, -1],
    ]
    c1_dir = os.path.join(vec_root, "case1")
    generate_case(
        out_dir=c1_dir,
        title="Case 1: Small 4x4 * 4x4 (Single Tile, Easy Hand-Calculation, No Requant)",
        M=4,
        K=4,
        N=4,
        do_requant=False,
        scale=1,
        shift=0,
        transpose_b=False,
        seed=1,
        fixed_A=fixed_A_c1,
        fixed_B=fixed_B_c1,
    )

    # -------------------------------------------------------------------------
    # Case 2: Medium Odd-Sized 10x14 * 14x12 (Single Tile < 16 + Requantize)
    # -------------------------------------------------------------------------
    c2_dir = os.path.join(vec_root, "case2")
    generate_case(
        out_dir=c2_dir,
        title="Case 2: Odd Single-Tile 10x14 * 14x12 (m_eff=10, k_eff=14, n_eff=12, scale=3, shift=5)",
        M=10,
        K=14,
        N=12,
        do_requant=True,
        scale=3,
        shift=5,
        transpose_b=False,
        seed=42,
        val_range=(-15, 15),
    )

    # -------------------------------------------------------------------------
    # Case 3: Large Multi-Tile 36x50 * 50x28 (3x2x4 = 24 Tiles + Multi-K ACC SRAM + Edge Remainder)
    # -------------------------------------------------------------------------
    c3_dir = os.path.join(vec_root, "case3")
    generate_case(
        out_dir=c3_dir,
        title="Case 3: Multi-Tile 36x50 * 50x28 (m_tiles=3, k_tiles=4 via ACC SRAM, n_tiles=2, scale=1, shift=6)",
        M=36,
        K=50,
        N=28,
        do_requant=True,
        scale=1,
        shift=6,
        transpose_b=False,
        seed=123,
        val_range=(-20, 20),
    )

    # Also copy Case 1 to root `vectors/` so `vectors/mat_A.hex`, `mat_B.hex`, `mat_C_golden.hex` exist directly
    copy_case_to_root_vectors(c1_dir, vec_root)
    print("-" * 72)
    print("Default root vectors/ populated with Case 1 (mat_A.hex, mat_B.hex, mat_C_golden.hex).")
    print("All 3 test vector sets are ready!")


if __name__ == "__main__":
    main()
