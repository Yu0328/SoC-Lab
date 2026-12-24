#!/usr/bin/env python3
# 板子上執行：把 image.ub（FIT）內嵌 device tree 的 /fpga-axi@0 compatible 從 simple-bus 改成 simple-bux
# → 開機時 kernel 不會展開原本 HDMI 設計的 driver（效果同 uboot_noaxi.ps1 的 fdt set status disabled），
#   並重算 FIT 裡 fdt 的 hash（U-Boot bootm 會驗證）。只改同長度的位元組，檔案大小不變。
#   python3 fit_noaxi.py /boot/image.ub /root/image_noaxi.ub      （加 --undo 改回 simple-bus）
import binascii, hashlib, struct, sys, zlib


def walk(b, base=0):
    """走 FDT 的 structure block，產生 (路徑, 屬性名, 值在 b 裡的位置, 長度)"""
    magic, tot, off_st, off_str = struct.unpack_from(">IIII", b, base)
    assert magic == 0xD00DFEED, "not FDT"
    p, path = base + off_st, []
    while True:
        (tok,) = struct.unpack_from(">I", b, p)
        p += 4
        if tok == 1:  # BEGIN_NODE
            e = b.index(b"\0", p)
            path.append(b[p:e].decode())
            p = (e + 4) & ~3
        elif tok == 2:
            path.pop()  # END_NODE
        elif tok == 3:  # PROP
            ln, no = struct.unpack_from(">II", b, p)
            p += 8
            s = base + off_str + no
            name = b[s : b.index(b"\0", s)].decode()
            yield "/".join(path) or "/", name, p, ln
            p = (p + ln + 3) & ~3
        elif tok == 4:
            continue  # NOP
        elif tok == 9:
            return  # END
        else:
            raise ValueError(tok)


def main(src, dst, undo=False):
    b = bytearray(open(src, "rb").read())
    old, new = (
        (b"simple-bux\0", b"simple-bus\0")
        if undo
        else (b"simple-bus\0", b"simple-bux\0")
    )
    props = list(walk(b))
    fdts = [
        (pa, o, l)
        for pa, n, o, l in props
        if n == "data" and pa.split("/")[-1].startswith("fdt")
    ]
    assert len(fdts) == 1, fdts
    fpath, fo, fl = fdts[0]
    hit = [
        (o, l)
        for pa, n, o, l in walk(b, fo)
        if pa.endswith("fpga-axi@0") and n == "compatible"
    ]
    assert len(hit) == 1, hit
    o, l = hit[0]
    assert bytes(b[o : o + l]) == old, bytes(b[o : o + l])
    hashes = [(pa, x, ln) for pa, n, x, ln in props if n == "value" and pa.rsplit("/", 1)[0] == fpath]
    algo = lambda pa: next(bytes(b[x : x + ln]).rstrip(b"\0").decode() for q, n, x, ln in props if q == pa and n == "algo")
    dig = lambda a, d: struct.pack(">I", zlib.crc32(d) & 0xFFFFFFFF) if a == "crc32" else hashlib.new(a, d).digest()
    for pa, x, ln in hashes:  # 自我檢查：原檔的 hash 要先對得上，確認找到的是 U-Boot 會驗的那一個
        assert dig(algo(pa), bytes(b[fo : fo + fl])) == bytes(b[x : x + ln]), "hash mismatch before patch: " + pa
    b[o : o + l] = new
    data = bytes(b[fo : fo + fl])
    algos = {
        pa: bytes(b[x : x + ln]).rstrip(b"\0").decode()
        for pa, n, x, ln in props
        if n == "algo"
    }
    done = 0
    for pa, n, x, ln in props:  # fdt 底下每個 hash 節點的 value 都重算
        if n == "value" and pa.rsplit("/", 1)[0] == fpath:
            a = algos[pa]
            v = (
                struct.pack(">I", zlib.crc32(data) & 0xFFFFFFFF)
                if a == "crc32"
                else hashlib.new(a, data).digest()
            )
            assert len(v) == ln, (a, ln)
            b[x : x + ln] = v
            done += 1
            print("rehash", pa, a, binascii.hexlify(v).decode())
    assert done >= 1, "no hash node under " + fpath
    open(dst, "wb").write(b)
    print("OK", fpath, "fpga-axi@0 compatible ->", new[:-1].decode())


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2], "--undo" in sys.argv)
