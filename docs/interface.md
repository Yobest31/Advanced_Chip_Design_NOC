# Tile ↔ router/mesh interface

This is the contract between the two owners' parts of the project.

- **Packet definition, network interface and traffic** (flit format, head layout, opcodes, helpers, network interface, traffic generator, sink): `rtl/pkg/packet_pkg.sv`, `rtl/ni`, `rtl/traffic`, `tb/traffic`
- **Routers and mesh** (routers, FIFOs, arbiters, links, mesh): `rtl/common`, `rtl/router`, `rtl/mesh`, `tb/router`, `tb/mesh`
- **Unassigned** (optional RISC-V tile, top level): `rtl/node`, `tb/node`

Changes to anything in this file or in `rtl/pkg/packet_pkg.sv` need a pull request that both owners approve.

## Where the tiles connect

`noc_mesh` exposes only the LOCAL port of each router. Each tile (network interface plus traffic generator and sink, or later a RISC-V core) connects to one LOCAL port. Node `n` sits at coordinate `(x, y)` with `n = y * MESH_X + x`. x increases to the east (right) and y increases to the south (down). Node (0,0) is the top-left corner.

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
  // tile -> network
  .local_in_flit   (inj_flit),    // flit_t         [NN]
  .local_in_valid  (inj_valid),   // logic [NN-1:0]
  .local_in_ready  (inj_ready),   // logic [NN-1:0]
  // network -> tile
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
- The network's `local_in_ready` depends only on registered state, never on `local_in_valid`. The tile must also not make `ready` depend combinationally on `valid` in a loop.
- The network keeps `local_out_valid`/`local_out_flit` stable until the tile accepts the flit.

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
| [23:20] | `src_x`  | tile (replies), statistics                     |
| [19:16] | `src_y`  | tile, statistics                               |
| [15:8]  | `pkt_id` | tile, per-source sequence number               |
| [7:4]   | `len`    | number of flits after the head (0 to 15)       |
| [3:0]   | `opcode` | tile only; suggested `OP_RAW`, `OP_WRITE_REQ`, `OP_READ_REQ`, `OP_READ_RSP` |

Body and tail flits carry 32 bits of payload. The routers do not look at them.

The network interface builds packets with the package helpers:

```systemverilog
import packet_pkg::*;
flit_t h = make_head(dst_x, dst_y, my_x, my_y, pkt_id, 4'd3, OP_WRITE_REQ); // + 3 flits
flit_t b = make_payload(addr,  1'b0);   // body
flit_t c = make_payload(wdata, 1'b0);   // body
flit_t t = make_payload(wstrb, 1'b1);   // tail
```

## Routing convention

Routing is dimension-ordered XY: correct x first, then y, then eject. The routers choose the output port from `dst_x`/`dst_y`; the network interface only fills in the destination. Because y grows to the south, a larger `dst_y` means the packet leaves through the SOUTH port and a smaller `dst_y` means NORTH. Port IDs: LOCAL=0, NORTH=1, EAST=2, SOUTH=3, WEST=4. The mesh must connect NORTH to the neighbor at y-1 and SOUTH to the neighbor at y+1.

## Network interface (tile side)

`network_interface` sits between a tile and the router's LOCAL port. A tile does not build flits itself.

Sending:

1. The tile gives a descriptor: `tx_dst_x`, `tx_dst_y`, `tx_opcode`, `tx_nwords` (payload words after the head, 0 to 15). It is accepted when `tx_desc_valid && tx_desc_ready`.
2. The tile streams exactly `tx_nwords` payload words on `tx_data` with `tx_data_valid`/`tx_data_ready`. It keeps `tx_data` stable until accepted.
3. The NI sends the head flit (with its own coordinates, an incrementing `pkt_id` and `len = tx_nwords`), then the payload as body flits, with the last one marked tail. With `tx_nwords = 0` it sends a single-flit packet.

Receiving: the NI passes each flit to the tile on `rx_data` with `rx_valid`/`rx_ready`, plus `rx_first` and `rx_last` markers. On the first flit, `rx_dst_*`, `rx_src_*`, `rx_pkt_id`, `rx_len` and `rx_opcode` hold the decoded head fields.

## Rules for tiles

1. **Whole packets in order.** The NI guarantees a head, then exactly `len` body/tail flits, with the tail last, and never interleaves two packets on the injection port.
2. **Destinations must be inside the mesh** (`dst_x < MESH_X`, `dst_y < MESH_Y`). Out-of-range destinations route off the edge and stall; an assertion in `noc_mesh` reports this.
3. **Always drain the ejection port.** Each tile must eventually accept every flit on `local_out_*`, and accepting must not wait for the tile's own injection to make progress. Otherwise request/response traffic can deadlock across the network. Holding `ready` low for a while is fine, but it backs up traffic through the mesh (wormhole).
4. Sending to yourself (`dst == src`) is allowed. The packet turns around in the local router.

## Performance figures (provisional)

These figures come from an earlier internal build with uniform random traffic, 4-flit packets and 4-flit input buffers. Replace them with measurements from the current router and mesh once they are available (see `results/`).

- Zero-load network latency is about 5–6 cycles from head injection to tail ejection for a 4-flit packet. A flit takes 1 cycle per router plus serialization.
- Saturation is about 0.77 flits/node/cycle.
