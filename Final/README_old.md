# 期末專案：axicrypt — AXI DMA 影像加解密引擎 + HDMI 即時顯示

| 項目 | 內容 |
|---|---|
| 組員 | 一人一組 |
| 開發板 | E-Elements EGO-XZ7（Zynq-7020，`xc7z020clg484-1`） |
| 板上系統 | 課堂 Debian SD 卡（ADI Linux `4.0.0`）；driver 也編好 `4.19.0-xilinx` 版 |
| 工具 | Vivado／SDK 2018.2、Icarus Verilog、WSL + ARM gcc 8.3、Python 3（Pillow） |
| Demo 影片 | （待補） |

**一句話**：在 PL 裡做一顆**自己會去 DDR 搬資料的加密引擎**。CPU 只告訴它「資料在哪、多大、用哪把 key」，IP 就用 **AXI4 Master** 以 burst 方式把資料讀進來、和亂數 XOR、寫回原位置，做完發中斷。PL 裡另外有一個自己寫的 **HDMI 顯示控制器**（第二個 AXI4 Master），一直從同一塊 DDR 讀畫面送到螢幕，所以**按一下板子的按鈕，螢幕上的圖當場變成雜訊；再按一下又變回來**。螢幕顯示的就是 DDR 裡真正的資料。

![加解密結果：原圖、加密、用正確 key 解密、用錯的 key 解密](build/crypt/result.png)

<!-- HDMI 螢幕照片：上板成功後放 docs/hdmi.jpg -->

**結果摘要**（上板實測，512 KB 資料）

| | 硬體（本 IP） | CPU（ARM Cortex-A9 667 MHz） | 硬體 / CPU |
|---|---|---|---|
| XTEA-CTR（真正的加密演算法） | **594 MB/s** | 9.5 MB/s | **62.7 倍** |
| LFSR（教學用的簡單亂數） | **593 MB/s** | 260 MB/s | **2.3 倍** |

## 課程要求對照

| 要求（白板 11/26） | 本專案 | 位置 |
|---|---|---|
| ① AXI wrapper（Master／Slave） | **兩個 AXI4 Master**：加密 DMA（讀＋寫，經 S_AXI_HP0）、HDMI 顯示（只讀，經 S_AXI_HP1）；**AXI4-Lite Slave**：控制暫存器（經 M_AXI_GP0） | §3 |
| ② RTL modules | DMA 狀態機（讀寫重疊）、64-beat FIFO、LFSR、XTEA 64 級 pipeline、HDMI 掃描與行緩衝、七段顯示解碼 | `rtl/`、§3 |
| ③ Driver（Linux） | char device `/dev/axicrypt`：read／write／lseek／ioctl、ISR、1 MB DMA buffer、mutex、ADV7511 的 I2C 設定 | `sw/axicrypt_drv.c`、§7 |
| ④ PPA（memory access） | burst 長度、同時在路上的 burst 數（maxout）對頻寬的影響；硬體 vs CPU；面積、功耗。全部上板實測 | §6 |
| ⑤ 技術文件 | 本文件：§1 規格 → §2 分析 → §3 設計 → §4 程式 → §5 驗證 | — |
| 加分：文件餵給 AI 產生程式 | 先寫規格／分析／設計，再交給 AI 產生 RTL、driver、app、測試 | §10 |

```
Final/
├── README.md        本文件（技術文件）
├── rtl/             crypt_ip.v（頂層 + AXI-Lite Slave）、crypt_dma.v（加密 DMA）、xtea_ks.v（XTEA pipeline）、disp.v（HDMI）
├── sim/             model.py（golden model）、tb.v、run.sh、cpu_check.c
├── vivado/          build_bit.tcl（block design → bitstream）、build_pl.sh、pins.xdc
├── sw/              axicrypt_drv.c（driver）、axicrypt.c（app）、axicrypt.h（共用）、Makefile、build_wsl.sh
├── pc/              crypt_demo.py（圖片轉檔、結果並排）、netview.py（HDMI 的備案：用網路線在筆電顯示）
├── board/           start.sh、pl_swap.sh（板子上）；uboot_boot.ps1、push.ps1、crypt_run.ps1（筆電 → 板子）
└── build/           產出：axicrypt_pl.bin.gz、<kernel 版本>/axicrypt_drv.ko、axicrypt、Vivado 報告、crypt/ 結果圖
```

---

## 1. Specifications（規格）

### 1.1 功能

| # | 功能 | 驗證 |
|---|---|---|
| F1 | IP 從 DDR 讀一段資料（AXI4 burst，64-bit），每個 beat 和亂數 XOR 後**寫回原位置**；讀和寫同時進行 | T1、T2 |
| F2 | 兩種亂數：**XTEA-CTR**（128-bit key，真正的 block cipher）、**LFSR**（32-bit，教學用）。同一把 key 再做一次就還原 | T1、T6 |
| F3 | 做完發中斷（GIC 61），CPU 讀得到這次花了幾個 clock | T5、T8 |
| F4 | HDMI 顯示控制器：從 DDR 讀 320×240 彩色畫面，放大 2 倍輸出 640×480@60 | T4、T10 |
| F5 | 板子操作：BTNC 加解密（XTEA）、BTNL 加解密（LFSR）、BTNU 換回原圖、BTND 結束；SW3～0 選 key（16 把），七段顯示器顯示第幾把（Ver.B 板子不亮，見 §1.12）；LED 全亮 = 畫面目前是加密狀態；SW7 = 慢動作 | T5、T10 |
| F6 | 每次加解密，app 也用 CPU 算一次，比對結果和時間 | T7、T8 |
| F7 | 檔案模式：PGM（灰階）／PPM（彩色）只加密像素，header 不動，輸出還是打得開的圖 | T9 |

### 1.2 效能目標

