# HW4：Linux Driver 掛載

| 項目 | 內容 |
|---|---|
| 開發板 | E-Elements EGO-XZ7（Zynq-7020，XC7Z020-1CLG484） |
| 板上系統 | 課堂發的 SD 卡：U-Boot（PetaLinux）＋ ADI Linux kernel `4.0.0` ＋ Debian 8 |
| 工具 | Vivado 2018.2（產生 bitstream）、WSL Ubuntu ＋ ARM gcc 8.3（交叉編譯 driver 和 app） |
| 題目 | 把 HW2.2 自己寫的 RTL IP（`btn_led_axi`）寫成 **driver module** 安裝到 Linux，再寫一支應用程式「開啟裝置檔 → 讀寫」 |

功能和 HW2 一樣：**LED 跑馬燈，按一下按鈕暫停、再按一下繼續**。差別是 HW2 由 bare-metal 的 `main.c` 一手包辦，HW4 拆成兩半：碰硬體的部分（暫存器、中斷）放進 kernel 裡的 driver，功能邏輯（跑馬燈、暫停）放在 user space 的 app。

```
HW4/
├── README.md        本報告
├── btnled.c         driver 原始碼（char device + ISR）
├── btnled.h         ioctl 命令定義（driver 和 app 共用）
├── app.c            應用程式原始碼
├── Makefile         編譯 btnled.ko 和 app
├── k40/
│   ├── btnled.ko    編譯好的 driver（對應板上 kernel 4.0.0）
│   └── app          編譯好的應用程式（static）
├── rtl/
│   ├── btn_led_axi.v  HW2 RTL 版自行設計的 AXI4-Lite IP（沒有修改）
│   └── pins.xdc       LED、按鈕腳位
└── scripts/
    ├── build_bit.tcl      Vivado batch：用 rtl/ 的 IP 產生 bitstream
    ├── setup_wsl_40.sh    WSL：準備 4.0.0 kernel source 並編譯 driver／app
    ├── board40_config.gz  板子的 kernel config（/proc/config.gz）
    ├── pl_swap.sh         板子上：動態把 PL 換成自己的 IP
    └── btnled_pl.bin.gz   pl_swap.sh 載入的 bitstream
```

---

## 1. 系統架構

```
 user space   app ── open / read / write / ioctl ──┐
                                                    │  /dev/btnled（裝置檔，major 245, minor 0）
 ───────────────────────────────────────────────────┼──────────────────────────
 kernel       btnled.ko：btnled_fops ◀──────────────┘
                 │ iowrite32 / ioread32（ioremap 後的虛擬位址）        ▲ ISR
 ────────────────┼─────────────────────────────────────────────────────┼────────
 PS             AXI GP0                                         GIC ID 61
 ────────────────┼─────────────────────────────────────────────────────┼────────
 PL             btn_led_axi @ 0x43C0_0000  ─────── irq ─▶ IRQ_F2P[0] ──┘
                 ├─ LED[7:0]
                 └─ BTNC
```

IP 的暫存器（`rtl/btn_led_axi.v`，HW2 RTL 版的 IP，硬體沒有改）：

| Offset | 名稱 | 存取 | 說明 |
|---|---|---|---|
| `0x00` | LED | RW | `[7:0]` 直接驅動 8 顆 LED |
| `0x04` | BTN | RO | `[0]` 按鈕目前狀態 |
| `0x08` | IER | RW | `[0]` 中斷開關 |
| `0x0C` | ISR | W1C | `[0]` 按鈕「按下」事件，寫 1 清除；`irq = IER & ISR` |

---

## 2. 編譯（Makefile）

driver 必須用**和板子相同版本**的 kernel source 與 config 編譯，否則 `insmod` 會因為 vermagic／modversions CRC 不符而拒絕載入。板子上是 ADI 的 `4.0.0`，所以：

1. 下載 ADI linux `2015_R2` 的 source，用板子 `/proc/config.gz` 匯出的 config，`make vmlinux` 產生 `Module.symvers`（`scripts/setup_wsl_40.sh` 全部自動做完）。
2. 用 Makefile 編譯：

```sh
make KDIR=~/linux-adi40 CROSS=~/gcc-arm-8.3/bin/arm-linux-gnueabihf-
# btnled.ko：obj-m，交給 kernel 的 build system 編
# app：-static 編譯，不用管板子上的 libc 版本
```

3. PL 的 bitstream：`scripts/build_bit.tcl` 用 `rtl/btn_led_axi.v` 建 block design（IP 接 M_AXI_GP0 於 `0x43C0_0000`，irq 接 IRQ_F2P[0]），再用 `bootgen -process_bitstream bin` 轉成可以從 Linux 載入的 `.bin`。

