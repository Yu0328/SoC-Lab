// driver（btnled.c）和應用程式（app.c）共用的 ioctl 定義
#ifndef BTNLED_H
#define BTNLED_H

#include <linux/ioctl.h>

#define BTNLED_MAGIC      'b'
#define BTNLED_CLEAR      _IO(BTNLED_MAGIC, 0)         // 按鈕計數歸零
#define BTNLED_GET_BTN    _IOR(BTNLED_MAGIC, 1, int)   // 讀按鈕目前狀態（0／1）
#define BTNLED_GET_COUNT  _IOR(BTNLED_MAGIC, 2, int)   // 讀累計按壓次數（不等待）

#endif
