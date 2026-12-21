// traffic_sink.sv -- always drains, checks every packet.
// ready comes from a register (random), never from valid.
module traffic_sink
  import packet_pkg::*;
  import traffic_pkg::*;
#(
  parameter int MY_X = 0,
  parameter int MY_Y = 0,
  parameter int READY_THRESH = 256,     // 0..256: chance/256 that ready is high
  parameter logic [31:0] SEED = 32'h7
) (
  input  logic  clk,
  input  logic  rst_n,
  input  flit_t in_flit,
  input  logic  in_valid,
  output logic  in_ready,
  output logic [31:0] pkts_rcvd,
  output logic [31:0] flits_rcvd,
  output logic [31:0] errors
);
  localparam int MY_ID = MY_Y * MESH_X + MY_X;

  logic [31:0] rng;
  logic        in_pkt;
  logic [3:0]  remaining;
  logic [7:0]  cur_pkt, cur_src, cur_idx;
  logic [7:0]  last_id [NUM_NODES];     // per-source in-order check
  logic        seen    [NUM_NODES];

  assign in_ready = ({1'b0, rng[7:0]} < READY_THRESH);

  head_t h;
  logic [7:0] src_id;
  assign h = get_head(in_flit);
  assign src_id = 8'(h.src_y * MESH_X + h.src_x);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      rng <= (SEED == 32'h0) ? 32'h1 : SEED;
      in_pkt <= 1'b0; remaining <= '0; cur_pkt <= '0; cur_src <= '0; cur_idx <= '0;
      pkts_rcvd <= '0; flits_rcvd <= '0; errors <= '0;
      for (int i = 0; i < NUM_NODES; i++) begin last_id[i] <= '0; seen[i] <= 1'b0; end
    end else begin
      rng <= xorshift32(rng);
      if (in_valid && in_ready) begin
        flits_rcvd <= flits_rcvd + 1;
        if (!in_pkt) begin
          if (!is_head(in_flit))                          errors <= errors + 1;
          if (h.dst_x != COORD_W'(MY_X) || h.dst_y != COORD_W'(MY_Y)) errors <= errors + 1;
          if (src_id >= NUM_NODES)                         errors <= errors + 1;
          else begin
            if (seen[src_id] && h.pkt_id != 8'(last_id[src_id] + 1)) errors <= errors + 1;
            last_id[src_id] <= h.pkt_id;
            seen[src_id]    <= 1'b1;
          end
          if (h.len == 4'd0) begin
            if (in_flit.ftype != FLIT_SINGLE) errors <= errors + 1;
            pkts_rcvd <= pkts_rcvd + 1;
          end else begin
            in_pkt <= 1'b1; remaining <= h.len; cur_pkt <= h.pkt_id;
            cur_src <= src_id; cur_idx <= 8'd1;
          end
        end else begin
          if (in_flit.data != gen_payload(cur_pkt, cur_src, cur_idx)) errors <= errors + 1;
          if (is_head(in_flit))                         errors <= errors + 1;
          if (is_tail(in_flit) != (remaining == 4'd1))  errors <= errors + 1;
          cur_idx   <= cur_idx + 1'b1;
          remaining <= remaining - 1'b1;
          if (remaining == 4'd1) begin
            in_pkt <= 1'b0;
            pkts_rcvd <= pkts_rcvd + 1;
          end
        end
      end
    end
  end
endmodule
