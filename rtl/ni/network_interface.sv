// network_interface.sv -- packetizer / depacketizer between a tile and the
// router's LOCAL port.
//
// TX: the tile gives a descriptor (destination, opcode, number of payload
//     words), then streams the payload words. The NI builds the head flit
//     (src, pkt_id, len), sends the payload as body flits and marks the last
//     one as tail. The NI does NOT choose the route; routers do that from dst.
// RX: flits from the router are handed to the tile as a stream with
//     first/last markers and the decoded head fields.
module network_interface
  import packet_pkg::*;
#(
  parameter int MY_X = 0,
  parameter int MY_Y = 0
) (
  input  logic clk,
  input  logic rst_n,

  // ---- tile -> NI : descriptor (accepted when valid && ready) ----
  input  logic                 tx_desc_valid,
  output logic                 tx_desc_ready,
  input  logic [COORD_W-1:0]   tx_dst_x,
  input  logic [COORD_W-1:0]   tx_dst_y,
  input  logic [3:0]           tx_opcode,
  input  logic [3:0]           tx_nwords,     // payload words after the head, 0..15

  // ---- tile -> NI : payload words (exactly tx_nwords of them) ----
  input  logic                 tx_data_valid,
  output logic                 tx_data_ready,
  input  logic [DATA_W-1:0]    tx_data,

  // ---- NI -> router LOCAL input ----
  output flit_t                inj_flit,
  output logic                 inj_valid,
  input  logic                 inj_ready,

  // ---- router LOCAL output -> NI ----
  input  var flit_t            ej_flit,
  input  logic                 ej_valid,
  output logic                 ej_ready,

  // ---- NI -> tile : received flits ----
  output logic                 rx_valid,
  input  logic                 rx_ready,
  output logic [DATA_W-1:0]    rx_data,       // raw head data when rx_first
  output logic                 rx_first,
  output logic                 rx_last,
  // decoded head fields, valid when rx_first
  output logic [COORD_W-1:0]   rx_dst_x,
  output logic [COORD_W-1:0]   rx_dst_y,
  output logic [COORD_W-1:0]   rx_src_x,
  output logic [COORD_W-1:0]   rx_src_y,
  output logic [7:0]           rx_pkt_id,
  output logic [3:0]           rx_len,
  output logic [3:0]           rx_opcode
);

  typedef enum logic [1:0] {S_IDLE, S_HEAD, S_BODY} state_t;
  state_t state;

  logic [COORD_W-1:0] dst_x, dst_y;
  logic [3:0]         opcode, nwords, cnt;
  logic [7:0]         pkt_id;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state  <= S_IDLE;
      dst_x  <= '0; dst_y <= '0;
      opcode <= '0; nwords <= '0; cnt <= '0;
      pkt_id <= '0;
    end else begin
      case (state)
        S_IDLE: if (tx_desc_valid) begin
          dst_x  <= tx_dst_x;
          dst_y  <= tx_dst_y;
          opcode <= tx_opcode;
          nwords <= tx_nwords;
          cnt    <= '0;
          state  <= S_HEAD;
        end
        S_HEAD: if (inj_ready) begin
          if (nwords == 4'd0) begin
            pkt_id <= pkt_id + 1'b1;
            state  <= S_IDLE;
          end else
            state <= S_BODY;
        end
        S_BODY: if (tx_data_valid && inj_ready) begin
          if (cnt == nwords - 4'd1) begin
            pkt_id <= pkt_id + 1'b1;
            state  <= S_IDLE;
          end else
            cnt <= cnt + 1'b1;
        end
        default: state <= S_IDLE;
      endcase
    end
  end

  // TX outputs: valid and flit come from state registers or from the tile's
  // own valid/data, so they stay stable until accepted.
  always_comb begin
    tx_desc_ready = (state == S_IDLE);
    tx_data_ready = (state == S_BODY) && inj_ready;
    inj_valid     = 1'b0;
    inj_flit      = '0;
    case (state)
      S_HEAD: begin
        inj_valid = 1'b1;
        inj_flit  = make_head(dst_x, dst_y, COORD_W'(MY_X), COORD_W'(MY_Y),
                              pkt_id, nwords, opcode);
      end
      S_BODY: begin
        inj_valid = tx_data_valid;
        inj_flit  = make_payload(tx_data, cnt == nwords - 4'd1);
      end
      default: ;
    endcase
  end

  // RX: pass flits to the tile with decoded head fields
  head_t rx_h;
  assign rx_h      = get_head(ej_flit);
  assign rx_valid  = ej_valid;
  assign ej_ready  = rx_ready;
  assign rx_data   = ej_flit.data;
  assign rx_first  = is_head(ej_flit);
  assign rx_last   = is_tail(ej_flit);
  assign rx_dst_x  = rx_h.dst_x;
  assign rx_dst_y  = rx_h.dst_y;
  assign rx_src_x  = rx_h.src_x;
  assign rx_src_y  = rx_h.src_y;
  assign rx_pkt_id = rx_h.pkt_id;
  assign rx_len    = rx_h.len;
  assign rx_opcode = rx_h.opcode;

endmodule
