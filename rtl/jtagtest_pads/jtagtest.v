// Minimal GW_JTAG user-register test for the Tang Nano 20K (GW2AR-18C).
// Milestone M2 of the NanoMig JTAG HID bridge: proves that the PC can shift data
// into user logic via IR 0x42 (ER1) through the BL616 USB-JTAG debugger,
// with the JTAG pins left as dedicated JTAG (use_jtag_as_gpio 0, as NanoMig needs).
//
// ER1 data register, 32 bit, LSB first:
//   idle       : sr <= {8'hA5, update_count[7:0], last[15:0]}   (acts as capture)
//   Shift-DR   : sr <= {tdi, sr[31:1]},  TDO = sr[0]
//   Update-DR  : last <= sr[15:0]; update_count++
// LEDs (active low) show last[5:0].
//
// Variant "pads": JTAG pads are top-level ports; Gowin places them on the dedicated TCK/TMS/TDI/TDO pins.
module jtagtest (
  input        tck_pad_i, tms_pad_i, tdi_pad_i,
  output       tdo_pad_o,
  input        clk,          // 27 MHz, unused except for the heartbeat
  output [5:0] leds_n
);

wire tck, tdi, tlr, rti1, rti2, shcap, pause, upd, en1, en2;
reg  tdo1;

GW_JTAG u_jtag (
  .tck_pad_i(tck_pad_i), .tms_pad_i(tms_pad_i), .tdi_pad_i(tdi_pad_i), .tdo_pad_o(tdo_pad_o),
  .tdo_er1_i(tdo1),
  .tdo_er2_i(1'b0),
  .tck_o(tck),
  .tdi_o(tdi),
  .test_logic_reset_o(tlr),
  .run_test_idle_er1_o(rti1),
  .run_test_idle_er2_o(rti2),
  .shift_dr_capture_dr_o(shcap),
  .pause_dr_o(pause),
  .update_dr_o(upd),
  .enable_er1_o(en1),
  .enable_er2_o(en2)
);

reg [31:0] sr;
reg [15:0] last = 16'h0000;
reg [7:0]  ucnt = 8'h00;
reg        dirty = 1'b0;   // set by shifting, cleared by Update-DR
reg        upd_d = 1'b0;

// GW_JTAG: shift_dr_capture_dr_o is high in Shift-DR only (no capture pulse).
// So the status is (re)loaded whenever the register is idle, kept from the first
// shift until Update-DR, and committed there.
always @(posedge tck) begin
  upd_d <= upd;
  if (en1 && shcap) begin
    sr <= {tdi, sr[31:1]};
    dirty <= 1'b1;
  end else if (en1 && upd && !upd_d) begin
    if (dirty) begin
      last <= sr[15:0];
      ucnt <= ucnt + 8'd1;
    end
    dirty <= 1'b0;
  end else if (!dirty)
    sr <= {8'hA5, ucnt, last};
end

// GW_JTAG registers TDO itself (measured: an extra negedge FF here adds a 1-bit lag)
always @* tdo1 = sr[0];

assign leds_n = ~last[5:0];

endmodule
