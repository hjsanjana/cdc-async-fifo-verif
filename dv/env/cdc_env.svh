// -----------------------------------------------------------------------------
// CDC verification environment: one agent per clock domain, a cross-domain
// scoreboard, latency/occupancy coverage and a reset injector.
// -----------------------------------------------------------------------------

class cdc_cfg extends uvm_object;
  `uvm_object_utils(cdc_cfg)

  // clocks
  real         period_a      = 10.0;
  real         period_b      = 13.7;
  int unsigned jitter_pct    = 0;
  // traffic
  int unsigned n_writes      = 2000;
  int unsigned wr_pct        = 70;   // probability of a write attempt per cycle
  int unsigned rd_pct        = 70;
  int unsigned wr_when_full_pct = 0; // ignore 'full' on some attempts
  int unsigned rd_when_empty_pct = 0;
  int unsigned burst_max     = 12;   // writer/reader alternate bursts and idles
  int unsigned n_cfg         = 40;   // handshake transfers
  int unsigned n_events      = 40;   // pulse-sync events
  int unsigned evt_min_gap   = 0;    // 0 = derived from the clock ratio
  // reset injection
  int unsigned n_resets      = 0;

  function new(string name = "cdc_cfg");
    super.new(name);
  endfunction

  function void apply_plusargs();
    void'($value$plusargs("period_a=%f", period_a));
    void'($value$plusargs("period_b=%f", period_b));
    void'($value$plusargs("jitter_pct=%d", jitter_pct));
    void'($value$plusargs("n_writes=%d", n_writes));
    void'($value$plusargs("wr_pct=%d", wr_pct));
    void'($value$plusargs("rd_pct=%d", rd_pct));
    void'($value$plusargs("n_resets=%d", n_resets));
  endfunction

  function string convert2string();
    return $sformatf("clk_a %.2f ns (%.0f MHz), clk_b %.2f ns (%.0f MHz), ratio a:b = %.2f, jitter %0d%%, writes %0d, resets %0d",
                     period_a, 1000.0 / period_a, period_b, 1000.0 / period_b, period_b / period_a,
                     jitter_pct, n_writes, n_resets);
  endfunction
endclass : cdc_cfg


// -----------------------------------------------------------------------------
// Transactions
// -----------------------------------------------------------------------------
class cdc_item extends uvm_sequence_item;
  `uvm_object_utils(cdc_item)
  typedef enum { WR, RD, CFG_TX, CFG_RX, EVT_TX, EVT_RX, RESET } kind_e;
  kind_e       kind;
  bit [31:0]   data;
  realtime     t;
  function new(string name = "cdc_item"); super.new(name); endfunction
endclass


