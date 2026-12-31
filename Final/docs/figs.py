"""README 用的圖：python docs/figs.py → docs/*.png

風格：淺灰紙底、深藍灰線條、只有 1～2 個重點用橘色；直角連線、不加陰影。
PPA 的數字是 2026-12-10 上板 `./axicrypt bench` 的實測值。
"""
import os

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.patches import FancyBboxPatch, Rectangle

HERE = os.path.dirname(os.path.abspath(__file__))
PAPER, PAPER2, INK, MUTED, SOFT, RULE = "#f5f5f5", "#ebebeb", "#2d3142", "#6b7080", "#a3a7b3", "#d0d2d8"
ACCENT, ACCENT_T, LINK = "#bf4520", "#f6e3dc", "#2f6f9f"
plt.rcParams.update({"font.family": ["Microsoft JhengHei", "DejaVu Sans"], "axes.unicode_minus": False})


def canvas(w, h, xmax, ymax):
    fig = plt.figure(figsize=(w, h), dpi=150, facecolor=PAPER)
    ax = fig.add_axes([0, 0, 1, 1])
    ax.set_xlim(0, xmax)
    ax.set_ylim(0, ymax)
    ax.axis("off")
    return fig, ax


def box(ax, x, y, w, h, name, sub=None, kind="node", fs=11):
    fc, ec, lw, ls = {
        "node": ("white", INK, 1.2, "-"),
        "focal": (ACCENT_T, ACCENT, 1.6, "-"),
        "zone": (PAPER2, SOFT, 1.0, "--"),
        "ext": ("white", MUTED, 1.0, "-"),
    }[kind]
    ax.add_patch(FancyBboxPatch((x, y), w, h, boxstyle="round,pad=0,rounding_size=0.8",
                                fc=fc, ec=ec, lw=lw, ls=ls, zorder=2 if kind != "zone" else 1))
    if kind == "zone":
        ax.text(x + 1, y + h - 1, name, ha="left", va="top", fontsize=fs, color=MUTED, weight="bold", zorder=3)
        return
    cy = y + h / 2 + (1.4 if sub else 0)
    ax.text(x + w / 2, cy, name, ha="center", va="center", fontsize=fs, color=INK, weight="bold", zorder=3)
    if sub:
        ax.text(x + w / 2, y + h / 2 - 1.8, sub, ha="center", va="center", fontsize=fs - 2.5, color=MUTED, zorder=3)


def wire(ax, pts, label=None, color=MUTED, dashed=False, lpos=0, loff=(0, 1.3), both=False):
    xs, ys = zip(*pts)
    ax.plot(xs, ys, color=color, lw=1.4, ls=(0, (5, 4)) if dashed else "-", zorder=1.5, solid_capstyle="butt")
    for (a, b), end in (((pts[-2], pts[-1]), True), ((pts[1], pts[0]), both)):
        if end:
            ax.annotate("", xy=b, xytext=a, arrowprops=dict(arrowstyle="-|>", color=color, lw=1.4,
                                                            mutation_scale=12, shrinkA=0, shrinkB=0), zorder=1.6)
    if label:
        (x0, y0), (x1, y1) = pts[lpos], pts[lpos + 1]
        ax.text((x0 + x1) / 2 + loff[0], (y0 + y1) / 2 + loff[1], label, ha="center", va="bottom",
                fontsize=8.5, color=color, zorder=3,
                bbox=dict(boxstyle="square,pad=0.15", fc=PAPER, ec="none"))


def fig_arch():
    fig, ax = canvas(12, 6.4, 120, 64)
    ax.text(2, 61.5, "系統架構：一個 AXI-Lite Slave、兩個 AXI4 Master", fontsize=15, color=INK, weight="bold", va="top")
    # PS
    box(ax, 2, 32, 32, 24, "PS：ARM Cortex-A9 + Linux 4.0", kind="zone")
    box(ax, 5, 43, 26, 8, "app：axicrypt", "按鈕輪詢、CPU 比對、LED")
    box(ax, 5, 34, 26, 7, "driver：/dev/axicrypt", "ioctl、ISR、mutex、I2C")
    wire(ax, [(18, 43), (18, 41)], both=True)
    box(ax, 2, 4, 32, 16, "DDR3", "1 MB DMA buffer（前 300 KB 是畫面）", kind="ext")
    # PL
    box(ax, 42, 4, 52, 52, "PL：crypt_ip（自己寫的 RTL）", kind="zone")
    box(ax, 46, 42, 20, 9, "AXI4-Lite Slave", "控制暫存器 0x43C0_0000")
    box(ax, 46, 22, 44, 14, "", kind="focal")
    ax.text(48, 33.5, "crypt_dma：加密 DMA", fontsize=11, color=ACCENT, weight="bold", va="center")
    ax.text(48, 29.5, "讀 → XOR 亂數 → 64-beat FIFO → 寫回", fontsize=8.5, color=INK, va="center")
    ax.text(48, 26.3, "讀寫同時進行，最多 4 個 burst 在路上", fontsize=8.5, color=MUTED, va="center")
    box(ax, 74, 25, 14, 9, "xtea_ks", "64 級 pipeline", fs=10)
    box(ax, 46, 8, 44, 10, "disp：HDMI 顯示控制器", "行緩衝（BRAM）→ 640×480@60 掃描")
    # 外部
    box(ax, 102, 42, 16, 9, "板子 IO", "按鈕、開關、LED", kind="ext", fs=10)
    box(ax, 102, 8, 16, 10, "ADV7511", "→ HDMI 螢幕", kind="ext", fs=10)
    # 連線
    wire(ax, [(31, 39.5), (38, 39.5), (38, 48.5), (46, 48.5)], "GP0：AXI-Lite", color=LINK, lpos=2, loff=(-3.4, 1.3))
    wire(ax, [(46, 44), (43, 44), (43, 35.5), (31, 35.5)], "IRQ 61", dashed=True, lpos=2, loff=(1.5, -2.8))
    wire(ax, [(46, 27), (24, 27), (24, 20)], "HP0：讀＋寫（64-bit）", color=ACCENT, lpos=0, loff=(4, 1.3), both=True)
    wire(ax, [(46, 13), (34, 13)], "HP1：只讀", lpos=0)
    wire(ax, [(66, 47.5), (102, 47.5)], "同步、解碼", lpos=0)
    wire(ax, [(90, 13), (102, 13)], "YCbCr＋sync", lpos=0)
    wire(ax, [(56, 42), (56, 36)], "start／done", lpos=0, loff=(5.5, -1.5), both=True)
    fig.savefig(os.path.join(HERE, "arch.png"), facecolor=PAPER)


