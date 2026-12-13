// Behavioural stand-in for Gowin's GW_JTAG primitive (simulation only).
// Semantics as measured on a Tang Nano 20K (Gowin's prim_sim.v only has an empty black box):
//  - IR is 8 bit, ER1 = 0x42, ER2 = 0x43
//  - enable_erX_o        : IR holds the ERX instruction
//  - shift_dr_capture_dr_o: TAP is in Shift-DR ONLY (measured on hardware 2026-12-13 with
//    rtl/jtagdiag: low in Capture-DR despite the name)
//  - test_logic_reset_o  : measured constantly 1 outside reset (probably active low) - unused
//  - update_dr_o         : TAP is in Update-DR
//  - TDO of the selected ER is passed to tdo_pad_o
module GW_JTAG (
  input  tck_pad_i, tms_pad_i, tdi_pad_i,
  output tdo_pad_o,
  input  tdo_er1_i, tdo_er2_i,
  output tck_o, tdi_o, test_logic_reset_o,
  output run_test_idle_er1_o, run_test_idle_er2_o,
  output shift_dr_capture_dr_o, pause_dr_o, update_dr_o,
  output enable_er1_o, enable_er2_o
);
  localparam TLR=0, RTI=1, SDRS=2, CDR=3, SDR=4, E1DR=5, PDR=6, E2DR=7, UDR=8,
             SIRS=9, CIR=10, SIR=11, E1IR=12, PIR=13, E2IR=14, UIR=15;
  reg [3:0] st = TLR;
  reg [7:0] ir = 8'h11, ir_sr;
  always @(posedge tck_pad_i) begin
    case (st)
      TLR:  st <= tms_pad_i ? TLR  : RTI;
      RTI:  st <= tms_pad_i ? SDRS : RTI;
      SDRS: st <= tms_pad_i ? SIRS : CDR;
      CDR:  st <= tms_pad_i ? E1DR : SDR;
      SDR:  st <= tms_pad_i ? E1DR : SDR;
      E1DR: st <= tms_pad_i ? UDR  : PDR;
      PDR:  st <= tms_pad_i ? E2DR : PDR;
      E2DR: st <= tms_pad_i ? UDR  : SDR;
      UDR:  st <= tms_pad_i ? SDRS : RTI;
      SIRS: st <= tms_pad_i ? TLR  : CIR;
      CIR:  st <= tms_pad_i ? E1IR : SIR;
      SIR:  st <= tms_pad_i ? E1IR : SIR;
      E1IR: st <= tms_pad_i ? UIR  : PIR;
      PIR:  st <= tms_pad_i ? E2IR : PIR;
      E2IR: st <= tms_pad_i ? UIR  : SIR;
      UIR:  st <= tms_pad_i ? SDRS : RTI;
    endcase
    if (st == CIR) ir_sr <= 8'h01;
    if (st == SIR) ir_sr <= {tdi_pad_i, ir_sr[7:1]};
    if (st == UIR) ir <= ir_sr;
    if (st == TLR) ir <= 8'h11;
  end
  assign tck_o = tck_pad_i;
  assign tdi_o = tdi_pad_i;
  assign test_logic_reset_o = (st == TLR);
  assign enable_er1_o = (ir == 8'h42);
  assign enable_er2_o = (ir == 8'h43);
  assign run_test_idle_er1_o = enable_er1_o && st == RTI;
  assign run_test_idle_er2_o = enable_er2_o && st == RTI;
  assign shift_dr_capture_dr_o = (st == SDR);
  assign pause_dr_o = (st == PDR);
  assign update_dr_o = (st == UDR);
  // TDO is registered inside the primitive on the falling TCK edge (measured on hardware)
  reg tdo_q = 1'b0;
  always @(negedge tck_pad_i) tdo_q <= enable_er1_o ? tdo_er1_i : enable_er2_o ? tdo_er2_i : 1'b0;
  assign tdo_pad_o = tdo_q;
endmodule

// Gowin global clock buffer (simulation stand-in)
module BUFG (output O, input I);
  assign O = I;
endmodule
