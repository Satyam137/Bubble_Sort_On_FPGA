`timescale 1ns / 1ps

// Coverage-driven testbench for sort_serial and sort_parallel (5 values).
//
//   stimulus   : phase 1 is plain random. Phase 2 is constrained random, aimed
//                at the cases plain random almost never produces.
//   scoreboard : every result is compared with a software bubble sort, and so
//                is the clock count.
//   coverage   : a covergroup records which kinds of list, timing and reset
//                were really tested. The test fails if it ends below 100%.
//   assertions : sort_assertions.sv, attached to both engines with `bind`.
//
// Needs sort_assertions.sv, and the RAM model in tb_sort_engines.v. No IP.
// Prints "TEST PASSED" or "TEST FAILED".
module tb_sort_coverage;

    localparam N = 5, DW = 16, AW = 10, LAT = 2, SC = 3;

    bind sort_serial sort_serial_sva #(
        .NUM_VALS(NUM_VALS), .DATA_WIDTH(DATA_WIDTH),
        .ADDR_WIDTH(ADDR_WIDTH), .READ_LATENCY(READ_LATENCY)) sva (.*);

    bind sort_parallel sort_parallel_sva #(
        .NUM_VALS(NUM_VALS), .DATA_WIDTH(DATA_WIDTH), .ADDR_WIDTH(ADDR_WIDTH),
        .READ_LATENCY(READ_LATENCY), .SORT_CYCLES(SORT_CYCLES)) sva (.*);

    int  err_s, err_p;
    real cov_s, cov_p;
    bit  fin_s, fin_p;

    coverage_env #(0, N, DW, AW, LAT, SC) serial   (fin_s, err_s, cov_s);
    coverage_env #(1, N, DW, AW, LAT, SC) parallel (fin_p, err_p, cov_p);

    initial begin
        wait (fin_s && fin_p);
        $display("Scoreboard errors: %0d, assertion failures: %0d",
                 err_s + err_p, sva_pkg::errors);
        if (cov_s < 100.0 || cov_p < 100.0)
            $display("Coverage goal of 100%% NOT reached");
        if (err_s + err_p + sva_pkg::errors == 0 && cov_s >= 100.0 && cov_p >= 100.0)
            $display("TEST PASSED");
        else
            $display("TEST FAILED");
        $finish;
    end

    initial begin
        #50_000_000;
        $display("ERROR: timeout");
        $display("TEST FAILED");
        $finish;
    end
endmodule


package sort_tb_pkg;
    localparam N = 5;

    typedef enum {RANDOM, ASCENDING, DESCENDING, ALL_EQUAL, FEW_VALUES, EXTREMES} kind_t;

    // One test: a list, how long to wait before it, and whether to reset
    // the engine while it is sorting.
    class sort_item;
        rand kind_t     kind;
        rand bit [15:0] v [N];
        rand int        gap;          // idle clocks before start, 0 = back to back
        rand bit        do_reset;
        rand int        reset_at;     // clocks after start

        constraint c_kind {
            kind dist {RANDOM := 4, ASCENDING := 1, DESCENDING := 1,
                       ALL_EQUAL := 1, FEW_VALUES := 3, EXTREMES := 3};
        }
        constraint c_values {
            foreach (v[i]) {
                (kind == ASCENDING  && i > 0) -> v[i] >  v[i-1];
                (kind == DESCENDING && i > 0) -> v[i] <  v[i-1];
                (kind == ALL_EQUAL  && i > 0) -> v[i] == v[i-1];
                (kind == FEW_VALUES)          -> v[i] inside {[16'd1:16'd3]};
                (kind == EXTREMES) -> v[i] inside {16'h0000, 16'h7FFF, 16'h8000, 16'hFFFF};
            }
        }
        constraint c_gap   { gap dist {0 := 2, [1:3] := 2, [4:10] := 1}; }
        constraint c_reset { do_reset dist {0 := 9, 1 := 1};
                             reset_at inside {[1:12]}; }
    endclass
endpackage


// Tests one engine: stimulus, scoreboard and coverage.
module coverage_env import sort_tb_pkg::*; #(
    parameter PARALLEL = 0, NUM_VALS = 5, DW = 16, AW = 10, LAT = 2, SC = 3,
    parameter NUM_PLAIN = 1000, NUM_CONSTRAINED = 2000
)(
    output bit  finished,
    output int  errors,
    output real coverage
);
    localparam MAX_SWAPS  = NUM_VALS*(NUM_VALS-1)/2;
    localparam MAX_ERRORS = 200;               // then stop: the design is broken

    bit clk = 0, rst = 1, start = 0;
    always #5 if (!finished) clk = ~clk;

    wire          done, en_a, we_a, en_b, we_b;
    wire [AW-1:0] addr_a, addr_b;
    wire [DW-1:0] din_a, din_b, dout_a, dout_b;
    wire [1:0]    state;

    if (PARALLEL) begin : g
        sort_parallel #(NUM_VALS, DW, AW, LAT, SC) dut (.*);
        assign en_b = 0, we_b = 0, addr_b = 0, din_b = 0;
        assign state = dut.state;
    end else begin : g
        sort_serial #(NUM_VALS, DW, AW, LAT) dut (.*);
        assign state = dut.state;
    end

    tb_dual_port_ram #(AW, DW, LAT) ram (.*);

    // ---- What the current list looks like (filled in by reference()) ------
    typedef enum {SORTED, REVERSED, EQUAL, MIXED} order_t;
    typedef enum {ALL_LOW, ALL_HIGH, BOTH_HALVES} msb_t;

    logic [DW-1:0] list [NUM_VALS], expected [NUM_VALS];
    order_t order;
    msb_t   msb;
    int     compares, swaps, passes, min_pos, max_pos, idle_clocks;
    bit     duplicates, has_zero, has_max;

    // ---- Coverage ----------------------------------------------------------
    covergroup list_cg;
        option.per_instance = 1;

        cp_order      : coverpoint order;
        cp_duplicates : coverpoint duplicates;
        cp_zero       : coverpoint has_zero;
        cp_ffff       : coverpoint has_max;
        cp_msb        : coverpoint msb;                  // finds signed compares
        cp_swaps      : coverpoint swaps  { bins n[] = {[0:MAX_SWAPS]}; }
        cp_passes     : coverpoint passes { bins n[] = {[1:NUM_VALS-1]}; }
        cp_min_pos    : coverpoint min_pos { bins p[] = {[0:NUM_VALS-1]}; }
        cp_max_pos    : coverpoint max_pos { bins p[] = {[0:NUM_VALS-1]}; }
        cp_gap        : coverpoint idle_clocks {
            bins back_to_back = {0};
            bins short_gap    = {[1:3]};
            bins long_gap     = {[4:10]};
        }
        // Do equal values also get tested in every length of sort?
        x_dup_passes  : cross cp_duplicates, cp_passes;
    endgroup

    // Which state was the engine in when it was reset?
    covergroup reset_cg;
        option.per_instance = 1;
        cp_state : coverpoint state { bins s[] = {[1:(PARALLEL ? 3 : 2)]}; }
    endgroup

    list_cg  lcg = new;
    reset_cg rcg = new;

    // ---- Reference model ----------------------------------------------------
    function automatic void reference();
        bit swapped = 1;
        bit up = 1, down = 1, low = 1, high = 1;
        logic [DW-1:0] t;

        compares = 0; swaps = 0; passes = 0;
        min_pos = 0; max_pos = 0;
        duplicates = 0; has_zero = 0; has_max = 0;

        foreach (list[i]) begin
            if (list[i] < list[min_pos]) min_pos = i;
            if (list[i] > list[max_pos]) max_pos = i;
            if (list[i] == 0)  has_zero = 1;
            if (list[i] == '1) has_max  = 1;
            if (list[i][DW-1]) low = 0; else high = 0;
            if (i > 0 && list[i] < list[i-1]) up   = 0;
            if (i > 0 && list[i] > list[i-1]) down = 0;
            for (int k = 0; k < i; k++)
                if (list[k] == list[i]) duplicates = 1;
            expected[i] = list[i];
        end
        order = (up && down) ? EQUAL : up ? SORTED : down ? REVERSED : MIXED;
        msb   = low ? ALL_LOW : high ? ALL_HIGH : BOTH_HALVES;

        for (int last = NUM_VALS-2; last >= 0 && swapped; last--) begin
            swapped = 0;
            passes++;
            for (int j = 0; j <= last; j++) begin
                compares++;
                if (expected[j] > expected[j+1]) begin
                    t = expected[j]; expected[j] = expected[j+1]; expected[j+1] = t;
                    swaps++;
                    swapped = 1;
                end
            end
        end
    endfunction

    function automatic void error(string msg);
        errors++;
        if (errors <= 10)
            $display("SCOREBOARD ERROR (%0s): %s", PARALLEL ? "parallel" : "serial", msg);
    endfunction

    // ---- Driver and scoreboard ----------------------------------------------
    task run(sort_item item);
        int cycles, want;

        if (errors + sva_pkg::errors >= MAX_ERRORS) return;

        repeat (item.gap) @(negedge clk);
        idle_clocks = item.gap;
        foreach (list[i]) begin
            list[i]    = item.v[i];
            ram.mem[i] = item.v[i];
        end
        ram.mem[NUM_VALS] = 16'h5A5A;          // must never change
        reference();

        start = 1; @(negedge clk); start = 0;
        cycles = 1;

        if (item.do_reset) begin
            repeat (item.reset_at) @(negedge clk);
            rcg.sample();
            rst = 1; @(negedge clk); rst = 0;
            if (done || state != 0) error("still running after a reset");
            return;                            // the next list must work again
        end

        while (!done && cycles < 200) begin
            @(negedge clk);
            cycles++;
        end

        want = PARALLEL ? 2*NUM_VALS + LAT + SC + 1 : compares*(LAT+1) + 1;
        if (cycles != want)
            error($sformatf("%0d clocks, expected %0d", cycles, want));
        foreach (expected[i])
            if (ram.mem[i] !== expected[i])
                error($sformatf("value %0d is %h, expected %h", i, ram.mem[i], expected[i]));
        if (ram.mem[NUM_VALS] !== 16'h5A5A)
            error("wrote past the end of the list");

        lcg.sample();                          // only lists that were checked
    endtask

    function automatic real total();
        return (lcg.get_inst_coverage() + rcg.get_inst_coverage()) / 2.0;
    endfunction

    initial begin
        automatic sort_item item = new;
        automatic real plain;

        repeat (4) @(negedge clk);
        rst = 0;
        @(negedge clk);

        // Phase 1: plain random values, no special cases, no resets
        repeat (NUM_PLAIN) begin
            if (!item.randomize() with { kind == RANDOM; do_reset == 0; })
                error("randomize failed");
            run(item);
        end
        plain = lcg.get_inst_coverage();

        // Phase 2: constrained random
        repeat (NUM_CONSTRAINED) begin
            if (!item.randomize()) error("randomize failed");
            run(item);
        end

        coverage = total();
        $display("---- %0s engine ----", PARALLEL ? "parallel" : "serial");
        $display("List coverage after %0d plain random lists   : %6.2f%%", NUM_PLAIN, plain);
        $display("List coverage after %0d constrained lists    : %6.2f%%",
                 NUM_CONSTRAINED, lcg.get_inst_coverage());
        $display("  order %0.0f  duplicates %0.0f  zero %0.0f  ffff %0.0f  msb %0.0f  swaps %0.0f",
                 lcg.cp_order.get_inst_coverage(), lcg.cp_duplicates.get_inst_coverage(),
                 lcg.cp_zero.get_inst_coverage(), lcg.cp_ffff.get_inst_coverage(),
                 lcg.cp_msb.get_inst_coverage(), lcg.cp_swaps.get_inst_coverage());
        $display("  passes %0.0f  min_pos %0.0f  max_pos %0.0f  gap %0.0f  duplicates x passes %0.0f",
                 lcg.cp_passes.get_inst_coverage(), lcg.cp_min_pos.get_inst_coverage(),
                 lcg.cp_max_pos.get_inst_coverage(), lcg.cp_gap.get_inst_coverage(),
                 lcg.x_dup_passes.get_inst_coverage());
        $display("Reset coverage (state when reset)             : %6.2f%%",
                 rcg.get_inst_coverage());
        finished = 1;
    end
endmodule
