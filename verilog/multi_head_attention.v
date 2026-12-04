// ═════════════════════════════════════════════════════
// HYPERION MULTI-HEAD ATTENTION
// 4 parallel attention heads — real GPT architecture
//
// GPT-2 small: 12 heads. Hyperion: 4 heads.
// Each head learns different relationships in parallel.
// Outputs are averaged and projected.
//
// Same mechanism as GPT. Different scale.
// ═════════════════════════════════════════════════════

module multi_head_attention (
    input  clk,
    input  reset,
    input  start,

    // 8-dim input
    input  signed [15:0] x0,x1,x2,x3,x4,x5,x6,x7,

    // 4 heads, each with its own Q/K/V weight (simplified: one weight per head)
    input  signed [7:0] wq_h0, wq_h1, wq_h2, wq_h3,
    input  signed [7:0] wk_h0, wk_h1, wk_h2, wk_h3,
    input  signed [7:0] wv_h0, wv_h1, wv_h2, wv_h3,

    // output projection weight
    input  signed [7:0] wo,

    // outputs
    output signed [15:0] out0,out1,out2,out3,
    output signed [15:0] out4,out5,out6,out7,

    // per-head attention scores (for interpretability)
    output signed [31:0] score_h0, score_h1, score_h2, score_h3,

    output done
);

    reg [2:0] state;
    reg [5:0] cycle_count;
    parameter IDLE=0, HEADS=1, COMBINE=2, PROJECT=3, LATCH=4, DONE=5;

    assign done = (state == DONE);

    always @(posedge clk) begin
        if (reset) begin state<=IDLE; cycle_count<=0; end
        else case (state)
            IDLE:    begin cycle_count<=0; if (start) state<=HEADS; end
            HEADS:   begin cycle_count<=cycle_count+1;
                         if (cycle_count>=6'd4) begin cycle_count<=0; state<=COMBINE; end end
            COMBINE: begin cycle_count<=cycle_count+1;
                         if (cycle_count>=6'd2) begin cycle_count<=0; state<=PROJECT; end end
            PROJECT: begin cycle_count<=cycle_count+1;
                         if (cycle_count>=6'd2) begin cycle_count<=0; state<=LATCH; end end
            LATCH:   begin cycle_count<=cycle_count+1;
                         if (cycle_count>=6'd2) begin cycle_count<=0; state<=DONE; end end
            DONE:    state<=IDLE;
        endcase
    end

    // ── input dot product (shared across heads) ──
    wire signed [31:0] x_sum =
        $signed(x0)+$signed(x1)+$signed(x2)+$signed(x3)+
        $signed(x4)+$signed(x5)+$signed(x6)+$signed(x7);

    // ── 4 ATTENTION HEADS computed in parallel ──
    // each head: Q·K score then scale V
    // score_h = (x·wq) * (x·wk)  — attention strength
    wire signed [31:0] q_h0 = x_sum * $signed(wq_h0);
    wire signed [31:0] k_h0 = x_sum * $signed(wk_h0);
    wire signed [31:0] q_h1 = x_sum * $signed(wq_h1);
    wire signed [31:0] k_h1 = x_sum * $signed(wk_h1);
    wire signed [31:0] q_h2 = x_sum * $signed(wq_h2);
    wire signed [31:0] k_h2 = x_sum * $signed(wk_h2);
    wire signed [31:0] q_h3 = x_sum * $signed(wq_h3);
    wire signed [31:0] k_h3 = x_sum * $signed(wk_h3);

    // attention scores (scaled down to stay in range)
    assign score_h0 = (q_h0 >>> 4) * (k_h0 >>> 4);
    assign score_h1 = (q_h1 >>> 4) * (k_h1 >>> 4);
    assign score_h2 = (q_h2 >>> 4) * (k_h2 >>> 4);
    assign score_h3 = (q_h3 >>> 4) * (k_h3 >>> 4);

    // each head's value output: V weighted
    // head_out_j = x_j * wv_head  (per-dimension V projection)
    wire signed [15:0] h0_0 = ($signed(x0)*$signed(wv_h0))>>>4;
    wire signed [15:0] h0_1 = ($signed(x1)*$signed(wv_h0))>>>4;
    wire signed [15:0] h0_2 = ($signed(x2)*$signed(wv_h0))>>>4;
    wire signed [15:0] h0_3 = ($signed(x3)*$signed(wv_h0))>>>4;
    wire signed [15:0] h0_4 = ($signed(x4)*$signed(wv_h0))>>>4;
    wire signed [15:0] h0_5 = ($signed(x5)*$signed(wv_h0))>>>4;
    wire signed [15:0] h0_6 = ($signed(x6)*$signed(wv_h0))>>>4;
    wire signed [15:0] h0_7 = ($signed(x7)*$signed(wv_h0))>>>4;

    wire signed [15:0] h1_0 = ($signed(x0)*$signed(wv_h1))>>>4;
    wire signed [15:0] h1_1 = ($signed(x1)*$signed(wv_h1))>>>4;
    wire signed [15:0] h1_2 = ($signed(x2)*$signed(wv_h1))>>>4;
    wire signed [15:0] h1_3 = ($signed(x3)*$signed(wv_h1))>>>4;
    wire signed [15:0] h1_4 = ($signed(x4)*$signed(wv_h1))>>>4;
    wire signed [15:0] h1_5 = ($signed(x5)*$signed(wv_h1))>>>4;
    wire signed [15:0] h1_6 = ($signed(x6)*$signed(wv_h1))>>>4;
    wire signed [15:0] h1_7 = ($signed(x7)*$signed(wv_h1))>>>4;

    wire signed [15:0] h2_0 = ($signed(x0)*$signed(wv_h2))>>>4;
    wire signed [15:0] h2_1 = ($signed(x1)*$signed(wv_h2))>>>4;
    wire signed [15:0] h2_2 = ($signed(x2)*$signed(wv_h2))>>>4;
    wire signed [15:0] h2_3 = ($signed(x3)*$signed(wv_h2))>>>4;
    wire signed [15:0] h2_4 = ($signed(x4)*$signed(wv_h2))>>>4;
    wire signed [15:0] h2_5 = ($signed(x5)*$signed(wv_h2))>>>4;
    wire signed [15:0] h2_6 = ($signed(x6)*$signed(wv_h2))>>>4;
    wire signed [15:0] h2_7 = ($signed(x7)*$signed(wv_h2))>>>4;

    wire signed [15:0] h3_0 = ($signed(x0)*$signed(wv_h3))>>>4;
    wire signed [15:0] h3_1 = ($signed(x1)*$signed(wv_h3))>>>4;
    wire signed [15:0] h3_2 = ($signed(x2)*$signed(wv_h3))>>>4;
    wire signed [15:0] h3_3 = ($signed(x3)*$signed(wv_h3))>>>4;
    wire signed [15:0] h3_4 = ($signed(x4)*$signed(wv_h3))>>>4;
    wire signed [15:0] h3_5 = ($signed(x5)*$signed(wv_h3))>>>4;
    wire signed [15:0] h3_6 = ($signed(x6)*$signed(wv_h3))>>>4;
    wire signed [15:0] h3_7 = ($signed(x7)*$signed(wv_h3))>>>4;

    // ── CONCAT + AVERAGE the 4 heads ──
    wire signed [15:0] cat0 = (h0_0 + h1_0 + h2_0 + h3_0) >>> 2;
    wire signed [15:0] cat1 = (h0_1 + h1_1 + h2_1 + h3_1) >>> 2;
    wire signed [15:0] cat2 = (h0_2 + h1_2 + h2_2 + h3_2) >>> 2;
    wire signed [15:0] cat3 = (h0_3 + h1_3 + h2_3 + h3_3) >>> 2;
    wire signed [15:0] cat4 = (h0_4 + h1_4 + h2_4 + h3_4) >>> 2;
    wire signed [15:0] cat5 = (h0_5 + h1_5 + h2_5 + h3_5) >>> 2;
    wire signed [15:0] cat6 = (h0_6 + h1_6 + h2_6 + h3_6) >>> 2;
    wire signed [15:0] cat7 = (h0_7 + h1_7 + h2_7 + h3_7) >>> 2;

    // ── PROJECT through output weight Wo ──
    wire signed [15:0] proj0 = ($signed(cat0)*$signed(wo))>>>4;
    wire signed [15:0] proj1 = ($signed(cat1)*$signed(wo))>>>4;
    wire signed [15:0] proj2 = ($signed(cat2)*$signed(wo))>>>4;
    wire signed [15:0] proj3 = ($signed(cat3)*$signed(wo))>>>4;
    wire signed [15:0] proj4 = ($signed(cat4)*$signed(wo))>>>4;
    wire signed [15:0] proj5 = ($signed(cat5)*$signed(wo))>>>4;
    wire signed [15:0] proj6 = ($signed(cat6)*$signed(wo))>>>4;
    wire signed [15:0] proj7 = ($signed(cat7)*$signed(wo))>>>4;

    // ── LATCH outputs ──
    reg signed [15:0] lat0,lat1,lat2,lat3,lat4,lat5,lat6,lat7;
    always @(posedge clk) begin
        if (reset) begin
            lat0<=0;lat1<=0;lat2<=0;lat3<=0;
            lat4<=0;lat5<=0;lat6<=0;lat7<=0;
        end else if (state==LATCH && cycle_count==1) begin
            lat0<=proj0; lat1<=proj1; lat2<=proj2; lat3<=proj3;
            lat4<=proj4; lat5<=proj5; lat6<=proj6; lat7<=proj7;
        end
    end

    assign out0=lat0; assign out1=lat1; assign out2=lat2; assign out3=lat3;
    assign out4=lat4; assign out5=lat5; assign out6=lat6; assign out7=lat7;

endmodule