| 項目 | 規格 | 實測（§6） |
|---|---|---|
| 時脈 | 100 MHz（FCLK0；板子上只有這個時脈有開） | timing 通過 |
| 資料寬度 | 64-bit，和 HP port 原生寬度相同（不需要寬度轉換） | — |
| 理論上限 | 讀、寫通道各 800 MB/s（100 MHz × 8 byte），兩者同時進行 | — |
| 加密頻寬 | **XTEA 和 LFSR 一樣快**（運算不能成為瓶頸），且**快過 CPU** | 594 MB/s，CPU 的 62.7 倍 |
| 亂數產生 | 每個 clock 一個 64-bit 亂數 | XTEA 64 級 pipeline |
| 一次最大資料量 | 1 MB（driver 的 DMA buffer） | — |
| HDMI | 640×480@60，像素時脈 25 MHz（= 100 MHz ÷ 4）；只用約 37 MB/s 的 DDR 頻寬 | 60 frame/s |

### 1.3 頂層腳位（`rtl/crypt_ip.v`）

| 介面 | 方向 | 寬度 | 接到 | 說明 |
|---|---|---|---|---|
| `aclk`、`aresetn` | in | 1 | FCLK0、`proc_sys_reset` | 100 MHz，低電位 reset |
| `s_axi_*` | slave | 32-bit 資料、7-bit 位址 | M_AXI_GP0 | 控制暫存器（§1.5） |
| `m_axi_*` | master | 64-bit 資料、32-bit 位址 | S_AXI_HP0 | 加密 DMA，讀＋寫 |
| `v_axi_*` | master | 64-bit | S_AXI_HP1 | HDMI 顯示，只讀（寫通道接成常數） |
| `irq` | out | 1 | IRQ_F2P[0] = GIC 61 | high level |
| `btn` | in | 5 | T18 R16 N15 R18 P16 | {C, R, L, D, U}，LVCMOS25 |
| `sw` | in | 8 | F22 G22 H22 F21 H19 H18 H17 M15 | SW0～7，LVCMOS25 |
| `led` | out | 8 | T22 T21 U22 U21 V22 W22 U19 U14 | LED0～7，LVCMOS33 |
| `seg` | out | 7 | U10 U9 AA12 W12 V12 U11 U12 | {g..a} 的 a～g，共陽極（0 = 亮） |
| `hdmi_d` | out | 24 | ADV7511 D0～D23（手冊表 14） | YCbCr 4:2:2，見 §1.8 |
| `hdmi_hs`、`hdmi_vs`、`hdmi_ck` | out | 1 | V17、W17、W18 | sync 低電位有效；像素時脈 |
| `iic` | IIC 介面 | — | AA18（SCL）、Y16（SDA） | `_i/_o/_t`，Vivado 產生 IOBUF、加 PULLUP |

### 1.4 AXI 介面規格

| | AXI4-Lite Slave | AXI4 Master（加密） | AXI4 Master（顯示） |
|---|---|---|---|
| 位址範圍 | `0x43C0_0000`～`0x43C0_007F` | DMA buffer | 畫面記憶體 |
| 資料寬度 | 32 | 64（`arsize`／`awsize` = 3） | 64 |
| burst | 單筆 | INCR，2／4／8／16 拍（暫存器設定） | INCR，固定 16 拍 |
| 同時在路上 | 1 | 讀 ≤ MAXOUT 個 burst（1～4） | 不限（一條線 10 個 AR） |
| 對齊 | 4 byte | 128 byte，burst ≤ 128 byte → **不會跨 4 KB 邊界** | 128 byte |
| cache／prot | — | `0011`／`000` | `0011`／`000` |
| ready／valid | 沒有組合迴圈 | `valid` 拉高後保持到 `ready`；`rready` = 忙碌中且亂數已備好（FIFO 位置在送 AR 時就預留了）；`bready` 恆為 1 | `rready` 恆為 1 |
| 錯誤回應 | 永遠 OKAY；未定義的位址讀到 0、寫入忽略 | 不檢查 `rresp`／`bresp`（HP port 不會回錯） | 同左 |

### 1.5 暫存器（基底 `0x43C0_0000`）

| Offset | 名稱 | 存取 | Reset | 欄位 |
|---|---|---|---|---|
| `0x00` | CTRL | W | — | bit0 START：寫 1 開始；**忙的時候寫入無效**（避免改到正在用的設定） |
| `0x04` | STATUS | R／W1C | 0 | bit0 BUSY（唯讀）；bit1 DONE：做完設 1，寫 1 清除 |
| `0x08` | IER | RW | 0 | bit0：中斷開關。`irq = IER & DONE` |
| `0x0C` | ADDR | RW | 0 | [31:7] 實體位址（低 7 bit 硬體強制為 0 → 128 byte 對齊） |
| `0x10` | NUM | RW | 0 | [19:0] 資料量，單位 beat（8 byte），必須是 BURST 的倍數；最大 1 M beat |
| `0x14` | BURST | RW | 16 | [4:0] 每個 burst 幾拍：2／4／8／16 |
| `0x18` | MAXOUT | RW | 4 | [2:0] 最多幾個讀取 burst 同時在路上（送出 AR、還沒收到寫回的 B），1～4 |
| `0x1C` | GAP | RW | 0 | [15:0] 每送一個 AR 後停幾個 clock（慢動作 demo 用） |
| `0x20` | MODE | RW | 1 | bit0：0 = LFSR、1 = XTEA-CTR |
| `0x24`～`0x30` | KEY0～3 | RW | 0 | XTEA 的 128-bit key（KEY0 = k[0]）；LFSR 只用 KEY0，且不能是 0 |
| `0x34` | CYCLES | R | 0 | 上一次從 start 到 done 的 clock 數 |
| `0x38` | LED | RW | 0 | [7:0] 直接接 LED7～0 |
| `0x3C` | IO | R | — | [4:0] 按鈕 {C,R,L,D,U}、[15:8] SW7～0（兩級同步後的值，1 = 按下／往上） |
| `0x40` | FB | RW | 0 | [31:7] HDMI 畫面記憶體的實體位址 |
| `0x44` | DISP | RW | 0 | bit0 顯示開關；bit1 Y／C 對調；bit2 Cb／Cr 先後對調（接法不同的板子現場調整用）；bit3 保留 |
| `0x48` | I2C | RW | `0b11` | 寫：bit0 SCL、bit1 SDA（1 = 放開、0 = 拉低）；讀：[1:0] 寫入值、[3:2] 腳位實際的 {SDA, SCL} |
| `0x4C` | FRAMES | R | 0 | HDMI 已送出的畫面數（確認掃描有在跑） |
| `0x50` | SEG | RW | 0 | bit7 = 1：bit6:0 直接送到七段（除錯用）；bit7 = 0：七段顯示 SW3～0 的值 |

