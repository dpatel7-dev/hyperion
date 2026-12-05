// ═════════════════════════════════════════════════════
// HYPERION TPU: the tile, plus everything around it
//
// A computer (or a Raspberry Pi) sends it commands, one
// byte at a time. It keeps two matrices in its memory,
// multiplies them on the 8×8 tile, and sends the answer
// back. That's how Google's first TPU worked too: the
// host sends the numbers, the chip does the maths.
//
// Every command (host → Hyperion):
//   A5  command  length(2 bytes, low first)  payload  check
// Every answer (Hyperion → host):
//   5A  status   length(2 bytes, low first)  payload  check
// check = all the bytes after A5 / 5A, XORed together.
//
// Commands:
//   01 PING     → "HYP2", version, N, KMAX (2 bytes), clock MHz
//   10 LOAD_A   K columns of A, 8 bytes each (A[0][k]..A[7][k])
//   11 LOAD_B   K rows of B, 8 bytes each (B[k][0]..B[k][7])
//   20 MATMUL   C = A × B on the tile → clocks it took (4 bytes)
//   30 READ     mode, shift → C: 64 × int32, or 64 × int8
//               mode bit 0: ReLU (negatives become 0)
//               mode bit 1: int8 (round, shift right, clamp)
//   40 STATS    multiplies, multiply-adds, last clocks, errors,
//               link errors (4 × 4 bytes, then 2 + 2, low first)
//   50 LEDS     bit 7 on: show bits 5..0 on the LEDs
//   60 ECHO     sends the payload back (1..64 bytes)
// Status: 00 OK, E1 wrong check, E2 unknown command,
//   E3 wrong length, E4 A and B don't fit together,
//   E5 the command stopped halfway (timed out)
// ═════════════════════════════════════════════════════