def sim_overlap(maxout, n=6, lat=6, beat=4, blat=2):
    """簡化的時序：讀取延遲 lat、一個 burst 傳 beat 個時間單位、寫回應延遲 blat"""
    ar, r, w, b = [], [], [], []
    r_free = w_free = 0
    for k in range(n):
        t = 0 if k < maxout else b[k - maxout][1]          # 在路上的 burst 數 < maxout 才送
        t = max(t, ar[-1][1] if ar else 0)
        ar.append((t, t + 1))
        rs = max(t + 1 + lat, r_free)
        r.append((rs, rs + beat))
        r_free = rs + beat
        ws = max(rs + beat, w_free)
        w.append((ws, ws + beat))
        w_free = ws + beat
        b.append((ws + beat + blat, ws + beat + blat + 1))
    return ar, r, w, b


def fig_breakdown():
    fig, ax = canvas(12, 6.6, 120, 66)
    ax.text(2, 64, "Breakdown：系統 → 硬體／軟體 → 方塊 → 每個方塊的工作", fontsize=15, color=INK, weight="bold", va="top")
    box(ax, 45, 50, 30, 7, "axicrypt", "影像即時加解密系統")
    box(ax, 22.5, 38, 28, 7, "硬體（PL）", "crypt_ip：要快、每筆資料都做")
    box(ax, 81.75, 38, 28, 7, "軟體（PS）", "Linux：不用快、判斷比較多")
    blocks = [
        ("AXI4-Lite Slave", "crypt_ip.v", ["存放位址、長度、key 等設定", "發 start、記錄 done", "產生中斷", "讀按鈕、開關，控制 LED"]),
        ("加密 DMA", "crypt_dma.v、xtea_ks.v", ["讀取端：送 AR、收 R", "產生亂數：XTEA、LFSR", "XOR 後放進 FIFO", "寫回端：送 AW＋W、等 B"]),
        ("HDMI 顯示", "disp.v", ["從 DDR 讀下一行畫面", "兩條行緩衝輪流使用", "產生 640×480@60 時序", "RGB 轉 YCbCr"]),
        ("Driver", "axicrypt_drv.c", ["配置 DMA buffer", "檢查參數、設定暫存器", "ISR：清中斷、叫醒 app", "用 I2C 設定 ADV7511"]),
        ("App", "axicrypt.c", ["讀圖片、解碼影片", "看按鈕和開關，算出 key", "CPU 加密，和硬體比對", "計時、畫 fps 字幕"]),
    ]
    xs = [2 + i * 23.5 for i in range(5)]
    for x, (name, src, jobs) in zip(xs, blocks):
        box(ax, x, 24, 22, 8, name, src, kind="focal" if name == "加密 DMA" else "node")
        ax.plot([x + 1.5, x + 1.5], [24, 4.5], color=SOFT, lw=1.2, zorder=1)
        for k, j in enumerate(jobs):
            y = 19.5 - k * 5
            ax.plot([x + 1.5, x + 3], [y, y], color=SOFT, lw=1.2, zorder=1)
            ax.text(x + 3.6, y, j, fontsize=9, color=INK, va="center")
    for px, py, kids, top in ((60, 50, [36.5, 95.75], 45), (36.5, 38, [x + 11 for x in xs[:3]], 32), (95.75, 38, [x + 11 for x in xs[3:]], 32)):
        mid = (py + top) / 2
        ax.plot([px, px], [py, mid], color=MUTED, lw=1.4, zorder=1)
        ax.plot([min(kids), max(kids)], [mid, mid], color=MUTED, lw=1.4, zorder=1)
        for k in kids:
            ax.plot([k, k], [mid, top], color=MUTED, lw=1.4, zorder=1)
    fig.savefig(os.path.join(HERE, "breakdown.png"), facecolor=PAPER)