### 1.6 軟體使用流程（driver 照這個順序做）

```
初始化：IER = 0 → STATUS = 0b10（清殘留 DONE）→ 安裝 ISR → IER = 1
每一次：檢查參數 → ADDR、NUM、BURST、MAXOUT、GAP、MODE、KEY0～3 → CTRL = 1
       → 睡到中斷 → ISR：讀 STATUS 確認 DONE → STATUS = 0b10（irq 放掉）→ 叫醒 → 讀 CYCLES
顯示：  FB = 畫面記憶體位址 → I2C 設定 ADV7511 → DISP = 1
```

### 1.7 加解密規則（RTL、golden model、CPU 版本三份實作必須一致）

```
XTEA-CTR：第 i 個 beat（8 byte，little endian 的 64-bit）XOR XTEA_k(v0 = i, v1 = 0)
          XTEA_k 是標準 XTEA 32 輪，回傳 {v1, v0}（v0 在低 32 bit）
LFSR    ：s = KEY0；每個 32-bit word 依序：w ^= s；s = (s >> 1) ^ (0x80200003 if s & 1 else 0)
          一個 beat = 兩個 word：低 32 bit 用 s、高 32 bit 用下一個 s
第 n 把 key（SW3～0 = n）：KEY[j] = n XOR {0x01234567, 0x89ABCDEF, 0xFEDCBA98, 0x76543210}[j]
```

XOR 的特性是「同一串亂數 XOR 兩次就還原」，所以加密和解密是同一個動作。

### 1.8 HDMI 輸出規格

| 項目 | 規格 |
|---|---|
| 解析度 | 640×480@60（VESA），水平 800 = 640 + 16 + **96** + 48、垂直 525 = 480 + 10 + **2** + 33，sync 低電位有效 |
| 像素時脈 | 25 MHz，由 100 MHz 的暫存器產生：資料在 pclk 下降時換、上升時 ADV7511 取樣，前後各 20 ns |
| 畫面記憶體 | 320×240 × 32-bit `0x00RRGGBB`，一行 1280 byte；每個像素水平、垂直各重複 2 次 |
| 資料格式 | **YCbCr 4:2:2**（BT.601 limited range）：`d[23:16]` = Y、`d[15:8]` = 偶數像素 Cb／奇數像素 Cr、`d[7:0]` = 0 |
| 為什麼不是 RGB | 板子只把 ADV7511 的 D0～D23 接到 FPGA，ADV7511 的 24-bit RGB 要用到 D24～D35（見 §9） |
| ADV7511 設定（driver 用 I2C） | input ID 1（4:2:2、sync 分開）、8-bit、style 值 2、right justified、clock delay 3（同 ZedBoard）；內建 CSC（BT.601）轉回 RGB；DE 由晶片內建的產生器做（板子沒接 DE）；DVI 模式 |
| Y／C 順序 | 這塊板子要 DISP 的 order = 3（Y／C、Cb／Cr 都對調），app 預設就是 3 |

### 1.9 Driver 介面（`/dev/axicrypt`，定義在 `sw/axicrypt.h`，driver 和 app 共用）

| 操作 | 參數 | 說明 | 錯誤 |
|---|---|---|---|
| `pwrite`／`pread`／`lseek` | 位置、長度 | 存取 1 MB DMA buffer；最前面 300 KB 同時是 HDMI 畫面記憶體 | 讀到結尾回傳 0、寫超過結尾 `-ENOSPC`；`-EFAULT` |
| `ioctl(AXICRYPT_RUN)` | `struct axicrypt_op` | 設定 → start → 睡到中斷 → 回傳 `cycles` | 下表 |
| `ioctl(AXICRYPT_DISP)` | bit0 開關、bit1～2 同 DISP | 第一次開顯示時用 I2C 設定 ADV7511 | `-EIO`（ADV7511 沒回應） |
| `ioctl(AXICRYPT_GET_IO)` | — | 回傳 IO 暫存器 | — |
| `ioctl(AXICRYPT_SET_LED)` | [7:0] | 寫 LED | — |
| `ioctl(AXICRYPT_I2C)` | `寫?<<16 \| reg<<8 \| val` | 讀寫 ADV7511 暫存器（現場調整用） | `-EIO` |
| `ioctl(AXICRYPT_FRAMES)` | — | 回傳 FRAMES | — |
| 其他 ioctl 號碼 | | | `-ENOTTY` |
| `insmod` 參數 | `base=0x43C00000 gic_irq=61` | 換板子、換位址不用重編 | — |

`struct axicrypt_op` 的檢查（user 傳進來的值不能直接寫進硬體）：

| 欄位 | 合法範圍 | 不合法 |
|---|---|---|
| `mode` | 0（LFSR）、1（XTEA） | `-EINVAL` |
| `key[0]` | LFSR 時不能是 0（全 0 的 LFSR 永遠輸出 0） | `-EINVAL` |
| `burst` | 2、4、8、16 | `-EINVAL` |
| `maxout` | 1～4，且 `burst × maxout ≤ 64`（FIFO 大小） | `-EINVAL` |
| `offset` | 128 的倍數 | `-EINVAL` |
| `bytes` | `burst × 8` 的倍數、> 0、`offset + bytes ≤ 1 MB` | `-EINVAL` |
| `gap` | ≤ 65535 | `-EINVAL` |
| 等中斷 | 1 秒 + 慢動作的停頓時間 | `-ETIMEDOUT` |

### 1.10 app（`axicrypt`）

```
./axicrypt demo demo.ppm [--order N] [--net]      HDMI demo（按鈕操作；--net 同時傳給筆電的 netview.py）
./axicrypt file xtea 3 plain.ppm enc.ppm           檔案加解密（第 3 把 key）；再做一次就解回來
./axicrypt bench                                   PPA 量測：12 種 burst／maxout 組合 + CPU，結果逐 byte 比對
./axicrypt disp 1 [order]、./axicrypt i2c 0x00     HDMI 除錯
```

回傳值：成功 0；`open /dev/axicrypt` 失敗、ioctl 失敗或比對不符時回傳 1。

### 1.11 驗證計畫（test script，開工前就定好）

