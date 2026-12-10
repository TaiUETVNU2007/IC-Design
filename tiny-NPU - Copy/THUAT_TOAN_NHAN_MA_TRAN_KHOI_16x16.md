
# Thuật Toán Chia Khối Ma Trận 16×16 (Block Matrix Multiplication) & Ánh Xạ Phần Cứng RTL

Tài liệu này trình bày mạch lạc theo đúng trình tự tư duy từ toán học xuống thiết kế vi mạch:
1. **Gốc Đại số Tuyến tính bình thường** (nhân ma trận mức phần tử: 1 đường ngang × 1 đường dọc).
2. **Đại số Ma trận Khối (Block Matrix)** — tại sao đan 16 đường ngang × 16 đường dọc thành ô $16 \times 16$ không bị lẫn $C[i][j]$, và cách lập **Bảng Nhân Ma Trận Khối**.
3. **Ánh xạ 1–1 sang Kiến trúc Phần cứng RTL** (`gemm_ctrl.sv` + `systolic_array.sv` + `SRAM0` + `ACC SRAM`).
4. **Các Ví dụ Thực tế Chi tiết**: `32×64 × 64×32`, `32×64 × 64×120`, và `36×50 × 50×28`.

---

## 1. Xuất phát từ Đại số Bình thường (Nhân Ma trận Mức Phần tử)

Cho ma trận đầu vào $A$ kích thước $M \times K$ ($M$ hàng, $K$ cột) và ma trận trọng số $B$ kích thước $K \times N$ ($K$ hàng, $N$ cột). Ma trận kết quả $C = A \times B$ có kích thước $M \times N$, trong đó mỗi phần tử đơn lẻ tại hàng $i$, cột $j$ là **tích vô hướng** của **1 đường ngang** (hàng $i$ của $A$) với **1 đường dọc** (cột $j$ của $B$):

$$C[i][j] = \sum_{k=0}^{K-1} A[i][k] \cdot B[k][j] \qquad \forall\, i \in [0, M-1],\; j \in [0, N-1]$$

Nếu viết bằng thuật toán phần mềm cơ bản (3 vòng lặp lồng nhau):

```python
for i in range(M):          # Chọn 1 hàng i của A (và C)
    for j in range(N):      # Chọn 1 cột j của B (và C)
        acc = 0
        for k in range(K):  # Nhân từng cặp phần tử dọc theo chiều K (0 -> K-1) rồi cộng dồn
            acc += A[i][k] * B[k][j]
        C[i][j] = acc
```

**Vấn đề khi đưa xuống vi mạch (ASIC / FPGA):**
- Tổng số phép nhân–cộng là $M \times N \times K$ (ví dụ $32 \times 120 \times 64 = 245.760$ phép MAC).
- Nếu chỉ làm 1 bộ MAC chạy tuần tự như CPU thì mất 245.760 chu kỳ clock (quá chậm).
- Ngược lại, không thể xây dựng một mảng phần cứng khổng lồ bằng đúng kích thước ma trận lớn nhất (vì tốn quá nhiều diện tích silicon và công suất).
- Giải pháp chuẩn của NPU/TPU là xây dựng **một mảng tính toán cố định $16 \times 16$ (256 bộ MAC)**, rồi biến đổi phép nhân ma trận lớn thành **phép nhân các khối con $16 \times 16$**.

---

## 2. Thuật Toán Đại Số Nhân Ma Trận Khối (Block Matrix Multiplication với $T = 16$)

### 2.1. Từ "1 đường ngang × 1 đường dọc" lên "Lưới 16 đường ngang × 16 đường dọc" (Tại sao không bị lẫn $C[i][j]$?)

Hãy nhìn đúng như khi viết ra giấy nháp cho **1 phần tử đơn lẻ $C[i][j]$** (ví dụ với $K = 64$):
- Trên giấy nháp, đó là **1 đường ngang** (hàng $i$ của $A$, dài 64 số) nhân từng cặp với **1 đường dọc** (cột $j$ của $B$, dài 64 số).
- Nhờ tính chất kết hợp của phép cộng, ta cắt đôi đường dài 64 đó thành **4 đoạn ngắn (mỗi đoạn dài 16 số)**:

$$C[i][j] = \sum_{k=0}^{63} A[i][k] B[k][j] = \underbrace{\sum_{k=0}^{15} A[i][k] B[k][j]}_{\text{Đoạn } kt=0} + \underbrace{\sum_{k=16}^{31} A[i][k] B[k][j]}_{\text{Đoạn } kt=1} + \underbrace{\sum_{k=32}^{47} A[i][k] B[k][j]}_{\text{Đoạn } kt=2} + \underbrace{\sum_{k=48}^{63} A[i][k] B[k][j]}_{\text{Đoạn } kt=3}$$

Ở một đoạn (ví dụ $kt = 0$), **1 đoạn ngang 16 số** nhân với **1 đoạn dọc 16 số** chỉ cho ra **đúng 1 con số** (phần đóng góp cho riêng $C[i][j]$).

**Câu hỏi mấu chốt:** *Tại sao lại gom đồng thời 16 hàng $i$ liên tiếp ($i=0..15$) và 16 cột $j$ liên tiếp ($j=0..15$) thành ô vuông $16 \times 16$? Làm thế có bị trộn lẫn các $C[i][j]$ vào nhau không?*

**Trả lời: KHÔNG HỀ BỊ LẪN!** Vì gom 16 hàng $i$ và 16 cột $j$ **không phải để cộng gộp vào 1 số**, mà để **tính song song cùng một lúc $16 \times 16 = 256$ con số $C[i][j]$ khác nhau** trên một **bàn cờ giao điểm**!

Hãy nhìn hình vẽ thu nhỏ với kích thước khối $T = 2$ (2 đường ngang của $A$ đan vuông góc với 2 đường dọc của $B$ để tính cùng lúc 4 kết quả riêng biệt $C[0][0], C[0][1], C[1][0], C[1][1]$):

```text
                             Đường ray dọc j=0        Đường ray dọc j=1
                             (Cột 0 của B: b00, b10)  (Cột 1 của B: b01, b11)
                                      │                        │
                                      ▼                        ▼
  Đường ray ngang i=0  ────►   [ Ngã tư PE(0,0) ] ────► [ Ngã tư PE(0,1) ] ───►
  (Hàng 0 của A: a00, a01)     Giữ riêng C[0][0]        Giữ riêng C[0][1]
                                      │                        │
                                      ▼                        ▼
  Đường ray ngang i=1  ────►   [ Ngã tư PE(1,0) ] ────► [ Ngã tư PE(1,1) ] ───►
  (Hàng 1 của A: a10, a11)     Giữ riêng C[1][0]        Giữ riêng C[1][1]
                                      │                        │
                                      ▼                        ▼
```

1. **Mỗi đường chạy trên đúng "đường ray" riêng của nó**:
   - Đoạn ngang của **Hàng `i`** chỉ trượt thẳng trên đường ray ngang thứ `i` (tuyệt đối không nhảy sang hàng khác).
   - Đoạn dọc của **Cột `j`** chỉ rơi thẳng trên đường ray dọc thứ `j` (tuyệt đối không nhảy sang cột khác).
2. **Mỗi ngã tư `(i, j)` là 1 ô `PE(i, j)` có thanh ghi cộng dồn (`acc_reg`) hoàn toàn riêng biệt**:
   - Ô `PE(0,0)` nằm ở giao điểm Hàng 0 × Cột 0 $\implies$ chỉ nhận cặp số của Hàng 0 và Cột 0, cộng vào ngăn riêng của **`C[0][0]`**.
   - Ô `PE(0,1)` nằm ở giao điểm Hàng 0 × Cột 1 $\implies$ cộng vào ngăn riêng của **`C[0][1]`**.
   - Ô `PE(1,0)` nằm ở giao điểm Hàng 1 × Cột 0 $\implies$ cộng vào ngăn riêng của **`C[1][0]`**.
   - Ô `PE(1,1)` nằm ở giao điểm Hàng 1 × Cột 1 $\implies$ cộng vào ngăn riêng của **`C[1][1]`**.
