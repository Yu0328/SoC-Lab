# 期末專案：axicrypt — AXI DMA 影像加解密引擎 + HDMI 即時顯示

| 項目 | 內容 |
|---|---|
| 組員 | 一人一組 |
| 開發板 | E-Elements EGO-XZ7（Zynq-7020，`xc7z020clg484-1`） |
| 板上系統 | 課堂 Debian SD 卡（ADI Linux `4.0.0`） |
| 工具 | Vivado／SDK 2018.2、Icarus Verilog、WSL + ARM gcc 8.3、Python 3（Pillow） |
| Demo 影片 | （待補） |

在 PL 裡做一顆**自己會去 DDR 搬資料的加密引擎**。CPU 只要告訴它「資料在哪、多大、用哪把 key」，IP 就用 **AXI4 Master** 以 burst 把資料讀進來、跟亂數 XOR、寫回原位置，做完發中斷。PL 裡還有一個自己寫的 **HDMI 顯示控制器**（第二個 AXI4 Master），一直從同一塊 DDR 讀畫面送到螢幕。所以**按一下板子的按鈕，螢幕上的圖當場變成雜訊；再按一下就變回來**。

![加解密結果：原圖、加密、用正確 key 解密、用錯的 key 解密](build/crypt/result.png)

<!-- HDMI 螢幕照片：放 docs/hdmi_demo.jpg -->

**結果**（上板實測，320×240 彩色圖 = 300 KB）

| | 硬體（本 IP） | CPU（ARM Cortex-A9 667 MHz） | 硬體 / CPU |
|---|---|---|---|
| XTEA-CTR 加解密一張圖 | **519 µs（592 MB/s）** | 32.4 ms（9.5 MB/s） | **62.5 倍** |
| LFSR 加解密一張圖（對照組） | **518 µs（593 MB/s）** | 1.19 ms（258 MB/s） | **2.3 倍** |

每次加解密，app 都會用 CPU 再算一次並逐 byte 比對，結果全部相同。

> 舊版的完整技術文件（分析、driver 內部、開發歷程、遇到的問題）在 [`README_old.md`](README_old.md)。

---

## 課程要求對照

| 要求（白板 11/26） | 本專案 | 位置 |
|---|---|---|
| ① AXI wrapper（Master／Slave） | **AXI4-Lite Slave**：控制暫存器（經 M_AXI_GP0）；**兩個 AXI4 Master**：加密 DMA（讀＋寫，經 S_AXI_HP0）、HDMI 顯示（只讀，經 S_AXI_HP1） | §2 |
| ② RTL modules | 加密 DMA（讀寫重疊）、XTEA 64 級 pipeline、LFSR、HDMI 掃描與行緩衝 | `rtl/`、§2 |
| ③ Linux driver | char device `/dev/axicrypt`：read／write／ioctl、ISR、1 MB DMA buffer、ADV7511 的 I2C 設定 | `sw/axicrypt_drv.c` |
| ④ PPA（memory access） | burst 長度、同時進行的 burst 數對頻寬的影響；硬體 vs CPU；面積、功耗 | §5 |
| ⑤ 技術文件 | 本文件：規格 → 架構 → 操作 → 驗證 → PPA | — |

---

## 1. 規格

### 1.1 功能

| # | 功能 |
|---|---|
| F1 | IP 從 DDR 讀一段資料（AXI4 burst，64-bit），跟亂數 XOR 後**寫回原位置**；讀和寫同時進行 |
| F2 | 兩種亂數：**XTEA-CTR**（128-bit key，真正的加密演算法）、**LFSR**（32-bit，對照組，見 §1.6）。同一把 key 再做一次就還原 |
| F3 | 做完發中斷（GIC 61），CPU 可以讀到這次花了幾個 clock |
| F4 | HDMI 顯示控制器：從 DDR 讀 320×240 彩色畫面，放大 2 倍輸出 640×480@60 |
| F5 | 板子操作：按鈕加解密、指撥開關選 key、LED 顯示狀態（§3.3） |
| F6 | 每次加解密 app 都會用 CPU 再算一次，比對結果和時間 |

