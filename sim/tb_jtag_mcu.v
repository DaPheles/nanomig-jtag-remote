`timescale 1ns/1ps
// Test bench for jtag_mcu.v (PC as FPGA Companion over JTAG).
//  1. Equivalence: the same transactions go through the real mcu_spi.v (driven by an SPI
//     mode-1 master model, 20 MHz like the Companion) and through jtag_mcu.v. Two sets of
//     recorder targets log every (target, start, data) strobe and answer with a value that
//     changes on every strobe. Strobe logs and reply bytes must be identical.
//  2. Real targets: sysctrl.v status handshake (5C 42) and a key press through hid.v.
//  3. Interrupt flag, ID op, overrun flag, reply bookkeeping across scans.
module tb;
  reg clk = 0; always #17.86 clk = ~clk;      // 28 MHz
  reg reset = 1;

  // ------------------------------------------------------------------ reference: mcu_spi
  reg ss = 1, sck = 0, mosi = 0; wire miso;
  wire r_sys_s, r_hid_s, r_osd_s, r_sdc_s, r_start; wire [7:0] r_dout;
  wire [7:0] r_din [0:3];
  mcu_spi ref_spi (
    .clk(clk), .reset(reset),
    .spi_io_ss(ss), .spi_io_clk(sck), .spi_io_din(mosi), .spi_io_dout(miso),
    .mcu_sys_strobe(r_sys_s), .mcu_hid_strobe(r_hid_s), .mcu_osd_strobe(r_osd_s),
    .mcu_sdc_strobe(r_sdc_s), .mcu_start(r_start),
    .mcu_sys_din(r_din[0]), .mcu_hid_din(r_din[1]), .mcu_osd_din(r_din[2]), .mcu_sdc_din(r_din[3]),
    .mcu_dout(r_dout)
  );

  // ------------------------------------------------------------------ DUT: jtag_mcu
  reg tck = 0, tms = 1, tdi = 0; wire tdo;
  reg int_n = 1;
  wire j_sel, j_sys_s, j_hid_s, j_osd_s, j_sdc_s, j_start; wire [7:0] j_dout;
  wire [7:0] j_din [0:3];
  // recorder bank 0..3 for the DUT; bank 4 = real sysctrl, bank 5 = real hid (see below)
  wire [7:0] sys_real_dout, hid_real_dout;
  reg  use_real = 0;
  // real targets leave data_out undefined until their first command (X in simulation only)
  function [7:0] nx(input [7:0] v); nx = (^v === 1'bx) ? 8'h00 : v; endfunction
  jtag_mcu dut (
    .clk(clk), .reset(reset),
    .tck_pad_i(tck), .tms_pad_i(tms), .tdi_pad_i(tdi), .tdo_pad_o(tdo),
    .int_n(int_n),
    .sel(j_sel), .sys_strobe(j_sys_s), .hid_strobe(j_hid_s), .osd_strobe(j_osd_s),
    .sdc_strobe(j_sdc_s), .start(j_start), .dout(j_dout),
    .sys_din(use_real ? nx(sys_real_dout) : j_din[0]), .hid_din(use_real ? nx(hid_real_dout) : j_din[1]),
    .osd_din(j_din[2]), .sdc_din(j_din[3])
  );

  // ------------------------------------------------------------------ recorders
  // each target: din = {target, 1'b0, strobe count[4:0] ^ last data[4:0]} - changes on every strobe
  reg [7:0] r_log [0:255]; reg [7:0] j_log [0:255]; integer r_n = 0, j_n = 0;
  reg [7:0] r_last [0:3]; reg [7:0] j_last [0:3]; reg [4:0] r_cnt [0:3]; reg [4:0] j_cnt [0:3];
  genvar g;
  generate for (g = 0; g < 4; g = g + 1) begin : rec
    assign r_din[g] = { g[1:0], 1'b0, r_cnt[g] ^ r_last[g][4:0] };
    assign j_din[g] = { g[1:0], 1'b0, j_cnt[g] ^ j_last[g][4:0] };
    initial begin r_cnt[g] = 0; j_cnt[g] = 0; r_last[g] = 0; j_last[g] = 0; end
  end endgenerate
  wire [3:0] r_s = { r_sdc_s, r_osd_s, r_hid_s, r_sys_s };
  wire [3:0] j_s = { j_sdc_s, j_osd_s, j_hid_s, j_sys_s };
  integer t;
  always @(posedge clk) begin
    for (t = 0; t < 4; t = t + 1) begin
      if (r_s[t]) begin
        r_log[r_n] <= {t[1:0], r_start, 5'b0}; r_log[r_n+1] <= r_dout; r_n <= r_n + 2;
        r_cnt[t] <= r_cnt[t] + 1; r_last[t] <= r_dout;
      end
      if (j_s[t] && !use_real) begin
        j_log[j_n] <= {t[1:0], j_start, 5'b0}; j_log[j_n+1] <= j_dout; j_n <= j_n + 2;
        j_cnt[t] <= j_cnt[t] + 1; j_last[t] <= j_dout;
      end
    end
    if (|(r_s & (r_s - 4'd1))) $display("ERROR: two reference strobes at once");
  end

  // ------------------------------------------------------------------ real targets
  wire sys_int_n; wire [7:0] int_ack; wire hid_irq;
  sysctrl #(.AGA(1)) sysc (
    .clk(clk), .reset(reset),
    .data_in_strobe(use_real && j_sys_s), .data_in_start(j_start), .data_in(j_dout),
    .data_out(sys_real_dout),
    .int_out_n(sys_int_n), .int_in({4'b0, 1'b0, 1'b0, hid_irq, 1'b0}), .int_ack(int_ack),
    .buttons(2'b00)
  );
  wire [2:0] mouse_buttons; wire kbd_mouse_level; wire [1:0] kbd_mouse_type; wire [7:0] kbd_mouse_data;
  wire [7:0] joy0, joy1; wire kbd_reset;
  reg kbd_ack = 0; reg lvl_d = 0; integer nkey = 0; reg [7:0] key0;
  hid hidm (
    .clk(clk), .reset(reset),
    .data_in_strobe(use_real && j_hid_s), .data_in_start(j_start), .data_in(j_dout),
    .data_out(hid_real_dout), .db9_port(6'd0), .irq(hid_irq), .iack(int_ack[1]),
    .mouse_buttons(mouse_buttons), .kbd_mouse_level(kbd_mouse_level),
    .kbd_mouse_type(kbd_mouse_type), .kbd_mouse_data(kbd_mouse_data),
    .vsync_n(1'b1), .keyboard_ack(kbd_ack), .kbd_reset(kbd_reset),
    .joystick0(joy0), .joystick1(joy1)
  );
  always @(posedge clk) begin
    lvl_d <= kbd_mouse_level;
    kbd_ack <= (kbd_mouse_level != lvl_d) && kbd_mouse_type == 2'd2;
    if (!reset && kbd_mouse_level != lvl_d && kbd_mouse_type == 2'd2) begin
      if (nkey == 0) key0 <= kbd_mouse_data;
      nkey <= nkey + 1;
    end
  end

  // ------------------------------------------------------------------ SPI master (mode 1, 20 MHz)
  // MODE1: data set up on rising edge, sampled on falling edge (mcu_spi.v reads on negedge)
  task spi_byte(input [7:0] b, output [7:0] r); integer i; begin
    for (i = 7; i >= 0; i = i - 1) begin
      #25 sck = 1; mosi = b[i];
      #25 sck = 0; r[i] = miso;
    end
  end endtask
  reg [7:0] spi_rep [0:63];
  task spi_xfer(input integer n, input [8*64-1:0] bytes); integer i; reg [7:0] rr; begin
    ss = 0; #50;
    for (i = 0; i < n; i = i + 1) begin spi_byte(bytes[8*i +: 8], rr); spi_rep[i] = rr; #500; end  // poll_send gap
    #50 ss = 1; #200;
  end endtask

  // ------------------------------------------------------------------ JTAG (as tools/tangjtag.py)
  task clk1(input tmsv, input d); begin tms = tmsv; tdi = d; #83 tck = 1; #83 tck = 0; end endtask  // 6 MHz
  task reset_tap; integer i; begin for (i = 0; i < 6; i = i + 1) clk1(1, 0); clk1(0, 0); end endtask
  task shift_ir(input [7:0] v); integer i; begin
    clk1(1,0); clk1(1,0); clk1(0,0); clk1(0,0);
    for (i = 0; i < 8; i = i + 1) clk1(i == 7, v[i]);
    clk1(1,0); clk1(0,0);
  end endtask
  // one DR scan of nsym 16-bit symbols
  reg [15:0] tx [0:127]; reg [15:0] rx [0:127];
  task scan(input integer nsym); integer i, b; begin
    clk1(1,0); clk1(0,0); clk1(0,0);                     // -> Select-DR, Capture-DR, Shift-DR
    for (i = 0; i < nsym; i = i + 1)
      for (b = 0; b < 16; b = b + 1) begin
        #10 rx[i][b] = tdo;
        clk1(i == nsym - 1 && b == 15, tx[i][b]);
      end
    clk1(1,0); clk1(0,0);                                // Exit1 -> Update -> Idle
  end endtask

  // PC-side bookkeeping, as the host driver will do it: replies are matched by the count field
  reg [3:0] cnt_seen = 0; integer nrep = 0; reg [7:0] rep [0:63]; integer bad = 0;
  task collect(input integer nsym); integer i, b; begin
    for (i = 0; i < nsym; i = i + 1) begin
      if (rx[i][15:14] != 2'b10) bad = bad + 1;
      if (rx[i][11:8] != cnt_seen) begin
        if (rx[i][11:8] != cnt_seen + 4'd1) begin
          $display("  lost reply: count %0d -> %0d at symbol %0d", cnt_seen, rx[i][11:8], i); bad = bad + 1;
          for (b = 0; b < nsym; b = b + 1) $write(" %0d:%0d/%04x", b, rx[b][11:8], tx[b]); $display("");
        end
        rep[nrep] = rx[i][7:0]; nrep = nrep + 1; cnt_seen = rx[i][11:8];
      end
    end
  end endtask
  integer ns;
  task j_begin; begin tx[ns] = 16'h5100; ns = ns + 1; end endtask
  task j_end;   begin tx[ns] = 16'h5200; ns = ns + 1; end endtask
  task j_byte(input [7:0] b); begin tx[ns] = {8'h53, b}; ns = ns + 1; end endtask
  task j_run; begin                                      // pad with 3 NOPs, scan, collect
    tx[ns] = 0; tx[ns+1] = 0; tx[ns+2] = 0; ns = ns + 3;
    scan(ns); collect(ns); ns = 0;
  end endtask
  task j_xfer(input integer n, input [8*64-1:0] bytes); integer i; begin
    nrep = 0; ns = 0;
    j_begin; for (i = 0; i < n; i = i + 1) j_byte(bytes[8*i +: 8]); j_end;
    j_run;
  end endtask

  integer errors = 0;
  task check(input cond, input [8*60-1:0] what); begin
    if (cond) $display("  ok   %0s", what); else begin $display("  FAIL %0s", what); errors = errors + 1; end
  end endtask

  // the same transactions for both paths (byte 0 = target)
  task both(input integer n, input [8*64-1:0] bytes); integer i, same; begin
    spi_xfer(n, bytes);
    j_xfer(n, bytes);
    #2000;
    same = (nrep == n);
    for (i = 1; i < n; i = i + 1) if (rep[i] !== spi_rep[i]) same = 0;   // reply to byte 0 is undefined
    if (!same) for (i = 0; i < n; i = i + 1) $display("    byte %0d: spi %02x  jtag %02x", i, spi_rep[i], rep[i]);
    check(same, "reply bytes identical to mcu_spi");
  end endtask

  integer i, logs_equal;
  initial begin
    ss = 0; #100 ss = 1;                                   // init mcu_spi's async counter
    #1000 reset = 0; #1000;
    reset_tap; shift_ir(8'h42);

    $display("idle poll + ID");
    ns = 0; tx[0] = 16'h5F00; ns = 1; j_run;
    check(bad == 0, "status magic 2'b10 in every symbol");
    check(nrep == 1 && rep[0] == 8'h02, "ID op answers version 2");

    $display("equivalence with mcu_spi.v (recorder targets)");
    both(5, {8'h33, 8'h22, 8'h11, 8'h07, 8'h00});                 // sys
    both(4, {8'h05, 8'h04, 8'h01, 8'h01});                        // hid
    both(9, {8'h99, 8'h88, 8'h77, 8'h66, 8'h55, 8'h44, 8'h03, 8'h02, 8'h02}); // osd
    both(7, {8'hFF, 8'h00, 8'h00, 8'h10, 8'h00, 8'h02, 8'h03});   // sdc
    both(2, {8'h01, 8'h00});                                      // sys, single byte
    both(20, {8'h13, 8'h12, 8'h11, 8'h10, 8'h0F, 8'h0E, 8'h0D, 8'h0C, 8'h0B, 8'h0A,
              8'h09, 8'h08, 8'h07, 8'h06, 8'h05, 8'h04, 8'h03, 8'h02, 8'h01, 8'h03});
    logs_equal = (r_n == j_n) && r_n > 0;
    for (i = 0; i < r_n; i = i + 1) if (r_log[i] !== j_log[i]) logs_equal = 0;
    check(logs_equal, "strobe/start/data sequence identical to mcu_spi");
    $display("    (%0d strobes compared)", r_n / 2);
    check(!j_sel, "transaction closed after END");

    $display("real sysctrl.v: Companion status handshake");
    use_real = 1; #200;
    ns = 0; nrep = 0;
    j_begin; j_byte(8'h00); j_byte(8'h00); j_byte(8'h00); j_byte(8'h00); j_byte(8'h00);
    j_byte(8'h00); j_byte(8'h00); j_end; j_run;
    $display("    replies: %02x %02x %02x %02x %02x %02x %02x", rep[0], rep[1], rep[2], rep[3], rep[4], rep[5], rep[6]);
    check(rep[3] == 8'h5C && rep[4] == 8'h42, "core answers 5C 42");

    $display("real hid.v: key 'a' press (HID 0x04 -> Amiga 0x20)");
    ns = 0; nrep = 0;
    j_begin; j_byte(8'h01); j_byte(8'h01); j_byte(8'h04); j_end; j_run;
    #5000;
    check(nkey == 1 && key0 == 8'h20, "Amiga make code 0x20");

    $display("interrupt flag");
    int_n = 0; #500; ns = 0; tx[0] = 0; ns = 1; j_run;   // extra scan so st2 settles
    ns = 0; tx[0] = 0; ns = 1; j_run;
    check(rx[0][12] == 1, "irq bit set while int_n low");
    int_n = 1; #500; ns = 0; tx[0] = 0; ns = 1; j_run; ns = 0; tx[0] = 0; ns = 1; j_run;
    check(rx[0][12] == 0, "irq bit clear");

    $display("many transactions in one scan");
    use_real = 0; ns = 0; nrep = 0;
    for (i = 0; i < 10; i = i + 1) begin j_begin; j_byte(8'h02); j_byte(i); j_byte(8'hA0 + i); j_end; end
    j_run;
    check(nrep == 30 && bad == 0, "30 replies, none lost");

    $display("%0s (%0d errors)", errors ? "FAILED" : "ALL PASSED", errors);
    $finish;
  end
endmodule
