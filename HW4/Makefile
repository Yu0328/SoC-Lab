# 在 WSL 執行：make KDIR=<linux-xlnx 路徑>
obj-m := btnled.o

KDIR  ?= $(HOME)/linux-xlnx
CROSS ?= arm-linux-gnueabihf-

all: btnled.ko app

btnled.ko: btnled.c
	$(MAKE) -C $(KDIR) M=$(CURDIR) ARCH=arm CROSS_COMPILE=$(CROSS) modules

# static：不用管板子上的 libc 版本
app: app.c btnled.h
	$(CROSS)gcc -static -Os -s -o $@ app.c

clean:
	$(MAKE) -C $(KDIR) M=$(CURDIR) ARCH=arm clean
	rm -f app
