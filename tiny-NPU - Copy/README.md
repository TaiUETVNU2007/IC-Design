# `tiny-NPU` — Bản Verilog-2001 giữ nguyên Form & Cấu trúc Gốc (Cadence Xcelium / SimVision)

Toàn bộ phần RTL và Testbench đã được chuyển sang **thuần Verilog-2001 (`.v` / `.vh`)** nhưng **giữ nguyên 100% form, tên module, tên cổng, tên tín hiệu debug và luồng chạy** giống hệt bản SystemVerilog (`.sv`) trước đó:

- **Không thêm lớp bọc trung gian**: `tb_gemm_sram.v` nối trực tiếp 4 khối `u_sram0`, `u_acc_sram`, `u_gemm_ctrl`, `u_systolic` và khối Mux SRAM0 y hệt `tb_gemm_sram.sv`.
- **Giữ nguyên 3 gói dùng chung**: `rtl/pkg/npu_pkg.vh`, `rtl/pkg/isa_pkg.vh`, `rtl/pkg/fp16_utils_pkg.vh` (include trực tiếp bên trong module theo chuẩn Verilog-2001).
- **Giữ nguyên tên cổng và tên tín hiệu**: `sa_a_col`, `sa_b_row`, `sa_acc`, `a_col`, `b_row`, `acc_out` (chỉ đóng gói thành bus 1 chiều theo chuẩn Verilog-2001 để tương thích mọi simulator và vẽ dây bus nối thẳng trên SimVision Schematic).
- **Giữ nguyên tham số chạy**: `+CASE=1`, `+CASE=2`, `+CASE=3`, `+CASE=custom` và script `./run_xcelium.sh`.

## Cách chạy trên server Cadence

```bash
cd ~/tiny-NPU/sim
chmod +x run_xcelium.sh

# Chạy cả 3 case (batch)
./run_xcelium.sh

# Mở SimVision GUI cho Case 1 (bản Verilog-2001, không cần cờ -sv)
./run_xcelium.sh gui 1
```
