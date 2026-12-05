`timescale 1ns/1ps
// ═════════════════════════════════════════════════════
// The Hyperion TPU, checked the way a computer would use
// it: commands in, answers out, byte by byte. Every
// answer's check byte is checked, every number compared
// with C = A × B worked out here. Then the mistakes a
// real host makes: a wrong check byte, a command it
// doesn't know, the wrong length, matrices that don't
// fit together, and a command that stops halfway.
// The host also pauses now and then before taking a
// byte, like a slow computer would.
// ═════════════════════════════════════════════════════
module hyperion_tpu_test;
    localparam N = 8, KMAX = 64, TIMEOUT = 3000;
    reg clk = 0;
    always #5 clk = ~clk;

    reg        reset = 1;
    reg  [7:0] in_byte = 0;
    reg        in_valid = 0;
    wire       in_ready;
    wire [7:0] out_byte;
    wire       out_valid;
    reg        out_ready = 0;
    wire       receiving, computing, sending;
    wire [15:0] errors;
    wire [7:0] leds;

    hyperion_tpu #(.N(N), .KMAX(KMAX), .CLK_MHZ(27), .TIMEOUT(TIMEOUT)) dut (
        .clk(clk), .reset(reset), .in_byte(in_byte), .in_valid(in_valid), .in_ready(in_ready),
        .out_byte(out_byte), .out_valid(out_valid), .out_ready(out_ready),
        .receiving(receiving), .computing(computing), .sending(sending), .errors(errors), .leds(leds),
        .link_errors(16'd517));

    // ── the host's side ──
    reg [7:0]  pay [0:4095];      // payload to send
    reg [7:0]  got [0:4095];      // the answer's payload
    integer    got_n, got_status, fails, checks, n_err;
    integer    i, j, k, t, v, K;
    reg [7:0]  c;
    reg signed [7:0] A [0:N*KMAX-1];   // A[i][k]
    reg signed [7:0] B [0:KMAX*N-1];   // B[k][j]
    integer    C [0:N*N-1];
    reg        slow = 0;               // pause before taking answer bytes sometimes

    // answer bytes arrive here as they go out
    reg [7:0]  rx [0:8191];
    integer    rx_n = 0, rx_at = 0;
    always @(posedge clk) begin
        if (out_valid && out_ready) begin rx[rx_n] <= out_byte; rx_n <= rx_n + 1; end
    end
    always @(negedge clk) out_ready <= slow ? ($random & 1) : 1'b1;

    task put(input [7:0] b);
        begin
            @(negedge clk); in_byte = b; in_valid = 1;
            while (!in_ready) @(negedge clk);
            @(negedge clk); in_valid = 0;
        end
    endtask

    task send(input [7:0] cmd, input integer n);
        reg [7:0] x;
        begin
            x = cmd ^ n[7:0] ^ n[15:8];
            put(8'hA5); put(cmd); put(n[7:0]); put(n[15:8]);
            for (i = 0; i < n; i = i + 1) begin put(pay[i]); x = x ^ pay[i]; end
            put(x);
        end
    endtask

    task next_byte(output [7:0] b);
        begin b = rx[rx_at]; rx_at = rx_at + 1; end
    endtask

    task answer;      // wait for a whole answer, and check it
        integer waited, len;
        reg [7:0] x, b;
        begin
            waited = 0;
            while (rx_n - rx_at < 4 && waited < 200000) begin @(negedge clk); waited = waited + 1; end
            if (rx_n - rx_at < 4) begin
                $display("  ✗ no answer came"); fails = fails + 1; got_status = -1; got_n = 0;
            end else begin
                next_byte(b);
                if (b !== 8'h5A) begin $display("  ✗ the answer starts with %h, not 5A", b); fails = fails + 1; end
                next_byte(b); got_status = b;
                next_byte(b); len = b;
                next_byte(b); len = len + 256 * b;
                x = got_status[7:0] ^ len[7:0] ^ len[15:8];
                while (rx_n - rx_at < len + 1 && waited < 400000) begin @(negedge clk); waited = waited + 1; end
                for (j = 0; j < len; j = j + 1) begin next_byte(b); got[j] = b; x = x ^ b; end
                got_n = len;
                next_byte(b);
                checks = checks + 1;
                if (b !== x) begin $display("  ✗ the answer's check byte is %h, should be %h", b, x); fails = fails + 1; end
            end
        end
    endtask

    task expect_status(input [7:0] want, input [8*40:1] what);
        begin
            answer;
            if (got_status !== want) begin
                $display("  ✗ %0s: status %h, should be %h", what, got_status[7:0], want); fails = fails + 1;
            end else
                $display("  ✓ %0s (status %h)", what, want);
        end
    endtask

    task load_random(input integer kk, input integer kb);   // A is 8 × kk, B is kb × 8
        begin
            K = kk;
            for (i = 0; i < N; i = i + 1) for (k = 0; k < kk; k = k + 1) A[i*KMAX + k] = $random;
            for (k = 0; k < kb; k = k + 1) for (j = 0; j < N; j = j + 1) B[k*N + j] = $random;
            for (k = 0; k < kk; k = k + 1) for (i = 0; i < N; i = i + 1) pay[k*N + i] = A[i*KMAX + k];
            send(8'h10, kk * N); expect_status(8'h00, "LOAD_A");
            if (got[0] + 256 * got[1] !== kk) begin $display("  ✗ LOAD_A says K = %0d", got[0] + 256 * got[1]); fails = fails + 1; end
            for (k = 0; k < kb; k = k + 1) for (j = 0; j < N; j = j + 1) pay[k*N + j] = B[k*N + j];
            send(8'h11, kb * N); expect_status(8'h00, "LOAD_B");
            for (i = 0; i < N; i = i + 1) for (j = 0; j < N; j = j + 1) begin
                C[i*N + j] = 0;
                for (k = 0; k < kk; k = k + 1) C[i*N + j] = C[i*N + j] + A[i*KMAX + k] * B[k*N + j];
            end
        end
    endtask

    task check_int32;
        integer bad;
        begin
            pay[0] = 8'd0; pay[1] = 8'd0;
            send(8'h30, 2); answer;
            bad = 0;
            if (got_status !== 0 || got_n !== 256) begin $display("  ✗ READ: status %h, %0d bytes", got_status[7:0], got_n); fails = fails + 1; end
            else for (t = 0; t < N*N; t = t + 1) begin
                v = got[4*t] | (got[4*t+1] << 8) | (got[4*t+2] << 16) | (got[4*t+3] << 24);
                if (v !== C[t]) begin bad = bad + 1; if (bad <= 3) $display("  ✗ C[%0d][%0d] = %0d, should be %0d", t / N, t % N, v, C[t]); end
            end
            if (bad) fails = fails + 1; else $display("  ✓ K = %0d: all 64 answers right (int32)", K);
        end
    endtask

    task check_int8(input integer relu, input integer sh);
        integer bad, want;
        begin
            pay[0] = 8'd2 | relu; pay[1] = sh;
            send(8'h30, 2); answer;
            bad = 0;
            if (got_status !== 0 || got_n !== 64) begin $display("  ✗ READ int8: status %h, %0d bytes", got_status[7:0], got_n); fails = fails + 1; end
            else for (t = 0; t < N*N; t = t + 1) begin
                want = (relu && C[t] < 0) ? 0 : C[t];
                if (sh > 0) want = (want + (1 << (sh - 1))) >>> sh;
                if (want > 127) want = 127;
                if (want < -128) want = -128;
                v = got[t]; if (v > 127) v = v - 256;
                if (v !== want) begin bad = bad + 1; if (bad <= 3) $display("  ✗ int8 C[%0d] = %0d, should be %0d", t, v, want); end
            end
            if (bad) fails = fails + 1; else $display("  ✓ ReLU %0d, shift %0d: all 64 int8 answers right", relu, sh);
        end
    endtask

    initial begin
        fails = 0; checks = 0;
        $display("══════════════════════════════════════════════════");
        $display("HYPERION TPU: commands in, answers out");
        $display("══════════════════════════════════════════════════");
        repeat (4) @(negedge clk);
        reset = 0;

        send(8'h01, 0); expect_status(8'h00, "PING");
        if (got_n !== 9 || got[0] !== "H" || got[1] !== "Y" || got[2] !== "P" || got[3] !== "2" || got[5] !== N || got[6] + 256 * got[7] !== KMAX || got[8] !== 27) begin
            $display("  ✗ PING said the wrong things"); fails = fails + 1;
        end else
            $display("  ✓ it says HYP2: version %0d, %0d×%0d tile, K up to %0d, %0d MHz", got[4], got[5], got[5], got[6] + 256 * got[7], got[8]);

        load_random(8, 8);
        send(8'h20, 0); expect_status(8'h00, "MATMUL");
        $display("    it took %0d clocks", got[0] + 256 * got[1]);
        check_int32;
        check_int8(0, 6);
        check_int8(1, 4);
        check_int8(1, 0);

        slow = 1;                                 // a slow host from here on
        load_random(KMAX, KMAX);
        send(8'h20, 0); expect_status(8'h00, "MATMUL (the biggest)");
        check_int32;
        load_random(1, 1);
        send(8'h20, 0); expect_status(8'h00, "MATMUL (K = 1)");
        check_int32;

        // the mistakes
        pay[0] = 8'h11;
        put(8'hA5); put(8'h60); put(8'h01); put(8'h00); put(8'h11); put(8'h00);   // ECHO, but the wrong check byte
        expect_status(8'hE1, "wrong check byte");
        send(8'h77, 0); expect_status(8'hE2, "unknown command");
        pay[0] = 8'd1; send(8'h01, 1); expect_status(8'hE3, "PING with a payload");
        pay[0] = 8'd1; send(8'h10, 3); expect_status(8'hE3, "LOAD_A, 3 bytes");
        load_random(4, 8);
        send(8'h20, 0); expect_status(8'hE4, "A and B don't fit");
        put(8'hA5); put(8'h10); put(8'h40); put(8'h00); put(8'h01); put(8'h02);   // then nothing
        repeat (TIMEOUT + 100) @(negedge clk);
        expect_status(8'hE5, "a command that stops");
        send(8'h01, 0); expect_status(8'h00, "PING again, fine after all that");

        for (i = 0; i < 5; i = i + 1) pay[i] = 8'h30 + i;
        send(8'h60, 5); expect_status(8'h00, "ECHO");
        if (got_n !== 5 || got[0] !== 8'h30 || got[4] !== 8'h34) begin $display("  ✗ ECHO sent back something else"); fails = fails + 1; end
        pay[0] = 8'h85; send(8'h50, 1); expect_status(8'h00, "LEDS");
        if (leds !== 8'h85) begin $display("  ✗ the LEDs are %h", leds); fails = fails + 1; end
        send(8'h40, 0); expect_status(8'h00, "STATS");
        n_err = got[12] + 256 * got[13];
        $display("    %0d multiplies, %0d multiply-adds, %0d mistakes counted", got[0], got[4] + 256 * got[5] + 65536 * got[6], n_err);
        if (got_n !== 16 || got[0] !== 3 || n_err !== 6 || got[14] + 256 * got[15] !== 517) begin
            $display("  ✗ STATS should say 3 multiplies, 6 mistakes and 517 link errors"); fails = fails + 1;
        end

        $display("  %0d answers, every check byte checked", checks);
        if (fails == 0) begin
            $display("  everything right ✓");
            $display("Hyperion TPU working!");
        end else
            $display("  ✗ %0d things wrong", fails);
        $finish;
    end

    initial begin
        #40_000_000;
        $display("  ✗ it never finished");
        $display("Timeout");
        $finish;
    end
endmodule