3. **Mở rộng lên $16 \times 16$ & Lý do ghép thành ô vuông**:
   - 16 đoạn ngang (mỗi đoạn dài 16 số) xếp chồng lên nhau chính là **khối vuông $A_{0,0}$ kích thước $16 \times 16$**.
   - 16 đoạn dọc (mỗi đoạn dài 16 số) xếp cạnh nhau chính là **khối vuông $B_{0,0}$ kích thước $16 \times 16$**.
   - Đan vuông góc 16 đường ngang với 16 đường dọc tạo ra **256 ngã tư `PE(i,j)`**, tính ra trọn bộ **khối vuông 256 kết quả riêng biệt $C[0..15][0..15]$**.
   - **Lợi ích phần cứng**: Một con số $A[i][k]$ đọc từ SRAM chỉ **1 lần**, khi trượt dọc theo đường ray ngang `i` sẽ đi qua cả 16 cột để phục vụ chung cho $C[i][0] \dots C[i][15]$ (tiết kiệm **16 lần** số lượt đọc SRAM)!

---

### 2.2. Quy tắc Chia Lưới 2 Chiều với Kích thước Cơ sở $T = 16$

Với ma trận bất kỳ $A_{[M \times K]} \times B_{[K \times N]} = C_{[M \times N]}$, số lượng khối dọc theo mỗi chiều là phép chia 16 **làm tròn lên**:

$$M_T = \left\lceil \frac{M}{16} \right\rceil, \qquad K_T = \left\lceil \frac{K}{16} \right\rceil, \qquad N_T = \left\lceil \frac{N}{16} \right\rceil$$

Khi đó:
- Ma trận **$A_{[M \times K]}$** được chia thành bảng **$M_T$ hàng khối × $K_T$ cột khối**, ký hiệu các khối con là $A_{mt,\, kt}$ (với $0 \le mt < M_T$, $0 \le kt < K_T$).
- Ma trận **$B_{[K \times N]}$** được chia thành bảng **$K_T$ hàng khối × $N_T$ cột khối**, ký hiệu các khối con là $B_{kt,\, nt}$ (với $0 \le kt < K_T$, $0 \le nt < N_T$).
- Ma trận **$C_{[M \times N]}$** được chia thành bảng **$M_T$ hàng khối × $N_T$ cột khối**, ký hiệu các khối kết quả là $C_{mt,\, nt}$.

---

### 2.3. Công thức Đại số Nhân Ma Trận Khối

Giống hệt quy tắc "hàng nhân cột" của ma trận thường, nhưng **mỗi phần tử trong công thức bây giờ là một khối ma trận $16 \times 16$**:

$$C_{mt,\, nt} = \sum_{kt=0}^{K_T - 1} \Big( A_{mt,\, kt} \times B_{kt,\, nt} \Big)$$

> **Phân biệt rõ 2 phép toán trong công thức trên:**
> 1. Phép **$\times$** bên trong ngoặc $\big(A_{mt, kt} \times B_{kt, nt}\big)$ là **phép nhân hai ma trận con $16 \times 16$** (tức đan 16 đường ngang với 16 đường dọc trên mảng Systolic) để tạo ra một ma trận tích trung gian $T_{kt}$ kích thước $16 \times 16$ (gồm 256 số).
> 2. Phép **$\sum$** bên ngoài ($T_0 + T_1 + \dots + T_{K_T-1}$) là **phép cộng hai ma trận $16 \times 16$ theo từng vị trí tương ứng** (ô $(r, c)$ của $T_0$ cộng với đúng ô $(r, c)$ của $T_1$...).

---

### 2.4. Xử lý khi $M, K, N$ lẻ (không chia hết cho 16)

Nếu một chiều không chia hết cho 16 (ví dụ $N = 120 = 7 \times 16 + 8$), khối cuối cùng ở rìa chỉ còn số phần tử thật sự (**kích thước hiệu dụng**) nhỏ hơn 16:

