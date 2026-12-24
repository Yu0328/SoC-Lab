# 期末專案：axicrypt — AXI DMA 影像加解密引擎 + HDMI 即時顯示

| 項目      | 內容                                                                  |
| ------- | ------------------------------------------------------------------- |
| 開發板     | E-Elements EGO-XZ7（Zynq-7020，`xc7z020clg484-1`）                     |
| 板上系統    | 課堂 Debian SD 卡（ADI Linux `4.0.0`）                                   |
| 工具      | Vivado／SDK 2018.2、Icarus Verilog、WSL + ARM gcc 8.3、Python 3（Pillow） |
| Demo 影片 | [YouTube](https://youtu.be/XbQK7T4QgDs)                             |

在 PL 裡做一顆**自己會去 DDR 搬資料的加密引擎**。CPU 只要告訴它「資料在哪、多大、用哪把 key」，IP 就用 **AXI4 Master** 以 burst 把資料讀進來、跟亂數 XOR、寫回原位置，做完發中斷。PL 裡還有一個自己寫的 **HDMI 顯示控制器**（第二個 AXI4 Master），一直從同一塊 DDR 讀畫面送到螢幕。所以**按一下板子的按鈕，螢幕上的圖當場變成雜訊；再按一下就變回來**。
除了圖片，也可以**播放影片並即時加密**：每張畫面先加密再顯示，按鈕可以切換由硬體或 CPU 加密，直接看出兩者的速度差別。

![加解密結果：原圖、加密、用正確 key 解密、用錯的 key 解密](build/crypt/result.png)

### Demo 影片

[![Demo 影片：左邊是板子和螢幕實拍，右邊同步顯示按鈕、開關、LED](docs/demo_cover.jpg)](https://youtu.be/XbQK7T4QgDs)

點圖看影片。左邊是實拍，右邊用動畫同步顯示當下的按鈕、指撥開關和 LED。

| 段落 | 時間 | 操作 | 畫面 |
|---|---|---|---|
| 1. 圖片加密與解密 | [0:05](https://youtu.be/XbQK7T4QgDs?t=5) | SW0 選 key 1，按 BTNC 兩次 | 圖片變成雜訊，再還原 |
| 2. key 不對就解不開 | [0:19](https://youtu.be/XbQK7T4QgDs?t=19) | 用 key 1 加密，換成 key 3 解密，再換回 key 1 | key 3 解出來還是雜訊，換回 key 1 才還原 |
| 3. 慢動作 | [0:43](https://youtu.be/XbQK7T4QgDs?t=43) | 打開 SW7，按 BTNC | 雜訊由上往下掃，約 3 秒做完，LED 才改變 |
| 4. 影片即時加密 | [1:00](https://youtu.be/XbQK7T4QgDs?t=60) | BTNC 用硬體、BTNL 用 CPU | 硬體約 30 fps，CPU 掉到約 20 fps |
| 5. nonce | [1:14](https://youtu.be/XbQK7T4QgDs?t=74) | 打開 SW6，再比一次 | 每張畫面換一串亂數，硬體仍約 30 fps |

**結果**（上板實測，320×240 彩色圖 = 300 KB）

| | 硬體（本 IP） | CPU（ARM Cortex-A9 667 MHz） | 硬體 / CPU |
|---|---|---|---|
| XTEA-CTR 加解密一張圖 | **519 µs（592 MB/s）** | 32.4 ms（9.5 MB/s） | **62.5 倍** |
| LFSR 加解密一張圖（對照組） | **518 µs（593 MB/s）** | 1.19 ms（258 MB/s） | **2.3 倍** |

圖片模式每次加解密，app 都會用 CPU 再算一次並逐 byte 比對，結果全部相同。播放影片時，硬體 XTEA 維持約 30 fps，CPU 只有約 20 fps。

---

## 課程要求對照

| 要求                          | 本專案                                                                                                       | 位置                  |
| --------------------------- | --------------------------------------------------------------------------------------------------------- | ------------------- |
| ① AXI wrapper（Master／Slave） | **AXI4-Lite Slave**：控制暫存器（經 M_AXI_GP0）；**兩個 AXI4 Master**：加密 DMA（讀＋寫，經 S_AXI_HP0）、HDMI 顯示（只讀，經 S_AXI_HP1） | §3                  |
| ② RTL modules               | 加密 DMA（讀寫重疊）、XTEA 64 級 pipeline、LFSR、HDMI 掃描與行緩衝                                                          | `rtl/`、§3           |
| ③ Linux driver              | char device `/dev/axicrypt`：read／write／ioctl、ISR、1 MB DMA buffer、ADV7511 的 I2C 設定                         | `sw/axicrypt_drv.c` |
| ④ PPA（memory access）        | burst 長度、同時進行的 burst 數對頻寬的影響；硬體 vs CPU；面積、功耗                                                              | §6                  |
| ⑤ 技術文件                      | 本文件：規格（§1）→ 系統分析（§2）→ 架構設計（§3）→ 操作（§4）→ 驗證（§5）→ PPA（§6）                                                                               | —                   |

---

## 1. 規格

### 1.1 功能

| # | 功能 |
|---|---|
| F1 | IP 從 DDR 讀一段資料（AXI4 burst，64-bit），跟亂數 XOR 後**寫回原位置**；讀和寫同時進行 |
| F2 | 兩種亂數：**XTEA-CTR**（128-bit key，真正的加密演算法）、**LFSR**（32-bit，對照組，見 §1.6）。同一把 key 再做一次就還原 |
| F3 | 做完發中斷（GIC 61），CPU 可以讀到這次花了幾個 clock |
| F4 | HDMI 顯示控制器：從 DDR 讀 320×240 彩色畫面，放大 2 倍輸出 640×480@60 |
| F5 | 板子操作：按鈕加解密、指撥開關選 key、LED 顯示狀態（§4.3） |
| F6 | 圖片模式每次加解密，app 都會用 CPU 再算一次，比對結果和時間 |
| F7 | 影片即時加密：循環播放 320×240 影片，每張先加密再顯示；可切換不加密／硬體 XTEA／CPU XTEA，畫面左上角顯示目前模式和 fps |
| F8 | 影片 nonce（SW6）：每張畫面換一把 key，亂數不重複 |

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
| `0x50` | SEG | RW | 七段手動控制（除錯用，demo 沒有用到） |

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

#### LFSR（BTNL）：對照組

- **線性回饋移位暫存器**：32-bit 的數每次右移 1 位，移出去的是 1 就 XOR 常數 `0x80200003`，產生一串看起來亂、其實有規律的數。
- **不安全**：它是線性的，知道一小段輸出就能推回整串。
- **放它的目的是對照**：
  - 硬體上，XTEA 每 8 byte 要算 32 輪，LFSR 只要移位兩次，**兩個卻一樣快**（593～594 MB/s）。這證明瓶頸在記憶體存取、不在運算，也證明 pipeline 有效。
  - CPU 上，LFSR 很快（260 MB/s），XTEA 很慢（9.5 MB/s），所以硬體對 LFSR 只快 2.3 倍，對 XTEA 快 62.7 倍。
  - 結論：**運算越複雜，做成硬體越划算**。

#### Key（SW3～0）

4 個指撥開關組成 0～15，第 n 把 key 是 `KEY[j] = n XOR {0x01234567, 0x89ABCDEF, 0xFEDCBA98, 0x76543210}[j]`，共 16 把不同的 128-bit key。XTEA 4 個 word 都用到，LFSR 只用 KEY0 當起始值。

#### 慢動作（SW7）

打開後，IP 每送一個讀取要求就停一段時間（GAP 暫存器），螢幕上看得到圖片從上往下一段一段變成雜訊，也就是 DMA 實際搬資料的順序。

#### 影片即時加密（BTNR 切換）

影片先在筆電轉成一張張 320×240 的 JPEG，app 啟動後一次全部解碼放在記憶體，播放時就不會被解碼拖慢。每張畫面的流程：

1. 把原始畫面寫進**看不到的那塊**畫面記憶體。
2. 加密：硬體模式由 IP 直接在 DDR 裡加密；CPU 模式先在一般記憶體算完再寫進去。
3. 加密**之後**才把模式和 fps 畫在左上角，所以畫面是雜訊時字還看得到。
4. 用 `ioctl(FB)` 把 HDMI 切到這一塊，等 HDMI 開始掃新的一張，舊的那塊才拿來寫下一張。

兩塊輪流使用（**雙緩衝**），螢幕上不會看到加密到一半的畫面。

| 模式 | 按鈕 | 左上角 | 速度 | 原因 |
|---|---|---|---|---|
| 不加密 | — | `OFF` | 約 30 fps | 影片設定的播放速度 |
| 硬體 XTEA | BTNC | `HW` | 約 30 fps | 加密一張只要約 0.5 ms，不影響播放 |
| CPU XTEA | BTNL | `CPU` | 約 20 fps | 加密一張約 32 ms，加上搬資料就超過 33 ms；HDMI 每 16.7 ms 才換一張，要等到第 3 次（50 ms），所以剛好 20 fps |

fps 每秒更新一次，剛切換模式的那一秒還是上一個模式的數字。

**為什麼需要 nonce（SW6）**：CTR 的計數器每張都從 0 開始，key 不變的話，每張畫面都用同一串亂數。背景沒動的地方，加密後的雜訊也不會動，只有狗在動的地方雜訊會變，所以看得出動作。打開 SW6 後，每張畫面的 KEY0 都 XOR 一個遞增的編號，整張雜訊每次都不同，就看不出來了。

#### 限制

- **計數器每次都從 0 開始**：同一把 key 加密兩張圖會用到同一串金鑰流，把兩張密文 XOR 就能消掉金鑰流。影片可以打開 SW6 解決（見上面的「影片即時加密」）；**圖片模式還沒有 nonce**。
- 影片的 nonce 是把畫面編號 XOR 進 KEY0，只用來示範效果。標準做法是把 nonce 放進計數器，key 不變。
- 影片會先全部解碼放在記憶體，只適合短片（demo 是 120 張）。播放時**不會**逐張和 CPU 比對結果。

### 1.7 驗證計畫（test script）

| 編號 | 測什麼 | 怎麼測 | 通過條件 |
|---|---|---|---|
| T1 | XTEA 演算法本身 | `sim/model.py` | 符合標準測試向量 `497df3d072612cb5` |
| T2 | RTL 加解密結果 | `sim/run.sh`：LFSR、XTEA × 不同 burst／maxout／gap | 和 golden model 逐 beat 相同；再做一次還原；資料範圍前後沒被動到 |
| T3 | AXI 規則 | 同上，記憶體模型隨機延遲 ready | 每個 burst ≤ 16 拍、不跨 4 KB、不超出範圍、wlast 位置正確、同時進行的 burst ≤ maxout |
| T4 | FIFO 不會溢位 | 同上，maxout 設 7（超過 FIFO 容量）、寫入故意變慢 | 結果仍然正確 |
| T5 | 控制 | 同上，忙的時候再 start；做完清除中斷 | 重複的 start 被忽略；W1C 後 irq 回到 0 |
| T6 | HDMI 輸出 | 同上，逐像素比對 | 每個像素正確、hsync 寬 96 |
| T7 | app 的 CPU 版本 | `sim/cpu_check.c` | 和 golden model 完全相同 |
| T8 | 上板：硬體 = CPU | `./axicrypt bench` | 12 種組合都是 `ok`，最後印出 `BENCH_OK` |
| T9 | 上板：圖片 demo | 按鈕和開關（§4.3） | 加密變雜訊、解密還原、key 錯解不開、顏色正確 |
| T10 | 上板：影片 demo | BTNC／BTNL 切換、SW6 | 硬體約 30 fps 不掉格；開 nonce 後雜訊每張都變 |

RTL、Python、C 三份實作各寫一次再互相比對，任何一份寫錯都會被抓出來。結果見 §5。

---

## 2. 系統分析（Analysis）

### 2.1 為什麼這樣切硬體和軟體

| 問題              | 分析                                                                                       | 決定                                                     |
| --------------- | ---------------------------------------------------------------------------------------- | ------------------------------------------------------ |
| 加密要不要做成硬體？      | 每個 byte 都要處理、運算固定、依序讀一遍就好。XTEA 每 8 byte 要 32 輪，CPU 只能一輪一輪做；硬體展開成 pipeline，每個 clock 出一個結果 | 做成硬體                                                   |
| 資料誰來搬？          | CPU 一筆一筆寫進暫存器的話，速度會被 CPU 卡住                                                              | IP 自己當 AXI Master 去 DDR 搬（DMA），CPU 只給位址、長度、key，等待時可以睡覺 |
| 顯示要不要做成硬體？      | 每秒 60 張，時序要準到每個像素                                                                        | 做成硬體，直接讀加密引擎寫回的同一塊記憶體                                  |
| 瓶頸在哪？           | 運算每個 clock 處理 8 byte，和 AXI 資料寬度一樣，所以運算不是瓶頸，**記憶體存取才是**                                   | 用長 burst、讀寫重疊、多個 burst 同時進行（量測見 §6.1）                  |
| 影片 30 fps 夠不夠快？ | 每張只有 33 ms。硬體加密約 0.5 ms，很寬裕；CPU 約 32 ms，幾乎用光                                             | 用影片當展示，直接看得出硬體和 CPU 的差別                                |

軟體負責不需要快、但邏輯比較多的部分：讀圖檔、解碼影片、按鈕邏輯、比對結果，以及用 I2C 設定 ADV7511。

### 2.2 Breakdown：方塊和輸入輸出

| 方塊 | 位置 | 輸入 | 輸出 |
|---|---|---|---|
| AXI-Lite Slave | PL | CPU 的讀寫、按鈕、開關 | 各方塊的設定值、狀態、LED、中斷 |
| 加密 DMA（AXI4 Master） | PL | 位址、長度、burst、maxout、start；DDR 的原始資料 | 寫回 DDR 的結果、done、clock 數 |
| 亂數產生（XTEA／LFSR） | PL | key、模式 | 每個 clock 一個 64-bit 亂數 |
| HDMI 顯示（AXI4 Master） | PL | 畫面記憶體位址；DDR 的畫面 | 像素和同步訊號 → ADV7511 |
| Driver | Linux kernel | app 的 read／write／ioctl、中斷 | 暫存器設定、DMA buffer、喚醒 app |
| App | Linux user | 按鈕、開關、圖片、影片 | 要加密的資料、CPU 對照結果、fps 字幕 |

方塊之間怎麼接，見 §3 的架構圖。

---

## 3. 架構

![系統架構](docs/arch.png)

- CPU 透過 **AXI4-Lite Slave** 設定暫存器；**加密 DMA** 和 **HDMI 顯示**是兩個 AXI4 Master，分別走 HP0 和 HP1，所以加密時大量讀寫 DDR，螢幕也不會掉畫面。
- 兩個 Master 讀寫的是**同一塊 DDR**：加密引擎一寫回，下一張畫面就顯示出來。

### 3.1 Vivado Block Design

![Vivado block design](docs/bd.png)

由 `vivado/build_bit.tcl` 產生，不用在 GUI 手動接線：

| 元件 | 作用 |
|---|---|
| `ps7` | CPU、DDR 控制器；開 M_AXI_GP0、S_AXI_HP0、S_AXI_HP1（64-bit）、IRQ_F2P；FCLK0 = 100 MHz |
| `crypt`（`rtl/crypt_ip.v`） | 本專案的 IP |
| `ps7_axi_periph` | GP0 → crypt 的暫存器 |
| `axi_mem_intercon`、`axi_mem_intercon_1` | crypt 的兩個 Master → HP0、HP1 |
| `rst_ps7_100M` | reset 同步 |

### 3.2 RTL 模組

| 檔案 | 內容 |
|---|---|
| `rtl/crypt_ip.v` | 頂層：AXI4-Lite Slave 暫存器、中斷、按鈕／開關同步、I2C 腳位 |
| `rtl/crypt_dma.v` | 加密 DMA：讀寫重疊的狀態機、64-beat FIFO、LFSR |
| `rtl/xtea_ks.v` | XTEA-CTR 亂數產生器（64 級 pipeline） |
| `rtl/disp.v` | HDMI 顯示控制器：掃描計數、行緩衝、RGB → YCbCr |

**加密 DMA**：讀和寫同時進行。送出讀取要求前先在 FIFO 預留空位，資料回來一定放得下；MAXOUT 限制同時進行的 burst 數（`burst × maxout ≤ 64`）。

![crypt_dma 內部](docs/dma.png)

**FSM**：控制分成三個同時運作的小狀態機，各只有兩個狀態。讀取端不用等寫回端做完，這就是讀寫能重疊的原因。

![crypt_dma 的狀態機](docs/fsm.png)

| 狀態機 | 往下（開始） | 往上（結束） |
|---|---|---|
| ① 整體 `busy` | 寫 START 而且 NUM ≠ 0 | 收到最後一個 burst 的 B 回應，發出 done → 中斷 |
| ② 讀取位址 `arvalid` | 還有 burst 沒讀、FIFO 空位夠放一個 burst、進行中的 burst < MAXOUT、GAP 數完 | `arready` = 1 |
| ③ 寫回 `wst` | FIFO 裡滿一個 burst，而且上一個 AW 已送出 | 最後一拍 W 被收下 |

**XTEA pipeline**：32 輪 × 2 次 Feistel 展開成 64 級，每個 clock 出一個 64-bit 亂數，所以 XTEA 跟 LFSR 一樣快。

![XTEA 64 級 pipeline](docs/xtea.png)

**HDMI**：兩條行緩衝（BRAM）輪流使用，每條來源線顯示 2 次。板子只把 ADV7511 的 D0～D23 接到 FPGA，所以輸出 YCbCr 4:2:2，再由 ADV7511 內建的 CSC 轉回 RGB。

![HDMI 時序和行緩衝](docs/hdmi.png)

### 3.3 Driver（`sw/axicrypt_drv.c`）

| 項目 | 說明 |
|---|---|
| 裝置 | `/dev/axicrypt`，major 動態分配 |
| `pwrite`／`pread` | 存取 1 MB DMA buffer（`dma_alloc_coherent`，不用自己處理 cache）；最前面 300 KB 也是 HDMI 的畫面記憶體 |
| `ioctl(RUN)` | 檢查參數 → 寫暫存器 → start → 睡到中斷 → 回傳 clock 數 |
| `ioctl(DISP)` | 第一次開顯示時用 I2C 設定 ADV7511 |
| `ioctl(FB)` | 切換 HDMI 顯示的位置（在 DMA buffer 裡、128 byte 對齊），影片的雙緩衝用 |
| ISR | 確認 DONE → W1C 清除 → 叫醒等待的 ioctl |
| 互斥 | mutex：同一時間只能有一個 process 使用 DMA |

按一下按鈕的流程：

![按一下 BTNC 的流程](docs/seq.png)

---

## 4. 操作

### 4.1 建置（筆電）

```sh
sh sim/run.sh                              # 模擬
sh vivado/build_pl.sh                      # bitstream → build/axicrypt_pl.bin.gz（約 15 分鐘）
wsl bash sw/build_wsl.sh                   # driver + app → build/4.0.0/
python pc/crypt_demo.py prep 照片 --demo    # demo 用的 320×240 圖 → build/crypt/demo.ppm
sh pc/video_prep.sh 影片.mp4                # 選用：裁成 4:3、320×240、24 fps → build/crypt/video.mjpg
```

### 4.2 上板

1. 關掉 PuTTY，執行 `powershell -File board\uboot_boot.ps1`，再把板子斷電、上電。腳本會在 U-Boot 停用 SD 卡原本的 HDMI 設計（只改記憶體，不寫 SD 卡）。
2. 執行 `powershell -File board\push.ps1`，把 PL、driver、app、圖片傳到板子的 `/root/axicrypt/`。
3. 在板子上執行：
   ```sh
   cd /root/axicrypt && sh start.sh      # 換 PL → insmod
   ./axicrypt demo demo.ppm              # 開始 demo
   # 要播影片：先把 build/crypt/video.mjpg 傳到同一個資料夾（push.ps1 不會傳這個檔）
   ./axicrypt demo demo.ppm --video video.mjpg    # 播放速度用 --fps N 改，預設 30
   ```

### 4.3 板子操作（demo 模式）

| 操作 | 作用 |
|---|---|
| **BTNC** | XTEA 加密；再按一次解密 |
| **BTNL** | LFSR 加密；再按一次解密 |
| **BTNU** | 換回原圖 |
| **BTNR** | 切到影片（啟動時要加 `--video video.mjpg`）；再按一次切回圖片 |
| **BTND** | 結束 |
| **SW3～0** | 選 key（16 把） |
| **SW6** | nonce（只有影片）：每張畫面換一串亂數，從雜訊看不出動作 |
| **SW7** | 慢動作（只有圖片）：看得到 DMA 一批一批往下寫 |
| LED 全亮 | 畫面目前是加密的狀態 |

影片模式下，**BTNC** 開關硬體 XTEA，**BTNL** 開關 CPU XTEA（不是 LFSR），左上角顯示目前模式和 fps。

圖片模式每按一次，終端機會印出：`XTEA key=3 | IP 519 us | CPU 32418 us | 62.5x | 和 CPU 相同`。

### 4.4 其他指令

```sh
./axicrypt bench          # PPA 量測：12 種 burst／maxout 組合 + CPU，結果逐 byte 比對
./axicrypt disp 1         # 只開 HDMI 顯示
```

---

## 5. 驗證

### 5.1 模擬（`sh sim/run.sh`）

testbench 裡有 AXI 記憶體模型，把 RTL 的輸出跟 Python golden model（`sim/model.py`）逐 beat 比對。編號對應 §1.7 的驗證計畫。

| 編號 | 項目 | 預期 | 實際 |
|---|---|---|---|
| T1 | XTEA 標準測試向量 | 相同 | ✅ |
| T2 | LFSR 10 次、XTEA 6 次（burst 2／4／8／16、maxout 1～4 和 7） | 和 golden model 相同 | ✅ 16 次都是 0 mismatch |
| T2 | 加密再加密一次 | 還原成原始資料 | ✅ LFSR、XTEA 都還原 |
| T3 | AXI 規則 | 沒有違規；同時進行的 burst ≤ maxout | ✅ 沒有錯誤 |
| T4 | maxout 7、寫入很慢 | FIFO 不溢位 | ✅ 0 mismatch，實際最多 5 個 burst 同時進行 |
| T5 | 忙的時候再 start；W1C 清中斷 | 被忽略；irq 回到 0 | ✅ |
| T6 | HDMI 每個像素、hsync 寬度 | 0 mismatch、96 | ✅ 0 mismatch、96 |
| T7 | app 的 CPU 版本（`sim/cpu_check.c`） | 和 golden model 相同 | ✅ LFSR、XTEA 各 512 個 word，0 mismatch |
| | 結論 | `PASS` | ✅ `PASS` |

### 5.2 上板（T8～T10）

| 項目 | 預期 | 實際 |
|---|---|---|
| `insmod` | 出現 `/dev/axicrypt` | ✅ `axicrypt: loaded, major=245 minor=0, GIC 61 -> irq 166` |
| bench：12 種組合 | 全部和 CPU 相同 | ✅ `BENCH_OK` |
| HDMI 色條 | 灰階由黑到白，色條顏色正確 | ✅ |
| demo：BTNC（XTEA）加密／解密 | 圖變雜訊／變回原圖，結果和 CPU 相同 | ✅ 全部相同，62.4～63.9 倍 |
| demo：BTNL（LFSR）加密／解密 | 同上；硬體時間跟 XTEA 一樣 | ✅ 全部相同，IP 518 µs、2.2～2.4 倍 |
| demo：用錯的 key 解密（SW1） | 解不開，還是雜訊；換回正確的 key 才還原 | ✅ |
| 影片：不加密 | 約 30 fps | ✅ 29.7～30.8 fps |
| 影片：BTNC 硬體 XTEA | 不掉格，約 30 fps | ✅ 29.7～30.8 fps |
| 影片：BTNL CPU XTEA | 來不及，會掉格 | ✅ 19.8～20.1 fps |
| 影片：再按一次 | 恢復原影片 | ✅ |
| 影片：SW6 nonce | 背景沒動的地方，雜訊也要每張都變 | ✅ 相鄰兩格的相關係數：關 0.95 → 開 0.20（硬體模式） |

影片的 fps 讀自 [demo 影片](https://youtu.be/XbQK7T4QgDs)裡螢幕左上角的數字；相關係數是用同一次拍攝的原始檔，取螢幕上背景不動的一塊算出來的。

---

## 6. PPA

### 6.1 Performance：memory access（`./axicrypt bench`，512 KB）

| | IP | CPU | 硬體 / CPU |
|---|---|---|---|
| **XTEA-CTR** | 0.88 ms（594 MB/s） | 55.3 ms（9.5 MB/s） | **62.7 倍** |
| **LFSR** | 0.88 ms（593 MB/s） | 2.01 ms（260 MB/s） | **2.3 倍** |

![PPA：burst 和 maxout 對頻寬的影響](docs/ppa.png)

- **瓶頸在記憶體存取，不在運算**：XTEA 每 8 byte 要算 32 輪，但硬體時間跟 LFSR 一樣。
- **burst 越長越快**：每次 AXI 交易都有固定的延遲，burst 2 → 16，頻寬 140 → 593 MB/s。
- **同時進行越多越快**：延遲互相重疊，burst 16 時 maxout 1 → 4，頻寬 171 → 593 MB/s（3.5 倍）。
- 593 MB/s 是理論上限（800 MB/s）的 74%。

### 6.2 Area 和 Power（Vivado）

Timing：100 MHz 下 **WNS = +1.695 ns**。

| 模組 | LUT | FF | BRAM |
|---|---|---|---|
| 加密 DMA + XTEA pipeline | 4,644 | 4,536 | 0 |
| HDMI 顯示 | 439 | 203 | 1 |
| **整個 PL** | **6,849（12.9%）** | **6,129（5.8%）** | **1（0.7%）** |

IP 的動態功耗 80 mW；晶片總功耗 1.78 W，大部分是 PS 和 DDR。面積主要花在 XTEA 的 64 級 pipeline，這是用面積換速度。

---

## 檔案

```
Final/
├── README.md        本文件
├── rtl/             crypt_ip.v、crypt_dma.v、xtea_ks.v、disp.v
├── sim/             model.py（golden model）、tb.v、run.sh、cpu_check.c
├── vivado/          build_bit.tcl（block design → bitstream）、build_pl.sh、pins.xdc
├── sw/              axicrypt_drv.c（driver）、axicrypt.c（app）、axicrypt.h、stb_image.h（第三方 JPEG 解碼）、build_wsl.sh
├── pc/              crypt_demo.py（圖片轉檔）、video_prep.sh（影片轉檔）
├── board/
│   ├── start.sh、pl_swap.sh                    板子上：換 PL、載入 driver
│   ├── uboot_boot.ps1、push.ps1、crypt_run.ps1  筆電：開機設定、傳檔、檔案加解密測試
│   ├── serial_push.ps1、serial_run.ps1         筆電：上面的腳本用的序列埠工具
│   ├── axicrypt.service、fit_noaxi.py          Debian SD 卡開機自動執行
│   └── init.sh、uEnv.txt                       精簡 Linux SD 卡開機自動執行
├── docs/            圖
└── build/           產出：bitstream、driver、app、Vivado 報告
```
