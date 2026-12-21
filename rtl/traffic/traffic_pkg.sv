// traffic_pkg.sv -- helpers shared by the traffic generator and sink
package traffic_pkg;
  import packet_pkg::*;

  // Predictable payload so the sink can check every payload word.
  //   [31:24] src node id   [23:16] word index   [15:0] 0xC0DE
  function automatic logic [DATA_W-1:0] gen_payload(
      input logic [7:0] src_id, input logic [7:0] idx);
    return {src_id, idx, 16'hC0DE};
  endfunction

  function automatic logic [31:0] xorshift32(input logic [31:0] x);
    logic [31:0] y;
    y = x ^ (x << 13);
    y = y ^ (y >> 17);
    y = y ^ (y << 5);
    return y;
  endfunction
endpackage