### 1.2 效能

| 項目 | 規格 |
|---|---|
| 時脈 | 100 MHz（FCLK0） |
| 資料寬度 | 64-bit，跟 HP port 一樣寬，不需要寬度轉換 |
| 理論上限 | 讀、寫通道各 800 MB/s（100 MHz × 8 byte），可以同時進行 |
| 目標 | XTEA 跟 LFSR 一樣快（運算不能是瓶頸），而且比 CPU 快 |
| 亂數 | 每個 clock 產生一個 64-bit 亂數（XTEA 64 級 pipeline） |
| HDMI | 640×480@60，像素時脈 25 MHz（100 MHz ÷ 4） |

### 1.3 AXI 介面

| | AXI4-Lite Slave | AXI4 Master（加密） | AXI4 Master（顯示） |
|---|---|---|---|
| 接到 | M_AXI_GP0 | S_AXI_HP0 | S_AXI_HP1 |
| 位址 | `0x43C0_0000`～`0x43C0_007F` | DMA buffer | 畫面記憶體 |
| 資料寬度 | 32 | 64 | 64 |
| burst | 單筆 | INCR 2／4／8／16 拍（可設定） | INCR 16 拍 |
| 同時進行 | 1 | 最多 MAXOUT 個讀取 burst（1～4） | — |
| 對齊 | 4 byte | 128 byte，不會跨 4 KB 邊界 | 128 byte |

### 1.4 暫存器（基底 `0x43C0_0000`）

| Offset | 名稱 | 存取 | 說明 |
|---|---|---|---|
| `0x00` | CTRL | W | bit0 START（忙的時候寫入無效） |
| `0x04` | STATUS | R／W1C | bit0 BUSY；bit1 DONE（寫 1 清除） |
| `0x08` | IER | RW | bit0 中斷開關，`irq = IER & DONE` |
| `0x0C` | ADDR | RW | 資料的實體位址（128 byte 對齊） |
| `0x10` | NUM | RW | 資料量，單位 8 byte |
| `0x14` | BURST | RW | 每個 burst 幾拍：2／4／8／16 |
| `0x18` | MAXOUT | RW | 最多幾個讀取 burst 同時進行：1～4 |
| `0x1C` | GAP | RW | 每送一個讀取要求後停幾個 clock（慢動作用） |
| `0x20` | MODE | RW | 0 = LFSR、1 = XTEA-CTR |
| `0x24`～`0x30` | KEY0～3 | RW | 128-bit key（LFSR 只用 KEY0） |
| `0x34` | CYCLES | R | 上一次花了幾個 clock |
| `0x38` | LED | RW | LED7～0 |
| `0x3C` | IO | R | [4:0] 按鈕 {C,R,L,D,U}、[15:8] SW7～0 |
| `0x40` | FB | RW | HDMI 畫面記憶體的實體位址 |
| `0x44` | DISP | RW | bit0 顯示開關；bit1、bit2 調整 Y／C、Cb／Cr 順序 |
| `0x48` | I2C | RW | 軟體控制 SCL／SDA，用來設定 ADV7511 |
| `0x4C` | FRAMES | R | HDMI 已送出幾張畫面 |

### 1.5 加解密規則

```
XTEA-CTR：第 i 個 8 byte 跟 XTEA_k(i, 0) XOR（標準 XTEA 32 輪）
LFSR    ：s = KEY0；每個 32-bit word：w ^= s；s = (s >> 1) ^ (s & 1 ? 0x80200003 : 0)
第 n 把 key（SW3～0 = n）：KEY[j] = n XOR {0x01234567, 0x89ABCDEF, 0xFEDCBA98, 0x76543210}[j]
```

