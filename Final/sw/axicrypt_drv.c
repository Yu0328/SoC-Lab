// 期末專案 driver：crypt_ip（AXI DMA 影像加解密 + HDMI 顯示）的 char device，/dev/axicrypt
//
//   insmod axicrypt_drv.ko [base=0x43C00000] [gic_irq=61]   ← 換板子時位址、中斷號用參數改，不用重編
//   /dev/axicrypt 的內容就是 DMA buffer（1 MB；最前面 300 KB 同時是 HDMI 的畫面記憶體）：
//     lseek + write → 放資料（copy_from_user）
//     lseek + read  → 讀結果（copy_to_user）
//     ioctl(AXICRYPT_RUN)  → 叫 IP 用 DMA 加解密一段，睡到中斷進來才回傳
//     ioctl(AXICRYPT_DISP) → 開 HDMI 顯示；第一次開會用 I2C 設定 ADV7511
//
// 只用 4.0 和 4.19 都有的 API；編譯時用 KDIR 指定和板子相同的 kernel source。
#include <linux/module.h>
#include <linux/init.h>
#include <linux/fs.h>
#include <linux/cdev.h>
#include <linux/device.h>
#include <linux/io.h>
#include <linux/interrupt.h>
#include <linux/irqdomain.h>
#include <linux/of.h>
#include <linux/of_irq.h>
#include <linux/uaccess.h>
#include <linux/completion.h>
#include <linux/mutex.h>
#include <linux/dma-mapping.h>
#include <linux/delay.h>
#include <linux/jiffies.h>
#include <linux/math64.h>
#include <linux/kernel.h>
#include "axicrypt.h"

#define DRV_NAME   "axicrypt"
#define BUF_SIZE   AXICRYPT_BUF_SIZE
// IP 暫存器（rtl/crypt_ip.v）
#define REG_CTRL   0x00
#define REG_STATUS 0x04
#define REG_IER    0x08
#define REG_ADDR   0x0C
#define REG_NUM    0x10
#define REG_BURST  0x14
#define REG_MAXOUT 0x18
#define REG_GAP    0x1C
#define REG_MODE   0x20
#define REG_KEY0   0x24
#define REG_CYCLES 0x34
#define REG_LED    0x38
#define REG_IO     0x3C
#define REG_FB     0x40
#define REG_DISP   0x44
#define REG_I2C    0x48
#define REG_FRAMES 0x4C
#define ST_BUSY    1
#define ST_DONE    2

static ulong base_addr = 0x43C00000;
module_param_named(base, base_addr, ulong, 0444);
MODULE_PARM_DESC(base, "IP 的實體位址（Vivado Address Editor）");
static int gic_irq = 61;
module_param(gic_irq, int, 0444);
MODULE_PARM_DESC(gic_irq, "IP 的 GIC 中斷號（IRQ_F2P[0] = 61）");

static dev_t devno;                 // MAJOR + MINOR，alloc_chrdev_region 動態分配
static struct cdev ac_cdev;
static struct class *ac_class;
static struct device *ac_dev;
static void __iomem *regs;
static int irq;
static void *buf;                   // DMA buffer：kernel 虛擬位址（uncached）
static dma_addr_t buf_dma;          //             IP 看到的實體位址
static bool adv_ready;

// critical section：DMA buffer、「設定暫存器 → start → 等中斷」、I2C，
// 同一時間只能有一個 process 在做（IP 只有一個）。會睡覺，所以用 mutex 不用 spinlock。
static DEFINE_MUTEX(lock);
static DECLARE_COMPLETION(op_done);     // ISR → ioctl 的通知（內部自己有 spinlock）

// ---------- ISR：確認是自己的中斷 → 清 IP 的 pending（W1C）→ 通知睡著的 ioctl ----------
static irqreturn_t ac_isr(int irq, void *dev)
{
	if (!(ioread32(regs + REG_STATUS) & ST_DONE))
		return IRQ_NONE;
	iowrite32(ST_DONE, regs + REG_STATUS);
	complete(&op_done);
	return IRQ_HANDLED;
}

