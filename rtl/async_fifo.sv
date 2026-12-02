// -----------------------------------------------------------------------------
// async_fifo.sv - dual-clock FIFO with Gray-coded pointer synchronization
//
//   * Pointers are ADDR_W+1 bits: the extra MSB distinguishes full from empty
//   * Each pointer crosses domains as Gray code through a cdc_sync, so a
//     capture during a transition sees either the old or the new pointer,
//     never a mixture (at most ONE bit changes per source clock)
//   * Full/empty are computed against the *synchronized* (stale) remote
//     pointer, which makes them pessimistic but never wrong: full may stay
//     asserted a few cycles after a read, empty a few cycles after a write
//   * Writes when full / reads when empty are ignored and flagged with sticky
//     overflow / underflow bits for the system to report
//   * First-word-fall-through read port: rdata is valid whenever !rempty
// -----------------------------------------------------------------------------
module async_fifo #(
  parameter int unsigned DATA_W      = 32,
  parameter int unsigned ADDR_W      = 4,      // depth = 2**ADDR_W, ADDR_W >= 2
  parameter int unsigned SYNC_STAGES = 2
) (
  // write domain
  input  logic              wclk,
  input  logic              wrst_n,
  input  logic              winc,
  input  logic [DATA_W-1:0] wdata,
  output logic              wfull,
  output logic [ADDR_W:0]   wlevel,        // conservative fill level (write view)
  output logic              woverflow,     // sticky: write attempted while full
  // read domain
  input  logic              rclk,
  input  logic              rrst_n,
  input  logic              rinc,
  output logic [DATA_W-1:0] rdata,
  output logic              rempty,
  output logic [ADDR_W:0]   rlevel,        // conservative fill level (read view)
  output logic              runderflow     // sticky: read attempted while empty
);
  localparam int unsigned DEPTH = 1 << ADDR_W;

  // (written in Verilog-2001 function style so open-source synthesis
  //  front-ends used by tools/cdc_check.py accept it)
  function automatic logic [ADDR_W:0] bin2gray(input logic [ADDR_W:0] b);
    bin2gray = b ^ (b >> 1);
  endfunction

  function automatic logic [ADDR_W:0] gray2bin(input logic [ADDR_W:0] g);
    integer i;
    gray2bin[ADDR_W] = g[ADDR_W];
    for (i = ADDR_W - 1; i >= 0; i = i - 1) gray2bin[i] = gray2bin[i+1] ^ g[i];
  endfunction

  logic [DATA_W-1:0] mem [DEPTH];

  // ------------------------------------------------------------------ write
  logic [ADDR_W:0] wbin, wgray, wbin_nxt, wgray_nxt, rgray_sync;
  logic            wpush;

  assign wpush     = winc && !wfull;
  assign wbin_nxt  = wbin + {{ADDR_W{1'b0}}, wpush};
  assign wgray_nxt = bin2gray(wbin_nxt);

  always_ff @(posedge wclk or negedge wrst_n) begin
    if (!wrst_n) begin
      wbin      <= '0;
      wgray     <= '0;
      wfull     <= 1'b0;
      woverflow <= 1'b0;
    end else begin
      wbin  <= wbin_nxt;
      wgray <= wgray_nxt;
      // Full: next write pointer equals read pointer with the two MSBs inverted
      wfull <= (wgray_nxt == {~rgray_sync[ADDR_W:ADDR_W-1], rgray_sync[ADDR_W-2:0]});
      if (winc && wfull) woverflow <= 1'b1;
    end
  end

  always_ff @(posedge wclk) begin
    if (wpush) mem[wbin[ADDR_W-1:0]] <= wdata;
  end

  assign wlevel = wbin - gray2bin(rgray_sync);

  // ------------------------------------------------------------------ read
  logic [ADDR_W:0] rbin, rgray, rbin_nxt, rgray_nxt, wgray_sync;
  logic            rpop;

  assign rpop      = rinc && !rempty;
  assign rbin_nxt  = rbin + {{ADDR_W{1'b0}}, rpop};
  assign rgray_nxt = bin2gray(rbin_nxt);

  always_ff @(posedge rclk or negedge rrst_n) begin
    if (!rrst_n) begin
      rbin       <= '0;
      rgray      <= '0;
      rempty     <= 1'b1;
      runderflow <= 1'b0;
    end else begin
      rbin   <= rbin_nxt;
      rgray  <= rgray_nxt;
      rempty <= (rgray_nxt == wgray_sync);
      if (rinc && rempty) runderflow <= 1'b1;
    end
  end

  assign rdata  = mem[rbin[ADDR_W-1:0]];
  assign rlevel = gray2bin(wgray_sync) - rbin;

  // ------------------------------------------------------------------ crossings
  cdc_sync #(.WIDTH(ADDR_W + 1), .STAGES(SYNC_STAGES)) u_sync_r2w (
    .clk(wclk), .rst_n(wrst_n), .d(rgray), .q(rgray_sync)
  );
  cdc_sync #(.WIDTH(ADDR_W + 1), .STAGES(SYNC_STAGES)) u_sync_w2r (
    .clk(rclk), .rst_n(rrst_n), .d(wgray), .q(wgray_sync)
  );
endmodule : async_fifo