def fig_overlap():
    fig, axes = plt.subplots(2, 1, figsize=(12, 5.6), dpi=150, facecolor=PAPER, sharex=True)
    fig.subplots_adjust(left=0.1, right=0.98, top=0.86, bottom=0.1, hspace=0.45)
    fig.text(0.02, 0.95, "讀寫重疊：同一段資料，同時允許幾個 burst 在路上", fontsize=15, color=INK, weight="bold")
    shades = ["#2d3142", "#4b5063", "#6b7080", "#8a8f9d", "#a3a7b3", "#bfc2ca"]
    for ax, mo in zip(axes, (1, 4)):
        ar, r, w, b = sim_overlap(mo)
        end = b[-1][1]
        ax.set_facecolor(PAPER)
        for row, seq in enumerate((ar, r, w, b)):
            for k, (s, e) in enumerate(seq):
                ax.add_patch(Rectangle((s, 3 - row - 0.35), e - s, 0.7, fc=shades[k], ec="white", lw=0.8))
                if row in (1, 2):
                    ax.text((s + e) / 2, 3 - row, str(k + 1), ha="center", va="center", color="white", fontsize=8)
        ax.set_yticks(range(4))
        ax.set_yticklabels(["B 回應", "W 寫回", "R 讀資料", "AR 讀位址"])
        ax.set_ylim(-0.7, 3.7)
        ax.set_xlim(0, 112)
        for s in ("top", "right", "left"):
            ax.spines[s].set_visible(False)
        ax.spines["bottom"].set_color(RULE)
        ax.tick_params(colors=MUTED, length=0)
        color = ACCENT if mo == 4 else INK
        ax.axvline(end, color=color, lw=1.2, ls=(0, (4, 3)))
        ax.set_title("maxout = %d：%s，6 個 burst 共 %d 個時間單位" % (
            mo, "讀完才寫、寫完等回應才讀下一批" if mo == 1 else "下一批的讀取和上一批的寫回同時進行", end),
            loc="left", fontsize=11, color=color, weight="bold")
    axes[1].set_xlabel("時間（示意：讀取延遲 6、一個 burst 傳 4、寫回應延遲 2）", color=MUTED, fontsize=9)
    fig.savefig(os.path.join(HERE, "overlap.png"), facecolor=PAPER)


def fig_ppa():
    fig, ax = plt.subplots(figsize=(12, 5.2), dpi=150, facecolor=PAPER)
    fig.subplots_adjust(left=0.08, right=0.98, top=0.84, bottom=0.14)
    fig.text(0.02, 0.94, "PPA：頻寬由記憶體存取方式決定（上板實測，512 KB）", fontsize=15, color=INK, weight="bold")
    ax.set_facecolor(PAPER)
    bursts = [2, 4, 8, 16]
    mo1 = [37.2, 67.4, 115.3, 170.7]
    mo4 = [140.4, 263.5, 427.4, 593.3]
    x = range(len(bursts))
    b1 = ax.bar([i - 0.2 for i in x], mo1, 0.38, color=SOFT, label="maxout 1（一次一個 burst）")
    b4 = ax.bar([i + 0.2 for i in x], mo4, 0.38, color=[INK, INK, INK, ACCENT], label="maxout 4（讀寫重疊）")
    for bars in (b1, b4):
        for r in bars:
            ax.text(r.get_x() + r.get_width() / 2, r.get_height() + 8, "%.0f" % r.get_height(),
                    ha="center", fontsize=9, color=INK)
    ax.axhline(260.4, color=LINK, lw=1.2, ls=(0, (5, 4)))
    ax.text(-1.4, 268, "CPU LFSR 260 MB/s", color=LINK, fontsize=9, ha="left")
    ax.axhline(9.5, color=LINK, lw=1.2, ls=(0, (2, 3)))
    ax.text(-1.4, 17, "CPU XTEA 9.5 MB/s", color=LINK, fontsize=9, ha="left")
    ax.annotate("XTEA 也是 594 MB/s = CPU 的 62.7 倍\nLFSR 593 MB/s = CPU 的 2.3 倍", xy=(3.1, 560), xytext=(2.05, 560),
                color=ACCENT, fontsize=9.5, ha="right", va="center", weight="bold",
                arrowprops=dict(arrowstyle="-|>", color=ACCENT, lw=1.2))
    ax.set_xlim(-1.45, 3.6)
    ax.set_xticks(list(x))
    ax.set_xticklabels(["burst %d" % b for b in bursts])
    ax.set_ylabel("MB/s（處理的資料量 ÷ 時間）", color=MUTED)
    ax.set_ylim(0, 700)
    for s in ("top", "right"):
        ax.spines[s].set_visible(False)
    for s in ("left", "bottom"):
        ax.spines[s].set_color(RULE)
    ax.tick_params(colors=MUTED)
    ax.legend(frameon=False, loc="upper left", fontsize=9.5)
    fig.savefig(os.path.join(HERE, "ppa.png"), facecolor=PAPER)


def msg(ax, y, x0, x1, text, color=MUTED, dashed=False, above=True):
    ax.annotate("", xy=(x1, y), xytext=(x0, y), arrowprops=dict(arrowstyle="-|>", color=color, lw=1.4,
                ls=(0, (5, 4)) if dashed else "-", mutation_scale=12, shrinkA=0, shrinkB=0), zorder=2)
    ax.text((x0 + x1) / 2, y + (0.6 if above else -0.6), text, ha="center", va="bottom" if above else "top",
            fontsize=8.5, color=color, zorder=3, bbox=dict(boxstyle="square,pad=0.1", fc=PAPER, ec="none"))


def note(ax, x, y, text, color=MUTED):
    ax.text(x, y, text, ha="left", va="center", fontsize=8.5, color=color, zorder=3,
            bbox=dict(boxstyle="round,pad=0.3", fc="white", ec=RULE, lw=0.8))