XOR 兩次就會還原，所以加密和解密是同一個動作。

### 1.6 功能詳細說明

#### 整體運作：按一下 BTNC 發生什麼事

1. **圖片放在 DDR**：app 把一張 320×240 的彩色圖寫進 driver 的 DMA buffer。
2. **HDMI 一直顯示這塊記憶體**：顯示控制器每秒讀 60 次同一塊 DDR 送到螢幕，記憶體裡是什麼，螢幕上就是什麼。
3. **CPU 只下指令**：app 讀到按鈕和 SW3～0，算出 key；driver 把「位址、大小、模式、key」寫進 IP 的暫存器，按下 start，CPU 就去睡覺。
4. **IP 自己搬資料**：加密 DMA 從 DDR 讀資料，每 8 byte 跟亂數 XOR，寫回原位置；讀和寫同時進行。
5. **做完發中斷**：ISR 叫醒 CPU，這時螢幕上的圖已經變成雜訊。
6. **CPU 驗算**：app 用 CPU 再算一次同樣的加密，逐 byte 比對，印出兩邊的時間和「和 CPU 相同」。

再按一次就解密，螢幕變回原圖。

#### XOR 串流加密

先產生一串看起來很亂的數字（金鑰流），再跟資料逐位元 XOR：

```
加密：密文 = 原文 XOR 金鑰流
解密：原文 = 密文 XOR 金鑰流      （A ^ K ^ K = A）
```

- 加密和解密是**同一個動作**，硬體只要做一種。
- 用**錯的 key** 解密，等於又 XOR 了另一串亂數，結果還是雜訊。
- 安全性完全取決於金鑰流怎麼產生，本專案做了兩種：XTEA-CTR 和 LFSR。

#### XTEA-CTR（BTNC）：真正的加密

- **XTEA** 是標準的區塊加密演算法：輸入 64-bit 資料和 128-bit key，經過 32 輪的加法、移位、XOR，輸出 64-bit。沒有 key 就推不回去。
- **CTR（計數器）模式**：不直接加密圖片，而是加密計數器。第 i 個 8 byte 的金鑰流 = `XTEA_key(i)`。
- **為什麼適合硬體**：每段金鑰流只跟編號 i 有關，跟圖片內容無關，可以事先、平行地算。硬體把 32 輪展開成 **64 級 pipeline**，每個 clock 送一個 i 進去，就有一個 64-bit 亂數出來，速度跟搬資料一樣快。
- CPU 每 8 byte 都要依序跑 32 輪，所以硬體快 **62 倍**。

#### 為什麼選 XTEA

| 原因 | 說明 |
|---|---|
| 區塊大小 = AXI 資料寬度 | XTEA 一次處理 64-bit，AXI Master 一個 beat 也是 64-bit（HP port 原生寬度），每讀一個 beat 剛好跟一個 XTEA 輸出 XOR，不用拆開或拼湊 |
| 運算簡單，容易做成 pipeline | 只有加法、移位、XOR，沒有查表；每輪結構相同，每級用哪個 key word 在合成時就固定，不需要 key expansion 電路 |
| 對 CPU 很重 | CPU 每 8 byte 要依序跑 32 輪，只有 9.5 MB/s；硬體每個 clock 出一個結果，才拉得出 62 倍的差距 |
| 標準演算法 | 1997 年發表，有公開的測試向量（`497df3d072612cb5`），用來確認 RTL、Python、CPU 三份實作都正確 |

| 演算法 | 區塊 | 硬體難度 | 為什麼沒選 |
|---|---|---|---|
| **XTEA** | 64-bit | 低：加法、移位、XOR | **本專案採用** |
| AES | 128-bit | 高：S-box、MixColumns、key expansion | 區塊跟 AXI 寬度不合，RTL 和驗證工作量大很多 |
| ChaCha20 | 512-bit | 中：也是加法、移位、XOR | 區塊太大，一次要湊 8 個 beat |
| DES | 64-bit | 中：大量位元置換 | 已經不安全 |
| LFSR | — | 很低 | 不安全，只當對照組 |

