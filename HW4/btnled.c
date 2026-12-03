// HW4：把 HW2.2（RTL 版）的 btn_led_axi 掛到 Linux 的 char device driver
//
// 板子上：
//   insmod btnled.ko          → 註冊 char device，出現 /dev/btnled
//   echo 0xff > /dev/btnled   → write()：寫 LED
//   cat /dev/btnled           → read()：每按一次按鈕印出累計次數（沒按就睡）
//   ./app                     → 應用程式：open → ioctl / read / write
//   rmmod btnled
//
// IP 暫存器（rtl/btn_led_axi.v）
//   0x00 LED RW [7:0]   0x04 BTN RO [0]   0x08 IER RW [0]   0x0C ISR W1C [0]
//   irq = IER & ISR，high level，接 IRQ_F2P[0] = GIC ID 61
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
#include <linux/wait.h>
#include <linux/sched.h>        // 4.0 的 wait.h 沒有幫忙 include（TASK_INTERRUPTIBLE、schedule）
#include <linux/spinlock.h>
#include <linux/kernel.h>
#include "btnled.h"

#define DRV_NAME  "btnled"      // module name（lsmod）、裝置名稱（/dev/btnled）
#define BASE_ADDR 0x43C00000    // Vivado Address Editor 指定的位址
#define REG_LED   0x00
#define REG_BTN   0x04
#define REG_IER   0x08
#define REG_ISR   0x0C
#define GIC_SPI   29            // GIC ID 61 - 32（SPI 從 32 開始編號）

static dev_t devno;             // MAJOR + MINOR，由 alloc_chrdev_region 動態分配
static struct cdev btnled_cdev;
static struct class *btnled_class;
static void __iomem *base;
static int irq;

// ---------- critical section ----------
// presses 同時被 ISR（中斷 context）和 read/ioctl（process context）存取，
// 用 spinlock 保護；process context 端要用 _irqsave 版本，
// 否則拿著鎖時被同一顆 CPU 的中斷打斷、ISR 又要同一把鎖，就會 deadlock。
static DEFINE_SPINLOCK(lock);
static int presses;
static DECLARE_WAIT_QUEUE_HEAD(wq);

static int get_presses(void)
{
	unsigned long flags;
	int n;

	spin_lock_irqsave(&lock, flags);
	n = presses;
	spin_unlock_irqrestore(&lock, flags);
	return n;
}

// ---------- ISR ----------
// Linux 的中斷子系統已經做了白板 ISR 的 ①disable ⑥enable 和 GIC 的 ack／EOI，
// 驅動負責：確認是自己的中斷 → ④清 IP 的 pending → ③處理 → ⑤通知上層
static irqreturn_t btnled_isr(int irq, void *dev)
{
	if (!(ioread32(base + REG_ISR) & 1))
		return IRQ_NONE;
	iowrite32(1, base + REG_ISR);       // W1C：清 IP 內的 pending，irq 線才會放掉

	spin_lock(&lock);                   // 中斷 context 裡本來就關著中斷，用一般版即可
	presses++;
	spin_unlock(&lock);

	wake_up_interruptible(&wq);         // 叫醒睡在 read() 的使用者程式
	return IRQ_HANDLED;
}

// ---------- file operations：/dev/btnled 不是真的檔案，對它的操作都會呼叫到這裡 ----------
static int btnled_open(struct inode *inode, struct file *f)
{
	// 從 inode 取得 major／minor：同一個 driver 管多個裝置時，用 minor 分辨是哪一個
	pr_info(DRV_NAME ": open major=%d minor=%d\n", imajor(inode), iminor(inode));
	f->private_data = (void *)(long)get_presses();   // 這個 fd 已經看過的次數
	return 0;
}

static int btnled_release(struct inode *inode, struct file *f)
{
	return 0;
}

// read()（RX）：沒有新的按鍵事件就睡，被 ISR 叫醒後回傳累計次數（文字）
static ssize_t btnled_read(struct file *f, char __user *buf, size_t len, loff_t *off)
{
	long seen = (long)f->private_data;
	char s[16];
	int n, cnt;

	if (wait_event_interruptible(wq, get_presses() != seen))
		return -ERESTARTSYS;            // 被 Ctrl-C 打斷
	cnt = get_presses();
	f->private_data = (void *)(long)cnt;

	n = scnprintf(s, sizeof(s), "%d\n", cnt);
	if (len < n)
		return -EINVAL;
	if (copy_to_user(buf, s, n))        // kernel space → user space
		return -EFAULT;
	return n;
}

// write()（TX）：收文字（"0xff"、"255"），寫到 LED 暫存器
static ssize_t btnled_write(struct file *f, const char __user *buf, size_t len, loff_t *off)
{
	char s[16];
	unsigned int v;

	if (len >= sizeof(s))
		return -EINVAL;
	if (copy_from_user(s, buf, len))    // user space → kernel space
		return -EFAULT;
	s[len] = '\0';
	if (kstrtouint(strim(s), 0, &v))
		return -EINVAL;
	iowrite32(v & 0xFF, base + REG_LED);
	return len;
}

