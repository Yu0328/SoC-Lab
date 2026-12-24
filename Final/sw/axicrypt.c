// 期末專案應用程式：AXI DMA 影像加解密
//
//   ./axicrypt demo <320x240.ppm> [--video frames.mjpg] [--fps N] [--net] [--order N]
//        HDMI demo：圖片放進畫面記憶體並顯示在螢幕上，然後看板子的按鈕
//          BTNC  用 XTEA 加密／解密（key = 指撥開關 SW3~0，七段顯示器會顯示是第幾把）
//          BTNL  用 LFSR 加密／解密（同一把 key）
//          BTNU  換回原圖
//          BTNR  切到影片（有給 --video 時；影片裡再按 BTNR 切回圖片）
//          BTND  結束
//          SW7   慢動作：IP 每讀一批就停一下，螢幕上看得到 DMA 一批一批往下掃
//        每按一次都會用 CPU 算一次比對結果和時間。--net：同時把畫面傳給筆電（pc/netview.py，port 5000）
//   ./axicrypt file <lfsr|xtea> <key> <in.pgm|in.ppm> <out> [burst] [maxout]
//        檔案加解密：像素交給 IP，header 不動；同一把 key 再做一次就還原
//   ./axicrypt video <frames.mjpg> [fps]
//        影片：320×240 JPEG 連續播放（pc/video_prep.sh 產生）；BTNC 硬體 XTEA 開／關、BTNL CPU XTEA 開／關（比 fps）、BTND 結束
//        SW6 = nonce：每張畫面換 key；關掉時每張用同一串亂數，加密後還看得出動作（CTR 重複使用亂數的弱點）
//   ./axicrypt bench           PPA：同一份 512 KB 資料，各種模式／burst／maxout，硬體和 CPU 比時間、比結果
//   ./axicrypt disp <0|1> [order]、./axicrypt i2c <reg> [val]    HDMI 除錯用
//
// 不管哪個模式都先 open("/dev/axicrypt")：rmmod 之後執行一定失敗、回傳 1
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <fcntl.h>
#include <signal.h>
#include <stdint.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include "axicrypt.h"

#define STBI_ONLY_JPEG
#define STBI_NO_STDIO
#define STB_IMAGE_IMPLEMENTATION
#include "stb_image.h"          // public domain 的 JPEG 解碼（github.com/nothings/stb）：板子上沒有 ffmpeg／PIL

#define FB_WORDS   (AXICRYPT_FB_W * AXICRYPT_FB_H)
#define SLOW_BURST 8
#define SLOW_GAP   65000           // 慢動作：每讀 8 beat 停 0.65 ms → 300 KB 約 3 秒
#define NET_PORT   5000

static int fd;

static double now_us(void)
{
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return t.tv_sec * 1e6 + t.tv_nsec / 1e3;
}

// ======================= 加解密規則（和 rtl/、sim/model.py 一樣） =======================
// 第幾把 key → 128-bit key（seed 0 也是合法的 key）
static void key_expand(uint32_t seed, uint32_t k[4])
{
	static const uint32_t c[4] = { 0x01234567, 0x89ABCDEF, 0xFEDCBA98, 0x76543210 };
	int i;
	for (i = 0; i < 4; i++)
		k[i] = seed ^ c[i];
}

// MODE 0：每個 32-bit word XOR LFSR，LFSR 每個 word 走一步
static void cpu_lfsr(uint32_t *w, int nwords, uint32_t s)
{
	int i;
	for (i = 0; i < nwords; i++) {
		w[i] ^= s;
		s = (s >> 1) ^ ((s & 1) ? 0x80200003u : 0);
	}
}