module hyperion_tpu #(
    parameter N       = 8,
    parameter DSP_ROWS = N,          // tile rows that use the FPGA's multiplier blocks (see hyperion_tile.v)
    parameter KMAX    = 256,
    parameter CLK_MHZ = 27,
    parameter TIMEOUT = 1350000      // clocks with no byte mid-command before giving up (50 ms at 27 MHz)
) (
    input             clk,
    input             reset,
    // the commands, one byte at a time
    input      [7:0]  in_byte,
    input             in_valid,
    output            in_ready,     // it takes a byte when in_valid and in_ready are both 1
    // the answers, one byte at a time
    output reg [7:0]  out_byte = 0,
    output reg        out_valid = 0,
    input             out_ready,    // a byte goes when out_valid and out_ready are both 1
    // what it's doing, for lights
    output            receiving,
    output            computing,
    output            sending,
    output reg [15:0] errors = 0,
    output reg [7:0]  leds = 0,     // bit 7: the host wants these lights shown
    // bytes the board lost or got garbled on the wire, so the host can see it in STATS
    input      [15:0] link_errors
);

    localparam AW = $clog2(KMAX);

    // commands and answers
    localparam C_PING = 8'h01, C_LOAD_A = 8'h10, C_LOAD_B = 8'h11, C_MATMUL = 8'h20,
               C_READ = 8'h30, C_STATS = 8'h40, C_LEDS = 8'h50, C_ECHO = 8'h60;
    localparam OK = 8'h00, E_CHECK = 8'hE1, E_COMMAND = 8'hE2, E_LENGTH = 8'hE3, E_SHAPE = 8'hE4, E_TIMEOUT = 8'hE5;

    localparam S_SYNC = 4'd0, S_CMD = 4'd1, S_LEN0 = 4'd2, S_LEN1 = 4'd3, S_PAY = 4'd4, S_SKIP = 4'd5,
               S_CHK = 4'd6, S_EXEC = 4'd7, S_MM_CLEAR = 4'd8, S_MM_RUN = 4'd9, S_RESP = 4'd10;

    reg [3:0]  state = S_SYNC;
    reg [7:0]  cmd = 0, chk = 0, status = 0, err_later = 0;
    reg [15:0] len = 0, left = 0;
    reg [31:0] idle = 0;

    assign in_ready  = (state <= S_CHK);
    assign receiving = (state >= S_CMD && state <= S_CHK);
    assign computing = (state == S_MM_CLEAR || state == S_MM_RUN);
    assign sending   = (state == S_RESP);

    // ── the two matrices: one word of N bytes per k ──
    reg [8*N-1:0] a_mem [0:KMAX-1];
    reg [8*N-1:0] b_mem [0:KMAX-1];
    reg [8*N-1:0] word = 0, wr_data = 0, a_q = 0, b_q = 0;
    reg [AW-1:0]  wr_addr = 0, rd_addr = 0;
    reg           we_a = 0, we_b = 0;
    reg [AW:0]    waddr = 0, k_a = 0, k_b = 0, issued = 0;
    reg [3:0]     wbyte = 0;

    always @(posedge clk) begin
        if (we_a) a_mem[wr_addr] <= wr_data;
        if (we_b) b_mem[wr_addr] <= wr_data;
        a_q <= a_mem[rd_addr];
        b_q <= b_mem[rd_addr];
    end

    // ── the tile ──
    reg               tile_clear = 0, v1 = 0, v2 = 0;
    wire signed [31:0] tile_result;
    wire              tile_busy;
    wire [7:0]        rsel;
    hyperion_tile #(.N(N), .DSP_ROWS(DSP_ROWS)) tile (
        .clk(clk), .clear(tile_clear), .a_col(a_q), .b_row(b_q), .in_valid(v2),
        .sel(rsel), .result(tile_result), .busy(tile_busy)
    );

    // ── what the host set ──
    reg [7:0]  mode = 0, led_ask = 0;
    reg [4:0]  shift = 0;
    reg [7:0]  echo [0:63];
    reg [6:0]  echo_n = 0;

    // ── counts, for STATS ──
    reg [31:0] n_matmul = 0, n_macs = 0, last_clocks = 0, clocks = 0;

    // ── answers ──
    reg [15:0] plen = 0, ridx = 0;
    reg [7:0]  rchk = 0;
    reg [AW:0] k_said = 0;
    wire [15:0] k16 = k_said;          // K, as two bytes
    wire [15:0] pidx = ridx - 16'd4;
    wire        int8 = mode[1];

    // An answer from the tile goes through a short pipeline, one register a step, so no single clock has to
    // pick one of N×N totals AND round it AND clamp it (on an FPGA that was the slowest path in the chip):
    //   1 sel_q:     which total            2 res_q:   the total itself (the N×N-way choice)
    //   3 relu_q, scaled_q: ReLU, round + shift        4 sat8_q:  clamped to int8
    // The sender waits SETTLE clocks after each byte, so the pipeline has caught up before the next one goes.
    localparam SETTLE = 3'd5;
    reg [7:0] sel_q = 0;
    always @(posedge clk) sel_q <= int8 ? pidx[7:0] : pidx[9:2];
    assign rsel = sel_q;
    reg signed [31:0] res_q = 0, relu_q = 0, scaled_q = 0;
    reg        [7:0]  sat8_q = 0;
    wire signed [31:0] relu_v = (mode[0] && res_q[31]) ? 32'sd0 : res_q;
    wire signed [31:0] half   = (shift == 5'd0) ? 32'sd0 : (32'sd1 <<< (shift - 5'd1));
    always @(posedge clk) begin
        res_q    <= tile_result;
        relu_q   <= relu_v;
        scaled_q <= (relu_v + half) >>> shift;
        sat8_q   <= (scaled_q > 32'sd127) ? 8'h7F : (scaled_q < -32'sd128) ? 8'h80 : scaled_q[7:0];
    end
    reg [2:0] settle_n = 0;            // clocks since the answer's byte index last moved

    // the payload byte at pidx
    reg [7:0] pbyte;
    always @* begin
        pbyte = 8'h00;
        case (cmd)
            C_PING: case (pidx[3:0])
                4'd0: pbyte = "H";  4'd1: pbyte = "Y";  4'd2: pbyte = "P";  4'd3: pbyte = "2";
                4'd4: pbyte = 8'd2;                           // version
                4'd5: pbyte = N;
                4'd6: pbyte = KMAX & 8'hFF;
                4'd7: pbyte = (KMAX >> 8) & 8'hFF;
                4'd8: pbyte = CLK_MHZ;
                default: pbyte = 8'h00;
            endcase
            C_LOAD_A, C_LOAD_B: pbyte = pidx[0] ? k16[15:8] : k16[7:0];
            C_MATMUL: pbyte = last_clocks[8*pidx[1:0] +: 8];
            C_READ:   pbyte = int8 ? sat8_q : relu_q[8*pidx[1:0] +: 8];
            C_STATS: case (pidx[3:0])
                4'd0, 4'd1, 4'd2, 4'd3:   pbyte = n_matmul[8*pidx[1:0] +: 8];
                4'd4, 4'd5, 4'd6, 4'd7:   pbyte = n_macs[8*pidx[1:0] +: 8];
                4'd8, 4'd9, 4'd10, 4'd11: pbyte = last_clocks[8*pidx[1:0] +: 8];
                4'd12: pbyte = errors[7:0];
                4'd13: pbyte = errors[15:8];
                4'd14: pbyte = link_errors[7:0];
                4'd15: pbyte = link_errors[15:8];
                default: pbyte = 8'h00;
            endcase
            C_ECHO: pbyte = echo[pidx[5:0]];
            default: pbyte = 8'h00;
        endcase
    end

    wire [15:0] rlast = plen + 16'd4;     // ridx of the check byte
    reg  [7:0]  rbyte;
    always @* begin
        if (ridx == 16'd0)       rbyte = 8'h5A;
        else if (ridx == 16'd1)  rbyte = status;
        else if (ridx == 16'd2)  rbyte = plen[7:0];
        else if (ridx == 16'd3)  rbyte = plen[15:8];
        else if (ridx == rlast)  rbyte = rchk;
        else                     rbyte = pbyte;
    end

    // is this length right for this command?
    function length_ok(input [7:0] c, input [15:0] n);
        case (c)
            C_PING, C_MATMUL, C_STATS: length_ok = (n == 16'd0);
            C_LOAD_A, C_LOAD_B:        length_ok = (n != 16'd0) && ((n % N) == 0) && (n <= N * KMAX);
            C_READ:                    length_ok = (n == 16'd2);
            C_LEDS:                    length_ok = (n == 16'd1);
            C_ECHO:                    length_ok = (n != 16'd0) && (n <= 16'd64);
            default:                   length_ok = 1'b0;
        endcase
    endfunction
    function known(input [7:0] c);
        known = (c == C_PING || c == C_LOAD_A || c == C_LOAD_B || c == C_MATMUL ||
                 c == C_READ || c == C_STATS || c == C_LEDS || c == C_ECHO);
    endfunction

    wire        take    = in_valid && in_ready;
    wire [15:0] len_now = {in_byte, len[7:0]};

    always @(posedge clk) begin
        we_a <= 1'b0;
        we_b <= 1'b0;
        tile_clear <= 1'b0;
        if (state != S_RESP) settle_n <= 3'd0;
        if (reset) begin
            state <= S_SYNC; out_valid <= 1'b0; errors <= 0; leds <= 0;
            k_a <= 0; k_b <= 0; n_matmul <= 0; n_macs <= 0; last_clocks <= 0; v1 <= 0; v2 <= 0;
        end else begin
            // waiting too long in the middle of a command: give up on it
            if (state >= S_CMD && state <= S_CHK && !take) begin
                idle <= idle + 1;
                if (idle >= TIMEOUT) begin
                    if (state == S_PAY && cmd == C_LOAD_A) k_a <= 0;   // half-loaded: no good any more
                    if (state == S_PAY && cmd == C_LOAD_B) k_b <= 0;
                    status <= E_TIMEOUT; plen <= 0; errors <= errors + 1;
                    ridx <= 0; rchk <= 0; out_valid <= 1'b0; state <= S_RESP;
                end
            end else
                idle <= 0;

            case (state)
            S_SYNC: if (take && in_byte == 8'hA5) begin
                chk <= 0; state <= S_CMD;
            end
            S_CMD: if (take) begin
                cmd <= in_byte; chk <= in_byte; state <= S_LEN0;
            end
            S_LEN0: if (take) begin
                len[7:0] <= in_byte; chk <= chk ^ in_byte; state <= S_LEN1;
            end
            S_LEN1: if (take) begin
                len <= len_now; left <= len_now; chk <= chk ^ in_byte;
                wbyte <= 0; waddr <= 0; echo_n <= 0;
                if (known(cmd) && length_ok(cmd, len_now))
                    state <= (len_now == 16'd0) ? S_CHK : S_PAY;
                else begin
                    err_later <= known(cmd) ? E_LENGTH : E_COMMAND;
                    if (len_now <= N * KMAX)
                        state <= S_SKIP;                      // read the rest, then say what was wrong
                    else begin                                // far too long to read: say so now
                        status <= E_LENGTH; plen <= 0; errors <= errors + 1;
                        ridx <= 0; rchk <= 0; out_valid <= 1'b0; state <= S_RESP;
                    end
                end
            end
            S_PAY: if (take) begin
                chk <= chk ^ in_byte;
                left <= left - 1;
                case (cmd)
                    C_LOAD_A, C_LOAD_B: begin
                        word <= {in_byte, word[8*N-1:8]};
                        if (wbyte == N - 1) begin
                            wr_data <= {in_byte, word[8*N-1:8]};
                            wr_addr <= waddr[AW-1:0];
                            we_a <= (cmd == C_LOAD_A);
                            we_b <= (cmd == C_LOAD_B);
                            waddr <= waddr + 1;
                            wbyte <= 0;
                        end else
                            wbyte <= wbyte + 1;
                    end
                    C_READ: if (left == 16'd2) mode <= in_byte; else shift <= in_byte[4:0];
                    C_LEDS: led_ask <= in_byte;
                    C_ECHO: begin echo[echo_n[5:0]] <= in_byte; echo_n <= echo_n + 1; end
                    default: ;
                endcase
                if (left == 16'd1) state <= S_CHK;
            end
            S_SKIP: if (take) begin
                if (left == 16'd0) begin                      // that was its check byte
                    status <= err_later; plen <= 0; errors <= errors + 1;
                    ridx <= 0; rchk <= 0; out_valid <= 1'b0; state <= S_RESP;
                end else
                    left <= left - 1;
            end
            S_CHK: if (take) begin
                if (in_byte == chk)
                    state <= S_EXEC;
                else begin
                    if (cmd == C_LOAD_A) k_a <= 0;            // half-loaded: no good any more
                    if (cmd == C_LOAD_B) k_b <= 0;
                    status <= E_CHECK; plen <= 0; errors <= errors + 1;
                    ridx <= 0; rchk <= 0; out_valid <= 1'b0; state <= S_RESP;
                end
            end
            S_EXEC: begin
                status <= OK; ridx <= 0; rchk <= 0; out_valid <= 1'b0; state <= S_RESP;
                case (cmd)
                    C_PING:   plen <= 16'd9;
                    C_LOAD_A: begin k_a <= waddr; k_said <= waddr; plen <= 16'd2; end
                    C_LOAD_B: begin k_b <= waddr; k_said <= waddr; plen <= 16'd2; end
                    C_MATMUL: if (k_a == 0 || k_a != k_b) begin
                                  status <= E_SHAPE; plen <= 0; errors <= errors + 1;
                              end else begin
                                  tile_clear <= 1'b1; issued <= 0; clocks <= 0; state <= S_MM_CLEAR;
                              end
                    C_READ:   plen <= mode[1] ? N * N : 4 * N * N;
                    C_STATS:  plen <= 16'd16;
                    C_LEDS:   begin leds <= led_ask; plen <= 0; end
                    C_ECHO:   plen <= echo_n;
                    default:  plen <= 0;
                endcase
            end
            S_MM_CLEAR: begin                                 // every total back to 0
                clocks <= clocks + 1;
                state <= S_MM_RUN;
            end
            S_MM_RUN: begin                                   // read k = 0, 1, ... and feed the tile
                clocks <= clocks + 1;
                if (issued < k_a) begin
                    rd_addr <= issued[AW-1:0];
                    issued <= issued + 1;
                    v1 <= 1'b1;
                end else
                    v1 <= 1'b0;
                v2 <= v1;
                if (issued == k_a && !v1 && !v2 && !tile_busy) begin
                    last_clocks <= clocks;
                    n_matmul <= n_matmul + 1;
                    n_macs <= n_macs + N * N * k_a;
                    status <= OK; plen <= 16'd4; ridx <= 0; rchk <= 0; out_valid <= 1'b0; state <= S_RESP;
                end
            end
            S_RESP: begin                                     // send the answer, a byte at a time
                if (!out_valid) begin
                    if (settle_n == SETTLE) begin              // the answer pipeline has caught up
                        out_byte <= rbyte;
                        out_valid <= 1'b1;
                    end else
                        settle_n <= settle_n + 1'b1;
                end else if (out_ready) begin
                    out_valid <= 1'b0;
                    settle_n <= 3'd0;
                    if (ridx != 16'd0 && ridx != rlast) rchk <= rchk ^ out_byte;
                    if (ridx == rlast) state <= S_SYNC;
                    else ridx <= ridx + 1;
                end
            end
            default: state <= S_SYNC;
            endcase
        end
    end

endmodule