$$m_{\text{eff}}(mt) = \min\!\big(16,\; M - 16 \cdot mt\big), \quad k_{\text{eff}}(kt) = \min\!\big(16,\; K - 16 \cdot kt\big), \quad n_{\text{eff}}(nt) = \min\!\big(16,\; N - 16 \cdot nt\big)$$

Về mặt đại số, việc khối rìa có kích thước $m_{\text{eff}} \times k_{\text{eff}}$ hoàn toàn tương đương với việc **đệm thêm các hàng/cột số `0` (Zero-Padding)** cho đủ khối $16 \times 16$, rồi sau khi nhân xong chỉ lấy đúng vùng hợp lệ $m_{\text{eff}} \times n_{\text{eff}}$ (vì nhân với `0` cộng vào tổng không làm thay đổi giá trị!).

---

### 2.5. Giải thuật Nhân Khối Viết ở Mức Thuật Toán (Trước khi xuống RTL)

```python
M_T = (M + 15) // 16   # Số hàng khối
N_T = (N + 15) // 16   # Số cột khối
K_T = (K + 15) // 16   # Số đoạn khối cộng dồn theo K

for mt in range(M_T):                  # Vòng ngoài: chọn hàng khối mt của A và C
    for nt in range(N_T):              # Vòng giữa : chọn cột khối nt của B và C
        ACC_16x16 = zeros(16, 16)      # Bộ nhớ tạm 256 ô giữ tổng dồn cho khối C[mt, nt]
        for kt in range(K_T):          # Vòng trong: quét từng cặp khối dọc chiều K
            tile_A = extract_16x16_zero_padded(A, mt, kt)
            tile_B = extract_16x16_zero_padded(B, kt, nt)
            T_16x16 = matmul_16x16(tile_A, tile_B)   # Nhân khối con 16x16 (256 giao điểm)
            ACC_16x16 = ACC_16x16 + T_16x16          # Cộng từng vị trí tương ứng (r, c)
        write_valid_subblock(C, mt, nt, requantize(ACC_16x16))
```

---

## 3. Ánh Xạ 1–1 từ Đại Số Khối sang Phần Cứng RTL (`tiny-NPU`)

Khi chuyển giải thuật ở Mục 2.5 xuống phần cứng SystemVerilog trong `rtl/gemm/`, mỗi dòng toán học biến thành một khối mạch cụ thể:

| Thành phần trong Đại số Khối | Khối / Tín hiệu Phần cứng RTL | Trạng thái / Cơ chế thực thi trong RTL |
| :--- | :--- | :--- |
| Kích thước gốc $M, N, K$ | Thanh ghi `r_M, r_N, r_K` trong [gemm_ctrl.sv](rtl/gemm/gemm_ctrl.sv) | Chốt lệnh ở `ST_IDLE` khi `cmd_valid = 1`. |
| $M_T = \lceil M/16 \rceil$, $N_T$, $K_T$ | `m_tiles_r <= (r_M + 15) >> 4` (tương tự `n_tiles_r`, `k_tiles_r`) | Tính trong 1 clock ở `ST_SETUP` (dịch phải `>> 4` thay phép chia 16). |
| Chỉ số khối hiện tại $(mt, nt, kt)$ | Bộ đếm `m_tile_r`, `n_tile_r`, `k_tile_r` | Tăng tuần tự ở `ST_TILE_NEXT` (`kt` trong cùng → `nt` giữa → `mt` ngoài). |
| Kích thước thật khối rìa $(m_{\text{eff}}, n_{\text{eff}}, k_{\text{eff}})$ | Thanh ghi `m_eff, n_eff, k_eff` (5-bit, giá trị `1..16`) | Tính từ phần dư `r_M - m_tile_r*16` ở `ST_TILE_SETUP`. |
| Tọa độ góc trái-trên của khối trong bộ nhớ 1 chiều | `a_tile_base`, `b_tile_base`, `c_tile_base` | Quy đổi mảng 2D trải phẳng (row-major) sang địa chỉ byte `SRAM0` ở `ST_TILE_SETUP`:<br>• `a_tile_base = src0 + (mt*16)*K + kt*16`<br>• `b_tile_base = src1 + (kt*16)*N + nt*16`<br>• `c_tile_base = dst  + (mt*16)*N + nt*16` |
| Trích xuất `tile_A`, `tile_B` | Bộ đệm `buf_a[16][16]`, `buf_b[16][16]` | Đọc tuần tự từng byte từ `SRAM0` ở `ST_LOAD_A` và `ST_LOAD_B`. |
| Phép nhân khối con `matmul_16x16(tile_A, tile_B)` | **[systolic_array.sv](rtl/gemm/systolic_array.sv)** (lưới **256 ô [pe.sv](rtl/gemm/pe.sv)**) | Xóa bộ cộng (`ST_CLEAR`), sau đó đẩy **song song** 16 hàng `A` + 16 cột `B` lệch pha bậc thang ở `ST_STREAM` (tự chèn `0` nếu vượt `m_eff, n_eff, k_eff`). Cả **256 bộ MAC nhân–cộng–dịch đồng thời**! |
| Tổng dồn khối `ACC_16x16 += T_16x16` | **`u_acc_sram`** (`sram_dp` 256 × 32-bit) + bộ cộng 32-bit trong `ST_STORE` | • `kt = 0` (`first_k_tile`): Ghi thẳng `sa_acc` vào `ACC SRAM`.<br>• `0 < kt < K_T-1`: Đọc `ACC SRAM`, cộng với `sa_acc`, ghi đè lại `ACC SRAM`.<br>• `kt = K_T-1` (`last_k_tile`): Đọc `ACC SRAM` + `sa_acc` → gọi `requantize()` → ghi kết quả INT8 ra `SRAM0`! |

