// jtag_hid standalone: bridge + 27 MHz clock, injected bytes counted on the LEDs.
module top (
  input tck_pad_i, tms_pad_i, tdi_pad_i, output tdo_pad_o,
  input clk, output [5:0] leds_n
);
  wire active, strobe, start; wire [7:0] data;
  reg [5:0] cnt = 0;
  jtag_hid jh (.clk(clk), .reset(1'b0),
    .tck_pad_i(tck_pad_i), .tms_pad_i(tms_pad_i), .tdi_pad_i(tdi_pad_i), .tdo_pad_o(tdo_pad_o),
    .spi_io_ss(1'b1), .active(active), .strobe(strobe), .start(start), .data(data));
  always @(posedge clk) if (active && strobe) cnt <= cnt + 1;
  assign leds_n = ~cnt;
endmodule
