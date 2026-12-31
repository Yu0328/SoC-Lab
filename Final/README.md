# 期末專案：axicrypt — 影像即時加解密加速器

以 FPGA 加速**影像加解密**：IP 自己從 DDR 讀出畫面、加密、寫回原位置，HDMI 螢幕直接顯示同一塊記憶體。
按一下按鈕，螢幕上的圖當場變成雜訊；再按一下就變回來。也可以播放影片，每張畫面先加密再顯示。

| 項目 | 內容 |
|---|---|
| 平台 | E-Elements EGO-XZ7（Zynq-7020，`xc7z020clg484-1`），Linux |
| 工具 | Vivado／SDK 2018.2、Icarus Verilog、WSL + ARM gcc 8.3、Python 3（Pillow） |
| Demo 影片 | [YouTube](https://youtu.be/XbQK7T4QgDs) |

| 成果 | 數值 |
|---|---|
| 加密速度（320 × 240，300 KB，XTEA） | FPGA **0.519 ms**；ARM 32.4 ms（**約 62 倍**） |
| 正確性 | 12 種 burst／maxout 組合，硬體結果和 CPU **逐 byte 相同** |
| 影片即時加密 | FPGA 約 30 fps（不掉格）；ARM 約 20 fps |
| 記憶體頻寬 | 594 MB/s，為理論上限 800 MB/s 的 74 % |
| 資源（整個 PL） | LUT 12.9 %、FF 5.8 %、BRAM 0.7 %；100 MHz 下 WNS +1.695 ns |

![加解密結果：原圖、加密、用正確 key 解密、用錯的 key 解密](build/crypt/result.png)

板子實際輸出，由左到右：原圖、加密、用正確的 key 解密、用錯的 key 解密（這張是用 LFSR 模式做的）。

**目錄**：[1 規格](#1-規格specifications)｜[2 分析](#2-分析analysis)｜[3 設計](#3-設計design)｜[4 程式碼](#4-程式碼code)｜[5 驗證](#5-驗證verification)

### Demo 影片

[![Demo 影片：左邊是板子和螢幕實拍，右邊同步顯示按鈕、開關、LED](docs/demo_cover.jpg)](https://youtu.be/XbQK7T4QgDs)

| 時間 | 操作 | 畫面 |
|---|---|---|
| [0:05](https://youtu.be/XbQK7T4QgDs?t=5) | key 1，按 BTNC 兩次 | 圖片變成雜訊，再還原 |
| [0:19](https://youtu.be/XbQK7T4QgDs?t=19) | key 1 加密，換 key 3 解密，再換回 key 1 | key 3 解不開，換回 key 1 才還原 |
| [0:43](https://youtu.be/XbQK7T4QgDs?t=43) | 打開 SW7，按 BTNC | 慢動作，雜訊由上往下掃 |
| [1:00](https://youtu.be/XbQK7T4QgDs?t=60) | 影片：BTNC 用硬體、BTNL 用 CPU | 約 30 fps 對約 20 fps |
| [1:14](https://youtu.be/XbQK7T4QgDs?t=74) | 影片：打開 SW6（nonce） | 每張畫面換一串亂數，硬體仍約 30 fps |

### 名詞

| 名詞 | 說明 |
|---|---|
| 金鑰流 | 由 key 算出來的一長串亂數，跟資料 XOR 就是加密，再 XOR 一次就是解密 |
| XTEA | 標準的區塊加密演算法：64-bit 資料、128-bit key、32 輪 |
| CTR 模式 | 不直接加密資料，而是加密編號 0、1、2……，得到的結果當作金鑰流 |
| LFSR | 線性回饋移位暫存器，很簡單的亂數產生器；不安全，本專案只當對照組 |
| nonce | 每次加密都不同的數字，讓同一把 key 不會產生重複的金鑰流 |
| beat、burst | 匯流排上一個 clock 傳的一筆資料（64 bit）；一次要求連續傳的多個 beat |
| maxout | 最多幾個 burst 同時在處理中：從送出讀取要求開始算，到寫回完成為止 |
| golden model | 用 Python 寫的標準答案，RTL 的輸出要和它完全相同 |
| 雙緩衝 | 兩塊畫面記憶體輪流使用：一塊給螢幕顯示，另一塊在背後加密 |

### 課程要求對照

| 要求 | 本專案 | 位置 |
|---|---|---|
| ① AXI wrapper（Master／Slave） | 一個 AXI4-Lite Slave；兩個 AXI4 Master（加密 DMA、HDMI 顯示） | [1.3](#13-介面)、[3.1](#31-方塊圖) |
| ② RTL modules | `crypt_ip`、`crypt_dma`、`xtea_ks`、`disp` | [3.1](#31-方塊圖)、[`rtl/`](rtl/) |
| ③ Linux driver | `/dev/axicrypt`：read／write／ioctl、中斷、DMA buffer | [3.6](#36-軟體介面) |
| ④ PPA（memory access） | burst 長度和 maxout 對頻寬的影響、面積、功耗 | [5.4](#54-功耗效能面積ppa) |
| ⑤ 技術文件 | 規格、分析、設計、程式碼、驗證 | 本文件 |

---

## 1. 規格（Specifications）

### 1.1 問題定義

影片每秒 30 張，每張只有 33.3 ms 可以用。用 CPU 做 XTEA 加密，一張 320 × 240 的畫面就要 32.4 ms，時間幾乎用光。
加密的工作是「每筆資料都做一樣的運算」，適合做成硬體，所以**加密（含搬資料）是本專案的加速對象**。

### 1.2 功能與效能規格

| 編號 | 項目 | 規格 |
|---|---|---|
| F1 | 加解密 DMA | 從 DDR 讀一段資料，跟金鑰流 XOR 後寫回原位置；讀和寫同時進行 |
| F2 | 兩種金鑰流 | XTEA-CTR（128-bit key）、LFSR（32-bit，對照組）；同一把 key 再做一次就還原 |
| F3 | 中斷與計時 | 做完發中斷，CPU 可以讀到花了幾個 clock |
| F4 | HDMI 顯示 | 從 DDR 讀 320 × 240 彩色畫面，放大 2 倍輸出 640 × 480 @ 60 Hz |
| F5 | 板子操作 | 按鈕加解密、指撥開關選 key、LED 顯示狀態 |
| F6 | 自動比對 | 圖片模式每次加解密，都用 CPU 再算一次，比對結果和時間 |
| F7 | 影片即時加密 | 每張先加密再顯示；可切換不加密／硬體 XTEA／CPU XTEA，畫面左上角顯示模式和 fps |
| F8 | 影片 nonce | 每張畫面用不同的金鑰流，從雜訊看不出動作 |
| P1 | 正確性 | 硬體、CPU、golden model 三者的結果完全相同 |
| P2 | 時脈 | 100 MHz，WNS ≥ 0 |
| P3 | 運算不是瓶頸 | XTEA 的處理速度和 LFSR 相同；每個 clock 產生一個 64-bit 亂數 |
| P4 | 加速 | 比 CPU 快 |
| P5 | 即時性 | 影片 30 fps：硬體模式每張 ≤ 33.3 ms |
| P6 | 資料大小 | 一次最多 1 MB；起點對齊 128 byte，長度是一個 burst 的倍數 |

### 1.3 介面

| 介面 | 規格 |
|---|---|
| AXI4-Lite Slave | 32 bit，經 M_AXI_GP0，位址 `0x43C0_0000`～`0x43C0_007F` |
| AXI4 Master（加密 DMA） | 64 bit，經 S_AXI_HP0；INCR burst 2／4／8／16 拍，不跨 4 KB 邊界 |
| AXI4 Master（HDMI 顯示） | 64 bit，經 S_AXI_HP1，只讀；INCR burst 16 拍 |
| 中斷 | 高準位觸發，IRQ_F2P[0]（GIC ID 61） |
| HDMI | YCbCr 4:2:2 + HSYNC／VSYNC → ADV7511；像素時脈 25 MHz |
| 板子 | 5 個按鈕、8 個指撥開關、8 個 LED；I2C 用來設定 ADV7511 |

### 1.4 驗證計畫（test script）

| 編號 | 測什麼 | 怎麼測 | 通過條件 |
|---|---|---|---|
| T1 | XTEA 演算法 | `sim/model.py` | 符合標準測試向量 `497df3d072612cb5` |
| T2 | RTL 加解密 | `sim/run.sh` | 和 golden model 逐 beat 相同；再做一次還原；前後的資料沒被動到 |
| T3 | AXI 規則 | 同上，記憶體模型隨機延遲 | burst ≤ 16 拍、不跨 4 KB、不超出範圍、wlast 正確、同時處理的 burst ≤ maxout |
| T4 | FIFO 不溢位 | 同上，maxout 設 7、寫入故意變慢 | 結果仍然正確 |
| T5 | 控制 | 同上，忙的時候再 start；清中斷 | 重複的 start 被忽略；清除後 irq 回到 0 |
| T6 | HDMI 輸出 | 同上，逐像素比對 | 每個像素正確、hsync 寬 96 |
| T7 | CPU 版本 | `sim/cpu_check.c` | 和 golden model 完全相同 |
| T8 | 上板：硬體對 CPU | `./axicrypt bench` | 12 種組合都是 `ok` |
| T9 | 上板：圖片模式 | 按鈕、開關 | 加密變雜訊、解密還原、key 錯解不開 |
| T10 | 上板：影片模式 | 切換硬體／CPU、SW6 | 硬體約 30 fps；開 nonce 後雜訊每張都變 |

### 1.5 限制

- 計數器每次都從 0 開始，同一把 key 加密兩張圖會用到同一串金鑰流。影片可以打開 SW6 解決，圖片模式還沒有 nonce。
- 影片的 nonce 是把畫面編號 XOR 進 KEY0，只用來示範效果；標準做法是把 nonce 放進計數器。
- 影片會先全部解碼放在記憶體，只適合短片（demo 是 120 張）；播放時不會逐張和 CPU 比對。

---

## 2. 分析（Analysis）

### 2.1 運算量與軟硬體分工

XTEA 每 8 byte 要做 32 輪，約 480 次加法、移位和 XOR。一張 300 KB 的畫面有 38,400 個 8 byte，
所以要約 **1,840 萬次**運算，30 fps 就是每秒約 **5.5 億次**。

**Profiling**（上板實測，一張 300 KB 的畫面）

| 工作 | ARM 667 MHz | FPGA 100 MHz | FPGA／ARM |
|---|---|---|---|
| XTEA-CTR | 32.4 ms（每 8 byte 約 563 clk） | **0.519 ms**（每 8 byte 約 1.35 clk） | **62.5 倍** |
| LFSR（對照組） | 1.19 ms（每 8 byte 約 21 clk） | **0.518 ms**（每 8 byte 約 1.35 clk） | **2.3 倍** |
| XTEA 佔 33.3 ms 的比例 | 97 % | 1.6 % | |

ARM 上兩種演算法差 27 倍，FPGA 上卻一樣快。這表示硬體的瓶頸**不在運算，在記憶體存取**，所以 PPA 的重點放在 burst 和 maxout。

**軟硬體分工**

| 步驟 | 執行者 | 理由 |
|---|---|---|
| 產生金鑰流、XOR | **FPGA**（`xtea_ks`、`crypt_dma`） | 每筆資料都做、規則固定，可以做成 pipeline |
| 搬資料 | **FPGA**（`crypt_dma`） | CPU 一筆一筆搬會卡住速度；IP 自己當 AXI Master，CPU 等待時可以睡覺 |
| HDMI 輸出 | **FPGA**（`disp`） | 每秒 60 張，時序要準到每個像素，不能中斷 |
| 讀圖檔、解碼影片 | ARM | 流程複雜，只在開始時做一次 |
| 按鈕、選 key、畫 fps | ARM | 判斷多、運算少，常常要調整 |
| 設定 ADV7511 | ARM（driver） | 只在第一次開顯示時做一次 |

### 2.2 Breakdown

![Breakdown：系統拆成五個方塊和各自的工作](docs/breakdown.png)

| 功能 | 硬體 | 軟體 |
|---|---|---|
| F1 加解密 DMA | 加密 DMA | Driver：設定位址、長度，發 start |
| F2 兩種金鑰流 | 加密 DMA（`xtea_ks`、LFSR） | App：選模式、算出 key |
| F3 中斷與計時 | 加密 DMA：計時、發 done；Slave：產生中斷 | Driver：ISR、讀 CYCLES |
| F4 HDMI 顯示 | HDMI 顯示 | Driver：用 I2C 設定 ADV7511 |
| F5 板子操作 | Slave：同步按鈕和開關 | App：判斷按了什麼、設定 LED |
| F6 自動比對 | — | App |
| F7 影片即時加密 | 加密 DMA、HDMI 顯示 | App：解碼、控制速度、畫 fps；Driver：切換畫面位置 |
| F8 影片 nonce | — | App：每張畫面改 KEY0 |

### 2.3 演算法

#### XOR 串流加密

先產生一串看起來很亂的數字（金鑰流），再跟資料逐位元 XOR：

```
加密：密文 = 原文 XOR 金鑰流
解密：原文 = 密文 XOR 金鑰流      （A XOR K XOR K = A）
```

- 加密和解密是**同一個動作**，硬體只要做一種。
- 用**錯的 key** 解密，等於又 XOR 了另一串亂數，結果還是雜訊。
- 安全性取決於金鑰流怎麼產生。本專案做了兩種：XTEA-CTR 和 LFSR。

用 XTEA-CTR 加密兩個像素的例子：

| 步驟 | 計算 | 例子（key 1） |
|---|---|---|
| 1. 算出 key | 第 n 把 key：KEY[j] = n XOR 固定常數[j]；n 由 SW3～0 選，共 16 把 | n = 1 → KEY0 = `0x01234566` |
| 2. 產生金鑰流 | 第 i 格 = XTEA(key, i) | i = 0 → `58CE671C 2EB78C01` |
| 3. 加密 | 第 i 個 8 byte（兩個像素）XOR 第 i 格 | 紅 `00FF0000`、黃 `00FFFF00` → `5831671C`、`2E487301` |
| 4. 解密 | 再 XOR 一次同樣的金鑰流 | → `00FF0000`、`00FFFF00`，還原 |
| 用錯 key（key 3） | 金鑰流不同，XOR 後還是亂的 | → `252B0A05`、`0154BBD0` |

固定常數是 `0x01234567`、`0x89ABCDEF`、`0xFEDCBA98`、`0x76543210`。XTEA 四個 word 都用到，LFSR 只用 KEY0。

#### XTEA-CTR（BTNC）：真正的加密

- **XTEA** 是標準的區塊加密演算法：輸入 64-bit 資料和 128-bit key，經過 32 輪的加法、移位、XOR，輸出 64 bit。沒有 key 就推不回去。
- **CTR（計數器）模式**：不直接加密圖片，而是加密編號 0、1、2……，把結果當作金鑰流。
- **為什麼適合硬體**：每一格金鑰流只跟編號 i 有關，跟圖片內容無關，所以可以事先、平行地算。硬體把 32 輪展開成 **64 級 pipeline**，每個 clock 送一個 i 進去，就有一個 64-bit 亂數出來。
- CPU 每 8 byte 都要依序跑完 32 輪，所以硬體快約 **62 倍**。

CTR 模式的公式（P 是原文、C 是密文）：

$$
C_i = P_i \oplus \mathrm{XTEA}_K(i), \qquad P_i = C_i \oplus \mathrm{XTEA}_K(i)
$$

XTEA 把 64 bit 分成 $v_0$ 和 $v_1$ 兩半（CTR 模式時 $v_0 = i$ 而 $v_1 = 0$ ），重複 32 輪，每輪先後更新這兩半。常數 $\delta$ = `0x9E3779B9`，s 從 0 開始：

$$
v_0 \leftarrow v_0 + \Big(\big((v_1 \ll 4) \oplus (v_1 \gg 5)\big) + v_1\Big) \oplus \big(s + K[s \bmod 4]\big), \qquad s \leftarrow s + \delta
$$

$$
v_1 \leftarrow v_1 + \Big(\big((v_0 \ll 4) \oplus (v_0 \gg 5)\big) + v_0\Big) \oplus \big(s + K[(s \gg 11) \bmod 4]\big)
$$

每一輪的 s 和用到哪一段 key 都是固定的，合成時就能決定，所以不需要額外的 key expansion 電路。

#### LFSR（BTNL）：對照組

- **線性回饋移位暫存器**：一個 32-bit 的數每次右移 1 位，移出去的是 1 就 XOR 常數 `0x80200003`，產生一串看起來亂、其實有規律的數。
- **不安全**：它是線性的，知道一小段輸出就能推回整串。
- **放它的目的是對照**：
  - 硬體上，XTEA 每 8 byte 要算 32 輪，LFSR 只要移位兩次，**兩個卻一樣快**（594、593 MB/s）。這表示瓶頸在記憶體存取，不在運算。
  - CPU 上，LFSR 很快（260 MB/s），XTEA 很慢（9.5 MB/s），所以硬體對 LFSR 只快 2.3 倍，對 XTEA 快 62.7 倍。
  - 結論：**運算越複雜，做成硬體越划算**。

起始值是 KEY0，每 4 byte 走一步，走一步之前的 s 就是亂數：

$$
s \leftarrow (s \gg 1) \oplus \big(s \bmod 2 = 1\ ?\ \mathtt{0x80200003} : 0\big)
$$

#### 為什麼選 XTEA

| 原因 | 說明 |
|---|---|
| 區塊大小 = AXI 資料寬度 | 兩者都是 64 bit，每讀一個 beat 剛好跟一個 XTEA 輸出 XOR，不用拆開或拼湊 |
| 容易做成 pipeline | 只有加法、移位、XOR，不用查表，每輪的結構都相同 |
| 對 CPU 很重 | CPU 只有 9.5 MB/s，才看得出硬體加速的效果 |
| 標準演算法 | 有公開的測試向量（`497df3d072612cb5`），可以確認實作正確 |

| 演算法 | 區塊 | 硬體難度 | 評估 |
|---|---|---|---|
| **XTEA** | 64 bit | 低：加法、移位、XOR | **本專案採用** |
| AES | 128 bit | 高：S-box、MixColumns、key expansion | 寬度不合，RTL 和驗證的工作量大很多 |
| ChaCha20 | 512 bit | 中：也是加法、移位、XOR | 一次要湊 8 個 beat |
| DES | 64 bit | 中：大量位元置換 | 已經不安全 |
| LFSR | — | 很低 | 不安全，只當對照組 |

### 2.4 為什麼影片需要 nonce

CTR 的編號每張都從 0 開始，key 不變的話，每張畫面都用同一串金鑰流。背景沒動的地方，加密後的雜訊也不會動，只有狗在動的地方會變，所以看得出動作。
打開 SW6 後，每張畫面的 KEY0 都 XOR 一個遞增的編號，整張雜訊每次都不同。

| 背景不動處，相鄰兩格的相關係數（越接近 0 越好） | 硬體 XTEA |
|---|---|
| 關閉 nonce | 0.95 |
| 打開 nonce | 0.20 |

由 demo 的原始錄影量測。

---

## 3. 設計（Design）

### 3.1 方塊圖

CPU 只透過 GP0 寫設定；加密 DMA 走 HP0、HDMI 顯示走 HP1，兩者讀寫**同一塊 DDR**，所以加密引擎一寫回，螢幕就看得到。

![系統架構](docs/arch.png)

加密 DMA 內部：送出讀取要求之前，先在 FIFO 預留空位，所以資料回來一定放得下，不會溢位。

![crypt_dma 內部](docs/dma.png)

<details>
<summary>XTEA pipeline、HDMI 行緩衝、Vivado Block Design</summary>

![XTEA 64 級 pipeline](docs/xtea.png)

![HDMI 時序和行緩衝](docs/hdmi.png)

![Vivado block design](docs/bd.png)

Block design 由 `vivado/build_bit.tcl` 產生。`crypt` 是本專案的 IP，其餘是 Xilinx IP（PS7、AXI Interconnect、reset）。

</details>

**硬體模組 API**

| 模組 | Input | Output | 使用方式 | 做法 |
|---|---|---|---|---|
| [`crypt_ip`](rtl/crypt_ip.v) | AXI4-Lite、按鈕、開關 | 兩個 AXI4 Master、irq、HDMI、LED、I2C | 寫設定 → START → 等 irq → 寫 1 清除 DONE | 頂層：暫存器、中斷、按鈕開關同步 |
| [`crypt_dma`](rtl/crypt_dma.v) | `start`、`base`、`num`、`burst`、`maxout`、`gap`、`mode`、`key` | AXI4 Master（讀＋寫）、`busy`、`done`、`cycles` | `start` 拉高 1 clk；忙的時候 start 無效 | 讀取端、FIFO（64 × 64 bit）、寫回端各自獨立 |
| [`xtea_ks`](rtl/xtea_ks.v) | `clear`、`key`、`take` | `valid`、`ks`（64 bit） | 用掉一個亂數就拉高 `take`；沒人拿就整條停住 | 64 級 pipeline，第一個亂數 66 clk，之後每 clk 一個 |
| [`disp`](rtl/disp.v) | `en`、`fb`（畫面位址）、`order` | AXI4 Master（只讀）、像素、HSYNC／VSYNC、`frames` | `en` = 1 就一直掃描；`fb` 改了，下一條線就用新的位址 | 兩條行緩衝輪流，RGB → YCbCr 4:2:2 |

板子只把 ADV7511 的 D0～D23 接到 FPGA，所以改送 YCbCr 4:2:2，再由 ADV7511 內建的電路轉回 RGB。

### 3.2 FSM

`crypt_dma` 有三個同時運作的小狀態機。讀取端不用等寫回端做完，這就是讀寫能重疊的原因。

![crypt_dma 的狀態機](docs/fsm.png)

| 狀態機 | 開始的條件 | 結束的條件 |
|---|---|---|
| ① 整體 `busy` | 寫 START，而且 NUM ≠ 0 | 收到最後一個 burst 的 B 回應，發出 done → 中斷 |
| ② 讀取位址 `arvalid` | 還有 burst 沒讀、FIFO 空位夠放一個 burst、處理中的 burst < MAXOUT、GAP 數完 | `arready` = 1 |
| ③ 寫回 `wst` | FIFO 裡滿一個 burst，而且上一個 AW 已送出 | 最後一拍 W 被收下 |

<details>
<summary>App 的狀態（圖片模式、影片模式）</summary>

![App 的狀態](docs/fsm_app.png)

</details>

### 3.3 Timespec

**系統**：HDMI 每 16.7 ms 掃描一次，換畫面只能配合掃描。硬體加密只要 0.52 ms，每 2 次掃描換一張（30 fps）；
CPU 加密 32.4 ms，加上搬資料就超過 33.3 ms，只好等到第 3 次掃描（50 ms，20 fps）。

![系統的 Timespec](docs/timespec_sys.png)

影片先在筆電轉成一張張 320 × 240 的 JPEG，app 啟動時一次全部解碼，播放時就不會被解碼拖慢。每張畫面做四件事：

1. 把原始畫面寫進**看不到的那塊**畫面記憶體。
2. 加密：硬體模式由 IP 直接在 DDR 裡加密；CPU 模式先在一般記憶體算完，再寫進去。
3. 加密**之後**才把模式和 fps 畫在左上角，所以畫面是雜訊時字還看得到。
4. 用 `ioctl(FB)` 把 HDMI 切到這一塊，等 HDMI 開始掃描新的一張，舊的那塊才拿來寫下一張。

兩塊輪流使用（**雙緩衝**），螢幕上不會看到加密到一半的畫面。

<details open>
<summary><code>crypt_dma</code> 內部的 Timespec</summary>

讀（R）和寫（W）大部分時間是重疊的：第 2 個 burst 還在讀，第 1 個已經在寫回。
同樣的資料在模擬中，maxout 4 花 518 clk，maxout 1（一個做完才做下一個）要 1,279 clk。

![crypt_dma 的 Timespec](docs/timespec_ip.png)

</details>

### 3.4 AOV

![系統的 AOV](docs/aov_sys.png)

<details open>
<summary><code>crypt_dma</code> 內部的 AOV</summary>

讀資料和產生亂數不互相等待，兩邊都準備好才 XOR。XTEA 的亂數和資料無關，所以可以先算好等資料來。

![crypt_dma 的 AOV](docs/aov_ip.png)

</details>

#### 按一下 BTNC 發生什麼事

1. **圖片放在 DDR**：app 把一張 320 × 240 的彩色圖寫進 driver 的 DMA buffer。
2. **HDMI 一直顯示這塊記憶體**：顯示控制器每秒讀 60 次同一塊 DDR 送到螢幕，記憶體裡是什麼，螢幕上就是什麼。
3. **CPU 只下指令**：app 讀到按鈕和 SW3～0，算出 key；driver 把位址、大小、模式、key 寫進 IP 的暫存器，發出 start，CPU 就去睡覺。
4. **IP 自己搬資料**：加密 DMA 從 DDR 讀資料，每 8 byte 跟亂數 XOR，寫回原位置；讀和寫同時進行。
5. **做完發中斷**：ISR 叫醒 CPU，這時螢幕上的圖已經變成雜訊。
6. **CPU 驗算**：app 用 CPU 再算一次同樣的加密，逐 byte 比對，印出兩邊的時間和結果。

再按一次就解密，螢幕變回原圖。

![按一下 BTNC 的流程](docs/seq.png)

### 3.5 暫存器

基底位址 `0x43C0_0000`：

| 位址 | 名稱 | 存取 | 說明 |
|---|---|---|---|
| `0x00` | CTRL | W | bit 0 START（忙的時候寫入無效） |
| `0x04` | STATUS | R／W1C | bit 0 BUSY；bit 1 DONE（寫 1 清除） |
| `0x08` | IER | R／W | bit 0 中斷開關，`irq = IER & DONE` |
| `0x0C` | ADDR | R／W | 資料的實體位址（128 byte 對齊） |
| `0x10` | NUM | R／W | 資料量，單位 8 byte，必須是 BURST 的倍數 |
| `0x14` | BURST | R／W | 每個 burst 幾拍：2／4／8／16 |
| `0x18` | MAXOUT | R／W | 最多幾個 burst 同時在處理中：1～4 |
| `0x1C` | GAP | R／W | 每送一個讀取要求後停幾個 clock（慢動作用） |
| `0x20` | MODE | R／W | 0 = LFSR、1 = XTEA-CTR |
| `0x24`～`0x30` | KEY0～3 | R／W | 128-bit key（LFSR 只用 KEY0） |
| `0x34` | CYCLES | R | 上一次花了幾個 clock |
| `0x38` | LED | R／W | LED7～0 |
| `0x3C` | IO | R | [4:0] 按鈕 {C,R,L,D,U}、[15:8] SW7～0 |
| `0x40` | FB | R／W | 畫面記憶體的實體位址 |
| `0x44` | DISP | R／W | bit 0 顯示開關；bit 1、2 調整 Y／C、Cb／Cr 順序 |
| `0x48` | I2C | R／W | 軟體控制 SCL／SDA |
| `0x4C` | FRAMES | R | HDMI 已送出幾張畫面 |
| `0x50` | SEG | R／W | 七段手動控制（除錯用，demo 沒有用到） |

### 3.6 軟體介面

**Driver `/dev/axicrypt`**（[`sw/axicrypt_drv.c`](sw/axicrypt_drv.c)）　流程：`open` → `pwrite` 放資料 → `ioctl(RUN)` → `pread` 讀結果。

| API | 說明 |
|---|---|
| `pwrite`／`pread` | 存取 1 MB 的 DMA buffer；最前面 300 KB 同時是畫面記憶體 |
| `ioctl(RUN)` | 檢查參數 → 寫暫存器 → START → 睡到中斷 → 回傳 clock 數。參數錯誤回 `EINVAL`，逾時回 `ETIMEDOUT` |
| `ioctl(FB)` | 切換 HDMI 顯示的位置，影片的雙緩衝用 |
| `ioctl(FRAMES)` | 讀 HDMI 已送出幾張，用來等下一次掃描 |
| `ioctl(DISP)` | 開關顯示；第一次開會用 I2C 設定 ADV7511 |
| `ioctl(GET_IO)`／`ioctl(SET_LED)` | 讀按鈕和開關；設定 LED |

中斷處理：確認 DONE → 寫 1 清除 → 叫醒等待的 `ioctl`。同一時間只能有一個 process 使用 DMA（mutex）。

**App**（[`sw/axicrypt.c`](sw/axicrypt.c)）

| 函式 | 做什麼 |
|---|---|
| `key_expand` | 由 SW3～0 的數字算出 128-bit key |
| `hw_run`／`cpu_run` | 用硬體加密一段；用 CPU 加密一段 |
| `demo` | 圖片模式：看按鈕 → 硬體加密 → CPU 加密 → 比對 → 設 LED |
| `video` | 影片模式：寫進看不到的那塊 → 加密 → 畫 fps → 切換顯示 → 等下一次掃描 |
| `bench` | 12 種 burst／maxout 組合的效能量測和比對 |

---

## 4. 程式碼（Code）

| 資料夾 | 內容 |
|---|---|
| [`rtl/`](rtl/) | Verilog：`crypt_ip`、`crypt_dma`、`xtea_ks`、`disp` |
| [`sim/`](sim/) | golden model（`model.py`）、testbench（`tb.v`）、CPU 版本檢查（`cpu_check.c`） |
| [`vivado/`](vivado/) | block design 與 bitstream 的腳本、腳位 `pins.xdc` |
| [`sw/`](sw/) | Linux driver、app；`stb_image.h` 是第三方的 JPEG 解碼 |
| [`pc/`](pc/) | 圖片、影片轉檔 |
| [`board/`](board/) | 上板腳本：開機設定、傳檔、換 PL、開機自動執行 |
| [`build/`](build/) | 產出：bitstream、driver、app、Vivado 報告 |
| [`docs/`](docs/) | 圖，由 `figs.py` 產生 |

**建置（筆電）**

```sh
sh sim/run.sh                              # 模擬
sh vivado/build_pl.sh                      # bitstream（約 15 分鐘）
wsl bash sw/build_wsl.sh                   # driver + app；要先用 HW4 的 setup_wsl_40.sh 準備 kernel source
python pc/crypt_demo.py prep 照片 --demo    # demo 用的 320×240 圖片
sh pc/video_prep.sh 影片.mp4                # 選用：影片 → build/crypt/video.mjpg
```

**上板**（課堂 Debian SD 卡，kernel 4.0.0）

1. 板子開機並登入後，關掉 PuTTY，執行 `powershell -File board\uboot_boot.ps1`。腳本會自動重開機，在 U-Boot 停用 SD 卡原本的 HDMI 設計（不會寫 SD 卡）。中途不要斷電。
2. 執行 `powershell -File board\push.ps1`，把 PL、driver、app、圖片傳到板子的 `/root/axicrypt/`。影片要另外傳。
3. 在板子上執行：
   ```sh
   cd /root/axicrypt && sh start.sh               # 換 PL、載入 driver
   ./axicrypt demo demo.ppm --video video.mjpg    # 開始 demo；沒有影片就拿掉 --video
   ```

**板子操作**

| 操作 | 圖片模式 | 影片模式 |
|---|---|---|
| **BTNC** | XTEA 加密；再按一次解密 | 硬體 XTEA 開／關 |
| **BTNL** | LFSR 加密；再按一次解密 | CPU XTEA 開／關 |
| **BTNU** | 換回原圖 | — |
| **BTNR** | 切到影片 | 切回圖片 |
| **BTND** | 結束 | 結束 |
| **SW3～0** | 選 key（16 把） | 選 key |
| **SW6** | — | nonce |
| **SW7** | 慢動作 | — |
| LED 全亮 | 目前是加密狀態 | 目前是加密狀態 |

圖片模式每按一次，終端機會印出一行結果：`XTEA key=3 | IP 519 us | CPU 32418 us | 62.5x | 和 CPU 相同`。

**其他指令**

```sh
./axicrypt demo demo.ppm --video video.mjpg --fps 30   # 改影片的播放速度，預設 30
./axicrypt bench                                       # 效能量測，結果逐 byte 和 CPU 比對
./axicrypt disp 1                                      # 只開 HDMI 顯示
```

---

## 5. 驗證（Verification）

### 5.1 規格對照

| 規格 | 驗證方法 | 期待 | 量測值 | 證據 | 結果 |
|---|---|---|---|---|---|
| F1、F2、P1 | T1、T2、T7、T8 | 三份實作的結果相同 | 模擬 16 次、上板 12 種組合都沒有不同 | [5.2](#52-模擬)、[5.3](#53-上板結果) | PASS |
| F1（AXI Master） | T3、T4 | 沒有違反 AXI 規則、FIFO 不溢位 | 沒有錯誤 | [5.2](#52-模擬) | PASS |
| F3 | T5；上板 `ioctl(RUN)` | 中斷能叫醒 app，清除後回到 0 | 正常 | [5.2](#52-模擬)、[5.3](#53-上板結果) | PASS |
| F4 | T6；上板看色條 | 每個像素正確、顏色正確 | 0 個像素不同、hsync 寬 96；色條顏色正確 | [5.2](#52-模擬)、[5.3](#53-上板結果) | PASS |
| F5、F6 | T9 | 還原後和原圖相同；key 錯解不開 | 全部和 CPU 相同 | [5.3](#53-上板結果)、demo 影片 0:05～0:59 | PASS |
| F7、P5 | T10 | 硬體約 30 fps | 硬體 29.7～30.8 fps、CPU 19.8～20.1 fps | [5.3](#53-上板結果)、demo 影片 1:00 起 | PASS |
| F8 | T10 | 開 nonce 後，背景的雜訊每張都變 | 相關係數 0.95 → 0.20 | [2.4](#24-為什麼影片需要-nonce) | PASS |
| P2 | Vivado 時序報告 | WNS ≥ 0 | +1.695 ns | [`timing.rpt`](build/timing.rpt) | PASS |
| P3 | T8 | XTEA 和 LFSR 一樣快 | 594.3 對 593.3 MB/s | [5.3](#53-上板結果) | PASS |
| P4 | T8 | 比 CPU 快 | XTEA 62.7 倍、LFSR 2.3 倍 | [5.3](#53-上板結果) | PASS |

### 5.2 模擬

`sh sim/run.sh`：golden model 產生輸入和標準答案 → testbench 用 AXI 記憶體模型跑 RTL → 逐 beat 自動比對，最後印出 `PASS`。

| 編號 | 測試內容 | 結果 |
|---|---|---|
| T1 | XTEA 標準測試向量 | 相同 |
| T2 | LFSR 10 次、XTEA 6 次（burst 2／4／8／16、maxout 1～4 和 7） | 16 次都是 0 mismatch |
| T2 | 加密再加密一次 | 還原 |
| T3 | AXI 規則，記憶體隨機延遲 | 沒有錯誤 |
| T4 | maxout 7、寫入很慢 | 0 mismatch，實際最多 5 個 burst 同時處理 |
| T5 | 忙的時候再 start；清除中斷 | 被忽略；irq 回到 0 |
| T6 | HDMI 每個像素、hsync | 0 mismatch、寬 96 |
| T7 | app 的 CPU 版本（`cpu_check.c`） | LFSR、XTEA 各 512 個 word，0 mismatch |

### 5.3 上板結果

**效能量測和比對**　`./axicrypt bench`：512 KB 亂數資料，每種組合都和 CPU 的結果逐 byte 比對。在兩張不同的 SD 卡上各跑一次，12 種組合全部相同：

| 模式 | burst | maxout | Debian 卡（12/10） | 精簡 Linux 卡（12/24） | 和 CPU 比 | 結果 |
|---|---|---|---|---|---|---|
| LFSR | 2 | 1 | 37.2 MB/s | 37.2 MB/s | 0.14 倍 | ok |
| LFSR | 4 | 1 | 67.4 | 66.1 | 0.26 倍 | ok |
| LFSR | 8 | 1 | 115.3 | 114.1 | 0.44 倍 | ok |
| LFSR | 16 | 1 | 170.7 | 168.3 | 0.66 倍 | ok |
| LFSR | 2 | 4 | 140.4 | 138.3 | 0.54 倍 | ok |
| LFSR | 4 | 4 | 263.5 | 263.5 | 1.01 倍 | ok |
| LFSR | 8 | 4 | 427.4 | 427.6 | 1.64 倍 | ok |
| LFSR | 16 | 2 | 331.4 | 330.5 | 1.27 倍 | ok |
| **LFSR** | **16** | **4** | **593.3** | **588.4** | **2.28 倍** | ok |
| XTEA | 16 | 1 | 170.8 | 168.3 | 18.0 倍 | ok |
| XTEA | 16 | 2 | 331.7 | 330.4 | 35.0 倍 | ok |
| **XTEA** | **16** | **4** | **594.3** | **590.2** | **62.7 倍** | ok |

「和 CPU 比」是 Debian 卡的數字；CPU 為 LFSR 260.4 MB/s、XTEA 9.5 MB/s。本文件的圖片模式數字量自 Debian 卡，影片的 fps 量自精簡 Linux 卡。

**功能**

| 項目 | 期待 | 實際 | 結果 |
|---|---|---|---|
| 載入 driver | 出現 `/dev/axicrypt` | `axicrypt: loaded, major=245 minor=0, GIC 61 -> irq 166` | PASS |
| HDMI 色條 | 灰階由黑到白、色條顏色正確 | 正確 | PASS |
| 圖片：BTNC（XTEA） | 變雜訊、再按還原，和 CPU 相同 | 全部相同，62.4～63.9 倍 | PASS |
| 圖片：BTNL（LFSR） | 同上，硬體時間和 XTEA 一樣 | 全部相同，518 µs，2.2～2.4 倍 | PASS |
| 圖片：用錯的 key 解密 | 還是雜訊，換回正確的 key 才還原 | 相同 | PASS |
| 影片：不加密 | 約 30 fps | 29.7～30.8 fps | PASS |
| 影片：BTNC（硬體 XTEA） | 不掉格，約 30 fps | 29.7～30.8 fps | PASS |
| 影片：BTNL（CPU XTEA） | 來不及，會掉格 | 19.8～20.1 fps | PASS |
| 影片：打開 SW6 | 背景沒動的地方，雜訊也每張都變 | 相關係數 0.95 → 0.20 | PASS |

影片的 fps 讀自 [demo 影片](https://youtu.be/XbQK7T4QgDs)裡螢幕左上角的數字；相關係數是用同一次拍攝的原始檔，取背景不動的一塊算出來的。

### 5.4 功耗、效能、面積（PPA）

**效能：記憶體存取方式決定頻寬**

![PPA：burst 和 maxout 對頻寬的影響](docs/ppa.png)

| 改變 | 頻寬 | 原因 |
|---|---|---|
| burst 2 → 16（maxout 4） | 140 → 593 MB/s（4.2 倍） | 每次交易都有固定的延遲，一次搬多一點比較划算 |
| maxout 1 → 4（burst 16） | 171 → 593 MB/s（3.5 倍） | 多個 burst 的等待時間互相重疊 |
| LFSR → XTEA | 593 → 594 MB/s（不變） | 運算已經不是瓶頸 |

| 延遲與吞吐量 | 數值 |
|---|---|
| XTEA pipeline 延遲 | 第一個亂數 66 clk（0.66 µs），只在開頭等一次 |
| 金鑰流吞吐量 | 每 clk 8 byte = 800 MB/s |
| 一張畫面（300 KB） | 0.519 ms；理論最短 0.384 ms（每 clk 都有資料） |

**面積**（佈局繞線後，括號為 XC7Z020 使用率）

| 模組 | LUT | FF | BRAM |
|---|---|---|---|
| 加密 DMA + XTEA pipeline | 4,644 | 4,536 | 0 |
| HDMI 顯示 | 439 | 203 | 1 |
| AXI4-Lite Slave、IO | 927 | 327 | 0 |
| AXI Interconnect、reset | 839 | 1,063 | 0 |
| **整個 PL** | **6,849（12.9 %）** | **6,129（5.8 %）** | **1（0.7 %）** |

面積主要花在 XTEA 的 64 級 pipeline，這是用面積換速度。

**記憶體分配**

| 種類 | 用量 | 用途 |
|---|---|---|
| BRAM | 1 個 | HDMI 的兩條行緩衝 |
| LUT 記憶體 | 88 個 LUT | 加密 DMA 的 FIFO（64 × 64 bit） |
| DDR（DMA buffer） | 1 MB | 圖片模式用 300 KB；影片的雙緩衝用 2 × 300 KB |
| DDR（app） | 約 37 MB | 影片 120 張解碼後的畫面 |

**功耗**（Vivado 估計值）：IP 的動態功耗 0.080 W；整顆晶片 1.78 W，其中 PS 佔 1.54 W。

報告原檔：[`utilization.rpt`](build/utilization.rpt)、[`utilization_hier.rpt`](build/utilization_hier.rpt)、[`timing.rpt`](build/timing.rpt)、[`power.rpt`](build/power.rpt)

### 5.5 驗收流程

照順序做一遍約 5～10 分鐘。先照[第 4 節](#4-程式碼code)啟動 demo，要帶影片。

**1. 功能**

| 步驟 | 操作 | 通過條件 |
|---|---|---|
| 1 | 按 BTNC，再按一次 | 圖變雜訊、LED 全亮；再按就還原、LED 熄掉 |
| 2 | 按 BTNL，再按一次 | 同上（LFSR） |
| 3 | key 1 按 BTNC → 換 key 3 按兩次 → 換回 key 1 再按一次 | key 3 第一次解出來還是雜訊；最後還原（key 3 的第二次是抵銷第一次） |
| 4 | 打開 SW7，按 BTNC | 雜訊由上往下掃，約 3 秒做完 |
| 5 | 關掉 SW7，按 BTNR 切到影片，再按 BTNC、BTNL | 左上角顯示模式和 fps；硬體約 30、CPU 約 20 |
| 6 | 影片加密時打開 SW6 | 背景沒動的地方，雜訊也開始每張都變 |

**2. 正確性**：同一個加解密有 RTL、C、Python 三份實作，兩兩比對。

| 比對 | 在哪裡做 | 指令 | 通過條件 |
|---|---|---|---|
| (a) 硬體 vs C | 板子；先按 BTND 結束 demo | `cd /root/axicrypt && ./axicrypt bench` | 12 行都是 `ok`，最後是 `BENCH_OK` |
| (b) RTL vs Python | 筆電 Git Bash（不需要板子） | `sh sim/run.sh` | 每一行 `mismatches=0`，最後是 `PASS` |
| (c) C vs Python | 筆電 WSL；先跑過 (b) | `cd sim && gcc -w -o /tmp/cpu_check cpu_check.c -lm && /tmp/cpu_check` | 兩行都是 `mismatches=0 -> PASS` |

執行前的準備：

- (a)：筆電用 USB 接板子的 UART，用 PuTTY 開序列埠（115200），登入到 shell。`bench` 和 demo 用同一塊 buffer，不能同時執行，所以要先結束 demo。
- (b)：筆電要有 Python 3 和 Icarus Verilog，在專案的根目錄執行。它會先用 XTEA 的標準測試向量檢查 golden model，不對就會停下來。
- (c)：WSL 要有 gcc，一樣從專案的根目錄執行。

執行 (a) 時螢幕會變成雜訊，這是正常的，因為 `bench` 會用到畫面記憶體。

<details>
<summary>(a) 的實際輸出（節錄）</summary>

```
mode burst maxout |   cycles |     us |   MB/s | vs CPU | result
lfsr     2      1 |  1409650 |  14096 |   37.2 |  0.14x | ok
lfsr    16      1 |   307060 |   3071 |  170.7 |  0.66x | ok
lfsr     2      4 |   373551 |   3736 |  140.4 |  0.54x | ok
lfsr    16      4 |    88369 |    884 |  593.3 |  2.28x | ok
xtea    16      1 |   306900 |   3069 |  170.8 | 18.03x | ok
xtea    16      4 |    88217 |    882 |  594.3 | 62.71x | ok
BENCH_OK
```

有任何一個 byte 不同，那一行會是 `MISMATCH`，最後是 `BENCH_FAIL`。

</details>

**3. 效能**：看 `bench` 的 `MB/s` 和 `vs CPU` 欄，和 [5.1](#51-規格對照) 的 P3、P4 對照。

**4. Driver**

| 項目 | 指令 | 通過條件 |
|---|---|---|
| 載入成功 | `ls -l /dev/axicrypt` | 裝置存在 |
| 使用中斷 | 圖片模式按 BTNC 前後，各執行一次 `grep axicrypt /proc/interrupts` | 按一次，次數加 1 |
