# `gemm_cadence_sim` — Gói Kiểm chứng Độc lập Khối Nhân Ma Trận (GEMM + SRAM) trên Cadence Xcelium & SimVision

Thư mục này là gói kiểm chứng **tự đóng gói hoàn chỉnh (self-contained)** trích xuất từ dự án `tiny-NPU`, **loại bỏ hoàn toàn** các phần liên quan tới LLM Microcode, AXI/DMA và ONNX Graph Mode để tập trung 100% vào việc kiểm chứng thuật toán và phần cứng nhân ma trận trên **Cadence Xcelium (`xrun`) + SimVision**.

---

## 1. Sơ đồ Khối Kiểm chứng (Verification Flow & Block Diagram)

```text
  [1. Python Golden Model]
    python/gen_test_vectors.py
    (gọi python/golden/gemm_ref.py)
               │
               ├──► mat_A.hex         (Ma trận đầu vào A [M x K], INT8 hex)
               ├──► mat_B.hex         (Ma trận trọng số B [K x N], INT8 hex)
               ├──► mat_C_golden.hex  (Đáp án chuẩn C [M x N], INT8 hex)
               └──► config.hex        (Thông số M, N, K, flags, scale, shift)
                         │
                         ▼  ($readmemh trong tb_gemm_sram.sv)
  [2. Cadence Xcelium RTL Simulation]
  ┌──────────────────────────────────────────────────────────────────────┐
  │                         tb_gemm_sram.sv                              │
  │                                                                      │
  │   ┌─────────────────┐         ┌─────────────────┐                    │
  │   │  SRAM0 (64 KB)  │◄───────►│  gemm_ctrl.sv   │ (FSM 10 trạng thái │
  │   │ A@0x0000        │  8-bit  │  Tiling M/N/K   │  + Data Skewing    │
  │   │ B@0x4000        │         │  + Requantize   │  + Multi-K Store)  │
  │   │ C@0x8000        │         └────┬───────▲────┘                    │
  │   └─────────────────┘              │       │                         │
  │                                    │       │                         │
  │                          ┌─────────▼───┐ ┌─┴────────────────────┐    │
  │                          │  ACC SRAM   │ │ systolic_array.sv    │    │
  │                          │ (256x32-bit)│ │ 16x16 = 256 PEs      │    │
  │                          │ Cộng dồn K  │ │ (pe -> mac_int8/fp16)│    │
  │                          └─────────────┘ └──────────────────────┘    │
  └──────────────────────────────────┬───────────────────────────────────┘
                                     │
                                     ▼
  [3. Tự động Đối chiếu & Báo cáo ra CMD + Sóng SimVision (waves.shm)]
    So khớp từng phần tử C_DUT (từ SRAM0) với mat_C_golden.hex -> [PASS] / [FAIL]
```

---

## 2. Cấu trúc Thư mục

