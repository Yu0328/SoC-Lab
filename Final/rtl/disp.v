// HDMI 顯示控制器（AXI4 Master，只讀）：把 DDR 裡 320×240 的畫面放大 2 倍，用 640×480@60 送給 ADV7511
//
// 畫面記憶體：320×240 個 32-bit 像素 0x00RRGGBB，一行 1280 byte，起點 fb（128 byte 對齊）。
// 加解密 IP 直接對這塊記憶體加密，螢幕上看到的就是 DDR 裡真正的資料。
//
// 時脈：只用 100 MHz（板子上只有 FCLK0 有開），每 4 個 clock 一個像素 = 25 MHz（標準是 25.175，螢幕都吃）。
//   pclk 是暫存器輸出：資料在 pclk 下降時換，上升時 ADV7511 取樣，前後各有 20 ns。
// 行緩衝：兩行（ping-pong），每顯示兩條輸出線（同一條來源線）的第二條開頭，去讀下一條來源線
//   （160 beat = 10 個 16-beat burst），有 3200 個 clock 的時間，綽綽有餘。
// ADV7511 沒有接 DE 腳，要用 ADV7511 自己的 DE 產生器（I2C 設定，見 sw/axicrypt_drv.c）。
// 輸出格式：板子只接了 ADV7511 的 D[23:0]，24-bit RGB 要用到 D[35:28]（紅色），所以改送
//   YCbCr 4:2:2（BT.601）：d[23:16] = Y、d[15:8] = 偶數像素 Cb／奇數像素 Cr、d[7:0] = 0，
//   ADV7511 再用內建 CSC 轉回 RGB。畫面本來就水平放大 2 倍，一對像素同色，4:2:2 不會掉色彩。
module disp #(
    parameter VACT = 480, VFP = 10, VSW = 2, VBP = 33    // 模擬時把垂直縮短
) (
    input  wire        clk,
    input  wire        rstn,
    input  wire        en,
    input  wire [31:0] fb,
    input  wire [2:0]  order,       // bit0：Y／C 對調；bit1：Cb／Cr 先後對調（接錯時現場可以改）
    output reg  [23:0] d,
    output reg         hs,
    output reg         vs,
    output reg         pclk,
    output reg  [31:0] frames,

    output reg  [31:0] m_axi_araddr,
    output wire [7:0]  m_axi_arlen,
    output wire [2:0]  m_axi_arsize,
    output wire [1:0]  m_axi_arburst,
    output wire [3:0]  m_axi_arcache,
    output wire [2:0]  m_axi_arprot,
    output reg         m_axi_arvalid,
    input  wire        m_axi_arready,
    input  wire [63:0] m_axi_rdata,
    input  wire [1:0]  m_axi_rresp,
    input  wire        m_axi_rlast,
    input  wire        m_axi_rvalid,
    output wire        m_axi_rready
);
    localparam HACT = 640, HFP = 16, HSW = 96, HBP = 48;
    localparam HT = HACT + HFP + HSW + HBP;             // 800
    localparam VT = VACT + VFP + VSW + VBP;             // 525

    assign m_axi_arlen   = 8'd15;
    assign m_axi_arsize  = 3'd3;
    assign m_axi_arburst = 2'b01;
    assign m_axi_arcache = 4'b0011;
    assign m_axi_arprot  = 3'b000;
    assign m_axi_rready  = 1'b1;

    reg [1:0]  c;
    reg [9:0]  h, v;
    wire       pe = (c == 2'd3);

    // ---- 行緩衝（BRAM）：位址 {哪一條, beat 0..159} ----
    reg [63:0] lbuf [0:511];
    reg [8:0]  wa, ra;
    reg [63:0] rdat;
    always @(posedge clk) begin
        if (m_axi_rvalid) lbuf[wa] <= m_axi_rdata;
        rdat <= lbuf[ra];
    end

    // ---- 讀一條來源線：10 個 burst ----
    reg [3:0]  nar;                 // 還要送幾個 AR
    reg [31:0] faddr;
    wire [9:0] line = (v == VT - 1) ? 10'd0 : (v + 1) >> 1;
    wire       trig = pe && h == 0 && en && ((v == VT - 1) || (v[0] && v < VACT - 1));

    always @(posedge clk) begin
        if (!rstn) begin
            nar <= 0; m_axi_arvalid <= 0; m_axi_araddr <= 0; faddr <= 0; wa <= 0;
        end else begin
            if (trig) begin
                nar   <= 10;
                faddr <= fb + {line, 10'b0} + {line, 8'b0};     // line × 1280
                wa    <= {line[0], 8'd0};
            end else if (nar != 0 && (!m_axi_arvalid || m_axi_arready)) begin
                m_axi_araddr  <= faddr;
                m_axi_arvalid <= 1;
                faddr <= faddr + 128;
                nar   <= nar - 1;
            end else if (m_axi_arready)
                m_axi_arvalid <= 0;
            if (m_axi_rvalid && !trig) wa <= wa + 1;
        end
    end

    // ---- 掃描、輸出（全部延遲兩個像素，彼此對齊） ----
    reg        deA, hsA, vsA, xoA, phA;
    reg [7:0]  r, g, b;
    // RGB → YCbCr（BT.601 limited range）。pe 換 ra → BRAM 輸出 rdat → 暫存 r/g/b → 乘加 → 下一個 pe 輸出，剛好 4 個 clock
    // （BRAM 到乘加中間不加這一級，timing 差 0.2 ns）
    reg [15:0] yy, cb, cr;
    always @(posedge clk) begin
        {r, g, b} <= xoA ? rdat[55:32] : rdat[23:0];
        yy <= 16'd4224  + 66 * r + 129 * g + 25 * b;                 // (16 << 8) + 128
        cb <= 16'd32896 + 112 * b - 38 * r - 74 * g;                 // (128 << 8) + 128
        cr <= 16'd32896 + 112 * r - 94 * g - 18 * b;
    end
    wire [7:0] cc = (phA ^ order[1]) ? cr[15:8] : cb[15:8];

    always @(posedge clk) begin
        if (!rstn) begin
            c <= 0; h <= 0; v <= 0; pclk <= 0; frames <= 0;
            d <= 0; hs <= 1; vs <= 1; deA <= 0; hsA <= 1; vsA <= 1; xoA <= 0; phA <= 0; ra <= 0;
        end else begin
            c    <= c + 1;
            pclk <= (c == 2'd1) || (c == 2'd2);
            if (pe) begin
                // 第二級：輸出
                hs <= hsA;
                vs <= vsA;
                if (!deA || !en) d <= order[0] ? {8'd128, 8'd16, 8'd0} : {8'd16, 8'd128, 8'd0};  // 黑色 = Y 16、C 128，也要跟著 order 對調（不然 DE 產生器露出的邊緣會變綠）
                else if (order[0]) d <= {cc, yy[15:8], 8'd0};
                else               d <= {yy[15:8], cc, 8'd0};
                // 第一級：算行緩衝位址，下一個像素的時間內 BRAM 就讀好了
                deA <= (h < HACT) && (v < VACT);
                hsA <= ~((h >= HACT + HFP) && (h < HACT + HFP + HSW));
                vsA <= ~((v >= VACT + VFP) && (v < VACT + VFP + VSW));
                ra  <= {v[1], h[9:2]};          // 來源線 v/2 的奇偶決定哪一條緩衝；beat = (h/2)/2
                xoA <= h[1];                    // 一個 beat 兩個像素：(h/2) 是奇數 → 高 32 bit
                phA <= h[0];                    // 4:2:2：偶數像素送 Cb、奇數送 Cr
                // 計數器
                if (h == HT - 1) begin
                    h <= 0;
                    if (v == VT - 1) begin
                        v <= 0;
                        frames <= frames + 1;
                    end else
                        v <= v + 1;
                end else
                    h <= h + 1;
            end
        end
    end
endmodule