// -----------------------------------------------------------------------------
// Domain A driver: stream writes + configuration requests
// -----------------------------------------------------------------------------
class cdc_a_driver extends uvm_component;
  `uvm_component_utils(cdc_a_driver)
  virtual cdc_a_if vif;
  cdc_cfg          cfg;
  int unsigned     writes_done, cfg_done;
  bit [31:0]       next_word;

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  task run_phase(uvm_phase phase);
    vif.cb.wr_en     <= 0;
    vif.cb.cfg_valid <= 0;
    fork
      drive_stream();
      drive_cfg();
    join
  endtask

  // The DUT ignores winc while full, so the driver mirrors the producer of a
  // real system: it tracks acceptance exactly (write seen at an edge with
  // full low) and, unless deliberately forcing a write into a full FIFO,
  // only writes when the post-edge level guarantees space.
  task drive_stream();
    int unsigned burst = 0, idle = 0;
    forever begin
      bit accepted, space, force_write;
      @(vif.cb);
      accepted = (vif.wr_en === 1'b1) && !vif.cb.full && vif.cb.rst_n;
      if (accepted) begin
        next_word = next_word * 1103515245 + 12345;
        writes_done++;
      end
      if (!vif.cb.rst_n || writes_done >= cfg.n_writes) begin vif.cb.wr_en <= 0; continue; end
      if (burst == 0 && idle == 0) begin
        if ($urandom_range(99) < cfg.wr_pct) burst = $urandom_range(1, cfg.burst_max);
        else                                 idle  = $urandom_range(1, cfg.burst_max);
      end
      space       = (vif.cb.level + (accepted ? 1 : 0)) < 16;
      force_write = $urandom_range(99) < cfg.wr_when_full_pct;
      if (burst > 0) begin
        burst--;
        vif.cb.wr_en   <= space || force_write;
        vif.cb.wr_data <= next_word;
      end else begin
        idle--;
        vif.cb.wr_en <= 0;
      end
    end
  endtask

  task drive_cfg();
    forever begin
      @(vif.cb);
      if (!vif.cb.rst_n || cfg_done >= cfg.n_cfg) begin vif.cb.cfg_valid <= 0; continue; end
      if (vif.cfg_valid === 1'b1 && vif.cb.cfg_ready) begin
        // accepted on this edge
        cfg_done++;
        vif.cb.cfg_valid <= 0;
        continue;
      end
      if (vif.cfg_valid !== 1'b1 && $urandom_range(99) < 20) begin
        vif.cb.cfg_valid <= 1;
        vif.cb.cfg_data  <= $urandom;
      end
    end
  endtask
endclass : cdc_a_driver


// -----------------------------------------------------------------------------
// Domain B driver: stream reads (random throttling) + event pulses
// -----------------------------------------------------------------------------
class cdc_b_driver extends uvm_component;
  `uvm_component_utils(cdc_b_driver)
  virtual cdc_b_if vif;
  cdc_cfg          cfg;
  int unsigned     events_sent;
  int unsigned     evt_gap;

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  task run_phase(uvm_phase phase);
    vif.cb.rd_en <= 0;
    vif.cb.evt   <= 0;
    // A toggle synchronizer needs source pulses spaced by more than
    // (sync stages + 1) destination periods, expressed in source cycles.
    evt_gap = cfg.evt_min_gap ? cfg.evt_min_gap
                              : $rtoi(4.0 * cfg.period_a / cfg.period_b) + 2;
    fork
      drive_reads();
      drive_events();
    join
  endtask

  task drive_reads();
    int unsigned burst = 0, idle = 0;
    forever begin
      bit popped, avail;
      @(vif.cb);
      if (!vif.cb.rst_n) begin vif.cb.rd_en <= 0; continue; end
      popped = (vif.rd_en === 1'b1) && !vif.cb.empty;
      avail  = (int'(vif.cb.level) - (popped ? 1 : 0)) > 0;
      if (burst == 0 && idle == 0) begin
        if ($urandom_range(99) < cfg.rd_pct) burst = $urandom_range(1, cfg.burst_max);
        else                                 idle  = $urandom_range(1, cfg.burst_max);
      end
      if (burst > 0) begin
        burst--;
        vif.cb.rd_en <= avail || ($urandom_range(99) < cfg.rd_when_empty_pct);
      end else begin
        idle--;
        vif.cb.rd_en <= 0;
      end
    end
  endtask

  task drive_events();
    int unsigned gap = 0;
    forever begin
      @(vif.cb);
      vif.cb.evt <= 0;
      if (!vif.cb.rst_n) begin gap = evt_gap; continue; end
      if (gap > 0) begin gap--; continue; end
      if (events_sent < cfg.n_events && $urandom_range(99) < 10) begin
        vif.cb.evt <= 1;
        events_sent++;
        gap = evt_gap + $urandom_range(0, 3);
      end
    end
  endtask
endclass : cdc_b_driver


// -----------------------------------------------------------------------------
// Monitors
// -----------------------------------------------------------------------------
class cdc_a_monitor extends uvm_monitor;
  `uvm_component_utils(cdc_a_monitor)
  virtual cdc_a_if vif;
  uvm_analysis_port #(cdc_item) ap;
  int unsigned write_attempts_when_full;
  function new(string name, uvm_component parent); super.new(name, parent); ap = new("ap", this); endfunction

  task run_phase(uvm_phase phase);
    forever begin
      @(vif.mon);
      if (!vif.mon.rst_n) continue;
      if (vif.mon.wr_en && !vif.mon.full) emit(cdc_item::WR, vif.mon.wr_data);
      if (vif.mon.wr_en &&  vif.mon.full) write_attempts_when_full++;
      if (vif.mon.cfg_valid && vif.mon.cfg_ready) emit(cdc_item::CFG_TX, vif.mon.cfg_data);
      if (vif.mon.evt) emit(cdc_item::EVT_RX, 0);
    end
  endtask

  function void emit(cdc_item::kind_e k, bit [31:0] d);
    cdc_item it = new("it");
    it.kind = k; it.data = d; it.t = $realtime;
    ap.write(it);
  endfunction
endclass : cdc_a_monitor


class cdc_b_monitor extends uvm_monitor;
  `uvm_component_utils(cdc_b_monitor)
  virtual cdc_b_if vif;
  uvm_analysis_port #(cdc_item) ap;
  int unsigned read_attempts_when_empty;
  function new(string name, uvm_component parent); super.new(name, parent); ap = new("ap", this); endfunction

  task run_phase(uvm_phase phase);
    forever begin
      @(vif.mon);
      if (!vif.mon.rst_n) continue;
      if (vif.mon.rd_en && !vif.mon.empty) emit(cdc_item::RD, vif.mon.rd_data);
      if (vif.mon.rd_en &&  vif.mon.empty) read_attempts_when_empty++;
      if (vif.mon.cfg_valid) emit(cdc_item::CFG_RX, vif.mon.cfg_data);
      if (vif.mon.evt) emit(cdc_item::EVT_TX, 0);
    end
  endtask

  function void emit(cdc_item::kind_e k, bit [31:0] d);
    cdc_item it = new("it");
    it.kind = k; it.data = d; it.t = $realtime;
    ap.write(it);
  endfunction
endclass : cdc_b_monitor


// -----------------------------------------------------------------------------
// Scoreboard: in-order, lossless, duplicate-free delivery for every crossing.
// A reset (signalled by the test) discards everything in flight.
// -----------------------------------------------------------------------------
`uvm_analysis_imp_decl(_a)
`uvm_analysis_imp_decl(_b)

class cdc_scoreboard extends uvm_component;
  `uvm_component_utils(cdc_scoreboard)

  uvm_analysis_imp_a #(cdc_item, cdc_scoreboard) a_imp;
  uvm_analysis_imp_b #(cdc_item, cdc_scoreboard) b_imp;

  bit [31:0]   fifo_q[$];
  realtime     fifo_t[$];
  bit [31:0]   cfg_q[$];
  int          evt_in_flight;
  int unsigned n_data, n_cfg, n_evt, n_err, max_occupancy;
  realtime     max_latency;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    a_imp = new("a_imp", this);
    b_imp = new("b_imp", this);
  endfunction

  function void flush();
    fifo_q.delete(); fifo_t.delete(); cfg_q.delete(); evt_in_flight = 0;
  endfunction

  function void write_a(cdc_item it);
    case (it.kind)
      cdc_item::WR: begin
        fifo_q.push_back(it.data); fifo_t.push_back(it.t);
        if (fifo_q.size() > max_occupancy) max_occupancy = fifo_q.size();
        if (fifo_q.size() > 16)
          error($sformatf("FIFO accepted a write with %0d entries outstanding (depth 16)", fifo_q.size() - 1));
      end
      cdc_item::CFG_TX: cfg_q.push_back(it.data);
      cdc_item::EVT_RX: begin
        if (evt_in_flight == 0) error("event delivered to domain A that was never sent");
        else evt_in_flight--;
        n_evt++;
      end
      default: ;
    endcase
  endfunction

  function void write_b(cdc_item it);
    case (it.kind)
      cdc_item::RD: begin
        if (fifo_q.size() == 0) begin
          error($sformatf("read data %08h but the FIFO model is empty (underflow / duplicate)", it.data));
        end else begin
          bit [31:0] exp_v = fifo_q.pop_front();
          realtime   t0    = fifo_t.pop_front();
          if (it.t - t0 > max_latency) max_latency = it.t - t0;
          if (exp_v != it.data)
            error($sformatf("FIFO data mismatch: expected %08h got %08h (entry #%0d)", exp_v, it.data, n_data));
          n_data++;
        end
      end
      cdc_item::CFG_RX: begin
        if (cfg_q.size() == 0) error("config received that was never sent");
        else begin
          bit [31:0] exp_v = cfg_q.pop_front();
          if (exp_v[15:0] != it.data[15:0])
            error($sformatf("config mismatch: expected %04h got %04h", exp_v[15:0], it.data[15:0]));
          n_cfg++;
        end
      end
      cdc_item::EVT_TX: evt_in_flight++;
      default: ;
    endcase
  endfunction

  function void error(string msg);
    n_err++;
    `uvm_error("CDC_SB", msg)
  endfunction

  function void check_drained();
    if (fifo_q.size() != 0) error($sformatf("%0d FIFO entries never delivered", fifo_q.size()));
    if (cfg_q.size()  != 0) error($sformatf("%0d config transfers never delivered", cfg_q.size()));
    if (evt_in_flight != 0) error($sformatf("%0d events lost in the pulse synchronizer", evt_in_flight));
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("CDC_SB", $sformatf("delivered %0d FIFO words, %0d config words, %0d events; max occupancy %0d, max write->read latency %.1f ns; %0d errors",
                                  n_data, n_cfg, n_evt, max_occupancy, max_latency, n_err), UVM_NONE)
  endfunction
endclass : cdc_scoreboard


// -----------------------------------------------------------------------------
// Coverage: occupancy, boundary interactions, clock ratio, latency
// -----------------------------------------------------------------------------
class cdc_coverage extends uvm_component;
  `uvm_component_utils(cdc_coverage)
  virtual cdc_a_if a_vif;
  virtual cdc_b_if b_vif;
  cdc_cfg          cfg;

  int unsigned rlevel, wlevel;
  bit          rd_en, empty, wr_en, full;
  int          ratio_bin;   // 0: A >=3x faster ... 4: B >=3x faster

  covergroup cg_read_side;
    option.per_instance = 1;
    cp_level: coverpoint rlevel { bins empty = {0}; bins one = {1}; bins low = {[2:5]};
                                  bins mid = {[6:10]}; bins high = {[11:15]}; bins full = {16}; }
    cp_rd_empty: coverpoint (rd_en && empty) { bins attempt = {1}; }
    x_level_rd: cross cp_level, rd_en;
  endgroup

  covergroup cg_write_side;
    option.per_instance = 1;
    cp_level: coverpoint wlevel { bins empty = {0}; bins low = {[1:5]}; bins mid = {[6:10]};
                                  bins high = {[11:15]}; bins full = {16}; }
    cp_wr_full: coverpoint (wr_en && full) { bins attempt = {1}; }
    x_level_wr: cross cp_level, wr_en;
  endgroup

  covergroup cg_clocks;
    option.per_instance = 1;
    cp_ratio: coverpoint ratio_bin { bins a_much_faster = {0}; bins a_faster = {1};
                                     bins near_equal = {2}; bins b_faster = {3}; bins b_much_faster = {4}; }
  endgroup

  function new(string name, uvm_component parent);
    super.new(name, parent);
    cg_read_side  = new();
    cg_write_side = new();
    cg_clocks     = new();
  endfunction

  task run_phase(uvm_phase phase);
    real r = cfg.period_b / cfg.period_a;
    ratio_bin = (r >= 3.0) ? 0 : (r > 1.2) ? 1 : (r >= 0.833) ? 2 : (r > 0.334) ? 3 : 4;
    cg_clocks.sample();
    fork
      forever begin
        @(b_vif.mon);
        if (!b_vif.mon.rst_n) continue;
        rlevel = b_vif.mon.level; rd_en = b_vif.mon.rd_en; empty = b_vif.mon.empty;
        cg_read_side.sample();
      end
      forever begin
        @(a_vif.mon);
        if (!a_vif.mon.rst_n) continue;
        wlevel = a_vif.mon.level; wr_en = a_vif.mon.wr_en; full = a_vif.mon.full;
        cg_write_side.sample();
      end
    join
  endtask

  function void report_phase(uvm_phase phase);
    `uvm_info("COVERAGE", $sformatf("read side %.1f%%, write side %.1f%%, clock ratio %.1f%%",
                                    cg_read_side.get_coverage(), cg_write_side.get_coverage(),
                                    cg_clocks.get_coverage()), UVM_NONE)
  endfunction
endclass : cdc_coverage


// -----------------------------------------------------------------------------
// Environment
// -----------------------------------------------------------------------------
class cdc_env extends uvm_env;
  `uvm_component_utils(cdc_env)
  cdc_cfg        cfg;
  cdc_a_driver   a_drv;
  cdc_b_driver   b_drv;
  cdc_a_monitor  a_mon;
  cdc_b_monitor  b_mon;
  cdc_scoreboard sb;
  cdc_coverage   cov;
  virtual cdc_a_if   a_vif;
  virtual cdc_b_if   b_vif;
  virtual cdc_clk_if clk_vif;

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  function void build_phase(uvm_phase phase);
    if (!uvm_config_db#(cdc_cfg)::get(this, "", "cfg", cfg)) `uvm_fatal("CFG", "no cfg")
    if (!uvm_config_db#(virtual cdc_a_if)::get(this, "", "a_vif", a_vif)) `uvm_fatal("VIF", "no a_vif")
    if (!uvm_config_db#(virtual cdc_b_if)::get(this, "", "b_vif", b_vif)) `uvm_fatal("VIF", "no b_vif")
    if (!uvm_config_db#(virtual cdc_clk_if)::get(this, "", "clk_vif", clk_vif)) `uvm_fatal("VIF", "no clk_vif")
    a_drv = cdc_a_driver  ::type_id::create("a_drv", this);
    b_drv = cdc_b_driver  ::type_id::create("b_drv", this);
    a_mon = cdc_a_monitor ::type_id::create("a_mon", this);
    b_mon = cdc_b_monitor ::type_id::create("b_mon", this);
    sb    = cdc_scoreboard::type_id::create("sb",    this);
    cov   = cdc_coverage  ::type_id::create("cov",   this);
    a_drv.vif = a_vif; a_drv.cfg = cfg;
    b_drv.vif = b_vif; b_drv.cfg = cfg;
    a_mon.vif = a_vif; b_mon.vif = b_vif;
    cov.a_vif = a_vif; cov.b_vif = b_vif; cov.cfg = cfg;
  endfunction

  function void connect_phase(uvm_phase phase);
    a_mon.ap.connect(sb.a_imp);
    b_mon.ap.connect(sb.b_imp);
  endfunction
endclass : cdc_env