```text
gemm_cadence_sim/
├── README.md                                  # Tài liệu hướng dẫn Flow, kiểm soát Test Cases & Ghi chú sửa RTL
├── THUAT_TOAN_NHAN_MA_TRAN_KHOI_16x16.md      # Lý thuyết Đại số Nhân Ma trận Khối 16x16 -> Ánh xạ Phần cứng + Ví dụ 32x64
├── rtl/                                       # Chỉ gồm đúng 9 file RTL cốt lõi cho GEMM + SRAM
│   ├── pkg/
│   │   ├── npu_pkg.sv                         # Tham số hệ thống, hàm saturate_i8() và requantize()
│   │   ├── isa_pkg.sv                         # Cờ điều khiển FLAG_TRANSPOSE_B, FLAG_REQUANT
│   │   └── fp16_utils_pkg.sv                  # Hàm chuyển đổi số học FP16
│   ├── mem/
│   │   └── sram_dp.sv                         # Bộ nhớ SRAM 2 cổng (dùng cho SRAM0 64KB & ACC SRAM 1KB)
│   └── gemm/
│       ├── mac_int8.sv                        # Bộ Nhân-Cộng INT8 -> tích lũy INT32 (pipeline 2 tầng)
│       ├── mac_fp16.sv                        # Bộ Nhân-Cộng FP16 -> tích lũy FP32 (pipeline 2 tầng)
│       ├── pe.sv                              # Ô xử lý cơ bản (dịch A sang phải, B xuống dưới 1 clock)
│       ├── systolic_array.sv                  # Lưới 16x16 = 256 ô PE
│       └── gemm_ctrl.sv                       # Bộ điều khiển chia khối (Tiling), nạp đệm & đẩy sóng lệch pha
├── python/                                    # Golden Reference & Trình sinh Test Vector
│   ├── golden/
│   │   ├── __init__.py
│   │   ├── quant.py                           # Hàm lượng tử hóa chuẩn khớp bit-exact với RTL
│   │   └── gemm_ref.py                        # Hàm gemm_int8() gốc của dự án tiny-NPU
│   ├── gen_test_vectors.py                    # Script gọi gemm_ref.py xuất mat_A.hex, mat_B.hex, mat_C_golden.hex
│   └── explain_block_tiling.py                # Công cụ tự sinh bảng nhân khối 16x16 & lịch trình SRAM cho M,K,N bất kỳ
├── vectors/                        # Dữ liệu Test Vector (.hex cho RTL & .txt hệ thập phân để đọc)
│   ├── case1/                      # Case 1: 4x4 * 4x4 (1 tile nhỏ, nhẩm tay được ngay)
│   ├── case2/                      # Case 2: 10x14 * 14x12 (1 tile kích thước lẻ + requantize)
│   ├── case3/                      # Case 3: 36x50 * 50x28 (đa khối 24 tiles + cộng dồn ACC SRAM)
│   ├── mat_A.hex                   # Bộ vector mặc định ở gốc (dùng cho chế độ +CASE=custom)
│   ├── mat_B.hex
│   ├── mat_C_golden.hex
│   ├── config.hex
│   └── mat_info.txt
└── sim/                            # Môi trường chạy Cadence Xcelium & SimVision
    ├── filelist.f                  # Danh sách biên dịch RTL + Testbench theo đúng thứ tự
    ├── tb_gemm_sram.sv             # Testbench tự kiểm chứng bằng $readmemh, xuất báo cáo ra CMD
    └── run_xcelium.sh              # Script tự động hóa chạy xrun & mở SimVision
```

---

## 3. Quy trình Thực hiện Chuẩn (Workflow Step-by-Step)

### Bước 1: Sinh (hoặc tạo mới) Test Vector bằng Python
Các file `.hex` cho 3 kịch bản mặc định **đã được sinh sẵn** trong `vectors/`. Khi muốn sinh lại hoặc thử ma trận kích thước mới:

```bash
cd gemm_cadence_sim

# Sinh lại cả 3 bộ test mặc định (case1, case2, case3)
python3 python/gen_test_vectors.py

# Hoặc tự sinh 1 ma trận tùy ý (ví dụ A[24x48] * B[48x20], scale=1, shift=5)
python3 python/gen_test_vectors.py --custom -M 24 -K 48 -N 20 --scale 1 --shift 5
```
> **Lưu ý tiện lợi:** Nếu server Cadence có cài `numpy`, script tự động gọi trực tiếp `golden/gemm_ref.py`. Nếu server lab chưa cài `numpy`, script tự động dùng hàm pure-Python tương đương 100% từng bit mà không cần cài thêm thư viện nào.

### Bước 2: Đẩy thư mục lên Server Linux có Cadence
Copy nguyên thư mục `gemm_cadence_sim` lên server (qua MobaXterm, WinSCP, hoặc lệnh `scp`):

```bash
scp -r gemm_cadence_sim <username>@<server_ip>:~/
```

### Bước 3: Chạy Simulation trên Cadence Xcelium & Kiểm tra kết quả trên CMD
Đăng nhập vào server Linux (nhớ `source` môi trường Cadence của phòng lab nếu cần), sau đó chạy:

```bash
cd ~/gemm_cadence_sim/sim
chmod +x run_xcelium.sh

# 1. Chạy kiểm chứng cả 3 trường hợp ma trận (xuất thẳng PASS/FAIL ra CMD + lưu waves.shm)
./run_xcelium.sh

# 2. Chạy riêng từng trường hợp (1, 2, 3, hoặc custom)
./run_xcelium.sh 1
./run_xcelium.sh 2
./run_xcelium.sh 3
./run_xcelium.sh custom

# 3. Mở giao diện đồ họa SimVision (khuyên dùng Case 1 trước để dễ soi từng nhịp clock!)
./run_xcelium.sh gui 1

# 4. Mở lại file sóng đã chạy xong trước đó
./run_xcelium.sh view
```

