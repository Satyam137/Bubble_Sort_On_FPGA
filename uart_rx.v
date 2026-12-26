// UART receiver, 8N1, LSB first.
//
// The serial line comes from outside the clock domain, so it goes through a
// 2-flip-flop synchronizer first. Each bit is sampled in its middle.
//   o_rx_valid : 1-clock pulse, o_rx_byte holds a good byte
//   o_rx_error : 1-clock pulse, stop bit was low, the byte is dropped
module uart_rx #(parameter CLKS_PER_BIT = 868)(
    input  wire       i_clk,
    input  wire       i_rst,
    input  wire       i_rx_serial,
    output reg        o_rx_valid,
    output reg  [7:0] o_rx_byte,
    output reg        o_rx_error
);

    localparam S_IDLE  = 3'd0,   // wait for the line to go low
               S_START = 3'd1,   // re-check the start bit at its middle
               S_DATA  = 3'd2,   // sample 8 data bits
               S_STOP  = 3'd3,   // check the stop bit
               S_FLUSH = 3'd4;   // after an error, wait for the line to go high

    (* ASYNC_REG = "TRUE" *) reg [1:0] rx_sync = 2'b11;
    wire rx = rx_sync[1];

    always @(posedge i_clk)
        rx_sync <= {rx_sync[0], i_rx_serial};

    reg [2:0]  state;
    reg [15:0] clk_cnt;
    reg [2:0]  bit_idx;

    always @(posedge i_clk) begin
        o_rx_valid <= 1'b0;
        o_rx_error <= 1'b0;

        if (i_rst) begin
            state     <= S_IDLE;
            clk_cnt   <= 16'd0;
            bit_idx   <= 3'd0;
            o_rx_byte <= 8'd0;
        end else begin
            case (state)
                S_IDLE: begin
                    clk_cnt <= 16'd0;
                    bit_idx <= 3'd0;
                    if (!rx)
                        state <= S_START;
                end

                S_START:
                    if (clk_cnt == (CLKS_PER_BIT - 1) / 2) begin
                        clk_cnt <= 16'd0;
                        state   <= rx ? S_IDLE : S_DATA;   // high again = glitch
                    end else
                        clk_cnt <= clk_cnt + 1'b1;

                S_DATA:
                    if (clk_cnt == CLKS_PER_BIT - 1) begin
                        clk_cnt            <= 16'd0;
                        o_rx_byte[bit_idx] <= rx;
                        bit_idx            <= bit_idx + 1'b1;
                        if (bit_idx == 3'd7)
                            state <= S_STOP;
                    end else
                        clk_cnt <= clk_cnt + 1'b1;

                S_STOP:
                    if (clk_cnt == CLKS_PER_BIT - 1) begin
                        clk_cnt <= 16'd0;
                        if (rx) begin
                            o_rx_valid <= 1'b1;
                            state      <= S_IDLE;
                        end else begin
                            o_rx_error <= 1'b1;
                            state      <= S_FLUSH;
                        end
                    end else
                        clk_cnt <= clk_cnt + 1'b1;

                S_FLUSH:
                    if (rx)
                        state <= S_IDLE;

                default: state <= S_IDLE;
            endcase
        end
    end

endmodule
