# HW3：Linux掛載

| 項目 | 內容 |
|---|---|
| 開發板 | E-Elements EGO-XZ7（Zynq-7020，XC7Z020-1CLG484，雙核 Cortex-A9） |
| SD 卡 | 課堂發的 SD 卡：U-Boot（PetaLinux）＋ ADI Linux kernel `4.0.0` ＋ Debian 8 |
| 題目 | **基本**：透過 SD 卡開機，用現成的 ① kernel image、② FS 把 Linux 跑起來<br>**Bonus**：自己 build ① Bootloader、② kernel、③ FS，附 source URL |
| 完成項目 | 基本要求；並在 Bootloader 中手動下指令載入 kernel／device tree 開機 |

---

## 1. Zynq 從 SD 卡開機的流程

```
上電
 └► Boot ROM（晶片內建）：讀 SW8 的開機模式，決定從 SD 卡開機
     └► FSBL：初始化 DDR、時脈、MIO，載入 bitstream 到 PL
         └► U-Boot（Bootloader）：互動式 console，把 kernel、device tree 載入 DDR
             └► Linux kernel：掛載 rootfs（Debian）
                 └► login:
```

| 階段 | 存放位置 | 這張卡上的檔案 |
|---|---|---|
| FSBL ＋ bitstream ＋ U-Boot | SD 卡 FAT32 分割區 | `BOOT.BIN`（Boot ROM 只認這個檔名） |
| kernel ＋ device tree | SD 卡 FAT32 分割區 | `image.ub`（PetaLinux 的 FIT 格式，內含 `kernel@1`、`fdt@1`、`conf@1`） |
| rootfs | SD 卡 | Debian 8 |

---

## 2. 硬體設定

### 2.1 開機模式：SW8 設為 SD 開機

| SW8 | 功能 | 設定 |
|---|---|---|
| 1 | MIO[2]：JTAG 模式 | 1 |
| 4、3、2 | MIO[5:3]：開機模式（000 = JTAG、100 = QSPI、**110 = SD**） | **110** |
| 5 | MIO[6]：PS PLL | 0 |

HW2 用 JTAG 模式燒錄時改成 000，HW3 要改回 110。

### 2.2 Console：USB-UART

- 板子上的 **J1**（USB-JTAG／UART 二合一，FTDI 晶片）用 Micro-USB 線接電腦。
- 若裝置管理員裡找不到 COM port，要在 FTDI 驅動程式的 channel B 設定裡勾選 **Load VCP**。
- PuTTY：Serial、**115200**、8N1、無流量控制。

---

## 3. 開機過程

### 3.1 正常開機

先打開 PuTTY 再上電，console 依序出現：

1. U-Boot 的版本與硬體資訊，接著 `Hit any key to stop autoboot`
2. 倒數結束，U-Boot 載入 `image.ub`，`Starting kernel ...`
3. Linux 開機訊息
4. `login:`，以 `root` / `root` 登入

### 3.2 Bootloader 畫面：在 U-Boot 中手動開機

倒數時按任意鍵，停在 U-Boot 的提示字元 `U-Boot-PetaLinux>`：

```
help                                   # 列出所有指令
printenv                               # 看環境變數（bootcmd、bootargs 等）
mmcinfo                                # SD 卡資訊
fatls mmc 0                            # 列出 FAT32 分割區的檔案
```

不用預設的 `bootcmd`，改成**手動**把 kernel 和 device tree 載入 DDR 再開機：

```
fatload mmc 0 0x10000000 image.ub          # 從 SD 卡讀 image.ub 到 DDR
imxtract 0x10000000 fdt@1 0x11800000       # 從 FIT 映像取出 device tree
fdt addr 0x11800000                        # 指定要操作的 device tree
fdt print /chosen                          # 看 bootargs
bootm 0x10000000 - 0x11800000              # kernel 從 image.ub 取，使用指定位址的 device tree
```

`bootm` 的三個參數依序是：kernel（這裡是整個 FIT 映像）、initrd（不使用，填 `-`）、device tree 位址。

在這個步驟可以用 `fdt` 指令**開機前修改 device tree**。HW4 就是在這裡把原本 PL（HDMI 設計）的節點 `fpga-axi@0` 設為 `disabled`，Linux 才不會去存取 PL，之後能安全地換成自己的 IP。

---

## 4. 驗證 Linux 已經跑起來

```sh
uname -a            # kernel 版本、armv7l
cat /proc/cpuinfo   # 兩顆 ARMv7 Processor（Cortex-A9）
free -m             # 記憶體大小
df -h               # 檔案系統
cat /proc/cmdline   # U-Boot 傳給 kernel 的 bootargs
ls /dev             # 裝置檔
```

`uname -r` 為 `4.0.0`（ADI linux `2015_R2`）。這個版本號很重要：HW4 的 driver（`.ko`）必須用同一版 kernel source 編譯，`insmod` 才會接受。
