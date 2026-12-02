// -----------------------------------------------------------------------------
// cdc_subsystem.sv - multi-clock subsystem used as the DUT
//
//            clk_a domain (producer)            clk_b domain (consumer)
//   arst_n --> reset_sync ---- rst_a_n         reset_sync <-- arst_n
//   stream   -> async_fifo (Gray pointers) --------------->  stream
//   config   -> cdc_handshake (req/ack, held data) ------->  config
//   event   <-- cdc_pulse_sync (toggle) <------------------  event
//
// Every crossing uses exactly one of the three canonical structures; the
// structural checker in tools/cdc_check.py verifies that no other path
// crosses between the domains.
// -----------------------------------------------------------------------------
module cdc_subsystem #(
  parameter int unsigned DATA_W   = 32,
  parameter int unsigned ADDR_W   = 4,
  parameter int unsigned CFG_W    = 16
) (
  input  logic              arst_n,          // global asynchronous reset

  // ------------------------------------------------ domain A (producer)
  input  logic              clk_a,
  output logic              rst_a_n,         // synchronized reset, for the TB
  input  logic              a_wr_en,
  input  logic [DATA_W-1:0] a_wr_data,
  output logic              a_full,
  output logic [ADDR_W:0]   a_level,
  output logic              a_overflow,
  input  logic              a_cfg_valid,
  input  logic [CFG_W-1:0]  a_cfg_data,
  output logic              a_cfg_ready,
  output logic              a_event,         // pulse from domain B

  // ------------------------------------------------ domain B (consumer)
  input  logic              clk_b,
  output logic              rst_b_n,
  input  logic              b_rd_en,
  output logic [DATA_W-1:0] b_rd_data,
  output logic              b_empty,
  output logic [ADDR_W:0]   b_level,
  output logic              b_underflow,
  output logic              b_cfg_valid,
  output logic [CFG_W-1:0]  b_cfg_data,
  input  logic              b_event          // pulse to domain A
);
  cdc_reset_sync u_rst_a (.clk(clk_a), .arst_n(arst_n), .rst_n(rst_a_n));
  cdc_reset_sync u_rst_b (.clk(clk_b), .arst_n(arst_n), .rst_n(rst_b_n));

  async_fifo #(.DATA_W(DATA_W), .ADDR_W(ADDR_W)) u_fifo (
    .wclk(clk_a), .wrst_n(rst_a_n), .winc(a_wr_en), .wdata(a_wr_data),
    .wfull(a_full), .wlevel(a_level), .woverflow(a_overflow),
    .rclk(clk_b), .rrst_n(rst_b_n), .rinc(b_rd_en), .rdata(b_rd_data),
    .rempty(b_empty), .rlevel(b_level), .runderflow(b_underflow)
  );

  cdc_handshake #(.WIDTH(CFG_W)) u_cfg (
    .src_clk(clk_a), .src_rst_n(rst_a_n), .src_valid(a_cfg_valid),
    .src_data(a_cfg_data), .src_ready(a_cfg_ready),
    .dst_clk(clk_b), .dst_rst_n(rst_b_n), .dst_valid(b_cfg_valid), .dst_data(b_cfg_data)
  );

  cdc_pulse_sync u_evt (
    .src_clk(clk_b), .src_rst_n(rst_b_n), .src_pulse(b_event),
    .dst_clk(clk_a), .dst_rst_n(rst_a_n), .dst_pulse(a_event)
  );
endmodule : cdc_subsystem
