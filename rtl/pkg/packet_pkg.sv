// -----------------------------------------------------------------------------
// packet_pkg.sv  --  packet/flit definitions for the 2x2 mesh NoC
//
// OWNER: packet definition (flit format, head layout, opcodes, helpers).
// The port ids and route_xy at the bottom are used by the routers/mesh and
// are agreed with the router owner.
// This package is the CONTRACT between the tiles (NI, traffic) and the
// routers/mesh. Do not change field layouts without agreeing with both owners
// (see docs/interface.md).
// -----------------------------------------------------------------------------
package packet_pkg;

  // ---------------------------------------------------------------------------
  // Mesh geometry
  //   x grows to the EAST (right), y grows to the SOUTH (down).
  //   (0,0) is the top-left corner.
  //   node_id = y * MESH_X + x
  //
  //        x=0            x=1
  //   y=0  (0,0) id0 ---- (1,0) id1      NORTH
  //           |              |             ^
  //   y=1  (0,1) id2 ---- (1,1) id3   WEST < > EAST
  //                                        v
  //                                      SOUTH
  // ---------------------------------------------------------------------------
  localparam int MESH_X    = 2;
  localparam int MESH_Y    = 2;
  localparam int NUM_NODES = MESH_X * MESH_Y;

  localparam int COORD_W   = 4;            // up to 16x16 in the header format
  localparam int DATA_W    = 32;           // payload bits per flit

  // ---------------------------------------------------------------------------
  // Router ports
  // ---------------------------------------------------------------------------
  localparam int NUM_PORTS = 5;
  localparam int PORT_W    = 3;

  localparam logic [PORT_W-1:0] P_LOCAL = 3'd0;
  localparam logic [PORT_W-1:0] P_NORTH = 3'd1;   // towards y-1 (up)
  localparam logic [PORT_W-1:0] P_EAST  = 3'd2;   // towards x+1 (right)
  localparam logic [PORT_W-1:0] P_SOUTH = 3'd3;   // towards y+1 (down)
  localparam logic [PORT_W-1:0] P_WEST  = 3'd4;   // towards x-1 (left)

  // ---------------------------------------------------------------------------
  // Flit type: bit1 = "is head", bit0 = "is tail"
  // ---------------------------------------------------------------------------
  typedef enum logic [1:0] {
    FLIT_BODY   = 2'b00,
    FLIT_TAIL   = 2'b01,
    FLIT_HEAD   = 2'b10,
    FLIT_SINGLE = 2'b11    // head and tail in one flit (1-flit packet)
  } flit_type_t;

  // One flit on a link: 2 + 32 = 34 bits
  typedef struct packed {
    flit_type_t          ftype;
    logic [DATA_W-1:0]   data;
  } flit_t;

  localparam int FLIT_W = $bits(flit_t);

  // ---------------------------------------------------------------------------
  // Head-flit payload layout (32 bits, MSB first)
  //   [31:28] dst_x   [27:24] dst_y   <- used by the routers
  //   [23:20] src_x   [19:16] src_y   <- for replies / statistics
  //   [15: 8] pkt_id                  <- per-source sequence number
  //   [ 7: 4] len     number of flits that FOLLOW the head (0 = single flit)
  //   [ 3: 0] opcode  tile-defined (routers ignore it)
  // ---------------------------------------------------------------------------
  typedef struct packed {
    logic [COORD_W-1:0] dst_x;
    logic [COORD_W-1:0] dst_y;
    logic [COORD_W-1:0] src_x;
    logic [COORD_W-1:0] src_y;
    logic [7:0]         pkt_id;
    logic [3:0]         len;
    logic [3:0]         opcode;
  } head_t;

  // Suggested opcodes (routers do not look at these)
  localparam logic [3:0] OP_RAW       = 4'h0;
  localparam logic [3:0] OP_WRITE_REQ = 4'h1;
  localparam logic [3:0] OP_READ_REQ  = 4'h2;
  localparam logic [3:0] OP_READ_RSP  = 4'h3;

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------
  function automatic logic is_head(input flit_t f);
    return f.ftype[1];
  endfunction

  function automatic logic is_tail(input flit_t f);
    return f.ftype[0];
  endfunction

  function automatic head_t get_head(input flit_t f);
    return head_t'(f.data);
  endfunction

  function automatic flit_t make_head(
      input logic [COORD_W-1:0] dst_x, input logic [COORD_W-1:0] dst_y,
      input logic [COORD_W-1:0] src_x, input logic [COORD_W-1:0] src_y,
      input logic [7:0] pkt_id, input logic [3:0] len, input logic [3:0] opcode);
    flit_t f;
    head_t h;
    h.dst_x  = dst_x;  h.dst_y  = dst_y;
    h.src_x  = src_x;  h.src_y  = src_y;
    h.pkt_id = pkt_id; h.len    = len;
    h.opcode = opcode;
    f.ftype  = (len == 4'd0) ? FLIT_SINGLE : FLIT_HEAD;
    f.data   = DATA_W'(h);
    return f;
  endfunction

  function automatic flit_t make_payload(input logic [DATA_W-1:0] data,
                                         input logic last);
    flit_t f;
    f.ftype = last ? FLIT_TAIL : FLIT_BODY;
    f.data  = data;
    return f;
  endfunction

  // Dimension-ordered XY routing: correct X first, then Y, then eject.
  // y grows to the SOUTH, so a larger dst_y means go SOUTH.
  function automatic logic [PORT_W-1:0] route_xy(
      input logic [COORD_W-1:0] cur_x, input logic [COORD_W-1:0] cur_y,
      input logic [COORD_W-1:0] dst_x, input logic [COORD_W-1:0] dst_y);
    if      (dst_x > cur_x) return P_EAST;
    else if (dst_x < cur_x) return P_WEST;
    else if (dst_y > cur_y) return P_SOUTH;
    else if (dst_y < cur_y) return P_NORTH;
    else                    return P_LOCAL;
  endfunction

endpackage
