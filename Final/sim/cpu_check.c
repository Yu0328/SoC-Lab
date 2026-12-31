// 檢查 app 裡的 CPU 版本（sw/axicrypt.c 的 cpu_lfsr、cpu_xtea）和 golden model 一樣
//   在 WSL：gcc -w -o /tmp/cpu_check cpu_check.c -lm && /tmp/cpu_check   （先跑過 run.sh 產生 *.hex）
#define main app_main
#include "../sw/axicrypt.c"
#undef main
static int load(const char *p, uint32_t *w, int n)
{
	FILE *f = fopen(p, "r");
	unsigned long long b;
	int i;
	for (i = 0; f && i < n && fscanf(f, "%llx", &b) == 1; i++) {
		w[2 * i] = (uint32_t)b;
		w[2 * i + 1] = (uint32_t)(b >> 32);
	}
	if (f) fclose(f);
	return i;
}
int main(void)
{
	static uint32_t in[512], lf[512], xt[512], w[512];
	const uint32_t k[4] = { 0x01234567, 0x89ABCDEF, 0xFEDCBA98, 0x76543210 };
	int n = load("in.hex", in, 256), bad = 0, i;
	load("lfsr.hex", lf, 256);
	load("xtea.hex", xt, 256);
	memcpy(w, in, sizeof(w));
	cpu_lfsr(w, 2 * n, 0x1234ABCD);
	for (i = 0; i < 2 * n; i++) bad += w[i] != lf[i];
	printf("cpu_lfsr: words=%d mismatches=%d -> %s\n", 2 * n, bad, bad ? "FAIL" : "PASS");
	memcpy(w, in, sizeof(w));
	cpu_xtea(w, 2 * n, k);
	for (i = bad = 0; i < 2 * n; i++) bad += w[i] != xt[i];
	printf("cpu_xtea: words=%d mismatches=%d -> %s\n", 2 * n, bad, bad ? "FAIL" : "PASS");
	return bad != 0;
}
