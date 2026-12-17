"""影像加解密（備用題目）的電腦端工具

    python crypt_demo.py prep [圖片] [--gray]  轉成彩色 PPM（保留比例，長邊 400）→ build/crypt/plain.ppm
                                               --gray：灰階 PGM；沒給圖片就產生測試圖（不含任何個人資料）
    python crypt_demo.py prep [圖片] --demo   HDMI demo 用：裁成 320×240 彩色 → build/crypt/demo.ppm
    python crypt_demo.py show a.ppm b.ppm ... 並排成一張圖 → build/crypt/result.png 並打開
    python crypt_demo.py --selftest           用 golden model 加密再解密，確認流程和還原

板子上的部分由 board/crypt_run.ps1 負責（傳檔、執行 ./dodge crypt、把結果拉回來）。
需要 Pillow。
"""
import os
import sys

from PIL import Image, ImageDraw, ImageOps

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "build", "crypt")
W, H = 320, 240        # 測試圖大小
LONG = 400             # 照片縮到長邊 400：彩色最多 400×400×3 = 469 KB，在 IP 一次能做的 512 KB 以內


def test_pattern():
    img = Image.new("L", (W, H))
    d = ImageDraw.Draw(img)
    for x in range(W):  # 水平漸層
        d.line([(x, 0), (x, H)], fill=x * 255 // W)
    d.ellipse([40, 40, 140, 140], fill=255)
    d.rectangle([180, 60, 290, 170], fill=0)
    d.text((110, 190), "SoC Final - LFSR crypt", fill=255)
    return img


def prep(src=None, gray=False, demo=False):
    os.makedirs(OUT, exist_ok=True)
    if demo:  # 畫面記憶體固定 320×240：從中間裁成 4:3 再縮，不壓扁
        img = test_pattern().convert("RGB") if src is None else ImageOps.fit(Image.open(src).convert("RGB"), (W, H))
        dst = os.path.join(OUT, "demo.ppm")
        img.save(dst)
        print(dst)
        return dst
    if src is None:
        img = test_pattern()
    else:
        img = Image.open(src).convert("L" if gray else "RGB")
        img.thumbnail((LONG, LONG))                          # 保留比例
    dst = os.path.join(OUT, "plain.pgm" if img.mode == "L" else "plain.ppm")
    img.save(dst)  # Pillow 存 .pgm／.ppm 就是 P5／P6（binary）
    print(dst)
    return dst


def show(paths):
    imgs = [Image.open(p).convert("RGB") for p in paths]
    w, h = imgs[0].size
    sheet = Image.new("RGB", (w * len(imgs) + 10 * (len(imgs) - 1), h + 20), "white")
    d = ImageDraw.Draw(sheet)
    for i, (p, im) in enumerate(zip(paths, imgs)):
        x = i * (w + 10)
        sheet.paste(im, (x, 20))
        d.text((x + 4, 4), os.path.basename(p), fill=0)
    os.makedirs(OUT, exist_ok=True)
    dst = os.path.join(OUT, "result.png")
    sheet.save(dst)
    print(dst)
    if sys.platform == "win32":
        os.startfile(dst)


def selftest():
    sys.path.insert(0, os.path.join(HERE, "..", "sim"))
    from model import crypt

    def run(src, dst, key):  # 模擬板子上的 ./dodge crypt
        raw = open(src, "rb").read()
        assert raw[:2] in (b"P5", b"P6")
        hdr = raw.index(b"255") + 4  # "255" 後面一個空白字元
        pix = raw[hdr:] + bytes(-(len(raw) - hdr) % 4)
        words = [
            int.from_bytes(pix[i : i + 4], "little") for i in range(0, len(pix), 4)
        ]
        out = b"".join(w.to_bytes(4, "little") for w in crypt(words, key))
        open(dst, "wb").write(raw[:hdr] + out[: len(raw) - hdr])

    os.makedirs(OUT, exist_ok=True)
    for color in (False, True):  # 灰階 PGM、彩色 PPM 各跑一次
        img = test_pattern()
        if color:
            img = Image.merge("RGB", (img, img.transpose(Image.FLIP_LEFT_RIGHT), img.rotate(180)))
        ext = ".ppm" if color else ".pgm"
        plain, enc, dec, wrong = (
            os.path.join(OUT, "sim_" + n + ext) for n in ("plain", "enc", "dec", "wrong")
        )
        img.save(plain)
        run(plain, enc, 0x1234)
        run(enc, dec, 0x1234)
        run(enc, wrong, 0x1235)
        a, b, c = (Image.open(p).tobytes() for p in (plain, enc, dec))
        assert a == c, "解密後和原圖不同"
        same = sum(x == y for x, y in zip(a, b)) / len(a)
        assert same < 0.02, "加密後還有 %.1f%% 像素沒變" % (same * 100)
        print("selftest %s PASS（加密後只有 %.2f%% byte 恰好相同，解密完全還原）" % (ext, same * 100))
    return [plain, enc, dec, wrong]


if __name__ == "__main__":
    a = sys.argv[1:]
    if a[:1] == ["prep"]:
        src = [x for x in a[1:] if not x.startswith("--")]
        prep(src[0] if src else None, "--gray" in a, "--demo" in a)
    elif a[:1] == ["show"] and len(a) > 1:
        show(a[1:])
    elif a[:1] == ["--selftest"]:
        p = selftest()
        if "--show" in a:
            show(p)
    else:
        print(__doc__)