---

## 3. 板上操作流程

### 3.1 前置：把 PL 換成自己的 IP

課堂 SD 卡開機後，PL 裡是 ADI 的 HDMI 設計，沒有我的 IP；而且 HDMI 相關的 driver 會一直存取 PL，直接換 PL 會讓系統卡死。所以：

1. **U-Boot**：開機倒數時按任意鍵中斷，把 device tree 裡的 `fpga-axi@0` 停用後再開機（只改記憶體，不寫入 SD 卡）：
   ```
   fatload mmc 0 0x10000000 image.ub
   imxtract 0x10000000 fdt@1 0x11800000
   fdt addr 0x11800000
   fdt resize
   fdt set /fpga-axi@0 status disabled
   bootm 0x10000000 - 0x11800000
   ```
2. **Linux**：`sh /root/pl_swap.sh`（`scripts/pl_swap.sh`，與 `btnled_pl.bin.gz` 一起放到板子的 `/root`）：讓 FCLK0 保持開啟（100 MHz）、確認 GIC 61 沒人使用，再把 bitstream 寫進 `/dev/xdevcfg`，看到 `prog_done=1` 代表 PL 已經換成自己的 IP。

### 3.2 展示流程

| 步驟 | 指令 | 預期結果 | 實際結果 |
|---|---|---|---|
| 1 | `insmod btnled.ko` → `lsmod` | 看得到 `btnled` | ✅ |
| 2 | `ls /dev/` | 出現 `btnled` | ✅ |
| 3 | `./app` → `echo $?` | 跑馬燈、按鈕可暫停／繼續，回傳 `0` | ✅ |
| 4 | `rmmod btnled` → `lsmod` | `btnled` 消失 | ✅ |
| 5 | `./app` → `echo $?` | `open /dev/btnled: No such file or directory`，回傳 `1`（**必須失敗**） | ✅ |

`dmesg` 和中斷計數：

```
btnled: loaded, major=245 minor=0, GIC 61 -> irq 166
...
btnled: removed
```

`cat /proc/interrupts | grep btnled` 的次數會等於按鈕按下的次數，證明 ISR 確實有被觸發。

### 3.3 不用 app，直接用 shell 操作裝置檔

```sh
echo 0x55 > /dev/btnled     # write()：LED0、2、4、6 亮
cat /dev/btnled             # read()：每按一次按鈕印出累計次數，Ctrl-C 結束
```

---

## 4. Driver 內部說明（`btnled.c`）

### 4.1 Module name、MAJOR／MINOR number

- **module name**：`DRV_NAME` = `"btnled"`（`btnled.c:30`），`lsmod`、`/dev/btnled`、`/proc/interrupts` 用的都是這個名字。
- **MAJOR／MINOR**：存在 `dev_t devno`（`:38`）。`alloc_chrdev_region(&devno, 0, 1, DRV_NAME)`（`:197`）向 kernel **動態**要一個 major（板上拿到 245），minor 從 0 開始、共 1 個。major 用來找到 driver，minor 用來區分同一個 driver 管的多個裝置。
- `open()` 時用 `imajor(inode)`／`iminor(inode)`（`:84`）從 inode 取出 major／minor。
- `ls -l /dev/btnled` 開頭是 `c`（character device），顯示 `245, 0`。

### 4.2 Char device 註冊（`btnled_init`，`:196`～`:213`）

| 順序 | 函式 | 作用 |
|---|---|---|
| 1 | `alloc_chrdev_region` | 申請裝置編號（major／minor） |
| 2 | `cdev_init(&btnled_cdev, &btnled_fops)` | 把 file operations 綁到 cdev |
| 3 | `cdev_add` | 把 cdev 加進 kernel，從此這組編號對應到這個 driver |
| 4 | `class_create` ＋ `device_create` | 讓 udev 自動建立 `/dev/btnled` |

任何一步失敗都用 `goto` 依相反順序釋放已取得的資源（`:220`～`:230`）。`rmmod` 時 `btnled_exit`（`:234`）也是相反順序拆除。

### 4.3 File operations（`:156`）

`/dev/btnled` 不是真的檔案（大小 0、不佔儲存空間）。user 對它呼叫 `open`／`read`／`write`／`ioctl`，kernel 依它的 major 找到 `btnled_fops`，呼叫 driver 裡對應的函式：

