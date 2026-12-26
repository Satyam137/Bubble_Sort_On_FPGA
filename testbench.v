`timescale 1ns / 1ps

// Self-checking testbench for the full system. It plays the role of the PC:
// it sends lists over UART, decodes the replies and compares them with a
// software sort. Needs the bubble_bram IP simulation model, so run it in the
// Vivado simulator (see README).
//
// Checks:
//   1. after reset, the inputs.coe values come back sorted;
//   2. directed and random lists come back sorted, without a reset between;
//   3. a list that stops half way is dropped, and the next one works;
//   4. a byte with a bad stop bit spoils only its own list;
//   5. a reset in the middle of a reply restarts cleanly;
//   6. nothing is ever sent that was not asked for, and every UART frame
//      has a valid start and stop bit.
// Prints "TEST PASSED" or "TEST FAILED".
//
// The UART runs at 16 clocks per bit by default to keep the simulation short.
// Set CLKS_PER_BIT = 868 to simulate the real 115200 baud.
module tb_top_module;

    parameter PARALLEL_SORT = 0;
    parameter NUM_VALS      = 5;
    parameter READ_LATENCY  = 2;
    parameter CLKS_PER_BIT  = 16;
    parameter NUM_RANDOM    = 100;

    localparam DATA_WIDTH = 16;
    localparam NUM_BYTES  = NUM_VALS * DATA_WIDTH / 8;
    localparam BIT_NS     = CLKS_PER_BIT * 10;
    localparam RX_TIMEOUT = CLKS_PER_BIT * 40;     // 4 byte times
    // Longest sort + reply, with margin (used to detect a missing reply)
    localparam REPLY_NS   = BIT_NS * 11 * (NUM_BYTES + 4) + NUM_VALS * NUM_VALS * 40;

    reg  rst_n = 0;
    reg  clk   = 0;
    reg  to_fpga = 1;
    wire from_fpga;

    top_module #(
        .NUM_VALS(NUM_VALS),
        .PARALLEL_SORT(PARALLEL_SORT),
        .READ_LATENCY(READ_LATENCY),
        .CLKS_PER_BIT(CLKS_PER_BIT),
        .RX_TIMEOUT(RX_TIMEOUT)
    ) uut (
        .rst_n(rst_n),
        .clk_100mhz(clk),
        .uart_rx_serial(to_fpga),
        .uart_tx_serial(from_fpga)
    );

    always #5 clk = ~clk;

    integer errors = 0;
    integer lists  = 0;
    integer i, j, n;

    reg [DATA_WIDTH-1:0] list     [0:NUM_VALS-1];
    reg [DATA_WIDTH-1:0] expected [0:NUM_VALS-1];
    reg [DATA_WIDTH-1:0] tmp;

    // ---- UART receiver model: runs all the time, stores every byte --------
    reg [7:0] rx_mem [0:2*NUM_BYTES+15];
    integer   rx_count = 0;
    reg [7:0] b;
    integer   k;
    always @(negedge from_fpga) if ($time > 0) begin
        #(BIT_NS/2);
        if (from_fpga !== 1'b0) begin
            errors = errors + 1;
            $display("ERROR: bad start bit at %0t", $time);
        end
        for (k = 0; k < 8; k = k + 1) begin
            #(BIT_NS);
            b[k] = from_fpga;
        end
        #(BIT_NS);
        if (from_fpga !== 1'b1) begin
            errors = errors + 1;
            $display("ERROR: bad stop bit at %0t", $time);
        end
        if (rx_count < 2*NUM_BYTES+16) rx_mem[rx_count] = b;
        rx_count = rx_count + 1;
    end

    // ---- UART transmitter model -------------------------------------------
    task send_byte(input [7:0] v, input stop);
        integer m;
        begin
            to_fpga = 0;
            #(BIT_NS);
            for (m = 0; m < 8; m = m + 1) begin
                to_fpga = v[m];
                #(BIT_NS);
            end
            to_fpga = stop;
            #(BIT_NS);
            to_fpga = 1;
        end
    endtask

    task send_list;
        integer m;
        begin
            for (m = 0; m < NUM_VALS; m = m + 1) begin
                send_byte(list[m][15:8], 1'b1);
                send_byte(list[m][7:0],  1'b1);
            end
        end
    endtask

    // ---- Checks -----------------------------------------------------------
    // Reference model: software sort, largest first (the transmit order).
    task build_expected;
        begin
            for (i = 0; i < NUM_VALS; i = i + 1)
                expected[i] = list[i];
            for (i = 0; i < NUM_VALS-1; i = i + 1)
                for (j = 0; j < NUM_VALS-1-i; j = j + 1)
                    if (expected[j] < expected[j+1]) begin
                        tmp           = expected[j];
                        expected[j]   = expected[j+1];
                        expected[j+1] = tmp;
                    end
        end
    endtask

    // Wait for a full reply starting at rx_mem[first], then compare it.
    task check_reply(input integer first, input [8*20-1:0] name);
        integer waited;
        begin
            build_expected;
            waited = 0;
            while (rx_count < first + NUM_BYTES && waited < REPLY_NS) begin
                #(BIT_NS);
                waited = waited + BIT_NS;
            end
            if (rx_count != first + NUM_BYTES) begin
                errors = errors + 1;
                $display("ERROR [%0s] got %0d bytes, expected %0d",
                         name, rx_count, first + NUM_BYTES);
            end
            for (i = 0; i < NUM_VALS; i = i + 1) begin
                tmp = {rx_mem[first + 2*i], rx_mem[first + 2*i + 1]};
                if (tmp !== expected[i]) begin
                    errors = errors + 1;
                    $display("ERROR [%0s] word %0d = %h, expected %h",
                             name, i, tmp, expected[i]);
                end
            end
            rx_count = 0;
            lists    = lists + 1;
        end
    endtask

    task expect_silence(input integer bits, input [8*20-1:0] name);
        begin
            #(BIT_NS * bits);
            if (rx_count != 0) begin
                errors = errors + 1;
                $display("ERROR [%0s] %0d unexpected bytes", name, rx_count);
                rx_count = 0;
            end
        end
    endtask

    task random_list;
        for (i = 0; i < NUM_VALS; i = i + 1) list[i] = $random;
    endtask

    initial begin
        // 1. After reset: inputs.coe (keep in sync with that file; the rest
        //    of the BRAM is zero)
        for (i = 0; i < NUM_VALS; i = i + 1) list[i] = 0;
        list[0] = 16'h0011;
        list[1] = 16'h0023;
        if (NUM_VALS > 2) list[2] = 16'h000F;
        if (NUM_VALS > 3) list[3] = 16'h0030;
        if (NUM_VALS > 4) list[4] = 16'h0025;
        #203 rst_n = 1;
        check_reply(0, "inputs.coe");
        expect_silence(30, "after boot");

        // 2. Lists from the PC
        for (i = 0; i < NUM_VALS; i = i + 1) list[i] = i;
        send_list; check_reply(0, "ascending");
        for (i = 0; i < NUM_VALS; i = i + 1) list[i] = 16'hFFFF - i;
        send_list; check_reply(0, "descending");
        for (i = 0; i < NUM_VALS; i = i + 1) list[i] = 16'hA55A;
        send_list; check_reply(0, "all equal");
        for (i = 0; i < NUM_VALS; i = i + 1) list[i] = (i & 1) ? 16'h7FFF : 16'h8000;
        send_list; check_reply(0, "unsigned");
        for (n = 0; n < NUM_RANDOM; n = n + 1) begin
            random_list; send_list; check_reply(0, "random");
        end

        // 3. Half a list (odd number of bytes), then silence, then a good one
        send_byte(8'hDE, 1'b1);
        send_byte(8'hAD, 1'b1);
        send_byte(8'hBE, 1'b1);
        expect_silence(60, "partial list");
        random_list; send_list; check_reply(0, "after partial");

        // 4. One byte of a list has a bad stop bit
        for (i = 0; i < NUM_BYTES; i = i + 1) begin
            send_byte(8'h33, i != 2);
            #(BIT_NS);
        end
        expect_silence(60, "bad stop bit");
        random_list; send_list; check_reply(0, "after bad stop");

        // 5. Reset during the 2nd byte of a reply. That byte is completed,
        //    then the BRAM (same list) is sorted and sent again.
        random_list; send_list;
        wait (rx_count == 1);
        #(BIT_NS * 3) rst_n = 0;
        #(BIT_NS)     rst_n = 1;
        check_reply(2, "reset in reply");

        // 6. No stray bytes
        random_list; send_list; check_reply(0, "last list");
        expect_silence(60, "end");

        $display("%0s engine, N=%0d, latency=%0d, %0d clocks/bit: %0d lists checked",
                 PARALLEL_SORT ? "parallel" : "serial", NUM_VALS, READ_LATENCY,
                 CLKS_PER_BIT, lists);
        if (errors == 0) $display("TEST PASSED");
        else             $display("TEST FAILED (%0d errors)", errors);
        $finish;
    end

endmodule
