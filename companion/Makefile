# PC-side FPGA Companion for NanoMig over JTAG (nanomig-jtag-remote steps C2/C3)
CFLAGS  ?= -O2 -g -Wall -Wextra
LDLIBS  += -lusb-1.0

all: jl_test

jl_test: jl_test.o jtaglink.o mcu_hw_jtag.o
	$(CC) $(LDFLAGS) -o $@ $^ $(LDLIBS)

%.o: %.c jtaglink.h mcu_hw_jtag.h
	$(CC) $(CFLAGS) -c -o $@ $<

clean:
	rm -f *.o jl_test

.PHONY: all clean