| 編號 | 測什麼 | 腳本 | 通過條件 |
|---|---|---|---|
| T1 | 加解密正確、做兩次還原（LFSR、XTEA × 各種 burst／maxout／gap） | `sim/run.sh` | 和 golden 逐 beat 相同；第二次 = 原始資料 |
| T2 | AXI 協定 | 同上（記憶體模型 ready／valid 隨機、讀取延遲 24 clock） | `arlen ≤ 15`、不跨 4 KB、不碰範圍外、同時在路上的 burst ≤ maxout |
| T3 | FIFO 不會溢位 | 同上（maxout 7 × burst 16 > FIFO，寫入故意很慢） | 結果仍正確 |
| T4 | HDMI 輸出 | 同上 | 每個像素 = 畫面記憶體換算的 YCbCr、hsync 寬 96 |
| T5 | 中斷、I2C、按鈕開關、七段 | 同上 | 符合暫存器表 |
| T6 | XTEA 演算法本身 | `sim/model.py` | 通過 XTEA 標準測試向量 |
| T7 | app 的 CPU 版本 = golden | `sim/cpu_check.c` | 完全相同 |
| T8 | 上板：硬體 = CPU | `./axicrypt bench` | 每一行 `ok`、`BENCH_OK` |
| T9 | 上板：檔案解密後還原 | `board/crypt_run.ps1` | `match`、`RESTORE_OK` |
| T10 | 上板：HDMI demo | §8.3 | 螢幕出現圖片、顏色正確；按鈕加密 → 雜訊、再按 → 還原 |

### 1.12 限制

- LFSR 是線性的，只是教學用；XTEA 是真正的加密演算法，但 64-bit block 以現在的標準偏小，這裡的重點是硬體架構。
- CTR 模式的 counter 每次都從 0 開始：同一把 key 加密兩張不同的圖，會用到同一串亂數（實務上要再加一個隨機的 nonce）。
- HDMI 固定 640×480，畫面記憶體 320×240（放大 2 倍）。螢幕會把 4:3 拉成全螢幕，要在螢幕選單改成 4:3 才是原比例。
- 位址和中斷號沒有寫進 device tree，用 module 參數指定。
- **七段顯示器在這塊板子（Ver.B）上不會亮**：RTL、腳位、模擬都做了，但 Ver.B 有兩位數、多了位選電路，位選腳不在手冊（V1.2）上，所以 key 改看終端機輸出。

---

## 2. Analysis（系統分析／Breakdown）

**為什麼加密適合做成硬體**：每個 byte 都要處理、資料量大、只要依序讀過一遍，而且運算固定。XTEA 每 8 byte 要做 32 輪、每輪約 20 個運算，CPU 一次只能做一個；硬體把 32 輪展開成 pipeline，每個 clock 都能出一個結果。真實的 SoC（手機、SSD 控制器）也都內建加密引擎，就是這個原因。

**為什麼要自己去 DDR 搬資料（DMA）**：如果由 CPU 一個一個寫進 IP 的暫存器，速度會被 CPU 卡住。IP 自己當 AXI Master 用 burst 讀寫 DDR（課堂上的 **Type 1 DMA**），CPU 只要交代起點、長度和 key，**等待期間 CPU 是空閒的**。

**為什麼顯示也做成硬體**：螢幕每秒要 60 張畫面，掃描時序必須準確到每個像素，只能用硬體做。顯示控制器直接讀加密引擎寫回的同一塊記憶體，螢幕上看到的就是 DDR 裡真正的資料。

**軟體留下來的部分**：解析圖檔、比對結果、按鈕邏輯、ADV7511 的 I2C 設定（只在開機做一次）。

| 方塊 | 放在 | 輸入 | 輸出 |
|---|---|---|---|
| 加密 DMA（AXI4 Master） | PL | ADDR、NUM、BURST、MAXOUT、start | DDR 讀寫、done、CYCLES |
| 亂數產生（XTEA pipeline／LFSR） | PL | KEY、MODE | 每 clock 一個 64-bit 亂數 |
| HDMI 顯示（AXI4 Master） | PL | FB、DISP | DDR 讀取、RGB＋sync → ADV7511 |
| AXI-Lite Slave | PL | CPU 讀寫 | 以上的設定和狀態、按鈕開關、七段、irq |
| GIC + driver | PS／kernel | irq | 喚醒 app；DMA buffer ↔ user space；I2C |
| app（`axicrypt`） | PS／user | 按鈕、圖檔 | 呼叫硬體、CPU 比對、LED |

---

## 3. Design（設計）

### 3.1 架構

![系統架構](docs/arch.png)

- **一個 AXI4-Lite Slave**（CPU 經 M_AXI_GP0 讀寫暫存器）、**兩個 AXI4 Master**（加密 DMA 經 S_AXI_HP0 讀寫 DDR；HDMI 顯示經 S_AXI_HP1 只讀 DDR）。
- 兩個 Master 走不同的 HP port，加密時大量讀寫 DDR 也不會讓螢幕掉畫面。
- 加密 DMA 和顯示控制器讀寫的是**同一塊 DDR**：加密引擎寫回的瞬間，下一個畫面就顯示出來。

### 3.2 Vivado Block Design

![Vivado block design](docs/bd.png)

整個 block design 由 `vivado/build_bit.tcl` 產生（**BD 也是 code**，不用在 GUI 手動接線）：

| 元件 | 設定 | 作用 |
|---|---|---|
| `ps7`（ZYNQ7 Processing System） | 套用板子的 DDR3 設定；開 M_AXI_GP0、S_AXI_HP0、S_AXI_HP1（64-bit）、IRQ_F2P；FCLK0 = 100 MHz | CPU、DDR 控制器、中斷 |
| `crypt`（module reference：`crypt_ip.v`） | — | 本專案的 IP，Vivado 依照 port 名稱自動認出 `s_axi`、`m_axi`、`v_axi`、`iic`、`irq` 介面 |
| `ps7_axi_periph`（AXI Interconnect） | 1 master → 1 slave | GP0 → crypt 的暫存器（含 AXI3 ↔ AXI4-Lite 轉換） |
| `axi_mem_intercon`、`axi_mem_intercon_1` | 1 → 1 | crypt 的兩個 Master → HP0、HP1（AXI4 → AXI3，burst ≤ 16 不需要拆） |
| `rst_ps7_100M`（Processor System Reset） | — | 把 PS 的 reset 同步到 100 MHz |
| 外部 port | `led`、`btn`、`sw`、`seg`、`hdmi_d`、`hdmi_hs/vs/ck`、`hdmi_iic` | 接到 `vivado/pins.xdc` 的腳位 |

