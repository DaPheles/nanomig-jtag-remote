`timescale 1ns/1ps
module tb;
  reg tck=0, tms=1, tdi=0; wire tdo;
  wire [5:0] leds_n;
  reg clk=0; always #18 clk=~clk;
  jtagtest dut(.clk(clk), .leds_n(leds_n));
  // drive the model's pads directly
  initial begin force dut.u_jtag.tck_pad_i = tck; force dut.u_jtag.tms_pad_i = tms; force dut.u_jtag.tdi_pad_i = tdi; end
  assign tdo = dut.u_jtag.tdo_pad_o;

  task clk1(input t, input d); begin tms=t; tdi=d; #50 tck=1; #50 tck=0; end endtask
  task reset_tap; integer i; begin for(i=0;i<6;i=i+1) clk1(1,0); clk1(0,0); end endtask
  task shift_ir(input [7:0] v); integer i; begin
    clk1(1,0); clk1(1,0); clk1(0,0); clk1(0,0);        // RTI->SDRS->SIRS->CIR->SIR
    for(i=0;i<8;i=i+1) clk1(i==7, v[i]);               // last bit exits to E1IR
    clk1(1,0); clk1(0,0);                               // UIR -> RTI
  end endtask
  task shift_dr32(input [31:0] v, output [31:0] r); integer i; begin
    clk1(1,0); clk1(0,0); clk1(0,0);                    // RTI->SDRS->CDR->SDR
    for(i=0;i<32;i=i+1) begin #10 r[i]=tdo; clk1(i==31, v[i]); end
    clk1(1,0); clk1(0,0);                               // UDR -> RTI
  end endtask

  reg [31:0] r;
  initial begin
    reset_tap; shift_ir(8'h42);
    shift_dr32(32'h0000_1234, r); $display("read1 %08x (expect a5000000)", r);
    shift_dr32(32'h0000_00ff, r); $display("read2 %08x (expect a5011234)", r);
    shift_dr32(32'h0000_0000, r); $display("read3 %08x (expect a50200ff)", r);
    $display("leds_n %b (expect 111111 after last write of 0)", leds_n);
    $finish;
  end
endmodule