*(Nếu muốn chạy lệnh `xrun` thủ công trực tiếp không qua script)*:
```bash
cd ~/gemm_cadence_sim/sim
xrun -64bit -sv -clean -access +rwc -define CADENCE -timescale 1ns/1ps \
     -top tb_gemm_sram -f filelist.f +CASE=1 -gui
```

### Bước 4: Các tín hiệu cần kéo vào cửa sổ Waveform trên SimVision
Trong `tb_gemm_sram.sv` đã tạo sẵn các tín hiệu `dbg_*` để bạn kéo nhanh vào SimVision:
1. **`u_gemm_ctrl.state`**: Xem FSM chuyển trạng thái (`ST_IDLE` → `ST_SETUP` → `ST_TILE_SETUP` → `ST_LOAD_A` → `ST_LOAD_B` → `ST_CLEAR` → `ST_STREAM` → `ST_STORE` → `ST_TILE_NEXT` → `ST_DONE`).
2. **`dbg_m_tile`, `dbg_n_tile`, `dbg_k_tile`** & **`dbg_m_eff`, `dbg_n_eff`, `dbg_k_eff`** *(Radix: Unsigned Decimal)*: Quan sát cách chia khối và kích thước hiệu dụng ở các tile lẻ rìa ma trận (rất rõ ở Case 2 và Case 3).
3. **`sa_en`, `dbg_stream_cnt`, `dbg_a_row0`, `dbg_a_row1`, `dbg_b_col0`, `dbg_b_col1`** *(Radix: Signed Decimal)*: Quan sát sóng dữ liệu đẩy lệch pha bậc thang (`dbg_a_row1` trễ hơn `dbg_a_row0` đúng 1 xung clock).
4. **`dbg_pe00_acc`, `dbg_pe01_acc`, `dbg_pe10_acc`, `dbg_pe11_acc`** *(Radix: Signed Decimal)*: Xem thanh ghi tích lũy 32-bit bên trong 4 ô PE góc trái-trên cộng dồn theo từng clock.
5. **`acc_wr_en`, `acc_wr_addr`, `acc_wr_data`** và **`gm_wr_en`, `gm_wr_addr`, `gm_wr_data`**: Ở Case 3 (`k_tiles = 4`), quan sát 3 lượt `k_tile = 0, 1, 2` ghi tổng tạm vào `ACC SRAM`, và chỉ đến `k_tile = 3` (`last_k_tile`) mới lượng tử hóa lại và bật `gm_wr_en` ghi kết quả cuối cùng ra `SRAM0`.

---

## 4. Chi tiết 3 Trường hợp Ma trận Test (Dùng để Kiểm soát Kết quả)

Mọi giá trị thập phân đầy đủ của từng case đều được lưu kèm trong file `vectors/caseX/mat_info.txt`.

| Case | Phép nhân $A \times B \rightarrow C$ | Lưới Tile (`m × n × k`) | Kích thước hiệu dụng mỗi Tile | Hậu xử lý (`requantize`) | Mục đích kiểm chứng |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Case 1** (`vectors/case1`) | $A_{[4\times 4]} \times B_{[4\times 4]} = C_{[4\times 4]}$ | `1 × 1 × 1` (1 tile) | `m_eff=4, k_eff=4, n_eff=4` | Tắt (`do_requant=0`) | Số nhỏ cố định, tự nhẩm tay đối chiếu được ngay toàn bộ 16 số và soi từng xung clock trên SimVision. |
| **Case 2** (`vectors/case2`) | $A_{[10\times 14]} \times B_{[14\times 12]} = C_{[10\times 12]}$ | `1 × 1 × 1` (1 tile) | `m_eff=10, k_eff=14, n_eff=12` | Bật (`scale=3, shift=5`) | Kiểm tra xử lý biên khi cả 3 chiều `< 16` (chèn 0 tự động cho hàng/cột dư) và kiểm tra công thức nhân `scale` + làm tròn + dịch phải `>>> 5`. |
| **Case 3** (`vectors/case3`) | $A_{[36\times 50]} \times B_{[50\times 28]} = C_{[36\times 28]}$ | `3 × 2 × 4` (**24 tiles**) | `m_eff`: `16, 16, 4`<br>`k_eff`: `16, 16, 16, 2`<br>`n_eff`: `16, 12` | Bật (`scale=1, shift=6`) | Kiểm tra toàn diện chia lưới ma trận lớn (Block Tiling), cộng dồn cuốn chiếu 4 mảnh $K$ qua `ACC SRAM`, và ghi kết quả tile rìa lẻ ra đúng địa chỉ `SRAM0` (1008 phần tử). |