位址：`crypt/s_axi` = `0x43C0_0000`（128 byte）；兩個 Master 看得到整個 DDR（`0x0000_0000`～`0x3FFF_FFFF`）。

### 3.3 按一下按鈕的流程（MSC）

![按一下 BTNC 的流程](docs/seq.png)

app 用 ioctl 交代工作後就在 driver 裡睡覺，等中斷叫醒；在這段時間裡 CPU 是空閒的。顯示控制器不受加密影響，一直讀畫面。

### 3.4 加密 DMA（`rtl/crypt_dma.v`）：讀和寫同時進行

![crypt_dma 內部](docs/dma.png)

- AXI 的讀、寫通道本來就是分開的，所以讀下一批的同時可以寫回上一批。
- **先預留 FIFO 空位才送 AR**：資料回來時一定放得下，讀通道不會因為寫回端慢而塞住。
- **MAXOUT** 限制同時在路上的 burst 數：讀寫可以重疊，又不會超過 FIFO 能承受的量（`burst × maxout ≤ 64`）。
- `valid` 拉高後保持到 `ready`，不依賴 `ready` 產生 `valid`（AXI 的相依規則）。
- burst ≤ 16 拍（HP port 是 AXI3）；位址 128 byte 對齊，一個 burst 最多 128 byte，不會跨 4 KB 邊界。

![讀寫重疊的效果](docs/overlap.png)

同一段資料：只允許 1 個 burst 在路上時，「讀 → 寫 → 等回應」一個接一個排隊；允許 4 個時，下一批的讀取和上一批的寫回同時進行，延遲互相重疊。

### 3.5 XTEA 亂數 pipeline（`rtl/xtea_ks.v`）

![XTEA 64 級 pipeline](docs/xtea.png)

XTEA 一輪有兩次 Feistel（各 2 個串接的 32-bit 加法），32 輪共 64 次。每次 Feistel 放一級，共 **64 級**，每級的 sum 和要用哪個 key word 在合成時就決定好了（常數）。

| 做法 | 每 8 byte 幾個 clock | 面積 |
|---|---|---|
| 1 級重複用 64 次 | 64 | 小 |
| **64 級展開（本設計）** | **1** | 約 4,000 FF + 192 個加法器 |

### 3.6 HDMI 顯示控制器（`rtl/disp.v`）

![HDMI 時序和行緩衝](docs/hdmi.png)

- 掃描計數器 `h`（0～799）、`v`（0～524），每 4 個 clock 前進一個像素。
- 兩條行緩衝（BRAM，ping-pong）：顯示第 2n、2n+1 條輸出線時用第 n 條來源線，第 2n+1 條開始時去讀第 n+1 條（10 個 16-beat burst，時間很充裕）。
- 輸出前把 RGB 轉成 YCbCr（3 組常數乘加，多一級暫存器）：`Y = 16 + (66R + 129G + 25B) / 256`、`Cb = 128 + (−38R − 74G + 112B) / 256`、`Cr = 128 + (112R − 94G − 18B) / 256`。因為畫面水平放大 2 倍，相鄰兩個輸出像素來自同一個原始像素，4:2:2 不會損失顏色。
- 板子沒有接 ADV7511 的 DE 腳，改用 ADV7511 內建的 DE 產生器（driver 用 I2C 設定 sync 之後第幾個像素開始算畫面）。

### 3.7 Driver 和 DMA buffer

- `dma_alloc_coherent` 配 1 MB 實體連續記憶體，CPU 端是 uncached，所以 IP 寫回之後 CPU 讀到的一定是新資料，**不需要自己 flush／invalidate cache**。
- 同一塊 buffer 的最前面 300 KB 就是 HDMI 的畫面記憶體：app `pwrite` 一張圖進去，螢幕就顯示；IP 對這塊加密，螢幕就變雜訊。

---

## 4. Code

| 檔案 | 內容 |
|---|---|
| `rtl/crypt_ip.v` | 頂層：AXI4-Lite Slave 暫存器、done／irq、按鈕開關同步、七段解碼、I2C 腳位（Vivado block design 用 module reference 放進去） |
| `rtl/crypt_dma.v` | 加密 DMA：讀寫重疊的狀態機、64-beat FIFO、LFSR |
| `rtl/xtea_ks.v` | XTEA-CTR 亂數產生器（64 級 pipeline） |
| `rtl/disp.v` | HDMI 顯示控制器 |
| `vivado/build_bit.tcl` | Block design（**BD 也是 code**）：PS7、HP0、HP1、中斷、AXI interconnect、位址，一路做到 bitstream 和報告；timing 沒過或 I2C 腳不是 IOBUF 就直接失敗 |
| `vivado/pins.xdc` | 腳位（手冊 §4.13～4.14） |
| `sw/axicrypt_drv.c` | Linux driver |
| `sw/axicrypt.c` | app：`demo`、`file`、`bench`；CPU 版本 `cpu_xtea()`、`cpu_lfsr()` |
| `sim/model.py` | golden model + 測試資料 |
| `sim/tb.v` | testbench（兩個 AXI slave 記憶體模型） |

**改規則時要一起改的地方**：加密規則同時存在 `rtl/`、`sim/model.py`、`sw/axicrypt.c`；暫存器表同時存在 `rtl/crypt_ip.v` 和 `sw/axicrypt_drv.c`。

---

## 5. Verification（驗證）

### 5.1 RTL 模擬（T1～T6）

```sh
sh sim/run.sh        # model.py 產生測試資料 → iverilog → vvp
```

256 beat（2 KB）隨機資料。記憶體模型可以同時收很多個讀寫要求，讀取有 24 clock 延遲（模擬 DDR），ready／valid 再加隨機延遲。

