// Parallel sort engine: same interface as sort_serial.v, but uses the
// single-pass network in bubble_sort.v.
//
//   READ  : read NUM_VALS words from the BRAM into sorter_in, one per clock
//   SETTLE: hold sorter_in for SORT_CYCLES clocks, then capture the result
//   WRITE : write the sorted words back to the BRAM, one per clock
//
// SORT_CYCLES must match the multicycle constraint in constraints.xdc.
// Uses BRAM port A only.
module sort_parallel #(
    parameter NUM_VALS     = 5,
    parameter DATA_WIDTH   = 16,
    parameter ADDR_WIDTH   = 10,
    parameter READ_LATENCY = 2,
    parameter SORT_CYCLES  = 3
)(
    input  wire clk,
    input  wire rst,
    input  wire start,          // 1-clock pulse
    output reg  done,           // 1-clock pulse

    output wire                  en_a,
    output wire                  we_a,
    output wire [ADDR_WIDTH-1:0] addr_a,
    output wire [DATA_WIDTH-1:0] din_a,
    input  wire [DATA_WIDTH-1:0] dout_a
);

    localparam S_IDLE   = 2'd0,
               S_READ   = 2'd1,
               S_SETTLE = 2'd2,
               S_WRITE  = 2'd3;

    localparam CNT_W  = $clog2(NUM_VALS + 1);
    localparam WAIT_W = (SORT_CYCLES > 1) ? $clog2(SORT_CYCLES) : 1;

    reg [1:0]              state;
    reg [CNT_W-1:0]        addr_cnt;    // read requests issued / words written
    reg [CNT_W-1:0]        store_cnt;   // words stored in sorter_in
    reg [READ_LATENCY-1:0] valid_pipe;  // one valid bit per read in flight
    reg [WAIT_W-1:0]       wait_cnt;

    reg  [NUM_VALS*DATA_WIDTH-1:0] sorter_in;
    wire [NUM_VALS*DATA_WIDTH-1:0] sorter_out;

    wire issue       = (state == S_READ) && (addr_cnt < NUM_VALS);
    wire data_valid  = valid_pipe[READ_LATENCY-1];
    wire sorter_load = (state == S_SETTLE) && (wait_cnt == SORT_CYCLES - 1);

    assign en_a   = (state == S_READ) || (state == S_WRITE);
    assign we_a   = (state == S_WRITE);
    assign addr_a = addr_cnt;
    assign din_a  = sorter_out[addr_cnt*DATA_WIDTH +: DATA_WIDTH];

    bubble_sort #(
        .NUM_VALS(NUM_VALS),
        .SIZE(DATA_WIDTH)
    ) sorter_inst (
        .clk(clk),
        .load(sorter_load),
        .in(sorter_in),
        .out(sorter_out)
    );

    always @(posedge clk) begin
        done <= 1'b0;

        if (rst) begin
            state      <= S_IDLE;
            addr_cnt   <= {CNT_W{1'b0}};
            store_cnt  <= {CNT_W{1'b0}};
            valid_pipe <= {READ_LATENCY{1'b0}};
            wait_cnt   <= {WAIT_W{1'b0}};
        end else begin
            valid_pipe <= {valid_pipe, issue};   // shift left, drop the oldest

            case (state)
                S_IDLE: begin
                    addr_cnt  <= {CNT_W{1'b0}};
                    store_cnt <= {CNT_W{1'b0}};
                    wait_cnt  <= {WAIT_W{1'b0}};
                    if (start)
                        state <= S_READ;
                end

                S_READ: begin
                    if (issue)
                        addr_cnt <= addr_cnt + 1'b1;
                    if (data_valid) begin
                        sorter_in[store_cnt*DATA_WIDTH +: DATA_WIDTH] <= dout_a;
                        store_cnt <= store_cnt + 1'b1;
                        if (store_cnt == NUM_VALS - 1)
                            state <= S_SETTLE;
                    end
                end

                S_SETTLE: begin
                    addr_cnt <= {CNT_W{1'b0}};
                    if (wait_cnt == SORT_CYCLES - 1)
                        state <= S_WRITE;       // sorter captures on this edge
                    else
                        wait_cnt <= wait_cnt + 1'b1;
                end

                S_WRITE: begin
                    addr_cnt <= addr_cnt + 1'b1;
                    if (addr_cnt == NUM_VALS - 1) begin
                        done  <= 1'b1;
                        state <= S_IDLE;
                    end
                end
            endcase
        end
    end

endmodule