```text
  TẦNG NGOÀI (gemm_ctrl.sv - Tuần tự theo từng Khối):
    Quét mt -> nt -> kt, nạp từng khối từ SRAM0, cộng dồn tuần tự từng ô vào ACC SRAM.
         │
         ▼ (Giao 1 cặp khối 16x16 xuống tầng trong)
  TẦNG TRONG (systolic_array.sv - Song song 256 PE):
    16 đường ngang A giao với 16 đường dọc B tại 256 ngã tư PE, nhân-cộng đồng thời mỗi xung clock!
```

---

## 4. Các Ví Dụ Cụ Thể & Bảng Nhân Ma Trận Khối

> Bạn có thể tự sinh bảng phân tích cho bất kỳ kích thước $M, K, N$ nào bằng lệnh:
> ```bash
> python3 python/explain_block_tiling.py -M 32 -K 64 -N 32
> ```

---

### Ví dụ 1 (Chia chẵn hoàn toàn): Nhân `A[32×64] × B[64×32] = C[32×32]`

Giả sử trong `SRAM0`: `BASE_A = 0x0000`, `BASE_B = 0x4000`, `BASE_C = 0x8000` (chế độ INT8 = 1 byte/phần tử).

#### Bước 1: Chia lưới khối $16 \times 16$
- $M = 32 \implies M_T = \lceil 32/16 \rceil = 2$ hàng khối (`mt = 0, 1`).
- $K = 64 \implies K_T = \lceil 64/16 \rceil = 4$ đoạn khối chung (`kt = 0, 1, 2, 3`).
- $N = 32 \implies N_T = \lceil 32/16 \rceil = 2$ cột khối (`nt = 0, 1`).
- Mọi khối đều đầy đặn $16 \times 16$ (`m_eff = 16, k_eff = 16, n_eff = 16`).

```text
       Ma trận A [32×64]                   Ma trận B [64×32]            Ma trận C [32×32]
   (2 hàng khối × 4 cột khối)          (4 hàng khối × 2 cột khối)     (2 hàng × 2 cột khối)
       kt=0   kt=1   kt=2   kt=3              nt=0   nt=1                  nt=0   nt=1
     +------+------+------+------+          +------+------+              +------+------+
mt=0 | A0,0 | A0,1 | A0,2 | A0,3 |     kt=0 | B0,0 | B0,1 |         mt=0 | C0,0 | C0,1 |
     +------+------+------+------+          +------+------+              +------+------+
mt=1 | A1,0 | A1,1 | A1,2 | A1,3 |  ×  kt=1 | B1,0 | B1,1 |    =    mt=1 | C1,0 | C1,1 |
     +------+------+------+------+          +------+------+              +------+------+
                                       kt=2 | B2,0 | B2,1 |
                                            +------+------+
                                       kt=3 | B3,0 | B3,1 |
                                            +------+------+
```

