# FPGA Companion for a Linux PC, talking to NanoMig over JTAG (nanomig-jtag-remote step C3)
#
#   make            builds ./nanomig-companion
#
# Needs gcc and libusb-1.0 (headers). The Companion sources are in ../FPGA-Companion
# (github.com/MiSTle-Dev/FPGA-Companion with submodules FreeRTOS-Kernel and u8g2).

FC      := ../FPGA-Companion/src
RTOS    := $(FC)/FreeRTOS-Kernel
PORT    := $(RTOS)/portable/ThirdParty/GCC/Posix
BUILD   := build

ifeq ($(wildcard $(RTOS)/tasks.c $(FC)/u8g2/csrc/u8g2.h),)
$(error FPGA-Companion sources missing: run scripts/setup_companion.sh)
endif

CC      ?= gcc
CFLAGS  ?= -O2 -g
CFLAGS  += -Wall -Wno-unused-function -Wno-unused-variable -Wno-unused-but-set-variable \
           -Wno-format-truncation -Wno-stringop-truncation -Wno-format -Wno-discarded-qualifiers
CPPFLAGS += -I. -I.. -I$(FC) -I$(FC)/fatfs/source -I$(RTOS)/include -I$(PORT) -I$(PORT)/utils \
            -I$(FC)/u8g2/csrc -I$(FC)/fatfs -DPC_JTAG
# (-I$(FC)/fatfs only so that "../mcu_hw.h" in main.c resolves to src/mcu_hw.h)
LDLIBS  += -lusb-1.0 -lpthread

COMPANION := main.c sysctrl.c hidparser.c hid.c sdc.c osd_u8g2.c menu.c inifile.c at_wifi.c \
             puff.c config.c xml.c hidkeys.c usb_controller_maps_tools.c \
             fatfs/source/ff.c fatfs/source/ffunicode.c
FREERTOS  := tasks.c queue.c list.c timers.c event_groups.c stream_buffer.c portable/MemMang/heap_3.c
PORTSRC   := port.c utils/wait_for_event.c
U8G2      := $(wildcard $(FC)/u8g2/csrc/*.c) $(FC)/u8g2/sys/bitmap/common/u8x8_d_bitmap.c
OWN       := mcu_hw_linux.c ../jtaglink.c ../mcu_hw_jtag.c

SRCS := $(addprefix $(FC)/,$(COMPANION)) $(addprefix $(RTOS)/,$(FREERTOS)) \
        $(addprefix $(PORT)/,$(PORTSRC)) $(U8G2) $(OWN)
OBJS := $(patsubst %.c,$(BUILD)/%.o,$(subst ../,,$(SRCS)))

all: nanomig-companion

nanomig-companion: $(OBJS)
	$(CC) $(LDFLAGS) -o $@ $^ $(LDLIBS)

# objects mirror the source tree below build/ (leading ../ stripped)
define rule
$(BUILD)/$(subst ../,,$(1:.c=.o)): $(1) $(wildcard *.h ../*.h)
	@mkdir -p $$(dir $$@)
	$$(CC) $$(CPPFLAGS) $$(CFLAGS) -c -o $$@ $$<
endef
$(foreach s,$(SRCS),$(eval $(call rule,$(s))))

clean:
	rm -rf $(BUILD) nanomig-companion

.PHONY: all clean
