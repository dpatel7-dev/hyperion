`timescale 1ns/1ps
// ═════════════════════════════════════════════════════
// The Hyperion tile, checked: random matrices of
// different sizes, every one of the 64 answers compared
// with C = A × B worked out here, number by number.
// ═════════════════════════════════════════════════════
module hyperion_tile_test;
    localparam N = 8, KMAX = 256;
    reg clk = 0;
    always #5 clk = ~clk;

    reg              clear = 0, in_valid = 0;
    reg  [8*N-1:0]   a_col = 0, b_row = 0;
    reg  [7:0]       sel = 0;
    wire signed [31:0] result;
    wire             busy;

    // half the rows multiply with logic, half with multiplier blocks: both kinds are checked
    hyperion_tile #(.N(N), .DSP_ROWS(N / 2)) dut (.clk(clk), .clear(clear), .a_col(a_col), .b_row(b_row),
                                .in_valid(in_valid), .sel(sel), .result(result), .busy(busy));

    reg signed [7:0]  A [0:N*KMAX-1];     // A[i][k] at i*KMAX + k
    reg signed [7:0]  B [0:KMAX*N-1];     // B[k][j] at k*N + j
    integer expect_c [0:N*N-1];
    integer i, j, k, t, K, wrong, checked, trials, clocks;
    integer sizes [0:5];

    task run(input integer kk, input integer kind);
        integer x;
        begin
            K = kk;
            // the numbers: random, or the biggest and smallest there are
            for (i = 0; i < N; i = i + 1)
                for (k = 0; k < K; k = k + 1) begin
                    x = (kind == 1) ? -128 : (kind == 2) ? 127 : $random;
                    A[i*KMAX + k] = x;
                end
            for (k = 0; k < K; k = k + 1)
                for (j = 0; j < N; j = j + 1) begin
                    x = (kind == 1) ? -128 : (kind == 2) ? -128 : $random;
                    B[k*N + j] = x;
                end
            for (i = 0; i < N; i = i + 1)
                for (j = 0; j < N; j = j + 1) begin
                    expect_c[i*N + j] = 0;
                    for (k = 0; k < K; k = k + 1)
                        expect_c[i*N + j] = expect_c[i*N + j] + A[i*KMAX + k] * B[k*N + j];
                end
            // clear, then one column of A and one row of B per clock
            @(negedge clk) clear = 1;
            @(negedge clk) clear = 0;
            clocks = 0;
            for (k = 0; k < K; k = k + 1) begin
                for (i = 0; i < N; i = i + 1) begin
                    a_col[8*i +: 8] = A[i*KMAX + k];
                    b_row[8*i +: 8] = B[k*N + i];
                end
                in_valid = 1;
                @(negedge clk);
                clocks = clocks + 1;
            end
            in_valid = 0; a_col = 0; b_row = 0;
            while (busy) begin @(negedge clk); clocks = clocks + 1; end
            // every answer
            for (t = 0; t < N*N; t = t + 1) begin
                sel = t;
                #1;
                checked = checked + 1;
                if (result !== expect_c[t]) begin
                    wrong = wrong + 1;
                    if (wrong <= 5)
                        $display("  ✗ K=%0d C[%0d][%0d] = %0d, should be %0d", K, t / N, t % N, result, expect_c[t]);
                end
            end
            $display("  K = %0d: 64 answers checked, %0d clocks (%0d multiply-adds)", K, clocks, N*N*K);
            trials = trials + 1;
        end
    endtask

    initial begin
        wrong = 0; checked = 0; trials = 0;
        $display("══════════════════════════════════════════════════");
        $display("HYPERION TILE: 8×8 multiply-add grid");
        $display("══════════════════════════════════════════════════");
        run(1, 0);
        run(8, 0);
        run(37, 0);
        run(256, 0);
        run(256, 1);       // -128 × -128, 256 times: the biggest total there is
        run(64, 2);        // 127 × -128: the most negative
        run(5, 0);         // and once more, to show clear really clears
        $display("  %0d answers in %0d products, %0d wrong", checked, trials, wrong);
        if (wrong == 0) begin
            $display("  every answer right ✓");
            $display("Hyperion tile working!");
        end else
            $display("  ✗ %0d answers wrong", wrong);
        $finish;
    end

    initial begin
        #5_000_000;
        $display("  ✗ the tile never finished");
        $display("Timeout");
        $finish;
    end
endmodule
