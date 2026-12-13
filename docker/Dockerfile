# Dev toolbox for the NanoMig JTAG HID bridge: RTL simulation + JTAG access from Python.
FROM ubuntu:24.04
ARG DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
      iverilog verilator gtkwave make python3 python3-venv python3-pip \
      openfpgaloader usbutils libusb-1.0-0 ca-certificates \
 && rm -rf /var/lib/apt/lists/*
RUN python3 -m venv /opt/venv && /opt/venv/bin/pip install --no-cache-dir pyftdi pyusb cocotb pytest
ENV PATH=/opt/venv/bin:$PATH
WORKDIR /work
CMD ["bash"]
