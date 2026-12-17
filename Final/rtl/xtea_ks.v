// XTEA-CTR 亂數產生器：第 i 個輸出 = XTEA 加密 {v1 = 0, v0 = i}（key 128-bit，32 輪）
//
// 展開成 64 級 pipeline（每級做半輪：一次 Feistel），所以每個 clock 都能吐出一個 64-bit 亂數，
// 跟得上 DMA 一個 clock 一個 beat 的速度；代價是面積（64 級 × 64-bit 暫存器 + 每級 3 個加法器）。
// 亂數和資料無關（counter 模式），所以可以先算好等資料來；用全域 enable 停住整條 pipeline：
// 最後一級的亂數還沒被拿走（take）就整條不動。
// 規則同時存在 sim/model.py 的 xtea_ks()、sw/axicrypt.c 的 cpu_xtea()。
module xtea_ks (
    input  wire         clk,
    input  wire         clear,      // 開始新的一次：counter 歸零、pipeline 清空
    input  wire [127:0] key,        // {k3, k2, k1, k0}
    input  wire         take,       // 這個 clock 用掉了 ks
    output wire         valid,
    output wire [63:0]  ks          // {v1, v0}
);
    localparam N = 64;
    localparam [31:0] DELTA = 32'h9E37_79B9;

    reg [31:0] v0 [0:N];
    reg [31:0] v1 [0:N];
    reg        vld [0:N];
    reg [31:0] ctr;

    assign valid = vld[N];
    assign ks    = {v1[N], v0[N]};
    wire en = ~vld[N] | take;

    always @(posedge clk) begin
        if (clear) begin
            ctr    <= 0;
            vld[0] <= 0;
        end else if (en) begin
            v0[0]  <= ctr;
            v1[0]  <= 0;
            vld[0] <= 1;
            ctr    <= ctr + 1;
        end
    end

    genvar j;
    generate
        for (j = 0; j < N; j = j + 1) begin : st
            // 第 j/2 輪：偶數級更新 v0（用 sum = r·δ），奇數級更新 v1（用 sum = (r+1)·δ）
            localparam [31:0] S   = (j / 2 + j % 2) * DELTA;
            localparam integer KI = (j % 2 == 0) ? (S & 3) : ((S >> 11) & 3);
            wire [31:0] x  = (j % 2 == 0) ? v1[j] : v0[j];
            wire [31:0] f  = (((x << 4) ^ (x >> 5)) + x) ^ (S + key[KI*32 +: 32]);
            always @(posedge clk) begin
                if (clear)
                    vld[j+1] <= 0;
                else if (en) begin
                    vld[j+1] <= vld[j];
                    v0[j+1]  <= (j % 2 == 0) ? v0[j] + f : v0[j];
                    v1[j+1]  <= (j % 2 == 0) ? v1[j] : v1[j] + f;
                end
            end
        end
    endgenerate
endmodule
