// 期末專案 IP 頂層：AXI4-Lite Slave（暫存器）+ crypt_dma（AXI4 Master，加解密）+ disp（AXI4 Master，HDMI）
//
// 暫存器（offset，32-bit）
//   0x00 CTRL    W     bit0 = 1 → start（忙的時候寫入無效）
//   0x04 STATUS  R/W1C bit0 busy（唯讀）、bit1 done（寫 1 清除）
//   0x08 IER     RW    bit0 中斷開關；irq = IER & done（high level → IRQ_F2P[0]）
//   0x0C ADDR    RW    資料的實體位址（128 byte 對齊）
//   0x10 NUM     RW    資料量，單位 beat（8 byte），必須是 burst 的倍數
//   0x14 BURST   RW    2/4/8/16
//   0x18 MAXOUT  RW    1~4：最多幾個 burst 同時在路上（1 = v1 的讀完才寫）
//   0x1C GAP     RW    每送出一個讀取 burst 之後停幾個 clock（慢動作 demo）
//   0x20 MODE    RW    bit0：0 = LFSR、1 = XTEA-CTR
//   0x24~0x30 KEY0~3 RW XTEA 的 128-bit key；LFSR 只用 KEY0
//   0x34 CYCLES  R     上一次處理花了幾個 clock
//   0x38 LED     RW    [7:0]
//   0x3C IO      R     [4:0] 按鈕 {C, R, L, D, U}、[15:8] 指撥開關 SW7~0（都已同步）
//   0x40 FB      RW    HDMI 畫面記憶體的實體位址（128 byte 對齊）
//   0x44 DISP    RW    bit0 顯示開關、[3:1] 顏色順序（見 disp.v）
//   0x48 I2C     RW    bit0 SCL、bit1 SDA：寫 1 = 放開（外部上拉）、0 = 拉低；讀 [3:2] = 腳位實際的 {SDA, SCL}
//   0x4C FRAMES  R     HDMI 已經送出幾個畫面（確認顯示控制器有在跑）
// 七段顯示器直接顯示 SW3~0（要用第幾把 key），不經過軟體。
module crypt_ip #(
    parameter VACT = 480, VFP = 10, VSW = 2, VBP = 33
) (
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 aclk CLK" *)
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF s_axi:m_axi:v_axi, ASSOCIATED_RESET aresetn" *)
    input  wire        aclk,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 aresetn RST" *)
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
    input  wire        aresetn,
    // ---- AXI4-Lite Slave ----
    input  wire [6:0]  s_axi_awaddr,
    input  wire        s_axi_awvalid,
    output wire        s_axi_awready,
    input  wire [31:0] s_axi_wdata,
    input  wire [3:0]  s_axi_wstrb,
    input  wire        s_axi_wvalid,
    output wire        s_axi_wready,
    output wire [1:0]  s_axi_bresp,
    output reg         s_axi_bvalid,
    input  wire        s_axi_bready,
    input  wire [6:0]  s_axi_araddr,
    input  wire        s_axi_arvalid,
    output wire        s_axi_arready,
    output reg  [31:0] s_axi_rdata,
    output wire [1:0]  s_axi_rresp,
    output reg         s_axi_rvalid,
    input  wire        s_axi_rready,
    // ---- AXI4 Master：加解密（→ S_AXI_HP0） ----
    output wire [31:0] m_axi_araddr,
    output wire [7:0]  m_axi_arlen,
    output wire [2:0]  m_axi_arsize,
    output wire [1:0]  m_axi_arburst,
    output wire [3:0]  m_axi_arcache,
    output wire [2:0]  m_axi_arprot,
    output wire        m_axi_arvalid,
    input  wire        m_axi_arready,
    input  wire [63:0] m_axi_rdata,
    input  wire [1:0]  m_axi_rresp,
    input  wire        m_axi_rlast,
    input  wire        m_axi_rvalid,
    output wire        m_axi_rready,
    output wire [31:0] m_axi_awaddr,
    output wire [7:0]  m_axi_awlen,
    output wire [2:0]  m_axi_awsize,
    output wire [1:0]  m_axi_awburst,
    output wire [3:0]  m_axi_awcache,
    output wire [2:0]  m_axi_awprot,
    output wire        m_axi_awvalid,
    input  wire        m_axi_awready,
    output wire [63:0] m_axi_wdata,
    output wire [7:0]  m_axi_wstrb,
    output wire        m_axi_wlast,
    output wire        m_axi_wvalid,
    input  wire        m_axi_wready,
    input  wire [1:0]  m_axi_bresp,
    input  wire        m_axi_bvalid,
    output wire        m_axi_bready,
    // ---- AXI4 Master：HDMI 顯示（→ S_AXI_HP1），只讀；寫通道固定不用 ----
    output wire [31:0] v_axi_araddr,
    output wire [7:0]  v_axi_arlen,
    output wire [2:0]  v_axi_arsize,
    output wire [1:0]  v_axi_arburst,
    output wire [3:0]  v_axi_arcache,
    output wire [2:0]  v_axi_arprot,
    output wire        v_axi_arvalid,
    input  wire        v_axi_arready,
    input  wire [63:0] v_axi_rdata,
    input  wire [1:0]  v_axi_rresp,
    input  wire        v_axi_rlast,
    input  wire        v_axi_rvalid,
    output wire        v_axi_rready,
    output wire [31:0] v_axi_awaddr,
    output wire [7:0]  v_axi_awlen,
    output wire [2:0]  v_axi_awsize,
    output wire [1:0]  v_axi_awburst,
    output wire [3:0]  v_axi_awcache,
    output wire [2:0]  v_axi_awprot,
    output wire        v_axi_awvalid,
    input  wire        v_axi_awready,
    output wire [63:0] v_axi_wdata,
    output wire [7:0]  v_axi_wstrb,
    output wire        v_axi_wlast,
    output wire        v_axi_wvalid,
    input  wire        v_axi_wready,
    input  wire [1:0]  v_axi_bresp,
    input  wire        v_axi_bvalid,
    output wire        v_axi_bready,
    // ---- 板子 ----
    input  wire [4:0]  btn,                 // {C, R, L, D, U}
    input  wire [7:0]  sw,
    output wire [7:0]  led,
    output reg  [6:0]  seg,                 // {g,f,e,d,c,b,a}，共陽極：0 = 亮
    output wire [23:0] hdmi_d,
    output wire        hdmi_hs,
    output wire        hdmi_vs,
    output wire        hdmi_ck,
    // I2C：用 Xilinx 標準的 IIC 介面（_i／_o／_t），IOBUF 由 Vivado 在 wrapper 裡產生。
    // 直接寫 inout 的話，block design 會把它接成只能輸出的 OBUF（上板實測：放不開線、也讀不到）
    (* X_INTERFACE_INFO = "xilinx.com:interface:iic:1.0 iic SCL_I" *) input  wire iic_scl_i,
    (* X_INTERFACE_INFO = "xilinx.com:interface:iic:1.0 iic SCL_O" *) output wire iic_scl_o,
    (* X_INTERFACE_INFO = "xilinx.com:interface:iic:1.0 iic SCL_T" *) output wire iic_scl_t,
    (* X_INTERFACE_INFO = "xilinx.com:interface:iic:1.0 iic SDA_I" *) input  wire iic_sda_i,
    (* X_INTERFACE_INFO = "xilinx.com:interface:iic:1.0 iic SDA_O" *) output wire iic_sda_o,
    (* X_INTERFACE_INFO = "xilinx.com:interface:iic:1.0 iic SDA_T" *) output wire iic_sda_t,
    (* X_INTERFACE_INFO = "xilinx.com:signal:interrupt:1.0 irq INTERRUPT" *)
    (* X_INTERFACE_PARAMETER = "SENSITIVITY LEVEL_HIGH" *)
    output wire        irq
);
    reg  [31:0] addr_r, fb_r, key0, key1, key2, key3;
    reg  [19:0] num_r;
    reg  [15:0] gap_r;
    reg  [4:0]  burst_r;
    reg  [2:0]  maxout_r;
    reg  [7:0]  led_r;
    reg  [3:0]  disp_r;
    reg  [7:0]  seg_r;                      // 0x50：bit7 = 手動，bit6:0 直接送到七段（除錯用）
    reg  [1:0]  i2c_r;
    reg         mode_r, ier, done_f, start;
    reg  [12:0] io_s1, io_s2;               // {sw, btn} 兩級同步
    reg  [1:0]  i2c_s1, i2c_s2;
    wire        busy, done;
    wire [31:0] cycles, frames;

    // ---- AXI4-Lite：寫法同 HW2_rtl/btn_led_axi.v ----
    wire wr = s_axi_awvalid & s_axi_wvalid & ~s_axi_bvalid;
    assign s_axi_awready = wr;
    assign s_axi_wready  = wr;
    assign s_axi_bresp   = 2'b00;
    assign s_axi_arready = ~s_axi_rvalid;
    assign s_axi_rresp   = 2'b00;
    assign led = led_r;
    assign irq = ier & done_f;

    // I2C（ADV7511 設定用，driver 用軟體 bit-bang）：只會拉低或放開
    assign iic_scl_o = 1'b0;
    assign iic_sda_o = 1'b0;
    assign iic_scl_t = i2c_r[0];            // T = 1：三態（放開）
    assign iic_sda_t = i2c_r[1];

    always @(posedge aclk) begin
        if (!aresetn) begin
            addr_r <= 0; fb_r <= 0; num_r <= 0; burst_r <= 16; maxout_r <= 4; gap_r <= 0;
            mode_r <= 1; key0 <= 0; key1 <= 0; key2 <= 0; key3 <= 0;
            led_r <= 0; disp_r <= 0; seg_r <= 0; i2c_r <= 2'b11; ier <= 0; done_f <= 0; start <= 0;
            io_s1 <= 0; io_s2 <= 0; i2c_s1 <= 2'b11; i2c_s2 <= 2'b11;
            s_axi_bvalid <= 0; s_axi_rvalid <= 0; s_axi_rdata <= 0;
        end else begin
            start <= 0;
            io_s1 <= {sw, btn}; io_s2 <= io_s1;
            i2c_s1 <= {iic_sda_i, iic_scl_i}; i2c_s2 <= i2c_s1;
            if (done) done_f <= 1;

            if (wr)
                case (s_axi_awaddr[6:2])
                    5'h00: start    <= s_axi_wdata[0] & ~busy;
                    5'h01: if (s_axi_wdata[1]) done_f <= 0;       // W1C
                    5'h02: ier      <= s_axi_wdata[0];
                    5'h03: addr_r   <= {s_axi_wdata[31:7], 7'b0};
                    5'h04: num_r    <= s_axi_wdata[19:0];
                    5'h05: burst_r  <= s_axi_wdata[4:0];
                    5'h06: maxout_r <= s_axi_wdata[2:0];
                    5'h07: gap_r    <= s_axi_wdata[15:0];
                    5'h08: mode_r   <= s_axi_wdata[0];
                    5'h09: key0     <= s_axi_wdata;
                    5'h0A: key1     <= s_axi_wdata;
                    5'h0B: key2     <= s_axi_wdata;
                    5'h0C: key3     <= s_axi_wdata;
                    5'h0E: led_r    <= s_axi_wdata[7:0];
                    5'h10: fb_r     <= {s_axi_wdata[31:7], 7'b0};
                    5'h11: disp_r   <= s_axi_wdata[3:0];
                    5'h12: i2c_r    <= s_axi_wdata[1:0];
                    5'h14: seg_r    <= s_axi_wdata[7:0];
                    default: ;
                endcase

            if (wr)                s_axi_bvalid <= 1;
            else if (s_axi_bready) s_axi_bvalid <= 0;

            if (s_axi_arvalid && s_axi_arready) begin
                s_axi_rvalid <= 1;
                case (s_axi_araddr[6:2])
                    5'h01: s_axi_rdata <= {30'd0, done_f, busy};
                    5'h02: s_axi_rdata <= {31'd0, ier};
                    5'h03: s_axi_rdata <= addr_r;
                    5'h04: s_axi_rdata <= {12'd0, num_r};
                    5'h05: s_axi_rdata <= {27'd0, burst_r};
                    5'h06: s_axi_rdata <= {29'd0, maxout_r};
                    5'h07: s_axi_rdata <= {16'd0, gap_r};
                    5'h08: s_axi_rdata <= {31'd0, mode_r};
                    5'h09: s_axi_rdata <= key0;
                    5'h0A: s_axi_rdata <= key1;
                    5'h0B: s_axi_rdata <= key2;
                    5'h0C: s_axi_rdata <= key3;
                    5'h0D: s_axi_rdata <= cycles;
                    5'h0E: s_axi_rdata <= {24'd0, led_r};
                    5'h0F: s_axi_rdata <= {16'd0, io_s2[12:5], 3'd0, io_s2[4:0]};
                    5'h10: s_axi_rdata <= fb_r;
                    5'h11: s_axi_rdata <= {28'd0, disp_r};
                    5'h12: s_axi_rdata <= {28'd0, i2c_s2, i2c_r};
                    5'h13: s_axi_rdata <= frames;
                    5'h14: s_axi_rdata <= {24'd0, seg_r};
                    default: s_axi_rdata <= 0;
                endcase
            end else if (s_axi_rready)
                s_axi_rvalid <= 0;
        end
    end

    // ---- 七段顯示器：SW3~0 → 0~F ----
    always @(posedge aclk) begin
        if (seg_r[7]) seg <= seg_r[6:0];
        else case (io_s2[8:5])
            4'h0: seg <= ~7'h3F; 4'h1: seg <= ~7'h06; 4'h2: seg <= ~7'h5B; 4'h3: seg <= ~7'h4F;
            4'h4: seg <= ~7'h66; 4'h5: seg <= ~7'h6D; 4'h6: seg <= ~7'h7D; 4'h7: seg <= ~7'h07;
            4'h8: seg <= ~7'h7F; 4'h9: seg <= ~7'h6F; 4'hA: seg <= ~7'h77; 4'hB: seg <= ~7'h7C;
            4'hC: seg <= ~7'h39; 4'hD: seg <= ~7'h5E; 4'hE: seg <= ~7'h79; default: seg <= ~7'h71;
        endcase
    end

    crypt_dma u_dma (
        .clk(aclk), .rstn(aresetn), .start(start),
        .base(addr_r), .num(num_r), .burst(burst_r), .maxout(maxout_r), .gap(gap_r),
        .mode(mode_r), .key({key3, key2, key1, key0}),
        .busy(busy), .done(done), .cycles(cycles),
        .m_axi_araddr(m_axi_araddr), .m_axi_arlen(m_axi_arlen), .m_axi_arsize(m_axi_arsize),
        .m_axi_arburst(m_axi_arburst), .m_axi_arcache(m_axi_arcache), .m_axi_arprot(m_axi_arprot),
        .m_axi_arvalid(m_axi_arvalid), .m_axi_arready(m_axi_arready),
        .m_axi_rdata(m_axi_rdata), .m_axi_rresp(m_axi_rresp), .m_axi_rlast(m_axi_rlast),
        .m_axi_rvalid(m_axi_rvalid), .m_axi_rready(m_axi_rready),
        .m_axi_awaddr(m_axi_awaddr), .m_axi_awlen(m_axi_awlen), .m_axi_awsize(m_axi_awsize),
        .m_axi_awburst(m_axi_awburst), .m_axi_awcache(m_axi_awcache), .m_axi_awprot(m_axi_awprot),
        .m_axi_awvalid(m_axi_awvalid), .m_axi_awready(m_axi_awready),
        .m_axi_wdata(m_axi_wdata), .m_axi_wstrb(m_axi_wstrb), .m_axi_wlast(m_axi_wlast),
        .m_axi_wvalid(m_axi_wvalid), .m_axi_wready(m_axi_wready),
        .m_axi_bresp(m_axi_bresp), .m_axi_bvalid(m_axi_bvalid), .m_axi_bready(m_axi_bready)
    );

    disp #(.VACT(VACT), .VFP(VFP), .VSW(VSW), .VBP(VBP)) u_disp (
        .clk(aclk), .rstn(aresetn), .en(disp_r[0]), .fb(fb_r), .order(disp_r[3:1]),
        .d(hdmi_d), .hs(hdmi_hs), .vs(hdmi_vs), .pclk(hdmi_ck), .frames(frames),
        .m_axi_araddr(v_axi_araddr), .m_axi_arlen(v_axi_arlen), .m_axi_arsize(v_axi_arsize),
        .m_axi_arburst(v_axi_arburst), .m_axi_arcache(v_axi_arcache), .m_axi_arprot(v_axi_arprot),
        .m_axi_arvalid(v_axi_arvalid), .m_axi_arready(v_axi_arready),
        .m_axi_rdata(v_axi_rdata), .m_axi_rresp(v_axi_rresp), .m_axi_rlast(v_axi_rlast),
        .m_axi_rvalid(v_axi_rvalid), .m_axi_rready(v_axi_rready)
    );
    assign v_axi_awaddr = 0; assign v_axi_awlen = 0; assign v_axi_awsize = 3'd3; assign v_axi_awburst = 2'b01;
    assign v_axi_awcache = 4'b0011; assign v_axi_awprot = 0; assign v_axi_awvalid = 0;
    assign v_axi_wdata = 0; assign v_axi_wstrb = 0; assign v_axi_wlast = 0; assign v_axi_wvalid = 0;
    assign v_axi_bready = 1'b1;
endmodule