#### Bước 2: Bảng Nhân Ma Trận Khối (Đại số)

| Khối Kết Quả (16×16 = 256 phần tử) | Hàng khối của A × Cột khối của B | Công thức Tổng tích 4 Khối 16×16 dọc chiều $K$ |
| :--- | :---: | :--- |
| **$C_{0,0}$** *(hàng 0..15, cột 0..15)* | Hàng khối `mt=0` × Cột khối `nt=0` | $A_{0,0}B_{0,0} + A_{0,1}B_{1,0} + A_{0,2}B_{2,0} + A_{0,3}B_{3,0}$ |
| **$C_{0,1}$** *(hàng 0..15, cột 16..31)* | Hàng khối `mt=0` × Cột khối `nt=1` | $A_{0,0}B_{0,1} + A_{0,1}B_{1,1} + A_{0,2}B_{2,1} + A_{0,3}B_{3,1}$ |
| **$C_{1,0}$** *(hàng 16..31, cột 0..15)* | Hàng khối `mt=1` × Cột khối `nt=0` | $A_{1,0}B_{0,0} + A_{1,1}B_{1,0} + A_{1,2}B_{2,0} + A_{1,3}B_{3,0}$ |
| **$C_{1,1}$** *(hàng 16..31, cột 16..31)* | Hàng khối `mt=1` × Cột khối `nt=1` | $A_{1,0}B_{0,1} + A_{1,1}B_{1,1} + A_{1,2}B_{2,1} + A_{1,3}B_{3,1}$ |

*(Nhận xét: Tổng cộng mảng Systolic 16×16 chạy đúng $2 \times 2 \times 4 = 16$ lượt. Mỗi khối $A_{mt,kt}$ được dùng lại 2 lần; mỗi khối $B_{kt,nt}$ cũng được dùng lại 2 lần).*

#### Bước 3: Bảng Lịch Trình Thực Thi Phần Cứng (`gemm_ctrl.sv`) cho 16 Lượt Tile

Công thức địa chỉ SRAM0 (thập lục phân):
- `a_tile_base = 0x0000 + mt * 16 * 64 + kt * 16 = 0x0000 + mt * 0x0400 + kt * 0x0010`
- `b_tile_base = 0x4000 + kt * 16 * 32 + nt * 16 = 0x4000 + kt * 0x0200 + nt * 0x0010`
- `c_tile_base = 0x8000 + mt * 16 * 32 + nt * 16 = 0x8000 + mt * 0x0200 + nt * 0x0010`

