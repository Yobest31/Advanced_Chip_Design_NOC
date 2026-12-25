// rr_arbiter.sv -- round-robin arbiter.
// The grant is combinational. When `advance` is high at the clock edge, the
// current winner becomes the lowest-priority requester.
module rr_arbiter #(
  parameter  int N     = 2,
  localparam int IDX_W = (N > 1) ? $clog2(N) : 1
) (
  input  logic             clk,
  input  logic             rst_n,
  input  logic [N-1:0]     req,
  input  logic             advance,
  output logic             gnt_valid,
  output logic [IDX_W-1:0] gnt_idx
);
  logic [IDX_W-1:0] first;    // highest-priority requester

  assign gnt_valid = |req;

  // Scan from lowest to highest priority; the last hit wins.
  // Index with the plain int: IDX_W'(int) is signed and could go negative.
  always_comb begin
    int k;
    gnt_idx = '0;
    for (int i = N - 1; i >= 0; i--) begin
      k = (int'(first) + i) % N;
      if (req[k]) gnt_idx = IDX_W'(k);
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n)
      first <= '0;
    else if (advance && gnt_valid)
      first <= (gnt_idx == IDX_W'(N - 1)) ? '0 : gnt_idx + 1'b1;
  end
endmodule
