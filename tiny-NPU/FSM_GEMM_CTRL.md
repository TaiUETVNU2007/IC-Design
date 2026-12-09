# Giải Phẫu Máy Trạng Thái Hữu Hạn (`gemm_ctrl` FSM), Ánh Xạ Thuật Toán Khối $16\times 16$ Xuống RTL & Giao Thức Trao Đổi Giữa Các Module

Tài liệu này là bản phân tích chuyên sâu ở mức **Vi kiến trúc & Chu kỳ xung nhịp (Cycle-Accurate RTL Microarchitecture)** cho gói kiểm chứng độc lập `gemm_cadence_sim`. Nội dung nối tiếp trực tiếp từ lý thuyết đại số sang cách mạch số vận hành thực tế trên từng cạnh lên `posedge clk`:

1. **Từ Thuật toán Nhân Ma trận Khối $\rightarrow$ Cách Chia Lưới 3 Chiều $(M,N,K)$ $\rightarrow$ Áp vào Ma trận Con d$16\times 16$**.  
2. **Bản đồ Kết nối 4 Module Phần cứng & Phân quyền Bus Bộ nhớ**.  
3. **Giải phẫu Máy Trạng Thái Hữu Hạn (FSM 10 Trạng thái) của `gemm_ctrl.sv` & Ánh xạ 1–1 từ Mã giả Thuật toán sang RTL**.  
4. **Cơ chế Trao đổi Tín hiệu Giữa Các Module theo Từng Trạng thái FSM (Trọng tâm — Phân tích Từng Chu kỳ Clock)**.  
5. **Mô hình Tính Chính xác Số Chu kỳ Clock (Cycle-Exact Latency) — Đối chiếu khớp 100% với log Cadence Xcelium**.  
6. **Bảng Tra cứu Nhanh Mã Trạng thái trên Cửa sổ Sóng SimVision**.

---

## 1\. Từ Thuật Toán Nhân Ma Trận Khối $\rightarrow$ Cách Chia Lưới $\rightarrow$ Áp Vào Ma Trận Con $16\times 16$

### 1.1. Bài toán gốc và ràng buộc vật lý của phần cứng $16\times 16$

Xét phép nhân ma trận tổng quát trong không gian số nguyên có dấu 8-bit (`INT8`, hoặc `FP16` khi `cmd_dtype = 1`):

$$C_{\text{acc}}[r][c] = \sum_{k=0}^{K-1} A[r][k] \cdot B[k][c], \qquad C[r][c] = \mathcal{Q}\!\left(C_{\text{acc}}[r][c]\right)$$

trong đó:

- $A \in \mathbb{Z}_8^{M \times K}$ nằm nối tiếp theo từng hàng (*Row-Major*) trong `SRAM0` bắt đầu từ địa chỉ `cmd_src0`.  
- $B \in \mathbb{Z}_8^{K \times N}$ (hoặc $B^T \in \mathbb{Z}_8^{N \times K}$ nếu bật cờ `FLAG_TRANSPOSE_B`) nằm trong `SRAM0` từ địa chỉ `cmd_src1`.  
- $C \in \mathbb{Z}_8^{M \times N}$ được ghi trả về `SRAM0` từ địa chỉ `cmd_dst` sau khi đi qua hàm hậu xử lý lượng tử hóa lại $\mathcal{Q}(\cdot)$ (`requantize` hoặc `saturate_i8`).

**Ràng buộc vật lý trong RTL:** Lõi tính toán `systolic_array.sv` có kích thước phần cứng cố định là **`ARRAY_M × ARRAY_N = 16 × 16` (256 ô `PE`)**, và bộ đệm nội bộ trong `gemm_ctrl.sv` cũng chỉ có kích thước cố định `buf_a[16][16]` và `buf_b[16][16]`. Do đó, bất kể ma trận đầu vào lớn cỡ nào (ví dụ $36\times 50\times 28$) hay nhỏ cỡ nào (ví dụ $4\times 4\times 4$), bộ điều khiển `gemm_ctrl` đều phải **quy mọi phép nhân về đơn vị cơ sở duy nhất là phép nhân hai ma trận con kích thước tối đa $16\times 16$**.

---

### 1.2. Cách chia không gian 3 chiều $(M,N,K)$ và lý do quyết định thứ tự 3 vòng lặp

Với kích thước gạch lát (Tile size) $T=16$, cả **ba chiều** $M,N,K$ đều được cắt thành các lát rộng tối đa 16 phần tử:

$$M_T = \left\lceil \frac{M}{16} \right\rceil, \qquad N_T = \left\lceil \frac{N}{16} \right\rceil, \qquad K_T = \left\lceil \frac{K}{16} \right\rceil$$
Trong RTL (`gemm_ctrl.sv`, trạng thái `ST_SETUP`), phép chia trần $\lceil X / 16 \rceil$ được thực hiện hoàn toàn không tốn bộ chia nhờ mẹo cộng bù 15 rồi dịch phải 4 bit:
```systemverilog
m_tiles_r <= 8'((r_M + 16'd15) >> 4); // M_T: Số hàng khối của A và C
n_tiles_r <= 8'((r_N + 16'd15) >> 4); // N_T: Số cột khối của B và C
k_tiles_r <= 8'((r_K + 16'd15) >> 4); // K_T: Số lát cắt dọc theo chiều nhân-cộng K
```

&nbsp;

Điểm quan trọng nhất về mặt kiến trúc là phải phân biệt **hai bản chất chia khối hoàn toàn khác nhau**:

1. **Chia theo Không gian Đầu ra — Hai chiều $(mt,nt)$ với $mt \in [0, M_T-1],\; nt \in [0, N_T-1]$:**  
   - Ma trận kết quả ${C}_{[M\times N]}$ được chia thành lưới ${M}_{T}\times {N}_{T}$ ô kết quả **độc lập, không chồng lấn nhau**: ${C}_{mt,nt}$.  
   - Ô ${C}_{0,0}$ và ô ${C}_{0,1}$ nằm ở hai vùng địa chỉ khác hẳn nhau trong `SRAM0` và **không dùng chung bất kỳ tổng tích lũy nào**.  
2. **Chia theo Thời gian Cộng dồn — Chiều nội tích $kt\in [0,{K}_{T}-1]$:**  
   - Với **một tọa độ $(mt,nt)$ cố định**, một lượt chạy mảng Systolic $16\times 16$ chỉ nhân được lát ${A}_{mt,kt}$ với lát ${B}_{kt,nt}$ để sinh ra **tổng riêng phần (Partial Sum)** bậc 32-bit: $${P}_{[16\times 16]}^{(kt)}={A}_{mt,kt}\times {B}_{kt,nt}$$  
   - Để có kết quả đúng của khối ${C}_{mt,nt}$, phần cứng bắt buộc phải cộng dồn đủ ${K}_{T}$ mảnh tổng riêng phần này trước khi ép kiểu xuống 8-bit (`requantize` là hàm phi tuyến có nhân `scale`, cộng làm tròn và cắt bão hòa, nên **tuyệt đối không được `requantize` từng mảnh lẻ rồi mới cộng**\!): $$C_{mt, nt} = \mathcal{Q}\!\left( \sum_{kt=0}^{K_T - 1} P^{(kt)} \right) = \mathcal{Q}\!\left( A_{mt,0}B_{0,nt} + A_{mt,1}B_{1,nt} + \dots + A_{mt, K_T-1}B_{K_T-1, nt} \right)$$

> **Hệ quả thiết kế phần cứng cực kỳ đắt giá:** Chính vì phải tính dứt điểm tổng $\sum\limits_{kt=0}^{{K}_{T}-1}$ cho xong hẳn một ô ${C}_{mt,nt}$ rồi mới chuyển sang ô kế tiếp, vòng lặp phần cứng trong `gemm_ctrl` **bắt buộc đặt `kt` ở vòng lặp trong cùng** (`mt` ngoài $\rightarrow$ `nt` giữa $\rightarrow$ `kt` trong). Nhờ thứ tự này, toàn bộ NPU **chỉ cần duy nhất một bộ nhớ `ACC SRAM` cực nhỏ `256 × 32-bit` (đúng 1 KB, vừa khít 1 khối $16\times 16$)** để giữ tổng tạm cho ô ${C}_{mt,nt}$ đang tính, sau đó xóa/ghi đè tái sử dụng ngay 1 KB đó cho mọi ô ${C}_{mt,nt}$ tiếp theo\!

