# See LICENSE for license details.
# The SD host (sd_periph.sv) has no clock of its own: it runs on the system clock with enables at the SD clock's
# edges, so there is nothing to declare here. The slot's pins (sdio_*) and the paths to and from them are in
# legend64's fpga/legend64_vc707.xdc.