| 項目 | 預期 | 實際 |
|---|---|---|
| LFSR 加密一次 | 和 golden 逐 beat 相同 | 0 mismatch ✅ |
| LFSR 再做一次 | 回到原始資料 | 0 mismatch ✅ |
| LFSR × burst 2/4/8/16 × maxout 1/4 | 和 golden 相同 | 全部 0 mismatch ✅ |
| XTEA 加密一次、再做一次 | 相同、還原 | 0 mismatch ✅ |
| XTEA × (16,1)、(2,2)、慢動作 (8,3,gap 40) | 和 golden 相同 | 全部 0 mismatch ✅ |
| maxout 7 × burst 16（> FIFO 64），寫入故意很慢 | FIFO 不溢位，結果正確 | 0 mismatch ✅ |
| 同時在路上的 burst | ≤ maxout | maxout 4 時實際 4 ✅ |
| 忙的時候再 start | 被忽略 | ✅ |
| 範圍外的記憶體 | 不被動到 | ✅ |
| HDMI：每個像素、hsync 寬度 | = 畫面記憶體換算的 YCbCr、96 | 0 mismatch、96 ✅ |
| 中斷、按鈕開關、七段、I2C | 符合暫存器表 | ✅（七段只在模擬確認，上板見 §1.12） |
| 結論 | | `PASS` |

**測試本身有沒有用**：故意把 RTL 改壞再跑，確認測試抓得到：

| 改壞的地方 | 結果 |
|---|---|
| XTEA 的 key 選擇（`(S>>11)&3` 改成 `(S>>10)&3`） | FAIL ✅ |
| 拿掉「在路上的 burst < maxout」 | FAIL ✅ |
| 拿掉「FIFO 空位 ≥ burst」 | FAIL ✅（一開始沒抓到，補了 T3 才抓到） |
| `wlast` 晚一拍 | FAIL ✅（timeout） |
| HDMI 一個 beat 裡取錯半邊像素 | FAIL ✅ |
| HDMI 少讀最後一條來源線 | FAIL ✅ |

### 5.2 CPU 版本（T6、T7）

```sh
python sim/model.py sim     # 先檢查 XTEA 標準測試向量（497df3d072612cb5）
# WSL，在 sim/ 裡：
gcc -o /tmp/cpu_check cpu_check.c && /tmp/cpu_check
# cpu_lfsr: words=512 mismatches=0 -> PASS
# cpu_xtea: words=512 mismatches=0 -> PASS
```

### 5.3 上板（2026-12-10）

| 項目 | 預期 | 實際 |
|---|---|---|
| insmod → lsmod | 看得到 `axicrypt_drv` | ✅ `axicrypt: loaded, major=245 minor=0, GIC 61 -> irq 166, buffer @ 0x38100000 (1024 KB)` |
| `/dev/axicrypt` | char device | ✅ `crw------- 245, 0` |
| T8 bench：12 種組合 | 全部和 CPU 相同 | ✅ 全部 `ok`、`BENCH_OK` |
| T9 檔案加解密 | `match`、`RESTORE_OK` | ⏳ |
| T10 HDMI demo | 螢幕出現圖片、按鈕加解密 | ⏳ |
| rmmod → 再執行 app | `open` 失敗、回傳 1 | ⏳ |

---

## 6. PPA

### 6.1 Performance：memory access（上板，512 KB）

最後的設定（burst 16、maxout 4）和 CPU（ARM Cortex-A9 667 MHz）比較：

| | IP 時間 | 頻寬 | CPU 時間 | CPU 頻寬 | 硬體 / CPU |
|---|---|---|---|---|---|
| **XTEA-CTR** | 0.88 ms | **594 MB/s** | 55.3 ms | 9.5 MB/s | **62.7 倍** |
| **LFSR** | 0.88 ms | **593 MB/s** | 2.01 ms | 260 MB/s | **2.3 倍** |

（頻寬 = 處理的資料量 ÷ 時間；匯流排上實際是讀＋寫兩倍的流量。）

記憶體存取方式對頻寬的影響（`./axicrypt bench`，LFSR；XTEA 的數字幾乎相同）：

![PPA：burst 和 maxout 對頻寬的影響](docs/ppa.png)

**分析**：
1. **運算量完全不影響速度**：XTEA 每 8 byte 要 32 輪，LFSR 只要一次移位，但硬體的時間一樣（0.88 ms）。pipeline 讓 XTEA 每個 clock 都出一個結果，**瓶頸完全在記憶體存取**。CPU 則相反，XTEA 比 LFSR 慢 27 倍。
2. **burst 長度**：每次 AXI 交易都要付一次固定延遲（送位址 → 等 DDR 回第一筆資料）。burst 越長，這個延遲分攤到越多資料上：burst 2 → 16，頻寬 140 → 593 MB/s。
3. **同時在路上的 burst 數（maxout）**：只允許 1 個時，延遲一個接一個排隊；允許 4 個時，延遲互相重疊、讀寫同時進行。同樣 burst 16，maxout 1 → 4 頻寬變成 3.5 倍（171 → 593 MB/s）。
4. **離上限還有多遠**：593 MB/s 是讀、寫各 800 MB/s 理論上限的 74%。剩下的來自 DDR 本身的延遲和讀寫切換；FIFO 加大到 128 beat、maxout 8 可能還能再提高（未量測）。
5. **CPU 是空閒的**：IP 在跑的時候 app 在 ioctl 裡睡覺，CPU 可以去做別的事。

### 6.2 Area 和 Power（Vivado，`build/utilization_hier.rpt`、`build/power.rpt`）

Timing：100 MHz 下 **WNS = +1.618 ns**（通過；`build/timing.rpt`）。

| 模組 | LUT | FF | BRAM | 動態功耗 |
|---|---|---|---|---|
| crypt_ip 合計 | 6,004 | 5,066 | 1 | 81 mW |
| └ 加密 DMA + XTEA pipeline（`crypt_dma`） | 4,642 | 4,536 | 0 | |
| └ HDMI 顯示（`disp`） | 434 | 203 | 1（行緩衝） | |
| AXI interconnect（HP0 + HP1 + GP0） | 821 | 1,030 | 0 | |
| **整個 PL** | **6,840（12.9%）** | **6,129（5.8%）** | **1（0.7%）** | 晶片總功耗 1.80 W（大部分是 PS 和 DDR） |

