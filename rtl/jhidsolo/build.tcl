set_device GW2AR-LV18QN88C8/I7 -device_version C -name GW2AR-18C
add_file top.v
add_file ../../../NanoMig/src/misc/jtag_hid.v
add_file top.cst
set_option -top_module top
set_option -output_base_name jhidsolo
set_option -verilog_std sysv2017
set_option -use_jtag_as_gpio 0
set_option -use_mspi_as_gpio 1
set_option -use_sspi_as_gpio 1
run all