// ---------- I2C（軟體 bit-bang，約 100 kHz）：只用來設定 ADV7511（7-bit 位址 0x39） ----------
#define ADV_ADDR 0x39
static void i2c_set(int scl, int sda)
{
	iowrite32((sda << 1) | scl, regs + REG_I2C);
	udelay(5);
}
static int i2c_sda(void) { return (ioread32(regs + REG_I2C) >> 3) & 1; }
static void i2c_start(void) { i2c_set(1, 1); i2c_set(1, 0); i2c_set(0, 0); }
static void i2c_stop(void)  { i2c_set(0, 0); i2c_set(1, 0); i2c_set(1, 1); }
static int i2c_byte(u8 b)           // 送一個 byte，回傳 0 = 有 ACK
{
	int i, nack;
	for (i = 7; i >= 0; i--) {
		int bit = (b >> i) & 1;
		i2c_set(0, bit); i2c_set(1, bit); i2c_set(0, bit);
	}
	i2c_set(0, 1); i2c_set(1, 1);
	nack = i2c_sda();
	i2c_set(0, 1);
	return nack;
}
static u8 i2c_read_byte(void)       // 讀一個 byte，回 NACK（只讀一個）
{
	int i;
	u8 b = 0;
	for (i = 0; i < 8; i++) {
		i2c_set(0, 1); i2c_set(1, 1);
		b = (b << 1) | i2c_sda();
	}
	i2c_set(0, 1); i2c_set(1, 1); i2c_set(0, 1);
	return b;
}
static int adv_write(u8 reg, u8 val)
{
	int err;
	i2c_start();
	err = i2c_byte(ADV_ADDR << 1) | i2c_byte(reg) | i2c_byte(val);
	i2c_stop();
	return err ? -EIO : 0;
}
static int adv_read(u8 reg)
{
	int err, v;
	i2c_start();
	err = i2c_byte(ADV_ADDR << 1) | i2c_byte(reg);
	i2c_start();
	err |= i2c_byte((ADV_ADDR << 1) | 1);
	v = i2c_read_byte();
	i2c_stop();
	return err ? -EIO : v;
}

// ADV7511：輸入 YCbCr 4:2:2（板子只接 D[23:0]，見 rtl/disp.v）、HSYNC／VSYNC 分開；板子沒接 DE，用晶片內建的 DE 產生器（640×480）
static const u8 adv_init[][2] = {
	{ 0xD6, 0xC0 },     // HPD 一律當作有接（不然拔插一次暫存器就被清掉）
	{ 0x41, 0x10 },     // power up
	{ 0x98, 0x03 }, { 0x9A, 0xE0 }, { 0x9C, 0x30 }, { 0x9D, 0x61 },   // 手冊規定的固定值
	{ 0xA2, 0xA4 }, { 0xA3, 0xA4 }, { 0xE0, 0xD0 }, { 0xF9, 0x00 },
	{ 0x15, 0x01 },     // input ID 1：YCbCr 4:2:2、sync 分開
	{ 0x16, 0x38 },     // 輸出 RGB 4:4:4、輸入 8-bit、style 值 2（同 ZedBoard 的 device tree）
	{ 0x48, 0x08 },     // right justified（同 ZedBoard）
	{ 0xBA, 0x60 },     // clock delay 3 = 不延遲（預設 0 會在資料變化時取樣，顏色亂掉）
	// CSC：YCbCr（BT.601 limited）→ RGB，輸出壓在 4～251 之間（這顆 CSC 會溢位繞回）。
	// out = (A1·Cr + A2·Y + A3·Cb) / 1024 + A4 / 4；係數由 docs/ 的計算得出，上板逐格比對過色條
	{ 0x1A, 0x24 },     // update mode 開
	{ 0x19, 0x2F }, { 0x1B, 0x83 }, { 0x1C, 0x00 }, { 0x1D, 0x00 },
	{ 0x1E, 0x1C }, { 0x1F, 0x30 },     // R 的偏移：0x18 的 bit0 寫不掉（A1 實際是 0x72F），多扣 32 補回來
	{ 0x20, 0x1C }, { 0x21, 0xDA }, { 0x22, 0x04 }, { 0x23, 0x83 }, { 0x24, 0x1E }, { 0x25, 0x7B },
	{ 0x26, 0x02 }, { 0x27, 0x1D }, { 0x28, 0x00 }, { 0x29, 0x00 }, { 0x2A, 0x04 }, { 0x2B, 0x83 },
	{ 0x2C, 0x07 }, { 0x2D, 0xD1 }, { 0x2E, 0x1B }, { 0x2F, 0xE0 },
	{ 0x18, 0xC7 },     // CSC 開、×4
	{ 0x1A, 0x04 },     // update mode 關，係數生效
	{ 0x17, 0x61 },     // VSYNC／HSYNC 低電位有效、開 DE 產生器、4:3
	{ 0x35, 0x24 }, { 0x36, 0x23 },     // hsync 開始到畫面：96 + 48 = 144 像素；vsync：2 + 33 = 35 行
	{ 0x37, 0x05 }, { 0x38, 0x00 },     // 寬 640
	{ 0x39, 0x1E }, { 0x3A, 0x00 },     // 高 480
	{ 0xAF, 0x04 },     // DVI 模式（不用送 AVI infoframe）
};

