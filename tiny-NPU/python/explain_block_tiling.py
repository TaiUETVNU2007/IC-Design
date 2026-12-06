#!/usr/bin/env python3
"""
Interactive Block Matrix Multiplication (16x16 Tiling) Visualizer & Numerical Checker.

Demonstrates:
  1. Partitioning A[M x K], B[K x N], C[M x N] into 16x16 tiles (algebraic block table).
  2. Step-by-step hardware execution schedule matching `rtl/gemm/gemm_ctrl.sv`
     (tile indices, effective dimensions m_eff/k_eff/n_eff, SRAM0 hex addresses, ACC SRAM action).
  3. Numerical verification proving that Standard MatMul == 16x16 Block Tiled MatMul (0 error).

Usage examples:
    python3 python/explain_block_tiling.py -M 32 -K 64 -N 32
    python3 python/explain_block_tiling.py -M 32 -K 64 -N 120
    python3 python/explain_block_tiling.py -M 36 -K 50 -N 28
"""

import argparse
import random

TILE = 16


def partition_dims(total: int, tile: int = TILE):
    n_tiles = (total + tile - 1) // tile
    effs = [min(tile, total - t * tile) for t in range(n_tiles)]
    return n_tiles, effs


def verify_algebraic_vs_tiled(M: int, K: int, N: int, seed: int = 7) -> bool:
    rng = random.Random(seed)
    A = [[rng.randint(-10, 10) for _ in range(K)] for _ in range(M)]
    B = [[rng.randint(-10, 10) for _ in range(N)] for _ in range(K)]

    # 1. Standard algebraic matrix multiplication
    C_std = [[sum(A[i][k] * B[k][j] for k in range(K)) for j in range(N)] for i in range(M)]

    # 2. 16x16 Block-Tiled matrix multiplication (emulating gemm_ctrl + 16x16 array + ACC SRAM)
    M_T, m_effs = partition_dims(M)
    K_T, k_effs = partition_dims(K)
    N_T, n_effs = partition_dims(N)

    C_tiled = [[0 for _ in range(N)] for _ in range(M)]

    for mt in range(M_T):
        for nt in range(N_T):
            # 16x16 ACC SRAM buffer (int32)
            acc_sram = [[0 for _ in range(TILE)] for _ in range(TILE)]

            for kt in range(K_T):
                m_eff = m_effs[mt]
                k_eff = k_effs[kt]
                n_eff = n_effs[nt]

                # Zero-padded 16x16 internal buffers buf_a and buf_b
                buf_a = [[0 for _ in range(TILE)] for _ in range(TILE)]
                buf_b = [[0 for _ in range(TILE)] for _ in range(TILE)]

                for r in range(m_eff):
                    for c in range(k_eff):
                        buf_a[r][c] = A[mt * TILE + r][kt * TILE + c]

                for r in range(k_eff):
                    for c in range(n_eff):
                        buf_b[r][c] = B[kt * TILE + r][nt * TILE + c]

                # 16x16 Systolic Array compute (Output-Stationary)
                sa_acc = [
                    [sum(buf_a[r][kk] * buf_b[kk][c] for kk in range(TILE)) for c in range(TILE)]
                    for r in range(TILE)
                ]

                # ST_STORE: accumulate across K-tiles via ACC SRAM
                if kt == 0:
                    for r in range(m_eff):
                        for c in range(n_eff):
                            acc_sram[r][c] = sa_acc[r][c]
                else:
                    for r in range(m_eff):
                        for c in range(n_eff):
                            acc_sram[r][c] += sa_acc[r][c]

                # Last K-tile writes valid (m_eff x n_eff) subblock to output C in SRAM0
                if kt == K_T - 1:
                    for r in range(m_eff):
                        for c in range(n_eff):
                            C_tiled[mt * TILE + r][nt * TILE + c] = acc_sram[r][c]

    return C_std == C_tiled


