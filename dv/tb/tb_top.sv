// -----------------------------------------------------------------------------
// tb_top.sv - CDC subsystem testbench
// -----------------------------------------------------------------------------
`include "uvm_macros.svh"

package cdc_tb_pkg;
  import uvm_pkg::*;
  `include "cdc_env.svh"
  `include "cdc_tests.svh"
endpackage : cdc_tb_pkg


module tb_top;
  import uvm_pkg::*;
  import cdc_tb_pkg::*;

  cdc_clk_if clk_if ();
  cdc_a_if   a_if (clk_if.clk_a);
  cdc_b_if   b_if (clk_if.clk_b);

  cdc_subsystem #(.DATA_W(32), .ADDR_W(4), .CFG_W(16)) dut (
    .arst_n      (clk_if.arst_n),
    .clk_a       (clk_if.clk_a),
    .rst_a_n     (a_if.rst_n),
    .a_wr_en     (a_if.wr_en),
    .a_wr_data   (a_if.wr_data),
    .a_full      (a_if.full),
    .a_level     (a_if.level),
    .a_overflow  (a_if.overflow),
    .a_cfg_valid (a_if.cfg_valid),
    .a_cfg_data  (a_if.cfg_data),
    .a_cfg_ready (a_if.cfg_ready),
    .a_event     (a_if.evt),
    .clk_b       (clk_if.clk_b),
    .rst_b_n     (b_if.rst_n),
    .b_rd_en     (b_if.rd_en),
    .b_rd_data   (b_if.rd_data),
    .b_empty     (b_if.empty),
    .b_level     (b_if.level),
    .b_underflow (b_if.underflow),
    .b_cfg_valid (b_if.cfg_valid),
    .b_cfg_data  (b_if.cfg_data),
    .b_event     (b_if.evt)
  );

  // ---------------------------------------------------------------- assertions
  bind async_fifo async_fifo_sva #(.ADDR_W(ADDR_W), .SYNC_STAGES(SYNC_STAGES)) u_sva (
    .wclk, .wrst_n, .winc, .wfull, .woverflow,
    .rclk, .rrst_n, .rinc, .rempty, .runderflow,
    .wbin, .wgray, .rbin, .rgray, .wlevel, .rlevel
  );
  bind cdc_reset_sync cdc_reset_sync_sva #(.STAGES(STAGES)) u_sva (.clk, .arst_n, .rst_n);
  bind cdc_pulse_sync cdc_pulse_sync_sva u_sva (
    .src_clk, .src_rst_n, .src_pulse, .dst_clk, .dst_rst_n, .dst_pulse
  );
  bind cdc_handshake cdc_handshake_sva #(.WIDTH(WIDTH)) u_sva (
    .src_clk, .src_rst_n, .req, .ack_s, .src_valid, .src_ready, .hold,
    .dst_clk, .dst_rst_n, .dst_valid
  );

  initial begin
    uvm_config_db#(virtual cdc_clk_if)::set(null, "*", "clk_vif", clk_if);
    uvm_config_db#(virtual cdc_a_if)::set(null, "*", "a_vif", a_if);
    uvm_config_db#(virtual cdc_b_if)::set(null, "*", "b_vif", b_if);
    run_test();
  end
endmodule : tb_top
