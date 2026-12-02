# -----------------------------------------------------------------------------
# CDC subsystem: async FIFO, handshake, pulse and reset synchronizers
#
#   make sim                                  build the UVM testbench
#   make run TEST=cdc_near_equal_test SEED=3 [META=30]
#   make regress                              all tests x seeds, with and without
#                                             metastability injection
#   make cdc-check                            structural CDC analysis (Yosys + Python)
#   make mtbf                                 synchronizer MTBF report
#   make bugs                                 mutation testing
#   make lint
# -----------------------------------------------------------------------------
SHELL     := /bin/bash
ROOT      := $(abspath .)
BUILD     ?= $(ROOT)/build
RTL_DIR   ?= $(ROOT)/rtl
VERILATOR ?= verilator
JOBS      ?= $(shell nproc)
UVM_HOME  ?= $(ROOT)/third_party/uvm

TEST ?= cdc_random_test
SEED ?= 1
META ?= 0
SEEDS ?= 4

RTL_SRCS = $(RTL_DIR)/cdc_sync.sv $(RTL_DIR)/cdc_primitives.sv $(RTL_DIR)/async_fifo.sv \
           $(RTL_DIR)/cdc_subsystem.sv
DV_SRCS  := dv/tb/cdc_ifs.sv dv/sva/cdc_sva.sv dv/tb/tb_top.sv
SIM      := $(BUILD)/obj/Vtb_top

VFLAGS := --binary --timing -j $(JOBS) --top-module tb_top -Mdir $(BUILD)/obj \
          --assert --coverage-user -O2 --timescale 1ns/1ps \
          -Wno-fatal -Wno-lint -Wno-style -Wno-SYMRSVDWORD -Wno-CONSTRAINTIGN \
          +define+UVM_NO_DPI +define+UVM_REPORT_DISABLE_FILE_LINE \
          +incdir+$(UVM_HOME)/src +incdir+$(ROOT)/dv/env +incdir+$(ROOT)/dv/tests

.PHONY: all sim run regress lint cdc-check mtbf bugs uvm clean

all: sim

uvm:
	@./scripts/fetch_uvm.sh $(UVM_HOME)

sim: $(SIM)

$(SIM): $(RTL_SRCS) $(DV_SRCS) $(wildcard dv/env/*.svh dv/tests/*.svh) | uvm
	@mkdir -p $(BUILD)
	$(VERILATOR) $(VFLAGS) $(UVM_HOME)/src/uvm_pkg.sv $(RTL_SRCS) $(DV_SRCS) -o Vtb_top \
	  > $(BUILD)/build.log 2>&1 || (tail -40 $(BUILD)/build.log; exit 1)
	@echo "built $(SIM)"

run: sim
	@mkdir -p $(BUILD)/runs
	$(SIM) +UVM_TESTNAME=$(TEST) +verilator+seed+$(SEED) +cdc_meta=$(META) \
	  +verilator+coverage+file+$(BUILD)/runs/$(TEST)_$(SEED)_m$(META).dat \
	  | tee $(BUILD)/runs/$(TEST)_$(SEED)_m$(META).log
	@grep -q "TEST PASSED" $(BUILD)/runs/$(TEST)_$(SEED)_m$(META).log

regress: sim
	@./scripts/regress.sh $(SIM) $(BUILD)/regress $(SEEDS)

lint:
	$(VERILATOR) --lint-only -Wall -Wno-DECLFILENAME -Wno-MULTITOP -DSYNTHESIS \
	  $(RTL_SRCS) --top-module cdc_subsystem

cdc-check:
	python3 tools/cdc_check.py --top cdc_subsystem --waivers tools/cdc_waivers.json $(RTL_SRCS)

mtbf:
	python3 tools/mtbf.py

bugs:
	python3 scripts/mutation_test.py

clean:
	rm -rf $(BUILD)
