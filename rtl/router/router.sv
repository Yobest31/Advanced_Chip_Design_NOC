// router.sv -- 5-port wormhole router with virtual channels and XY routing.
//
//   LOCAL in -> injection FIFO -+
//                               +-> VC buffers -> switch -+-> link outputs
//   link inputs ----------------+                         +-> ejection FIFO
//                                                             -> LOCAL out
//
// Links (router to router): `valid` is only raised for a VC whose `ready` is
// high, so every offered flit is accepted in the same cycle and a blocked VC
// never holds the link. `ready` is one bit per VC and comes from registers.
// LOCAL: plain valid/ready as in docs/interface.md, without VCs.
//
// One cycle per router from link input to link output, plus one cycle in the
// injection FIFO and one in the ejection FIFO. See docs/router.md.
module router
  import packet_pkg::*;
  import router_pkg::*;
#(
  parameter  int MY_X      = 0,
  parameter  int MY_Y      = 0,
  parameter  int NX        = MESH_X,
  parameter  int NY        = MESH_Y,
  parameter  int NUM_VC    = 2,
  parameter  int BUF_DEPTH = 4,              // flits per VC, per input port
  localparam int VC_W      = vc_width(NUM_VC)
) (
  input  logic              clk,
  input  logic              rst_n,

  // ---- LOCAL port ----
  input  var flit_t         local_in_flit,
  input  logic              local_in_valid,
  output logic              local_in_ready,
  output flit_t             local_out_flit,
  output logic              local_out_valid,
  input  logic              local_out_ready,

  // ---- links, indexed by port id (P_NORTH .. P_WEST) ----
  input  var flit_t             link_in_flit   [1:NUM_PORTS-1],
  input  var logic [VC_W-1:0]   link_in_vc     [1:NUM_PORTS-1],
  input  var logic              link_in_valid  [1:NUM_PORTS-1],
  output     logic [NUM_VC-1:0] link_in_ready  [1:NUM_PORTS-1],
  output     flit_t             link_out_flit  [1:NUM_PORTS-1],
  output     logic [VC_W-1:0]   link_out_vc    [1:NUM_PORTS-1],
  output     logic              link_out_valid [1:NUM_PORTS-1],
  input  var logic [NUM_VC-1:0] link_out_ready [1:NUM_PORTS-1]
);
  localparam int LOCAL = int'(P_LOCAL);

  // ---------------------------------------------------------------------------
  // Input side: LOCAL and links look the same from here on
  // ---------------------------------------------------------------------------
  flit_t             in_flit  [NUM_PORTS];
  logic [VC_W-1:0]   in_vc    [NUM_PORTS];
  logic              in_valid [NUM_PORTS];
  logic [NUM_VC-1:0] in_ready [NUM_PORTS];

  // Injection FIFO: keeps local_in_ready independent of the flit offered.
  logic [FLIT_W-1:0] inj_data;
  logic [VC_W-1:0]   inj_vc_q;               // VC of the packet being injected
  head_t             inj_head;

  noc_fifo #(.WIDTH(FLIT_W), .DEPTH(2)) u_inj_fifo (
    .clk, .rst_n,
    .wr_valid(local_in_valid), .wr_ready(local_in_ready), .wr_data(local_in_flit),
    .rd_valid(in_valid[LOCAL]), .rd_ready(in_ready[LOCAL][in_vc[LOCAL]]),
    .rd_data(inj_data));

  assign in_flit[LOCAL] = flit_t'(inj_data);
  assign inj_head       = get_head(in_flit[LOCAL]);
  assign in_vc[LOCAL]   = is_head(in_flit[LOCAL])
                        ? VC_W'(vc_of_dst(inj_head.dst_x, inj_head.dst_y, NY, NUM_VC))
                        : inj_vc_q;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n)               inj_vc_q <= '0;
    else if (in_valid[LOCAL]) inj_vc_q <= in_vc[LOCAL];
  end

  for (genvar p = 1; p < NUM_PORTS; p++) begin : g_link_in
    assign in_flit[p]       = link_in_flit[p];
    assign in_vc[p]         = link_in_vc[p];
    assign in_valid[p]      = link_in_valid[p];
    assign link_in_ready[p] = in_ready[p];
  end

  // ---------------------------------------------------------------------------
  // VC buffers and route computation
  // ---------------------------------------------------------------------------
  flit_t             buf_flit  [NUM_PORTS][NUM_VC];
  logic [NUM_VC-1:0] buf_valid [NUM_PORTS];
  logic [NUM_VC-1:0] buf_pop   [NUM_PORTS];
  logic [PORT_W-1:0] route     [NUM_PORTS][NUM_VC];

  for (genvar p = 0; p < NUM_PORTS; p++) begin : g_in
    for (genvar v = 0; v < NUM_VC; v++) begin : g_vc
      logic [FLIT_W-1:0] rd_data;
      logic [PORT_W-1:0] route_q;            // output port of the current packet
      head_t             h;

      noc_fifo #(.WIDTH(FLIT_W), .DEPTH(BUF_DEPTH)) u_buf (
        .clk, .rst_n,
        .wr_valid(in_valid[p] && in_vc[p] == VC_W'(v)),
        .wr_ready(in_ready[p][v]), .wr_data(in_flit[p]),
        .rd_valid(buf_valid[p][v]), .rd_ready(buf_pop[p][v]), .rd_data(rd_data));

      assign buf_flit[p][v] = flit_t'(rd_data);
      assign h              = get_head(buf_flit[p][v]);
      assign route[p][v]    = is_head(buf_flit[p][v])
                            ? route_xy(COORD_W'(MY_X), COORD_W'(MY_Y), h.dst_x, h.dst_y)
                            : route_q;

      always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n)               route_q <= '0;
        else if (buf_valid[p][v]) route_q <= route[p][v];
      end
    end
  end

  // ---------------------------------------------------------------------------
  // Output reservation (wormhole)
  //   A head flit reserves its VC on the output port until the tail has left.
  //   LOCAL is reserved as a whole (entry 0), because the tile must never see
  //   two packets interleaved. No owner is stored: a body flit at the front of
  //   a buffer always belongs to the packet that holds the reservation.
  // ---------------------------------------------------------------------------
  logic [NUM_VC-1:0] busy  [NUM_PORTS];
  logic [NUM_VC-1:0] space [NUM_PORTS];      // downstream can take a flit
  logic              ej_ready;

  assign space[LOCAL] = {NUM_VC{ej_ready}};
  for (genvar o = 1; o < NUM_PORTS; o++) begin : g_space
    assign space[o] = link_out_ready[o];
  end

  function automatic logic [VC_W-1:0] busy_idx(input logic [PORT_W-1:0] o,
                                               input logic [VC_W-1:0] v);
    return (o == P_LOCAL) ? '0 : v;
  endfunction

  // ---------------------------------------------------------------------------
  // Switch allocation: each input picks a VC, then each output picks an input.
  // Only flits that can really move take part, so an output grant is a transfer.
  // ---------------------------------------------------------------------------
  logic [NUM_VC-1:0]    vc_req   [NUM_PORTS];
  logic                 vc_any   [NUM_PORTS];
  logic [VC_W-1:0]      vc_sel   [NUM_PORTS];
  logic [PORT_W-1:0]    in_route [NUM_PORTS];
  logic                 in_fire  [NUM_PORTS];
  logic [NUM_PORTS-1:0] out_req  [NUM_PORTS];
  logic                 out_fire [NUM_PORTS];
  logic [PORT_W-1:0]    in_sel   [NUM_PORTS];
  flit_t                out_flit [NUM_PORTS];
  logic [VC_W-1:0]      out_vc   [NUM_PORTS];

  for (genvar p = 0; p < NUM_PORTS; p++) begin : g_in_arb
    for (genvar v = 0; v < NUM_VC; v++) begin : g_req
      assign vc_req[p][v] = buf_valid[p][v] && space[route[p][v]][v]
                         && !(is_head(buf_flit[p][v])
                              && busy[route[p][v]][busy_idx(route[p][v], VC_W'(v))]);
      assign buf_pop[p][v] = in_fire[p] && vc_sel[p] == VC_W'(v);
    end

    rr_arbiter #(.N(NUM_VC)) u_vc_arb (
      .clk, .rst_n, .req(vc_req[p]), .advance(in_fire[p]),
      .gnt_valid(vc_any[p]), .gnt_idx(vc_sel[p]));

    assign in_route[p] = route[p][vc_sel[p]];
    assign in_fire[p]  = vc_any[p] && in_sel[in_route[p]] == PORT_W'(p);
  end

  for (genvar o = 0; o < NUM_PORTS; o++) begin : g_out
    for (genvar p = 0; p < NUM_PORTS; p++) begin : g_req
      assign out_req[o][p] = vc_any[p] && in_route[p] == PORT_W'(o);
    end

    rr_arbiter #(.N(NUM_PORTS)) u_out_arb (
      .clk, .rst_n, .req(out_req[o]), .advance(1'b1),
      .gnt_valid(out_fire[o]), .gnt_idx(in_sel[o]));

    // crossbar
    assign out_vc[o]   = vc_sel[in_sel[o]];
    assign out_flit[o] = buf_flit[in_sel[o]][out_vc[o]];

    always_ff @(posedge clk or negedge rst_n) begin
      if (!rst_n)
        busy[o] <= '0;
      else if (out_fire[o])
        busy[o][busy_idx(PORT_W'(o), out_vc[o])] <= !is_tail(out_flit[o]);
    end
  end

  // ---------------------------------------------------------------------------
  // Output side
  // ---------------------------------------------------------------------------
  for (genvar o = 1; o < NUM_PORTS; o++) begin : g_link_out
    assign link_out_flit[o]  = out_flit[o];
    assign link_out_vc[o]    = out_vc[o];
    assign link_out_valid[o] = out_fire[o];
  end

  // Ejection FIFO: keeps local_out_* stable while the tile is not ready.
  logic [FLIT_W-1:0] ej_data;
  noc_fifo #(.WIDTH(FLIT_W), .DEPTH(2)) u_ej_fifo (
    .clk, .rst_n,
    .wr_valid(out_fire[LOCAL]), .wr_ready(ej_ready), .wr_data(out_flit[LOCAL]),
    .rd_valid(local_out_valid), .rd_ready(local_out_ready), .rd_data(ej_data));
  assign local_out_flit = flit_t'(ej_data);

  // ---------------------------------------------------------------------------
  // Checks (simulation only). $fatal stops the run, so no PASS is printed.
  // ---------------------------------------------------------------------------
`ifndef SYNTHESIS
  for (genvar p = 0; p < NUM_PORTS; p++) begin : g_chk
    head_t h;
    logic  in_pkt [NUM_VC];
    assign h = get_head(in_flit[p]);

    always_ff @(posedge clk or negedge rst_n) begin
      if (!rst_n) begin
        for (int v = 0; v < NUM_VC; v++) in_pkt[v] <= 1'b0;
      end else if (in_valid[p]) begin
        if (p != LOCAL && !in_ready[p][in_vc[p]])
          $fatal(1, "router(%0d,%0d) port %0d: flit sent to full VC %0d",
                 MY_X, MY_Y, p, in_vc[p]);
        if (is_head(in_flit[p]) == in_pkt[in_vc[p]])
          $fatal(1, "router(%0d,%0d) port %0d VC %0d: broken packet framing",
                 MY_X, MY_Y, p, in_vc[p]);
        if (in_ready[p][in_vc[p]])
          in_pkt[in_vc[p]] <= !is_tail(in_flit[p]);
        if (is_head(in_flit[p])) begin
          if (int'(h.dst_x) >= NX || int'(h.dst_y) >= NY)
            $fatal(1, "router(%0d,%0d) port %0d: destination (%0d,%0d) outside the mesh",
                   MY_X, MY_Y, p, h.dst_x, h.dst_y);
          if (int'(in_vc[p]) != vc_of_dst(h.dst_x, h.dst_y, NY, NUM_VC))
            $fatal(1, "router(%0d,%0d) port %0d: packet on wrong VC %0d",
                   MY_X, MY_Y, p, in_vc[p]);
        end
      end
    end

    // XY routing: no U-turns between links, and no turn from Y back to X.
    always_ff @(posedge clk)
      if (in_fire[p] && p != LOCAL) begin      // never fires in reset
        if (in_route[p] == PORT_W'(p)
            || ((p == int'(P_NORTH) || p == int'(P_SOUTH))
                && (in_route[p] == P_EAST || in_route[p] == P_WEST)))
          $fatal(1, "router(%0d,%0d): illegal turn from port %0d to port %0d",
                 MY_X, MY_Y, p, in_route[p]);
      end
  end
`endif
endmodule