def fig_seq():
    fig, ax = canvas(12, 7.6, 120, 76)
    ax.text(2, 74, "按一下 BTNC：從按鈕到螢幕變成雜訊", fontsize=15, color=INK, weight="bold", va="top")
    cols = [("app", "axicrypt", 9), ("driver", "/dev/axicrypt", 29), ("crypt_ip", "暫存器＋irq", 49),
            ("crypt_dma", "加密 DMA", 69), ("DDR", "畫面記憶體", 89), ("disp", "→ HDMI 螢幕", 109)]
    for name, sub, x in cols:
        ax.plot([x, x], [4, 62], color=RULE, lw=1.2, zorder=1)
        box(ax, x - 8, 62, 16, 7, name, sub, kind="focal" if name == "crypt_dma" else "node", fs=10)
    X = {c[0]: c[2] for c in cols}
    ax.add_patch(Rectangle((X["crypt_dma"] - 1, 24), 2, 22, fc=ACCENT, ec="none", zorder=1.5))
    ax.add_patch(Rectangle((X["driver"] - 1, 17), 2, 37, fc=SOFT, ec="none", zorder=1.5))
    note(ax, X["app"] - 7.5, 58.5, "GET_IO 輪詢：BTNC 按下")
    msg(ax, 54, X["app"], X["driver"], "ioctl(RUN)")
    msg(ax, 50, X["driver"], X["crypt_ip"], "ADDR／NUM／KEY／MODE")
    msg(ax, 46, X["crypt_ip"], X["crypt_dma"], "CTRL.start", color=ACCENT)
    msg(ax, 42, X["crypt_dma"], X["DDR"], "AR × 4（同時在路上）")
    msg(ax, 38, X["DDR"], X["crypt_dma"], "R：每拍 XOR 亂數")
    msg(ax, 34, X["crypt_dma"], X["DDR"], "AW＋W：寫回原位址", color=ACCENT)
    msg(ax, 30, X["DDR"], X["crypt_dma"], "B 回應", dashed=True)
    ax.text(X["crypt_dma"] + 2, 27.2, "AR／R／W 重疊，直到最後一個 B", fontsize=8, color=ACCENT, va="center")
    msg(ax, 24, X["crypt_dma"], X["crypt_ip"], "done")
    msg(ax, 20, X["crypt_ip"], X["driver"], "IRQ 61", color=LINK)
    note(ax, X["driver"] - 7.5, 15.6, "ISR：W1C → complete()")
    msg(ax, 11, X["driver"], X["app"], "cycles", dashed=True)
    note(ax, X["app"] - 7.5, 7, "CPU 再算一次比對、設 LED")
    for y in (52, 40, 28, 16):
        msg(ax, y, X["DDR"], X["disp"], "讀一條線", dashed=True)
    ax.text(X["disp"] - 9, 9, "下一個畫面\n就是雜訊", fontsize=9, color=INK, ha="left", va="center", weight="bold")
    fig.savefig(os.path.join(HERE, "seq.png"), facecolor=PAPER)


def fig_dma():
    fig, ax = canvas(12, 5.4, 120, 54)
    ax.text(2, 52, "crypt_dma：讀取端、FIFO、寫回端各自獨立", fontsize=15, color=INK, weight="bold", va="top")
    box(ax, 4, 18, 30, 24, "讀取端", kind="zone")
    ax.text(6, 35.5, "送 AR 的三個條件（同時成立）", fontsize=9, color=INK, weight="bold", va="center")
    for i, t in enumerate(["① 還有 burst 沒讀", "② FIFO 空位 ≥ burst（先預留）", "③ 在路上的 burst < MAXOUT"]):
        ax.text(7, 31.5 - i * 4, t, fontsize=9, color=INK if i else INK, va="center")
    ax.text(6, 20.5, "rready 不必等 FIFO：位置早就留好了", fontsize=8.5, color=MUTED, va="center")
    box(ax, 44, 24, 14, 12, "XOR", "R 資料 ^ 亂數", kind="node")
    box(ax, 40, 4, 22, 11, "亂數產生", "xtea_ks（64 級）／LFSR", kind="ext", fs=10)
    box(ax, 66, 22, 18, 16, "FIFO", "64 beat × 64-bit", kind="focal")
    box(ax, 90, 18, 28, 24, "寫回端", kind="zone")
    ax.text(92, 35.5, "FIFO 裡滿一個 burst 就寫", fontsize=9, color=INK, weight="bold", va="center")
    ax.text(93, 31.5, "AW → 連續 burst 個 W", fontsize=9, color=INK, va="center")
    ax.text(93, 27.5, "每收到一個 B：計數 +1", fontsize=9, color=INK, va="center")
    ax.text(93, 23.5, "B 數 = 總 burst 數 → done", fontsize=9, color=ACCENT, va="center", weight="bold")
    wire(ax, [(34, 30), (44, 30)], "R")
    wire(ax, [(51, 15), (51, 24)], "每拍一個")
    wire(ax, [(58, 30), (66, 30)])
    wire(ax, [(84, 30), (90, 30)], "W")
    wire(ax, [(104, 18), (104, 12), (19, 12), (19, 18)], "B 回來 → 在路上的 burst −1", dashed=True, lpos=1, loff=(18, -3.2))
    wire(ax, [(19, 42), (19, 47)], "AR → HP0", color=LINK)
    wire(ax, [(104, 42), (104, 47)], "AW／W → HP0", color=LINK)
    fig.savefig(os.path.join(HERE, "dma.png"), facecolor=PAPER)


