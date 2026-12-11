# `tiny-NPU` — Thực thi Khối GEMM + SRAM Macro trên Công nghệ FreePDK45nm (Cadence Flow)

Tài liệu này tổng hợp cấu trúc mã nguồn **Verilog-2001**, các cập nhật kiến trúc bộ nhớ và **quy trình thực hiện chi tiết từ RTL Simulation -> Ghép/Sinh SRAM Macro -> Logic Synthesis (Cadence Genus) -> Phân tích PPA -> Gate-Level Simulation (Cadence Xcelium)** phục vụ thực hành và viết báo cáo.

> **Ghi chú:** Các mục đánh dấu **`[Cần xác nhận trên server]`** là tên file/thông số cụ thể trong `/home/dkits/FreePDK45` cần kiểm tra và điền số liệu thực tế khi chạy tool.

---

## 1. Tổng quan Dự án & Trạng thái RTL Hiện tại

### 1.1. Mục tiêu công việc
- **Task chính:** Thực thi khối Tiny-NPU trên công nghệ **FreePDK45nm** (mô phỏng, thay thế bộ nhớ lớn bằng khối SRAM Macro của thư viện công nghệ, tổng hợp logic và hướng tới PnR trên bộ công cụ Cadence).
- **Task Logic Synthesis (#149):** Chạy lại RTL & Simulation trên chuẩn Verilog-2001, tích hợp SRAM Macro, viết ràng buộc thời gian (`.sdc`), tổng hợp bằng **Cadence Genus** (`.lib` / `.lef` 45nm), xuất **Gate-Level Netlist (`.v`)**, phân tích báo cáo **PPA (Power - Performance - Area)** và chạy **Gate-Level Simulation**.

### 1.2. Cấu trúc mã nguồn (Thuần Verilog-2001)
Mã nguồn được trích xuất từ `harishsg993010/tiny-NPU` (nhánh tính toán nhân ma trận GEMM) và chuyển sang **thuần IEEE 1364-2001 Verilog (`.v` / `.vh`)** để tương thích trực tiếp với Cadence Xcelium, SimVision Schematic Tracer và Cadence Genus:

```text
tiny-NPU/
├── README.md                                  # Tài liệu tổng hợp kiến trúc, flow SRAM Macro & Logic Synthesis
├── QuyTrinhThucHien.md                        # Tài liệu mô tả gói kiểm chứng GEMM độc lập ban đầu
├── FSM_GEMM_CTRL.md                           # Chi tiết máy trạng thái hữu hạn của gemm_ctrl
├── THUAT_TOAN_NHAN_MA_TRAN_KHOI_16x16.md      # Cơ sở lý thuyết nhân ma trận khối (Tiled GEMM 16x16)
├── python/                                    # Golden model (gemm_ref.py) & script sinh test vectors
├── vectors/                                   # Bộ vector kiểm chứng (case1, case2, case3, custom)
├── rtl/
│   ├── pkg/
│   │   ├── npu_defs.vh                        # Hằng số kích thước mặc định & vị trí cờ điều khiển
│   │   ├── npu_pkg.vh                         # Hàm saturate_i8() và requantize()
│   │   ├── isa_pkg.vh                         # Định nghĩa cờ lệnh GEMM (TRANSPOSE_B, REQUANT, ...)
│   │   └── fp16_utils_pkg.vh                  # Hàm chuyển đổi số học FP16 <-> FP32
│   ├── mem/
│   │   └── sram_dp.v                          # Module SRAM 2 cổng (sẽ bọc SRAM Macro cho ASIC 45nm)
│   └── gemm/
│       ├── mac_int8.v                         # Bộ MAC INT8 tích lũy INT32
│       ├── mac_fp16.v                         # Bộ MAC FP16 tích lũy FP32
│       ├── pe.v                               # Processing Element (hỗ trợ INT8 / FP16)
│       ├── systolic_array.v                   # Mảng tâm thu 16x16 (256 PEs, bus phẳng 1D Verilog-2001)
│       ├── gemm_ctrl.v                        # FSM điều khiển Tiling M/N/K, nạp buffer, đọc/ghi SRAM
│       └── gemm_top.v                         # Top module cho Synthesis (gồm SRAM0 + ACC SRAM + Ctrl + SA)
└── sim/
    ├── filelist.f                             # Danh sách file biên dịch Xcelium
    ├── run_xcelium.sh                         # Script chạy batch / mở GUI SimVision
    └── tb_gemm_sram.v                         # Self-checking Testbench đối chiếu trực tiếp với Golden Hex
```

---

## 2. Quy hoạch Bộ nhớ & Các Cập nhật RTL Đã Thực hiện

### 2.1. Phân loại các mảng nhớ trong thiết kế

| Tên khối / Mảng | Vị trí | Dung lượng cũ | Quy hoạch mới | Phương án ánh xạ phần cứng FreePDK45 |
|---|---|---|---|---|
| **`u_sram0`** (Scratchpad lưu A, B, C) | `gemm_top.v`, `tb_gemm_sram.v` | `65536 x 8-bit` (64 KB) | **`16384 x 8-bit` (16 KB, `ADDR_W = 14`)** | **Sinh SRAM Macro mới bằng OpenRAM** (1 khối `16384x8` hoặc ghép sâu 4 khối `4096x8` / 8 khối `2048x8`) |
| **`u_acc_sram`** (Lưu tổng riêng K-tiling) | `gemm_top.v`, `tb_gemm_sram.v` | `256 x 32-bit` (1 KB) | **Giữ nguyên `256 x 32-bit` (`ADDR_W = 8`)** | **Dùng SRAM Macro có sẵn**: ghép song song theo chiều rộng **4 khối `dpram_1rw_1r_256x8`** |
| `buf_a`, `buf_b` (`256 x 8b`) & `buf_a_fp16`, `buf_b_fp16` (`256 x 16b`) | `gemm_ctrl.v` | Đệm tile nội bộ | Giữ nguyên | Để Genus tổng hợp tự động thành **thanh ghi (Flip-Flops)** để cấp dữ liệu song song mỗi nhịp cho Systolic Array |

> **Lý do phải thay `sram_dp` hành vi bằng SRAM Macro:** Mô tả `reg [WIDTH-1:0] mem [0:DEPTH-1]` chỉ suy ra được BRAM trên FPGA. Trên ASIC, nếu không có SRAM Macro, Genus sẽ tổng hợp toàn bộ thành Flip-Flop rời kèm cây Mux giải mã khổng lồ (riêng 16 KB tương đương `131.072` DFF, tốn diện tích/công suất bất hợp lý và làm nghẽn PnR).

### 2.2. Đặc điểm giao tiếp cổng & tính tương thích với Macro `dpram_1rw_1r`
1. **Thực tế sử dụng là `1R1W` (2 cổng độc lập: 1 Đọc + 1 Ghi):**
   - Trong `gemm_top.v` và `tb_gemm_sram.v`, cả `u_sram0` lẫn `u_acc_sram` đều khóa cứng **`we_a = 1'b0`** (Port A chỉ đọc, Port B chỉ ghi).
   - Khớp hoàn toàn với họ macro **`dpram_1rw_1r`** có sẵn trên server: dùng **Port 0 (`rw`) làm cổng Ghi (nối Port B)** và **Port 1 (`r`) làm cổng Đọc (nối Port A)**.
2. **Không xung đột Đọc/Ghi cùng chu kỳ trên `u_acc_sram`:**
   - Ở trạng thái `ST_STORE` trong `gemm_ctrl.v`, quá trình cộng dồn đa K-tile (`read-modify-write`) được tách làm 2 pha bằng cờ `store_phase`:
     - `store_phase == 0`: bật `acc_rd_en = 1` để đọc tổng cũ.
     - `store_phase == 1`: ngắt `acc_rd_en = 0`, lấy `acc_rd_data + cur_sa_acc` và bật `acc_wr_en = 1` để ghi đè hoặc xuất ra `SRAM0`.
   - Đọc và ghi không bao giờ xảy ra trong cùng 1 chu kỳ clock. *(Lưu ý: cần xác nhận trong `.v` của macro rằng ngõ ra `dout1` giữ nguyên dữ liệu vừa đọc ở chu kỳ kế tiếp khi `csb1 = 1`; nếu không, thêm thanh ghi chốt giữ trong wrapper).*

### 2.3. Các chỉnh sửa RTL đã áp dụng sẵn trong mã nguồn
- **`rtl/gemm/gemm_top.v`:**
  - Giảm `SRAM0_DEPTH = 16384`, `SRAM0_AW = 14` (16 KB).
  - Đồng bộ lại tên cổng kết nối `u_gemm_ctrl` (`sa_a_col`, `sa_b_row`, `sa_a_col_fp16`, `sa_b_row_fp16`, `sa_acc`) và `u_systolic` (`a_col`, `b_row`, `a_col_fp16`, `b_row_fp16`, `acc_out`) — bỏ hậu tố `_flat` cũ để không bị lỗi *Unresolved Port* khi `elaborate` trên Genus.
- **`sim/tb_gemm_sram.v`:**
  - Cập nhật `SRAM0_DEPTH = 16384`, `SRAM0_AW = 14` và độ rộng dây địa chỉ `gm_rd_addr`, `gm_wr_addr`.
  - Quy hoạch lại bản đồ bộ nhớ 16 KB (đủ chứa toàn bộ Case 1, Case 2 và Case 3 `36x50 * 50x28`):
    - `BASE_A = 16'h0000` (4 KB: `0x0000 .. 0x0FFF`)
    - `BASE_B = 16'h1000` (4 KB: `0x1000 .. 0x1FFF`)
    - `BASE_C = 16'h2000` (8 KB: `0x2000 .. 0x3FFF`)

---

## 3. Hệ sinh thái Thư viện `/home/dkits/FreePDK45` trên Server

| Thư mục / Thành phần | Bản chất & Vai trò | Công đoạn sử dụng |
|---|---|---|
| `FreePDK45/` | **PDK nền tảng 45nm**: luật thiết kế vật lý (DRC/LVS), thông số lớp kim loại, mô hình transistor SPICE | OpenRAM sinh layout, PnR (Innovus), kiểm tra vật lý |
| `NangateOpenCellLibrary_PDKv1_3_v2010_12/` | **Thư viện Standard Cell** (NAND, NOR, MUX, DFF, BUF...): chứa `.lib`, `.lef`, `.v`, `.gds` | **Genus** (`.lib`, `.lef`), **Gate-Level Sim** (`.v`), **PnR** |
| `OpenRAM/` | **Trình biên dịch bộ nhớ (SRAM Compiler)** mã nguồn mở hỗ trợ công nghệ `freepdk45` | Sinh bộ hồ sơ macro mới cho `SRAM0` (16 KB) |
| `sram/` | Các khối SRAM Macro đã sinh sẵn (`dpram_1rw_1r_128x8`, `dpram_1rw_1r_256x8`, ...) kèm file cấu hình `.py` và `gen_ram.sh` | Lấy `dpram_1rw_1r_256x8` ghép cho `ACC SRAM`; làm mẫu `.py` sinh `SRAM0` |
| `pdk_setup.sh` | Script thiết lập biến môi trường cho PDK và công cụ | Nạp trước khi chạy OpenRAM / Cadence tools |

### Vai trò của từng loại file trong một khối Macro / Thư viện Cell
- **`.v` (Verilog Behavioral/Structural Model):** Chỉ dùng cho **Xcelium Simulation** (cả RTL sim có macro và Gate-Level sim) để trình mô phỏng hiểu hành vi đọc/ghi của cell và macro. **Không đưa vào Genus.**
- **`.lib` (Liberty Timing/Power Library):** Dùng cho **Genus Synthesis** và phân tích STA. Chứa độ trễ (`clk -> Q`, `setup/hold`), diện tích (`area`), công suất rò & chuyển mạch, đơn vị thời gian/điện dung.
- **`.lef` (Library Exchange Format):** Chứa kích thước khung vật lý, vị trí chân pin và lớp kim loại cản (obstruction) — dùng cho synthesis có nhận biết vật lý (physical-aware) và **Innovus PnR**.
- **`.gds` / `.sp`:** Layout chi tiết và SPICE netlist dùng cho bước ghép GDS và kiểm tra DRC/LVS cuối cùng.
- **`.py` (OpenRAM Config):** File cấu hình tham số đầu vào (`word_size`, `num_words`, số cổng, corner `TT`, `1.0V`, `25C`) để OpenRAM tự động sinh toàn bộ các file trên.

---

## 4. Quy trình Thực hiện Chi tiết (8 Bước cho Thực hành & Báo cáo)

```mermaid
flowchart TD
    S1["Bước 1: RTL Sim đối chiếu (Behavioral 16KB)"] --> S2["Bước 2: Chuẩn bị Macro (Sinh SRAM0 16KB + Kiểm tra ACC 256x8)"]
    S2 --> S3["Bước 3: Viết SRAM Wrapper (sram_dp.v / gemm_top.v)"]
    S3 --> S4["Bước 4: RTL Sim lần 2 với Model .v của SRAM Macro"]
    S4 --> S5["Bước 5: Viết ràng buộc thời gian (.sdc)"]
    S5 --> S6["Bước 6: Logic Synthesis trên Cadence Genus"]
    S6 --> S7["Bước 7: Thu thập & Phân tích Báo cáo PPA"]
    S6 --> S8["Bước 8: Gate-Level Simulation với Netlist + Cell/Macro .v"]
```

---

### Bước 1: Chạy lại RTL Simulation bản Behavioral 16 KB (Baseline)
Trước khi gắn SRAM Macro, cần chạy lại testbench với bản đồ bộ nhớ 16 KB mới để khẳng định việc giảm dung lượng từ 64 KB xuống 16 KB và sửa tên cổng hoạt động hoàn toàn chính xác.

```bash
cd ~/tiny-NPU/sim
chmod +x run_xcelium.sh

# Chạy tự động cả 3 kịch bản kiểm chứng (4x4, 10x14x12 requant, 36x50x28 multi-tile + ACC SRAM)
./run_xcelium.sh

# (Tùy chọn) Mở giao diện sóng SimVision cho Case 1
./run_xcelium.sh gui 1
```
- **Yêu cầu đạt:** `Passed: 3, Failed: 0` (`ALL GEMM MATRIX TESTS PASSED!`). Lưu lại `sim/xrun.log` và số chu kỳ (latency) của từng case làm mốc đối chiếu.

---

### Bước 2: Chuẩn bị & Sinh SRAM Macro trên Server

1. **Khảo sát tên chân và timing từ macro mẫu có sẵn:**
   - Mở `/home/dkits/FreePDK45/sram/dpram_1rw_1r_128x8/dpram_1rw_1r_128x8.v` (hoặc `.html`) để ghi lại chính xác:
     - Tên cổng xung nhịp, địa chỉ, dữ liệu và điều khiển của Port 0 (`rw`) và Port 1 (`r`) — thường theo quy ước OpenRAM: `clk0, csb0, web0, addr0, din0, dout0` và `clk1, csb1, addr1, dout1` **`[Cần xác nhận trên server]`**.
     - Cực tính tín hiệu điều khiển (`csb`, `web` thường tích cực mức thấp `0`).
     - Độ trễ đọc (thường 1 chu kỳ clock) và hành vi giữ dữ liệu trên `dout1` khi `csb1 = 1`.
2. **Kiểm tra khối `dpram_1rw_1r_256x8` (dùng cho `ACC SRAM`):**
   - Đã có sẵn `.lib`, `.lef`, `.gds`, `.sp` tại `/home/dkits/FreePDK45/sram/dpram_1rw_1r_256x8/`.
   - **Lưu ý thiếu file `.v`:** Thư mục `256x8` hiện chưa có `dpram_1rw_1r_256x8.v`. Có thể chạy lại OpenRAM cho `256x8` để xuất `.v`, hoặc sao chép nguyên mẫu `dpram_1rw_1r_128x8.v` rồi đổi tên module, tăng `ADDR_WIDTH` từ 7 lên 8 (`DEPTH` từ 128 lên 256).
3. **Sinh khối SRAM Macro cho `SRAM0` (16 KB = `16384 x 8-bit`) bằng OpenRAM:**
   - Sao chép file cấu hình `dpram_1rw_1r_256x8.py` sang thư mục làm việc cá nhân (tránh ghi đè thư mục dùng chung `/home/dkits`), đổi thông số:
     - **Phương án A (1 khối duy nhất):** `word_size = 8`, `num_words = 16384`.
     - **Phương án B (Khuyên dùng nếu OpenRAM giới hạn kích thước mảng hoặc chạy quá lâu):** Sinh khối nhỏ hơn, ví dụ **`4096 x 8`** (`num_words = 4096`, ghép sâu 4 khối) hoặc **`2048 x 8`** (`num_words = 2048`, ghép sâu 8 khối) **`[Cần xác nhận giới hạn OpenRAM trên server]`**.
   - Nếu server thiếu tool DRC/LVS hoặc chạy quá chậm, có thể đặt `check_lvsdrc = False` trong file `.py` để sinh nhanh `.lib`, `.lef`, `.v` cho bước Synthesis (ghi rõ giả định này vào báo cáo).
   - Kiểm tra đầu ra sinh đủ ít nhất 3 file: **`.lib`**, **`.lef`**, **`.v`**.

---

### Bước 3: Viết SRAM Wrapper tích hợp vào RTL

Wrapper giữ nguyên giao diện module `sram_dp` (cùng tham số `DEPTH`, `WIDTH`, `ADDR_W` và cùng tên cổng `clk, en_a, we_a, addr_a, din_a, dout_a, en_b, we_b, addr_b, din_b, dout_b`) để **`gemm_top.v`, `gemm_ctrl.v` và `tb_gemm_sram.v` không phải sửa logic điều khiển**.

#### 3.1. Sơ đồ ghép cho `u_acc_sram` (`256 x 32-bit`) từ 4 khối `dpram_1rw_1r_256x8`
Ghép **song song theo chiều rộng (Width Expansion)**:
- Cả 4 macro nhận chung:
  - Port 0 (Ghi - nối từ Port B): `clk0 = clk`, `csb0 = ~en_b`, `web0 = ~we_b`, `addr0 = addr_b[7:0]`, `dout0` bỏ trống.
  - Port 1 (Đọc - nối từ Port A): `clk1 = clk`, `csb1 = ~en_a`, `addr1 = addr_a[7:0]`.
- Dữ liệu chia làm 4 lát 8-bit:
  - Macro 0: `din0 = din_b[7:0]`, `dout1 -> dout_a[7:0]`
  - Macro 1: `din0 = din_b[15:8]`, `dout1 -> dout_a[15:8]`
  - Macro 2: `din0 = din_b[23:16]`, `dout1 -> dout_a[23:16]`
  - Macro 3: `din0 = din_b[31:24]`, `dout1 -> dout_a[31:24]`

#### 3.2. Sơ đồ ghép cho `u_sram0` (`16384 x 8-bit`)
- **Nếu sinh được 1 macro `16384x8`:** Nối trực tiếp 1-1 tương tự trên (không cần giải mã bank).
- **Nếu ghép chiều sâu (Depth Expansion), ví dụ 4 bank `4096x8` (`ADDR_W = 14`, mỗi bank 12-bit địa chỉ):**
  - 2 bit cao `bank_wr = addr_b[13:12]` chọn bank ghi: bank thứ `i` chỉ bật `csb0_i = ~(en_b & (bank_wr == i))`, `web0_i = ~we_b`.
  - 2 bit cao `bank_rd = addr_a[13:12]` chọn bank đọc: bank thứ `i` chỉ bật `csb1_i = ~(en_a & (bank_rd == i))`.
  - **Quan trọng (trễ 1 chu kỳ):** Dữ liệu đọc `dout1_i` ra ở cạnh lên clock kế tiếp, nên tín hiệu chọn Mux đầu ra phải dùng thanh ghi trễ 1 nhịp `bank_rd_q <= bank_rd` (cập nhật khi `en_a == 1`) để chọn đúng `dout_a = dout1[bank_rd_q]`.

#### 3.3. Tổ chức mã nguồn với `` `ifdef USE_SRAM_MACRO ``
Bọc trong `rtl/mem/sram_dp.v` (hoặc tách thành 2 module wrapper chuyên biệt `sram0_16k_wrap` / `acc_sram_256x32_wrap` được gọi bên trong `sram_dp.v` theo `generate if (DEPTH == 16384 && WIDTH == 8)` và `else if (DEPTH == 256 && WIDTH == 32)`):
- Khi **không** định nghĩa `USE_SRAM_MACRO`: chạy mô hình mảng `reg` cũ (dùng debug nhanh).
- Khi **có** `+define+USE_SRAM_MACRO` (hoặc khi đưa vào Genus): khởi tạo trực tiếp các cell SRAM Macro.

> **Lưu ý về Top Module trong Testbench:** Hiện tại `tb_gemm_sram.v` đang gọi rời 4 khối `u_sram0`, `u_acc_sram`, `u_gemm_ctrl`, `u_systolic`. Để dùng chung chính xác cùng 1 testbench cho cả **RTL Sim** lẫn **Gate-Level Sim** sau khi tổng hợp `gemm_top`, nên cập nhật `tb_gemm_sram.v` khởi tạo trực tiếp `gemm_top u_dut (...)` (vì `gemm_top` đã tích hợp sẵn cả 4 khối và cổng `host_rd_*` / `host_wr_*`).

---

### Bước 4: RTL Simulation Lần 2 (Kiểm chứng Mapping với Model `.v` của SRAM Macro)

Thêm đường dẫn file model `.v` của các khối SRAM Macro và cờ `+define+USE_SRAM_MACRO` vào `sim/filelist.f` (hoặc dòng lệnh `xrun`):

```bash
xrun -64bit -clean -access +rwc \
     -define CADENCE -define USE_SRAM_MACRO \
     -timescale 1ns/1ps \
     -top tb_gemm_sram \
     -f filelist.f \
     /duong_dan_macro/dpram_1rw_1r_256x8.v \
     /duong_dan_macro/dpram_1rw_1r_sram0.v \
     -l xrun_sram_macro.log
```
- **Tiêu chí nghiệm thu:**
  1. Cả 3 test case (`Case 1`, `Case 2`, `Case 3`) đều báo **`[PASS]`** với `max_err = 0`.
  2. Số chu kỳ thực thi (`Latency`) khớp với bản Baseline ở Bước 1.
  3. Không xuất hiện giá trị `X` / `Z` bất thường trên bus `gm_rd_data` và `acc_rd_data` trong SimVision.

---

### Bước 5: Viết File Ràng buộc Thời gian (`.sdc` — Synopsys Design Constraints)

#### 5.1. Bản chất của file `.sdc`
- Thiết kế tham khảo Tiny-NPU không đi kèm đặc tả tần số cứng, nên người thiết kế chủ động đặt **mục tiêu tần số (Target Clock)** và **điều kiện biên I/O giả định** hợp lý cho công nghệ 45nm, sau đó ghi rõ các giả định này vào báo cáo.
- `.sdc` là "đề bài" giao cho Genus tối ưu mạch; còn báo cáo Timing/PPA là "kết quả bài làm" cho biết mạch thực tế có đạt mục tiêu đó hay không (`WNS >= 0` là đạt, `WNS < 0` là vi phạm).

#### 5.2. Thông số cần tra trong `.lib` trước khi chốt `.sdc`
Mở `NangateOpenCellLibrary_typical.lib` **`[Cần xác nhận tên file trên server]`** kiểm tra 3 dòng đầu file:
- `time_unit` (thường là `"1ns"` — nếu là `"1ps"` phải nhân `1000` các con số thời gian).
- `capacitive_load_unit` (thường là `(1,ff)` hoặc `(1,pf)` — điều chỉnh giá trị `set_load` tương ứng).
- Tên cell đệm chuẩn dùng làm driver đầu vào (ví dụ `BUF_X2`).

#### 5.3. Mẫu file `constraints/gemm_top.sdc` (Giả định đơn vị `ns` và `pF`, mục tiêu 200 MHz -> `T = 5.0 ns`)

```tcl
# =============================================================================
# Ràng buộc thời gian (SDC) cho khối gemm_top trên FreePDK45nm
# =============================================================================
set CLK_PERIOD 5.0

# 1. Khai báo xung nhịp chính (200 MHz)
create_clock -name clk -period $CLK_PERIOD [get_ports clk]
set_clock_uncertainty 0.20 [get_clocks clk]
set_clock_transition  0.10 [get_clocks clk]

# 2. Đường Reset bất đồng bộ không kiểm tra setup/hold đồng bộ thông thường
set_false_path -from [get_ports rst_n]

# 3. Ràng buộc trễ giao tiếp vào / ra (giả định ngân sách 30% chu kỳ cho mạch ngoại vi)
set IN_PORTS [remove_from_collection [all_inputs] [get_ports {clk rst_n}]]
set_input_delay  -clock clk [expr $CLK_PERIOD * 0.30] $IN_PORTS
set_output_delay -clock clk [expr $CLK_PERIOD * 0.30] [all_outputs]

# 4. Điều kiện lái đầu vào & tải điện dung đầu ra (kiểm tra lại tên BUF_X2 và đơn vị tải trong .lib!)
set_driving_cell -lib_cell BUF_X2 $IN_PORTS
set_load 0.05 [all_outputs]

# 5. Giới hạn Design Rule
set_max_transition 0.50 [current_design]
```

---

### Bước 6: Chạy Logic Synthesis trên Cadence Genus

#### 6.1. Tổng hợp danh mục đầu vào cho Genus
1. **RTL Verilog (`.v` / `.vh`):** `mac_int8.v`, `mac_fp16.v`, `pe.v`, `systolic_array.v`, `gemm_ctrl.v`, `sram_dp.v` (bản bật SRAM Macro), `gemm_top.v` và thư mục `rtl/pkg`. *(Tuyệt đối **không** đọc file model `.v` của SRAM Macro vào Genus để tránh Genus tổng hợp nhầm mô hình hành vi của macro thành Flip-Flop!)*
2. **Thư viện `.lib`:** File `.lib` của Nangate 45nm + file `.lib` của `dpram_1rw_1r_256x8` + file `.lib` của macro `SRAM0`.
3. **Thư viện vật lý `.lef`:** Tech/Cell `.lef` của Nangate + `.lef` của 2 họ SRAM Macro.
4. **File ràng buộc:** `constraints/gemm_top.sdc`.

#### 6.2. Mẫu script `syn/run_genus.tcl`

```tcl
# =============================================================================
# Script chạy Logic Synthesis cho gemm_top trên Cadence Genus (FreePDK45nm)
# Chạy bằng lệnh:  genus -f run_genus.tcl -log genus.log
# =============================================================================
set DESIGN gemm_top

# 1. Đường dẫn tìm kiếm thư viện & RTL [Cần điền đúng đường dẫn thực tế trên server]
set STD_LIB_DIR  "/home/dkits/FreePDK45/NangateOpenCellLibrary_PDKv1_3_v2010_12/Front_End/Liberty/NLDM"
set STD_LEF_DIR  "/home/dkits/FreePDK45/NangateOpenCellLibrary_PDKv1_3_v2010_12/Back_End/lef"
set SRAM_ACC_DIR "/home/dkits/FreePDK45/sram/dpram_1rw_1r_256x8"
set SRAM_0_DIR   "/duong_dan_macro_sram0_moi_sinh"

set_db init_lib_search_path [list $STD_LIB_DIR $STD_LEF_DIR $SRAM_ACC_DIR $SRAM_0_DIR]
set_db init_hdl_search_path [list ../rtl/pkg ../rtl/mem ../rtl/gemm]

# 2. Nạp thư viện Timing (.lib) và Vật lý (.lef)
set_db library [list \
    NangateOpenCellLibrary_typical.lib \
    dpram_1rw_1r_256x8_TT_1p0V_25C.lib \
    dpram_1rw_1r_sram0_TT_1p0V_25C.lib \
]

set_db lef_library [list \
    NangateOpenCellLibrary.tech.lef \
    NangateOpenCellLibrary.macro.lef \
    dpram_1rw_1r_256x8.lef \
    dpram_1rw_1r_sram0.lef \
]

# 3. Đọc RTL Verilog-2001 (bật cờ USE_SRAM_MACRO) & Elaborate
read_hdl -v2001 -define USE_SRAM_MACRO [list \
    sram_dp.v \
    mac_int8.v \
    mac_fp16.v \
    pe.v \
    systolic_array.v \
    gemm_ctrl.v \
    gemm_top.v \
]

elaborate $DESIGN

# Kiểm tra bắt buộc: không được còn module/macro nào bị "unresolved"!
check_design -unresolved > reports_pre_check.rpt

# 4. Đọc ràng buộc thời gian SDC
read_sdc ../constraints/gemm_top.sdc
check_timing_intent > reports_timing_intent.rpt

# 5. Thực hiện 3 bước tổng hợp & tối ưu
set_db syn_generic_effort medium
set_db syn_map_effort     medium
set_db syn_opt_effort     medium

syn_generic
syn_map
syn_opt

# 6. Xuất báo cáo PPA & sản phẩm đầu ra
file mkdir reports outputs
report_timing -max_paths 10 > reports/timing.rpt
report_area                 > reports/area.rpt
report_gates                > reports/gates.rpt
report_power                > reports/power.rpt
report_qor                  > reports/qor.rpt

write_hdl              > outputs/${DESIGN}_netlist.v
write_sdc              > outputs/${DESIGN}_syn.sdc
write_sdf -timescale ns > outputs/${DESIGN}.sdf

puts "=== LOGIC SYNTHESIS COMPLETED ==="
exit
```

---

### Bước 7: Đọc & Phân tích Báo cáo PPA (Power, Performance, Area)

1. **Performance (`reports/timing.rpt`, `reports/qor.rpt`):**
   - Kiểm tra **WNS (Worst Negative Slack)** và **TNS (Total Negative Slack)**.
   - Nếu `WNS >= 0`: mạch đạt tần số mục tiêu. Nếu `WNS < 0`: mạch vi phạm timing (cần xác định đường Critical Path nằm ở bộ nhân-cộng `mac_fp16` / `mac_int8`, bộ `requantize`, hay đường `clk -> Q` từ SRAM Macro).
   - Ước tính tần số hoạt động tối đa: `Fmax = 1 / (T_clock - WNS)`.
2. **Area (`reports/area.rpt`, `reports/gates.rpt`):**
   - Ghi tách biệt: **Standard Cell Area** (Combinational + Sequential Flip-Flops), **Macro/Blackbox Area** (`u_sram0` + 4 khối `u_acc_sram`) và **Total Area ($\mu\text{m}^2$)**.
   - Thống kê tổng số lượng cổng logic (Instances) và số lượng thanh ghi (Sequential cells).
3. **Power (`reports/power.rpt`):**
   - Ghi nhận **Leakage Power** (công suất tĩnh), **Internal Power**, **Switching Power** và **Total Power ($\text{mW}$)**.
   - *(Nâng cao)* Có thể xuất file hoạt động chuyển mạch `.vcd` / `.saif` từ Xcelium nạp ngược vào Genus (`read_vcd` / `read_saif`) để báo cáo công suất sát với bài toán nhân ma trận thực tế thay vì xác suất chuyển mạch mặc định.
4. **Bảng khảo sát đánh đổi PPA đề xuất đưa vào báo cáo:**
   Chạy lại Genus với 3–4 mốc chu kỳ clock trong `.sdc` để vẽ bảng đặc tuyến thiết kế:

   | Chu kỳ Clock $T$ (ns) | Tần số đặt (MHz) | WNS (ns) | $F_{\max}$ thực tế (MHz) | Cell Area ($\mu\text{m}^2$) | Macro Area ($\mu\text{m}^2$) | Total Area ($\mu\text{m}^2$) | Total Power (mW) | Kết luận |
   |---|---|---|---|---|---|---|---|---|
   | `10.0` | 100 | ... | ... | ... | ... | ... | ... | Đạt / Không đạt |
   | `7.0` | 142.8 | ... | ... | ... | ... | ... | ... | Đạt / Không đạt |
   | `5.0` | 200 | ... | ... | ... | ... | ... | ... | Đạt / Không đạt |
   | `4.0` | 250 | ... | ... | ... | ... | ... | ... | Đạt / Không đạt |

> **Lưu ý phân biệt PPA sau Synthesis và sau PnR:** Số liệu PPA của Genus là **ước lượng trước bố trí vật lý (pre-layout)**, chưa có chiều dài dây nối và điện dung/điện trở ký sinh thật cũng như chưa chèn cây xung nhịp (CTS). Do đó cần giữ một khoảng dư `WNS >= 0` hợp lý trước khi chuyển sang Cadence Innovus (PnR).

---

### Bước 8: Gate-Level Simulation (Kiểm chứng Netlist sau Synthesis)

Sau khi có `outputs/gemm_top_netlist.v`, chạy lại testbench trên Cadence Xcelium để chứng minh quá trình tổng hợp không làm sai lệch chức năng:

- **Đầu vào cho Xcelium ở mức Gate-Level:**
  1. `outputs/gemm_top_netlist.v` *(thay cho toàn bộ các file RTL cũ)*
  2. File model Verilog của thư viện Standard Cell Nangate: `NangateOpenCellLibrary.v` **`[Cần xác nhận đường dẫn trong Front_End/Verilog]`**
  3. File model Verilog `.v` của các khối SRAM Macro (`dpram_1rw_1r_256x8.v` và macro `SRAM0`)
  4. Testbench `tb_gemm_sram.v` (kết nối vào `gemm_top`) + bộ `vectors/`
- **Trình tự kiểm tra:**
  1. **Zero-delay / Unit-delay Functional GLS** (`+nospecify +notimingchecks`): Kiểm tra thuần logic mạng cổng và kết nối chân SRAM Macro, bắt lỗi tín hiệu chưa khởi tạo gây lan truyền `X` (`X-propagation`).
  2. **Timing-annotated GLS** (nạp kèm file `outputs/gemm_top.sdf` thông qua `$sdf_annotate` hoặc cờ `-sdf_cmd_file` của `xrun` tại đúng chu kỳ clock đã chốt): Kiểm tra mạch chạy đúng với độ trễ cổng thực tế.
  3. *(Tùy chọn)* Chạy **Cadence Conformal LEC** so sánh tương đương hình thức giữa RTL gốc và `gemm_top_netlist.v`.

---

## 5. Checklist Sản phẩm Bàn giao & Minh chứng (Deliverables / Evidence)

- [ ] **RTL & Baseline Sim:** Mã nguồn Verilog-2001 đã đồng bộ cổng, quy hoạch SRAM0 16 KB + log `xrun.log` PASS 3 test case ở chế độ Behavioral.
- [ ] **Hồ sơ SRAM Macro:** File cấu hình `.py`, log chạy OpenRAM và bộ file `.lib`, `.lef`, `.v` của khối `SRAM0` (16 KB) cùng khối `dpram_1rw_1r_256x8` (cho `ACC SRAM`).
- [ ] **SRAM Wrapper & Macro RTL Sim:** Module wrapper nối các khối SRAM Macro + log `xrun_sram_macro.log` và ảnh chụp dạng sóng SimVision PASS cả 3 test case.
- [ ] **Ràng buộc Thời gian (`.sdc`):** File `gemm_top.sdc` kèm giải trình các giả định tần số, I/O delay, driving cell và đơn vị thư viện.
- [ ] **Script & Log Synthesis:** File `run_genus.tcl`, `genus.log`, báo cáo `check_design` sạch lỗi *unresolved*.
- [ ] **Sản phẩm sau Synthesis:** Gate-Level Netlist (`gemm_top_netlist.v`), file `gemm_top_syn.sdc` và `gemm_top.sdf`.
- [ ] **Báo cáo PPA:** Các file gốc `timing.rpt`, `area.rpt`, `gates.rpt`, `power.rpt`, `qor.rpt` kèm bảng phân tích đánh đổi ở nhiều mức xung nhịp.
- [ ] **Gate-Level Verification:** Log chạy Xcelium Gate-Level Simulation PASS đủ 3 test case trên `gemm_top_netlist.v`.

---

## 6. Các Thông tin Cần Lấy Tiếp từ Server để Viết Code Wrapper & Script Chạy Ngay

Khi lên server `/home/dkits/FreePDK45`, chỉ cần lấy 3 thông tin sau để hoàn thiện code chạy thực tế:
1. Nội dung file `/home/dkits/FreePDK45/sram/dpram_1rw_1r_128x8/dpram_1rw_1r_128x8.v` (để chốt chính xác tên chân macro).
2. Nội dung `gen_ram.sh` và kiểm tra xem OpenRAM sinh trực tiếp được `16384x8` hay chia thành 4 khối `4096x8` / 8 khối `2048x8`.
3. Danh sách tên file chính xác trong `/home/dkits/FreePDK45/NangateOpenCellLibrary_PDKv1_3_v2010_12/` (`.lib`, `.lef`, `.v`).
