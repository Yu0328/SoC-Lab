// driver（axicrypt_drv.c）和應用程式（axicrypt.c）共用的定義
#ifndef AXICRYPT_H
#define AXICRYPT_H

#ifdef __KERNEL__
#include <linux/ioctl.h>
#include <linux/types.h>
#else
#include <sys/ioctl.h>
#include <stdint.h>
#endif

#define AXICRYPT_BUF_SIZE  (1024 * 1024)   // DMA buffer；最前面 300 KB 同時是 HDMI 的畫面記憶體
#define AXICRYPT_FB_W      320
#define AXICRYPT_FB_H      240
#define AXICRYPT_FB_SIZE   (AXICRYPT_FB_W * AXICRYPT_FB_H * 4)   // 像素 0x00RRGGBB

#define AXICRYPT_LFSR      0
#define AXICRYPT_XTEA      1

struct axicrypt_op {
	// in
	uint32_t offset;    // 從 DMA buffer 的第幾個 byte 開始（128 的倍數）
	uint32_t bytes;     // 多少 byte（burst × 8 的倍數）
	uint32_t burst;     // 2 / 4 / 8 / 16
	uint32_t maxout;    // 1~4，且 burst × maxout ≤ 64
	uint32_t gap;       // 每個讀取 burst 之後停幾個 clock（慢動作）
	uint32_t mode;      // AXICRYPT_LFSR / AXICRYPT_XTEA
	uint32_t key[4];    // XTEA 128-bit key；LFSR 只用 key[0]（不能是 0）
	// out
	uint32_t cycles;    // IP 花了幾個 clock（100 MHz）
};

#define AXICRYPT_RUN      _IOWR('x', 1, struct axicrypt_op)
#define AXICRYPT_SET_LED  _IOW('x', 2, uint32_t)
#define AXICRYPT_GET_IO   _IOR('x', 3, uint32_t)    // [4:0] 按鈕 {C,R,L,D,U}、[15:8] SW7~0
#define AXICRYPT_DISP     _IOW('x', 4, uint32_t)    // bit0 開關、bit1 Y／C 對調、bit2 Cb／Cr 對調；第一次開會設定 ADV7511
#define AXICRYPT_I2C      _IOWR('x', 5, uint32_t)   // in：(寫?1:0)<<16 | reg<<8 | val；out：讀到的值
#define AXICRYPT_FRAMES   _IOR('x', 6, uint32_t)
#define AXICRYPT_FB       _IOW('x', 7, uint32_t)    // HDMI 改顯示 buffer 的哪個位置（128 的倍數），影片 double buffering 用

#define AXICRYPT_BTN_U  0x01
#define AXICRYPT_BTN_D  0x02
#define AXICRYPT_BTN_L  0x04
#define AXICRYPT_BTN_R  0x08
#define AXICRYPT_BTN_C  0x10

#endif
