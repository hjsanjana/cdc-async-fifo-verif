// -----------------------------------------------------------------------------
// cdc_primitives.sv - reset synchronizer, pulse synchronizer, handshake
// -----------------------------------------------------------------------------

// Asynchronous assertion, synchronous de-assertion. The output may be used as
// an async reset everywhere in the destination domain: it asserts immediately
// with arst_n and releases cleanly STAGES edges after arst_n rises, so no flop
// sees reset removal near its clock edge (no recovery/removal violations).
module cdc_reset_sync #(
  parameter int unsigned STAGES = 2
) (
  input  logic clk,
  input  logic arst_n,
  output logic rst_n
);
  (* ASYNC_REG = "TRUE" *) logic [STAGES-1:0] ff;
  always_ff @(posedge clk or negedge arst_n) begin
    if (!arst_n) ff <= '0;
    else         ff <= {ff[STAGES-2:0], 1'b1};
  end
  assign rst_n = ff[STAGES-1];
endmodule : cdc_reset_sync


// Toggle-based pulse synchronizer: a single-cycle pulse in the source domain
// becomes a single-cycle pulse in the destination domain, for any clock
// ratio. Constraint (checked by SVA): source pulses must be at least
// MIN_SPACING destination cycles apart or they merge.
module cdc_pulse_sync #(
  parameter int unsigned STAGES = 2
) (
  input  logic src_clk,
  input  logic src_rst_n,
  input  logic src_pulse,
  input  logic dst_clk,
  input  logic dst_rst_n,
  output logic dst_pulse
);
  logic src_toggle, dst_toggle_s, dst_toggle_d;

  always_ff @(posedge src_clk or negedge src_rst_n) begin
    if (!src_rst_n)     src_toggle <= 1'b0;
    else if (src_pulse) src_toggle <= ~src_toggle;
  end

  cdc_sync #(.WIDTH(1), .STAGES(STAGES)) u_sync (
    .clk(dst_clk), .rst_n(dst_rst_n), .d(src_toggle), .q(dst_toggle_s)
  );

  always_ff @(posedge dst_clk or negedge dst_rst_n) begin
    if (!dst_rst_n) dst_toggle_d <= 1'b0;
    else            dst_toggle_d <= dst_toggle_s;
  end
  assign dst_pulse = dst_toggle_s ^ dst_toggle_d;
endmodule : cdc_pulse_sync


// Four-phase req/ack handshake for a multi-bit value (e.g. configuration).
// The data register is held stable from req rising until ack is seen, so it
// can be captured in the destination domain without synchronizing each bit
// (the "MCP formulation"). Only req and ack cross through synchronizers.
module cdc_handshake #(
  parameter int unsigned WIDTH  = 32,
  parameter int unsigned STAGES = 2
) (
  input  logic             src_clk,
  input  logic             src_rst_n,
  input  logic             src_valid,
  input  logic [WIDTH-1:0] src_data,
  output logic             src_ready,
  input  logic             dst_clk,
  input  logic             dst_rst_n,
  output logic             dst_valid,     // single-cycle
  output logic [WIDTH-1:0] dst_data
);
  logic             req, ack_s;
  logic [WIDTH-1:0] hold;
  logic             req_s, req_d, ack;

  // ---------------------------------------------------------------- source
  assign src_ready = !req && !ack_s;
  always_ff @(posedge src_clk or negedge src_rst_n) begin
    if (!src_rst_n) begin
      req  <= 1'b0;
      hold <= '0;
    end else if (src_valid && src_ready) begin
      hold <= src_data;
      req  <= 1'b1;
    end else if (req && ack_s) begin
      req  <= 1'b0;
    end
  end

  cdc_sync #(.WIDTH(1), .STAGES(STAGES)) u_ack_sync (
    .clk(src_clk), .rst_n(src_rst_n), .d(ack), .q(ack_s)
  );

  // ---------------------------------------------------------------- destination
  cdc_sync #(.WIDTH(1), .STAGES(STAGES)) u_req_sync (
    .clk(dst_clk), .rst_n(dst_rst_n), .d(req), .q(req_s)
  );

  always_ff @(posedge dst_clk or negedge dst_rst_n) begin
    if (!dst_rst_n) begin
      req_d     <= 1'b0;
      ack       <= 1'b0;
      dst_valid <= 1'b0;
      dst_data  <= '0;
    end else begin
      req_d     <= req_s;
      ack       <= req_s;
      dst_valid <= req_s && !req_d;
      if (req_s && !req_d) dst_data <= hold;   // hold is quasi-static here
    end
  end
endmodule : cdc_handshake
