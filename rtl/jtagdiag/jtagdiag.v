// GW_JTAG timing logger. While ER1 (IR 0x42) is selected, every rising TCK edge appends
// {tdi, tlr, rti1, pause, upd, shcap} (6 bit) to a 64-entry log. ER2 (IR 0x43) capture loads
// the log (newest entry in the low bits) into a 384-bit register that is shifted out on TDO.
// ER1's own DR is a plain 1-bit pass-through (tdo = tdi of previous edge) to keep it simple.
module jtagdiag (
  input  tck_pad_i, tms_pad_i, tdi_pad_i,
  output tdo_pad_o,
  input  clk,
  output [5:0] leds_n
);
wire tck, tdi, tlr, rti1, rti2, shcap, pause, upd, en1, en2;
reg  tdo2;
GW_JTAG u_jtag (
  .tck_pad_i(tck_pad_i), .tms_pad_i(tms_pad_i), .tdi_pad_i(tdi_pad_i), .tdo_pad_o(tdo_pad_o),
  .tdo_er1_i(1'b0), .tdo_er2_i(tdo2),
  .tck_o(tck), .tdi_o(tdi), .test_logic_reset_o(tlr),
  .run_test_idle_er1_o(rti1), .run_test_idle_er2_o(rti2),
  .shift_dr_capture_dr_o(shcap), .pause_dr_o(pause), .update_dr_o(upd),
  .enable_er1_o(en1), .enable_er2_o(en2)
);
reg [383:0] log_sr = 0;
reg [383:0] out_sr = 0;
reg en2_d = 0, shcap_d = 0;
reg [7:0] ev = 0;
always @(posedge tck) begin
  if (en1) begin
    log_sr <= {log_sr[377:0], tdi, tlr, rti1, pause, upd, shcap};
    ev <= ev + 8'd1;
  end
  shcap_d <= shcap;
  if (en2 && shcap && !shcap_d) out_sr <= log_sr;           // first shcap edge in ER2: load
  else if (en2 && shcap)        out_sr <= {1'b0, out_sr[383:1]};
end
always @(negedge tck) tdo2 <= out_sr[0];
assign leds_n = ~ev[5:0];
endmodule
