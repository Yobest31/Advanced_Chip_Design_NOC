# Router

`rtl/router/router.sv` is a 5-port wormhole router with virtual channels (VCs) and XY routing. The LOCAL port follows `docs/interface.md` and tiles never see VCs. This document covers the links between routers and the inside of the router.

## Parameters

| Parameter | Default | Meaning |
|---|---|---|
| `MY_X`, `MY_Y` | 0 | position of this router |
| `NX`, `NY` | `MESH_X`, `MESH_Y` | mesh size. `NY` is used in the VC assignment, so every router must get the same value |
| `NUM_VC` | 2 | virtual channels per link |
| `BUF_DEPTH` | 4 | flits **per VC**, per input port. Use at least 2 for full throughput |

## Links

Link ports are arrays indexed by port ID (`P_NORTH` = 1 to `P_WEST` = 4).

| Signal | Direction | Meaning |
|---|---|---|
| `flit` | sender to receiver | the 34-bit `flit_t` |
| `vc` | sender to receiver | VC of this flit |
| `valid` | sender to receiver | a flit is transferred in this cycle |
| `ready[NUM_VC]` | receiver to sender | `ready[v]`: the buffer of VC `v` has space. Comes from registers only |

The sender raises `valid` only for a VC whose `ready` is high, so an offered flit is always accepted in the same cycle. Flits of different VCs may alternate on a link; flits of one VC are never mixed between packets. See [ADR 1](adr/0001-per-vc-ready-on-links.md).

## Virtual-channel assignment

`vc = (dst_x * NY + dst_y) % NUM_VC`. A packet keeps its VC for the whole path. See [ADR 2](adr/0002-vc-from-destination.md).

In the 2x2 mesh with two VCs this is simply `dst_y`. Both VCs are used at the LOCAL input and on the EAST and WEST links. All packets on a NORTH or SOUTH link are going to the same router, so those links only ever use one VC.

## Inside the router

1. **Injection FIFO** (2 entries, LOCAL only). `local_in_ready` is "FIFO not full". The VC is worked out from the head behind this FIFO.
2. **VC buffers**, one FIFO per input port and VC. The head at the front selects the output port with `route_xy`; the rest of the packet follows it.
3. **Switch allocation**, two round-robin steps: each input picks one VC, then each output picks one input. Only flits that can move this cycle take part. An input sends at most one flit per cycle.
4. **Reservation**. A head reserves its VC on the output until the tail leaves. The LOCAL output is reserved as a whole, so packets reach the tile one at a time.
5. **Ejection FIFO** (2 entries, LOCAL only). It keeps `local_out_*` stable while the tile stalls.

Zero-load latency for the head, from input handshake to output handshake:

| From | To | Cycles |
|---|---|---|
| link | link | 1 |
| LOCAL | link | 2 |
| link | LOCAL | 2 |
| LOCAL | LOCAL | 3 |

The path from a VC buffer through allocation and the crossbar into the next router's buffer is one combinational path, and is likely to limit the clock frequency.

## Connecting routers in the mesh

- Router (x,y) NORTH connects to (x,y-1) SOUTH, and EAST to (x+1,y) WEST, in both directions.
- On ports at the edge of the mesh, tie `link_in_valid` and `link_out_ready` to 0.

## Checks and test

In simulation the router stops with `$fatal` on a flit sent to a full VC, broken packet framing, a wrong VC, a destination outside the mesh, or a turn that XY routing does not allow.

`tb_router` places one router at (1,1) of an imaginary 3x3 mesh so that all five ports are used. It checks every legal route with its latency, full throughput, that a blocked VC does not stall the other one, and random traffic with gaps and stalls. Run it with `make questa-router`. `NUM_VC` and `BUF_DEPTH` can be overridden with `vsim -g`.