本專案的重點是**硬體架構**（DMA 讀寫重疊 + pipeline 讓運算不成為瓶頸）。正式產品會用 AES，但只要把 `rtl/xtea_ks.v` 換成 AES 的 pipeline，DMA、driver、app 都不用改。

#### LFSR（BTNL）：對照組

- **線性回饋移位暫存器**：32-bit 的數每次右移 1 位，移出去的是 1 就 XOR 常數 `0x80200003`，產生一串看起來亂、其實有規律的數。
- **不安全**：它是線性的，知道一小段輸出就能推回整串。
- **放它的目的是對照**：
  - 硬體上，XTEA 每 8 byte 要算 32 輪，LFSR 只要移位一次，**兩個卻一樣快**（593～594 MB/s）。這證明瓶頸在記憶體存取、不在運算，也證明 pipeline 有效。
  - CPU 上，LFSR 很快（260 MB/s），XTEA 很慢（9.5 MB/s），所以硬體對 LFSR 只快 2.3 倍，對 XTEA 快 62.7 倍。
  - 結論：**運算越複雜，做成硬體越划算**。

#### Key（SW3～0）

4 個指撥開關組成 0～15，第 n 把 key 是 `KEY[j] = n XOR {0x01234567, 0x89ABCDEF, 0xFEDCBA98, 0x76543210}[j]`，共 16 把不同的 128-bit key。XTEA 4 個 word 都用到，LFSR 只用 KEY0 當起始值。

#### 慢動作（SW7）

打開後，IP 每送一個讀取要求就停一段時間（GAP 暫存器），螢幕上看得到圖片從上往下一段一段變成雜訊，也就是 DMA 實際搬資料的順序。

#### 限制

- **計數器每次都從 0 開始**：同一把 key 加密兩張圖會用到同一串金鑰流，把兩張密文 XOR 就能消掉金鑰流。實務上要再加每次不同的隨機數（nonce）。
- XTEA 的區塊只有 64-bit，以現在的標準偏小，正式產品會用 AES。本專案的重點是**硬體架構**（DMA + pipeline），演算法換成 AES 架構也一樣。
- 只有加密、**沒有驗證**：密文被改了，解密時不會發現。

---

## 2. 架構

![系統架構](docs/arch.png)

- CPU 透過 **AXI4-Lite Slave** 設定暫存器；**加密 DMA** 和 **HDMI 顯示**是兩個 AXI4 Master，分別走 HP0 和 HP1，所以加密時大量讀寫 DDR，螢幕也不會掉畫面。
- 兩個 Master 讀寫的是**同一塊 DDR**：加密引擎一寫回，下一張畫面就顯示出來。

### 2.1 Vivado Block Design

![Vivado block design](docs/bd.png)

由 `vivado/build_bit.tcl` 產生，不用在 GUI 手動接線：

| 元件 | 作用 |
|---|---|
| `ps7` | CPU、DDR 控制器；開 M_AXI_GP0、S_AXI_HP0、S_AXI_HP1（64-bit）、IRQ_F2P；FCLK0 = 100 MHz |
| `crypt`（`rtl/crypt_ip.v`） | 本專案的 IP |
| `ps7_axi_periph` | GP0 → crypt 的暫存器 |
| `axi_mem_intercon`、`axi_mem_intercon_1` | crypt 的兩個 Master → HP0、HP1 |
| `rst_ps7_100M` | reset 同步 |

### 2.2 RTL 模組

| 檔案 | 內容 |
|---|---|
| `rtl/crypt_ip.v` | 頂層：AXI4-Lite Slave 暫存器、中斷、按鈕／開關同步、I2C 腳位 |
| `rtl/crypt_dma.v` | 加密 DMA：讀寫重疊的狀態機、64-beat FIFO、LFSR |
| `rtl/xtea_ks.v` | XTEA-CTR 亂數產生器（64 級 pipeline） |
| `rtl/disp.v` | HDMI 顯示控制器：掃描計數、行緩衝、RGB → YCbCr |