def fig_fsm():
    fig, ax = canvas(12, 6.2, 120, 62)
    ax.text(2, 60, "crypt_dma 的三個狀態機：同時運作，所以讀和寫可以重疊", fontsize=15, color=INK, weight="bold", va="top")
    M = [(2, "① 整體（busy）", ("IDLE", "busy = 0"), ("RUN", "busy = 1，每個 clock 計時"),
          "start 而且 NUM ≠ 0\n鎖住設定、計數歸零", "收到最後一個 B\ndone = 1 → 中斷"),
         (42, "② 讀取位址（arvalid）", ("等條件", "arvalid = 0"), ("送 AR", "arvalid = 1，等 arready"),
          "還有 burst、FIFO 有空位\n進行中 < MAXOUT、GAP 數完", "arready = 1\n位址已被收下"),
         (82, "③ 寫回（wst）", ("等資料", "wst = 0"), ("送 AW＋W", "wst = 1，連續送一個 burst"),
          "FIFO 滿一個 burst\n而且上一個 AW 已送出", "最後一拍 W 被收下\n（wlast 且 wready）")]
    for x, title, a, b, down, up in M:
        box(ax, x, 5, 36, 48, title, kind="zone")
        box(ax, x + 3, 36, 30, 10, *a)
        box(ax, x + 3, 8, 30, 10, *b, kind="focal")
        wire(ax, [(x + 6, 36), (x + 6, 18)])
        wire(ax, [(x + 30, 18), (x + 30, 36)])
        ax.text(x + 7.2, 31.2, down, ha="left", va="center", fontsize=8.5, color=INK, linespacing=1.5)
        ax.text(x + 28.8, 22.8, up, ha="right", va="center", fontsize=8.5, color=ACCENT, linespacing=1.5)
    ax.text(2, 2, "②、③ 只在 RUN 時動作。reset 後都回到上面的狀態；RUN 時再寫 START 無效。NUM = 0 時不進 RUN，直接 done。", fontsize=9, color=MUTED, va="center")
    fig.savefig(os.path.join(HERE, "fsm.png"), facecolor=PAPER)


def bar(ax, x0, x1, y, h, text="", fc=INK, tc="white", fs=8.5, ls="-", ec="white"):
    ax.add_patch(Rectangle((x0, y), x1 - x0, h, fc=fc, ec=ec, lw=0.8, ls=ls, zorder=2))
    if text:
        ax.text((x0 + x1) / 2, y + h / 2, text, ha="center", va="center", color=tc, fontsize=fs, zorder=3)


def fig_timespec_sys():
    """影片模式一張畫面的時間。加密時間和 fps 是上板實測；「其他」的長度沒有量，只是示意。"""
    fig, ax = canvas(12, 5.6, 120, 56)
    ax.text(2, 54, "Timespec（系統）：影片模式，硬體和 CPU 加密的差別", fontsize=15, color=INK, weight="bold", va="top")
    X = lambda ms: 19 + ms * 0.92
    for k in range(7):
        ms = k * 100 / 6
        ax.plot([X(ms)] * 2, [6, 44], color=RULE, lw=1, ls=(0, (3, 3)), zorder=0)
        ax.text(X(ms), 45.2, "%.1f" % ms, ha="center", fontsize=8.5, color=MUTED)
    ax.text(2, 45.2, "時間（ms）", fontsize=9, color=MUTED)
    ax.text(2, 39.3, "HDMI 掃描", fontsize=10, color=INK, weight="bold", va="center")
    ax.text(2, 36.9, "每 16.7 ms 一次", fontsize=8.5, color=MUTED, va="center")
    for k in range(6):
        bar(ax, X(k * 100 / 6), X((k + 1) * 100 / 6), 36, 4.6, "掃描 %d" % (k + 1), fc=PAPER2, tc=MUTED, ec=SOFT)
    ax.text(2, 28.3, "硬體 XTEA", fontsize=10, color=ACCENT, weight="bold", va="center")
    ax.text(2, 25.9, "每 2 次掃描一張", fontsize=8.5, color=MUTED, va="center")
    for k in range(3):
        s = k * 100 / 3
        bar(ax, X(s), X(s + 2.5), 25, 4.6, fc=SOFT)
        bar(ax, X(s + 2.5), X(s + 3.02), 25, 4.6, fc=ACCENT, ec=ACCENT)
        bar(ax, X(s + 3.02), X(s + 4), 25, 4.6, fc=SOFT)
        ax.text(X(s + 5), 27.3, "第 %d 張：加密 0.52 ms，其餘時間等待" % (k + 1), fontsize=8.5, color=INK, va="center")
    ax.text(X(100) + 0.8, 27.3, "30 fps", fontsize=10, color=ACCENT, weight="bold", va="center", ha="left")
    ax.text(2, 17.3, "CPU XTEA", fontsize=10, color=INK, weight="bold", va="center")
    ax.text(2, 14.9, "每 3 次掃描一張", fontsize=8.5, color=MUTED, va="center")
    for k in range(2):
        s = k * 50
        bar(ax, X(s), X(s + 32.4), 14, 4.6, "第 %d 張：加密 32.4 ms" % (k + 1), fc=INK)
        bar(ax, X(s + 32.4), X(s + 35.4), 14, 4.6, fc=SOFT)
        ax.text(X(s + 36), 16.3, "等下一次掃描", fontsize=8.5, color=MUTED, va="center")
        ax.annotate("", xy=(X(s + 100 / 3), 13.6), xytext=(X(s + 100 / 3), 10.6), arrowprops=dict(arrowstyle="-|>", color=ACCENT, lw=1.2))
        ax.text(X(s + 100 / 3), 9.4, "33.3 ms 的期限已經過了", ha="center", fontsize=8.5, color=ACCENT, va="center")
    ax.text(X(100) + 0.8, 16.3, "20 fps", fontsize=10, color=INK, weight="bold", va="center", ha="left")
    ax.text(2, 3, "加密時間、fps 為上板實測；淺灰色（複製畫面、畫字幕、切換）的長度沒有單獨量測，只是示意。", fontsize=9, color=MUTED, va="center")
    fig.savefig(os.path.join(HERE, "timespec_sys.png"), facecolor=PAPER)