| Lượt | `(mt, nt, kt)` | Phép nhân trên Mảng 16×16 | `a_tile_base` | `b_tile_base` | Hành động ở `ST_STORE` |
| :---: | :---: | :---: | :---: | :---: | :--- |
| **1** | `(0, 0, 0)` | $T_0 = A_{0,0} \times B_{0,0}$ | `0x0000` | `0x4000` | `first_k_tile`: Ghi mới $T_0 \rightarrow$ **`ACC SRAM`** |
| **2** | `(0, 0, 1)` | $T_1 = A_{0,1} \times B_{1,0}$ | `0x0010` | `0x4200` | Đọc `ACC` + $T_1 \rightarrow$ ghi đè **`ACC SRAM`** |
| **3** | `(0, 0, 2)` | $T_2 = A_{0,2} \times B_{2,0}$ | `0x0020` | `0x4400` | Đọc `ACC` + $T_2 \rightarrow$ ghi đè **`ACC SRAM`** |
| **4** | `(0, 0, 3)` | $T_3 = A_{0,3} \times B_{3,0}$ | `0x0030` | `0x4600` | `last_k_tile`: Đọc `ACC` + $T_3 \rightarrow$ `requantize` $\rightarrow$ **Ghi $C_{0,0}$ ra `SRAM0 @ 0x8000`** |
| **5** | `(0, 1, 0)` | $T_0 = A_{0,0} \times B_{0,1}$ | `0x0000` | `0x4010` | Xóa cũ, ghi mới $T_0 \rightarrow$ **`ACC SRAM`** *(tái sử dụng!)* |
| **6** | `(0, 1, 1)` | $T_1 = A_{0,1} \times B_{1,1}$ | `0x0010` | `0x4210` | Cộng dồn vào **`ACC SRAM`** |
| **7** | `(0, 1, 2)` | $T_2 = A_{0,2} \times B_{2,1}$ | `0x0020` | `0x4410` | Cộng dồn vào **`ACC SRAM`** |
| **8** | `(0, 1, 3)` | $T_3 = A_{0,3} \times B_{3,1}$ | `0x0030` | `0x4610` | `last_k_tile`: **Ghi $C_{0,1}$ ra `SRAM0 @ 0x8010`** |
| **9..12** | `(1, 0, 0..3)` | $\sum A_{1,kt} \times B_{kt,0}$ | `0x0400..0x0430` | `0x4000..0x4600` | Cộng qua `ACC SRAM`, lượt 12 **Ghi $C_{1,0}$ ra `SRAM0 @ 0x8200`** |
| **13..16** | `(1, 1, 0..3)` | $\sum A_{1,kt} \times B_{kt,1}$ | `0x0400..0x0430` | `0x4010..0x4610` | Cộng qua `ACC SRAM`, lượt 16 **Ghi $C_{1,1}$ ra `SRAM0 @ 0x8210`** $\rightarrow$ `ST_DONE`! |

---

### Ví dụ 2 (Chiều $N$ lớn & lẻ): Nhân `A[32×64] × B[64×120] = C[32×120]`

- **Chia khối**:
  - $M = 32 \implies M_T = 2$ (`m_eff = 16, 16`).
  - $K = 64 \implies K_T = 4$ (`k_eff = 16, 16, 16, 16`).
  - $N = 120 = 7 \times 16 + 8 \implies N_T = 8$ cột khối (`nt = 0..6` có **`n_eff = 16`**; riêng cột rìa cuối `nt = 7` chỉ có **`n_eff = 8`**).
- **Bảng Khối Kết Quả $C$ ($2 \times 8 = 16$ khối, tổng $2 \times 8 \times 4 = 64$ lượt chạy mảng 16×16)**:

| Hàng khối \ Cột khối | `nt = 0` *(cột 0..15)* | `nt = 1` *(cột 16..31)* | $\dots$ | `nt = 6` *(cột 96..111)* | `nt = 7` *(cột 112..119 — LẺ!)* |
| :---: | :---: | :---: | :---: | :---: | :---: |
| **`mt = 0`** *(hàng 0..15)* | $C_{0,0}$ `(16×16)`<br>$\sum_{kt=0}^3 A_{0,kt}B_{kt,0}$ | $C_{0,1}$ `(16×16)`<br>$\sum_{kt=0}^3 A_{0,kt}B_{kt,1}$ | $\dots$ | $C_{0,6}$ `(16×16)`<br>$\sum_{kt=0}^3 A_{0,kt}B_{kt,6}$ | **$C_{0,7}$ `(16×8)`**<br>$\sum_{kt=0}^3 A_{0,kt}^{[16\times 16]} B_{kt,7}^{[16\times 8]}$ |
| **`mt = 1`** *(hàng 16..31)* | $C_{1,0}$ `(16×16)`<br>$\sum_{kt=0}^3 A_{1,kt}B_{kt,0}$ | $C_{1,1}$ `(16×16)`<br>$\sum_{kt=0}^3 A_{1,kt}B_{kt,1}$ | $\dots$ | $C_{1,6}$ `(16×16)`<br>$\sum_{kt=0}^3 A_{1,kt}B_{kt,6}$ | **$C_{1,7}$ `(16×8)`**<br>$\sum_{kt=0}^3 A_{1,kt}^{[16\times 16]} B_{kt,7}^{[16\times 8]}$ |

