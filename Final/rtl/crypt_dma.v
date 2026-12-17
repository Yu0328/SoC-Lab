// 加解密 DMA 引擎（AXI4 Master，64-bit）
//
// 從 base 開始共 num 個 beat（1 beat = 8 byte），讀進來 → XOR 亂數 → 寫回同一個位址。
//   - 讀和寫同時進行：讀到的資料先放進 64 beat 的 FIFO，FIFO 裡夠一個 burst 就開始寫回，
//     同時讀通道繼續讀下一批（AXI 的讀、寫通道本來就是分開的）。
//   - maxout：最多允許幾個 burst「已經送出讀取、但還沒收到寫回的 B response」。
//     maxout = 1 就退化成 v1 的「讀一批 → 寫一批 → 等 B → 再讀下一批」，同一個 bitstream 可以比較兩種做法。
//   - gap：每送出一個讀取 burst 之後停幾個 clock（慢動作 demo 用，平常是 0）。
//   - mode 0：LFSR（Galois，taps 0x80200003，初值 key[31:0]，每 32-bit word 走一步，和 v1 相容）
//     mode 1：XTEA-CTR（第 i 個 beat XOR XTEA_key({v1=0, v0=i})，見 xtea_ks.v）
// 規則同時存在 sim/model.py、sw/axicrypt.c，改一邊要三邊一起改。
// burst 必須是 2/4/8/16（其他值當 16），num 必須是 burst 的倍數，base 128 byte 對齊（driver 檢查）。
module crypt_dma (
    input  wire         clk,
    input  wire         rstn,
    input  wire         start,
    input  wire [31:0]  base,
    input  wire [19:0]  num,
    input  wire [4:0]   burst,
    input  wire [2:0]   maxout,
    input  wire [15:0]  gap,
    input  wire         mode,
    input  wire [127:0] key,
    output reg          busy,
    output reg          done,
    output reg  [31:0]  cycles,

    output reg  [31:0]  m_axi_araddr,
    output wire [7:0]   m_axi_arlen,
    output wire [2:0]   m_axi_arsize,
    output wire [1:0]   m_axi_arburst,
    output wire [3:0]   m_axi_arcache,
    output wire [2:0]   m_axi_arprot,
    output reg          m_axi_arvalid,
    input  wire         m_axi_arready,
    input  wire [63:0]  m_axi_rdata,
    input  wire [1:0]   m_axi_rresp,
    input  wire         m_axi_rlast,
    input  wire         m_axi_rvalid,
    output wire         m_axi_rready,
    output reg  [31:0]  m_axi_awaddr,
    output wire [7:0]   m_axi_awlen,
    output wire [2:0]   m_axi_awsize,
    output wire [1:0]   m_axi_awburst,
    output wire [3:0]   m_axi_awcache,
    output wire [2:0]   m_axi_awprot,
    output reg          m_axi_awvalid,
    input  wire         m_axi_awready,
    output wire [63:0]  m_axi_wdata,
    output wire [7:0]   m_axi_wstrb,
    output wire         m_axi_wlast,
    output wire         m_axi_wvalid,
    input  wire         m_axi_wready,
    input  wire [1:0]   m_axi_bresp,
    input  wire         m_axi_bvalid,
    output wire         m_axi_bready
);
    localparam DEPTH = 64;

    reg  [4:0]  blen;               // 這次的 burst 長度（beat）
    reg  [2:0]  lb;                 // log2(blen)
    reg  [2:0]  mo;
    reg  [15:0] gp, gap_cnt;
    reg  [19:0] nb;                 // 總共幾個 burst
    reg  [19:0] ar_cnt, aw_cnt, b_cnt;
    reg  [31:0] raddr, waddr;
    reg  [6:0]  rd_out;             // 已送出讀取、還沒收到的 beat（先在 FIFO 預留位置）
    reg  [6:0]  dcount;             // FIFO 裡的 beat
    reg  [5:0]  wp, rp;
    reg  [63:0] fifo [0:DEPTH-1];
    reg         wst;                // 0 = 等 FIFO 夠一個 burst，1 = 正在送 W
    reg  [4:0]  wbeat;
    reg         lmode;
    reg  [31:0] lfsr;

    // ---- 亂數來源 ----
    function [31:0] lstep(input [31:0] s);
        lstep = {1'b0, s[31:1]} ^ (s[0] ? 32'h8020_0003 : 32'h0);
    endfunction
    wire [31:0] l1 = lstep(lfsr);
    wire        ks_valid;
    wire [63:0] ks_x;
    wire [63:0] ks = lmode ? ks_x : {l1, lfsr};    // 低位 word 先用 lfsr，高位用走一步之後的

    assign m_axi_rready = busy & (~lmode | ks_valid);
    wire rbeat = m_axi_rvalid & m_axi_rready;

    xtea_ks u_xtea (
        .clk(clk), .clear(start), .key(key),
        .take(rbeat & lmode), .valid(ks_valid), .ks(ks_x)
    );

    // ---- AXI 固定欄位 ----
    assign m_axi_arlen   = blen - 1;
    assign m_axi_awlen   = blen - 1;
    assign m_axi_arsize  = 3'd3;            // 8 byte
    assign m_axi_awsize  = 3'd3;
    assign m_axi_arburst = 2'b01;           // INCR
    assign m_axi_awburst = 2'b01;
    assign m_axi_arcache = 4'b0011;
    assign m_axi_awcache = 4'b0011;
    assign m_axi_arprot  = 3'b000;
    assign m_axi_awprot  = 3'b000;
    assign m_axi_wstrb   = 8'hFF;
    assign m_axi_bready  = 1'b1;
    assign m_axi_wdata   = fifo[rp];
    assign m_axi_wvalid  = wst;             // 進 W 狀態時 FIFO 裡已經有整個 burst
    assign m_axi_wlast   = wst & (wbeat == blen - 1);
    wire wbeat_ok = m_axi_wvalid & m_axi_wready;

    wire [7:0] free   = DEPTH - dcount - rd_out;
    wire       can_ar = busy & ~m_axi_arvalid & (ar_cnt != nb) & (gap_cnt == 0) &
                        (free >= blen) & ((ar_cnt - b_cnt) < mo);
    wire       can_aw = busy & ~wst & ~m_axi_awvalid & (aw_cnt != nb) & (dcount >= blen);

    always @(posedge clk) begin
        if (rbeat) fifo[wp] <= m_axi_rdata ^ ks;
    end

    always @(posedge clk) begin
        if (!rstn) begin
            busy <= 0; done <= 0; cycles <= 0;
            m_axi_arvalid <= 0; m_axi_awvalid <= 0; m_axi_araddr <= 0; m_axi_awaddr <= 0;
            wst <= 0; wbeat <= 0; wp <= 0; rp <= 0; dcount <= 0; rd_out <= 0;
            ar_cnt <= 0; aw_cnt <= 0; b_cnt <= 0; gap_cnt <= 0;
            blen <= 16; lb <= 4; mo <= 1; gp <= 0; nb <= 0; raddr <= 0; waddr <= 0;
            lmode <= 0; lfsr <= 0;
        end else begin
            done <= 0;
            if (start && !busy) begin
                case (burst)
                    5'd2:    begin blen <= 2; lb <= 1; end
                    5'd4:    begin blen <= 4; lb <= 2; end
                    5'd8:    begin blen <= 8; lb <= 3; end
                    default: begin blen <= 16; lb <= 4; end
                endcase
                busy <= (num != 0); done <= (num == 0);
                mo <= (maxout == 0) ? 3'd1 : maxout;
                gp <= gap; gap_cnt <= 0; cycles <= 0;
                raddr <= base; waddr <= base;
                ar_cnt <= 0; aw_cnt <= 0; b_cnt <= 0;
                wp <= 0; rp <= 0; dcount <= 0; rd_out <= 0; wst <= 0; wbeat <= 0;
                lmode <= mode; lfsr <= key[31:0];
            end                                 // 忙的時候 start 無效
            // nb 要等 lb 更新完才算，所以晚一拍（第一個 AR 最快也在下一拍）
            if (busy && cycles == 0) nb <= num >> lb;

            if (busy) begin
                cycles <= cycles + 1;

                // ---- 讀取位址：送出時就在 FIFO 預留位置 ----
                if (gap_cnt != 0) gap_cnt <= gap_cnt - 1;
                if (can_ar && cycles != 0) begin
                    m_axi_araddr  <= raddr;
                    m_axi_arvalid <= 1;
                    raddr   <= raddr + {blen, 3'b000};
                    ar_cnt  <= ar_cnt + 1;
                    gap_cnt <= gp;
                end else if (m_axi_arready)
                    m_axi_arvalid <= 0;

                // ---- 讀取資料：XOR 之後進 FIFO（上面另一個 always） ----
                if (rbeat) begin
                    wp <= wp + 1;
                    if (!lmode) lfsr <= lstep(l1);
                end
                rd_out <= rd_out + ((can_ar && cycles != 0) ? blen : 0) - (rbeat ? 1 : 0);
                dcount <= dcount + (rbeat ? 1 : 0) - (wbeat_ok ? 1 : 0);

                // ---- 寫回：FIFO 夠一個 burst 才開始，AW 和 W 一起送 ----
                if (can_aw) begin
                    m_axi_awaddr  <= waddr;
                    m_axi_awvalid <= 1;
                    waddr  <= waddr + {blen, 3'b000};
                    aw_cnt <= aw_cnt + 1;
                    wst    <= 1;
                    wbeat  <= 0;
                end else if (m_axi_awready)
                    m_axi_awvalid <= 0;
                if (wbeat_ok) begin
                    rp    <= rp + 1;
                    wbeat <= wbeat + 1;
                    if (m_axi_wlast) wst <= 0;
                end

                // ---- B：全部寫完才算做完 ----
                if (m_axi_bvalid) begin
                    b_cnt <= b_cnt + 1;
                    if (b_cnt + 1 == nb) begin
                        busy <= 0;
                        done <= 1;
                    end
                end
            end
        end
    end
endmodule