# sim/tb.v 第一次 XTEA（burst 16、maxout 4、256 beat）的波形：start 當作第 0 個 clock，記錄每個 burst 交握的 clock
TS_AR = [4, 6, 8, 14, 111, 139, 164, 184, 216, 244, 269, 301, 320, 358, 375, 406]
TS_R = [(66, 83), (87, 109), (110, 127), (128, 145), (146, 165), (166, 185), (189, 207), (209, 231), (241, 258),
        (269, 291), (294, 309), (326, 347), (348, 368), (383, 402), (406, 421), (432, 451)]
TS_W = [(87, 106), (113, 135), (138, 159), (162, 179), (182, 208), (217, 241), (245, 265), (269, 296), (299, 316),
        (321, 349), (352, 372), (377, 401), (404, 423), (426, 456), (459, 482), (488, 514)]
TS_B = [109, 136, 161, 181, 214, 242, 266, 297, 318, 352, 373, 403, 424, 458, 483, 518]


def fig_timespec_ip():
    fig, ax = canvas(12, 5.8, 120, 58)
    ax.text(2, 56, "Timespec（crypt_dma）：一次加密 2 KB = 16 個 burst，共 518 clk", fontsize=15, color=INK, weight="bold", va="top")
    X = lambda c: 18 + c * 0.187
    shades = [INK, "#6b7080"]
    for c in range(0, 521, 40):
        ax.plot([X(c)] * 2, [7, 46], color=RULE, lw=0.8, ls=(0, (3, 3)), zorder=0)
        ax.text(X(c), 47, str(c), ha="center", fontsize=8.5, color=MUTED)
    ax.text(2, 47, "clk", fontsize=9, color=MUTED)
    rows = [("busy", 41), ("AR 讀取要求", 35.5), ("XTEA 亂數", 30), ("R 讀資料", 24.5), ("W 寫回", 19), ("B 寫回應", 13.5), ("irq", 8)]
    for n, y in rows:
        ax.text(2, y + 1.6, n, fontsize=9.5, color=INK, va="center", weight="bold")
    y = dict(rows)
    bar(ax, X(1), X(519), y["busy"], 3.2, fc=SOFT)
    bar(ax, X(1), X(66), y["XTEA 亂數"], 3.2, "填滿 pipeline 66 clk", fc="white", tc=MUTED, ec=SOFT, fs=8)
    bar(ax, X(66), X(519), y["XTEA 亂數"], 3.2, "每 clk 可以給一個 64-bit 亂數（沒有人拿就停住等）", fc=ACCENT_T, tc=ACCENT, ec=ACCENT, fs=8.5)
    for k in range(16):
        c = shades[k % 2]
        ax.plot([X(TS_AR[k])] * 2, [y["AR 讀取要求"], y["AR 讀取要求"] + 3.2], color=c, lw=2.2, zorder=2)
        bar(ax, X(TS_R[k][0]), X(TS_R[k][1] + 1), y["R 讀資料"], 3.2, str(k + 1), fc=c, fs=8)
        bar(ax, X(TS_W[k][0]), X(TS_W[k][1] + 1), y["W 寫回"], 3.2, str(k + 1), fc=c, fs=8)
        ax.plot([X(TS_B[k])] * 2, [y["B 寫回應"], y["B 寫回應"] + 3.2], color=c, lw=2.2, zorder=2)
    ax.text(X(20), y["AR 讀取要求"] + 1.6, "先連送 4 個", fontsize=8.5, color=MUTED, va="center",
            bbox=dict(boxstyle="square,pad=0.1", fc=PAPER, ec="none"))
    ax.plot([X(0), X(520), X(520), X(526)], [8.2, 8.2, 11, 11], color=LINK, lw=1.6)
    ax.text(X(516), y["irq"] + 2, "最後一個 B 之後 2 clk 拉高", fontsize=8.5, color=LINK, va="center", ha="right")
    ax.text(2, 3, "第 5 個 AR 起，要等一個 B 回來才能送（maxout 4）。數據取自 RTL 模擬，記憶體延遲是 testbench 設定的，和板子不同。", fontsize=9, color=MUTED, va="center")
    fig.savefig(os.path.join(HERE, "timespec_ip.png"), facecolor=PAPER)