static int adv_setup(void)
{
	int i, rev = adv_read(0x00), hpd = adv_read(0x42);

	if (rev < 0) {
		pr_err(DRV_NAME ": ADV7511 沒有回應 I2C（位址 0x%02x）\n", ADV_ADDR);
		return -EIO;
	}
	for (i = 0; i < ARRAY_SIZE(adv_init); i++)
		if (adv_write(adv_init[i][0], adv_init[i][1]))
			return -EIO;
	pr_info(DRV_NAME ": ADV7511 rev 0x%02x, HPD %s, 已設定 640x480\n",
		rev, (hpd & 0x40) ? "有螢幕" : "沒偵測到螢幕");
	return 0;
}

// ---------- file operations ----------
static int ac_open(struct inode *inode, struct file *f)
{
	pr_info(DRV_NAME ": open major=%d minor=%d\n", imajor(inode), iminor(inode));
	return 0;
}

static int ac_release(struct inode *inode, struct file *f)
{
	return 0;
}

static loff_t ac_llseek(struct file *f, loff_t off, int whence)
{
	return fixed_size_llseek(f, off, whence, BUF_SIZE);
}

static ssize_t ac_read(struct file *f, char __user *ubuf, size_t len, loff_t *off)
{
	ssize_t ret;

	if (*off >= BUF_SIZE)
		return 0;
	len = min_t(size_t, len, BUF_SIZE - *off);
	if (mutex_lock_interruptible(&lock))
		return -ERESTARTSYS;
	ret = copy_to_user(ubuf, buf + *off, len) ? -EFAULT : len;
	mutex_unlock(&lock);
	if (ret > 0)
		*off += ret;
	return ret;
}

static ssize_t ac_write(struct file *f, const char __user *ubuf, size_t len, loff_t *off)
{
	ssize_t ret;

	if (*off >= BUF_SIZE)
		return -ENOSPC;
	len = min_t(size_t, len, BUF_SIZE - *off);
	if (mutex_lock_interruptible(&lock))
		return -ERESTARTSYS;
	ret = copy_from_user(buf + *off, ubuf, len) ? -EFAULT : len;
	mutex_unlock(&lock);
	if (ret > 0)
		*off += ret;
	return ret;
}

