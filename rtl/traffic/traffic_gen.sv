// traffic_gen.sv -- one packet source per node.
// Uniform random destination (never itself), fixed packet length.
// Output is driven from registers only, so valid/flit stay stable until
// accepted (handshake rule in docs/interface.md).
module traffic_gen
  import packet_pkg::*;
  import traffic_pkg::*;
#(
  parameter int MY_X      = 0,
  parameter int MY_Y      = 0,
  parameter int PKT_FLITS = 4,          // total flits per packet, 1..16
  parameter int INJ_THRESH = 128,       // 0..256: chance/256 to start a packet per idle cycle
  parameter logic [31:0] SEED = 32'h1   // must be non-zero; make it differ per node
) (
  input  logic  clk,
  input  logic  rst_n,
  input  logic  enable,
  output flit_t out_flit,
  output logic  out_valid,
  input  logic  out_ready,
  output logic [31:0] pkts_sent,
  output logic [31:0] flits_sent
);
  localparam int MY_ID = MY_Y * MESH_X + MY_X;
  localparam logic [3:0] LEN = 4'(PKT_FLITS - 1);   // flits that follow the head

  logic [31:0] rng;
  logic        sending;
  logic [3:0]  idx;
  logic [7:0]  pkt_id;
  logic [7:0]  dst_id;

  wire [31:0] other = 32'(rng[23:8]) % (NUM_NODES - 1);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      rng        <= (SEED == 32'h0) ? 32'h1 : SEED;
      sending    <= 1'b0;
      idx        <= '0;
      pkt_id     <= '0;
      dst_id     <= '0;
      pkts_sent  <= '0;
      flits_sent <= '0;
    end else begin
      rng <= xorshift32(rng);
      if (!sending) begin
        if (enable && ({1'b0, rng[7:0]} < INJ_THRESH)) begin
          dst_id  <= 8'((MY_ID + 1 + other) % NUM_NODES);
          idx     <= '0;
          sending <= 1'b1;
        end
      end else if (out_ready) begin
        flits_sent <= flits_sent + 1;
        if (idx == LEN) begin
          sending   <= 1'b0;
          pkt_id    <= pkt_id + 1'b1;
          pkts_sent <= pkts_sent + 1;
        end else begin
          idx <= idx + 1'b1;
        end
      end
    end
  end

  always_comb begin
    out_valid = sending;
    if (idx == 4'd0)
      out_flit = make_head(COORD_W'(dst_id % MESH_X), COORD_W'(dst_id / MESH_X),
                           COORD_W'(MY_X), COORD_W'(MY_Y), pkt_id, LEN, OP_RAW);
    else
      out_flit = make_payload(gen_payload(pkt_id, 8'(MY_ID), 8'(idx)), idx == LEN);
  end
endmodule
