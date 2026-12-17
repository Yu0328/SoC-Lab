"""docs/bd.pdf（Vivado write_bd_layout，頁面是橫放的）→ 轉正、裁掉空白 → docs/bd.png"""
import os, pymupdf
from PIL import Image, ImageChops
here = os.path.dirname(os.path.abspath(__file__))
pix = pymupdf.open(os.path.join(here, "bd.pdf"))[0].get_pixmap(dpi=200)
img = Image.frombytes("RGB", (pix.width, pix.height), pix.samples).transpose(Image.ROTATE_270)
box = ImageChops.difference(img, Image.new("RGB", img.size, "white")).getbbox()
img.crop((box[0] - 20, box[1] - 20, box[2] + 20, box[3] + 20)).save(os.path.join(here, "bd.png"))
print("ok", img.size)
