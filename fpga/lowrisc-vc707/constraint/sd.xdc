# See LICENSE for license details.
# The SD host (sd_periph.sv) has no SD clock inside the FPGA: its SD side runs on the board's 200 MHz clock (or the
# system clock) with enables at the SD clock's edges, and legend64's fpga/legend64_vc707.xdc already holds that
# clock unrelated to the system clock (the frequency counter's), so there is nothing to declare here. The slot's pins (sdio_*) and the paths to and from them are in
# legend64's fpga/legend64_vc707.xdc.
