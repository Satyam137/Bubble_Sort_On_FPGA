`timescale 1ns / 1ps

// Self-checking unit test for uart_rx (no IP needed).
//   - all 256 byte values, back to back, at the exact baud rate
//   - the same with the sender 3% too slow and 3% too fast
//   - a short glitch on the line must not produce a byte
//   - a byte with a bad stop bit must be reported and dropped
//   - a normal byte must still be received after each of those
// Prints "TEST PASSED" or "TEST FAILED".
module tb_uart_rx;

    localparam CLKS_PER_BIT = 868;
    localparam real BIT_NS  = CLKS_PER_BIT * 10.0;

    reg        clk = 0;
    reg        rst = 1;
    reg        line = 1;
    wire       valid, error;
    wire [7:0] data;

    uart_rx #(.CLKS_PER_BIT(CLKS_PER_BIT)) dut (
        .i_clk(clk), .i_rst(rst), .i_rx_serial(line),
        .o_rx_valid(valid), .o_rx_byte(data), .o_rx_error(error)
    );

    always #5 clk = ~clk;

    // Record everything the receiver reports.
    integer   valid_count = 0;
    integer   error_count = 0;
    reg [7:0] last_byte;
    always @(posedge clk) begin
        if (valid) begin
            valid_count = valid_count + 1;
            last_byte   = data;
        end
        if (error)
            error_count = error_count + 1;
    end

    integer errors = 0;
    integer n;

    task send(input [7:0] b, input real bit_ns, input stop);
        integer k;
        begin
            line = 0;
            #(bit_ns);
            for (k = 0; k < 8; k = k + 1) begin
                line = b[k];
                #(bit_ns);
            end
            line = stop;
            #(bit_ns);
            line = 1;
        end
    endtask

    // Send all byte values back to back and check each one as it completes.
    task sweep(input real bit_ns, input [8*8-1:0] name);
        integer before;
        begin
            for (n = 0; n < 256; n = n + 1) begin
                before = valid_count;
                send(n[7:0], bit_ns, 1'b1);
                if (valid_count != before + 1 || last_byte !== n[7:0]) begin
                    errors = errors + 1;
                    $display("ERROR [%0s] sent %h, got %h (%0d bytes reported)",
                             name, n[7:0], last_byte, valid_count - before);
                end
            end
            #(2 * BIT_NS);
        end
    endtask

    task expect_counts(input integer v, input integer e, input [8*24-1:0] name);
        begin
            if (valid_count != v || error_count != e) begin
                errors = errors + 1;
                $display("ERROR [%0s] valid=%0d (expected %0d), error=%0d (expected %0d)",
                         name, valid_count, v, error_count, e);
            end
        end
    endtask

    initial begin
        #103 rst = 0;             // off the clock edges on purpose
        #(BIT_NS);

        sweep(BIT_NS,        "exact");
        sweep(BIT_NS * 1.03, "slow 3%");
        sweep(BIT_NS * 0.97, "fast 3%");
        expect_counts(768, 0, "after sweeps");

        // Glitch: low for a quarter of a bit
        line = 0; #(BIT_NS / 4); line = 1;
        #(12 * BIT_NS);
        expect_counts(768, 0, "glitch");

        // Bad stop bit
        send(8'h5A, BIT_NS, 1'b0);
        #(2 * BIT_NS);
        expect_counts(768, 1, "bad stop bit");

        // Still alive
        send(8'hC3, BIT_NS, 1'b1);
        #(2 * BIT_NS);
        expect_counts(769, 1, "recovery");
        if (last_byte !== 8'hC3) begin
            errors = errors + 1;
            $display("ERROR [recovery] got %h, expected c3", last_byte);
        end

        $display("%0d bytes received, %0d framing errors reported", valid_count, error_count);
        if (errors == 0) $display("TEST PASSED");
        else             $display("TEST FAILED (%0d errors)", errors);
        $finish;
    end

endmodule