static long ac_run(struct axicrypt_op *op)
{
	unsigned long tmo;
	int i;

	// user 傳進來的值不能直接寫進硬體：位址、長度、burst、maxout 都要檢查
	if (op->mode > AXICRYPT_XTEA || (op->mode == AXICRYPT_LFSR && !op->key[0]) ||
	    !(op->burst == 2 || op->burst == 4 || op->burst == 8 || op->burst == 16) ||
	    op->maxout < 1 || op->maxout > 4 || op->burst * op->maxout > 64 ||
	    op->offset % 128 || !op->bytes || op->bytes % (op->burst * 8) ||
	    op->offset > BUF_SIZE || op->bytes > BUF_SIZE - op->offset || op->gap > 0xFFFF)
		return -EINVAL;
	// 慢動作時要等比較久：每個 burst 停 gap 個 clock（100 MHz）
	tmo = HZ + msecs_to_jiffies(div_u64((u64)(op->bytes / 8 / op->burst) * op->gap, 100000));   // ARM 的 kernel 不能直接做 64-bit 除法
	if (mutex_lock_interruptible(&lock))
		return -ERESTARTSYS;
	iowrite32(buf_dma + op->offset, regs + REG_ADDR);
	iowrite32(op->bytes / 8, regs + REG_NUM);
	iowrite32(op->burst, regs + REG_BURST);
	iowrite32(op->maxout, regs + REG_MAXOUT);
	iowrite32(op->gap, regs + REG_GAP);
	iowrite32(op->mode, regs + REG_MODE);
	for (i = 0; i < 4; i++)
		iowrite32(op->key[i], regs + REG_KEY0 + 4 * i);
	reinit_completion(&op_done);
	iowrite32(1, regs + REG_CTRL);          // start
	// 不用 interruptible：DMA 跑到一半就放掉 mutex，別人可能改到正在被讀寫的 buffer
	if (!wait_for_completion_timeout(&op_done, tmo)) {
		mutex_unlock(&lock);
		pr_err(DRV_NAME ": timeout, STATUS=0x%x\n", ioread32(regs + REG_STATUS));
		return -ETIMEDOUT;
	}
	op->cycles = ioread32(regs + REG_CYCLES);
	mutex_unlock(&lock);
	return 0;
}

static long ac_ioctl(struct file *f, unsigned int cmd, unsigned long arg)
{
	struct axicrypt_op op;
	u32 v;
	long ret;

	switch (cmd) {
	case AXICRYPT_RUN:
		if (copy_from_user(&op, (void __user *)arg, sizeof(op)))
			return -EFAULT;
		ret = ac_run(&op);
		if (ret)
			return ret;
		return copy_to_user((void __user *)arg, &op, sizeof(op)) ? -EFAULT : 0;
	case AXICRYPT_SET_LED:
		if (get_user(v, (u32 __user *)arg))
			return -EFAULT;
		iowrite32(v, regs + REG_LED);
		return 0;
	case AXICRYPT_GET_IO:
		return put_user(ioread32(regs + REG_IO), (u32 __user *)arg);
	case AXICRYPT_FRAMES:
		return put_user(ioread32(regs + REG_FRAMES), (u32 __user *)arg);
	case AXICRYPT_FB:
		if (get_user(v, (u32 __user *)arg))
			return -EFAULT;
		if (v % 128 || v > AXICRYPT_BUF_SIZE - AXICRYPT_FB_SIZE)
			return -EINVAL;
		iowrite32(buf_dma + v, regs + REG_FB);
		return 0;
	case AXICRYPT_DISP:
		if (get_user(v, (u32 __user *)arg))
			return -EFAULT;
		if (mutex_lock_interruptible(&lock))
			return -ERESTARTSYS;
		ret = 0;
		if ((v & 1) && !adv_ready) {
			ret = adv_setup();
			adv_ready = !ret;
		}
		if (!ret)
			iowrite32(v & 0xF, regs + REG_DISP);
		mutex_unlock(&lock);
		return ret;
	case AXICRYPT_I2C:                     // 現場調 ADV7511 用
		if (get_user(v, (u32 __user *)arg))
			return -EFAULT;
		if (mutex_lock_interruptible(&lock))
			return -ERESTARTSYS;
		ret = (v >> 16) & 1 ? adv_write((v >> 8) & 0xFF, v & 0xFF) : adv_read((v >> 8) & 0xFF);
		mutex_unlock(&lock);
		if (ret < 0)
			return ret;
		return put_user((u32)ret, (u32 __user *)arg);
	default:
		return -ENOTTY;
	}
}

static const struct file_operations ac_fops = {
	.owner          = THIS_MODULE,
	.open           = ac_open,
	.release        = ac_release,
	.llseek         = ac_llseek,
	.read           = ac_read,
	.write          = ac_write,
	.unlocked_ioctl = ac_ioctl,
};

