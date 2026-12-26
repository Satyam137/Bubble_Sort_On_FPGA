// Step-by-step bubble sort, in place in the BRAM, with ONE comparator.
//
//   for last = NUM_VALS-2 down to 0:          // one pass
//       swapped = 0
//       for j = 0 .. last:
//           read A[j] (port A) and A[j+1] (port B)
//           if A[j] > A[j+1]: write them back swapped; swapped = 1
//       if !swapped: stop                     // already sorted
//
// Each compare takes READ_LATENCY + 1 clocks: READ_LATENCY clocks for the
// BRAM data to arrive, then one clock to compare and (if needed) write both
// words back. The data never leaves the BRAM, so the logic does not grow
// with NUM_VALS apart from the address counters.
//
// Result: ascending by address, address 0 = smallest. Unsigned compare.
module sort_serial #(
    parameter NUM_VALS     = 5,
    parameter DATA_WIDTH   = 16,
    parameter ADDR_WIDTH   = 10,
    parameter READ_LATENCY = 2
)(
    input  wire clk,
    input  wire rst,
    input  wire start,          // 1-clock pulse
    output reg  done,           // 1-clock pulse

    // BRAM port A: element j
    output wire                  en_a,
    output wire                  we_a,
    output wire [ADDR_WIDTH-1:0] addr_a,
    output wire [DATA_WIDTH-1:0] din_a,
    input  wire [DATA_WIDTH-1:0] dout_a,

    // BRAM port B: element j+1
    output wire                  en_b,
    output wire                  we_b,
    output wire [ADDR_WIDTH-1:0] addr_b,
    output wire [DATA_WIDTH-1:0] din_b,
    input  wire [DATA_WIDTH-1:0] dout_b
);

    localparam S_IDLE    = 2'd0,
               S_READ    = 2'd1,   // addresses j, j+1 applied, waiting for data
               S_COMPARE = 2'd2;   // data valid: compare, swap if needed

    localparam LAT_W = (READ_LATENCY > 1) ? $clog2(READ_LATENCY) : 1;

    reg [1:0]            state;
    reg [LAT_W-1:0]      lat_cnt;
    reg [ADDR_WIDTH-1:0] j;
    reg [ADDR_WIDTH-1:0] last;      // last j of the current pass
    reg                  swapped;   // a swap already happened in this pass

    wire swap = (state == S_COMPARE) && (dout_a > dout_b);

    assign en_a   = (state != S_IDLE);
    assign en_b   = (state != S_IDLE);
    assign addr_a = j;
    assign addr_b = j + 1'b1;
    assign we_a   = swap;
    assign we_b   = swap;
    assign din_a  = dout_b;         // crossed over: this is the swap
    assign din_b  = dout_a;

    always @(posedge clk) begin
        done <= 1'b0;

        if (rst) begin
            state   <= S_IDLE;
            lat_cnt <= {LAT_W{1'b0}};
            j       <= {ADDR_WIDTH{1'b0}};
            last    <= {ADDR_WIDTH{1'b0}};
            swapped <= 1'b0;
        end else begin
            case (state)
                S_IDLE: begin
                    lat_cnt <= {LAT_W{1'b0}};
                    j       <= {ADDR_WIDTH{1'b0}};
                    last    <= NUM_VALS - 2;
                    swapped <= 1'b0;
                    if (start)
                        state <= S_READ;
                end

                S_READ:
                    if (lat_cnt == READ_LATENCY - 1) begin
                        lat_cnt <= {LAT_W{1'b0}};
                        state   <= S_COMPARE;
                    end else
                        lat_cnt <= lat_cnt + 1'b1;

                S_COMPARE: begin
                    state <= S_READ;
                    if (j != last) begin
                        // next pair in this pass
                        j       <= j + 1'b1;
                        swapped <= swapped | swap;
                    end else if ((swapped | swap) && last != 0) begin
                        // next pass, one element shorter
                        j       <= {ADDR_WIDTH{1'b0}};
                        last    <= last - 1'b1;
                        swapped <= 1'b0;
                    end else begin
                        // no swaps in this pass, or that was the last pass
                        done  <= 1'b1;
                        state <= S_IDLE;
                    end
                end

                default: state <= S_IDLE;
            endcase
        end
    end

endmodule
