# 在 WSL 執行：make KDIR=<和板子同版本的 kernel source> CROSS=<ARM 交叉編譯器前綴>
obj-m := axicrypt_drv.o

KDIR  ?= $(HOME)/linux-adi40
CROSS ?= $(HOME)/gcc-arm-8.3/bin/arm-linux-gnueabihf-

all: axicrypt_drv.ko axicrypt

axicrypt_drv.ko: axicrypt_drv.c axicrypt.h
	$(MAKE) -C $(KDIR) M=$(CURDIR) ARCH=arm CROSS_COMPILE=$(CROSS) modules

# static：不用管板子上的 libc 版本
axicrypt: axicrypt.c axicrypt.h stb_image.h
	$(CROSS)gcc -static -O2 -s -Wall -o $@ axicrypt.c -lm

clean:
	$(MAKE) -C $(KDIR) M=$(CURDIR) ARCH=arm clean
	rm -f axicrypt
