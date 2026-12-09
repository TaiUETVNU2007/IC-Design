# tiny-NPU — Pure Verilog-2001 Standalone GEMM + SRAM (Cadence Xcelium / SimVision / Genus)

Thư mục này đã được chuyển đổi từ SystemVerilog (`.sv`) sang **thuần IEEE 1364-2001 Verilog (`.v` / `.vh`)** cho toàn bộ khối nhân ma trận **GEMM + SRAM**, sẵn sàng để mô phỏng trên Cadence Xcelium (không cần `-sv`), xem sơ đồ khối nối dây trực tiếp trên SimVision Schematic Tracer, và tổng hợp ASIC trên Cadence Genus.

---

## 1. Cấu trúc File Verilog-2001 (`.v`)

| Thành phần | File mới (Verilog-2001) | Mô tả & Thay đổi so với bản `.sv` |
| :--- | :--- | :--- |
| **Hằng số & Cờ** | `rtl/pkg/npu_defs.vh` | Thay `npu_pkg.sv` / `isa_pkg.sv` bằng macro `` `define `` chuẩn Verilog-2001 (`FLAG_TRANSPOSE_B`, `FLAG_REQUANT`...). |
| **Bộ nhớ SRAM** | `rtl/mem/sram_dp.v` | Dual-port SRAM thuần Verilog (`reg`, `always @(posedge clk)`), thêm khởi tạo `0` trong `` `ifndef SYNTHESIS ``. |
| **MAC INT8 / FP16** | `rtl/gemm/mac_int8.v`, `rtl/gemm/mac_fp16.v` | Chuyển `always_ff` → `always @(posedge clk or negedge rst_n)`, bỏ `return` trong hàm `fp16_mul`/`fp32_add`. |
| **Ô xử lý PE** | `rtl/gemm/pe.v` | Đóng gói lại chuẩn Verilog-2001, giữ nguyên pipeline 2 tầng INT8 + FP16. |
| **Mảng 16×16** | `rtl/gemm/systolic_array.v` | **Làm phẳng bus cổng vào/ra** (`a_col_flat`, `b_row_flat`, `acc_out_flat`) thay mảng 2D unpacked để SimVision vẽ dây bus liền mạch và tổng hợp được trên Genus. |
| **Bộ điều khiển** | `rtl/gemm/gemm_ctrl.v` | Tích hợp sẵn hàm `saturate_i8`, `requantize`, `fp32_to_fp16`; làm phẳng `buf_a`/`buf_b` thành mảng 1D; thêm `state_ascii` để xem tên trạng thái trên SimVision. |
| **Top Phần cứng** | `rtl/gemm/gemm_top.v` | **Module Top tổng hợp được**: nối hoàn chỉnh `u_sram0` + `u_acc_sram` + `u_gemm_ctrl` + `u_systolic` (tách riêng khỏi Testbench). |
| **Testbench & Script** | `sim/tb_gemm_sram.v`, `sim/filelist.f`, `sim/run_xcelium.sh` | Testbench thuần Verilog-2001 gọi `gemm_top u_dut`, đọc `vectors/case{1,2,3}/*.hex` bằng `$readmemh`, tự chấm điểm PASS/FAIL ra Terminal. |

---

## 2. Cách chạy Simulation & Xem Block Diagram trên Cadence (Linux Server)

### Bước 1: Sinh test vector (nếu chưa có)
```bash
cd ~/tiny-NPU
python3 python/gen_test_vectors.py
```

### Bước 2: Chạy Cadence Xcelium (thuần Verilog-2001, không cần `-sv`)
```bash
cd ~/tiny-NPU/sim
chmod +x run_xcelium.sh

# Chạy cả 3 case (4x4, 10x14x12, 36x50x28) và in kết quả PASS/FAIL ra Terminal:
./run_xcelium.sh

# Hoặc mở giao diện SimVision GUI cho Case 1:
./run_xcelium.sh gui 1
```

Lệnh `xrun` thủ công tương đương:
```bash
cd ~/tiny-NPU/sim
xrun -64bit -clean -access +rwc -linedebug -define CADENCE -timescale 1ns/1ps \
     -top tb_gemm_sram -f filelist.f +CASE=1 -gui &
```

### Bước 3: Xem Block Diagram (Schematic) nối dây liền mạch trên SimVision
1. Ở cửa sổ **Design Browser**, mở rộng `tb_gemm_sram` → click chuột phải vào **`u_dut` (`gemm_top`)** → chọn **`Send to Schematic Tracer`**.
2. Nhấp đúp vào khối `u_dut` trên sơ đồ để đi vào bên trong: bạn sẽ thấy **4 khối `u_sram0`, `u_acc_sram`, `u_gemm_ctrl`, `u_systolic` nối dây bus phẳng với nhau** (hoặc chọn `View -> Full Schematic` trên thanh công cụ).
3. Để xem tên trạng thái bằng chữ trên cửa sổ **Waveform**, kéo tín hiệu `dbg_state_ascii` từ `tb_gemm_sram` sang Waveform rồi bấm chuột phải → **`Radix` → `ASCII`**.
