`timescale 1ns / 1ps

// Self-checking unit test for sort_serial and sort_parallel (no IP needed:
// it uses the small dual-port RAM model at the end of this file).
//
// Every list is checked against a software bubble sort:
//   - the BRAM holds the sorted list afterwards;
//   - words outside the list are untouched;
//   - the clock count is exactly what the algorithm predicts. For the serial
//     engine this shows it really does bubble sort step by step, including
//     the early stop when a pass has no swaps;
//   - the serial engine does exactly as many swaps as the software version.
// Prints "TEST PASSED" or "TEST FAILED".
module tb_sort_engines;

    wire [7:0] fin;
    wire [31:0] e0, e1, e2, e3, e4, e5, e6, e7;

    //            PARALLEL NUM_VALS LATENCY RANDOM_LISTS
    engine_test #(0,       5,       2,      1000) s5   (fin[0], e0);
    engine_test #(0,       5,       1,      1000) s5l1 (fin[1], e1);
    engine_test #(0,       2,       2,      200)  s2   (fin[2], e2);
    engine_test #(0,       64,      2,      20)   s64  (fin[3], e3);
    engine_test #(0,       1024,    2,      1)    s1k  (fin[4], e4);
    engine_test #(1,       5,       2,      1000) p5   (fin[5], e5);
    engine_test #(1,       5,       1,      1000) p5l1 (fin[6], e6);
    engine_test #(1,       8,       2,      200)  p8   (fin[7], e7);

    wire [31:0] errors = e0 + e1 + e2 + e3 + e4 + e5 + e6 + e7;

    initial begin
        wait (&fin);
        if (errors == 0) $display("TEST PASSED");
        else             $display("TEST FAILED (%0d errors)", errors);
        $finish;
    end

    initial begin
        #500_000_000;
        $display("ERROR: timeout, finished = %b", fin);
        $display("TEST FAILED");
        $finish;
    end

endmodule


// Runs one engine configuration through directed and random lists.
module engine_test #(
    parameter PARALLEL     = 0,
    parameter NUM_VALS     = 5,
    parameter READ_LATENCY = 2,
    parameter NUM_RANDOM   = 100
)(
    output reg        finished,
    output reg [31:0] errors
);
    localparam AW = 10, DW = 16, DEPTH = 1024, SORT_CYCLES = 3;

    reg clk = 0, rst = 1, start = 0;
    always #5 if (finished !== 1'b1) clk = ~clk;   // stop when done: faster simulation

    wire          done;
    wire          en_a, we_a, en_b, we_b;
    wire [AW-1:0] addr_a, addr_b;
    wire [DW-1:0] din_a, din_b, dout_a, dout_b;

    generate
        if (PARALLEL) begin : g
            sort_parallel #(NUM_VALS, DW, AW, READ_LATENCY, SORT_CYCLES) dut (
                clk, rst, start, done, en_a, we_a, addr_a, din_a, dout_a);
            assign en_b = 0, we_b = 0, addr_b = 0, din_b = 0;
        end else begin : g
            sort_serial #(NUM_VALS, DW, AW, READ_LATENCY) dut (
                clk, rst, start, done, en_a, we_a, addr_a, din_a, dout_a,
                en_b, we_b, addr_b, din_b, dout_b);
        end
    endgenerate

    tb_dual_port_ram #(AW, DW, READ_LATENCY) ram (
        clk, en_a, we_a, addr_a, din_a, dout_a, en_b, we_b, addr_b, din_b, dout_b);

    reg [DW-1:0] ref_mem [0:DEPTH-1];
    reg [DW-1:0] tmp;
    integer i, j, n, t, cycles, writes, compares, swaps, swapped, expected;
    integer lists, min_cycles, max_cycles;

    // Software bubble sort with early stop; counts compares and swaps.
    task reference;
        begin
            compares = 0; swaps = 0; swapped = 1;
            for (i = NUM_VALS-2; i >= 0 && swapped; i = i - 1) begin
                swapped = 0;
                for (j = 0; j <= i; j = j + 1) begin
                    compares = compares + 1;
                    if (ref_mem[j] > ref_mem[j+1]) begin
                        tmp = ref_mem[j]; ref_mem[j] = ref_mem[j+1]; ref_mem[j+1] = tmp;
                        swaps = swaps + 1; swapped = 1;
                    end
                end
            end
        end
    endtask

    // Pattern: 0 ascending, 1 descending, 2 all equal, 3 few distinct values,
    // 4 extremes (0000/7FFF/8000/FFFF), 5 smallest value last, 6+ random
    task load_list(input integer pattern);
        begin
            for (t = 0; t < DEPTH; t = t + 1) begin
                case (pattern)
                    0: tmp = t;
                    1: tmp = 16'hF000 - t;
                    2: tmp = 16'h0707;
                    3: tmp = $random & 3;
                    4: case ($random & 3)
                           0: tmp = 16'h0000;
                           1: tmp = 16'h7FFF;
                           2: tmp = 16'h8000;
                           default: tmp = 16'hFFFF;
                       endcase
                    5: tmp = (t == NUM_VALS-1) ? 0 : t + 1;
                    default: tmp = $random;
                endcase
                ram.mem[t] = tmp;
                ref_mem[t] = tmp;
            end
        end
    endtask

    task run_list(input integer pattern);
        begin
            load_list(pattern);
            reference;

            @(negedge clk) start = 1;
            @(negedge clk) start = 0;
            cycles = 1; writes = 0;
            while (!done && cycles < 4_000_000) begin
                if (we_a) writes = writes + 1;
                if (we_a && we_b && addr_a == addr_b) begin
                    errors = errors + 1;
                    $display("ERROR %m: both ports write address %0d", addr_a);
                end
                @(negedge clk) cycles = cycles + 1;
            end

            expected = PARALLEL ? 2*NUM_VALS + READ_LATENCY + SORT_CYCLES + 1
                                : compares * (READ_LATENCY + 1) + 1;
            if (cycles != expected) begin
                errors = errors + 1;
                $display("ERROR %m: pattern %0d took %0d clocks, expected %0d",
                         pattern, cycles, expected);
            end
            if (!PARALLEL && writes != swaps) begin
                errors = errors + 1;
                $display("ERROR %m: pattern %0d did %0d swaps, expected %0d",
                         pattern, writes, swaps);
            end
            for (t = 0; t < DEPTH; t = t + 1)
                if (ram.mem[t] !== ref_mem[t]) begin
                    errors = errors + 1;
                    if (errors < 20)
                        $display("ERROR %m: pattern %0d, mem[%0d] = %h, expected %h",
                                 pattern, t, ram.mem[t], ref_mem[t]);
                end

            lists = lists + 1;
            if (cycles < min_cycles) min_cycles = cycles;
            if (cycles > max_cycles) max_cycles = cycles;
        end
    endtask

    initial begin
        finished = 0; errors = 0; lists = 0;
        min_cycles = 32'h7FFFFFFF; max_cycles = 0;
        repeat (4) @(negedge clk);
        rst = 0;
        for (n = 0; n < 6 + NUM_RANDOM; n = n + 1)
            run_list(n);
        $display("%0s N=%4d latency=%0d: %4d lists, %0d to %0d clocks, %0d errors",
                 PARALLEL ? "parallel" : "serial  ", NUM_VALS, READ_LATENCY,
                 lists, min_cycles, max_cycles, errors);
        finished = 1;
    end

endmodule


// Behavioral true dual-port RAM with a configurable read latency.
module tb_dual_port_ram #(parameter AW = 10, DW = 16, LATENCY = 2)(
    input  wire          clk,
    input  wire          en_a, we_a,
    input  wire [AW-1:0] addr_a,
    input  wire [DW-1:0] din_a,
    output wire [DW-1:0] dout_a,
    input  wire          en_b, we_b,
    input  wire [AW-1:0] addr_b,
    input  wire [DW-1:0] din_b,
    output wire [DW-1:0] dout_b
);
    reg [DW-1:0] mem [0:(1<<AW)-1];
    reg [DW-1:0] pipe_a [0:LATENCY-1];
    reg [DW-1:0] pipe_b [0:LATENCY-1];
    integer k;

    assign dout_a = pipe_a[LATENCY-1];
    assign dout_b = pipe_b[LATENCY-1];

    always @(posedge clk) begin
        if (en_a) begin
            if (we_a) mem[addr_a] <= din_a;
            pipe_a[0] <= we_a ? din_a : mem[addr_a];
            for (k = 1; k < LATENCY; k = k + 1) pipe_a[k] <= pipe_a[k-1];
        end
        if (en_b) begin
            if (we_b) mem[addr_b] <= din_b;
            pipe_b[0] <= we_b ? din_b : mem[addr_b];
            for (k = 1; k < LATENCY; k = k + 1) pipe_b[k] <= pipe_b[k-1];
        end
    end
endmodule