### Bảng đối chiếu tay nhanh cho Case 1 ($4 \times 4$):
```text
Ma trận A [4x4]:               Ma trận B [4x4]:               Đáp án chuẩn C_golden [4x4]:
[  1   2  -1   3 ]             [  2  -1   0   3 ]             [  13    5    4    2 ]
[  0  -2   4   1 ]      x      [  1   4  -2   1 ]      =      [ -12    0   11   -3 ]
[  3   1   2  -2 ]             [ -3   2   1   0 ]             [  -3    5   -6   12 ]
[ -1   3   0   2 ]             [  2   0   3  -1 ]             [   5   13    0   -2 ]
```
*(Ví dụ kiểm tra phần tử đầu tiên: $C[0][0] = 1\cdot 2 + 2\cdot 1 + (-1)\cdot(-3) + 3\cdot 2 = 2 + 2 + 3 + 6 = 13$).*

---

## 5. Nhật ký Tối ưu & Chỉnh sửa Nhỏ trên RTL (Modification Notes)

Để đảm bảo gói RTL chạy độc lập, sạch cảnh báo trên Cadence Xcelium / SimVision và không làm thay đổi thuật toán phần cứng gốc, các chỉnh sửa tối thiểu sau đã được thực hiện so với repo `tiny-NPU` gốc:

1. **`rtl/pkg/fp16_utils_pkg.sv`** *(copy từ `tiny-NPU/rtl/graph/fp16_utils.sv`)*:
   - **Thay đổi**: Đổi tên file từ `fp16_utils.sv` thành `fp16_utils_pkg.sv` và đặt chung vào `rtl/pkg/`.
   - **Lý do**: Khớp tên file với tên `package fp16_utils_pkg` (tránh cảnh báo `DECLFILENAME`) và tách hoàn toàn khỏi thư mục `rtl/graph/`. Nội dung bên trong giữ nguyên 100%.

2. **`rtl/mem/sram_dp.sv`**:
   - **Thay đổi**: Thêm vòng lặp `initial` đặt trong khối `` `ifndef SYNTHESIS ... `endif `` để khởi tạo `mem[idx] = '0` khi bắt đầu mô phỏng.
   - **Lý do**: Tránh hiện tượng các ô nhớ chưa ghi mang giá trị `X` (vệt đỏ Unknown) trên cửa sổ SimVision. Không ảnh hưởng tới quá trình Synthesis ASIC 45nm trên Cadence Genus (khi định nghĩa macro `SYNTHESIS`).

3. **`rtl/gemm/gemm_ctrl.sv`** *(3 tối ưu nhỏ)*:
   - **(a) Mở rộng bộ đếm Tile từ 4-bit lên 8-bit**: Đổi `m_tile_r, n_tile_r, k_tile_r` và `m_tiles_r, n_tiles_r, k_tiles_r` từ `logic [3:0]` thành `logic [7:0]`. Bản gốc 4-bit chỉ đếm tối đa 15 tile (chiều tối đa 240) nên sẽ tràn về `0` nếu test ma trận có chiều $\ge 256$; bản 8-bit hỗ trợ tới 255 tile (chiều 4080).
   - **(b) Tách `assign dtype_fp16 = r_dtype;` ra ngoài khối `always_comb` lớn**: Trong bản gốc, `dtype_fp16` nằm chung trong khối `always_comb` có đọc `sa_acc`, trong khi `pe.sv` lại dùng `dtype_fp16` để mux ra `sa_acc`, gây cảnh báo vòng lặp tổ hợp giả (*False Combinational Loop / UNOPTFLAT*) trên trình biên dịch RTL và trình tổng hợp. Tách ra `assign` độc lập giúp sạch 100% cảnh báo.
   - **(c) Đưa khai báo biến tạm `automatic` trong `always_comb` / `always_ff` ra đầu khối / dây `wire`**: Tăng tính tương thích tuyệt đối với mọi phiên bản trình biên dịch SystemVerilog và công cụ tổng hợp ASIC (Cadence Xcelium & Genus) mà giữ nguyên hoàn toàn mạch phần cứng tạo ra.

4. **`python/golden/__init__.py`**:
   - **Thay đổi**: Rút gọn chỉ import `quant` và `gemm_ref` (bỏ các dòng import `softmax_ref`, `layernorm_ref`, `gpt2_block_ref`... không dùng tới trong gói test GEMM này).