def print_block_breakdown(M: int, K: int, N: int, base_a=0x0000, base_b=0x4000, base_c=0x8000, max_steps=24):
    M_T, m_effs = partition_dims(M)
    K_T, k_effs = partition_dims(K)
    N_T, n_effs = partition_dims(N)
    total_runs = M_T * N_T * K_T

    print("=" * 84)
    print(f"  BLOCK MATRIX MULTIPLICATION BREAKDOWN (Tile Size = 16x16)")
    print(f"  Operation : C[{M}x{N}] = A[{M}x{K}] * B[{K}x{N}]")
    print("=" * 84)
    print(f"  1. Partitioning:")
    print(f"     - M = {M:3d} -> m_tiles = {M_T:2d} | m_eff per tile = {m_effs}")
    print(f"     - K = {K:3d} -> k_tiles = {K_T:2d} | k_eff per tile = {k_effs}")
    print(f"     - N = {N:3d} -> n_tiles = {N_T:2d} | n_eff per tile = {n_effs}")
    print(f"     - Output Grid C has {M_T} x {N_T} = {M_T * N_T} result tiles.")
    print(f"     - Total 16x16 Systolic Array runs = {M_T} * {N_T} * {K_T} = {total_runs} runs.")
    print("")

    print("  2. Algebraic Block Multiplication Table for Output C[mt, nt]:")
    for mt in range(M_T):
        for nt in range(N_T):
            terms = " + ".join(f"A[{mt},{kt}]*B[{kt},{nt}]" for kt in range(K_T))
            shape_str = f"{m_effs[mt]}x{n_effs[nt]}"
            print(f"     C[{mt},{nt}] ({shape_str:>5s}) = {terms}")
    print("")

    print(f"  3. Hardware Execution Schedule in gemm_ctrl.sv (SRAM0: A=0x{base_a:04X}, B=0x{base_b:04X}, C=0x{base_c:04X}):")
    print(f"     {'Step':>4s} | {'(mt,nt,kt)':>10s} | {'eff (m,k,n)':>12s} | {'a_base':>8s} | {'b_base':>8s} | {'ST_STORE Action'}")
    print("     " + "-" * 76)

    step = 0
    for mt in range(M_T):
        for nt in range(N_T):
            for kt in range(K_T):
                step += 1
                if step > max_steps and step < total_runs:
                    if step == max_steps + 1:
                        print(f"     ... ({total_runs - max_steps - 1} intermediate tile steps omitted; use --max-steps 999 to show all) ...")
                    continue

                a_addr = base_a + (mt * TILE) * K + (kt * TILE)
                b_addr = base_b + (kt * TILE) * N + (nt * TILE)
                c_addr = base_c + (mt * TILE) * N + (nt * TILE)
                eff_str = f"({m_effs[mt]:2d},{k_effs[kt]:2d},{n_effs[nt]:2d})"

                if K_T == 1:
                    action = f"Single-K: Requantize -> Write C[{mt},{nt}] to SRAM0 @ 0x{c_addr:04X}"
                elif kt == 0:
                    action = f"first_k_tile : Write partial sum -> ACC SRAM"
                elif kt < K_T - 1:
                    action = f"mid_k_tile   : ACC SRAM <= ACC SRAM + sa_acc"
                else:
                    action = f"last_k_tile  : ACC + sa_acc -> Requant -> Write C[{mt},{nt}] @ 0x{c_addr:04X}"

                print(f"     {step:4d} | ({mt:2d},{nt:2d},{kt:2d}) | {eff_str:>12s} | 0x{a_addr:04X}   | 0x{b_addr:04X}   | {action}")

    ok = verify_algebraic_vs_tiled(M, K, N)
    print("")
    print(f"  4. Equivalence Check (Standard Algebraic MatMul vs 16x16 Block-Tiled Hardware Flow): {'PASS (100% Exact Match)' if ok else 'FAIL'}")
    print("=" * 84)


def main():
    parser = argparse.ArgumentParser(description="Explain 16x16 Block Matrix Multiplication & RTL Mapping")
    parser.add_argument("-M", type=int, default=32, help="Rows of A and C (default: 32)")
    parser.add_argument("-K", type=int, default=64, help="Cols of A / Rows of B (default: 64)")
    parser.add_argument("-N", type=int, default=32, help="Cols of B and C (default: 32)")
    parser.add_argument("--max-steps", type=int, default=24, help="Max hardware schedule rows to print")
    args = parser.parse_args()

    print_block_breakdown(args.M, args.K, args.N, max_steps=args.max_steps)


if __name__ == "__main__":
    main()