// ---------- Init：①關中斷 ②初始化暫存器 ③安裝 ISR ④開中斷 ----------
static int __init ac_init(void)
{
	struct of_phandle_args spec = { .args_count = 3,
		.args = { 0, gic_irq - 32, IRQ_TYPE_LEVEL_HIGH } };   // SPI 從 GIC ID 32 開始編號
	int ret;

	// shortcut: 位址和中斷號用 module 參數，不寫 device tree；正規做法是 dts 節點 + platform driver
	regs = ioremap(base_addr, 0x100);
	if (!regs)
		return -ENOMEM;
	iowrite32(0, regs + REG_IER);               // ① disable
	if (ioread32(regs + REG_STATUS) & ST_BUSY) {   // 上次沒跑完（不該發生），不要動 DMA
		ret = -EBUSY;
		goto err_unmap;
	}
	iowrite32(ST_DONE, regs + REG_STATUS);      // ② 清掉殘留事件
	iowrite32(0, regs + REG_LED);
	iowrite32(0, regs + REG_DISP);
	iowrite32(3, regs + REG_I2C);

	spec.np = of_find_compatible_node(NULL, NULL, "arm,cortex-a9-gic");
	if (!spec.np) {
		ret = -ENODEV;
		goto err_unmap;
	}
	irq = irq_create_of_mapping(&spec);
	of_node_put(spec.np);
	if (!irq) {
		ret = -EINVAL;
		goto err_unmap;
	}
	ret = request_irq(irq, ac_isr, 0, DRV_NAME, NULL);   // ③ 安裝 ISR
	if (ret)
		goto err_unmap;

	// char device 註冊：要號碼 → 綁 file operations → 加進 kernel → 建 /dev 節點
	ret = alloc_chrdev_region(&devno, 0, 1, DRV_NAME);
	if (ret)
		goto err_irq;
	cdev_init(&ac_cdev, &ac_fops);
	ac_cdev.owner = THIS_MODULE;
	ret = cdev_add(&ac_cdev, devno, 1);
	if (ret)
		goto err_region;
	ac_class = class_create(THIS_MODULE, DRV_NAME);
	if (IS_ERR(ac_class)) {
		ret = PTR_ERR(ac_class);
		goto err_cdev;
	}
	ac_dev = device_create(ac_class, NULL, devno, NULL, DRV_NAME);
	if (IS_ERR(ac_dev)) {
		ret = PTR_ERR(ac_dev);
		goto err_class;
	}

	// DMA buffer：實體位址連續、CPU 端不經 cache（IP 寫回後 CPU 讀到的就是新的）
	ac_dev->coherent_dma_mask = DMA_BIT_MASK(32);
	ac_dev->dma_mask = &ac_dev->coherent_dma_mask;
	buf = dma_alloc_coherent(ac_dev, BUF_SIZE, &buf_dma, GFP_KERNEL);
	if (!buf) {
		ret = -ENOMEM;
		goto err_device;
	}
	memset(buf, 0, BUF_SIZE);
	iowrite32(buf_dma, regs + REG_FB);          // 畫面記憶體 = buffer 最前面

	iowrite32(1, regs + REG_IER);               // ④ enable
	pr_info(DRV_NAME ": loaded, major=%d minor=%d, GIC %d -> irq %d, buffer @ 0x%08llx (%d KB)\n",
		MAJOR(devno), MINOR(devno), gic_irq, irq, (unsigned long long)buf_dma, BUF_SIZE / 1024);
	return 0;

err_device:
	device_destroy(ac_class, devno);
err_class:
	class_destroy(ac_class);
err_cdev:
	cdev_del(&ac_cdev);
err_region:
	unregister_chrdev_region(devno, 1);
err_irq:
	free_irq(irq, NULL);
err_unmap:
	iounmap(regs);
	return ret;
}

// ---------- Utility：收尾，順序和 Init 相反 ----------
static void __exit ac_exit(void)
{
	iowrite32(0, regs + REG_IER);
	iowrite32(0, regs + REG_LED);
	iowrite32(0, regs + REG_DISP);              // 先停掉顯示控制器，它才不會再讀這塊 buffer
	udelay(100);
	free_irq(irq, NULL);
	dma_free_coherent(ac_dev, BUF_SIZE, buf, buf_dma);
	device_destroy(ac_class, devno);
	class_destroy(ac_class);
	cdev_del(&ac_cdev);
	unregister_chrdev_region(devno, 1);
	iounmap(regs);
	pr_info(DRV_NAME ": removed\n");
}

module_init(ac_init);
module_exit(ac_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("SoC final project: AXI DMA image encryption IP + HDMI");
