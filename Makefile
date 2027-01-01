# Tile (NI + traffic generator + sink) -- build & simulation
# Works with Questa (vlog/vsim) and Verilator >= 5.0, on Windows (cmd) and Linux.
# Needs GNU Make >= 4.2.  `make help` lists targets.

RTL := rtl/pkg/packet_pkg.sv \
	   rtl/traffic/traffic_pkg.sv \
	   rtl/ni/network_interface.sv \
	   rtl/traffic/traffic.sv
TB  := tb/traffic/tb_traffic.sv
TOP := tb_traffic

ROUTER_RTL := rtl/pkg/packet_pkg.sv \
	   rtl/common/noc_fifo.sv \
	   rtl/common/rr_arbiter.sv \
	   rtl/router/router_pkg.sv \
	   rtl/router/router.sv
ROUTER_TB  := tb/router/tb_router.sv

VERILATOR ?= verilator
VFLAGS    := --binary --timing --assert --timescale 1ns/1ps -Wno-fatal -j 0

# Verilator cannot build in a path that contains spaces, so build elsewhere then.
ifeq ($(words $(CURDIR)),1)
VBUILD ?= ./obj_dir
else
VBUILD ?= /tmp/noc_obj_dir_$(USER)
endif

.PHONY: help lint verilator questa questa-gui check-questa check-verilator \
        lint-router questa-router verilator-router check-router check-verilator-router clean

help:
	@echo make lint        - Verilator lint of the RTL
	@echo make verilator   - build and run testbench with Verilator
	@echo make questa      - build and run testbench with Questa, batch mode
	@echo make lint-router - Verilator lint of the router
	@echo make verilator-router - build and run the router testbench with Verilator
	@echo make questa-router - build and run the router testbench with Questa
	@echo make questa-gui  - Questa GUI with waveforms
	@echo make clean

lint:
	$(VERILATOR) --lint-only -Wall -Wno-fatal $(RTL) --top-module traffic_tile

lint-router:
	$(VERILATOR) --lint-only -Wall -Wno-fatal $(ROUTER_RTL) --top-module router

questa:
	vlib work
	vlog -sv -work work $(RTL) $(TB)
	vsim -l questa.log -c work.$(TOP) -do "run -all; quit -f"
	$(MAKE) --no-print-directory check-questa

check-questa:
	@$(if $(findstring TB_TRAFFIC PASS,$(file <questa.log)),echo ==== TEST PASSED ====,echo ==== TEST FAILED ==== && exit 1)

questa-router:
	vlib work
	vlog -sv -work work $(ROUTER_RTL) $(ROUTER_TB)
	vsim -l questa_router.log -c work.tb_router -do "run -all; quit -f"
	$(MAKE) --no-print-directory check-router

check-router:
	@$(if $(findstring TB_ROUTER PASS,$(file <questa_router.log)),echo ==== TEST PASSED ====,echo ==== TEST FAILED ==== && exit 1)

verilator-router:
	$(VERILATOR) $(VFLAGS) $(ROUTER_RTL) $(ROUTER_TB) --top-module tb_router -Mdir $(VBUILD)_router -o sim
	$(VBUILD)_router/sim > verilator_router.log
	$(MAKE) --no-print-directory check-verilator-router

check-verilator-router:
	@$(if $(findstring TB_ROUTER PASS,$(file <verilator_router.log)),echo ==== TEST PASSED ====,echo ==== TEST FAILED ==== && exit 1)

verilator:
	$(VERILATOR) $(VFLAGS) $(RTL) $(TB) --top-module $(TOP) -Mdir $(VBUILD) -o sim
	$(VBUILD)/sim > verilator.log
	$(MAKE) --no-print-directory check-verilator

check-verilator:
	@$(if $(findstring TB_TRAFFIC PASS,$(file <verilator.log)),echo ==== TEST PASSED ====,echo ==== TEST FAILED ==== && exit 1)

questa-gui:
	vlib work
	vlog -sv -work work $(RTL) $(TB)
	vsim work.$(TOP) -voptargs=+acc -do "add wave -r /*; run -all"

ifeq ($(OS),Windows_NT)
clean:
	-rmdir /s /q work obj_dir obj_dir_router
	-del /q transcript vsim.wlf modelsim.ini questa.log questa_router.log verilator.log verilator_router.log
else
clean:
	rm -rf work "$(VBUILD)" "$(VBUILD)_router" transcript vsim.wlf modelsim.ini questa.log questa_router.log verilator.log verilator_router.log
endif