- **Cách phần cứng xử lý cột rìa `nt = 7` (`n_eff = 8`)**:
  1. `ST_LOAD_B` chỉ đọc 8 cột (`col = 0..7`) của $B_{kt,7}$ từ `SRAM0`.
  2. `ST_STREAM` đẩy dữ liệu vào 8 cột đầu của mảng Systolic (`j = 0..7`), còn 8 cột bên phải (`j = 8..15`) tự động nhận `sa_b_row[j] = 0`.
  3. `ST_STORE` chỉ quét `store_col = 0..7` (`8` phần tử mỗi hàng), nên ghi chính xác mảnh $16 \times 8$ vào cuối mỗi hàng của $C$ mà **không bao giờ ghi tràn sang hàng kế tiếp**!

---

### Ví dụ 3 (Lẻ cả 3 chiều $M, K, N$ — Trùng với Case 3 trong Simulation): `A[36×50] × B[50×28] = C[36×28]`

Đây chính là kịch bản **Case 3** trong `vectors/case3/` mà bạn sẽ chạy trên Cadence SimVision:
- $M = 36 = 16 + 16 + 4 \implies M_T = 3$ với `m_eff` lần lượt là **`[16, 16, 4]`**.
- $K = 50 = 16 + 16 + 16 + 2 \implies K_T = 4$ với `k_eff` lần lượt là **`[16, 16, 16, 2]`**.
- $N = 28 = 16 + 12 \implies N_T = 2$ với `n_eff` lần lượt là **`[16, 12]`**.

Lưới kết quả $C_{[36 \times 28]}$ gồm $3 \times 2 = 6$ mảnh với **4 kiểu kích thước khác nhau** ghép khít lại thành $36 \times 28$:

```text
                   nt = 0 (n_eff = 16)         nt = 1 (n_eff = 12)
                +------------------------+--------------------+
mt = 0 (16 hàng)|     C0,0  [16 × 16]    |    C0,1  [16 × 12] |
                +------------------------+--------------------+
mt = 1 (16 hàng)|     C1,0  [16 × 16]    |    C1,1  [16 × 12] |
                +------------------------+--------------------+
mt = 2 ( 4 hàng)|     C2,0  [ 4 × 16]    |    C2,1  [ 4 × 12] |  <-- góc rìa dưới-phải chỉ 4×12!
                +------------------------+--------------------+
```

Mỗi mảnh $C_{mt, nt}$ ở trên đều là tổng của **4 tích khối dọc chiều $K$** (3 khối đầu dày `k_eff = 16` + khối cuối mỏng `k_eff = 2`):

$$C_{mt,\, nt} = \underbrace{A_{mt,0}^{[m_{\text{eff}} \times 16]} B_{0,nt}^{[16 \times n_{\text{eff}}]}}_{kt=0\;(\text{ghi ACC})} + \underbrace{A_{mt,1}^{[m_{\text{eff}} \times 16]} B_{1,nt}^{[16 \times n_{\text{eff}}]}}_{kt=1\;(\text{cộng ACC})} + \underbrace{A_{mt,2}^{[m_{\text{eff}} \times 16]} B_{2,nt}^{[16 \times n_{\text{eff}}]}}_{kt=2\;(\text{cộng ACC})} + \underbrace{A_{mt,3}^{[m_{\text{eff}} \times 2]} B_{3,nt}^{[2 \times n_{\text{eff}}]}}_{kt=3\;(\text{cộng ACC} \rightarrow \text{requant} \rightarrow \text{SRAM0})}$$

Tổng số lượt chạy mảng 16×16 là $3 \times 2 \times 4 = 24$ lượt — bạn có thể quan sát trực tiếp 24 nhịp tăng của `(dbg_m_tile, dbg_n_tile, dbg_k_tile)` trên cửa sổ **SimVision** khi chạy `./run_xcelium.sh gui 3`!