// ioctl()：read／write 以外的控制命令
static long btnled_ioctl(struct file *f, unsigned int cmd, unsigned long arg)
{
	unsigned long flags;
	int v;

	switch (cmd) {
	case BTNLED_CLEAR:
		spin_lock_irqsave(&lock, flags);
		presses = 0;
		spin_unlock_irqrestore(&lock, flags);
		f->private_data = (void *)0L;
		return 0;
	case BTNLED_GET_BTN:
		v = ioread32(base + REG_BTN) & 1;
		break;
	case BTNLED_GET_COUNT:
		v = get_presses();
		break;
	default:
		return -ENOTTY;                 // 不認得的命令
	}
	return copy_to_user((int __user *)arg, &v, sizeof(v)) ? -EFAULT : 0;
}

static const struct file_operations btnled_fops = {
	.owner          = THIS_MODULE,
	.open           = btnled_open,
	.release        = btnled_release,
	.read           = btnled_read,
	.write          = btnled_write,
	.unlocked_ioctl = btnled_ioctl,
	.llseek         = no_llseek,        // seek()：這個裝置沒有「檔案位置」的概念，回 -ESPIPE
};

// ---------- Init：照白板順序 ①disable ②初始化暫存器 ③安裝 ISR ④enable ----------
static int __init btnled_init(void)
{
	struct of_phandle_args spec = { .args_count = 3, .args = { 0, GIC_SPI, IRQ_TYPE_LEVEL_HIGH } };
	int ret;

	// shortcut: 位址和中斷號寫死、自己向 GIC 要 irq，省掉改 device tree；正規做法是在 dts 加節點、寫 platform driver
	base = ioremap(BASE_ADDR, 0x10);    // 實體位址 → kernel 虛擬位址
	if (!base)
		return -ENOMEM;

	iowrite32(0, base + REG_IER);       // ① disable 中斷
	iowrite32(0, base + REG_LED);       // ② 初始化 IP 暫存器
	iowrite32(1, base + REG_ISR);       //    清掉載入前殘留的事件

	spec.np = of_find_compatible_node(NULL, NULL, "arm,cortex-a9-gic");
	if (!spec.np) {
		ret = -ENODEV;
		goto err_unmap;
	}
	irq = irq_create_of_mapping(&spec); // GIC ID 61 → Linux 的 irq 編號
	of_node_put(spec.np);
	if (!irq) {
		ret = -EINVAL;
		goto err_unmap;
	}
	ret = request_irq(irq, btnled_isr, 0, DRV_NAME, NULL);  // ③ 安裝 ISR
	if (ret)
		goto err_unmap;

	// char device 註冊：要號碼 → 綁 file operations → 加進 kernel → 建 /dev 節點
	ret = alloc_chrdev_region(&devno, 0, 1, DRV_NAME);      // 動態分配 MAJOR，MINOR 從 0 開始
	if (ret)
		goto err_irq;
	cdev_init(&btnled_cdev, &btnled_fops);
	btnled_cdev.owner = THIS_MODULE;
	ret = cdev_add(&btnled_cdev, devno, 1);
	if (ret)
		goto err_region;
	btnled_class = class_create(THIS_MODULE, DRV_NAME);
	if (IS_ERR(btnled_class)) {
		ret = PTR_ERR(btnled_class);
		goto err_cdev;
	}
	if (IS_ERR(device_create(btnled_class, NULL, devno, NULL, DRV_NAME))) {
		ret = -ENODEV;
		goto err_class;
	}

	iowrite32(1, base + REG_IER);       // ④ enable 中斷
	pr_info(DRV_NAME ": loaded, major=%d minor=%d, GIC 61 -> irq %d\n",
		MAJOR(devno), MINOR(devno), irq);
	return 0;

err_class:
	class_destroy(btnled_class);
err_cdev:
	cdev_del(&btnled_cdev);
err_region:
	unregister_chrdev_region(devno, 1);
err_irq:
	free_irq(irq, NULL);
err_unmap:
	iounmap(base);
	return ret;
}

// ---------- Utility：收尾，順序和 Init 相反 ----------
static void __exit btnled_exit(void)
{
	iowrite32(0, base + REG_IER);       // 先關中斷，避免拆到一半 ISR 還進來
	device_destroy(btnled_class, devno);
	class_destroy(btnled_class);
	cdev_del(&btnled_cdev);
	unregister_chrdev_region(devno, 1);
	free_irq(irq, NULL);
	iowrite32(0, base + REG_LED);
	iounmap(base);
	pr_info(DRV_NAME ": removed\n");
}

module_init(btnled_init);
module_exit(btnled_exit);
MODULE_LICENSE("GPL");                  // irq_create_of_mapping 是 GPL-only
MODULE_DESCRIPTION("HW4: btn_led_axi char device driver");
