`timescale 1ns / 1ps

// SystemVerilog assertions for the two sort engines (simulation only).
//
// tb_sort_coverage.sv attaches these modules to the engines with `bind`, so
// the design files do not change. The port names match the signal names inside
// the engines, including internal ones such as `state`.
//
// Vivado's simulator needs the clock written out in every $past() and
// $stable().
//
// A failing assertion prints its name (once) and adds 1 to sva_pkg::errors.

package sva_pkg;
    int errors = 0;
    bit seen [string];

    function void fail(string name);
        errors++;
        if (!seen.exists(name))
            $display("ASSERTION FAILED: %s at %0t", name, $time);
        seen[name] = 1;
    endfunction
endpackage


module sort_serial_sva #(
    parameter NUM_VALS     = 5,
    parameter DATA_WIDTH   = 16,
    parameter ADDR_WIDTH   = 10,
    parameter READ_LATENCY = 2
)(
    input logic                  clk, rst, start, done,
    input logic                  en_a, we_a, en_b, we_b,
    input logic [ADDR_WIDTH-1:0] addr_a, addr_b,
    input logic [DATA_WIDTH-1:0] din_a, din_b, dout_a, dout_b,
    input logic [1:0]            state,
    input logic [ADDR_WIDTH-1:0] last
);
    import sva_pkg::*;

    localparam S_IDLE = 2'd0, S_READ = 2'd1, S_COMPARE = 2'd2;

    // Worst case: every pass runs, N(N-1)/2 compares, plus the done register
    localparam MAX_CLOCKS = (NUM_VALS*(NUM_VALS-1)/2) * (READ_LATENCY+1) + 1;

    default clocking @(posedge clk); endclocking

    // ---- Handshake ----
    a_done_one_clock: assert property (disable iff (rst)
        done |=> !done) else fail("serial done_one_clock");

    a_done_in_time: assert property (disable iff (rst)
        (start && state == S_IDLE) |-> ##[1:MAX_CLOCKS] done)
        else fail("serial done_in_time");

    a_reset_stops: assert property (
        rst |=> state == S_IDLE && !done) else fail("serial reset_stops");

    a_idle_quiet: assert property (disable iff (rst)
        state == S_IDLE |-> !en_a && !en_b && !we_a && !we_b)
        else fail("serial idle_quiet");

    // ---- Memory access ----
    a_in_range: assert property (disable iff (rst)
        en_a |-> en_b && addr_b < NUM_VALS) else fail("serial in_range");

    a_neighbours: assert property (disable iff (rst)
        en_a |-> addr_b == addr_a + 1'b1) else fail("serial neighbours");

    // Compare only when the BRAM data has arrived, and hold the address until then
    a_wait_for_bram: assert property (disable iff (rst)
        state == S_COMPARE |-> $past(state == S_READ, READ_LATENCY, 1'b1, @(posedge clk)))
        else fail("serial wait_for_bram");

    a_address_held: assert property (disable iff (rst)
        state == S_READ |=> $stable(addr_a, @(posedge clk)) && $stable(addr_b, @(posedge clk)))
        else fail("serial address_held");

    // ---- Bubble sort rules ----
    a_swap_iff_greater: assert property (disable iff (rst)
        state == S_COMPARE |-> we_a == (dout_a > dout_b) && we_b == we_a)
        else fail("serial swap_iff_greater");

    // Values are only ever exchanged, never changed or lost
    a_swap_crossed: assert property (disable iff (rst)
        we_a |-> din_a == dout_b && din_b == dout_a)
        else fail("serial swap_crossed");

    // Each new pass (back to address 0) is one element shorter
    a_pass_shrinks: assert property (disable iff (rst)
        (state == S_COMPARE ##1 state == S_READ && addr_a == 0)
        |-> last == $past(last, 1, 1'b1, @(posedge clk)) - 1'b1)
        else fail("serial pass_shrinks");
endmodule


module sort_parallel_sva #(
    parameter NUM_VALS     = 5,
    parameter DATA_WIDTH   = 16,
    parameter ADDR_WIDTH   = 10,
    parameter READ_LATENCY = 2,
    parameter SORT_CYCLES  = 3
)(
    input logic                           clk, rst, start, done,
    input logic                           en_a, we_a,
    input logic [ADDR_WIDTH-1:0]          addr_a,
    input logic [1:0]                     state,
    input logic                           sorter_load,
    input logic [NUM_VALS*DATA_WIDTH-1:0] sorter_in, sorter_out
);
    import sva_pkg::*;

    localparam S_IDLE = 2'd0, S_SETTLE = 2'd2;
    localparam HOLD   = SORT_CYCLES - 1;
    localparam CLOCKS = 2*NUM_VALS + READ_LATENCY + SORT_CYCLES + 1;

    default clocking @(posedge clk); endclocking

    // ---- Handshake ----
    a_done_one_clock: assert property (disable iff (rst)
        done |=> !done) else fail("parallel done_one_clock");

    // Fixed latency, whatever the data
    a_fixed_latency: assert property (disable iff (rst)
        (start && state == S_IDLE) |=> !done[*CLOCKS-1] ##1 done)
        else fail("parallel fixed_latency");

    a_reset_stops: assert property (
        rst |=> state == S_IDLE && !done) else fail("parallel reset_stops");

    a_idle_quiet: assert property (disable iff (rst)
        state == S_IDLE |-> !en_a && !we_a) else fail("parallel idle_quiet");

    // ---- Memory access ----
    a_write_in_range: assert property (disable iff (rst)
        we_a |-> addr_a < NUM_VALS) else fail("parallel write_in_range");

    // ---- Multicycle path ----
    // constraints.xdc gives the sort network SORT_CYCLES clocks. That is only
    // safe if its input really is held that long before the result is
    // captured. A behavioral simulation has no delays, so the sorted data
    // would still look right if this rule were broken.
    a_multicycle_wait: assert property (disable iff (rst)
        sorter_load |-> $past(state == S_SETTLE, HOLD, 1'b1, @(posedge clk)))
        else fail("parallel multicycle_wait");

    a_multicycle_held: assert property (disable iff (rst)
        state == S_SETTLE |=> $stable(sorter_in, @(posedge clk)))
        else fail("parallel multicycle_held");

    // ---- Result ----
    for (genvar k = 0; k < NUM_VALS-1; k++) begin : pair
        a_sorted: assert property (disable iff (rst)
            sorter_load |=> sorter_out[k*DATA_WIDTH +: DATA_WIDTH]
                         <= sorter_out[(k+1)*DATA_WIDTH +: DATA_WIDTH])
            else fail("parallel output_sorted");
    end
endmodule
