// HW2 RTL 版：自己寫的 AXI4-Lite slave，取代 axi_gpio_0（LED）+ axi_gpio_1（按鈕中斷）
//
// 暫存器（offset）
//   0x00 LED  RW  [7:0] 直接驅動 8 顆 LED
//   0x04 BTN  RO  [0]   按鈕目前狀態（已同步）
//   0x08 IER  RW  [0]   中斷開關
//   0x0C ISR  W1C [0]   按鈕「按下」事件（上升緣）；寫 1 清除
//   irq = IER & ISR，high level → 接 IRQ_F2P[0]（GIC ID 61）
module btn_led_axi (
    input  wire        s_axi_aclk,
    input  wire        s_axi_aresetn,
    // AW
    input  wire [3:0]  s_axi_awaddr,
    input  wire        s_axi_awvalid,
    output wire        s_axi_awready,
    // W
    input  wire [31:0] s_axi_wdata,
    input  wire [3:0]  s_axi_wstrb,
    input  wire        s_axi_wvalid,
    output wire        s_axi_wready,
    // B
    output wire [1:0]  s_axi_bresp,
    output reg         s_axi_bvalid,
    input  wire        s_axi_bready,
    // AR
    input  wire [3:0]  s_axi_araddr,
    input  wire        s_axi_arvalid,
    output wire        s_axi_arready,
    // R
    output reg  [31:0] s_axi_rdata,
    output wire [1:0]  s_axi_rresp,
    output reg         s_axi_rvalid,
    input  wire        s_axi_rready,
    // 外部
    input  wire        btn,
    output wire [7:0]  led,
    (* X_INTERFACE_INFO = "xilinx.com:signal:interrupt:1.0 irq INTERRUPT" *)
    (* X_INTERFACE_PARAMETER = "SENSITIVITY LEVEL_HIGH" *)
    output wire        irq
);
    reg [7:0] led_r;
    reg       ier, isr;
    reg [2:0] btn_s;                        // [1:0] 兩級同步，[2] 前一拍，用來抓上升緣
    wire      btn_now  = btn_s[1];
    wire      btn_rise = btn_s[1] & ~btn_s[2];

    // 寫：AW 和 W 都到了才一起收（slave 可以等兩個 valid 都來再給 ready）
    wire wr = s_axi_awvalid & s_axi_wvalid & ~s_axi_bvalid;
    assign s_axi_awready = wr;
    assign s_axi_wready  = wr;
    assign s_axi_bresp   = 2'b00;           // OKAY

    // 讀：上一筆 R 還沒被收走前不收新的 AR
    assign s_axi_arready = ~s_axi_rvalid;
    assign s_axi_rresp   = 2'b00;

    assign led = led_r;
    assign irq = ier & isr;

    always @(posedge s_axi_aclk) begin
        if (!s_axi_aresetn) begin
            led_r <= 0; ier <= 0; isr <= 0; btn_s <= 0;
            s_axi_bvalid <= 0; s_axi_rvalid <= 0; s_axi_rdata <= 0;
        end else begin
            btn_s <= {btn_s[1:0], btn};

            // 寫暫存器
            if (wr && s_axi_wstrb[0])
                case (s_axi_awaddr[3:2])
                    2'd0: led_r <= s_axi_wdata[7:0];
                    2'd2: ier   <= s_axi_wdata[0];
                    2'd3: if (s_axi_wdata[0]) isr <= 0;   // W1C
                    default: ;
                endcase
            if (btn_rise) isr <= 1;          // 同一拍又按又清時，新事件優先，不會漏

            // B 通道
            if (wr)                s_axi_bvalid <= 1;
            else if (s_axi_bready) s_axi_bvalid <= 0;

            // R 通道
            if (s_axi_arvalid && s_axi_arready) begin
                s_axi_rvalid <= 1;
                case (s_axi_araddr[3:2])
                    2'd0: s_axi_rdata <= {24'd0, led_r};
                    2'd1: s_axi_rdata <= {31'd0, btn_now};
                    2'd2: s_axi_rdata <= {31'd0, ier};
                    2'd3: s_axi_rdata <= {31'd0, isr};
                endcase
            end else if (s_axi_rready)
                s_axi_rvalid <= 0;
        end
    end
endmodule
