// -----------------------------------------------------------------------------
// cdc_sva.sv - assertions bound into the CDC structures
// -----------------------------------------------------------------------------
`include "uvm_macros.svh"

// ============================================================ async FIFO
module async_fifo_sva
  import uvm_pkg::*;
#(
  parameter int unsigned ADDR_W      = 4,
  parameter int unsigned SYNC_STAGES = 2
) (
  input logic            wclk, wrst_n, winc, wfull, woverflow,
  input logic            rclk, rrst_n, rinc, rempty, runderflow,
  input logic [ADDR_W:0] wbin, wgray, rbin, rgray, wlevel, rlevel
);
  localparam int unsigned DEPTH = 1 << ADDR_W;

  // The defining CDC property: a pointer that crosses domains changes at
  // most one bit per source clock, so any capture is either old or new.
  a_wgray_one_bit: assert property (@(posedge wclk) disable iff (!wrst_n)
    $countones(wgray ^ $past(wgray)) <= 1)
    else `uvm_error("SVA_FIFO", $sformatf("write Gray pointer changed %0d bits", $countones(wgray ^ $past(wgray))))

  a_rgray_one_bit: assert property (@(posedge rclk) disable iff (!rrst_n)
    $countones(rgray ^ $past(rgray)) <= 1)
    else `uvm_error("SVA_FIFO", "read Gray pointer changed more than one bit")

  a_gray_matches_bin_w: assert property (@(posedge wclk) disable iff (!wrst_n)
    wgray == (wbin ^ (wbin >> 1)))
    else `uvm_error("SVA_FIFO", "write Gray pointer inconsistent with binary pointer")

  // Writes while full / reads while empty must not move the pointers
  a_no_push_when_full: assert property (@(posedge wclk) disable iff (!wrst_n)
    winc && wfull |=> wbin == $past(wbin))
    else `uvm_error("SVA_FIFO", "write pointer advanced while full")

  a_no_pop_when_empty: assert property (@(posedge rclk) disable iff (!rrst_n)
    rinc && rempty |=> rbin == $past(rbin))
    else `uvm_error("SVA_FIFO", "read pointer advanced while empty")

  a_overflow_flag: assert property (@(posedge wclk) disable iff (!wrst_n)
    winc && wfull |=> woverflow)
    else `uvm_error("SVA_FIFO", "overflow not flagged")

  a_underflow_flag: assert property (@(posedge rclk) disable iff (!rrst_n)
    rinc && rempty |=> runderflow)
    else `uvm_error("SVA_FIFO", "underflow not flagged")

  // Conservative levels never exceed the depth
  a_wlevel_bound: assert property (@(posedge wclk) disable iff (!wrst_n) wlevel <= DEPTH)
    else `uvm_error("SVA_FIFO", $sformatf("write-side level %0d > depth", wlevel))
  a_rlevel_bound: assert property (@(posedge rclk) disable iff (!rrst_n) rlevel <= DEPTH)
    else `uvm_error("SVA_FIFO", $sformatf("read-side level %0d > depth", rlevel))

  // Full/empty are registered against the *synchronized* remote pointer, so
  // they may stay asserted for a cycle after the level changed - that lag is
  // the safe direction. They must never claim space or data that is absent.
  a_not_full_has_space: assert property (@(posedge wclk) disable iff (!wrst_n)
    !wfull |-> wlevel < DEPTH)
    else `uvm_error("SVA_FIFO", "wfull low although the FIFO is full")
  a_not_empty_has_data: assert property (@(posedge rclk) disable iff (!rrst_n)
    !rempty |-> rlevel != 0)
    else `uvm_error("SVA_FIFO", "rempty low although the FIFO is empty")
  c_empty_lags_level:   cover property (@(posedge rclk) disable iff (!rrst_n) rempty && rlevel != 0);

  // Reset values (checked on the first edge after reset release)
  a_reset_empty: assert property (@(posedge rclk) $rose(rrst_n) |-> rempty && rbin == 0)
    else `uvm_error("SVA_FIFO", "FIFO not empty after read-side reset")
  a_reset_not_full: assert property (@(posedge wclk) $rose(wrst_n) |-> !wfull && wbin == 0)
    else `uvm_error("SVA_FIFO", "FIFO full after write-side reset")

  // Coverage of the boundary conditions
  c_full:            cover property (@(posedge wclk) disable iff (!wrst_n) wfull);
  c_write_when_full: cover property (@(posedge wclk) disable iff (!wrst_n) winc && wfull);
  c_read_when_empty: cover property (@(posedge rclk) disable iff (!rrst_n) rinc && rempty);
  c_full_to_space:   cover property (@(posedge wclk) disable iff (!wrst_n) wfull ##1 !wfull);
  c_wrap:            cover property (@(posedge rclk) disable iff (!rrst_n) $fell(rbin[ADDR_W]));
endmodule : async_fifo_sva


// ============================================================ reset synchronizer
module cdc_reset_sync_sva
  import uvm_pkg::*;
#(parameter int unsigned STAGES = 2) (
  input logic clk, arst_n, rst_n
);
  // Assertion is asynchronous: the synchronized reset is low whenever the
  // raw reset is low, checked on both clock edges.
  a_async_assert: assert property (@(posedge clk) !arst_n |-> !rst_n)
    else `uvm_error("SVA_RST", "synchronized reset not asserted with arst_n")
  a_async_assert_neg: assert property (@(negedge clk) !arst_n |-> !rst_n)
    else `uvm_error("SVA_RST", "synchronized reset not asserted with arst_n (negedge)")
  // De-assertion is synchronous and delayed by the synchronizer depth.
  a_sync_release: assert property (@(posedge clk) $rose(rst_n) |-> $past(arst_n, STAGES - 1))
    else `uvm_error("SVA_RST", "reset released before the synchronizer filled")
endmodule : cdc_reset_sync_sva


// ============================================================ pulse synchronizer
module cdc_pulse_sync_sva
  import uvm_pkg::*;
(
  input logic src_clk, src_rst_n, src_pulse, dst_clk, dst_rst_n, dst_pulse
);
  a_dst_single_cycle: assert property (@(posedge dst_clk) disable iff (!dst_rst_n)
    dst_pulse |=> !dst_pulse)
    else `uvm_error("SVA_PULSE", "destination pulse longer than one cycle")
  a_src_single_cycle: assert property (@(posedge src_clk) disable iff (!src_rst_n)
    src_pulse |=> !src_pulse)
    else `uvm_error("SVA_PULSE", "source pulse longer than one cycle (protocol violation)")
endmodule : cdc_pulse_sync_sva


// ============================================================ handshake
module cdc_handshake_sva
  import uvm_pkg::*;
#(parameter int unsigned WIDTH = 16) (
  input logic             src_clk, src_rst_n, req, ack_s, src_valid, src_ready,
  input logic [WIDTH-1:0] hold,
  input logic             dst_clk, dst_rst_n, dst_valid
);
  // Data crossing without synchronizers must be quasi-static: stable for
  // the whole time req is high (MCP / handshake formulation).
  a_hold_stable_while_req: assert property (@(posedge src_clk) disable iff (!src_rst_n)
    req && $past(req) |-> $stable(hold))
    else `uvm_error("SVA_HS", "handshake data changed while request outstanding")
  a_four_phase_req: assert property (@(posedge src_clk) disable iff (!src_rst_n)
    $fell(req) |-> ack_s)
    else `uvm_error("SVA_HS", "request dropped before acknowledge")
  a_no_accept_while_busy: assert property (@(posedge src_clk) disable iff (!src_rst_n)
    req |-> !src_ready)
    else `uvm_error("SVA_HS", "new request accepted while previous one outstanding")
  a_dst_valid_pulse: assert property (@(posedge dst_clk) disable iff (!dst_rst_n)
    dst_valid |=> !dst_valid)
    else `uvm_error("SVA_HS", "dst_valid longer than one cycle")
endmodule : cdc_handshake_sva
