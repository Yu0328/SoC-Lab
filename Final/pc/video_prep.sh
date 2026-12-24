#!/bin/sh
# 筆電：影片 → 320×240 JPEG 一張接一張（./axicrypt video 吃的格式）。中間裁成 4:3 再縮小，不壓扁
#   sh pc/video_prep.sh 影片.mp4 [fps] [輸出]      → 預設 build/crypt/video.mjpg
# q:v 5 約每張 9 KB：5 秒 24 fps 約 1 MB，序列埠傳約 6 分鐘
IN="$1"; FPS="${2:-24}"; OUT="${3:-$(dirname "$0")/../build/crypt/video.mjpg}"
ffmpeg -v error -y -i "$IN" -vf "fps=$FPS,crop='min(iw,ih*4/3)':'min(ih,iw*3/4)',scale=320:240" -q:v 5 -f mjpeg "$OUT"
ls -l "$OUT"