| 操作 | driver 函式 | 做什麼 | app 用在哪 |
|---|---|---|---|
| `open` | `btnled_open`（`:81`） | 記下這個 fd 已看過的按壓次數 | 開啟裝置 |
| `read` | `btnled_read`（`:95`） | 沒有新的按鍵就**睡在 wait queue**，被 ISR 叫醒後回傳累計次數 | 等第一次按鈕才開始 |
| `write` | `btnled_write`（`:115`） | 字串轉數字後寫進 LED 暫存器 | 每 200 ms 更新跑馬燈 |
| `ioctl` | `btnled_ioctl`（`:132`） | `CLEAR` 歸零、`GET_BTN` 讀按鈕、`GET_COUNT` 讀次數（不等待） | 歸零；每輪檢查是否被按 |
| `seek` | `no_llseek`（`:163`） | 裝置沒有「檔案位置」，回傳 `-ESPIPE` | 示範 `Illegal seek` |
| `release` | `btnled_release`（`:89`） | 沒有要收的資源 | `close` |

ioctl 命令定義在 `btnled.h`，用 `_IO`／`_IOR` 巨集產生，driver 和 app 共用同一份。

**`copy_from_user`／`copy_to_user`**：kernel 不能直接解參照 user 傳進來的指標（位址空間不同，指標也可能不合法）。

- `write` 用 `copy_from_user`（`:122`）把 user 的字串搬進 kernel。
- `read` 和 `ioctl` 用 `copy_to_user`（`:109`、`:153`）把結果搬回 user。

這兩個函式都會檢查位址是否合法，失敗時回傳 `-EFAULT`。

**存取 IP 暫存器**：Linux 開了 MMU，不能像 HW2 那樣直接寫實體位址。`ioremap(0x43C00000, 0x10)`（`:173`）把實體位址映射成 kernel 虛擬位址，之後用 `iowrite32`／`ioread32` 讀寫。

### 4.4 ISR installation

- 這張 SD 卡的 device tree 沒有描述我的 IP，所以 driver 自己找到 GIC 節點，用 `irq_create_of_mapping` 把 **GIC ID 61**（SPI 29、high level）轉成 Linux 的 irq 編號（`:181`～`:191`），再用 `request_irq`（`:192`）安裝 ISR。
- Init 照課堂 driver 樣板的順序：① 關 IP 中斷（`:177`）→ ② 初始化暫存器、清掉殘留事件（`:178`～`:179`）→ ③ 安裝 ISR（`:192`）→ ④ 開 IP 中斷（`:215`）。
- `btnled_isr`（`:66`）：
  1. 讀 ISR 暫存器，確認是自己的 IP 發的中斷，不是就回 `IRQ_NONE`
  2. 寫 1 清除 ISR（W1C），irq 線才會放掉，否則會一直重複進中斷
  3. 按壓次數加一
  4. `wake_up_interruptible`（`:76`）叫醒睡在 `read()` 的程式
- 和 HW2 bare-metal 的差別：GIC 的 acknowledge（ICCIAR）、EOI（ICCEOIR）和中斷的 disable／enable 都由 Linux 的中斷子系統處理，driver 只負責 IP 本身。

### 4.5 Critical section

`presses`（按壓次數，`:49`）同時被兩邊存取：

- **ISR**（中斷 context）：加一
- **read／ioctl**（process context）：讀取、歸零

所以用 spinlock 保護（`:48`）：

| 位置 | 用法 | 原因 |
|---|---|---|
| process context（`:57`、`:139`） | `spin_lock_irqsave` | 拿鎖時**同時關閉本地中斷**；否則拿著鎖時被中斷打斷，ISR 又要同一把鎖，會 **deadlock** |
| ISR（`:72`） | `spin_lock` | 中斷 context 裡中斷本來就關著，用一般版即可 |

---

## 5. 應用程式（`app.c`）

1. `open("/dev/btnled")`，失敗就 `perror` 並 `return 1`（rmmod 後就會走這條路）。
2. `ioctl(CLEAR)` 歸零、`ioctl(GET_BTN)` 印出按鈕目前狀態、`lseek()` 示範不支援。
3. LED 全滅，`read()` **睡到第一次按按鈕**才開始。
4. 跑馬燈：每 200 ms `write()` 一次 LED，位置左移一格（循環）。
5. 每輪用 `ioctl(GET_COUNT)` 檢查次數，有變化就切換暫停／繼續；同一個 200 ms 內多出來的次數（按鈕彈跳）只算一次，效果等同 HW2 ISR 裡的去彈跳。
6. 切換 6 次後 LED 全滅、`close()`、`return 0`。

---

## 6. AI 使用說明

 driver 與 app 的程式碼、4.0 kernel 編譯問題的排查、動態載入 PL 的流程、序列埠傳檔腳本、IP。
