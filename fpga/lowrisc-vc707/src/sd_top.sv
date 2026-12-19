// (This board's copy of src/main/verilog/sd_top.sv: one input more, sd_blk_go_i, handed to the data engine,
// and the engines on the system clock with enables in place of a derived SD clock.)
//////////////////////////////////////////////////////////////////////
////                                                              ////
//// WISHBONE SD Card Controller IP Core                          ////
////                                                              ////
//// sd_top.sv                                                    ////
////                                                              ////
//// This file is part of the WISHBONE SD Card                    ////
//// Controller IP Core project                                   ////
//// http://opencores.org/project,sd_card_controller              ////
////                                                              ////
//// Description                                                  ////
//// Top level of the SD host: joins the command and data serial  ////
//// hosts and counts the transfer buffer address                 ////
////                                                              ////
//// Based on the work of Marek Czerski, ma.czerski@gmail.com,    ////
//// written by J. Kimmitt for lowRISC                            ////
////                                                              ////
//////////////////////////////////////////////////////////////////////
////                                                              ////
//// Copyright (C) 2013 Authors                                   ////
////                                                              ////
//// Based on original work by                                    ////
////     Adam Edvardsson (adam.edvardsson@orsoc.se)               ////
////                                                              ////
////     Copyright (C) 2009 Authors                               ////
////                                                              ////
//// This source file may be used and distributed without         ////
//// restriction provided that this copyright statement is not    ////
//// removed from the file and that any derivative work contains  ////
//// the original copyright notice and the associated disclaimer. ////
////                                                              ////
//// This source file is free software; you can redistribute it   ////
//// and/or modify it under the terms of the GNU Lesser General   ////
//// Public License as published by the Free Software Foundation; ////
//// either version 2.1 of the License, or (at your option) any   ////
//// later version.                                               ////
////                                                              ////
//// This source is distributed in the hope that it will be       ////
//// useful, but WITHOUT ANY WARRANTY; without even the implied   ////
//// warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR      ////
//// PURPOSE. See the GNU Lesser General Public License for more  ////
//// details.                                                     ////
////                                                              ////
//// You should have received a copy of the GNU Lesser General    ////
//// Public License along with this source; if not, download it   ////
//// from http://www.opencores.org/lgpl.shtml                     ////
////                                                              ////
//////////////////////////////////////////////////////////////////////

`default_nettype none

module sd_top(
 input wire 		 sd_clk,      // (local change) the system clock, with the two strobes below for the SD clock's edges
 input wire 		 sd_rise_i,
 input wire 		 sd_fall_i,
 input wire 		 cmd_rst,
 input wire 		 data_rst,
 input wire [2:0] 	 setting_i,
 input wire 		 start_i,
 input wire [31:0] 	 arg_i,
 input wire [5:0] 	 cmd_i,
 input wire [31:0] 	 timeout_i,
 input wire [2:0] 	 sd_data_start_i,
 input wire [1:0] 	 sd_align_i,
 input wire [15:0] 	 sd_blkcnt_i,
 input wire [11:0] 	 sd_blksize_i,
 input wire [31:0] 	 sd_data_i,
 input wire [3:0] 	 sd_dat_to_host,
 input wire 		 sd_cmd_to_host,
 input wire 		 sd_blk_go_i, // (local change: this board's copy) the next block of a transfer may be begun
//---------------Output ports---------------
 output wire [31:0] 	 response0_o,
 output wire [63:32]  response1_o,
 output wire [95:64]  response2_o,
 output wire [126:96] response3_o,
 output wire [31:0] 	 wait_o,
 output wire [31:0] 	 wait_data_o,
 output wire [31:4] 	 status_o,
 output wire [31:0] 	 packet0_o,
 output wire [15:0] 	 packet1_o,
 output wire [6:0] 	 crc_val_o,
 output wire [6:0] 	 crc_actual_o,
 output wire 	 finish_cmd_o,
 output wire 	 finish_data_o,
 output wire 	 crc_ok_o,
 output wire 	 index_ok_o,
 output wire 	 sd_rd_o,
 output wire 	 sd_we_o,
 output wire [31:0] 	 sd_data_o,
 output wire [15:0] 	 transf_cnt_o,
 output wire [3:0] 	 sd_dat_to_mem,
 output wire 	 sd_cmd_to_mem,
 output wire 	 sd_cmd_oe,
 output wire 	 sd_dat_oe,
 output reg [9:0]  sd_xfr_addr);

   reg 		    sd_cmd_to_host_dly;
   reg [3:0] 	    sd_dat_to_host_dly;
		    
   wire		    start_data;
   wire 	    data_crc_ok;
   wire 	    sd_busy, sd_data_busy;
  
   assign status_o = {1'b0,crc_val_o[6:0],
		      1'b0,crc_actual_o[6:0],
		      5'b0,finish_data_o,sd_data_busy,finish_cmd_o,
		      index_ok_o,crc_ok_o,data_crc_ok,sd_busy};
	    
always @(posedge sd_clk) if (sd_fall_i)
  begin
     if (data_rst)
       sd_xfr_addr <= 0;
     else
       begin
        if (sd_rd_o|sd_we_o)
            sd_xfr_addr <= sd_xfr_addr + 1;          
       end
     sd_cmd_to_host_dly <= sd_cmd_to_host;
     sd_dat_to_host_dly <= sd_dat_to_host;
  end
   
sd_cmd_serial_host cmd_serial_host0(
    .sd_clk     (sd_clk),
    .sd_ce      (sd_rise_i),
    .rst        (cmd_rst),
    .setting_i  (setting_i),
    .cmd_i      ({cmd_i,arg_i}),
    .start_i    (start_i),
    .timeout_i  (timeout_i),
    .finish_o   (finish_cmd_o),
    .response_o ({response3_o,response2_o,response1_o,response0_o,crc_actual_o}),
    .crc_ok_o   (crc_ok_o),
    .crc_val_o  (crc_val_o),
    .packet_o	({packet1_o,packet0_o}),
    .index_ok_o (index_ok_o),
    .wait_reg_o (wait_o),
    .start_data_o(start_data),				    
    .cmd_dat_i  (sd_cmd_to_host_dly),
    .cmd_out_o  (sd_cmd_to_mem),
    .cmd_oe_o   (sd_cmd_oe)
    );

sd_data_serial_host data_serial_host0(
    .sd_clk         (sd_clk),
    .sd_ce          (sd_rise_i),
    .sd_ce_n        (sd_fall_i),
    .rst            (data_rst),
    .data_in        (sd_data_i),
    .rd             (sd_rd_o),
    .data_out       (sd_data_o),
    .we             (sd_we_o),
    .finish_o       (finish_data_o),
    .DAT_oe_o       (sd_dat_oe),
    .DAT_dat_o      (sd_dat_to_mem),
    .DAT_dat_i      (sd_dat_to_host_dly),
    .blksize        (sd_blksize_i),
    .bus_4bit       (sd_data_start_i[2]),
    .blkcnt         (sd_blkcnt_i),
    .blk_go         (sd_blk_go_i),
    .start          (start_data ? sd_data_start_i[1:0] : 2'b00),
    .byte_alignment (sd_align_i),
    .timeout_i      (timeout_i),
    .sd_data_busy   (sd_data_busy),
    .busy           (sd_busy),
    .wait_reg_o     (wait_data_o),
    .crc_ok         (data_crc_ok),
    .transf_cnt_o   (transf_cnt_o)				      
    );
  
endmodule // chip_top
`default_nettype wire
