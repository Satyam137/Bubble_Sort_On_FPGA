`timescale 1ns / 1ps

// Self-checking unit test for bubble_sort (no IP needed).
// Runs directed corner cases plus random vectors and compares each result
// against a software reference sort. Prints "TEST PASSED" or "TEST FAILED".
module tb_bubble_sort;

    localparam NUM_VALS   = 5;
    localparam SIZE       = 16;
    localparam NUM_RANDOM = 1000;

    reg                      clk;
    reg                      load;
    reg  [NUM_VALS*SIZE-1:0] in;
    wire [NUM_VALS*SIZE-1:0] out;

    bubble_sort #(.NUM_VALS(NUM_VALS), .SIZE(SIZE)) dut (
        .clk(clk),
        .load(load),
        .in(in),
        .out(out)
    );

    initial begin
        clk = 0;
        forever #5 clk = ~clk;
    end

    reg [SIZE-1:0] ref_arr [0:NUM_VALS-1];
    reg [SIZE-1:0] tmp;
    reg [NUM_VALS*SIZE-1:0] expected;
    integer errors, tests, i, j, n;

    // Reference: ascending sort, index 0 = smallest.
    task reference(input [NUM_VALS*SIZE-1:0] vec);
        begin
            for (i = 0; i < NUM_VALS; i = i + 1)
                ref_arr[i] = vec[i*SIZE +: SIZE];
            for (i = 0; i < NUM_VALS-1; i = i + 1)
                for (j = 0; j < NUM_VALS-1-i; j = j + 1)
                    if (ref_arr[j] > ref_arr[j+1]) begin
                        tmp          = ref_arr[j];
                        ref_arr[j]   = ref_arr[j+1];
                        ref_arr[j+1] = tmp;
                    end
            for (i = 0; i < NUM_VALS; i = i + 1)
                expected[i*SIZE +: SIZE] = ref_arr[i];
        end
    endtask

    task check(input [NUM_VALS*SIZE-1:0] vec, input [8*24-1:0] name);
        begin
            reference(vec);
            @(negedge clk);
            in   = vec;
            load = 1'b1;
            @(negedge clk);           // captured on the rising edge between
            load = 1'b0;
            tests = tests + 1;
            if (out !== expected) begin
                errors = errors + 1;
                $display("ERROR [%0s] in=%h out=%h expected=%h", name, vec, out, expected);
            end
        end
    endtask

    task check_hold;
        reg [NUM_VALS*SIZE-1:0] held;
        begin
            // With load low, out must not change when in changes.
            held = out;
            @(negedge clk);
            in = ~in;
            @(negedge clk);
            @(negedge clk);
            tests = tests + 1;
            if (out !== held) begin
                errors = errors + 1;
                $display("ERROR [hold] out changed while load = 0");
            end
        end
    endtask

    initial begin
        errors = 0;
        tests  = 0;
        load   = 0;
        in     = 0;

        // Directed cases (word 0 is the rightmost 16 bits)
        check({16'h0025, 16'h0030, 16'h000F, 16'h0023, 16'h0011}, "project input");
        check({16'h0005, 16'h0004, 16'h0003, 16'h0002, 16'h0001}, "already sorted");
        check({16'h0001, 16'h0002, 16'h0003, 16'h0004, 16'h0005}, "reverse sorted");
        check({16'h0007, 16'h0007, 16'h0007, 16'h0007, 16'h0007}, "all equal");
        check({16'h0003, 16'h0001, 16'h0003, 16'h0001, 16'h0002}, "duplicates");
        check({16'h0000, 16'hFFFF, 16'h0000, 16'hFFFF, 16'h8000}, "extremes");
        check({16'h8000, 16'h7FFF, 16'h8001, 16'h0001, 16'hFFFE}, "unsigned compare");
        check({80{1'b0}},                                          "all zero");
        check({80{1'b1}},                                          "all ones");
        check_hold;

        // Random cases
        for (n = 0; n < NUM_RANDOM; n = n + 1)
            check({$random, $random, $random}, "random");

        $display("%0d tests run", tests);
        if (errors == 0) $display("TEST PASSED");
        else             $display("TEST FAILED (%0d errors)", errors);
        $finish;
    end

endmodule
