// router_pkg.sv -- definitions private to the routers and the mesh.
// Tiles never see virtual channels, so nothing here is part of the
// tile/router contract in packet_pkg.
package router_pkg;
  import packet_pkg::*;

  function automatic int vc_width(input int num_vc);
    return (num_vc > 1) ? $clog2(num_vc) : 1;
  endfunction

  // Virtual channel of a packet. It depends only on the destination, so a
  // packet keeps its VC on every hop and packets of one source/destination
  // pair can never overtake each other. Numbering is column-major on purpose:
  // the usual row-major node id would put all destinations of a 2-wide column
  // on the same VC (see docs/adr/0002).
  function automatic int vc_of_dst(
      input logic [COORD_W-1:0] dst_x, input logic [COORD_W-1:0] dst_y,
      input int ny, input int num_vc);
    return (int'(dst_x) * ny + int'(dst_y)) % num_vc;
  endfunction
endpackage