// MODE 1：第 i 個 beat（word 2i、2i+1）XOR XTEA_k(v0 = i, v1 = 0)
static void cpu_xtea(uint32_t *w, int nwords, const uint32_t k[4])
{
	int i, r;
	for (i = 0; i < nwords / 2; i++) {
		uint32_t v0 = i, v1 = 0, sum = 0;
		for (r = 0; r < 32; r++) {
			v0 += (((v1 << 4) ^ (v1 >> 5)) + v1) ^ (sum + k[sum & 3]);
			sum += 0x9E3779B9;
			v1 += (((v0 << 4) ^ (v0 >> 5)) + v0) ^ (sum + k[(sum >> 11) & 3]);
		}
		w[2 * i] ^= v0;
		w[2 * i + 1] ^= v1;
	}
}

static void cpu_run(uint32_t *w, int bytes, int mode, const uint32_t k[4])
{
	if (mode == AXICRYPT_XTEA)
		cpu_xtea(w, bytes / 4, k);
	else
		cpu_lfsr(w, bytes / 4, k[0]);
}

// 硬體：DMA buffer 的 [offset, offset + bytes) 就地加解密，回傳 IP 的 clock 數（失敗回 -1）
static long hw_run(int offset, int bytes, int burst, int maxout, int gap, int mode, const uint32_t k[4])
{
	struct axicrypt_op op;

	memset(&op, 0, sizeof(op));
	op.offset = offset;
	op.bytes = bytes;
	op.burst = burst;
	op.maxout = maxout;
	op.gap = gap;
	op.mode = mode;
	memcpy(op.key, k, sizeof(op.key));
	if (ioctl(fd, AXICRYPT_RUN, &op)) {
		perror("ioctl AXICRYPT_RUN");
		return -1;
	}
	return op.cycles;
}

static int put_buf(const void *p, int bytes, int offset)
{
	if (pwrite(fd, p, bytes, offset) != bytes) {
		perror("pwrite");
		return -1;
	}
	return 0;
}

static int get_buf(void *p, int bytes, int offset)
{
	if (pread(fd, p, bytes, offset) != bytes) {
		perror("pread");
		return -1;
	}
	return 0;
}

static int parse_mode(const char *s)
{
	return !strcmp(s, "xtea") ? AXICRYPT_XTEA : !strcmp(s, "lfsr") ? AXICRYPT_LFSR : -1;
}

// ======================= 檔案加解密 =======================
// PGM（P5，灰階）／PPM（P6，彩色）：header 是文字，最大值後面固定接一個空白字元，再來是像素
static uint8_t *load_pnm(const char *path, int *len, int *hdr, int *w, int *h, int *size)
{
	static uint8_t file[AXICRYPT_BUF_SIZE + 256];
	int maxv;
	char type;
	FILE *f = fopen(path, "rb");

	if (!f) {
		perror(path);
		return NULL;
	}
	*len = fread(file, 1, sizeof(file), f);
	fclose(f);
	*hdr = 0;
	if (sscanf((char *)file, "P%c %d %d %d%n", &type, w, h, &maxv, hdr) != 4 ||
	    (type != '5' && type != '6') || maxv > 255 || *w <= 0 || *h <= 0) {
		fprintf(stderr, "%s: 不是 8-bit PGM（P5）或 PPM（P6）\n", path);
		return NULL;
	}
	(*hdr)++;
	*size = *w * *h * (type == '6' ? 3 : 1);
	if (*size > AXICRYPT_BUF_SIZE - 128 || *hdr + *size > *len) {
		fprintf(stderr, "%s: 影像太大或檔案不完整（像素資料上限 %d byte）\n", path, AXICRYPT_BUF_SIZE - 128);
		return NULL;
	}
	return file;
}