**加密 DMA**：讀和寫同時進行。送出讀取要求前先在 FIFO 預留空位，資料回來一定放得下；MAXOUT 限制同時進行的 burst 數（`burst × maxout ≤ 64`）。

![crypt_dma 內部](docs/dma.png)

**XTEA pipeline**：32 輪 × 2 次 Feistel 展開成 64 級，每個 clock 出一個 64-bit 亂數，所以 XTEA 跟 LFSR 一樣快。

![XTEA 64 級 pipeline](docs/xtea.png)

**HDMI**：兩條行緩衝（BRAM）輪流使用，每條來源線顯示 2 次。板子只把 ADV7511 的 D0～D23 接到 FPGA，所以輸出 YCbCr 4:2:2，再由 ADV7511 內建的 CSC 轉回 RGB。

![HDMI 時序和行緩衝](docs/hdmi.png)

### 2.3 Driver（`sw/axicrypt_drv.c`）

| 項目 | 說明 |
|---|---|
| 裝置 | `/dev/axicrypt`，major 動態分配 |
| `pwrite`／`pread` | 存取 1 MB DMA buffer（`dma_alloc_coherent`，不用自己處理 cache）；最前面 300 KB 也是 HDMI 的畫面記憶體 |
| `ioctl(RUN)` | 檢查參數 → 寫暫存器 → start → 睡到中斷 → 回傳 clock 數 |
| `ioctl(DISP)` | 第一次開顯示時用 I2C 設定 ADV7511 |
| ISR | 確認 DONE → W1C 清除 → 叫醒等待的 ioctl |
| 互斥 | mutex：同一時間只能有一個 process 使用 DMA |

按一下按鈕的流程：

![按一下 BTNC 的流程](docs/seq.png)

---

## 3. 操作

### 3.1 建置（筆電）

```sh
sh sim/run.sh                              # 模擬
sh vivado/build_pl.sh                      # bitstream → build/axicrypt_pl.bin.gz（約 15 分鐘）
wsl bash sw/build_wsl.sh                   # driver + app → build/4.0.0/
python pc/crypt_demo.py prep 照片 --demo    # demo 用的 320×240 圖 → build/crypt/demo.ppm
```

### 3.2 上板

1. 關掉 PuTTY，執行 `powershell -File board\uboot_boot.ps1`，再把板子斷電、上電。腳本會在 U-Boot 停用 SD 卡原本的 HDMI 設計（只改記憶體，不寫 SD 卡）。
2. 執行 `powershell -File board\push.ps1`，把 PL、driver、app、圖片傳到板子的 `/root/axicrypt/`。
3. 在板子上執行：
   ```sh
   cd /root/axicrypt && sh start.sh      # 換 PL → insmod
   ./axicrypt demo demo.ppm              # 開始 demo
   ```

### 3.3 板子操作（demo 模式）

| 操作 | 作用 |
|---|---|
| **BTNC** | XTEA 加密；再按一次解密 |
| **BTNL** | LFSR 加密；再按一次解密 |
| **BTNU** | 換回原圖 |
| **BTND** | 結束 |
| **SW3～0** | 選 key（16 把） |
| **SW7** | 慢動作：看得到 DMA 一批一批往下寫 |
| LED 全亮 | 畫面目前是加密的狀態 |

每按一次，終端機會印出：`XTEA key=3 | IP 519 us | CPU 32418 us | 62.5x | 和 CPU 相同`。

### 3.4 其他指令

```sh
./axicrypt bench          # PPA 量測：12 種 burst／maxout 組合 + CPU，結果逐 byte 比對
./axicrypt disp 1         # 只開 HDMI 顯示
```

---

## 4. 驗證

