// tb_router.sv -- self-checking test of one router.
// The router sits at (1,1) of an imaginary 3x3 mesh, so all five ports are in
// use. The testbench plays the four neighbors and the tile.
//   1. every legal route, with zero-load latency
//   2. full throughput of a single stream
//   3. a blocked VC does not stall the other VC (from a link and from LOCAL)
//   4. random traffic with random gaps and stalls
module tb_router;
  import packet_pkg::*;
  import router_pkg::*;

  parameter int NUM_VC    = 2;
  parameter int BUF_DEPTH = 4;
  parameter int RAND_PKTS = 400;             // per input port and random phase

  localparam int VC_W = vc_width(NUM_VC);
  localparam int NX = 3, NY = 3, X = 1, Y = 1;
  localparam int L = int'(P_LOCAL), N = int'(P_NORTH), E = int'(P_EAST),
                 S = int'(P_SOUTH), W = int'(P_WEST);

  logic clk = 1'b0;
  logic rst_n = 1'b0;
  always #5 clk = ~clk;

  flit_t             li_flit, lo_flit;
  logic              li_valid, li_ready, lo_valid, lo_ready;
  flit_t             ki_flit  [1:NUM_PORTS-1], ko_flit  [1:NUM_PORTS-1];
  logic [VC_W-1:0]   ki_vc    [1:NUM_PORTS-1], ko_vc    [1:NUM_PORTS-1];
  logic              ki_valid [1:NUM_PORTS-1], ko_valid [1:NUM_PORTS-1];
  logic [NUM_VC-1:0] ki_ready [1:NUM_PORTS-1], ko_ready [1:NUM_PORTS-1];

  router #(.MY_X(X), .MY_Y(Y), .NX(NX), .NY(NY),
           .NUM_VC(NUM_VC), .BUF_DEPTH(BUF_DEPTH)) dut (
    .clk, .rst_n,
    .local_in_flit(li_flit),   .local_in_valid(li_valid),   .local_in_ready(li_ready),
    .local_out_flit(lo_flit),  .local_out_valid(lo_valid),  .local_out_ready(lo_ready),
    .link_in_flit(ki_flit),    .link_in_vc(ki_vc),
    .link_in_valid(ki_valid),  .link_in_ready(ki_ready),
    .link_out_flit(ko_flit),   .link_out_vc(ko_vc),
    .link_out_valid(ko_valid), .link_out_ready(ko_ready));

  int errors = 0;
  int cycle  = 0;

  task automatic fail(input string msg);
    errors++;
    $display("ERROR @%0t: %s", $time, msg);
    if (errors == 20) begin
      $display("TB_ROUTER FAIL (stopped after 20 errors)");
      $finish;
    end
  endtask

  // ---------------------------------------------------------------------------
  // Stimulus: one flit queue per input port and VC (LOCAL uses only entry 0)
  // and one expected-flit queue per input port, output port and VC.
  // The head's opcode carries the input port, so outputs know the origin.
  // ---------------------------------------------------------------------------
  // The queues are plain memories with read/write counters, because Verilator
  // 5.020 miscompiles arrays of SystemVerilog queues.
  localparam int QD = 8192;                  // must hold RAND_PKTS * 16 flits
  flit_t      send_mem [NUM_PORTS][NUM_VC][QD];
  int         send_wr  [NUM_PORTS][NUM_VC], send_rd [NUM_PORTS][NUM_VC];
  flit_t      exp_mem  [NUM_PORTS][NUM_PORTS][NUM_VC][QD];
  int         exp_wr   [NUM_PORTS][NUM_PORTS][NUM_VC], exp_rd [NUM_PORTS][NUM_PORTS][NUM_VC];
  int         sent_flits = 0, rcvd_flits = 0;
  int         rcvd_on    [NUM_PORTS][NUM_VC];
  int         route_hits [NUM_PORTS][NUM_PORTS];
  logic [7:0] next_id = '0;

  function automatic int vc_for(input int dx, input int dy);
    return vc_of_dst(COORD_W'(dx), COORD_W'(dy), NY, NUM_VC);
  endfunction

  // Can a packet for (dx,dy) arrive on input p under XY routing?
  function automatic bit legal(input int p, input int dx, input int dy);
    if (p == W) return dx >= X;
    if (p == E) return dx <= X;
    if (p == N) return dx == X && dy >= Y;
    if (p == S) return dx == X && dy <= Y;
    return 1'b1;
  endfunction

  task automatic send(input int p, input int dx, input int dy, input int len);
    int    v = vc_for(dx, dy);
    int    o = int'(route_xy(COORD_W'(X), COORD_W'(Y), COORD_W'(dx), COORD_W'(dy)));
    flit_t f;
    int    q = (p == L) ? 0 : v;             // LOCAL has a single stream
    for (int i = 0; i <= len; i++) begin
      if (i == 0) f = make_head(COORD_W'(dx), COORD_W'(dy), COORD_W'(X), COORD_W'(Y),
                                next_id, 4'(len), 4'(p));
      else        f = make_payload($urandom, i == len);
      send_mem[p][q][send_wr[p][q] % QD] = f;
      send_wr[p][q]++;
      exp_mem[p][o][v][exp_wr[p][o][v] % QD] = f;
      exp_wr[p][o][v]++;
      if (send_wr[p][q] - send_rd[p][q] > QD || exp_wr[p][o][v] - exp_rd[p][o][v] > QD)
        fail("testbench queue overflow, increase QD");
      sent_flits++;
    end
    next_id++;
    route_hits[p][o]++;
  endtask

  // ---------------------------------------------------------------------------
  // Input drivers. Each stream holds its offered flit until it is accepted.
  // ---------------------------------------------------------------------------
  flit_t           offer   [NUM_PORTS][NUM_VC];
  logic            offered [NUM_PORTS][NUM_VC];
  logic [VC_W-1:0] prefer  [NUM_PORTS];      // VC a neighbor tries first
  int              send_pct = 100;           // chance to offer the next flit
  int              in_cycle = 0;             // cycle of the last accepted head

  assign li_flit  = offer[L][0];
  assign li_valid = offered[L][0];

  always_comb
    for (int p = 1; p < NUM_PORTS; p++) begin
      ki_valid[p] = 1'b0;
      ki_vc[p]    = '0;
      for (int i = NUM_VC - 1; i >= 0; i--) begin
        automatic int v = (int'(prefer[p]) + i) % NUM_VC;
        if (offered[p][v] && ki_ready[p][v]) begin
          ki_valid[p] = 1'b1;
          ki_vc[p]    = VC_W'(v);
        end
      end
      ki_flit[p] = offer[p][ki_vc[p]];
    end

  always @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      for (int p = 0; p < NUM_PORTS; p++) begin
        prefer[p] <= '0;
        for (int v = 0; v < NUM_VC; v++) begin
          offered[p][v] <= 1'b0;
          offer[p][v]   <= '0;
        end
      end
    end else
      for (int p = 0; p < NUM_PORTS; p++) begin
        prefer[p] <= VC_W'($urandom_range(NUM_VC - 1));
        for (int v = 0; v < NUM_VC; v++) begin
          automatic bit taken = (p == L) ? (v == 0 && li_valid && li_ready)
                                         : (ki_valid[p] && int'(ki_vc[p]) == v);
          if (taken && is_head(offer[p][v])) in_cycle = cycle;
          if (taken || !offered[p][v]) begin
            if (send_rd[p][v] != send_wr[p][v] && $urandom_range(99) < send_pct) begin
              offer[p][v]   <= send_mem[p][v][send_rd[p][v] % QD];
              send_rd[p][v]++;
              offered[p][v] <= 1'b1;
            end else
              offered[p][v] <= 1'b0;
          end
        end
      end

  // ---------------------------------------------------------------------------
  // Output side: ready generation and scoreboard
  // ---------------------------------------------------------------------------
  int                ready_pct = 100;
  logic [NUM_VC-1:0] block [NUM_PORTS];      // directed: force ready low

  always @(posedge clk) begin
    lo_ready <= !block[L][0] && $urandom_range(99) < ready_pct;
    for (int o = 1; o < NUM_PORTS; o++)
      for (int v = 0; v < NUM_VC; v++)
        ko_ready[o][v] <= !block[o][v] && $urandom_range(99) < ready_pct;
  end

  int    cur [NUM_PORTS][NUM_VC];            // origin of the open packet, -1 = none
  int    out_cycle = 0, first_out = 0, last_out = 0;
  flit_t held;
  logic  holding = 1'b0;

  task automatic receive(input int o, input int v, input flit_t f);
    flit_t x;
    int    p;
    if (is_head(f)) begin
      if (cur[o][v] != -1) fail($sformatf("out %0d vc %0d: head inside a packet", o, v));
      cur[o][v] = int'(f.data[3:0]);
      out_cycle = cycle;
    end
    p = cur[o][v];
    if (p < 0 || p >= NUM_PORTS)
      fail($sformatf("out %0d vc %0d: flit outside a packet", o, v));
    else begin
      if (exp_rd[p][o][v] == exp_wr[p][o][v])
        fail($sformatf("out %0d vc %0d: unexpected flit %h from port %0d", o, v, f, p));
      else begin
        x = exp_mem[p][o][v][exp_rd[p][o][v] % QD];
        exp_rd[p][o][v]++;
        if (x !== f) fail($sformatf("out %0d vc %0d: got %h, expected %h", o, v, f, x));
      end
    end
    if (is_tail(f)) cur[o][v] = -1;
    if (rcvd_flits == 0) first_out = cycle;
    last_out = cycle;
    rcvd_flits++;
    rcvd_on[o][v]++;
  endtask

  // LOCAL has no VC. All packets for this tile share one destination and
  // therefore one VC, so interleaving shows up as a framing error.
  always @(posedge clk) begin
    cycle <= cycle + 1;
    if (rst_n) begin
      if (holding && (!lo_valid || lo_flit !== held))
        fail("local_out changed before it was accepted");
      holding <= lo_valid && !lo_ready;
      held    <= lo_flit;
      if (lo_valid && lo_ready) receive(L, vc_for(X, Y), lo_flit);
      for (int o = 1; o < NUM_PORTS; o++) begin
        if ($isunknown(ko_valid[o])) fail($sformatf("out %0d: valid is X", o));
        if (ko_valid[o]) begin
          if (!ko_ready[o][ko_vc[o]])
            fail($sformatf("out %0d: valid without ready on vc %0d", o, ko_vc[o]));
          receive(o, int'(ko_vc[o]), ko_flit[o]);
        end
      end
    end
  end

  // ---------------------------------------------------------------------------
  // Tests
  // ---------------------------------------------------------------------------
  task automatic start_test;
    @(negedge clk);
    sent_flits = 0;
    rcvd_flits = 0;
    foreach (rcvd_on[o, v]) rcvd_on[o][v] = 0;
  endtask

  task automatic drain(input string name, input int limit);
    int t = 0;
    while (rcvd_flits < sent_flits && t < limit) begin
      @(negedge clk);
      t++;
    end
    repeat (10) @(negedge clk);              // catch duplicated flits
    if (rcvd_flits != sent_flits)
      fail($sformatf("%s: sent %0d flits, received %0d", name, sent_flits, rcvd_flits));
    $display("%-28s flits=%0d errors=%0d", name, rcvd_flits, errors);
  endtask

  task automatic test_routes;
    int o, want, total = 0;
    for (int p = 0; p < NUM_PORTS; p++)
      for (int dx = 0; dx < NX; dx++)
        for (int dy = 0; dy < NY; dy++)
          if (legal(p, dx, dy)) begin
            start_test();
            send(p, dx, dy, 3);
            while (rcvd_flits < 4 && total < 1000) begin @(negedge clk); total++; end
            if (rcvd_flits != 4) fail($sformatf("route from %0d to (%0d,%0d) lost", p, dx, dy));
            o    = int'(route_xy(COORD_W'(X), COORD_W'(Y), COORD_W'(dx), COORD_W'(dy)));
            want = 1 + int'(p == L) + int'(o == L);
            if (out_cycle - in_cycle != want)
              fail($sformatf("latency %0d->%0d is %0d cycles, expected %0d",
                             p, o, out_cycle - in_cycle, want));
          end
    $display("%-28s errors=%0d", "routes and latency", errors);
  endtask

  task automatic test_throughput(input int p);
    start_test();
    repeat (20) send(p, 2, 1, 3);
    drain($sformatf("throughput from port %0d", p), 1000);
    if (BUF_DEPTH >= 2 && last_out - first_out != sent_flits - 1)
      fail($sformatf("80 flits took %0d cycles", last_out - first_out + 1));
  endtask

  // (2,0) and (2,1) both leave through EAST, on different VCs.
  task automatic test_isolation(input int p, input int blocked_pkts, input int len);
    int vb = vc_for(2, 0), vf = vc_for(2, 1);
    start_test();
    block[E][vb] = 1'b1;
    repeat (2) @(negedge clk);
    repeat (blocked_pkts) send(p, 2, 0, len);
    repeat (5) send(p, 2, 1, 3);
    repeat (100) @(negedge clk);
    if (rcvd_on[E][vf] != 20)
      fail($sformatf("free VC delivered %0d of 20 flits", rcvd_on[E][vf]));
    if (rcvd_on[E][vb] != 0) fail("blocked VC delivered flits");
    block[E][vb] = 1'b0;
    drain($sformatf("VC isolation from port %0d", p), 1000);
  endtask

  task automatic test_random(input int s_pct, input int r_pct);
    int dx, dy;
    start_test();
    send_pct  = s_pct;
    ready_pct = r_pct;
    for (int p = 0; p < NUM_PORTS; p++)
      repeat (RAND_PKTS) begin
        do begin
          dx = $urandom_range(NX - 1);
          dy = $urandom_range(NY - 1);
        end while (!legal(p, dx, dy));
        send(p, dx, dy, $urandom_range(15));
      end
    drain($sformatf("random send=%0d%% ready=%0d%%", s_pct, r_pct), 400000);
    send_pct  = 100;
    ready_pct = 100;
  endtask

  initial begin
    foreach (send_wr[p, v]) begin
      send_wr[p][v] = 0;
      send_rd[p][v] = 0;
    end
    foreach (exp_wr[p, o, v]) begin
      exp_wr[p][o][v] = 0;
      exp_rd[p][o][v] = 0;
    end
    foreach (cur[o, v]) cur[o][v] = -1;
    foreach (block[o]) block[o] = '0;
    foreach (route_hits[p, o]) route_hits[p][o] = 0;
    #23 rst_n = 1'b1;
    repeat (3) @(negedge clk);

    test_routes();
    test_throughput(W);
    test_throughput(L);
    if (NUM_VC > 1) begin
      test_isolation(W, 3, 3);
      test_isolation(L, 1, BUF_DEPTH - 1);   // one packet that just fits its buffer
    end
    test_random(100, 100);
    test_random(100, 30);
    test_random(30, 100);
    test_random(60, 60);

    for (int p = 0; p < NUM_PORTS; p++)
      for (int dx = 0; dx < NX; dx++)
        for (int dy = 0; dy < NY; dy++)
          if (legal(p, dx, dy)
              && route_hits[p][route_xy(4'(X), 4'(Y), 4'(dx), 4'(dy))] < 10)
            fail("a legal route was hardly exercised");

    if (errors == 0) $display("TB_ROUTER PASS");
    else             $display("TB_ROUTER FAIL (%0d errors)", errors);
    $finish;
  end
endmodule