- 面積的大頭是 XTEA 的 64 級 pipeline：用面積換「每個 clock 一個結果」，這就是加密比 CPU 快 62.7 倍的代價。
- 資料寬度和 HP port 一樣是 64-bit，HP0 的 interconnect 不需要寬度轉換。

---

## 7. Driver 內部說明（`sw/axicrypt_drv.c`）

| 項目 | 位置 | 說明 |
|---|---|---|
| module name | `DRV_NAME "axicrypt"`；`.ko` 檔名 `axicrypt_drv` | `lsmod` 顯示 `axicrypt_drv`，裝置是 `/dev/axicrypt` |
| MAJOR／MINOR | `alloc_chrdev_region(&devno, 0, 1, …)` | 動態分配 major，minor 0；`open()` 用 `imajor`／`iminor` 取出並印在 dmesg |
| char device 註冊 | `ac_init` | `alloc_chrdev_region` → `cdev_init`（綁 `ac_fops`）→ `cdev_add` → `class_create` + `device_create`；失敗用 `goto` 反向釋放 |
| file operations | `ac_fops` | `read`／`write` 用 `copy_to_user`／`copy_from_user` 存取 DMA buffer；`llseek` 用 `fixed_size_llseek`；`ioctl` 見 §1.9 |
| 參數檢查 | `ac_run` | mode、key、burst、maxout、burst × maxout ≤ 64、offset／長度對齊和範圍，不合法回 `-EINVAL`（user 傳進來的值不能直接寫進硬體） |
| ISR installation | `irq_create_of_mapping`（GIC 61 → SPI 29）+ `request_irq` | Init 順序：① 關 IER → ② 清殘留 done → ③ 安裝 ISR → 配 DMA buffer → ④ 開 IER |
| ISR | `ac_isr` | 讀 STATUS 確認是自己的 → W1C 清 done（irq 線才會放掉）→ `complete()` 叫醒 ioctl |
| critical section | `DEFINE_MUTEX(lock)` | DMA buffer、「設定 → start → 等中斷」、I2C 同一時間只能有一個 process 做。會睡覺，所以用 mutex 不用 spinlock。等中斷**不用** interruptible 版本：被 Ctrl-C 打斷就放開 mutex 的話，DMA 還在讀寫時別的 process 就能改 buffer |
| timeout | `ac_run` | 1 秒加上慢動作的停頓時間 |
| I2C | `adv_write`／`adv_read` | 軟體 bit-bang 約 100 kHz，只在第一次開顯示時設定 ADV7511 |
| 卸載 | `ac_exit` | 先關中斷、**先停顯示控制器**（它會一直讀 buffer）再釋放 DMA buffer |

---

## 8. 建置與 Demo

### 8.1 建置（筆電）

```sh
sh sim/run.sh                                # 1. 模擬
sh vivado/build_pl.sh                        # 2. bitstream → build/axicrypt_pl.bin.gz（約 12 分鐘）
wsl bash sw/build_wsl.sh                     # 3. driver + app → build/4.0.0/
KDIR=~/linux-xlnx wsl bash sw/build_wsl.sh   #    4.19 的卡用這個
python pc/crypt_demo.py prep 照片 --demo      # 4. demo 用的 320×240 圖 → build/crypt/demo.ppm
```

### 8.2 開機、傳檔、載入

1. 板子上電，在 U-Boot 停用原本 HDMI 設計的 device tree 節點（只改記憶體，不寫 SD 卡）。板子已經開機的話，關掉 PuTTY 執行 `powershell -File board\uboot_boot.ps1`，會自動重開機並完成這一步。
2. 登入後關掉 PuTTY，執行 `powershell -File board\push.ps1`，檔案會放到 `/root/axicrypt/`（約 6 分鐘）。
3. 板子上：`cd /root/axicrypt && sh start.sh`（換 PL → `insmod`）。

### 8.3 Demo 流程

| # | 做什麼 | 看到什麼 | 證明什麼 |
|---|---|---|---|
| 1 | 架構圖（§3.1） | 兩個 AXI Master 共用 DDR | 硬體架構 |
| 2 | `sh start.sh` | 換 PL、`insmod`、`lsmod`、`/dev/axicrypt`、dmesg 的 major/minor、GIC 61 | driver 掛載 |
| 3 | `./axicrypt demo demo.ppm` | 螢幕出現照片 | HDMI 顯示控制器在讀 DDR |
| 4 | SW3～0 撥到 3，按 BTNC | 七段顯示 3（Ver.B 板子不亮）；螢幕瞬間變雜訊、LED 全亮；終端機印出 IP 時間、CPU 時間、倍數、「和 CPU 相同」 | 硬體加密 = CPU 結果，而且快很多 |
| 5 | 再按 BTNC | 螢幕變回原圖、LED 熄滅 | 同一把 key 再做一次就還原 |
| 6 | 按 BTNC 加密 → 撥到 4 → 再按 BTNC | 還是雜訊（另一種） | 用錯的 key 解不回來 |
| 7 | SW7 往上撥，按 BTNC | 雜訊**從上往下一條一條掃過去**（約 3 秒） | 看得見 DMA 一批一批搬資料 |
| 8 | 按 BTND 結束，執行 `./axicrypt bench` | §6.1 的表 | PPA |
| 9 | `rmmod axicrypt_drv` → `./axicrypt bench; echo $?` | `open /dev/axicrypt` 失敗、`1` | 拔掉 driver 一定失敗 |

---

## 9. 開發歷程與遇到的問題

### 9.1 開發歷程

每一版都上板實測，根據數字決定下一步怎麼改。

