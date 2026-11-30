# See LICENSE for license details.
# The SD host's clock (sd_periph.sv): the system clock divided, by 2 at the fastest. Read after legend64's
# fpga/legend64_vc707.xdc, which has the slot's pins (sdio_*) and declares the paths to and from them.
set sd_ff [get_cells -quiet g_sd.u_sd/sd_clk_div/SD_CLK_O_reg]
if {[llength $sd_ff]} {
    create_generated_clock -name sd_clk -source [get_pins g_sd.u_sd/sd_clk_div/SD_CLK_O_reg/C] -divide_by 2 \
        [get_pins g_sd.u_sd/sd_clk_div/SD_CLK_O_reg/Q]
}