---

### 1.3. Cách cắt từ Bộ nhớ 1D (`SRAM0`) và áp khối bất kỳ vào Ma trận Con $16\times 16$

Trong phần cứng thực tế, `SRAM0` không phải mảng 2 chiều mà là **dải ô nhớ 1 chiều phẳng (Flat 1D Byte Array)**. Để trích đúng một khối con $16\times 16$ ở tọa độ khối $(mt,kt)$ của ma trận ${A}_{[M\times K]}$ và áp vào mảng `systolic_array` $16\times 16$, RTL giải quyết 3 bài toán nối tiếp nhau:

#### Bước A — Định vị góc trái-trên (`tile_base`) và bước nhảy hàng (`stride`) trong `SRAM0`

Giả sử cắt khối ${A}_{mt,kt}$ từ ma trận ${A}_{[M\times K]}$ lưu Row-Major tại `r_src0`:

- Hàng đầu tiên của khối ${A}_{mt,kt}$ nằm ở hàng toàn cục `mt * 16`, cột toàn cục `kt * 16` $\implies$ địa chỉ góc trái-trên của khối là: $$\text{a\_tile\_base} = \text{r\_src0} + (16 \cdot mt)\cdot K + 16 \cdot kt$$  
- **Lưu ý cực kỳ dễ nhầm khi đọc SRAM:** Hai phần tử cùng hàng trong khối con cách nhau `1` byte, nhưng khi xuống dòng từ hàng `r` sang hàng `r + 1` bên trong khối con $16\times 16$, địa chỉ trong `SRAM0` phải nhảy một bước bằng **toàn bộ bề ngang ma trận lớn `r_K`** (chứ không phải `16`\!).

```
  Bộ nhớ phẳng SRAM0 của ma trận A [M × K] (ví dụ M=36, K=50):
  ┌──────────────────┬──────────────────┬──────────────────┬──────┐
  │ Khối A(0,0)      │ Khối A(0,1)      │ Khối A(0,2)      │A(0,3)│ ◄─ Hàng 0: dài K = 50 bytes
  │ 16 cột (0..15)   │ 16 cột (16..31)  │ 16 cột (32..47)  │2 cột │
  │                  │ ★ a_tile_base    │                  │      │
  │                  │   (mt=0, kt=1)   │                  │      │
  │                  │   row 0: +0*50   │                  │      │
  │                  │   row 1: +1*50   │ ◄── Nhảy đúng K=50 bytes để lấy hàng kế tiếp của khối A(0,1)!
  │                  │   ...            │
  │                  │   row 15:+15*50  │
  ├──────────────────┼──────────────────┼──────────────────┼──────┤
  │ Khối A(1,0)      │ Khối A(1,1)      │ Khối A(1,2)      │A(1,3)│
```

Công thức địa chỉ từng phần tử `(load_row, load_col)` trong RTL (`ST_LOAD_A` & `ST_LOAD_B`):

- **Đọc khối con A (`m_eff × k_eff`):** `sram_rd_addr = a_tile_base + load_row * r_K + load_col` $\rightarrow$ nạp vào `buf_a[load_row][load_col]`.  
- **Đọc khối con B (`k_eff × n_eff`) khi `r_transpose_b == 0` (B lưu chuẩn `[K][N]`):** `b_tile_base = r_src1 + (kt*16)*r_N + nt*16` `sram_rd_addr = b_tile_base + load_row * r_N + load_col` $\rightarrow$ nạp vào `buf_b[load_row][load_col]`.  
- **Đọc khối con B khi `r_transpose_b == 1` (B lưu chuyển vị `[N][K]` trong SRAM0):** `b_tile_base = r_src1 + (nt*16)*r_K + kt*16` `sram_rd_addr = b_tile_base + load_col * r_K + load_row` $\rightarrow$ **vẫn nạp vào `buf_b[load_row][load_col]`**\! *(Tức là `gemm_ctrl` tự động xoay chuyển vị ngay trong lúc phát địa chỉ đọc `SRAM0`; nhờ vậy `buf_b` luôn ở dạng chuẩn `[k][j]` và mảng `systolic_array` bên dưới hoàn toàn trong suốt, không cần biết `B` có chuyển vị hay không\!).*

#### Bước B — Xử lý kích thước lẻ ở rìa ma trận (`m_eff, n_eff, k_eff`) và áp vào khung cứng $16\times 16$

Khi $M,N,K$ không chia hết cho 16 (ví dụ Case 3: $36\times 50\times 28$), khối rìa cuối cùng chỉ có kích thước thật sự nhỏ hơn 16:

```systemverilog
wire [15:0] m_remain_w = r_M - {8'b0, m_tile_r} * 16'd16;
wire [15:0] n_remain_w = r_N - {8'b0, n_tile_r} * 16'd16;
wire [15:0] k_remain_w = r_K - {8'b0, k_tile_r} * 16'd16;

// Chốt tại ST_TILE_SETUP: kẹp trong đoạn [1..16]
m_eff <= (m_remain_w < 16'd16) ? m_remain_w[4:0] : 5'd16;
n_eff <= (n_remain_w < 16'd16) ? n_remain_w[4:0] : 5'd16;
k_eff <= (k_remain_w < 16'd16) ? k_remain_w[4:0] : 5'd16;
```

&nbsp;

**Cách RTL áp một khối lẻ `m_eff × k_eff` và `k_eff × n_eff` vào mảng cứng `16 × 16` mà không bị rác bộ đệm cũ:**

```
           buf_b [16×16] (chỉ nạp k_eff × n_eff)
           j = 0 .. n_eff-1     j = n_eff .. 15
          ┌───────────────────┬─────────────────┐
          │ Dữ liệu B hợp lệ  │  Ép sa_b_row=0  │
          │  (k_eff × n_eff)  │  ngay cửa mảng! │
          └─────────┬─────────┴────────┬────────┘
                    ▼                  ▼
  buf_a    ┌───────────────────┬─────────────────┐
  i=0..    │ VÙNG TÍNH HỢP LỆ  │ PE nhận b_in=0  │
  m_eff-1  │  PE(0..m_eff-1,   │ -> tích = 0     │
  ────────►│     0..n_eff-1)   │ (Không ghi ra   │
           │ -> Ghi ra SRAM0!  │  SRAM0 ở STORE) │
           ├───────────────────┼─────────────────┤
  i=m_eff  │ PE nhận a_in=0    │ PE nhận 0 * 0   │
  ..15     │ -> tích = 0       │                 │
  (Ép 0!)─►│ (Bỏ qua ở STORE)  │ (Bỏ qua ở STORE)│
           └───────────────────┴─────────────────┘
              Lưới phần cứng cố định 16 × 16 PE
```

1. **Ở `ST_LOAD_A` / `ST_LOAD_B`**: Chỉ đọc đúng `m_eff * k_eff` byte của $A$ và `k_eff * n_eff` byte của $B$ từ `SRAM0` (tiết kiệm tối đa chu kỳ đọc SRAM ở các khối rìa; không cần tốn chu kỳ xóa trắng toàn bộ `buf_a[16][16]` trước mỗi tile\!).  
2. **Ở `ST_STREAM`**: Mạch tổ hợp kiểm tra biên động `if (idx_a >= 0 && idx_a < k_eff && i < m_eff)` (và tương tự cho `j < n_eff`). Mọi hàng `i >= m_eff`, cột `j >= n_eff`, hoặc chỉ số `k >= k_eff` đều **bị ép cứng bằng `0` ngay tại cổng vào của `systolic_array`** — bất kể phần dư trong `buf_a`/`buf_b` còn lưu giá trị cũ từ tile trước\!  
3. **Ở `ST_STORE`**: Bộ đếm `(store_row, store_col)` chỉ quét đúng vùng `m_eff × n_eff` (`0..m_eff-1` và `0..n_eff-1`), ghi đúng số phần tử thật sự vào `SRAM0` mà không bao giờ ghi đè sang hàng kế tiếp.

---

## 2\. Kiến Trúc 4 Module Phần Cứng & Bản Đồ Tín Hiệu Giao Tiếp

