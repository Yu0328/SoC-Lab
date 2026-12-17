"""筆電端視窗：接收板子 `./axicrypt demo demo.ppm --net` 傳來的畫面（HDMI 螢幕的備案）

    python netview.py <板子 IP> [--selftest]

板子每按一次按鈕就送：一行文字狀態（\\n 結尾）+ 320×240×3 byte RGB。
畫面就是板子 DMA buffer 裡真正的資料（IP 加密後 pread 出來），不是筆電自己算的。
網路線直接接筆電和板子時，兩邊設同網段的固定 IP，例如：
    板子： ifconfig eth0 192.168.10.2 up
    筆電： 乙太網路介面卡設 192.168.10.1 / 255.255.255.0
需要 Pillow（tkinter 是 Python 內建）。
"""
import socket
import sys
import threading
import tkinter as tk

from PIL import Image, ImageTk

W, H, SCALE, PORT = 320, 240, 2, 5000
FRAME = W * H * 3


def read_frames(sock):
    """一直讀：回傳 (狀態文字, PIL 圖) 的 generator；連線斷了就結束"""
    buf = b""
    while True:
        while b"\n" not in buf:
            d = sock.recv(65536)
            if not d:
                return
            buf += d
        line, buf = buf.split(b"\n", 1)
        while len(buf) < FRAME:
            d = sock.recv(65536)
            if not d:
                return
            buf += d
        yield line.decode("utf-8", "replace"), Image.frombytes("RGB", (W, H), buf[:FRAME])
        buf = buf[FRAME:]


def main(host):
    root = tk.Tk()
    root.title("axicrypt：板子 DMA buffer 的畫面")
    pic = tk.Label(root, bg="black", width=W * SCALE, height=H * SCALE)
    pic.pack()
    text = tk.Label(root, text="連線到 %s:%d ..." % (host, PORT), font=("Microsoft JhengHei", 12))
    text.pack(fill="x")
    sock = socket.create_connection((host, PORT), timeout=10)
    sock.settimeout(None)

    def show(info, img):
        photo = ImageTk.PhotoImage(img.resize((W * SCALE, H * SCALE), Image.NEAREST))
        pic.configure(image=photo, width=W * SCALE, height=H * SCALE)
        pic.image = photo
        text.configure(text=info)

    def worker():
        for info, img in read_frames(sock):
            root.after(0, show, info, img)
        root.after(0, text.configure, {"text": "連線中斷"})

    threading.Thread(target=worker, daemon=True).start()
    root.protocol("WM_DELETE_WINDOW", lambda: (sock.close(), root.destroy()))
    root.mainloop()


def selftest():
    """用 socketpair 模擬板子送兩張畫面，確認拆封包正確"""
    a, b = socket.socketpair()
    frames = [bytes([i % 256]) * FRAME for i in (7, 200)]
    for i, f in enumerate(frames):
        a.sendall(("info %d\n" % i).encode() + f)
    a.close()
    got = list(read_frames(b))
    assert [g[0] for g in got] == ["info 0", "info 1"]
    assert [g[1].tobytes() for g in got] == frames
    print("netview selftest PASS")


if __name__ == "__main__":
    if "--selftest" in sys.argv:
        selftest()
    elif len(sys.argv) > 1:
        main(sys.argv[1])
    else:
        print(__doc__)