def aov(name, title, note_text, nodes, edges, h=46):
    """nodes：id -> (x 中心, y 中心, 名稱, 說明, kind)；edges：(from, to, 轉折的 x)"""
    fig, ax = canvas(12, h / 10, 120, h)
    ax.text(2, h - 2, title, fontsize=15, color=INK, weight="bold", va="top")
    W, H = 15.5, 8
    for a, b_, mids in edges:
        x0, y0 = nodes[a][:2]
        x1, y1 = nodes[b_][:2]
        if isinstance(mids, tuple):                      # (轉折的 x, 起點上下偏移, 終點上下偏移)：同一邊有兩條線時錯開
            xm, d0, d1 = mids
            pts = [(x0 + W / 2, y0 + d0), (xm, y0 + d0), (xm, y1 + d1), (x1 - W / 2, y1 + d1)]
        elif y0 == y1:
            pts = [(x0 + W / 2, y0), (x1 - W / 2, y1)]
        else:                                            # 先橫、再直、再橫
            xm = x1 - W / 2 - 2.4 if mids is None else mids
            pts = [(x0 + W / 2, y0), (xm, y0), (xm, y1), (x1 - W / 2, y1)]
        wire(ax, pts)
    for x, y, n, s, k in nodes.values():
        box(ax, x - W / 2, y - H / 2, W, H, n, s, kind=k, fs=10)
    ax.text(2, 2.5, note_text, fontsize=9, color=MUTED, va="center")
    fig.savefig(os.path.join(HERE, name), facecolor=PAPER)


def fig_aov():
    aov("aov_sys.png", "AOV（系統）：圖片模式按一次 BTNC", "箭頭 = 前一個做完，後一個才能開始。硬體和 CPU 加密彼此不相依；app 為了計時，實際上先後執行。", {
        "btn": (10, 22, "讀按鈕、開關", "App", "ext"),
        "key": (32, 22, "算出 key", "App", "node"),
        "img": (32, 34, "圖片在 DDR", "300 KB", "ext"),
        "hw": (58, 34, "硬體加密", "FPGA 0.519 ms", "focal"),
        "cpu": (58, 10, "CPU 加密", "ARM 32.4 ms", "node"),
        "cmp": (84, 22, "逐 byte 比對", "App", "node"),
        "led": (109, 22, "LED、印結果", "App", "ext"),
        "hdmi": (109, 34, "螢幕變雜訊", "HDMI 60 Hz", "ext"),
    }, [("btn", "key", None), ("img", "hw", (45, 1.8, 1.8)), ("key", "hw", (45, 0, -1.8)), ("key", "cpu", 45),
        ("hw", "cmp", (71, -1.8, 1.8)), ("cpu", "cmp", (71, 0, -1.8)), ("cmp", "led", None), ("hw", "hdmi", (71, 1.8, 1.8))])
    aov("aov_ip.png", "AOV（crypt_dma）：一筆資料經過的步驟", "延遲由 RTL 決定；DDR 的延遲由記憶體決定。XTEA 的 66 clk 只在開頭等一次，之後每 clk 一個。", {
        "st": (10, 22, "START", "鎖住設定", "ext"),
        "ar": (30, 34, "送 AR", "先預留 FIFO", "node"),
        "ddr": (50.5, 34, "DDR 讀取", "R 每拍 8 byte", "ext"),
        "xt": (40, 10, "XTEA pipeline", "第一個 66 clk", "node"),
        "xor": (72, 22, "XOR → FIFO", "1 clk", "focal"),
        "w": (91.5, 22, "送 AW＋W", "滿一個 burst 才送", "node"),
        "b": (111, 22, "等 B", "全部收齊 → irq", "ext"),
    }, [("st", "ar", 20), ("ar", "ddr", None), ("st", "xt", 20), ("ddr", "xor", (61.2, 0, 1.8)), ("xt", "xor", (61.2, 0, -1.8)),
        ("xor", "w", None), ("w", "b", None)])


def fig_fsm_app():
    fig, ax = canvas(12, 5.4, 120, 54)
    ax.text(2, 52, "App 的狀態：圖片模式和影片模式", fontsize=15, color=INK, weight="bold", va="top")
    box(ax, 2, 8, 40, 38, "圖片模式", kind="zone")
    box(ax, 9, 29, 26, 9, "等按鈕", "每 10 ms 看一次")
    box(ax, 9, 11, 26, 9, "加密一次並比對", "硬體 → CPU → 比對")
    wire(ax, [(15, 29), (15, 20)], color=MUTED)
    wire(ax, [(29, 20), (29, 29)], color=MUTED)
    ax.text(14, 24.5, "BTNC\nBTNL", ha="right", va="center", fontsize=8.5, color=INK)
    ax.text(30, 24.5, "完成", ha="left", va="center", fontsize=8.5, color=INK)
    ax.text(22, 41, "BTNU：換回原圖", ha="center", va="center", fontsize=8.5, color=MUTED)
    box(ax, 62, 8, 56, 38, "影片模式（循環播放）", kind="zone")
    box(ax, 65, 23, 16, 9, "OFF", "不加密")
    box(ax, 97, 33, 17, 9, "HW", "硬體 XTEA", kind="focal")
    box(ax, 97, 11, 17, 9, "CPU", "CPU XTEA")
    wire(ax, [(73, 32), (73, 38.5), (97, 38.5)], "BTNC", both=True, lpos=1, loff=(0, 0.6))
    wire(ax, [(73, 23), (73, 14.5), (97, 14.5)], "BTNL", both=True, lpos=1, loff=(0, 0.6))
    wire(ax, [(102, 33), (102, 20)])
    wire(ax, [(109, 20), (109, 33)])
    ax.text(101, 26.5, "BTNL", ha="right", va="center", fontsize=8.5, color=INK)
    ax.text(110, 26.5, "BTNC", ha="left", va="center", fontsize=8.5, color=INK)
    wire(ax, [(35, 33.5), (52, 33.5), (52, 27.5), (65, 27.5)], "BTNR", both=True, lpos=0, loff=(3.5, 0.6))
    ax.text(2, 3.5, "任何狀態按 BTND 都會結束程式。SW3～0 選 key；影片模式的 SW6 開關 nonce，圖片模式的 SW7 是慢動作。", fontsize=9, color=MUTED, va="center")
    fig.savefig(os.path.join(HERE, "fsm_app.png"), facecolor=PAPER)


