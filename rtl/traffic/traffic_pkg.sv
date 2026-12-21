// traffic_pkg.sv -- helpers shared by traffic generator and sink
package traffic_pkg;
  import packet_pkg::*;

  // Payload is predictable so the sink can check every flit.
  //   [31:24] pkt_id  [23:16] src node id  [15:8] flit index  [7:0] 0xA5
  function automatic logic [DATA_W-1:0] gen_payload(
      input logic [7:0] pkt_id, input logic [7:0] src_id, input logic [7:0] idx);
    return {pkt_id, src_id, idx, 8'hA5};
  endfunction

  function automatic logic [31:0] xorshift32(input logic [31:0] x);
    logic [31:0] y;
    y = x ^ (x << 13);
    y = y ^ (y >> 17);
    y = y ^ (y << 5);
    return y;
  endfunction
endpackage
