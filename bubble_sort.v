// Fully parallel (single-pass) bubble sort.
//
// The nested loops unroll into a combinational network of
// NUM_VALS*(NUM_VALS-1)/2 compare-and-swap cells. The whole sort is
// therefore evaluated in ONE pass and captured into `out` on one clock edge.
//
// Timing: the network is deep (2*NUM_VALS-3 compare-and-swap stages), so
// the path in -> out is given more than one clock period with a multicycle
// constraint (see constraints.xdc). That is safe because the controller
// holds `in` stable and only pulses `load` once it has been stable for
// SORT_CYCLES clocks.
//
// Ordering: ascending by index, i.e. out[SIZE-1:0] holds the smallest value.
module bubble_sort
#(parameter NUM_VALS = 5, parameter SIZE = 16)
(
    input  wire                     clk,
    input  wire                     load,   // capture the sorted result
    input  wire [NUM_VALS*SIZE-1:0] in,
    output reg  [NUM_VALS*SIZE-1:0] out
);

    reg [SIZE-1:0] array [0:NUM_VALS-1];
    reg [SIZE-1:0] temp;
    reg [NUM_VALS*SIZE-1:0] sorted;
    integer i, j;

    // Combinational sort network (blocking assignments only).
    always @(*) begin
        for (i = 0; i < NUM_VALS; i = i + 1)
            array[i] = in[i*SIZE +: SIZE];

        for (i = 0; i < NUM_VALS-1; i = i + 1) begin
            for (j = 0; j < NUM_VALS-1-i; j = j + 1) begin
                if (array[j] > array[j+1]) begin
                    temp       = array[j];
                    array[j]   = array[j+1];
                    array[j+1] = temp;
                end
            end
        end

        for (i = 0; i < NUM_VALS; i = i + 1)
            sorted[i*SIZE +: SIZE] = array[i];
    end

    // Result register (non-blocking only).
    always @(posedge clk) begin
        if (load)
            out <= sorted;
    end

endmodule