Trong môi trường kiểm chứng `tb_gemm_sram.sv` (cũng như trên Schematic của Cadence SimVision), hệ thống gồm **4 thực thể phần cứng (Instances)** phối hợp với nhau, trong đó **`u_gemm_ctrl` đóng vai trò Master duy nhất** điều khiển toàn bộ 3 module còn lại đóng vai trò Slave / Datapath:

```
                        Giao tiếp Lệnh & Trạng thái (Command / Status)
                   cmd_valid, cmd_src0/1, cmd_dst, cmd_M/N/K, cmd_flags, cmd_imm
                                       │               ▲
                                       ▼               │ busy (gm_busy), done (gm_done)
  ┌──────────────────────┐      ┌──────────────────────┴───────┐      ┌──────────────────────────┐
  │   u_sram0 (sram_dp)  │      │         u_gemm_ctrl          │      │ u_systolic               │
  │   64 KB (65536 × 8b) │      │     (Master FSM 10 States)   │      │ (systolic_array 16×16)   │
  │                      │      │                              │      │                          │
  │ Port A (Read, 1-cyc):│◄─────┤ sram_rd_en, sram_rd_addr[15:0]├─────►│ clear_acc (sa_clear)     │
  │  en_a, addr_a        ├─────►│ sram_rd_data[7:0]            │      │ en        (sa_en)        │
  │  dout_a              │      │                              ├─────►│ a_col[0:15] (16 × 8-bit) │
  │                      │      │ sram_wr_en, sram_wr_addr[15:0]├─────►│ b_row[0:15] (16 × 8-bit) │
  │ Port B (Write, 0-cyc)│◄─────┤ sram_wr_data[7:0]            │      │                          │
  │  en_b, we_b, addr_b  │      │                              │◄─────┤ acc_out[16][16] (256×32b)│
  │  din_b               │      │  buf_a[16][16], buf_b[16][16]│      │ (acc_valid: không nối)   │
  └──────────▲───────────┘      └───┬────────▲──────────┬──────┘      └──────────────────────────┘
             │                      │        │          │
   Mux phân xử theo gm_busy         │        │          │ acc_wr_en, acc_wr_addr[7:0], acc_wr_data[31:0]
   • gm_busy=0: Testbench nạp/đọc   │        │          ▼
   • gm_busy=1: u_gemm_ctrl độc quyền│  ┌────┴──────────────────────┐
                                     └─►│   u_acc_sram (sram_dp)    │
              acc_rd_en, acc_rd_addr[7:0]│   1 KB (256 × 32-bit)     │
                                        │ Port A: Đọc tổng cũ (1-cyc)│
                                        │ Port B: Ghi tổng mới(0-cyc)│
                                        └───────────────────────────┘
```

### Bảng Tổng hợp Toàn bộ Giao diện Tín hiệu Liên Module

| Cặp Module Giao Tiếp | Nhóm Tín Hiệu | Chiều | Độ Trễ Đáp Ứng Phần Cứng | Trạng Thái FSM Kích Hoạt |
| :---- | :---- | :---: | :---- | :---- |
| **Dispatcher / TB $\rightarrow$ `u_gemm_ctrl`** | `cmd_valid`, `cmd_src0/1/dst`, `cmd_M/N/K`, `cmd_flags`, `cmd_imm`, `cmd_dtype` | Vào `gemm_ctrl` | Chốt tại cạnh lên `posedge clk` ngay khi đang ở `ST_IDLE` | `ST_IDLE` |
| **`u_gemm_ctrl` $\rightarrow$ Dispatcher & Bus Mux** | `busy` (`gm_busy`)<br>`done` (`gm_done`) | Ra khỏi `gemm_ctrl` | Tổ hợp trực tiếp từ thanh ghi `state` (`busy = (state != ST_IDLE)`) | • `busy = 1`: từ `ST_SETUP` đến hết `ST_DONE`<br>• `done = 1`: duy nhất 1 chu kỳ ở `ST_DONE` |
| **`u_gemm_ctrl` $\leftrightarrow$ `u_sram0` (Port A — Đọc)** | `sram_rd_en`, `sram_rd_addr[15:0]` $\rightarrow$<br>$\leftarrow$ `sram_rd_data[7:0]` | 2 chiều | **Độ trễ đọc đồng bộ 1 chu kỳ** (`dout_a <= mem[addr_a]`) $\implies$ cần bắt tay 2 pha `load_phase = 0, 1` | `ST_LOAD_A`, `ST_LOAD_B` (khi `load_phase == 0` phát địa chỉ; `load_phase == 1` thu dữ liệu) |
| **`u_gemm_ctrl` $\rightarrow$ `u_sram0` (Port B — Ghi)** | `sram_wr_en`, `sram_wr_addr[15:0]`, `sram_wr_data[7:0]` | Vào `u_sram0` | **0 chu kỳ chờ** (ghi đồng bộ ngay tại cạnh lên `posedge clk`, tốc độ 1 byte/chu kỳ) | `ST_STORE` (chỉ khi `!multi_k` hoặc `multi_k && last_k_tile && store_phase == 1`) |
| **`u_gemm_ctrl` $\leftrightarrow$ `u_acc_sram` (Port A & B)** | `acc_rd_en`, `acc_rd_addr[7:0]`, `acc_rd_data[31:0]`<br>`acc_wr_en`, `acc_wr_addr[7:0]`, `acc_wr_data[31:0]` | 2 chiều | • **Đọc Port A**: trễ **1 chu kỳ** (`store_phase = 0` đọc, `store_phase = 1` nhận)<br>• **Ghi Port B**: **0 chu kỳ chờ** | `ST_STORE` (chỉ khi `multi_k == 1`, tức $K>16$) |
| **`u_gemm_ctrl` $\leftrightarrow$ `u_systolic` (256 PE)** | `sa_clear`, `sa_en`, `dtype_fp16`, `sa_a_col[16]`, `sa_b_row[16]` $\rightarrow$<br>$\leftarrow$ `sa_acc[16][16]` | 2 chiều | • Truyền qua mỗi ô PE: **1 chu kỳ/ô**<br>• Nội bộ `mac_int8`/`mac_fp16`: **pipeline 2 tầng** (`product` $\rightarrow$ `acc_reg`) | • `ST_CLEAR`: `sa_clear = 1`<br>• `ST_STREAM`: `sa_en = 1`, bơm sóng lệch pha<br>• `ST_STORE`: đọc tĩnh `sa_acc` |

---

## 3\. Giải Phẫu Máy Trạng Thái Hữu Hạn (FSM 10 Trạng Thái) & Ánh Xạ Sang Thuật Toán RTL

### 3.1. Sơ đồ Chuyển Trạng Thái FSM (`state_t` trong `gemm_ctrl.sv`)

Biến `state` được mã hóa bằng `typedef enum logic [3:0]` gồm đúng **10 trạng thái** (giá trị từ `0` đến `9`):

```mermaid
stateDiagram-v2
    [*] --> ST_IDLE : rst_n = 0
    ST_IDLE --> ST_IDLE : cmd_valid = 0 (busy=0)
    ST_IDLE --> ST_SETUP : cmd_valid = 1 (Chốt tham số r_*)

    ST_SETUP --> ST_TILE_SETUP : 1 chu kỳ (Tính m/n/k_tiles_r, reset mt=nt=kt=0)

    ST_TILE_SETUP --> ST_LOAD_A : 1 chu kỳ (Tính m/n/k_eff, *_tile_base, reset bộ đếm)

    ST_LOAD_A --> ST_LOAD_A : Chưa đủ m_eff × k_eff phần tử (Đọc 2 pha/byte)
    ST_LOAD_A --> ST_LOAD_B : load_phase=1 & (row==m_eff-1) & (col==k_eff-1)

    ST_LOAD_B --> ST_LOAD_B : Chưa đủ k_eff × n_eff phần tử (Đọc 2 pha/byte)
    ST_LOAD_B --> ST_CLEAR : load_phase=1 & (row==k_eff-1) & (col==n_eff-1)

    ST_CLEAR --> ST_STREAM : 1 chu kỳ (sa_clear=1, stream_total = k_eff+m_eff+n_eff-1)

    ST_STREAM --> ST_STREAM : stream_cnt < stream_total (sa_en=1, đẩy sóng lệch pha)
    ST_STREAM --> ST_STORE : stream_cnt == stream_total

    ST_STORE --> ST_STORE : Chưa ghi hết m_eff × n_eff phần tử
    ST_STORE --> ST_TILE_NEXT : Đã xử lý xong phần tử (m_eff-1, n_eff-1)

    ST_TILE_NEXT --> ST_TILE_SETUP : Còn tile chưa tính (Tăng kt -> nt -> mt)
    ST_TILE_NEXT --> ST_DONE : Đã hết sạch mọi tile (kt, nt, mt đều chạm đích)

    ST_DONE --> ST_IDLE : 1 chu kỳ (Phát xung done = 1)
```

