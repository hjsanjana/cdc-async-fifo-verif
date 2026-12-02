// -----------------------------------------------------------------------------
// cdc_sync.sv - N-flop bit synchronizer with optional metastability injection
//
// Synthesis: STAGES back-to-back flops, marked (* ASYNC_REG *) so the tools
// keep them adjacent and treat the first stage as a CDC capture flop.
//
// Simulation: an RTL simulator samples a changing input cleanly, which hides
// every bug that depends on *when* a crossing signal is resolved. With
// +cdc_meta=<pct>, a bit whose input changed inside the "aperture" just
// before a destination edge (default 25% of the destination period, set with
// +cdc_meta_aperture=<pct>) resolves to its OLD value for one extra cycle
// with probability <pct>. Each bit decides independently, so a multi-bit bus
// in which several bits change at once can be captured in a mixed old/new
// state that never existed in the source domain. A Gray-coded bus changes one
// bit per source edge and is therefore always captured as either the old or
// the new value - which is the whole point of Gray-coding FIFO pointers.
// -----------------------------------------------------------------------------
module cdc_sync #(
  parameter int unsigned WIDTH  = 1,
  parameter int unsigned STAGES = 2
) (
  input  logic             clk,      // destination clock
  input  logic             rst_n,    // destination-domain reset
  input  logic [WIDTH-1:0] d,        // asynchronous input
  output logic [WIDTH-1:0] q
);
  (* ASYNC_REG = "TRUE" *) logic [WIDTH-1:0] s0;
`ifndef SYNTHESIS
  int unsigned meta_pct, aperture_pct;
  int unsigned late [WIDTH];              // injected metastability events per bit
  realtime     last_edge, period;
  final if (meta_pct != 0) begin
    int unsigned n = 0;
    for (int b = 0; b < WIDTH; b++) n += late[b];
    $display("[cdc_meta] %m: %0d late resolutions injected", n);
  end
  initial begin
    if (!$value$plusargs("cdc_meta=%d", meta_pct))              meta_pct = 0;
    if (!$value$plusargs("cdc_meta_aperture=%d", aperture_pct)) aperture_pct = 25;
  end
  always @(posedge clk) begin
    period    = $realtime - last_edge;
    last_edge = $realtime;
  end

  // Time of the most recent change of each input bit
  realtime          t_change [WIDTH];
  logic [WIDTH-1:0] d_seen;
  always @(d) begin
    for (int b = 0; b < WIDTH; b++)
      if (d[b] !== d_seen[b]) t_change[b] = $realtime;
    d_seen = d;
  end
`endif

  for (genvar b = 0; b < WIDTH; b++) begin : g_bit
    always_ff @(posedge clk or negedge rst_n) begin
      if (!rst_n) begin
        s0[b] <= 1'b0;
      end else begin
`ifndef SYNTHESIS
        if (meta_pct != 0 && t_change[b] != 0 &&
            ($realtime - t_change[b]) * 100.0 < period * aperture_pct &&
            $urandom_range(99) < meta_pct)
        begin
          s0[b] <= s0[b];                 // resolves late: one more cycle of the old value
          late[b] <= late[b] + 1;
        end
        else
`endif
          s0[b] <= d[b];
      end
    end
  end

  // Remaining stages (STAGES == 1 is legal to elaborate so the structural
  // checker can demonstrate the SHORT_SYNC rule, but it is never used)
  if (STAGES == 1) begin : g_single
    assign q = s0;
  end else begin : g_chain
    (* ASYNC_REG = "TRUE" *) logic [WIDTH-1:0] sn [STAGES-1];
    always_ff @(posedge clk or negedge rst_n) begin
      if (!rst_n) begin
        for (int s = 0; s < STAGES - 1; s++) sn[s] <= '0;
      end else begin
        sn[0] <= s0;
        for (int s = 1; s < STAGES - 1; s++) sn[s] <= sn[s-1];
      end
    end
    assign q = sn[STAGES-2];
  end
endmodule : cdc_sync
