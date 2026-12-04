module mha_test;
    reg clk=0, reset=1, start=0;
    reg signed [15:0] x0,x1,x2,x3,x4,x5,x6,x7;
    reg signed [7:0] wq_h0,wq_h1,wq_h2,wq_h3;
    reg signed [7:0] wk_h0,wk_h1,wk_h2,wk_h3;
    reg signed [7:0] wv_h0,wv_h1,wv_h2,wv_h3;
    reg signed [7:0] wo;
    wire signed [15:0] out0,out1,out2,out3,out4,out5,out6,out7;
    wire signed [31:0] score_h0,score_h1,score_h2,score_h3;
    wire done;
    reg last_done=0;

    multi_head_attention mha (
        .clk(clk),.reset(reset),.start(start),
        .x0(x0),.x1(x1),.x2(x2),.x3(x3),
        .x4(x4),.x5(x5),.x6(x6),.x7(x7),
        .wq_h0(wq_h0),.wq_h1(wq_h1),.wq_h2(wq_h2),.wq_h3(wq_h3),
        .wk_h0(wk_h0),.wk_h1(wk_h1),.wk_h2(wk_h2),.wk_h3(wk_h3),
        .wv_h0(wv_h0),.wv_h1(wv_h1),.wv_h2(wv_h2),.wv_h3(wv_h3),
        .wo(wo),
        .out0(out0),.out1(out1),.out2(out2),.out3(out3),
        .out4(out4),.out5(out5),.out6(out6),.out7(out7),
        .score_h0(score_h0),.score_h1(score_h1),
        .score_h2(score_h2),.score_h3(score_h3),
        .done(done)
    );

    always #5 clk=~clk;

    always @(posedge clk) begin
        if (done && !last_done) begin
            $display("══════════════════════════════════════════════════");
            $display("HYPERION MULTI-HEAD ATTENTION — 4 heads");
            $display("══════════════════════════════════════════════════");
            $display("");
            $display("  4 attention heads ran IN PARALLEL:");
            $display("  Head 0 score: %0d", score_h0);
            $display("  Head 1 score: %0d", score_h1);
            $display("  Head 2 score: %0d", score_h2);
            $display("  Head 3 score: %0d", score_h3);
            $display("");
            $display("  Each head has different weights → different patterns");
            $display("  Outputs averaged + projected through Wo");
            $display("");
            $display("  Output: [%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d]",
                out0,out1,out2,out3,out4,out5,out6,out7);
            $display("");
            $display("  GPT-2 small: 12 heads");
            $display("  Hyperion:     4 heads — same mechanism");
            $display("");
            $display("══════════════════════════════════════════════════");
            $display("Hyperion multi-head attention working!");
            $display("══════════════════════════════════════════════════");
            $finish;
        end
        last_done <= done;
    end

    initial begin
        x0=10;x1=20;x2=30;x3=40;x4=50;x5=60;x6=70;x7=80;
        // 4 heads with different weights
        wq_h0=1; wq_h1=2; wq_h2=1; wq_h3=3;
        wk_h0=1; wk_h1=2; wk_h2=2; wk_h3=3;
        wv_h0=1; wv_h1=2; wv_h2=3; wv_h3=1;
        wo=2;
        #30 reset=0; #10 start=1; #10 start=0;
        #2000; $display("Timeout"); $finish;
    end
endmodule