static int crypt_file(int mode, uint32_t seed, const char *in, const char *out, int burst, int maxout)
{
	static uint32_t hw[AXICRYPT_BUF_SIZE / 4], cpu[AXICRYPT_BUF_SIZE / 4];
	uint32_t k[4];
	int len, hdr, w, h, size, padded, ok;
	long cyc;
	double t0, t_ioctl, t_cpu;
	uint8_t *file = load_pnm(in, &len, &hdr, &w, &h, &size);
	FILE *f;

	if (!file)
		return 1;
	key_expand(seed, k);
	padded = (size + 127) & ~127;
	memset(hw, 0, padded);
	memcpy(hw, file + hdr, size);
	memcpy(cpu, hw, padded);
	if (put_buf(hw, padded, AXICRYPT_FB_SIZE))     // 放在畫面記憶體後面，不影響 HDMI
		return 1;
	t0 = now_us();
	cyc = hw_run(AXICRYPT_FB_SIZE, padded, burst, maxout, 0, mode, k);
	t_ioctl = now_us() - t0;
	if (cyc < 0 || get_buf(hw, padded, AXICRYPT_FB_SIZE))
		return 1;
	t0 = now_us();
	cpu_run(cpu, padded, mode, k);
	t_cpu = now_us() - t0;
	ok = !memcmp(hw, cpu, padded);

	f = fopen(out, "wb");
	if (!f || fwrite(file, 1, hdr, f) != (size_t)hdr || fwrite(hw, 1, size, f) != (size_t)size) {
		perror(out);
		return 1;
	}
	fclose(f);
	printf("%s key=%u burst=%d maxout=%d %dx%d %d bytes | IP %ld cycles %.1f us | ioctl %.1f us | "
	       "CPU %.1f us | %.1f MB/s | %.2fx | %s\n",
	       mode ? "xtea" : "lfsr", seed, burst, maxout, w, h, size, cyc, cyc / 100.0, t_ioctl, t_cpu,
	       padded / (cyc / 100.0), t_cpu / (cyc / 100.0), ok ? "match" : "MISMATCH");
	return ok ? 0 : 1;
}

// ======================= PPA =======================
static int bench(void)
{
	enum { BYTES = 512 * 1024 };
	static uint32_t orig[BYTES / 4], hw[BYTES / 4], cpu[BYTES / 4];
	static const int cfg[][3] = {   // mode, burst, maxout
		{ 0, 2, 1 }, { 0, 4, 1 }, { 0, 8, 1 }, { 0, 16, 1 },
		{ 0, 2, 4 }, { 0, 4, 4 }, { 0, 8, 4 }, { 0, 16, 2 }, { 0, 16, 4 },
		{ 1, 16, 1 }, { 1, 16, 2 }, { 1, 16, 4 },
	};
	double t_cpu[2], t0;
	uint32_t k[4];
	int i, m, fail = 0;

	key_expand(3, k);
	srand(1);
	for (i = 0; i < BYTES / 4; i++)
		orig[i] = rand() ^ (rand() << 16);
	for (m = 0; m < 2; m++) {               // CPU 基準：在一般（有 cache）的記憶體上跑
		memcpy(cpu, orig, BYTES);
		t0 = now_us();
		cpu_run(cpu, BYTES, m, k);
		t_cpu[m] = now_us() - t0;
	}
	printf("PPA bench：%d KB，CPU（ARM 667 MHz）LFSR %.0f us = %.1f MB/s、XTEA %.0f us = %.1f MB/s\n",
	       BYTES / 1024, t_cpu[0], BYTES / t_cpu[0], t_cpu[1], BYTES / t_cpu[1]);
	printf("mode burst maxout |   cycles |     us |   MB/s | vs CPU | result\n");
	for (i = 0; i < (int)(sizeof(cfg) / sizeof(cfg[0])); i++) {
		int mode = cfg[i][0], ok;
		long cyc;

		memcpy(cpu, orig, BYTES);
		cpu_run(cpu, BYTES, mode, k);
		if (put_buf(orig, BYTES, 0))
			return 1;
		cyc = hw_run(0, BYTES, cfg[i][1], cfg[i][2], 0, mode, k);
		if (cyc < 0 || get_buf(hw, BYTES, 0))
			return 1;
		ok = !memcmp(hw, cpu, BYTES);
		fail |= !ok;
		printf("%-4s %5d %6d | %8ld | %6.0f | %6.1f | %5.2fx | %s\n", mode ? "xtea" : "lfsr",
		       cfg[i][1], cfg[i][2], cyc, cyc / 100.0, BYTES / (cyc / 100.0),
		       t_cpu[mode] / (cyc / 100.0), ok ? "ok" : "MISMATCH");
	}
	puts(fail ? "BENCH_FAIL" : "BENCH_OK");
	return fail;
}

