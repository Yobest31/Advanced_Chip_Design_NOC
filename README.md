# Advanced_Chip_Design_NOC

Group project in the DTU Advanced Chip Design special course: a minimal 2x2 mesh Network-on-Chip in SystemVerilog with XY routing. Each router has a LOCAL port for a tile. A tile is a network interface with a traffic generator and sink, and possibly a RISC-V core later.

## Who owns what

| Area | Paths |
|------|-------|
| Packet definition, network interface, traffic generator and sink | `rtl/pkg`, `rtl/ni`, `rtl/traffic`, `tb/traffic` |
| Routers, FIFOs, arbiters, mesh | `rtl/router`, `rtl/mesh`, `tb/router`, `tb/mesh` |
| Shared contract | `rtl/pkg/packet_pkg.sv`, `docs/interface.md` |

The mesh uses (0,0) at the top left, x to the east and y to the south. See `docs/interface.md` for the packet format, the handshake and the network interface.

## Layout

```
rtl/pkg/packet_pkg.sv         flit and head types, opcodes, helpers, port ids, XY route function
rtl/ni/network_interface.sv   packetizer/depacketizer between a tile and the router LOCAL port
rtl/traffic/traffic_pkg.sv    payload and random-number helpers
rtl/traffic/traffic.sv        traffic_gen, traffic_sink, traffic_tile
tb/traffic/tb_traffic.sv      one tile looped back on itself (self-checking)
rtl/common/                   FIFO and round-robin arbiter
rtl/router/router_pkg.sv      virtual-channel assignment (private to routers and mesh)
rtl/router/router.sv          5-port router with virtual channels
tb/router/tb_router.sv        one router with all five ports driven (self-checking)
docs/router.md                router links, microarchitecture and test
docs/adr/                     design decisions
GLOSSARY.md                   project vocabulary
docs/interface.md             contract between the two halves
```

## Running the tests

Needs Questa or Verilator 5.x (with `--timing`).

```bash
make lint        # Verilator lint
make verilator   # build and run with Verilator, fails unless TB_TRAFFIC PASS
make questa      # build and run with Questa in batch mode
make lint-router       # Verilator lint of the router
make verilator-router  # router test with Verilator
make questa-router  # router test with Questa in batch mode
make questa-gui  # Questa GUI with waveforms
```
