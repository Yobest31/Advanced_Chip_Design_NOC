// traffic.sv -- traffic generator, sink and a tile wrapper.
//
//   traffic_gen   decides WHO to send to, HOW MUCH and WHEN. It gives the
//                 network interface a descriptor plus payload words; it never
//                 builds flits itself.
//   traffic_sink  receives from the network interface, always drains, checks
//                 every packet and counts.
//   traffic_tile  traffic_gen + network_interface + traffic_sink, with the
//                 router's LOCAL port on the outside. One tile per mesh node.

// -----------------------------------------------------------------------------
module traffic_gen
  import packet_pkg::*;
  import traffic_pkg::*;
#(
  parameter int MY_X          = 0,
  parameter int MY_Y          = 0,
  parameter int PAYLOAD_WORDS = 3,        // payload words after the head, 0..15
  parameter int INJ_THRESH    = 128,      // 0..256: chance/256 to start a packet per idle cycle
  parameter logic [31:0] SEED = 32'h1,    // non-zero; use a different value per node
  parameter int DST_MODE      = 0,        // 0 = uniform random other node, 1 = fixed
  parameter int FIXED_DST     = 0         // node id used when DST_MODE == 1
) (
  input  logic clk,
  input  logic rst_n,
  input  logic enable,

  // to network interface
  output logic                 tx_desc_valid,
  input  logic                 tx_desc_ready,
  output logic [COORD_W-1:0]   tx_dst_x,
  output logic [COORD_W-1:0]   tx_dst_y,
  output logic [3:0]           tx_opcode,
  output logic [3:0]           tx_nwords,
  output logic                 tx_data_valid,
  input  logic                 tx_data_ready,
  output logic [DATA_W-1:0]    tx_data,

  output logic [31:0]          pkts_sent,
  output logic [31:0]          flits_sent
);
  localparam int MY_ID = MY_Y * MESH_X + MY_X;
  localparam logic [3:0] NW = 4'(PAYLOAD_WORDS);

  typedef enum logic [1:0] {G_IDLE, G_DESC, G_DATA} gstate_t;
  gstate_t     state;
  logic [31:0] rng;
  logic [7:0]  dst_id;
  logic [3:0]  idx;

  wire [31:0] other = 32'(rng[23:8]) % (NUM_NODES - 1);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state      <= G_IDLE;
      rng        <= (SEED == 32'h0) ? 32'h1 : SEED;
      dst_id     <= '0;
      idx        <= '0;
      pkts_sent  <= '0;
      flits_sent <= '0;
    end else begin
      rng <= xorshift32(rng);
      case (state)
        G_IDLE: if (enable && ({1'b0, rng[7:0]} < INJ_THRESH)) begin
          dst_id <= (DST_MODE == 1) ? 8'(FIXED_DST)
                                    : 8'((MY_ID + 1 + int'(other)) % NUM_NODES);
          idx    <= '0;
          state  <= G_DESC;
        end
        G_DESC: if (tx_desc_ready) begin
          flits_sent <= flits_sent + 1;           // the head flit
          if (NW == 4'd0) begin
            pkts_sent <= pkts_sent + 1;
            state     <= G_IDLE;
          end else
            state <= G_DATA;
        end
        G_DATA: if (tx_data_ready) begin
          flits_sent <= flits_sent + 1;
          if (idx == NW - 4'd1) begin
            pkts_sent <= pkts_sent + 1;
            state     <= G_IDLE;
          end else
            idx <= idx + 1'b1;
        end
        default: state <= G_IDLE;
      endcase
    end
  end

  assign tx_desc_valid = (state == G_DESC);
  assign tx_dst_x      = COORD_W'(dst_id % MESH_X);
  assign tx_dst_y      = COORD_W'(dst_id / MESH_X);
  assign tx_opcode     = OP_RAW;
  assign tx_nwords     = NW;
  assign tx_data_valid = (state == G_DATA);
  assign tx_data       = gen_payload(8'(MY_ID), 8'(idx));
endmodule

// -----------------------------------------------------------------------------
module traffic_sink
  import packet_pkg::*;
  import traffic_pkg::*;
#(
  parameter int MY_X = 0,
  parameter int MY_Y = 0,
  parameter int READY_THRESH = 256,       // 0..256: chance/256 that ready is high
  parameter logic [31:0] SEED = 32'h7
) (
  input  logic clk,
  input  logic rst_n,

  // from network interface
  input  logic                 rx_valid,
  output logic                 rx_ready,
  input  logic [DATA_W-1:0]    rx_data,
  input  logic                 rx_first,
  input  logic                 rx_last,
  input  logic [COORD_W-1:0]   rx_dst_x,
  input  logic [COORD_W-1:0]   rx_dst_y,
  input  logic [COORD_W-1:0]   rx_src_x,
  input  logic [COORD_W-1:0]   rx_src_y,
  input  logic [7:0]           rx_pkt_id,
  input  logic [3:0]           rx_len,

  output logic [31:0]          pkts_rcvd,
  output logic [31:0]          flits_rcvd,
  output logic [31:0]          errors
);
  logic [31:0] rng;
  logic        in_pkt;
  logic [3:0]  remaining;
  logic [7:0]  cur_src, cur_idx;
  logic [7:0]  last_id [NUM_NODES];     // per-source in-order check
  logic        seen    [NUM_NODES];

  // ready comes from a register, never from valid
  assign rx_ready = ({1'b0, rng[7:0]} < READY_THRESH);

  wire [7:0] src_id = 8'(rx_src_y * MESH_X + rx_src_x);
  wire       fire   = rx_valid && rx_ready;

  // pkt_id counts all packets of a source, whatever their destination, so this
  // sink normally sees gaps. Only a repeat or a step back (modulo 256) is an
  // error here; lost packets show up when sent and received totals are compared.
  wire [7:0] id_step = 8'(rx_pkt_id - last_id[src_id % NUM_NODES]);

  logic err_now;
  always_comb begin
    err_now = 1'b0;
    if (fire) begin
      if (!in_pkt) begin
        if (!rx_first)                                           err_now = 1'b1;
        if (rx_dst_x != COORD_W'(MY_X) || rx_dst_y != COORD_W'(MY_Y)) err_now = 1'b1;
        if (src_id >= 8'(NUM_NODES))                             err_now = 1'b1;
        else if (seen[src_id] && (id_step == 8'd0 || id_step[7])) err_now = 1'b1;
        if (rx_last != (rx_len == 4'd0))                         err_now = 1'b1;
      end else begin
        if (rx_first)                                            err_now = 1'b1;
        if (rx_data != gen_payload(cur_src, cur_idx))            err_now = 1'b1;
        if (rx_last != (remaining == 4'd1))                      err_now = 1'b1;
      end
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      rng <= (SEED == 32'h0) ? 32'h1 : SEED;
      in_pkt <= 1'b0; remaining <= '0; cur_src <= '0; cur_idx <= '0;
      pkts_rcvd <= '0; flits_rcvd <= '0; errors <= '0;
      for (int i = 0; i < NUM_NODES; i++) begin
        last_id[i] <= '0;
        seen[i]    <= 1'b0;
      end
    end else begin
      rng    <= xorshift32(rng);
      errors <= errors + 32'(err_now);
      if (fire) begin
        flits_rcvd <= flits_rcvd + 1;
        if (!in_pkt) begin
          if (src_id < 8'(NUM_NODES)) begin
            last_id[src_id] <= rx_pkt_id;
            seen[src_id]    <= 1'b1;
          end
          if (rx_last) begin
            pkts_rcvd <= pkts_rcvd + 1;
          end else begin
            in_pkt    <= 1'b1;
            remaining <= rx_len;
            cur_src   <= src_id;
            cur_idx   <= 8'd0;
          end
        end else begin
          cur_idx   <= cur_idx + 8'd1;
          remaining <= remaining - 4'd1;
          if (rx_last) begin
            in_pkt    <= 1'b0;
            pkts_rcvd <= pkts_rcvd + 1;
          end
        end
      end
    end
  end
endmodule

// -----------------------------------------------------------------------------
module traffic_tile
  import packet_pkg::*;
#(
  parameter int MY_X          = 0,
  parameter int MY_Y          = 0,
  parameter int PAYLOAD_WORDS = 3,
  parameter int INJ_THRESH    = 128,
  parameter int READY_THRESH  = 256,
  parameter logic [31:0] GEN_SEED  = 32'h1,
  parameter logic [31:0] SINK_SEED = 32'h7,
  parameter int DST_MODE      = 0,
  parameter int FIXED_DST     = 0
) (
  input  logic  clk,
  input  logic  rst_n,
  input  logic  enable,

  // router LOCAL port
  output flit_t inj_flit,
  output logic  inj_valid,
  input  logic  inj_ready,
  input  var flit_t ej_flit,
  input  logic  ej_valid,
  output logic  ej_ready,

  output logic [31:0] pkts_sent,
  output logic [31:0] flits_sent,
  output logic [31:0] pkts_rcvd,
  output logic [31:0] flits_rcvd,
  output logic [31:0] errors
);
  logic                 tx_desc_valid, tx_desc_ready, tx_data_valid, tx_data_ready;
  logic [COORD_W-1:0]   tx_dst_x, tx_dst_y;
  logic [3:0]           tx_opcode, tx_nwords;
  logic [DATA_W-1:0]    tx_data;

  logic                 rx_valid, rx_ready, rx_first, rx_last;
  logic [DATA_W-1:0]    rx_data;
  logic [COORD_W-1:0]   rx_dst_x, rx_dst_y, rx_src_x, rx_src_y;
  logic [7:0]           rx_pkt_id;
  logic [3:0]           rx_len, rx_opcode;

  traffic_gen #(.MY_X(MY_X), .MY_Y(MY_Y), .PAYLOAD_WORDS(PAYLOAD_WORDS),
                .INJ_THRESH(INJ_THRESH), .SEED(GEN_SEED),
                .DST_MODE(DST_MODE), .FIXED_DST(FIXED_DST)) u_gen (
    .clk, .rst_n, .enable,
    .tx_desc_valid, .tx_desc_ready, .tx_dst_x, .tx_dst_y, .tx_opcode, .tx_nwords,
    .tx_data_valid, .tx_data_ready, .tx_data,
    .pkts_sent, .flits_sent);

  network_interface #(.MY_X(MY_X), .MY_Y(MY_Y)) u_ni (
    .clk, .rst_n,
    .tx_desc_valid, .tx_desc_ready, .tx_dst_x, .tx_dst_y, .tx_opcode, .tx_nwords,
    .tx_data_valid, .tx_data_ready, .tx_data,
    .inj_flit, .inj_valid, .inj_ready,
    .ej_flit, .ej_valid, .ej_ready,
    .rx_valid, .rx_ready, .rx_data, .rx_first, .rx_last,
    .rx_dst_x, .rx_dst_y, .rx_src_x, .rx_src_y, .rx_pkt_id, .rx_len, .rx_opcode);

  traffic_sink #(.MY_X(MY_X), .MY_Y(MY_Y), .READY_THRESH(READY_THRESH),
                 .SEED(SINK_SEED)) u_sink (
    .clk, .rst_n,
    .rx_valid, .rx_ready, .rx_data, .rx_first, .rx_last,
    .rx_dst_x, .rx_dst_y, .rx_src_x, .rx_src_y, .rx_pkt_id, .rx_len,
    .pkts_rcvd, .flits_rcvd, .errors);
endmodule
