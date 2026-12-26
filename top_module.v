// Top level:
//
//   PC -> uart_rx -> controller -> BRAM <-> sort engine (sorts in place)
//   PC <- uart_tx <- controller <- BRAM
//
// Everything runs on the single 100 MHz board clock.
//
// PARALLEL_SORT picks the sort engine:
//   0 = sort_serial   : step-by-step bubble sort, one comparator (default)
//   1 = sort_parallel : whole sort in one combinational pass
module top_module #(
    parameter NUM_VALS      = 5,           // values per list, 2 .. 2^ADDR_WIDTH
    parameter DATA_WIDTH    = 16,          // must match the bubble_bram IP
    parameter ADDR_WIDTH    = 10,          // must match the bubble_bram IP
    parameter READ_LATENCY  = 2,           // must match the bubble_bram IP
    parameter PARALLEL_SORT = 0,
    parameter SORT_CYCLES   = 3,           // parallel engine only; must match constraints.xdc
    parameter CLKS_PER_BIT  = 868,         // 100 MHz / 115200 baud
    parameter RX_TIMEOUT    = 10_000_000   // drop a partial list after 100 ms
)(
    input  wire rst_n,
    input  wire clk_100mhz,
    input  wire uart_rx_serial,
    output wire uart_tx_serial
);

    // rst_n is a switch, so synchronize it before use. Starts in reset.
    (* ASYNC_REG = "TRUE" *) reg [1:0] rst_sync = 2'b00;
    always @(posedge clk_100mhz)
        rst_sync <= {rst_sync[0], rst_n};
    wire rst = ~rst_sync[1];

    // UART
    wire       rx_valid;
    wire [7:0] rx_byte;
    wire       tx_start, tx_active, tx_done;
    wire [7:0] tx_byte;

    // Sort engine handshake
    wire sort_start, sort_done, sorting;

    // BRAM requests from the controller (c_) and the sort engine (s_)
    wire                  c_en, c_we;
    wire [ADDR_WIDTH-1:0] c_addr;
    wire [DATA_WIDTH-1:0] c_din;
    wire                  s_en_a, s_we_a, s_en_b, s_we_b;
    wire [ADDR_WIDTH-1:0] s_addr_a, s_addr_b;
    wire [DATA_WIDTH-1:0] s_din_a, s_din_b;
    wire [DATA_WIDTH-1:0] dout_a, dout_b;

    uart_rx #(
        .CLKS_PER_BIT(CLKS_PER_BIT)
    ) uart_receiver (
        .i_clk(clk_100mhz),
        .i_rst(rst),
        .i_rx_serial(uart_rx_serial),
        .o_rx_valid(rx_valid),
        .o_rx_byte(rx_byte),
        .o_rx_error()              // bad byte is dropped; the timeout recovers
    );

    uart_tx #(
        .CLKS_PER_BIT(CLKS_PER_BIT)
    ) uart_transmitter (
        .i_clk(clk_100mhz),
        .i_tx_dv(tx_start),
        .i_tx_byte(tx_byte),
        .o_tx_active(tx_active),
        .o_tx_serial(uart_tx_serial),
        .o_tx_done(tx_done)
    );

    controller #(
        .NUM_VALS(NUM_VALS),
        .DATA_WIDTH(DATA_WIDTH),
        .ADDR_WIDTH(ADDR_WIDTH),
        .READ_LATENCY(READ_LATENCY),
        .RX_TIMEOUT(RX_TIMEOUT)
    ) ctrl_inst (
        .clk(clk_100mhz),
        .rst(rst),
        .rx_valid(rx_valid),
        .rx_byte(rx_byte),
        .tx_start(tx_start),
        .tx_byte(tx_byte),
        .tx_active(tx_active),
        .tx_done(tx_done),
        .sort_start(sort_start),
        .sort_done(sort_done),
        .sorting(sorting),
        .bram_en(c_en),
        .bram_we(c_we),
        .bram_addr(c_addr),
        .bram_din(c_din),
        .bram_dout(dout_a)
    );

    generate
        if (PARALLEL_SORT) begin : gen_parallel
            sort_parallel #(
                .NUM_VALS(NUM_VALS),
                .DATA_WIDTH(DATA_WIDTH),
                .ADDR_WIDTH(ADDR_WIDTH),
                .READ_LATENCY(READ_LATENCY),
                .SORT_CYCLES(SORT_CYCLES)
            ) engine (
                .clk(clk_100mhz),
                .rst(rst),
                .start(sort_start),
                .done(sort_done),
                .en_a(s_en_a), .we_a(s_we_a), .addr_a(s_addr_a),
                .din_a(s_din_a), .dout_a(dout_a)
            );
            assign s_en_b   = 1'b0;
            assign s_we_b   = 1'b0;
            assign s_addr_b = {ADDR_WIDTH{1'b0}};
            assign s_din_b  = {DATA_WIDTH{1'b0}};
        end else begin : gen_serial
            sort_serial #(
                .NUM_VALS(NUM_VALS),
                .DATA_WIDTH(DATA_WIDTH),
                .ADDR_WIDTH(ADDR_WIDTH),
                .READ_LATENCY(READ_LATENCY)
            ) engine (
                .clk(clk_100mhz),
                .rst(rst),
                .start(sort_start),
                .done(sort_done),
                .en_a(s_en_a), .we_a(s_we_a), .addr_a(s_addr_a),
                .din_a(s_din_a), .dout_a(dout_a),
                .en_b(s_en_b), .we_b(s_we_b), .addr_b(s_addr_b),
                .din_b(s_din_b), .dout_b(dout_b)
            );
        end
    endgenerate

    // BRAM: Vivado Block Memory Generator IP, True Dual Port RAM, 1024 x 16,
    // initialized from inputs.coe. Recreate it with create_bram_ip.tcl.
    // The sort engine owns port A while `sorting` is high, the controller
    // owns it otherwise. Port B belongs to the sort engine.
    bubble_bram bram (
        .clka (clk_100mhz),
        .ena  (sorting ? s_en_a   : c_en),
        .wea  (sorting ? s_we_a   : c_we),
        .addra(sorting ? s_addr_a : c_addr),
        .dina (sorting ? s_din_a  : c_din),
        .douta(dout_a),

        .clkb (clk_100mhz),
        .enb  (s_en_b),
        .web  (s_we_b),
        .addrb(s_addr_b),
        .dinb (s_din_b),
        .doutb(dout_b)
    );

endmodule