&nbsp;

### 3.2. Cấu trúc Thiết kế FSM 3 Khối Chuẩn Mực trong `gemm_ctrl.sv`

Mã nguồn [gemm\_ctrl.sv](http://rtl/gemm/gemm_ctrl.sv) tách bạch hoàn toàn đường điều khiển (Control Path) và đường dữ liệu (Datapath) thành các khối độc lập để tránh Latch ngoài ý muốn và tránh vòng lặp tổ hợp (Combinational Loop):

1. **Khối 1 — Thanh ghi trạng thái (`always_ff`, dòng 143–148)**: Chỉ làm nhiệm vụ cập nhật `state <= state_next` tại cạnh lên `posedge clk` (hoặc đưa về `ST_IDLE` khi `rst_n == 0`).  
2. **Khối 2 — Logic chuyển trạng thái kế tiếp (`always_comb`, dòng 160–262)**: Dựa vào `state` hiện tại và các cờ bộ đếm (`cmd_valid`, `load_phase`, `load_row/col`, `stream_cnt`, `store_phase`, `store_row/col`, `k/n/m_tile_r`) để quyết định `state_next`.  
3. **Khối 3 — Logic điều khiển đầu ra (`always_comb`, dòng 276–445)**:  
   - Mọi tín hiệu điều khiển giao tiếp ra ngoài (`busy`, `done`, `sram_rd_en`, `sram_wr_en`, `acc_rd_en`, `acc_wr_en`, `sa_clear`, `sa_en`) đều được gán giá trị mặc định `'0` ở đầu khối rồi mới bật theo từng `state` và thanh ghi pha nội bộ (`load_phase`, `store_phase`).  
   - Đặc biệt: **Không có bất kỳ đường tổ hợp nào nối từ `cmd_valid` xuyên thẳng ra đầu ra** (ngay cả `busy = (state != ST_IDLE)` cũng là đầu ra **kiểu Moore thuần túy** theo thanh ghi `state`), giúp biên phân xử Bus `SRAM0` hoàn toàn sạch nhiễu (glitch-free)\!  
4. **Khối 4 — Đường dữ liệu & Bộ đếm tuần tự (`always_ff`, dòng 455–767)**: Cập nhật các thanh ghi lệnh `r_*`, địa chỉ cơ sở `*_tile_base`, bộ đệm `buf_a`/`buf_b` và các bộ đếm theo từng `state`.

---

### 3.3. Ánh Xạ Trực Tiếp từ Thuật Toán Nhân Khối sang Từng Trạng Thái FSM

Hãy đặt đoạn mã thuật toán nhân ma trận khối cạnh các trạng thái của `gemm_ctrl.sv` — bạn sẽ thấy **mỗi dòng lệnh trong thuật toán chính là một trạng thái cụ thể của FSM**:

```
  THUẬT TOÁN NHÂN MA TRẬN KHỐI (MỨC CAO)                 MÁY TRẠNG THÁI RTL (gemm_ctrl.sv)
  ══════════════════════════════════════                 ═════════════════════════════════
  def gemm_tiled(A, B, M, N, K, flags, imm):      ──►    [0] ST_IDLE: Chờ cmd_valid=1, chốt r_M, r_N, r_K...
      M_T = (M + 15) >> 4                         ┐
      N_T = (N + 15) >> 4                         ├──►   [1] ST_SETUP (1 clk): Tính m_tiles_r, n_tiles_r,
      K_T = (K + 15) >> 4                         │          k_tiles_r; khởi tạo mt = nt = kt = 0.
      for mt in range(M_T):                       ┘
          for nt in range(N_T):
              for kt in range(K_T):
                  m_eff, n_eff, k_eff = clamp()   ┐──►   [2] ST_TILE_SETUP (1 clk): Tính m/n/k_eff và
                  a_base, b_base, c_base = addr() ┘          địa chỉ gốc a_tile_base, b_tile_base, c_tile_base.

                  buf_a = load_tile_A(SRAM0)      ───►   [3] ST_LOAD_A (2*m_eff*k_eff clk): Đọc từng byte
                                                             từ u_sram0 (Port A) nạp vào buf_a[16][16].

                  buf_b = load_tile_B(SRAM0)      ───►   [4] ST_LOAD_B (2*k_eff*n_eff clk): Đọc từng byte
                                                             từ u_sram0 (Port A, tự xoay nếu transpose_b) -> buf_b.

                  systolic_pe_acc.clear()         ───►   [5] ST_CLEAR (1 clk): Phát xung sa_clear = 1 xóa
                                                             256 bộ tích lũy; đặt stream_total = k+m+n-1.

                  sa_acc = systolic_16x16(        ───►   [6] ST_STREAM (k_eff+m_eff+n_eff clk): Bật sa_en=1,
                      buf_a, buf_b)                          bơm lệch pha 16 hàng A & 16 cột B qua 256 PE.

                  if K_T == 1:                    ┐
                      SRAM0[c] = requant(sa_acc)  │
                  elif kt == 0:                   │
                      ACC[idx] = sa_acc           ├──►   [7] ST_STORE (m_eff*n_eff hoặc 2*m_eff*n_eff clk):
                  elif kt < K_T - 1:              │          Phối hợp u_systolic, u_acc_sram và u_sram0
                      ACC[idx] += sa_acc          │          tùy theo cờ !multi_k / first_k_tile / last_k_tile.
                  else: # kt == K_T - 1           │
                      SRAM0[c] = requant(         │
                          ACC[idx] + sa_acc)      ┘

              # Hết 1 lượt (mt, nt, kt)           ───►   [8] ST_TILE_NEXT (1 clk): Tăng kt -> nt -> mt.
                                                             Nếu còn tile -> quay về [2] ST_TILE_SETUP.
                                                             Nếu hết sạch -> sang [9] ST_DONE.
      return DONE                                 ───►   [9] ST_DONE (1 clk): Bật done = 1 -> về [0] ST_IDLE.
```

---

## 4\. Cơ Chế Trao Đổi Giữa Các Module Dựa Vào Máy Trạng Thái (Phân Tích Từng Chu Kỳ Clock)

Đây là phần cốt lõi nhất để hiểu bản chất thiết kế RTL: **Tại sao ở trạng thái này cần 1 xung nhịp, trạng thái kia lại cần 2 pha (`phase 0 / phase 1`), và làm thế nào 4 module khớp nối dữ liệu với nhau mà không lệch dù chỉ 1 chu kỳ clock?**

---

### Giao thức 1: Nhận Lệnh & Phân Xử Quyền Làm Chủ Bus `SRAM0` (`ST_IDLE` $\rightarrow$ `ST_SETUP` $\rightarrow$ `ST_TILE_SETUP`)

**Các module tham gia:** `tb_gemm_sram` (hoặc bộ điều phối lệnh) $\leftrightarrow$ `u_gemm_ctrl` $\leftrightarrow$ Bộ ghép kênh (Mux) trước `u_sram0`.

1. **Khi `state == ST_IDLE`:**  
   - `u_gemm_ctrl` xuất `busy = 0` (`gm_busy = 0`).  
   - Bộ Mux trước `u_sram0` (trong `tb_gemm_sram.sv` dòng 89–105) nối cổng đọc/ghi của `u_sram0` cho Testbench (`tb_rd_*`, `tb_wr_*`) để nạp `mat_A.hex`, `mat_B.hex`.  
2. **Tại cạnh lên `posedge clk` khi `cmd_valid == 1`:**  
   - `u_gemm_ctrl` chụp toàn bộ thông số trên bus lệnh vào hệ thống thanh ghi nội bộ `r_src0, r_src1, r_dst, r_M, r_N, r_K, r_transpose_b, r_do_requant, r_scale, r_shift, r_dtype`, đồng thời chuyển `state <= ST_SETUP`.  
   - Ngay sau cạnh lên này, Testbench có thể hạ `cmd_valid = 0` ngay lập tức mà không ảnh hưởng tới quá trình chạy.  
3. **Khi vừa bước sang `ST_SETUP` (1 chu kỳ) rồi `ST_TILE_SETUP` (1 chu kỳ):**  
   - Tín hiệu `busy` lập tức lên `1` (`state != ST_IDLE`), **chuyển mạch bộ Mux `SRAM0` sang chế độ độc quyền của `u_gemm_ctrl`**.  
   - Trong `ST_SETUP`, phần cứng tính xong `(m_tiles_r, n_tiles_r, k_tiles_r)`.  
   - Sang `ST_TILE_SETUP`, phần cứng dùng kết quả vừa tính để chốt `(m_eff, n_eff, k_eff)` và 3 con trỏ địa chỉ gốc `(a_tile_base, b_tile_base, c_tile_base)` trước khi bước vào `ST_LOAD_A`. *(Việc tách riêng `ST_SETUP` và `ST_TILE_SETUP` thành 2 nhịp clock giúp đường tổ hợp tính nhân địa chỉ `m_tile_r * 16 * r_K` không bị nối tiếp với đường cộng-dịch tính `m_tiles_r`, tối ưu tần số xung nhịp khi tổng hợp ASIC).*

---

### Giao thức 2: Bắt Tay Đọc Bộ Nhớ Đồng Bộ 2 Pha (`ST_LOAD_A` & `ST_LOAD_B`: `u_gemm_ctrl` $\leftrightarrow$ `u_sram0`)

**Câu hỏi thiết kế:** *Tại sao đọc 1 byte từ `u_sram0` trong `ST_LOAD_A` và `ST_LOAD_B` lại mất 2 chu kỳ clock (`load_phase = 0` rồi `load_phase = 1`), trong khi ghi 1 byte ra `u_sram0` ở `ST_STORE` chỉ mất 1 chu kỳ?*

**Giải thích từ cấu trúc mạch `sram_dp.sv`:** Bên trong `sram_dp.sv` (dòng 29–38), cổng đọc Port A là **SRAM đồng bộ có thanh ghi đầu ra (`dout_a`)**:

```systemverilog
always_ff @(posedge clk) begin
    if (en_a) begin
        if (we_a) ...
        else dout_a <= mem[addr_a]; // Phải qua cạnh lên posedge clk dữ liệu mới ra tới dout_a!
    end
end
```

&nbsp;

Nghĩa là nếu `gemm_ctrl` đặt địa chỉ `sram_rd_addr` ở chu kỳ ${T}_{0}$, thì phải **sau sườn lên kết thúc chu kỳ ${T}_{0}$** (tức trong suốt chu kỳ ${T}_{1}$), byte dữ liệu mới xuất hiện ổn định trên dây `sram_rd_data` (`dout_a`). Để bắt tay tuyệt đối an toàn với độ trễ 1 chu kỳ này, `gemm_ctrl` dùng FF 1-bit **`load_phase`**:

- **Pha 0 (`load_phase == 0` — Pha Phát Lệnh Đọc):**  
  - Đầu ra tổ hợp của `gemm_ctrl`: bật `sram_rd_en = 1` và đặt `sram_rd_addr = a_tile_base + load_row * r_K + load_col`.  
  - Tại sườn lên `posedge clk` cuối Pha 0:  
    - `u_sram0` nhận `en_a = 1` và xuất `dout_a <= mem[addr_a]`.  
    - Cùng lúc đó, `gemm_ctrl` lật `load_phase <= 1` (nhưng **giữ nguyên** `load_row, load_col` chưa tăng\!).  
- **Pha 1 (`load_phase == 1` — Pha Thu Nhận Dữ Liệu):**  
  - Đầu ra tổ hợp của `gemm_ctrl`: hạ `sram_rd_en = 0`. Lúc này dây `sram_rd_data` đang giữ byte dữ liệu hợp lệ vừa xuất ra từ `u_sram0`.  
  - Tại sườn lên `posedge clk` cuối Pha 1:  
    - `gemm_ctrl` chốt dữ liệu vào đúng ô đệm: `buf_a[load_row][load_col] <= signed'(sram_rd_data)`.  
    - Lật `load_phase <= 0` và tăng `(load_row, load_col)` sang phần tử tiếp theo\!  
    - Nếu đây là phần tử cuối cùng `(m_eff - 1, k_eff - 1)` $\implies$ `state` chuyển thẳng sang `ST_LOAD_B` (và reset `load_row <= 0, load_col <= 0`) ngay tại sườn lên này\!

**Biểu đồ thời gian (Timing Diagram) chuẩn xác tới từng xung nhịp khi nạp phần tử đầu và cuối của `ST_LOAD_A`:**

```
Chu kỳ Clock     │   C0     │   C1     │   C2     │   C3     │ ... │ C(2mk-2) │ C(2mk-1) │  C(2mk)  │
                 │   ┌──┐   │   ┌──┐   │   ┌──┐   │   ┌──┐   │     │   ┌──┐   │   ┌──┐   │   ┌──┐   │
clk              ├───┘  └───┼───┘  └───┼───┘  └───┼───┘  └───┼─────┼───┘  └───┼───┘  └───┼───┘  └───┤
state            │          ST_LOAD_A                              │        ST_LOAD_A    │ST_LOAD_B │
(load_row, col)  │      (0, 0)         │      (0, 1)         │ ... │ (m_eff-1, k_eff-1)  │  (0, 0)  │
load_phase       │    0     │    1     │    0     │    1     │ ... │    0     │    1     │    0     │
sram_rd_en       │    1     │    0     │    1     │    0     │ ... │    1     │    0     │    1 (B) │
sram_rd_addr     │ Addr(0,0)│  0x0000  │ Addr(0,1)│  0x0000  │ ... │Addr(last)│  0x0000  │AddrB(0,0)│
sram_rd_data     │   (cũ)   │ A[0][0]  │ A[0][0]  │ A[0][1]  │ ... │   ...    │ A[last]  │ A[last]  │
buf_a[0][0]      │   0x00   │   0x00   │ A[0][0] ◄─(chốt!)   │ ... │ A[0][0]  │ A[0][0]  │ A[0][0]  │
buf_a[last]      │   0x00   │   0x00   │   0x00   │   0x00   │ ... │   0x00   │   0x00   │ A[last] ◄─(chốt cùng lúc sang ST_LOAD_B!)
```

> *Ghi chú chế độ FP16 (`r_dtype = 1`):* Mỗi phần tử FP16 rộng 2 byte trong `SRAM0` (Little-Endian: byte thấp trước, byte cao sau), nên `gemm_ctrl` dùng thêm cờ `load_byte = 0` (2 chu kỳ đọc byte thấp lưu tạm vào thanh ghi `lo_byte`) rồi `load_byte = 1` (2 chu kỳ đọc byte cao, ghép `{sram_rd_data, lo_byte}` nạp vào `buf_a_fp16`), tổng cộng 4 chu kỳ/phần tử.

---

### Giao thức 3: Khớp Nối Pipeline Xóa–Nhân–Cộng & Bơm Sóng Lệch Pha (`ST_CLEAR` $\rightarrow$ `ST_STREAM`: `u_gemm_ctrl` $\leftrightarrow$ `u_systolic`)

Đây là đoạn giao tiếp tinh tế nhất giữa `gemm_ctrl.sv`, `systolic_array.sv`, `pe.sv` và `mac_int8.sv`\!

#### 3A. Tại sao `ST_CLEAR` chỉ cần đúng 1 chu kỳ mà không làm mất tích đầu tiên ở `ST_STREAM`?

Hãy nhìn vào cấu trúc **Pipeline 2 tầng** bên trong mỗi bộ `mac_int8.sv` (dòng 24–60):

- **Tầng 1 (Multiply Stage)**: Tại cạnh lên clock, chốt đồng thời `en_d1 <= en`, `clear_d1 <= clear_acc`, và `product <= en ? (a_in * b_in) : 0`.  
- **Tầng 2 (Accumulate Stage)**: Tại cạnh lên clock, nếu `clear_d1 == 1` thì xóa `acc_reg <= 0`; ngược lại nếu `en_d1 == 1` thì cộng dồn `acc_reg <= acc_reg + product`.

Hãy dõi theo đúng 3 cạnh lên clock liên tiếp tại ô đầu tiên **`PE(0, 0)`**:

| Chu kỳ | Trạng thái `gemm_ctrl` | Tín hiệu từ `gemm_ctrl` sang `PE(0,0)` | Điều xảy ra ở Tầng 1 (`mac_int8`) sau `posedge clk` | Điều xảy ra ở Tầng 2 (`acc_reg`) sau `posedge clk` |
| :---: | :---- | :---- | :---- | :---- |
| **Nhịp 0** | **`ST_CLEAR`** | `sa_clear = 1`<br>`sa_en = 0` | `clear_d1 <= 1`<br>`en_d1 <= 0`, `product <= 0` | *(Giữ nguyên giá trị cũ của tile trước)* |
| **Nhịp 1** | **`ST_STREAM`** (`stream_cnt = 0`) | `sa_clear = 0`<br>`sa_en = 1`<br>`a_in = A[0][0]`, `b_in = B[0][0]` | `clear_d1 <= 0`<br>`en_d1 <= 1`<br>**`product <= A[0][0] * B[0][0]`** | Thấy `clear_d1 == 1` (từ Nhịp 0 truyền xuống\!) $\implies$ **Xóa sạch `acc_reg <= 0` vừa kịp lúc\!** |
| **Nhịp 2** | **`ST_STREAM`** (`stream_cnt = 1`) | `sa_clear = 0`<br>`sa_en = 1`<br>`a_in = A[0][1]`, `b_in = B[1][0]` | `en_d1 <= 1`<br>**`product <= A[0][1] * B[1][0]`** | Thấy `clear_d1 == 0, en_d1 == 1` $\implies$ **`acc_reg <= 0 + A[0][0]*B[0][0]`\!** |

Nhờ tín hiệu `clear_acc` đi qua thanh ghi trễ `clear_d1` song song với tầng nhân `product`, lệnh xóa `ST_CLEAR` đi trước dữ liệu `ST_STREAM` đúng 1 bậc pipeline — không lãng phí chu kỳ chờ và không bao giờ xóa nhầm tích đầu tiên\!

#### 3B. Cơ chế Bơm Sóng Lệch Pha Bậc Thang (Data Skewing) tại biên `u_systolic`

Bên trong `systolic_array.sv`, mỗi ô `PE(i, j)` nhận `a_in` từ bên trái, `b_in` từ bên trên, và sau mỗi sườn lên clock lại đẩy `a_out <= a_in` sang ô bên phải `PE(i, j+1)` và `b_out <= b_in` xuống ô bên dưới `PE(i+1, j)` (trễ **1 chu kỳ / 1 ô**).

- Để phần tử `A[i][k]` (đi từ biên trái cột `0` qua `j` bước nhảy để tới cột `j`) gặp đúng `B[k][j]` (đi từ biên trên hàng `0` qua `i` bước nhảy để tới hàng `i`) cùng một chu kỳ tại `PE(i, j)`:  
  - `gemm_ctrl` phải trì hoãn hàng `i` của `A` đúng **`i` chu kỳ** (`idx_a = stream_cnt - i`).  
  - `gemm_ctrl` phải trì hoãn cột `j` của `B` đúng **`j` chu kỳ** (`idx_b = stream_cnt - j`).  
- Kiểm chứng toán học:  
  - `A[i][k]` được bơm vào cổng `sa_a_col[i]` ở chu kỳ $t = i + k \implies$ sau $j$ bước dịch sang phải, nó tới đầu vào `PE(i, j)` đúng vào chu kỳ **$t=i+j+k$**\!  
  - `B[k][j]` được bơm vào cổng `sa_b_row[j]` ở chu kỳ $t = j + k \implies$ sau $i$ bước dịch xuống dưới, nó cũng tới đầu vào `PE(i, j)` đúng vào chu kỳ **$t=j+k+i=i+j+k$**\!

```
  
  
  
  
  

  Sóng dữ liệu bơm từ gemm_ctrl vào biên trái (sa_a_col) và biên trên (sa_b_row) với k_eff = 4:

  stream_cnt:   t=0      t=1      t=2      t=3      t=4      t=5      t=6   ...
  sa_a_col[0]: A[0][0]  A[0][1]  A[0][2]  A[0][3]    0        0        0    ──► PE(0,0)..PE(0,15)
  sa_a_col[1]:    0     A[1][0]  A[1][1]  A[1][2]  A[1][3]    0        0    ──► PE(1,0)..PE(1,15) (trễ 1 nhịp)
  sa_a_col[2]:    0        0     A[2][0]  A[2][1]  A[2][2]  A[2][3]    0    ──► PE(2,0)..PE(2,15) (trễ 2 nhịp)
  sa_a_col[3]:    0        0        0     A[3][0]  A[3][1]  A[3][2]  A[3][3]──► PE(3,0)..PE(3,15) (trễ 3 nhịp)
```

#### 3C. Tại sao `ST_STREAM` chạy đúng `k_eff + m_eff + n_eff` chu kỳ (và giải mã bí ẩn dây `sa_acc_valid = 0` ở Case 1 trên SimVision\!)

Hãy tính thời điểm phần tử **cuối cùng** của ô PE **xa nhất** trong vùng hợp lệ `PE(m_eff - 1, n_eff - 1)` hoàn tất phép cộng vào `acc_reg`:

1. Cặp dữ liệu cuối cùng `(A[m_eff-1][k_eff-1], B[k_eff-1][n_eff-1])` cập bến đầu vào `PE(m_eff - 1, n_eff - 1)` tại chu kỳ: $$t_{\text{arrive}} = (m_{\text{eff}} - 1) + (n_{\text{eff}} - 1) + (k_{\text{eff}} - 1) = k_{\text{eff}} + m_{\text{eff}} + n_{\text{eff}} - 3$$  
2. Cuối chu kỳ $k_{\text{eff}} + m_{\text{eff}} + n_{\text{eff}} - 3$: **Tầng 1 (`product`)** chốt tích cuối cùng.  
3. Cuối chu kỳ $k_{\text{eff}} + m_{\text{eff}} + n_{\text{eff}} - 2$: **Tầng 2 (`acc_reg`)** cộng dồn xong tích cuối cùng\!  
4. Cuối chu kỳ $t = \text{stream\_total} = k_{\text{eff}} + m_{\text{eff}} + n_{\text{eff}} - 1$ (tức tổng cộng đã đếm từ `0` đến `stream_total` \= **`k_eff + m_eff + n_eff` chu kỳ**, dư thêm 1 nhịp xả `0` an toàn): `gemm_ctrl` chuyển sang `ST_STORE` và **hạ `sa_en = 0`**, đóng băng toàn bộ 256 thanh ghi `sa_acc[16][16]`\!

> **Giải thích hiện tượng cực hay khi soi SimVision ở Case 1 ($4\times 4\times 4$):** Nếu bạn nhìn vào ảnh chụp Schematic SimVision của Case 1, dây `sa_acc_valid` của `u_systolic` vẫn bằng **`0`** dù kết quả tính ra khớp 100%\! Tại sao?

> - Bên trong `systolic_array.sv`, tín hiệu `acc_valid` được thiết kế tĩnh theo hằng số phần cứng `DRAIN_LATENCY = M + N = 16 + 16 = 32` chu kỳ (dành cho khối đầy $16\times 16$).  
> - Nhưng ở Case 1 ($4\times 4\times 4$), `gemm_ctrl` thông minh hơn rất nhiều: nó tính ngưỡng động `stream_total = 4 + 4 + 4 - 1 = 11` (chỉ cần **12 chu kỳ** là vùng $4\times 4$ đã tính xong hoàn toàn\!) và **không dùng tới dây `sa_acc_valid` tĩnh kia**. Nhờ vậy Case 1 chạy nhanh gấp gần 4 lần ở pha Stream mà kết quả vẫn chính xác tuyệt đối\!

---

### Giao thức 4: Ngã Tư Phối Hợp 4 Module Tại `ST_STORE` (`u_systolic` \+ `u_acc_sram` \+ `u_gemm_ctrl` \+ `u_sram0`)

Khi vào `ST_STORE`, mảng `u_systolic` đang giữ tĩnh 256 tổng 32-bit `sa_acc[0..15][0..15]` của lát $K$ hiện tại (`sa_en = 0`). Tùy theo 3 cờ tổ hợp `multi_k = (k_tiles_r > 1)`, `first_k_tile = (k_tile_r == 0)`, và `last_k_tile = (k_tile_r == k_tiles_r - 1)`, FSM tự động chọn **1 trong 4 kịch bản trao đổi module**:

| Kịch Bản K-Tiling | Điều Kiện Cờ | Luồng Dữ Liệu Giữa Các Module | Số Chu Kỳ / Phần Tử (INT8) | Giải Thích Cơ Chế Bắt Tay |
| :---- | :---- | :---- | :---: | :---- |
| **4A. Ma trận chỉ có 1 lát K** ($K\leq 16$, ví dụ Case 1 & 2\) | `!multi_k` | `u_systolic` (`sa_acc`) $\rightarrow$ `gemm_ctrl` (`requantize` / `saturate_i8`) $\rightarrow$ **`u_sram0` (Port B)** | **1 chu kỳ** | Không cần cộng dồn qua `ACC SRAM` (`acc_rd_en=0, acc_wr_en=0`). Ghi thẳng 1 byte mỗi clock ra `u_sram0`\! *(Đó là lý do ở Case 1, cổng đọc `acc_rd_data[31:0]` của `u_acc_sram` chưa từng được bật nên hiện `'x'` trên Schematic mà hoàn toàn không ảnh hưởng mạch\!).* |
| **4B. Đa lát K — Lát đầu tiên** ($K > 16,\; kt = 0$, ví dụ Case 3 lượt 1\) | `multi_k && first_k_tile` | `u_systolic` (`sa_acc`) $\rightarrow$ `gemm_ctrl` $\rightarrow$ **`u_acc_sram` (Port B)** | **1 chu kỳ** | Ghi đè thẳng tổng riêng phần 32-bit đầu tiên ${P}^{(0)}$ vào `u_acc_sram` tại địa chỉ phẳng `acc_elem_addr = store_row * n_eff + store_col`. **Nhờ ghi đè mới ở `kt=0`, phần cứng không bao giờ tốn chu kỳ xóa `ACC SRAM` giữa các khối $(mt,nt)$\!** |
| **4C. Đa lát K — Các lát giữa** ($K > 16,\; 0 < kt < K_T-1$, ví dụ Case 3 lượt 2, 3\) | `multi_k && !first_k_tile && !last_k_tile` | **`u_acc_sram` (Port A)** \+ `u_systolic` (`sa_acc`) $\rightarrow$ Cộng 32-bit $\rightarrow$ **`u_acc_sram` (Port B)** | **2 chu kỳ** (`store_phase = 0, 1`) | **Read-Modify-Write 2 pha**:<br>• `store_phase=0`: bật `acc_rd_en=1` đọc tổng cũ từ `u_acc_sram` Port A.<br>• `store_phase=1`: nhận `acc_rd_data`, cộng với `sa_acc`, bật `acc_wr_en=1` ghi đè tổng mới vào `u_acc_sram` Port B\! |
| **4D. Đa lát K — Lát cuối cùng** ($K > 16,\; kt = K_T-1$, ví dụ Case 3 lượt 4\) | `multi_k && last_k_tile` | **`u_acc_sram` (Port A)** \+ `u_systolic` (`sa_acc`) $\rightarrow$ Cộng 32-bit $\rightarrow$ `requantize()` $\rightarrow$ **`u_sram0` (Port B)** | **2 chu kỳ** (`store_phase = 0, 1`) | **Hợp nhất 3 module cùng lúc**:<br>• `store_phase=0`: bật `acc_rd_en=1` đọc tổng của ${K}_{T}-1$ lát trước từ `u_acc_sram`.<br>• `store_phase=1`: lấy `acc_rd_data + sa_acc` (đủ tổng $\sum\limits_{kt=0}^{{K}_{T}-1}$), đưa qua hàm `requantize(sum, r_scale, r_shift)` và bật `sram_wr_en=1` ghi byte kết quả cuối cùng ra `u_sram0`\! |

**Biểu đồ xung nhịp chi tiết của Kịch bản 4D (`last_k_tile` — Hợp nhất `u_acc_sram` \+ `u_systolic` $\rightarrow$ `u_sram0`):**

```
Chu kỳ Clock     │     Chu kỳ 0      │     Chu kỳ 1      │     Chu kỳ 2      │     Chu kỳ 3      │
                 │       ┌───────┐   │       ┌───────┐   │       ┌───────┐   │       ┌───────┐   │
clk              ├───────┘       └───┼───────┘       └───┼───────┘       └───┼───────┘       └───┤
(store_row, col) │            (0, 0)                     │            (0, 1)                     │
store_phase      │         0         │         1         │         0         │         1         │
acc_rd_en        │         1         │         0         │         1         │         0         │
acc_rd_addr      │       0x00        │       0x00        │       0x01        │       0x00        │
acc_rd_data      │       (cũ)        │  Sum_K[0..KT-2]   │  Sum_K[0..KT-2]   │  Sum_K[0..KT-2]   │
sa_acc[r][c]     │           P_last[0][0]                │           P_last[0][1]                │
sram_wr_en       │         0         │         1         │         0         │         1         │
sram_wr_addr     │      0x0000       │   c_tile_base+0   │      0x0000       │   c_tile_base+1   │
sram_wr_data     │       0x00        │ requant(acc+sa) ◄─┤       0x00        │ requant(acc+sa) ◄─┤
```

---

### Giao thức 5: Điều Hướng Lưới Khối, Báo Hiệu Hoàn Tất & Nhả Bus (`ST_TILE_NEXT` $\rightarrow$ `ST_DONE` $\rightarrow$ `ST_IDLE`)

1. **Tại `ST_TILE_NEXT` (1 chu kỳ):** Bộ đếm 3 tầng tăng theo đúng thứ tự ưu tiên từ trong ra ngoài:

   - Nếu `k_tile_r < k_tiles_r - 1`: tăng `k_tile_r <= k_tile_r + 1` $\rightarrow$ quay về `ST_TILE_SETUP` (nạp lát $K$ tiếp theo cho cùng ô ${C}_{mt,nt}$).  
   - Ngược lại (`k_tile_r` đã chạm `k_tiles_r - 1`): reset `k_tile_r <= 0`:  
     - Nếu `n_tile_r < n_tiles_r - 1`: tăng `n_tile_r <= n_tile_r + 1` $\rightarrow$ quay về `ST_TILE_SETUP` (chuyển sang ô cột kế bên ${C}_{mt,nt+1}$).  
     - Ngược lại: reset `n_tile_r <= 0`:  
       - Nếu `m_tile_r < m_tiles_r - 1`: tăng `m_tile_r <= m_tile_r + 1` $\rightarrow$ quay về `ST_TILE_SETUP` (xuống hàng khối kế tiếp ${C}_{mt+1,0}$).  
       - Ngược lại (cả 3 chiều đều đã chạm đích): chuyển sang **`ST_DONE`**\!  
2. **Tại `ST_DONE` (1 chu kỳ) $\rightarrow$ `ST_IDLE`:**

   - Trong suốt chu kỳ `ST_DONE`, `gemm_ctrl` phát xung **`done = 1`** để đánh thức vòng chờ `while (!gm_done)` của Testbench / bộ điều phối.  
   - **Chi tiết bắt tay cực kỳ quan trọng:** Vì `busy = (state != ST_IDLE)`, nên ngay trong chu kỳ `ST_DONE`, tín hiệu **`busy` vẫn đang bằng `1`**\! Phải đợi thêm **1 cạnh lên `posedge clk` nữa** để `state` chuyển hẳn từ `ST_DONE` về `ST_IDLE`, lúc đó `busy` mới hạ xuống `0` và nhả bộ Mux `SRAM0` trả lại cho Testbench đọc kết quả `C`. Đó chính là lý do trong `tb_gemm_sram.sv` (dòng 388\) có lệnh `repeat (2) @(posedge clk);` ngay sau khi bắt được `gm_done == 1`\!

---

## 5\. Mô Hình Tính Chính Xác Số Chu Kỳ Clock & Đối Chiếu Kết Quả Thực Tế Trên Cadence Xcelium

Cộng tổng số chu kỳ của từng trạng thái FSM (chế độ INT8), tổng thời gian thực thi chính xác tới **từng xung nhịp clock** của một lệnh GEMM bất kỳ là:

$$T_{\text{total}} = \underbrace{1}_{\text{ST\_SETUP}} + \sum_{mt=0}^{M_T-1} \sum_{nt=0}^{N_T-1} \sum_{kt=0}^{K_T-1} T_{\text{tile}}(mt, nt, kt) + \underbrace{1}_{\text{ST\_DONE}}$$
trong đó số chu kỳ của một lượt tile $(mt,nt,kt)$ với kích thước hiệu dụng $(m_{\text{eff}}, n_{\text{eff}}, k_{\text{eff}})$ là:
$$T_{\text{tile}} = \underbrace{1}_{\text{TILE\_SETUP}} + \underbrace{2\,m_{\text{eff}}\,k_{\text{eff}}}_{\text{LOAD\_A}} + \underbrace{2\,k_{\text{eff}}\,n_{\text{eff}}}_{\text{LOAD\_B}} + \underbrace{1}_{\text{CLEAR}} + \underbrace{(k_{\text{eff}} + m_{\text{eff}} + n_{\text{eff}})}_{\text{STREAM}} + T_{\text{STORE}} + \underbrace{1}_{\text{TILE\_NEXT}}$$

với:

- $T_{\text{STORE}} = m_{\text{eff}}\,n_{\text{eff}}$ nếu ${K}_{T}=1$ (`!multi_k`) **hoặc** nếu ${K}_{T}>1$ và $kt=0$ (`first_k_tile`).  
- $T_{\text{STORE}} = 2\,m_{\text{eff}}\,n_{\text{eff}}$ nếu ${K}_{T}>1$ và $kt>0$ (cần 2 pha Read-Modify-Write với `ACC SRAM`).

### Bảng Kiểm Chứng Thực Tế Khớp 100% Từng Xung Clock Với Log Cadence Xcelium

| Kịch bản Test | Chia lưới & Kích thước hiệu dụng | Bóc tách chi tiết số chu kỳ từng trạng thái FSM | Tổng tính theo công thức lý thuyết | Kết quả đo thực tế trên Cadence Xcelium (`tb_gemm_sram`) |
| :---- | :---- | :---- | :---: | :---: |
| **Case 1**<br>$4\times 4\times 4$<br>(`1` tile, `!multi_k`) | `m_eff = 4`<br>`k_eff = 4`<br>`n_eff = 4` | • `ST_SETUP`: `1`<br>• `ST_TILE_SETUP`: `1`<br>• `ST_LOAD_A`: $2\times 4\times 4=$ `32`<br>• `ST_LOAD_B`: $2\times 4\times 4=$ `32`<br>• `ST_CLEAR`: `1`<br>• `ST_STREAM`: $4+4+4=$ `12`<br>• `ST_STORE`: $4\times 4=$ `16`<br>• `ST_TILE_NEXT`: `1`<br>• `ST_DONE`: `1` | **`97 cycles`** | **`97 cycles`** (Khớp tuyệt đối\!) |
| **Case 2**<br>$10\times 14\times 12$<br>(`1` tile lẻ, `!multi_k`) | `m_eff = 10`<br>`k_eff = 14`<br>`n_eff = 12` | • `ST_SETUP`: `1`<br>• `ST_TILE_SETUP`: `1`<br>• `ST_LOAD_A`: $2\times 10\times 14=$ `280`<br>• `ST_LOAD_B`: $2\times 14\times 12=$ `336`<br>• `ST_CLEAR`: `1`<br>• `ST_STREAM`: $14+10+12=$ `36`<br>• `ST_STORE`: $10\times 12=$ `120`<br>• `ST_TILE_NEXT`: `1`<br>• `ST_DONE`: `1` | **`777 cycles`** | **`777 cycles`** (Khớp tuyệt đối\!) |
| **Case 3**<br>$36\times 50\times 28$<br>(`3×2×4 = 24` tiles, `multi_k = 1`) | `m_eff`: `[16, 16, 4]`<br>`k_eff`: `[16, 16, 16, 2]`<br>`n_eff`: `[16, 12]` | • `ST_SETUP` (`1`) \+ `ST_DONE` (`1`) \= `2`<br>• 2 khối ${C}_{[16\times 16]}$ ($\times 4$ lát K): $2\times 5182=$ `10,364`<br>• 2 khối ${C}_{[16\times 12]}$ ($\times 4$ lát K): $2\times 4318=$ `8,636`<br>• 1 khối ${C}_{[4\times 16]}$ ($\times 4$ lát K): `2,590`<br>• 1 khối ${C}_{[4\times 12]}$ ($\times 4$ lát K): `2,062` | **`23,654 cycles`** | **`23,654 cycles`** (Khớp tuyệt đối\!) |

---

## 6\. Bảng Tra Cứu Nhanh Tín Hiệu `dbg_fsm_state` Khi Soi Sóng Trên Cadence SimVision

Khi mở SimVision (`./run_xcelium.sh gui 1` hoặc `gui 3`), kéo tín hiệu `tb_gemm_sram.dbg_fsm_state` (hoặc `u_gemm_ctrl.state`) vào cửa sổ Waveform và đối chiếu theo bảng sau:

| Mã `dbg_fsm_state` | Tên Trạng Thái (`state_t`) | Các Tín Hiệu Hoạt Động Cần Quan Sát Cùng Lúc Trên SimVision |
| :---: | :---- | :---- |
| **`0`** | `ST_IDLE` | `gm_busy = 0`, Testbench đang giữ bus (`tb_wr_en = 1` lúc nạp A/B hoặc `tb_rd_en = 1` lúc đọc C); chờ xung `cmd_valid = 1`. |
| **`1`** | `ST_SETUP` | `gm_busy` bật lên `1`; chốt xong `m_tiles_r, n_tiles_r, k_tiles_r`. |
| **`2`** | `ST_TILE_SETUP` | Cập nhật `dbg_m_eff, dbg_n_eff, dbg_k_eff` và địa chỉ cơ sở `a_tile_base, b_tile_base, c_tile_base` cho tọa độ `(dbg_m_tile, dbg_n_tile, dbg_k_tile)`. |
| **`3`** | `ST_LOAD_A` | `load_phase` dao động `0 -> 1 -> 0...`; `gm_rd_en = 1` cách nhịp trên vùng `0x0000..`; dữ liệu điền dần vào `buf_a`. |
| **`4`** | `ST_LOAD_B` | `load_phase` dao động `0 -> 1 -> 0...`; `gm_rd_en = 1` cách nhịp trên vùng `0x4000..`; dữ liệu điền dần vào `buf_b`. |
| **`5`** | `ST_CLEAR` | Xung đơn `sa_clear = 1` (1 chu kỳ); chốt `stream_total`. |
| **`6`** | `ST_STREAM` | `sa_en = 1`, `dbg_stream_cnt` đếm tăng đều từ `0` đến `stream_total`; `dbg_a_row1` trễ hơn `dbg_a_row0` đúng 1 clock; `dbg_pe00_acc..dbg_pe11_acc` nhảy số cộng dồn liên tục\! |
| **`7`** | `ST_STORE` | • Case 1 & 2 (`!multi_k`): `gm_wr_en = 1` liên tục mỗi chu kỳ ghi ra vùng `0x8000..`.<br>• Case 3 (`multi_k`): ở `dbg_k_tile = 0` thấy `acc_wr_en = 1` liên tục; ở `dbg_k_tile = 1, 2` thấy `acc_rd_en` và `acc_wr_en` xen kẽ nhau; ở `dbg_k_tile = 3` thấy `acc_rd_en` xen kẽ với `gm_wr_en` ghi kết quả cuối cùng ra `SRAM0`\! |
| **`8`** | `ST_TILE_NEXT` | Tăng bộ đếm `(dbg_k_tile -> dbg_n_tile -> dbg_m_tile)` trong 1 chu kỳ để lặp về `2` (`ST_TILE_SETUP`) hoặc tiến tới `9` (`ST_DONE`). |
| **`9`** | `ST_DONE` | Xung đơn `gm_done = 1` báo hoàn tất toàn bộ ma trận; nhịp kế tiếp quay về `0` (`ST_IDLE`) và hạ `gm_busy = 0`. |

&nbsp;