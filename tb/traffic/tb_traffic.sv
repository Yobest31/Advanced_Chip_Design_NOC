// tb_traffic.sv -- one tile looped back on itself (no router).
// The generator sends to its own node, the NI packetizes, the flits go
// straight back into the same NI and the sink checks every packet.
module tb_traffic;
  import packet_pkg::*;

  logic clk = 1'b0;
  logic rst_n = 1'b0;
  logic enable = 1'b1;
  always #5 clk = ~clk;

  flit_t f;
  logic  v, r;
  logic [31:0] pkts_sent, flits_sent, pkts_rcvd, flits_rcvd, errors;

  traffic_tile #(
    .MY_X(0), .MY_Y(0), .PAYLOAD_WORDS(3),
    .INJ_THRESH(200), .READY_THRESH(128),
    .GEN_SEED(32'h1234), .SINK_SEED(32'h99),
    .DST_MODE(1), .FIXED_DST(0)
  ) dut (
    .clk, .rst_n, .enable,
    .inj_flit(f), .inj_valid(v), .inj_ready(r),
    .ej_flit(f),  .ej_valid(v),  .ej_ready(r),
    .pkts_sent, .flits_sent, .pkts_rcvd, .flits_rcvd, .errors);

  initial begin
    #23 rst_n = 1'b1;
    repeat (20000) @(posedge clk);
    // stop the generator and let the last packet arrive
    @(negedge clk) enable = 1'b0;
    repeat (200) @(posedge clk);
    $display("sent=%0d rcvd=%0d flits=%0d/%0d errors=%0d",
             pkts_sent, pkts_rcvd, flits_sent, flits_rcvd, errors);
    if (errors == 0 && pkts_sent > 100 && pkts_sent == pkts_rcvd
        && flits_sent == flits_rcvd)
      $display("TB_TRAFFIC PASS");
    else
      $display("TB_TRAFFIC FAIL");
    $finish;
  end
endmodule
