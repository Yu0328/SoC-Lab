// crypt_ip 的 testbench
//   - CPU 端：AXI4-Lite 讀寫暫存器（task）
//   - DDR 端：兩個 AXI slave 記憶體模型（HP0 給加解密、HP1 給顯示），共用同一塊記憶體
//       * 可以同時收很多個 AR／AW（outstanding），讀取有固定延遲 LAT（模擬 DDR），ready／valid 再加隨機延遲
//       * 檢查：arlen ≤ 15、size = 8 byte、不跨 4 KB、只碰資料範圍、同時在路上的 burst 不超過 MAXOUT
//   - 加解密：LFSR、XTEA × 各種 burst／maxout，結果和 model.py 逐 beat 比對；同一把 key 再做一次要還原
//   - 顯示：畫面記憶體放已知圖案，比對 HDMI 輸出的每一個像素和 hsync 寬度
//   - 中斷、I2C 腳、七段顯示器
`timescale 1ns/1ps
module tb;
    localparam MEMB  = 32'h1000_0000;
    localparam DATA  = MEMB + 32'h1000;     // 加解密資料（256 beat）
    localparam FB    = MEMB + 32'h4000;     // 畫面記憶體（模擬時只有 4 條來源線）
    localparam N     = 256;
    localparam LAT   = 24;                  // 讀取延遲（clock）
    localparam VACT  = 8, VFP = 1, VSW = 1, VBP = 2;

    reg clk = 0, rstn = 0;
    always #5 clk = ~clk;
    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    // ---- AXI-Lite ----
    reg  [6:0]  awaddr, araddr;
    reg  [31:0] wdata;
    reg         awvalid = 0, wvalid = 0, bready = 0, arvalid = 0, rready = 0;
    wire        awready, wready, bvalid, arready, rvalid;
    wire [31:0] rdata;
    // ---- 板子 ----
    reg  [4:0]  btn = 0;
    reg  [7:0]  sw = 0;
    wire [7:0]  led;
    wire [6:0]  seg;
    wire [23:0] hd;
    wire        hhs, hvs, hclk, irq;
    wire        scl, sda;
    wire        scl_o, scl_t, sda_o, sda_t;
    assign scl = scl_t ? 1'bz : scl_o;      // 板子上的 IOBUF
    assign sda = sda_t ? 1'bz : sda_o;
    pullup (scl);
    pullup (sda);

    // ---- 兩個 master port ----
    wire [31:0] a_araddr, a_awaddr, v_araddr;
    wire [7:0]  a_arlen, a_awlen, v_arlen;
    wire [2:0]  a_arsize, a_awsize, v_arsize;
    wire        a_arvalid, a_rready, a_awvalid, a_wvalid, a_wlast, a_bready, v_arvalid, v_rready;
    wire [63:0] a_wdata;
    wire [7:0]  a_wstrb;
    reg         a_arready = 0, a_rvalid = 0, a_rlast = 0, a_awready = 0, a_wready = 0, a_bvalid = 0;
    reg         v_arready = 0, v_rvalid = 0, v_rlast = 0;
    reg  [63:0] a_rdata = 0, v_rdata = 0;

    crypt_ip #(.VACT(VACT), .VFP(VFP), .VSW(VSW), .VBP(VBP)) dut (
        .aclk(clk), .aresetn(rstn),
        .s_axi_awaddr(awaddr), .s_axi_awvalid(awvalid), .s_axi_awready(awready),
        .s_axi_wdata(wdata), .s_axi_wstrb(4'hF), .s_axi_wvalid(wvalid), .s_axi_wready(wready),
        .s_axi_bresp(), .s_axi_bvalid(bvalid), .s_axi_bready(bready),
        .s_axi_araddr(araddr), .s_axi_arvalid(arvalid), .s_axi_arready(arready),
        .s_axi_rdata(rdata), .s_axi_rresp(), .s_axi_rvalid(rvalid), .s_axi_rready(rready),
        .m_axi_araddr(a_araddr), .m_axi_arlen(a_arlen), .m_axi_arsize(a_arsize), .m_axi_arburst(),
        .m_axi_arcache(), .m_axi_arprot(), .m_axi_arvalid(a_arvalid), .m_axi_arready(a_arready),
        .m_axi_rdata(a_rdata), .m_axi_rresp(2'b00), .m_axi_rlast(a_rlast), .m_axi_rvalid(a_rvalid),
        .m_axi_rready(a_rready),
        .m_axi_awaddr(a_awaddr), .m_axi_awlen(a_awlen), .m_axi_awsize(a_awsize), .m_axi_awburst(),
        .m_axi_awcache(), .m_axi_awprot(), .m_axi_awvalid(a_awvalid), .m_axi_awready(a_awready),
        .m_axi_wdata(a_wdata), .m_axi_wstrb(a_wstrb), .m_axi_wlast(a_wlast), .m_axi_wvalid(a_wvalid),
        .m_axi_wready(a_wready), .m_axi_bresp(2'b00), .m_axi_bvalid(a_bvalid), .m_axi_bready(a_bready),
        .v_axi_araddr(v_araddr), .v_axi_arlen(v_arlen), .v_axi_arsize(v_arsize), .v_axi_arburst(),
        .v_axi_arcache(), .v_axi_arprot(), .v_axi_arvalid(v_arvalid), .v_axi_arready(v_arready),
        .v_axi_rdata(v_rdata), .v_axi_rresp(2'b00), .v_axi_rlast(v_rlast), .v_axi_rvalid(v_rvalid),
        .v_axi_rready(v_rready),
        .v_axi_awaddr(), .v_axi_awlen(), .v_axi_awsize(), .v_axi_awburst(), .v_axi_awcache(),
        .v_axi_awprot(), .v_axi_awvalid(), .v_axi_awready(1'b0), .v_axi_wdata(), .v_axi_wstrb(),
        .v_axi_wlast(), .v_axi_wvalid(), .v_axi_wready(1'b0), .v_axi_bresp(2'b00),
        .v_axi_bvalid(1'b0), .v_axi_bready(),
        .btn(btn), .sw(sw), .led(led), .seg(seg),
        .hdmi_d(hd), .hdmi_hs(hhs), .hdmi_vs(hvs), .hdmi_ck(hclk),
        .iic_scl_i(scl), .iic_scl_o(scl_o), .iic_scl_t(scl_t), .iic_sda_i(sda), .iic_sda_o(sda_o), .iic_sda_t(sda_t),
        .irq(irq)
    );

    // ================= 記憶體（64-bit，32 KB） =================
    reg [63:0] mem [0:4095];
    reg [63:0] din [0:N-1], e_lfsr [0:N-1], e_xtea [0:N-1];
    reg     wslow = 0;                  // 寫入很慢：逼 FIFO 塞滿
    integer errors = 0, seed = 7, maxout_now = 4, inflight = 0, peak = 0;
    function [11:0] idx(input [31:0] a); idx = a[14:3]; endfunction

    task check_ar(input [31:0] a, input [7:0] len, input [2:0] size, input [31:0] lo, input [31:0] hi);
        begin
            if (len > 15 || size != 3) begin $display("ERR len=%0d size=%0d", len, size); errors = errors + 1; end
            if (a[11:0] + (len + 1) * 8 > 4096) begin $display("ERR 4KB cross %h", a); errors = errors + 1; end
            if (a < lo || a + (len + 1) * 8 > hi) begin $display("ERR out of range %h", a); errors = errors + 1; end
        end
    endtask

    // ---- port A 讀：AR 佇列 → 延遲 LAT → R ----
    reg [31:0] arq_a [0:15]; reg [7:0] arq_l [0:15]; integer arq_t [0:15];
    integer arq_w = 0, arq_r = 0, r_left = 0;
    reg [31:0] r_addr;
    always @(posedge clk) begin
        a_arready <= ($random(seed) & 1);
        if (a_arvalid && a_arready) begin
            check_ar(a_araddr, a_arlen, a_arsize, DATA, DATA + N * 8);
            arq_a[arq_w % 16] = a_araddr; arq_l[arq_w % 16] = a_arlen; arq_t[arq_w % 16] = cyc;
            arq_w = arq_w + 1;
            inflight = inflight + 1;
            if (inflight > peak) peak = inflight;
            if (inflight > maxout_now) begin $display("ERR inflight %0d > maxout %0d", inflight, maxout_now); errors = errors + 1; end
        end
        if (a_rvalid && a_rready) begin r_left = r_left - 1; r_addr = r_addr + 8; end
        if (!a_rvalid || a_rready) begin
            if (r_left == 0 && arq_r != arq_w && cyc >= arq_t[arq_r % 16] + LAT) begin
                r_addr = arq_a[arq_r % 16]; r_left = arq_l[arq_r % 16] + 1; arq_r = arq_r + 1;
            end
            if (r_left != 0 && ($random(seed) % 4 != 0)) begin
                a_rvalid <= 1; a_rdata <= mem[idx(r_addr)]; a_rlast <= (r_left == 1);
            end else
                a_rvalid <= 0;
        end
    end

    // ---- port A 寫：AW 佇列 → W → B ----
    reg [31:0] awq_a [0:15]; reg [7:0] awq_l [0:15];
    integer awq_w = 0, awq_r = 0, w_cnt = 0, b_pend = 0;
    always @(posedge clk) begin
        a_awready <= ($random(seed) & 1);
        if (a_awvalid && a_awready) begin
            check_ar(a_awaddr, a_awlen, a_awsize, DATA, DATA + N * 8);
            awq_a[awq_w % 16] = a_awaddr; awq_l[awq_w % 16] = a_awlen; awq_w = awq_w + 1;
        end
        a_wready <= (awq_r != awq_w) && (wslow ? ($random(seed) % 8 == 0) : ($random(seed) % 3 != 0));
        if (a_wvalid && a_wready) begin
            if (a_wstrb != 8'hFF) begin $display("ERR wstrb"); errors = errors + 1; end
            mem[idx(awq_a[awq_r % 16] + w_cnt * 8)] = a_wdata;
            if (a_wlast != (w_cnt == awq_l[awq_r % 16])) begin $display("ERR wlast"); errors = errors + 1; end
            if (a_wlast) begin w_cnt = 0; awq_r = awq_r + 1; b_pend = b_pend + 1; end
            else w_cnt = w_cnt + 1;
        end
        if (a_bvalid && a_bready) begin b_pend = b_pend - 1; inflight = inflight - 1; end
        if (!a_bvalid || a_bready) a_bvalid <= (b_pend > (a_bvalid ? 1 : 0)) && ($random(seed) & 1);
    end

    // ---- port V（顯示）只讀 ----
    reg [31:0] vq_a [0:15]; integer vq_t [0:15];
    integer vq_w = 0, vq_r = 0, v_left = 0;
    reg [31:0] v_addr;
    always @(posedge clk) begin
        v_arready <= ($random(seed) & 1);
        if (v_arvalid && v_arready) begin
            check_ar(v_araddr, v_arlen, v_arsize, FB, FB + 4 * 1280);
            vq_a[vq_w % 16] = v_araddr; vq_t[vq_w % 16] = cyc; vq_w = vq_w + 1;
        end
        if (v_rvalid && v_rready) begin v_left = v_left - 1; v_addr = v_addr + 8; end
        if (!v_rvalid || v_rready) begin
            if (v_left == 0 && vq_r != vq_w && cyc >= vq_t[vq_r % 16] + LAT) begin
                v_addr = vq_a[vq_r % 16]; v_left = 16; vq_r = vq_r + 1;
            end
            if (v_left != 0 && ($random(seed) % 4 != 0)) begin
                v_rvalid <= 1; v_rdata <= mem[idx(v_addr)]; v_rlast <= (v_left == 1);
            end else
                v_rvalid <= 0;
        end
    end

    // ================= AXI-Lite tasks =================
    task wr(input [6:0] a, input [31:0] d);
        begin
            @(posedge clk); awaddr <= a; wdata <= d; awvalid <= 1; wvalid <= 1; bready <= 1;
            @(posedge clk); while (!awready) @(posedge clk);
            awvalid <= 0; wvalid <= 0;
            while (!bvalid) @(posedge clk);
            @(posedge clk); bready <= 0;
        end
    endtask
    task rd(input [6:0] a, output [31:0] d);
        begin
            @(posedge clk); araddr <= a; arvalid <= 1; rready <= 1;
            @(posedge clk); while (!arready) @(posedge clk);
            arvalid <= 0;
            while (!rvalid) @(posedge clk);
            d = rdata; @(posedge clk); rready <= 0;
        end
    endtask

    // ================= 加解密一次 =================
    reg [31:0] v;
    integer i, bad, t0;
    task run(input mode, input integer burst, input integer mo, input integer gap, input [8*4-1:0] name, input integer expect_sel);
        begin
            maxout_now = mo; peak = 0;
            wr(7'h14, burst); wr(7'h18, mo); wr(7'h1C, gap); wr(7'h20, mode); wr(7'h10, N);
            t0 = cyc;
            wr(7'h00, 1);
            while (!irq) @(posedge clk);
            if (cyc - t0 > 200000) begin $display("ERR timeout"); errors = errors + 1; end
            rd(7'h34, v);
            bad = 0;
            for (i = 0; i < N; i = i + 1)
                if (mem[idx(DATA) + i] !== (expect_sel == 0 ? din[i] : expect_sel == 1 ? e_lfsr[i] : e_xtea[i]))
                    bad = bad + 1;
            // 資料範圍前後一個 beat 不能被動到
            if (mem[idx(DATA) - 1] !== 64'hDEAD_BEEF_DEAD_BEEF || mem[idx(DATA) + N] !== 64'hDEAD_BEEF_DEAD_BEEF) bad = bad + 1;
            errors = errors + bad;
            $display("%s burst=%2d maxout=%0d gap=%0d  cycles=%5d  peak inflight=%0d  mismatches=%0d",
                     name, burst, mo, gap, v, peak, bad);
            wr(7'h04, 2);                       // W1C
            @(posedge clk); @(posedge clk);
            if (irq) begin $display("ERR irq still high after W1C"); errors = errors + 1; end
        end
    endtask

    task reload; for (i = 0; i < N; i = i + 1) mem[idx(DATA) + i] = din[i]; endtask

    // ================= 顯示：在 pclk 上升時取樣 =================
    integer p = -1, x, y, dbad = 0, hsw = 0, hs_lo = 0;
    integer ey, ec;
    reg [31:0] px;
    reg        vs_d = 1, hs_d = 1, chk = 0;
    always @(posedge hclk) begin
        if (chk) begin
            if (!hhs) hs_lo = hs_lo + 1;
            if (hhs && !hs_d) begin hsw = hs_lo; hs_lo = 0; end
            if (!hvs && vs_d) p = 0;                    // vsync 開始：從這裡算位置
            else if (p >= 0) p = p + 1;
            // vsync 開始之後 (VSW + VBP) 條線，就是下一個畫面的第 0 條
            if (p >= (VSW + VBP) * 800 && p < (VSW + VBP + VACT) * 800) begin
                y = p / 800 - (VSW + VBP); x = p % 800;
                if (x < 640) begin
                    px = (x[1] ? mem[idx(FB) + (y / 2) * 160 + x / 4] >> 32 : mem[idx(FB) + (y / 2) * 160 + x / 4]);
                    // 預期：BT.601 YCbCr 4:2:2，偶數像素 Cb、奇數 Cr（同 rtl/disp.v）
                    ey = (4224 + 66 * px[23:16] + 129 * px[15:8] + 25 * px[7:0]) >> 8;
                    ec = x[0] ? (32896 + 112 * px[23:16] - 94 * px[15:8] - 18 * px[7:0]) >> 8
                              : (32896 + 112 * px[7:0] - 38 * px[23:16] - 74 * px[15:8]) >> 8;
                    if (hd !== {ey[7:0], ec[7:0], 8'd0}) begin
                        if (dbad < 5) $display("ERR pixel (%0d,%0d) = %h, expect %h", x, y, hd, {ey[7:0], ec[7:0], 8'd0});
                        dbad = dbad + 1;
                    end
                end else if (hd !== 24'h108000) dbad = dbad + 1;
            end
        end
        vs_d <= hvs; hs_d <= hhs;
    end

    // ================= 主程式 =================
    integer f;
    initial begin #20_000_000 $display("FAIL timeout"); $finish; end
    initial begin
        $dumpfile("tb.vcd");
        $dumpvars(1, tb);
        $readmemh("in.hex", din);
        $readmemh("lfsr.hex", e_lfsr);
        $readmemh("xtea.hex", e_xtea);
        for (i = 0; i < 4096; i = i + 1) mem[i] = 64'hDEAD_BEEF_DEAD_BEEF;
        reload;
        repeat (5) @(posedge clk);
        rstn <= 1;
        wr(7'h08, 1);                           // IER
        wr(7'h0C, DATA);
        wr(7'h24, 32'h1234ABCD);                // KEY0（LFSR 只用這個）

        $display("---- LFSR（mode 0）：做一次 = model，再做一次 = 還原 ----");
        run(0, 16, 4, 0, "LFSR", 1);
        run(0, 16, 4, 0, "LFSR", 0);
        for (f = 2; f <= 16; f = f * 2) begin
            reload; run(0, f, 1, 0, "LFSR", 1);
            reload; run(0, f, 4, 0, "LFSR", 1);
        end

        $display("---- XTEA-CTR（mode 1） ----");
        wr(7'h24, 32'h01234567); wr(7'h28, 32'h89ABCDEF); wr(7'h2C, 32'hFEDCBA98); wr(7'h30, 32'h76543210);
        reload;
        run(1, 16, 4, 0, "XTEA", 2);
        run(1, 16, 4, 0, "XTEA", 0);
        reload; run(1, 16, 1, 0, "XTEA", 2);
        reload; run(1, 2, 2, 0, "XTEA", 2);
        reload; run(1, 8, 3, 40, "XTEA", 2);     // 慢動作：每個讀取 burst 之後停 40 clock
        reload; wslow = 1; run(1, 16, 7, 0, "XTEA", 2); wslow = 0;     // maxout 7 × 16 > FIFO 64：要靠 FIFO 空間檢查擋住（driver 不允許，但硬體也要對）

        $display("---- 忙的時候再 start 要被忽略 ----");
        reload; maxout_now = 4; wr(7'h14, 16); wr(7'h18, 4); wr(7'h1C, 0); wr(7'h00, 1); wr(7'h00, 1);
        while (!irq) @(posedge clk);
        wr(7'h04, 2);
        bad = 0; for (i = 0; i < N; i = i + 1) if (mem[idx(DATA) + i] !== e_xtea[i]) bad = bad + 1;
        $display("double start mismatches=%0d", bad); errors = errors + bad;

        $display("---- 板子 IO、I2C、七段 ----");
        btn = 5'b10101; sw = 8'hA3;
        repeat (4) @(posedge clk);
        rd(7'h3C, v);
        if (v !== 32'h0000_A315) begin $display("ERR IO = %h", v); errors = errors + 1; end
        if (seg !== ~7'h4F) begin $display("ERR seg = %b（SW3~0 = 3）", seg); errors = errors + 1; end
        wr(7'h48, 2'b10);                       // SCL 拉低、SDA 放開
        repeat (4) @(posedge clk);
        rd(7'h48, v);
        if (scl !== 1'b0 || sda !== 1'b1 || v[3:2] !== 2'b10) begin $display("ERR i2c %b%b %h", sda, scl, v); errors = errors + 1; end
        wr(7'h48, 2'b11);
        $display("IO=%h seg=%b i2c ok", 32'h0000_A315, seg);

        $display("---- HDMI 顯示 ----");
        for (i = 0; i < 4 * 160; i = i + 1)       // 每個像素不一樣：{行, 列} 編進顏色
            mem[idx(FB) + i] = {8'h00, i[7:0], 8'h80 | i[9:8], 8'hAA ^ i[7:0], 8'h00, 8'h55 ^ i[7:0], 8'h40 | i[9:8], i[7:0] + 8'd1};
        wr(7'h40, FB);
        wr(7'h44, 1);
        rd(7'h4C, v);
        while (v < 2) rd(7'h4C, v);              // 第一個畫面的第 0 行在開啟前就讀了，從第 2 個畫面開始比
        chk = 1;
        while (v < 4) rd(7'h4C, v);
        chk = 0;
        if (hsw != 96) begin $display("ERR hsync width %0d", hsw); errors = errors + 1; end
        $display("display frames=%0d hsync=%0d pclk mismatches=%0d", v, hsw, dbad);
        errors = errors + dbad;

        if (errors == 0) $display("PASS"); else $display("FAIL errors=%0d", errors);
        $finish;
    end
endmodule
