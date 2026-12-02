// -----------------------------------------------------------------------------
// Tests: each one picks a clock relationship and a traffic profile.
// Clock periods are randomised per seed inside the test's ratio band, so a
// regression sweeps many phase relationships automatically.
// -----------------------------------------------------------------------------
class cdc_base_test extends uvm_test;
  `uvm_component_utils(cdc_base_test)

  cdc_env env;
  cdc_cfg cfg;

  function new(string name, uvm_component parent); super.new(name, parent); endfunction

  // ratio = period_b / period_a  (> 1: domain A is faster)
  virtual function void configure(cdc_cfg c);
    pick_clocks(c, 0.3, 3.5);
    c.jitter_pct = 3;
  endfunction

  function void pick_clocks(cdc_cfg c, real ratio_lo, real ratio_hi);
    real ratio;
    c.period_a = 4.0 + $urandom_range(0, 1600) / 100.0;                 // 4 - 20 ns
    ratio      = ratio_lo + ($urandom_range(0, 10000) / 10000.0) * (ratio_hi - ratio_lo);
    c.period_b = c.period_a * ratio;
    if (c.period_b < 2.0) c.period_b = 2.0;
  endfunction

  function void build_phase(uvm_phase phase);
    cfg = cdc_cfg::type_id::create("cfg");
    configure(cfg);
    cfg.apply_plusargs();
    uvm_config_db#(cdc_cfg)::set(this, "env", "cfg", cfg);
    env = cdc_env::type_id::create("env", this);
  endfunction

  function void end_of_elaboration_phase(uvm_phase phase);
    env.clk_vif.period_a   = cfg.period_a;
    env.clk_vif.period_b   = cfg.period_b;
    env.clk_vif.jitter_pct = cfg.jitter_pct;
    `uvm_info("CFG", cfg.convert2string(), UVM_NONE)
  endfunction

  task apply_reset(realtime len_ns);
    env.clk_vif.arst_n = 1'b0;
    env.sb.flush();
    #(len_ns);
    env.clk_vif.arst_n = 1'b1;
  endtask

  task run_phase(uvm_phase phase);
    realtime slow = (cfg.period_a > cfg.period_b) ? cfg.period_a : cfg.period_b;
    phase.raise_objection(this);
    apply_reset(5 * slow + 1.3);

    fork
      begin
        // Mid-traffic asynchronous resets at random times
        for (int i = 0; i < cfg.n_resets; i++) begin
          #(slow * $urandom_range(150, 600));
          `uvm_info("RESET", "asserting asynchronous reset during traffic", UVM_LOW)
          apply_reset(slow * $urandom_range(1, 6) + $urandom_range(0, 99) / 10.0);
        end
      end
      wait (env.a_drv.writes_done >= cfg.n_writes &&
            env.a_drv.cfg_done   >= cfg.n_cfg &&
            env.b_drv.events_sent >= cfg.n_events);
    join
    // Drain: end on a condition, not a fixed delay - wait until every FIFO
    // word, config transfer and event has been delivered (the reader is
    // throttled, so at extreme ratios this can take many slow cycles), with
    // a generous timeout so a real loss still fails the test.
    fork
      wait (env.sb.fifo_q.size() == 0 && env.sb.cfg_q.size() == 0 && env.sb.evt_in_flight == 0);
      #(slow * 3000);
    join_any
    disable fork;
    #(slow * 10);
    env.sb.check_drained();
    check_sticky_flags();
    phase.drop_objection(this);
  endtask

  function void check_sticky_flags();
    bit ovf = env.a_vif.overflow, unf = env.b_vif.underflow;
    // Flags are cleared by reset, so they are only checked for the last epoch
    if (cfg.n_resets == 0) begin
      if (ovf != (env.a_mon.write_attempts_when_full > 0))
        `uvm_error("FLAGS", $sformatf("overflow flag %0d but %0d write attempts while full",
                                      ovf, env.a_mon.write_attempts_when_full))
      if (unf != (env.b_mon.read_attempts_when_empty > 0))
        `uvm_error("FLAGS", $sformatf("underflow flag %0d but %0d read attempts while empty",
                                      unf, env.b_mon.read_attempts_when_empty))
    end
  endfunction

  function void report_phase(uvm_phase phase);
    uvm_report_server rs = uvm_report_server::get_server();
    int errors = rs.get_severity_count(UVM_ERROR) + rs.get_severity_count(UVM_FATAL);
    if (errors == 0) `uvm_info("TEST", "*** TEST PASSED ***", UVM_NONE)
    else             `uvm_info("TEST", $sformatf("*** TEST FAILED *** (%0d errors)", errors), UVM_NONE)
  endfunction
endclass : cdc_base_test


// Any ratio, moderate traffic
class cdc_random_test extends cdc_base_test;
  `uvm_component_utils(cdc_random_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
endclass

// Writer much faster than reader: FIFO lives at "full"
class cdc_fast_to_slow_test extends cdc_base_test;
  `uvm_component_utils(cdc_fast_to_slow_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  virtual function void configure(cdc_cfg c);
    pick_clocks(c, 2.5, 6.0);
    c.wr_pct = 90; c.rd_pct = 60;
  endfunction
endclass

// Reader much faster than writer: FIFO lives at "empty"
class cdc_slow_to_fast_test extends cdc_base_test;
  `uvm_component_utils(cdc_slow_to_fast_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  virtual function void configure(cdc_cfg c);
    pick_clocks(c, 0.15, 0.4);
    c.wr_pct = 60; c.rd_pct = 95;
  endfunction
endclass

// Nearly equal frequencies with jitter: the phase drifts slowly through
// every alignment, the classic case where edges land on top of each other
class cdc_near_equal_test extends cdc_base_test;
  `uvm_component_utils(cdc_near_equal_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  virtual function void configure(cdc_cfg c);
    pick_clocks(c, 0.97, 1.03);
    c.jitter_pct = 5;
  endfunction
endclass

// Deliberate writes into a full FIFO and reads from an empty one
class cdc_overflow_test extends cdc_base_test;
  `uvm_component_utils(cdc_overflow_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  virtual function void configure(cdc_cfg c);
    super.configure(c);
    c.wr_when_full_pct  = 30;
    c.rd_when_empty_pct = 30;
  endfunction
endclass

// Asynchronous resets in the middle of traffic
class cdc_reset_test extends cdc_base_test;
  `uvm_component_utils(cdc_reset_test)
  function new(string name, uvm_component parent); super.new(name, parent); endfunction
  virtual function void configure(cdc_cfg c);
    super.configure(c);
    c.n_resets = 4;
    c.n_writes = 3000;
  endfunction
endclass