### 4.1 模擬（`sh sim/run.sh`）

testbench 裡有 AXI 記憶體模型，把 RTL 的輸出跟 Python golden model（`sim/model.py`）逐 beat 比對。

| 項目 | 結果 |
|---|---|
| LFSR、XTEA 加密結果 | 0 mismatch |
| 加密再加密一次 = 原文 | ✅ |
| 4 種 burst × 不同 maxout | 0 mismatch，同時進行的 burst 數不超過 maxout |
| 忙的時候再 start | 被忽略 ✅ |
| HDMI 每個像素、hsync 寬度 | 0 mismatch、96 |
| 結論 | `PASS` |

### 4.2 上板

| 項目 | 預期 | 實際 |
|---|---|---|
| `insmod` | 出現 `/dev/axicrypt` | ✅ `axicrypt: loaded, major=245 minor=0, GIC 61 -> irq 166` |
| bench：12 種組合 | 全部和 CPU 相同 | ✅ `BENCH_OK` |
| HDMI 色條 | 灰階由黑到白，色條顏色正確 | ✅ |
| demo：BTNC（XTEA）加密／解密 | 圖變雜訊／變回原圖，結果和 CPU 相同 | ✅ 全部相同，62.4～63.9 倍 |
| demo：BTNL（LFSR）加密／解密 | 同上；硬體時間跟 XTEA 一樣 | ✅ 全部相同，IP 518 µs、2.2～2.4 倍 |

---

## 5. PPA

### 5.1 Performance：memory access（`./axicrypt bench`，512 KB）

| | IP | CPU | 硬體 / CPU |
|---|---|---|---|
| **XTEA-CTR** | 0.88 ms（594 MB/s） | 55.3 ms（9.5 MB/s） | **62.7 倍** |
| **LFSR** | 0.88 ms（593 MB/s） | 2.01 ms（260 MB/s） | **2.3 倍** |

![PPA：burst 和 maxout 對頻寬的影響](docs/ppa.png)

- **瓶頸在記憶體存取，不在運算**：XTEA 每 8 byte 要算 32 輪，但硬體時間跟 LFSR 一樣。
- **burst 越長越快**：每次 AXI 交易都有固定的延遲，burst 2 → 16，頻寬 140 → 593 MB/s。
- **同時進行越多越快**：延遲互相重疊，burst 16 時 maxout 1 → 4，頻寬 171 → 593 MB/s（3.5 倍）。
- 593 MB/s 是理論上限（800 MB/s）的 74%。

### 5.2 Area 和 Power（Vivado）

Timing：100 MHz 下 **WNS = +1.695 ns**。

| 模組 | LUT | FF | BRAM |
|---|---|---|---|
| 加密 DMA + XTEA pipeline | 4,642 | 4,536 | 0 |
| HDMI 顯示 | 434 | 203 | 1 |
| **整個 PL** | **6,840（12.9%）** | **6,129（5.8%）** | **1（0.7%）** |

IP 的動態功耗 81 mW；晶片總功耗 1.80 W，大部分是 PS 和 DDR。面積主要花在 XTEA 的 64 級 pipeline，這是用面積換速度。

---

## 檔案

```
Final/
├── README.md        本文件
├── README_old.md    舊版完整技術文件
├── rtl/             crypt_ip.v、crypt_dma.v、xtea_ks.v、disp.v
├── sim/             model.py（golden model）、tb.v、run.sh
├── vivado/          build_bit.tcl（block design → bitstream）、build_pl.sh、pins.xdc
├── sw/              axicrypt_drv.c（driver）、axicrypt.c（app）、axicrypt.h、build_wsl.sh
├── pc/              crypt_demo.py（圖片轉檔）
├── board/           start.sh、pl_swap.sh（板子上）；uboot_boot.ps1、push.ps1（筆電）
├── docs/            圖
└── build/           產出：bitstream、driver、app、Vivado 報告
```