// ======================= HDMI demo =======================
static uint32_t orig[FB_WORDS], shadow[FB_WORDS], cur[FB_WORDS];
static int lsock = -1, csock = -1;

static int load_fb_image(const char *path)
{
	int len, hdr, w, h, size, i;
	uint8_t *file = load_pnm(path, &len, &hdr, &w, &h, &size), *p;

	if (!file)
		return -1;
	if (w != AXICRYPT_FB_W || h != AXICRYPT_FB_H || size != FB_WORDS * 3) {
		fprintf(stderr, "%s: demo 要 320x240 的彩色 PPM（用 pc/crypt_demo.py prep 照片 --demo 產生）\n", path);
		return -1;
	}
	for (i = 0, p = file + hdr; i < FB_WORDS; i++, p += 3)
		orig[i] = (p[0] << 16) | (p[1] << 8) | p[2];     // 0x00RRGGBB
	return 0;
}

// 筆電連線：不擋住主迴圈（listen socket 設成 nonblocking）
static void net_init(void)
{
	struct sockaddr_in a;
	int one = 1;

	signal(SIGPIPE, SIG_IGN);
	lsock = socket(AF_INET, SOCK_STREAM, 0);
	setsockopt(lsock, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
	memset(&a, 0, sizeof(a));
	a.sin_family = AF_INET;
	a.sin_port = htons(NET_PORT);
	if (bind(lsock, (struct sockaddr *)&a, sizeof(a)) || listen(lsock, 1)) {
		perror("net");
		close(lsock);
		lsock = -1;
		return;
	}
	fcntl(lsock, F_SETFL, O_NONBLOCK);
	printf("等筆電連線：python pc/netview.py <板子 IP>（port %d）\n", NET_PORT);
}

// 送一張畫面：一行文字狀態 + 320×240×3 byte RGB
static void net_send(const char *info)
{
	static uint8_t rgb[FB_WORDS * 3];
	char line[256];
	int i, n;

	if (csock < 0)
		return;
	for (i = 0; i < FB_WORDS; i++) {
		rgb[3 * i] = cur[i] >> 16;
		rgb[3 * i + 1] = cur[i] >> 8;
		rgb[3 * i + 2] = cur[i];
	}
	n = snprintf(line, sizeof(line), "%s\n", info);
	if (send(csock, line, n, 0) != n || send(csock, rgb, sizeof(rgb), 0) != (ssize_t)sizeof(rgb)) {
		close(csock);
		csock = -1;
	}
}

static int video(const char *path, int fps, int order);

static int demo(const char *path, int net, int order, const char *vpath, int fps)
{
	uint32_t io, last = 0, k[4], v;
	char info[200] = "原圖";
	int quit = 0;

	if (load_fb_image(path))
		return 1;
	memcpy(shadow, orig, sizeof(orig));
	memcpy(cur, orig, sizeof(orig));
	if (put_buf(orig, sizeof(orig), 0))
		return 1;
	ioctl(fd, AXICRYPT_FB, &(uint32_t){ 0 });   // video 可能把 HDMI 指到別的位置
	v = 1 | (order << 1);
	if (ioctl(fd, AXICRYPT_DISP, &v)) {
		perror("ioctl AXICRYPT_DISP（ADV7511 設定失敗？）");
		return 1;
	}
	ioctl(fd, AXICRYPT_SET_LED, &(uint32_t){ 0 });
	if (net)
		net_init();
	puts("BTNC = XTEA 加解密、BTNL = LFSR、BTNU = 原圖、BTND = 結束；SW3~0 選 key、SW7 慢動作");

	while (!quit) {
		uint32_t press;
		int mode = -1;

		if (lsock >= 0 && csock < 0 && (csock = accept(lsock, NULL, NULL)) >= 0) {
			fcntl(csock, F_SETFL, 0);
			net_send(info);
		}
		if (ioctl(fd, AXICRYPT_GET_IO, &io)) {
			perror("ioctl AXICRYPT_GET_IO");
			return 1;
		}
		press = io & ~last & 0x1F;          // 剛按下去的按鈕
		last = io;
		if (press & AXICRYPT_BTN_D)
			quit = 1;
		else if ((press & AXICRYPT_BTN_R) && vpath) {
			int r = video(vpath, fps, order);
			if (r == 1)
				return 1;
			quit = !r;
			if (put_buf(cur, sizeof(cur), 0))         // 回到圖片：畫面還原成切走前的樣子
				return 1;
			ioctl(fd, AXICRYPT_SET_LED, &(uint32_t){ memcmp(cur, orig, sizeof(cur)) ? 0xFF : 0 });
			ioctl(fd, AXICRYPT_GET_IO, &last);
			puts("圖片：BTNC = XTEA、BTNL = LFSR、BTNU = 原圖、BTNR = 影片、BTND = 結束");
			fflush(stdout);
			continue;
		} else if (press & AXICRYPT_BTN_U) {
			memcpy(shadow, orig, sizeof(orig));
			memcpy(cur, orig, sizeof(orig));
			if (put_buf(orig, sizeof(orig), 0))
				return 1;
			strcpy(info, "原圖");
		} else if (press & AXICRYPT_BTN_C)
			mode = AXICRYPT_XTEA;
		else if (press & AXICRYPT_BTN_L)
			mode = AXICRYPT_LFSR;

		if (mode >= 0) {
			int seed = (io >> 8) & 0xF, slow = (io >> 15) & 1, ok, plain;
			long cyc;
			double t0, t_cpu;

			key_expand(seed, k);
			cyc = hw_run(0, sizeof(orig), slow ? SLOW_BURST : 16, 4,
				     slow ? SLOW_GAP : 0, mode, k);
			if (cyc < 0)
				return 1;
			t0 = now_us();
			cpu_run(shadow, sizeof(shadow), mode, k);   // CPU 也做一次：比時間、驗證結果
			t_cpu = now_us() - t0;
			if (get_buf(cur, sizeof(cur), 0))
				return 1;
			ok = !memcmp(cur, shadow, sizeof(cur));
			plain = !memcmp(cur, orig, sizeof(cur));
			ioctl(fd, AXICRYPT_SET_LED, &(uint32_t){ plain ? 0 : 0xFF });
			snprintf(info, sizeof(info), "%s key=%d | IP %.0f us | CPU %.0f us | %.1fx | %s | %s%s",
				 mode ? "XTEA" : "LFSR", seed, cyc / 100.0, t_cpu, t_cpu / (cyc / 100.0),
				 ok ? "和 CPU 相同" : "和 CPU 不同！", plain ? "原圖" : "加密中",
				 slow ? "（慢動作）" : "");
			puts(info);
			fflush(stdout);
		}
		if (mode >= 0 || (press & AXICRYPT_BTN_U))
			net_send(info);
		usleep(10000);
	}
	if (csock >= 0)
		close(csock);
	if (lsock >= 0)
		close(lsock);
	return 0;
}

// ======================= 影片 =======================
// JPEG 一張接一張的檔案 → 全部先解成 0x00RRGGBB（播放時不被解碼拖慢）→ 循環播放
// double buffering：寫進看不到的那塊 → （加密）→ HDMI 切過去 → 等下一張畫面開始，舊的那塊才能再寫
// 3×5 點陣字（每列 3 bit，由上往下），放大 3 倍畫在畫面左上角：顯示模式和 fps
// 回傳黑底的寬度（像素），高度固定 21 行
static int draw_text(uint32_t *fb, const char *t)
{
	static const char *ch = "0123456789.OFHWCPUNS ";
	static const uint16_t g[] = { 0x7B6F, 0x2C97, 0x73E7, 0x73CF, 0x5BC9, 0x79CF, 0x79EF, 0x7249, 0x7BEF, 0x7BCF,
				      0x0002, 0x7B6F, 0x79A4, 0x5BED, 0x5B7D, 0x7927, 0x7BE4, 0x5B6F, 0x5FED, 0x79CF, 0 };
	int n = strlen(t), x, y, i;

	for (y = 0; y < 21; y++)                           // 黑底
		for (x = 0; x < n * 12 + 6; x++)
			fb[y * AXICRYPT_FB_W + x] = 0;
	for (i = 0; i < n; i++) {
		const char *q = strchr(ch, t[i]);
		uint16_t b = q ? g[q - ch] : 0;
		for (y = 0; y < 15; y++)
			for (x = 0; x < 9; x++)
				if (b >> (14 - (y / 3) * 3 - x / 3) & 1)
					fb[(y + 3) * AXICRYPT_FB_W + 3 + i * 12 + x] = 0xFFFF00;
	}
	return n * 12 + 6;
}

// 回傳 0 = BTND 結束、3 = BTNR 切回圖片、1 = 錯誤
static int video(const char *path, int fps, int order)
{
	static const char *name[3] = { "原影片", "硬體 XTEA", "CPU XTEA" };
	static const char *tag[3] = { "OFF", "HW", "CPU" };
	static uint32_t *frames;                           // 解碼一次就留著：圖片／影片來回切換不用重解
	static int n;
	FILE *f;
	uint8_t *file;
	uint32_t *tmp, io, last, k[4], v, fr, seq = 0;
	long len, p, e;
	int i, mode = 0, back = 1, cnt = 0, w, h, c, ret = 0;
	double next, t1, enc = 0, shown = 0;
	char txt[32];

	tmp = malloc(AXICRYPT_FB_SIZE);
	if (!tmp)
		return 1;
	if (frames)
		goto play;
	f = fopen(path, "rb");
	if (!f) {
		perror(path);
		return 1;
	}
	fseek(f, 0, SEEK_END);
	len = ftell(f);
	rewind(f);
	file = malloc(len);
	if (!file || fread(file, 1, len, f) != (size_t)len) {
		fprintf(stderr, "%s: 讀檔失敗\n", path);
		return 1;
	}
	fclose(f);
	for (p = 0; p + 4 < len; p = e + 2) {           // ffmpeg 的 mjpeg：每張 FFD8 開頭、FFD9 結尾，中間不會出現 FFD9
		uint8_t *rgb;
		for (e = p + 2; e + 1 < len && !(file[e] == 0xFF && file[e + 1] == 0xD9); e++)
			;
		rgb = stbi_load_from_memory(file + p, e + 2 - p, &w, &h, &c, 3);
		if (!rgb || w != AXICRYPT_FB_W || h != AXICRYPT_FB_H) {
			fprintf(stderr, "第 %d 張不是 320x240 JPEG\n", n);
			return 1;
		}
		frames = realloc(frames, (size_t)(n + 1) * AXICRYPT_FB_SIZE);
		if (!frames) {
			fputs("記憶體不夠\n", stderr);
			return 1;
		}
		for (i = 0; i < FB_WORDS; i++)
			frames[(size_t)n * FB_WORDS + i] = rgb[3 * i] << 16 | rgb[3 * i + 1] << 8 | rgb[3 * i + 2];
		stbi_image_free(rgb);
		n++;
	}
	free(file);
	if (!n)
		return 1;
play:
	printf("影片 %d 張、%d fps；BTNC 硬體 XTEA、BTNL CPU XTEA、BTNR 切回圖片、BTND 結束；SW3~0 選 key、SW6 nonce\n", n, fps);
	if (put_buf(frames, AXICRYPT_FB_SIZE, 0) || ioctl(fd, AXICRYPT_FB, &(uint32_t){ 0 }))
		return 1;
	v = 1 | (order << 1);
	if (ioctl(fd, AXICRYPT_DISP, &v)) {
		perror("ioctl AXICRYPT_DISP");
		return 1;
	}
	ioctl(fd, AXICRYPT_SET_LED, &(uint32_t){ 0 });
	ioctl(fd, AXICRYPT_GET_IO, &last);                 // 切進來時還按著的 BTNR 不算
	next = t1 = now_us();
	for (i = 0;; i = (i + 1) % n) {
		uint32_t *src = frames + (size_t)i * FB_WORDS, press;
		int off = back * AXICRYPT_FB_SIZE;
		double t0, now;

		if (ioctl(fd, AXICRYPT_GET_IO, &io))
			return 1;
		press = io & ~last & 0x1F;
		last = io;
		if (press & (AXICRYPT_BTN_D | AXICRYPT_BTN_R)) {
			ret = press & AXICRYPT_BTN_D ? 0 : 3;
			break;
		}
		if (press & (AXICRYPT_BTN_C | AXICRYPT_BTN_L)) {
			int want = press & AXICRYPT_BTN_C ? 1 : 2;
			mode = mode == want ? 0 : want;
			ioctl(fd, AXICRYPT_SET_LED, &(uint32_t){ mode ? 0xFF : 0 });
			cnt = 0;
			enc = 0;
			t1 = now_us();
		}
		key_expand((io >> 8) & 0xF, k);
		if (io >> 14 & 1)                      // SW6 nonce：每張畫面的 key 都不同 → 亂數不重複
			k[0] ^= ++seq;
		memcpy(tmp, src, AXICRYPT_FB_SIZE);
		snprintf(txt, sizeof(txt), "%s %.1f FPS%s", tag[mode], shown, io >> 14 & 1 ? " N" : "");
		t0 = now_us();
		if (mode == 2) {                       // CPU 加密：算完才寫進去
			cpu_xtea(tmp, FB_WORDS, k);
			enc += now_us() - t0;
			draw_text(tmp, txt);               // 加密完才畫字：加密中也看得到 fps
			if (put_buf(tmp, AXICRYPT_FB_SIZE, off))
				return 1;
		} else {
			long cyc = 0;
			if (put_buf(tmp, AXICRYPT_FB_SIZE, off) ||
			    (mode == 1 && (cyc = hw_run(off, AXICRYPT_FB_SIZE, 16, 4, 0, AXICRYPT_XTEA, k)) < 0))
				return 1;
			enc += cyc / 100.0;
			w = draw_text(tmp, txt);           // IP 加密完，只把字那一小塊蓋上去
			for (c = 0; c < 21; c++)
				if (put_buf(tmp + c * AXICRYPT_FB_W, w * 4, off + c * AXICRYPT_FB_W * 4))
					return 1;
		}
		ioctl(fd, AXICRYPT_FRAMES, &fr);
		if (ioctl(fd, AXICRYPT_FB, &(uint32_t){ off }))
			return 1;
		do {                                   // 等 HDMI 開始掃新的一張：之後舊的那塊才沒人在讀
			usleep(1000);
			ioctl(fd, AXICRYPT_FRAMES, &v);
		} while (v == fr);
		back ^= 1;

		now = now_us();
		if (++cnt, now - t1 >= 1e6) {
			shown = cnt * 1e6 / (now - t1);
			printf("%-10s | %5.1f fps | 加密一張 %6.0f us%s\n", name[mode], shown, enc / cnt,
			       io >> 14 & 1 ? " | nonce" : "");
			fflush(stdout);
			cnt = 0;
			enc = 0;
			t1 = now;
		}
		next += 1e6 / fps;
		if (next > now)
			usleep(next - now);
		else
			next = now;                        // 來不及：不追，直接掉格
	}
	ioctl(fd, AXICRYPT_FB, &(uint32_t){ 0 });
	ioctl(fd, AXICRYPT_SET_LED, &(uint32_t){ 0 });
	free(tmp);
	return ret;
}

int main(int argc, char **argv)
{
	int ret = 2;

	fd = open("/dev/axicrypt", O_RDWR);
	if (fd < 0) {
		perror("open /dev/axicrypt");
		return 1;
	}
	if (argc >= 2 && !strcmp(argv[1], "bench"))
		ret = bench();
	else if (argc >= 6 && !strcmp(argv[1], "file") && parse_mode(argv[2]) >= 0)
		ret = crypt_file(parse_mode(argv[2]), strtoul(argv[3], NULL, 0), argv[4], argv[5],
				 argc > 6 ? atoi(argv[6]) : 16, argc > 7 ? atoi(argv[7]) : 4);
	else if (argc >= 3 && !strcmp(argv[1], "video"))
		ret = video(argv[2], argc > 3 ? atoi(argv[3]) : 30, 3) == 1;
	else if (argc >= 3 && !strcmp(argv[1], "demo")) {
		int i, net = 0, order = 3, fps = 30;   // order 3 = Y／C、Cb／Cr 都對調：這塊板子上板試出來的
		const char *vpath = NULL;
		for (i = 3; i < argc; i++) {
			if (!strcmp(argv[i], "--net"))
				net = 1;
			else if (!strcmp(argv[i], "--video") && i + 1 < argc)
				vpath = argv[++i];
			else if (!strcmp(argv[i], "--fps") && i + 1 < argc)
				fps = atoi(argv[++i]);
			else if (!strcmp(argv[i], "--order") && i + 1 < argc)
				order = atoi(argv[++i]);
		}
		ret = demo(argv[2], net, order, vpath, fps);
	} else if (argc >= 3 && !strcmp(argv[1], "disp")) {
		uint32_t v = atoi(argv[2]) | ((argc > 3 ? atoi(argv[3]) : 3) << 1), fr0, fr1;
		ret = ioctl(fd, AXICRYPT_DISP, &v) ? (perror("ioctl AXICRYPT_DISP"), 1) : 0;
		ioctl(fd, AXICRYPT_FRAMES, &fr0);
		usleep(100000);
		ioctl(fd, AXICRYPT_FRAMES, &fr1);
		printf("HDMI %u frames/0.1 s（約 6 才對）\n", fr1 - fr0);
	} else if (argc >= 3 && !strcmp(argv[1], "i2c")) {
		uint32_t v = (strtoul(argv[2], NULL, 0) & 0xFF) << 8;
		if (argc > 3)
			v |= 1 << 16 | (strtoul(argv[3], NULL, 0) & 0xFF);
		ret = ioctl(fd, AXICRYPT_I2C, &v) ? (perror("ioctl AXICRYPT_I2C"), 1) : 0;
		if (!ret)
			printf("ADV7511[0x%02lx] %s 0x%02x\n", strtoul(argv[2], NULL, 0) & 0xFF,
			       argc > 3 ? "<-" : "=", argc > 3 ? (unsigned)strtoul(argv[3], NULL, 0) & 0xFF : v);
	} else
		fprintf(stderr, "usage: %s demo <320x240.ppm> [--video f.mjpg] [--fps N] [--net] [--order N] | video <frames.mjpg> [fps] | bench |\n"
			"       file <lfsr|xtea> <key> <in> <out> [burst] [maxout] | disp <0|1> [order] | i2c <reg> [val]\n",
			argv[0]);
	close(fd);
	return ret;
}