def fig_xtea():
    fig, ax = canvas(12, 4.2, 120, 42)
    ax.text(2, 40, "xtea_ks：32 輪展開成 64 級 pipeline，每個 clock 出一個 64-bit 亂數", fontsize=15, color=INK, weight="bold", va="top")
    box(ax, 2, 14, 14, 12, "counter i", "{v0 = i, v1 = 0}", kind="node", fs=10)
    stages = [(22, "第 0 級", "v0 += F(v1)\nsum = 0"), (40, "第 1 級", "v1 += F(v0)\nsum = δ"),
              (58, "第 2 級", "v0 += F(v1)\nsum = δ"), (84, "第 63 級", "v1 += F(v0)\nsum = 32δ")]
    for x, n, t in stages:
        box(ax, x, 12, 14, 16, "", kind="node")
        ax.text(x + 7, 24.5, n, ha="center", fontsize=10, weight="bold", color=INK)
        ax.text(x + 7, 17.5, t, ha="center", va="center", fontsize=8, color=MUTED)
    ax.text(77, 20, "⋯", fontsize=22, color=MUTED, ha="center", va="center")
    box(ax, 104, 14, 14, 12, "亂數", "XOR 到第 i 拍", kind="focal", fs=10)
    for a, b in ((16, 22), (36, 40), (54, 58), (72, 74), (80, 84), (98, 104)):
        wire(ax, [(a, 20), (b, 20)])
    ax.text(2, 7, "F(x) = ((x<<4) ^ (x>>5)) + x) ^ (sum + key[…])　每級的 sum 和 key 編號是常數，合成時就決定好了", fontsize=9, color=MUTED)
    ax.text(2, 2.5, "counter 模式：亂數和資料無關，可以先算好等資料來；最後一級沒被拿走時，整條 pipeline 用同一個 enable 停住", fontsize=9, color=MUTED)
    fig.savefig(os.path.join(HERE, "xtea.png"), facecolor=PAPER)


def fig_hdmi():
    fig, axes = plt.subplots(2, 1, figsize=(12, 5.4), dpi=150, facecolor=PAPER,
                             gridspec_kw=dict(height_ratios=[1, 1.4]))
    fig.subplots_adjust(left=0.13, right=0.98, top=0.86, bottom=0.1, hspace=0.6)
    fig.text(0.02, 0.94, "disp：640×480@60 時序和行緩衝", fontsize=15, color=INK, weight="bold")
    ax = axes[0]
    ax.set_facecolor(PAPER)
    segs = [(0, 640, "畫面 640", INK), (640, 16, "16", SOFT), (656, 96, "hsync 96", ACCENT), (752, 48, "48", SOFT)]
    for x, w, t, c in segs:
        ax.add_patch(Rectangle((x, 0), w, 1, fc=c, ec="white"))
        ax.text(x + w / 2, 0.5, t, ha="center", va="center", color="white", fontsize=9)
    ax.set_xlim(0, 800); ax.set_ylim(0, 1); ax.set_yticks([])
    ax.set_title("一條線 800 個像素（每個像素 4 個 100 MHz clock = 25 MHz），一個畫面 525 條線（480＋10＋2＋33）",
                 loc="left", fontsize=10, color=INK)
    for sp in ax.spines.values(): sp.set_visible(False)
    ax.tick_params(colors=MUTED, length=0)
    ax = axes[1]
    ax.set_facecolor(PAPER)
    for k in range(6):
        y = 1 if (k // 2) % 2 == 0 else 0
        ax.add_patch(Rectangle((k, y + 0.15), 1, 0.7, fc=[INK, "#6b7080"][(k // 2) % 2], ec="white"))
        ax.text(k + 0.5, y + 0.5, "輸出 %d\n← 來源 %d" % (k, k // 2), ha="center", va="center", color="white", fontsize=8.5)
        if k % 2 == 1 and k < 5:
            yy = 0 if y == 1 else 1
            ax.add_patch(Rectangle((k, yy + 0.3), 1, 0.4, fc=ACCENT_T, ec=ACCENT, lw=1))
            ax.text(k + 0.5, yy + 0.5, "讀來源 %d" % (k // 2 + 1), ha="center", va="center", color=ACCENT, fontsize=8.5)
    ax.set_xlim(0, 6); ax.set_ylim(-0.1, 2.1)
    ax.set_yticks([0.5, 1.5]); ax.set_yticklabels(["緩衝 B", "緩衝 A"])
    ax.set_xticks([]); ax.set_xlabel("時間（以輸出線為單位）", color=MUTED, fontsize=9)
    ax.set_title("320×240 放大 2 倍：每條來源線顯示兩次；顯示第二次的同時，用 10 個 burst 把下一條讀進另一個緩衝",
                 loc="left", fontsize=10, color=INK)
    for sp in ax.spines.values(): sp.set_visible(False)
    ax.tick_params(colors=MUTED, length=0)
    fig.savefig(os.path.join(HERE, "hdmi.png"), facecolor=PAPER)


if __name__ == "__main__":
    fig_arch()
    fig_breakdown()
    fig_overlap()
    fig_ppa()
    fig_seq()
    fig_dma()
    fig_fsm()
    fig_fsm_app()
    fig_timespec_sys()
    fig_timespec_ip()
    fig_aov()
    fig_xtea()
    fig_hdmi()
    print("ok")
