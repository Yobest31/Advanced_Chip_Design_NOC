# Packet definition ↔ router/mesh interface

This is the contract between the two owners' parts of the project.

- **Packet definition and traffic** (flit format, head layout, opcodes, helpers, traffic generators, sinks, checkers): `rtl/pkg/packet_pkg.sv`, `rtl/traffic`, `tb/traffic`
- **Routers and mesh** (routers, FIFOs, arbiters, links, mesh): `rtl/common`, `rtl/router`, `rtl/mesh`, `tb/router`, `tb/mesh`
- **Unassigned** (network interfaces, tiles, optional RISC-V): `rtl/node`, `tb/node`

Changes to anything in this file or in `rtl/pkg/packet_pkg.sv` need a pull request that both owners approve.

## Where the nodes connect

`noc_mesh` exposes only the LOCAL port of each router. Node `n` sits at coordinate `(x, y)` with `n = y * MESH_X + x`. x increases to the east (right) and y increases to the south (down). Node (0,0) is the top-left corner.

```
          x=0            x=1
   y=0   (0,0) n0 ---- (1,0) n1        N
            |             |            ^
   y=1   (0,1) n2 ---- (1,1) n3     W < > E
                                       v
                                       S
```

```systemverilog
noc_mesh #(.NX(2), .NY(2), .BUF_DEPTH(4)) u_mesh (
  .clk, .rst_n,
  // node -> network
  .local_in_flit   (inj_flit),    // flit_t         [NN]
  .local_in_valid  (inj_valid),   // logic [NN-1:0]
  .local_in_ready  (inj_ready),   // logic [NN-1:0]
  // network -> node
  .local_out_flit  (ej_flit),     // flit_t         [NN]
  .local_out_valid (ej_valid),    // logic [NN-1:0]
  .local_out_ready (ej_ready)     // logic [NN-1:0]
);
```

Clock: one clock for the whole design. Reset: `rst_n`, active low, asynchronous assert.

## Handshake (both directions)

A flit is transferred on a rising clock edge when `valid && ready` are both high.

- The sender may hold `valid` low between flits of a packet (bubbles are allowed).
- Once the sender raises `valid`, it must hold `valid` high and keep the flit stable until it is accepted.
- The network's `local_in_ready` depends only on registered state, never on `local_in_valid`. The node side must also not make `ready` depend combinationally on `valid` in a loop.
- The network keeps `local_out_valid`/`local_out_flit` stable until the node accepts the flit.

## Flit and packet format

Each flit is 34 bits (`flit_t` in `packet_pkg`): a 2-bit type plus 32 bits of data.

| `ftype` | Name          | Meaning                                  |
|---------|---------------|------------------------------------------|
| `2'b10` | `FLIT_HEAD`   | First flit of a packet with ≥ 1 more flit |
| `2'b00` | `FLIT_BODY`   | Middle flit                              |
| `2'b01` | `FLIT_TAIL`   | Last flit                                |
| `2'b11` | `FLIT_SINGLE` | One-flit packet (head and tail)          |

Head-flit data (`head_t`):

| Bits    | Field    | Who uses it                                   |
|---------|----------|-----------------------------------------------|
| [31:28] | `dst_x`  | routers (XY routing)                           |
| [27:24] | `dst_y`  | routers                                        |
| [23:20] | `src_x`  | node side (replies), statistics                |
| [19:16] | `src_y`  | node side, statistics                          |
| [15:8]  | `pkt_id` | node side, per-source sequence number          |
| [7:4]   | `len`    | number of flits after the head (0 to 15)       |
| [3:0]   | `opcode` | node side only; suggested `OP_RAW`, `OP_WRITE_REQ`, `OP_READ_REQ`, `OP_READ_RSP` |

Body and tail flits carry 32 bits of payload. The routers do not look at them.

Build flits with the package helpers:

```systemverilog
import packet_pkg::*;
flit_t h = make_head(dst_x, dst_y, my_x, my_y, pkt_id, 4'd3, OP_WRITE_REQ); // + 3 flits
flit_t b = make_payload(addr,  1'b0);   // body
flit_t c = make_payload(wdata, 1'b0);   // body
flit_t t = make_payload(wstrb, 1'b1);   // tail
```

## Routing convention

Routing is dimension-ordered XY: correct x first, then y, then eject. Because y grows to the south, a larger `dst_y` means the packet leaves through the SOUTH port and a smaller `dst_y` means NORTH. Port IDs: LOCAL=0, NORTH=1, EAST=2, SOUTH=3, WEST=4. The mesh must connect NORTH to the neighbor at y-1 and SOUTH to the neighbor at y+1.

## Rules for nodes injecting and ejecting packets

1. **Send whole packets in order.** A packet is a head, then exactly `len` body/tail flits, with the tail last. Do not interleave two packets on one injection port.
2. **`len` must match** the number of flits that follow. The routers release a path on the tail flag, but the testbenches and receiving sinks check `len`.
3. **Destinations must be inside the mesh** (`dst_x < MESH_X`, `dst_y < MESH_Y`). Out-of-range destinations route off the edge and stall; an assertion in `noc_mesh` reports this.
4. **Always drain the ejection port.** Each node must eventually accept every flit on `local_out_*`, and accepting must not wait for the node's own injection to make progress. Otherwise request/response traffic can deadlock across the network. Holding `ready` low for a while is fine, but it backs up traffic through the mesh (wormhole).
5. Sending to yourself (`dst == src`) is allowed. The packet turns around in the local router.

## Performance figures (provisional)

These figures come from an earlier internal build with uniform random traffic, 4-flit packets and 4-flit input buffers. Replace them with measurements from the current router and mesh once they are available (see `results/`).

- Zero-load network latency is about 5–6 cycles from head injection to tail ejection for a 4-flit packet. A flit takes 1 cycle per router plus serialization.
- Saturation is about 0.77 flits/node/cycle.
