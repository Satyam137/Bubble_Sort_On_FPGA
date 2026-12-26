// System controller.
//
//   START_SORT -> SORT -> TX_READ -> TX_LOAD -> TX_SEND -> TX_WAIT -> RECEIVE
//       ^                    ^---------- next word/byte ------'          |
//       '------------------- NUM_VALS words received --------------------'
//
// After reset it sorts and sends whatever is in the BRAM (inputs.coe after
// programming). Then it loops forever: receive NUM_VALS words from the PC
// into the BRAM, have the sort engine sort them in place, send them back.
//
// Byte order on the UART, both directions: most significant byte first.
// Words are sent back largest first (highest address first).
//
// If the PC stops in the middle of a list for RX_TIMEOUT clocks, the partial
// list is dropped, so a lost byte cannot shift every list after it.
// Bytes that arrive while a list is being sorted or sent are ignored.
module controller #(
    parameter NUM_VALS     = 5,
    parameter DATA_WIDTH   = 16,          // multiple of 8
    parameter ADDR_WIDTH   = 10,
    parameter READ_LATENCY = 2,           // BRAM read latency in clocks (>= 1)
    parameter RX_TIMEOUT   = 10_000_000   // clocks (100 ms at 100 MHz)
)(
    input  wire clk,
    input  wire rst,

    // UART receiver
    input  wire       rx_valid,
    input  wire [7:0] rx_byte,

    // UART transmitter
    output reg        tx_start,
    output reg  [7:0] tx_byte,
    input  wire       tx_active,
    input  wire       tx_done,

    // Sort engine
    output reg  sort_start,
    input  wire sort_done,
    output wire sorting,                  // high while the engine owns the BRAM

    // BRAM port A, used while `sorting` is low
    output wire                  bram_en,
    output reg                   bram_we,
    output reg  [ADDR_WIDTH-1:0] bram_addr,
    output reg  [DATA_WIDTH-1:0] bram_din,
    input  wire [DATA_WIDTH-1:0] bram_dout
);

    localparam START_SORT = 3'd0,
               SORT       = 3'd1,
               TX_READ    = 3'd2,
               TX_LOAD    = 3'd3,
               TX_SEND    = 3'd4,
               TX_WAIT    = 3'd5,
               RECEIVE    = 3'd6;

    localparam BYTES = DATA_WIDTH / 8;
    localparam BYT_W = (BYTES > 1) ? $clog2(BYTES) : 1;
    localparam LAT_W = (READ_LATENCY > 1) ? $clog2(READ_LATENCY) : 1;
    localparam TMO_W = $clog2(RX_TIMEOUT + 1);

    reg [2:0]            state;
    reg [LAT_W-1:0]      lat_cnt;
    reg [BYT_W-1:0]      byte_cnt;    // byte within the current word
    reg [ADDR_WIDTH-1:0] word_cnt;    // words received so far
    reg [DATA_WIDTH-1:0] shift;       // word being received or sent
    reg [TMO_W-1:0]      idle_cnt;

    wire partial = (word_cnt != 0) || (byte_cnt != 0);

    assign sorting = (state == SORT);
    assign bram_en = 1'b1;

    always @(posedge clk) begin
        sort_start <= 1'b0;
        tx_start   <= 1'b0;
        bram_we    <= 1'b0;

        if (rst) begin
            state     <= START_SORT;
            lat_cnt   <= {LAT_W{1'b0}};
            byte_cnt  <= {BYT_W{1'b0}};
            word_cnt  <= {ADDR_WIDTH{1'b0}};
            shift     <= {DATA_WIDTH{1'b0}};
            idle_cnt  <= {TMO_W{1'b0}};
            tx_byte   <= 8'd0;
            bram_addr <= {ADDR_WIDTH{1'b0}};
            bram_din  <= {DATA_WIDTH{1'b0}};
        end else begin
            case (state)
                // The last received word is written to the BRAM in this cycle,
                // before the engine takes over the port.
                START_SORT: begin
                    sort_start <= 1'b1;
                    state      <= SORT;
                end

                SORT:
                    if (sort_done) begin
                        bram_addr <= NUM_VALS - 1;     // largest first
                        lat_cnt   <= {LAT_W{1'b0}};
                        state     <= TX_READ;
                    end

                TX_READ:
                    if (lat_cnt == READ_LATENCY - 1) begin
                        lat_cnt <= {LAT_W{1'b0}};
                        state   <= TX_LOAD;
                    end else
                        lat_cnt <= lat_cnt + 1'b1;

                TX_LOAD: begin
                    shift    <= bram_dout;
                    byte_cnt <= {BYT_W{1'b0}};
                    state    <= TX_SEND;
                end

                // Wait until the transmitter is idle (it may still be busy
                // with an old byte if we were reset mid-transmission).
                TX_SEND:
                    if (!tx_active && !tx_done) begin
                        tx_start <= 1'b1;
                        tx_byte  <= shift[DATA_WIDTH-1 -: 8];
                        state    <= TX_WAIT;
                    end

                TX_WAIT:
                    if (tx_done) begin
                        shift <= shift << 8;
                        if (byte_cnt != BYTES - 1) begin
                            byte_cnt <= byte_cnt + 1'b1;
                            state    <= TX_SEND;
                        end else begin
                            byte_cnt <= {BYT_W{1'b0}};
                            if (bram_addr != 0) begin
                                bram_addr <= bram_addr - 1'b1;
                                state     <= TX_READ;
                            end else begin
                                word_cnt <= {ADDR_WIDTH{1'b0}};
                                idle_cnt <= {TMO_W{1'b0}};
                                state    <= RECEIVE;
                            end
                        end
                    end

                RECEIVE:
                    if (rx_valid) begin
                        idle_cnt <= {TMO_W{1'b0}};
                        shift    <= {shift, rx_byte};  // keeps the low DATA_WIDTH bits
                        if (byte_cnt != BYTES - 1) begin
                            byte_cnt <= byte_cnt + 1'b1;
                        end else begin
                            byte_cnt  <= {BYT_W{1'b0}};
                            bram_we   <= 1'b1;
                            bram_addr <= word_cnt;
                            bram_din  <= {shift, rx_byte};
                            if (word_cnt == NUM_VALS - 1)
                                state <= START_SORT;
                            else
                                word_cnt <= word_cnt + 1'b1;
                        end
                    end else if (partial) begin
                        if (idle_cnt == RX_TIMEOUT - 1) begin
                            idle_cnt <= {TMO_W{1'b0}};
                            byte_cnt <= {BYT_W{1'b0}};
                            word_cnt <= {ADDR_WIDTH{1'b0}};
                        end else
                            idle_cnt <= idle_cnt + 1'b1;
                    end

                default: state <= START_SORT;
            endcase
        end
    end

endmodule
