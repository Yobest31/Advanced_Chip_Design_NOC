# Traffic generator / sink -- build & simulation
# Works with Questa (vlog/vsim) and Verilator >= 5.0.
# Run `make help` for targets.

PKG     := rtl/pkg/packet_pkg.sv rtl/traffic/traffic_pkg.sv
TRAFFIC := rtl/traffic/traffic_gen.sv rtl/traffic/traffic_sink.sv
RTL     := $(PKG) $(TRAFFIC)
TB      := tb/traffic/tb_traffic.sv
TOP     := tb_traffic

VERILATOR ?= verilator
VFLAGS    := --binary --timing --assert --timescale 1ns/1ps -j 0

.PHONY: help lint verilator questa questa-gui clean

help:
	@echo "make lint        Verilator lint of the RTL"
	@echo "make verilator   build + run testbench with Verilator"
	@echo "make questa      build + run testbench with Questa (batch)"
	@echo "make questa-gui  run testbench with Questa GUI and waveforms"
	@echo "make clean"

lint:
	$(VERILATOR) --lint-only -Wall $(RTL) --top-module traffic_gen
	$(VERILATOR) --lint-only -Wall $(RTL) --top-module traffic_sink

verilator:
	mkdir -p build
	$(VERILATOR) $(VFLAGS) $(RTL) $(TB) --top-module $(TOP) -Mdir build/verilator -o sim
	./build/verilator/sim

questa:
	vlib work
	vlog -sv -work work $(RTL) $(TB)
	vsim -c work.$(TOP) -do "run -all; quit -f"

questa-gui:
	vlib work
	vlog -sv -work work $(RTL) $(TB)
	vsim work.$(TOP) -voptargs=+acc -do "add wave -r /*; run -all"

clean:
	rm -rf build obj_dir work transcript vsim.wlf modelsim.ini
