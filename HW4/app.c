// HW4 應用程式（白板上的方框）：開啟裝置檔 → 讀寫
// 功能跟 HW2 RTL 版的 main.c 一樣：LED 跑馬燈，按一下按鈕暫停／再按一下繼續。
// 切換 6 次（暫停／繼續 3 輪）後結束、回傳 0。
// rmmod 之後再執行，open() 會失敗，程式回傳 1（老師要求「拔掉 driver 必須失敗」）。
#include <stdio.h>
#include <unistd.h>
#include <fcntl.h>
#include <sys/ioctl.h>
#include "btnled.h"

#define TOGGLES 6

int main(void)
{
	char buf[8];
	int fd, btn, count, seen = 0, toggles = 0, paused = 0;
	unsigned int led = 0x01;

	fd = open("/dev/btnled", O_RDWR);           // 開啟裝置檔
	if (fd < 0) {
		perror("open /dev/btnled");
		return 1;
	}

	ioctl(fd, BTNLED_CLEAR);                    // ioctl：按壓計數歸零
	ioctl(fd, BTNLED_GET_BTN, &btn);            // ioctl：讀按鈕目前狀態
	printf("button now = %d\n", btn);

	if (lseek(fd, 0, SEEK_SET) < 0)             // seek：這個裝置不支援，預期失敗
		perror("lseek (expected)");

	write(fd, "0", 1);                          // write：LED 全滅
	printf("press the button to start\n");
	if (read(fd, buf, sizeof(buf)) <= 0) {      // read：睡到按鈕被按（ISR 叫醒）
		close(fd);
		return 1;
	}
	usleep(200000);                             // 等彈跳結束
	ioctl(fd, BTNLED_GET_COUNT, &seen);         // 開始那一下不算切換

	printf("marquee running, press the button to pause/resume (%d times to exit)\n", TOGGLES);
	while (toggles < TOGGLES) {
		write(fd, buf, snprintf(buf, sizeof(buf), "%u", led));   // write：LED 顯示目前位置
		usleep(200000);

		// 計數是 ISR 在 driver 裡累加的；200 ms 內多次（彈跳）只算一次切換，跟 HW2 的去彈跳一樣
		ioctl(fd, BTNLED_GET_COUNT, &count);    // ioctl：不等待，直接讀計數
		if (count != seen) {
			seen = count;
			paused = !paused;
			toggles++;
			printf("[btn] presses=%d -> %s\n", count, paused ? "PAUSE" : "RUN");
		}
		if (!paused)
			led = ((led << 1) | (led >> 7)) & 0xFF;
	}

	write(fd, "0", 1);                          // 結束前 LED 全滅
	close(fd);
	return 0;
}