| 版本 | 做了什麼 | 上板結果 | 問題在哪 → 下一步 |
|---|---|---|---|
| v1 | 加解密 IP：32-bit、LFSR；讀完一批才寫、寫完才讀下一批 | 400×400 彩色圖（480 KB）：**IP 5.49 ms（87 MB/s），CPU 1.93 ms（248 MB/s）**，硬體還是慢 2.8 倍 | ① 每次讀寫都在等 DDR 的延遲，完全沒有重疊；② LFSR 只要一次移位，CPU 算得很快 |
| v2 | 解決 ①：資料寬度改 64-bit、讀寫重疊（FIFO + MAXOUT） | LFSR **593 MB/s，CPU 的 2.3 倍** | 硬體已經被記憶體頻寬限制住，但 LFSR 對 CPU 太簡單，差距不大 |
| v3 | 解決 ②：換成真正的加密演算法 XTEA，32 輪展開成 64 級 pipeline | XTEA **594 MB/s**（和 LFSR 一樣快），CPU 只有 9.5 MB/s → **62.7 倍** | 運算量不再影響硬體速度，這才是加密適合做成硬體的原因 |
| v4 | 加上 HDMI 顯示控制器（第二個 AXI Master），按按鈕直接在螢幕上看到加解密 | 有畫面，但 I2C 不通、顏色全錯 | 見下表：I2C 腳接成 OBUF、板子沒接 ADV7511 的 D24～D35 |

從 v1 學到的：**硬體不會自動比 CPU 快**。CPU 有 cache、時脈是 PL 的 6.7 倍；PL 的優勢在「同時做很多事」，要讓 DDR 的延遲互相重疊、把運算展開成 pipeline，才發揮得出來。

### 9.2 遇到的問題

| 問題 | 原因 | 解法 |
|---|---|---|
| ADV7511 的 I2C 讀回來全是 0 | Verilog 寫 `inout`，block design 卻把它接成只能輸出的 OBUF：線放不開、也讀不到 | 改用 Xilinx 標準的 IIC 介面（`scl_i`／`scl_o`／`scl_t`），IOBUF 由 Vivado 產生；`build_bit.tcl` 加檢查，不是 IOBUF 就報錯 |
| `insmod` 失敗：`Unknown symbol __aeabi_uldivmod` | ARM 的 kernel 不能直接做 64-bit 除法 | 改用 `div_u64()` |
| Vivado 自動連線失敗 | 腳位名稱 `hdmi_clk` 被 Vivado 當成時脈介面 | 改名 `hdmi_ck` |
| 板子沒接 ADV7511 的 DE 腳 | 手冊的 HDMI 腳位表沒有 DE | 用 ADV7511 內建的 DE 產生器（I2C 設定） |
| HDMI 有畫面但顏色全錯：黑色變紅、白色變淡黃 | 畫 8 條純色色條比對，發現「顯示的紅色永遠是滿的」。查手冊表 14：板子只把 ADV7511 的 D0～D23 接到 FPGA，24-bit RGB 要用到沒接的 D24～D35 | 改送 YCbCr 4:2:2（只要 16 條線），RTL 裡做 RGB → YCbCr，ADV7511 用內建 CSC 轉回 RGB |
| 改成 YCbCr 之後顏色還是錯，而且每次調整的結果對不起來 | 三個問題疊在一起：① 輸入格式（style、對齊、clock delay）跟板子的接法不合，ADV7511 在資料變化時取樣；② Y／C、Cb／Cr 的順序相反；③ CSC 結果超過 0～255 時會繞回（黑變白），0x18 的 bit0 也寫不掉 | 照 ADI kernel 裡 ZedBoard 的 device tree 設定 0x16、0x48、0xBA；用 DISP 暫存器的 order 位元現場對調（不用重建）；自己算 BT.601 係數、輸出壓在 4～251，並補償那個 bit。用「灰階 + 色條」測試圖逐步確認 |
| 七段完全不亮，但原廠的 PL 兩位都會亮 | 手冊 V1.2 只畫了一位、直接接 3.3V；板子是 Ver.B，有兩位和電晶體 Q1／Q3，多了位選腳，手冊沒寫。原廠的 device tree、`/boot` 都查不到腳位；把沒用到的腳改成弱上拉也沒亮 | 沒解決，列在限制。要拿到 Ver.B 的電路圖或原廠的 `.xdc` 才能加 |
| 螢幕把 640×480 拉成全螢幕 | 螢幕收到 4:3 訊號時預設拉伸到 16:9 | 不是電路的問題；在螢幕選單把比例改成 4:3 |
| 課堂 Debian 卡的 PL 是 HDMI 設計，換 PL 時會當機 | 原本的 driver 佔著中斷和時脈 | U-Boot 停用原本的節點、`pl_swap.sh` 先拿住 FCLK0 再寫 PL |
| timing 沒過（兩次） | ① 加密 DMA：讀進來的資料經過運算才進計數器；② HDMI：BRAM 輸出直接接 YCbCr 的乘加（WNS −0.195 ns） | 各加一級 pipeline 暫存器。HDMI 每個像素有 4 個 clock，多一級不影響輸出時間 |
| 測試沒抓到「拿掉 FIFO 空間檢查」的錯 | 原本的測試案例都不會讓 FIFO 滿 | 補一個 maxout 7、寫入故意很慢的案例 |

---

## 10. AI 使用說明

這個專案先寫好**規格（§1）、分析（§2）、設計（§3）**，再交給 AI（Claude）依照這些文件產生 RTL、testbench、golden model、driver、app、電腦端工具和建置腳本。

| 階段 | 我做的 | AI 做的 |
|---|---|---|
| 題目 | 一人一組、訂難度上限；從候選題目中選定，後來決定改成以影像加解密為主題；提供測試照片 | 提出候選題目並分析各自的硬體理由 |
| 規格／設計 | 確認功能；要求支援彩色和較大的圖；提出「按板子按鈕加密、再按一次解密」的 demo；決定用 HDMI 螢幕顯示、指撥開關選 key、七段顯示 key、LED 顯示狀態；硬體比 CPU 慢時決定兩種改進都做 | 整理暫存器表、加密規則、MSC、狀態機；分析硬體比 CPU 慢的原因並提出讀寫重疊和 XTEA 兩種改法 |
| 程式 | 審閱、上板操作（接線、螢幕、按鈕） | 依規格產生全部程式碼 |
| 驗證 | 上板確認螢幕畫面和按鈕操作 | 設計測試案例；用「故意改壞 RTL」確認測試有效；上板量測 PPA、找出 I2C 和 kernel 除法的問題 |

心得：規格把規則寫到每一個 bit（XTEA 的 counter 怎麼排、LFSR 的 taps、little endian），RTL、Python、C 三份實作才會一致；三份再互相比對（模擬比 golden、`cpu_check` 比 golden、上板硬體比 CPU），任何一份寫錯都會被抓出來。
