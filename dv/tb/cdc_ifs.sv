// -----------------------------------------------------------------------------
// cdc_ifs.sv - clock/reset generator and per-domain interfaces
// -----------------------------------------------------------------------------

// Two free-running clocks with programmable period and cycle-to-cycle jitter.
// Periods are set by the test (randomised per seed), so every regression run
// exercises a different phase relationship between the domains.
interface cdc_clk_if;
  logic    clk_a = 1'b0;
  logic    clk_b = 1'b0;
  logic    arst_n = 1'b0;
  realtime period_a = 10.0;     // ns
  realtime period_b = 13.7;     // ns
  int      jitter_pct = 0;      // +/- % of half period, per half cycle

  function automatic realtime half(realtime p);
    realtime h = p / 2.0;
    if (jitter_pct != 0)
      h = h * (1.0 + (real'($urandom_range(2 * jitter_pct * 10)) / 10.0 - jitter_pct) / 100.0);
    return h;
  endfunction

  initial begin
    #0.37;                                // arbitrary initial phase offset
    forever begin
      #(half(period_a)) clk_a = ~clk_a;
    end
  end
  initial begin
    #1.13;
    forever begin
      #(half(period_b)) clk_b = ~clk_b;
    end
  end
endinterface : cdc_clk_if


// Producer side (clk_a): stream writes, configuration requests, event receipt
interface cdc_a_if (input logic clk);
  logic        rst_n;
  logic        wr_en;
  logic [31:0] wr_data;
  logic        full;
  logic [4:0]  level;
  logic        overflow;
  logic        cfg_valid;
  logic [15:0] cfg_data;
  logic        cfg_ready;
  logic        evt;

  clocking cb @(posedge clk);
    default input #1step output #0.1;
    input  rst_n, full, level, overflow, cfg_ready, evt;
    output wr_en, wr_data, cfg_valid, cfg_data;
  endclocking

  clocking mon @(posedge clk);
    default input #1step;
    input rst_n, wr_en, wr_data, full, level, overflow, cfg_valid, cfg_data, cfg_ready, evt;
  endclocking
endinterface : cdc_a_if


// Consumer side (clk_b): stream reads, configuration receipt, event source
interface cdc_b_if (input logic clk);
  logic        rst_n;
  logic        rd_en;
  logic [31:0] rd_data;
  logic        empty;
  logic [4:0]  level;
  logic        underflow;
  logic        cfg_valid;
  logic [15:0] cfg_data;
  logic        evt;

  clocking cb @(posedge clk);
    default input #1step output #0.1;
    input  rst_n, rd_data, empty, level, underflow, cfg_valid, cfg_data;
    output rd_en, evt;
  endclocking

  clocking mon @(posedge clk);
    default input #1step;
    input rst_n, rd_en, rd_data, empty, level, underflow, cfg_valid, cfg_data, evt;
  endclocking
endinterface : cdc_b_if
