"""加解密 IP 的 golden model，順便產生 testbench 的測試資料

    python model.py <輸出資料夾>
      in.hex     原始資料（64-bit beat，一行一個）
      lfsr.hex   MODE 0（LFSR）處理後的結果
      xtea.hex   MODE 1（XTEA-CTR）處理後的結果
規則和 rtl/crypt_dma.v、rtl/xtea_ks.v、sw/axicrypt.c 一樣，改一邊要三邊一起改。
"""
import os
import random
import sys

M32 = 0xFFFFFFFF
DELTA = 0x9E3779B9
LFSR_KEY = 0x1234ABCD  # testbench 也用這組
XTEA_KEY = [0x01234567, 0x89ABCDEF, 0xFEDCBA98, 0x76543210]  # KEY0~KEY3
N = 256  # beat 數（2 KB）


def lfsr(words, key):
    """MODE 0：每個 32-bit word 和 LFSR 亂數 XOR，LFSR 每個 word 走一步。做兩次 = 還原"""
    out, s = [], key
    for w in words:
        out.append(w ^ s)
        s = (s >> 1) ^ (0x80200003 if s & 1 else 0)
    return out


def xtea(v0, v1, k):
    """標準 XTEA 加密 32 輪"""
    s = 0
    for _ in range(32):
        v0 = (v0 + ((((v1 << 4) ^ (v1 >> 5)) + v1) ^ (s + k[s & 3]))) & M32
        s = (s + DELTA) & M32
        v1 = (v1 + ((((v0 << 4) ^ (v0 >> 5)) + v0) ^ (s + k[(s >> 11) & 3]))) & M32
    return v0, v1


def xtea_ctr(words, k):
    """MODE 1：第 i 個 beat（= word 2i、2i+1）XOR XTEA_k(v0=i, v1=0)。做兩次 = 還原"""
    out = []
    for i in range(0, len(words), 2):
        a, b = xtea(i // 2, 0, k)
        out += [words[i] ^ a, words[i + 1] ^ b]
    return out


def beats(words):
    return [words[i] | (words[i + 1] << 32) for i in range(0, len(words), 2)]


def main(outdir):
    # 標準 XTEA 測試向量（key 000102..0F、明文 4142434445464748 → 497df3d072612cb5，word 用 big endian 讀）
    v0, v1 = xtea(0x41424344, 0x45464748, [0x00010203, 0x04050607, 0x08090A0B, 0x0C0D0E0F])
    assert (v0, v1) == (0x497DF3D0, 0x72612CB5), hex(v0) + hex(v1)

    rnd = random.Random(1)
    words = [rnd.getrandbits(32) for _ in range(2 * N)]
    out_l, out_x = lfsr(words, LFSR_KEY), xtea_ctr(words, XTEA_KEY)
    assert lfsr(out_l, LFSR_KEY) == words and xtea_ctr(out_x, XTEA_KEY) == words
    for name, w in (("in", words), ("lfsr", out_l), ("xtea", out_x)):
        with open(os.path.join(outdir, name + ".hex"), "w") as f:
            f.writelines("%016x\n" % b for b in beats(w))
    print("model: %d beats, lfsr/xtea 各做兩次都還原" % N)


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else ".")
