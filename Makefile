# Tile (NI + traffic generator + sink) -- build & simulation
# Works with Questa (vlog/vsim) and Verilator >= 5.0, on Windows (cmd) and Linux.
# Needs GNU Make >= 4.2.  `make help` lists targets.

RTL := rtl/pkg/packet_pkg.sv \
	   rtl/traffic/traffic_pkg.sv \
	   rtl/ni/network_interface.sv \
	   rtl/traffic/traffic.sv
TB  := tb/traffic/tb_traffic.sv
TOP := tb_traffic

VERILATOR ?= verilator
VFLAGS    := --binary --timing --assert --timescale 1ns/1ps -j 0

.PHONY: help lint verilator questa questa-gui check-questa check-verilator clean

help:
	@echo make lint        - Verilator lint of the RTL
	@echo make verilator   - build and run testbench with Verilator
	@echo make questa      - build and run testbench with Questa, batch mode
	@echo make questa-gui  - Questa GUI with waveforms
	@echo make clean

lint:
	$(VERILATOR) --lint-only -Wall -Wno-fatal $(RTL) --top-module traffic_tile

questa:
	vlib work
	vlog -sv -work work $(RTL) $(TB)
	vsim -l questa.log -c work.$(TOP) -do "run -all; quit -f"
	$(MAKE) --no-print-directory check-questa

check-questa:
	@$(if $(findstring TB_TRAFFIC PASS,$(file <questa.log)),echo ==== TEST PASSED ====,echo ==== TEST FAILED ==== && exit 1)

verilator:
	$(VERILATOR) $(VFLAGS) $(RTL) $(TB) --top-module $(TOP) -Mdir build/verilator -o sim
	./build/verilator/sim > verilator.log
	$(MAKE) --no-print-directory check-verilator

check-verilator:
	@$(if $(findstring TB_TRAFFIC PASS,$(file <verilator.log)),echo ==== TEST PASSED ====,echo ==== TEST FAILED ==== && exit 1)

questa-gui:
	vlib work
	vlog -sv -work work $(RTL) $(TB)
	vsim work.$(TOP) -voptargs=+acc -do "add wave -r /*; run -all"

ifeq ($(OS),Windows_NT)
clean:
	-rmdir /s /q work build obj_dir
	-del /q transcript vsim.wlf modelsim.ini questa.log verilator.log
else
clean:
	rm -rf work build obj_dir transcript vsim.wlf modelsim.ini questa.log verilator.log
endif
