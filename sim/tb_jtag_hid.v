`timescale 1ns/1ps
// Test bench: jtag_hid (bridge) -> real hid.v + amiga_keymap.v, driven through the GW_JTAG model.
module tb;
  // 28 MHz system clock
  reg clk = 0; always #17.86 clk = ~clk;
  reg reset = 1;

  // JTAG pins, TCK 5 MHz
  reg tck = 0, tms = 1, tdi = 0; wire tdo;
  reg spi_ss = 1;              // Companion SPI idle

  wire jh_active, jh_strobe, jh_start; wire [7:0] jh_data;
  jtag_hid dut (
    .clk(clk), .reset(reset),
    .tck_pad_i(tck), .tms_pad_i(tms), .tdi_pad_i(tdi), .tdo_pad_o(tdo),
    .spi_io_ss(spi_ss),
    .active(jh_active), .strobe(jh_strobe), .start(jh_start), .data(jh_data)
  );

  // the Companion SPI path is idle in this test: mux exactly like top.sv
  wire [2:0] mouse_buttons; wire kbd_mouse_level; wire [1:0] kbd_mouse_type; wire [7:0] kbd_mouse_data;
  wire [7:0] joy0, joy1; wire kbd_reset; wire [7:0] hid_dout; wire irq;
  reg keyboard_ack = 0;
  hid hid (
    .clk(clk), .reset(reset),
    .data_in_strobe(jh_active ? jh_strobe : 1'b0),
    .data_in_start (jh_active ? jh_start  : 1'b0),
    .data_in       (jh_active ? jh_data   : 8'h00),
    .data_out(hid_dout), .db9_port(6'd0), .irq(irq), .iack(1'b0),
    .mouse_buttons(mouse_buttons), .kbd_mouse_level(kbd_mouse_level),
    .kbd_mouse_type(kbd_mouse_type), .kbd_mouse_data(kbd_mouse_data),
    .vsync_n(1'b1), .keyboard_ack(keyboard_ack), .kbd_reset(kbd_reset),
    .joystick0(joy0), .joystick1(joy1)
  );

  // log every kbd/mouse event the Amiga side would see
  reg [1:0] ev_type [0:15]; reg [7:0] ev_data [0:15]; integer nev = 0;
  reg lvl_d = 0;
  always @(posedge clk) begin
    lvl_d <= kbd_mouse_level;
    if (!reset && kbd_mouse_level != lvl_d) begin
      ev_type[nev] <= kbd_mouse_type; ev_data[nev] <= kbd_mouse_data; nev <= nev + 1;
    end
  end
  // acknowledge keyboard bytes like CIA-A would (a while later)
  always @(posedge clk) keyboard_ack <= (kbd_mouse_level != lvl_d) && kbd_mouse_type == 2'd2;

  // ---------------- JTAG helpers (same sequences as tools/tangjtag.py)
  task clk1(input t, input d); begin tms = t; tdi = d; #100 tck = 1; #100 tck = 0; end endtask
  task reset_tap; integer i; begin for (i = 0; i < 6; i = i + 1) clk1(1, 0); clk1(0, 0); end endtask
  task shift_ir(input [7:0] v); integer i; begin
    clk1(1,0); clk1(1,0); clk1(0,0); clk1(0,0);
    for (i = 0; i < 8; i = i + 1) clk1(i == 7, v[i]);
    clk1(1,0); clk1(0,0);
  end endtask
  task scan(input [63:0] v, output [63:0] r); integer i; begin
    clk1(1,0); clk1(0,0); clk1(0,0);
    for (i = 0; i < 64; i = i + 1) begin #10 r[i] = tdo; clk1(i == 63, v[i]); end
    clk1(1,0); clk1(0,0);
  end endtask

  reg [3:0] seq = 0;
  function [63:0] frame(input [2:0] len, input [47:0] bytes);
    frame = {bytes, 1'b0, len, seq, 8'h5A};
  endfunction

  reg [63:0] r; integer errors = 0;
  task check(input cond, input [8*48-1:0] what); begin
    if (cond) $display("  ok   %0s", what); else begin $display("  FAIL %0s", what); errors = errors + 1; end
  end endtask
  task send(input [2:0] len, input [47:0] bytes); begin
    seq = seq + 1; scan(frame(len, bytes), r); #20000;
  end endtask

  initial begin
    #1000 reset = 0;
    reset_tap; shift_ir(8'h42);

    $display("status poll");
    scan(64'h0, r);
    check(r[7:0] == 8'hA5, "magic A5");
    check(r[8] == 0 && r[9] == 0, "not busy, nothing dropped");
    check(r[15:14] == 2'd1, "version 1");

    $display("keyboard: press + release 'a' (HID 0x04 -> Amiga 0x20)");
    send(3'd2, {32'h0, 8'h04, 8'h01});
    send(3'd2, {32'h0, 8'h84, 8'h01});
    check(nev == 2, "two keyboard events");
    check(ev_type[0] == 2 && ev_data[0] == 8'h20, "make 0x20");
    check(ev_type[1] == 2 && ev_data[1] == 8'hA0, "break 0xA0");

    $display("mouse: left button, dx=+5, dy=-3");
    send(3'd4, {16'h0, 8'hFD, 8'h05, 8'h01, 8'h02});
    check(mouse_buttons == 3'b001, "left button down");
    check(nev == 4 && ev_type[2] == 0 && ev_data[2] == 8'h05, "x = +5");
    check(ev_type[3] == 1 && ev_data[3] == 8'hFD, "y = -3");

    $display("joystick: port index 1, up + fire1 (0x18)");
    send(3'd6, {8'h00, 8'h80, 8'h80, 8'h18, 8'h01, 8'h03});
    check(joy1 == 8'h18, "joystick1 = 0x18");
    check(joy0 !== 8'h18, "joystick0 untouched (index 1 only hits port 1)");

    $display("Companion SPI busy: frame waits, second frame is dropped");
    spi_ss = 0;
    send(3'd6, {8'h00, 8'h80, 8'h80, 8'h00, 8'h01, 8'h03});   // joystick1 release, pending
    scan(64'h0, r);
    check(r[8] == 1, "busy while SPI active");
    check(joy1 == 8'h18, "not injected during SPI");
    send(3'd2, {32'h0, 8'h05, 8'h01});                       // dropped
    scan(64'h0, r);
    check(r[9] == 1, "dropped flag set");
    spi_ss = 1; #20000;
    check(joy1 == 8'h00, "pending frame injected after SPI idle");
    scan(64'h0, r);
    check(r[8] == 0, "not busy afterwards");
    check(nev == 4, "dropped keyboard frame never reached hid");

    $display("abort + retry when SPI starts mid-frame");
    send(3'd6, {8'h00, 8'h80, 8'h80, 8'h00, 8'h00, 8'h03});   // ensure known state (joy0 = 0)
    seq = seq + 1; scan(frame(3'd6, {8'h00, 8'h80, 8'h80, 8'h0F, 8'h00, 8'h03}), r);
    wait (dut.inj && dut.idx == 3'd2); spi_ss = 0; #2000;
    check(!dut.inj, "injection aborted");
    spi_ss = 1; #20000;
    check(joy0 == 8'h0F, "frame delivered after retry");

    $display("%0s (%0d errors)", errors ? "FAILED" : "ALL PASSED", errors);
    $finish;
  end
endmodule
