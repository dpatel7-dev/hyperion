// ═════════════════════════════════════════════════════
// HYPERION TILE: the heart of a TPU
//
// An N×N grid of multiply-add cells (a "systolic
// array", like Google's TPU): 8×8 by default, 16×16 on
// the big boards. Each clock, every cell multiplies two
// 8-bit numbers and adds the answer to a 32-bit total:
// N×N multiply-adds every clock (256 at 16×16).
//
// It works out C = A × B, where A is N rows by K and
// B is K rows by N (K can be anything). Numbers flow in
// like a wave:
//
//          B[k][0] B[k][1] ...  (one row of B per clock,
//            ↓       ↓          column j starts j clocks late)
//   A[0][k] → [c00] → [c01] → ...
//   A[1][k] → [c10] → [c11] → ...   (row i starts i clocks late)
//
// so A[i][k] and B[k][j] meet in cell (i, j) at the same
// clock. Cell (i, j) ends up holding C[i][j]. Unlike the
// older systolic_array_8x8, which hands every cell its
// numbers at once, here each cell only talks to its
// neighbours: short wires, so it can run fast.
//
// How to use it:
//   1. clear for one clock (every total back to 0)
//   2. for k = 0 .. K-1: a_col = column k of A,
//      b_row = row k of B, in_valid = 1
//   3. wait until busy = 0 (2N clocks after the last k)
//   4. read C[i][j] with sel = i*N + j
//
// DSP_ROWS: an FPGA has a fixed number of multiplier
// blocks (a ULX3S 85F has 156). The first DSP_ROWS rows
// use them; the rest build their multipliers from plain
// logic, so a 16×16 tile (256 multipliers) still fits.
// The answers are exactly the same either way.
// ═════════════════════════════════════════════════════

module hyperion_tile #(
    parameter N = 8,
    parameter DSP_ROWS = N      // rows whose cells use the FPGA's multiplier blocks (the rest use logic)
) (
    input                   clk,
    input                   clear,      // start again: every total back to 0
    input  [8*N-1:0]        a_col,      // A[0][k] in bits 7:0, A[1][k] in 15:8, ...
    input  [8*N-1:0]        b_row,      // B[k][0] in bits 7:0, B[k][1] in 15:8, ...
    input                   in_valid,   // a_col and b_row hold step k
    input  [7:0]            sel,        // which answer to read: row * N + column
    output signed [31:0]    result,     // C[row][column]
    output                  busy        // numbers are still moving through the grid
);

    // ── the wave: row i of A starts i clocks late, column j of B starts j clocks late ──
    // (every row and column also waits one more clock, the same for all, so it lines up)
    wire [8*N-1:0] a_edge;   // what enters the left of row i
    wire [8*N-1:0] b_edge;   // what enters the top of column j
    genvar r, c;
    generate
        for (r = 0; r < N; r = r + 1) begin : feed
            reg [8*N-1:0] a_wait = 0, b_wait = 0;
            always @(posedge clk) begin
                a_wait <= {a_wait[8*N-9:0], (in_valid ? a_col[8*r +: 8] : 8'd0)};
                b_wait <= {b_wait[8*N-9:0], (in_valid ? b_row[8*r +: 8] : 8'd0)};
            end
            assign a_edge[8*r +: 8] = a_wait[8*r +: 8];   // r + 1 clocks late
            assign b_edge[8*r +: 8] = b_wait[8*r +: 8];
        end
    endgenerate

    // ── the grid: each cell passes A to the right and B down ──
    wire [8*N*(N+1)-1:0] a_bus;    // a_bus[(r*(N+1) + c)*8 +: 8] goes into cell (r, c)
    wire [8*(N+1)*N-1:0] b_bus;    // b_bus[(r*N + c)*8 +: 8] goes into cell (r, c)
    wire [32*N*N-1:0]    totals;   // totals[(r*N + c)*32 +: 32] is C[r][c]
    generate
        for (r = 0; r < N; r = r + 1) begin : row
            assign a_bus[(r*(N+1))*8 +: 8] = a_edge[8*r +: 8];
            for (c = 0; c < N; c = c + 1) begin : col
                if (r == 0) begin : top
                    assign b_bus[c*8 +: 8] = b_edge[8*c +: 8];
                end
                hyperion_pe #(.USE_DSP(r < DSP_ROWS ? 1 : 0)) pe (
                    .clk  (clk),
                    .clear(clear),
                    .a_in (a_bus[(r*(N+1) + c)*8 +: 8]),
                    .b_in (b_bus[(r*N + c)*8 +: 8]),
                    .a_out(a_bus[(r*(N+1) + c + 1)*8 +: 8]),
                    .b_out(b_bus[((r+1)*N + c)*8 +: 8]),
                    .total(totals[(r*N + c)*32 +: 32])
                );
            end
        end
    endgenerate

    assign result = totals[32*sel +: 32];

    // ── busy: the last numbers in take 2N clocks to reach the far corner ──
    reg [7:0] settle = 0;
    always @(posedge clk) begin
        if (in_valid)
            settle <= 2*N + 1;
        else if (settle != 0)
            settle <= settle - 1;
    end
    assign busy = in_valid || (settle != 0);

endmodule


// One cell: multiply what comes in, add it to the total, pass the numbers on.
module hyperion_pe #(
    parameter USE_DSP = 1        // 1: a multiplier block does the multiply; 0: plain logic does
) (
    input                   clk,
    input                   clear,
    input  [7:0]            a_in,
    input  [7:0]            b_in,
    output reg [7:0]        a_out = 0,
    output reg [7:0]        b_out = 0,
    output reg signed [31:0] total = 0
);
    wire signed [7:0]  a = a_in;
    wire signed [7:0]  b = b_in;
    wire signed [15:0] product;

    // the same product from adds: b = -128·b[7] + 64·b[6] + ... + b[0], so a × b is a sum of shifted a's
    function signed [15:0] mul_logic(input signed [7:0] x, input [7:0] y);
        integer i;
        reg signed [15:0] acc, xs;
        begin
            xs = x;
            acc = 16'sd0;
            for (i = 0; i < 7; i = i + 1)
                if (y[i]) acc = acc + (xs <<< i);
            if (y[7]) acc = acc - (xs <<< 7);
            mul_logic = acc;
        end
    endfunction

    generate
        if (USE_DSP) begin : dsp
            assign product = a * b;
        end else begin : lut
            assign product = mul_logic(a, b_in);
        end
    endgenerate

    always @(posedge clk) begin
        a_out <= a_in;
        b_out <= b_in;
        if (clear)
            total <= 32'sd0;
        else
            total <= total + {{16{product[15]}}, product};
    end
endmodule
