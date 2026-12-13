# gw_sh build.tcl  -> impl/pnr/jtagtest.fs
set_device GW2AR-LV18QN88C8/I7 -device_version C -name GW2AR-18C
add_file jtagtest.v
add_file jtagtest.cst
set_option -top_module jtagtest
set_option -output_base_name jtagtest
set_option -verilog_std sysv2017
# keep JTAG pins dedicated, exactly like NanoMig on the Tang Nano 20K
set_option -use_jtag_as_gpio 0
set_option -use_mspi_as_gpio 1
set_option -use_sspi_as_gpio 1
run all
