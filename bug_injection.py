"""Bug injection: do the testbenches really catch bugs?

Puts one deliberate bug at a time into a temporary COPY of the design, runs the
matching testbench in the Vivado simulator, and checks that it fails. The files
in this folder are never changed. No Vivado project or BRAM IP is needed.

    python bug_injection.py                 run everything
    python bug_injection.py --only early    only bugs with "early" in the name
    python bug_injection.py --vivado C:/Xilinx/Vivado/2022.2
"""
import argparse
import glob
import os
import re
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))

ENGINES = ["sort_serial.v", "sort_parallel.v", "bubble_sort.v"]
TESTS = {
    "tb_sort_coverage": ENGINES + ["tb_sort_engines.v", "sort_assertions.sv",
                                   "tb_sort_coverage.sv"],
    "tb_uart_rx": ["uart_rx.v", "tb_uart_rx.v"],
    "tb_top_module": ENGINES + ["uart_rx.v", "uart_tx.v", "controller.v",
                                "top_module.v", "testbench.v", "bubble_bram.v"],
}

# (name, testbench, file, original code, code with the bug)
BUGS = [
    ("serial: comparison reversed", "tb_sort_coverage", "sort_serial.v",
     "(dout_a > dout_b)", "(dout_a < dout_b)"),
    ("serial: signed comparison", "tb_sort_coverage", "sort_serial.v",
     "(dout_a > dout_b)", "($signed(dout_a) > $signed(dout_b))"),
    ("serial: swaps equal values", "tb_sort_coverage", "sort_serial.v",
     "(dout_a > dout_b)", "(dout_a >= dout_b)"),
    ("serial: no early stop", "tb_sort_coverage", "sort_serial.v",
     "(swapped | swap) && last != 0", "last != 0"),
    ("serial: last swap of a pass forgotten", "tb_sort_coverage", "sort_serial.v",
     "(swapped | swap) && last != 0", "swapped && last != 0"),
    ("serial: last pair skipped", "tb_sort_coverage", "sort_serial.v",
     "last    <= NUM_VALS - 2;", "last    <= NUM_VALS - 3;"),
    ("serial: passes do not get shorter", "tb_sort_coverage", "sort_serial.v",
     "last    <= last - 1'b1;", "last    <= last;"),
    ("serial: runs past the end of the list", "tb_sort_coverage", "sort_serial.v",
     "last    <= NUM_VALS - 2;", "last    <= NUM_VALS - 1;"),
    ("serial: compares the wrong neighbour", "tb_sort_coverage", "sort_serial.v",
     "addr_b = j + 1'b1", "addr_b = j + 2'd2"),
    ("serial: swap loses a value", "tb_sort_coverage", "sort_serial.v",
     "din_b  = dout_a;", "din_b  = dout_b;"),
    ("serial: done stays high", "tb_sort_coverage", "sort_serial.v",
     "done <= 1'b0;", "if (rst || start) done <= 1'b0;"),
    ("serial: BRAM wait one clock short", "tb_sort_coverage", "sort_serial.v",
     "lat_cnt == READ_LATENCY - 1", "lat_cnt == READ_LATENCY - 2"),
    ("serial: reset does not stop the sort", "tb_sort_coverage", "sort_serial.v",
     "if (rst) begin\n            state   <= S_IDLE;", "if (rst) begin"),
    ("parallel: result captured one clock early", "tb_sort_coverage", "sort_parallel.v",
     "(state == S_SETTLE) && (wait_cnt == SORT_CYCLES - 1)",
     "(state == S_SETTLE) && (wait_cnt == SORT_CYCLES - 2)"),
    ("parallel: BRAM latency ignored", "tb_sort_coverage", "sort_parallel.v",
     "valid_pipe[READ_LATENCY-1]", "valid_pipe[0]"),
    ("parallel: one compare missing per pass", "tb_sort_coverage", "bubble_sort.v",
     "j < NUM_VALS-1-i", "j < NUM_VALS-2-i"),
    ("parallel: writes one word too many", "tb_sort_coverage", "sort_parallel.v",
     "if (addr_cnt == NUM_VALS - 1)", "if (addr_cnt == NUM_VALS)"),
    ("uart_rx: stop bit not checked", "tb_uart_rx", "uart_rx.v",
     "if (rx) begin\n                            o_rx_valid",
     "if (1'b1) begin\n                            o_rx_valid"),
    ("controller: no timeout", "tb_top_module", "controller.v",
     "idle_cnt == RX_TIMEOUT - 1", "1'b0"),
    ("controller: ignores a busy transmitter", "tb_top_module", "controller.v",
     "if (!tx_active && !tx_done)", "if (1'b1)"),
    ("controller: low byte sent first", "tb_top_module", "controller.v",
     "shift[DATA_WIDTH-1 -: 8]", "(byte_cnt ? shift[15:8] : shift[7:0])"),
]

# Stands in for the Vivado BRAM IP: same ports, 2-clock latency.
BRAM_MODEL = """`timescale 1ns / 1ps
module bubble_bram(
    input clka, ena, wea, input [9:0] addra, input [15:0] dina, output reg [15:0] douta,
    input clkb, enb, web, input [9:0] addrb, input [15:0] dinb, output reg [15:0] doutb);
    reg [15:0] mem [0:1023], a, b;
    integer i;
    initial begin
        for (i = 0; i < 1024; i = i + 1) mem[i] = 0;
%s
    end
    always @(posedge clka) if (ena) begin
        if (wea) mem[addra] <= dina;
        a <= wea ? dina : mem[addra];
        douta <= a;
    end
    always @(posedge clkb) if (enb) begin
        if (web) mem[addrb] <= dinb;
        b <= web ? dinb : mem[addrb];
        doutb <= b;
    end
endmodule
"""


def read(name):
    with open(os.path.join(HERE, name)) as f:
        return f.read()


def bram_model():
    words = read("inputs.coe").split("vector=")[1].strip().rstrip(";").split()
    return BRAM_MODEL % "\n".join(
        f"        mem[{i}] = 16'h{w.strip(',')};" for i, w in enumerate(words))


def find_vivado(path):
    """Return the folder that holds xelab and xsim."""
    if path:
        folders = [path, os.path.join(path, "bin")]
    else:
        folders = [os.path.dirname(shutil.which("xelab") or "")]
        folders += sorted(glob.glob("C:/Xilinx/Vivado/*/bin"), reverse=True)
        folders += sorted(glob.glob("/tools/Xilinx/Vivado/*/bin"), reverse=True)
    for folder in folders:
        if folder and glob.glob(os.path.join(folder, "xelab*")):
            return folder
    sys.exit("Vivado not found. Use --vivado <install folder>.")


def simulate(vivado, folder, test, bug=None):
    """Run one testbench in `folder`, with at most one bug. Returns its output."""
    os.makedirs(folder)
    for name in TESTS[test]:
        text = bram_model() if name == "bubble_bram.v" else read(name)
        if bug and bug[2] == name:
            if text.count(bug[3]) != 1:
                return f"cannot insert the bug: its original code is not in {name} exactly once"
            text = text.replace(bug[3], bug[4])
        with open(os.path.join(folder, name), "w") as f:
            f.write(text)

    # A project file lets xelab compile everything in one launch.
    with open(os.path.join(folder, "files.prj"), "w") as f:
        for name in TESTS[test]:
            f.write(f"{'sv' if name.endswith('.sv') else 'verilog'} work {name}\n")

    ext = ".bat" if os.name == "nt" else ""
    output = ""
    for tool, args in (
            ("xelab", ["-prj", "files.prj", "--relax", "--debug", "off", test, "-s", "sim"]),
            ("xsim", ["sim", "-R"])):
        try:
            result = subprocess.run([os.path.join(vivado, tool + ext)] + args,
                                    cwd=folder, capture_output=True, text=True,
                                    stdin=subprocess.DEVNULL, timeout=600)
        except subprocess.TimeoutExpired:
            return output + f"\n{tool} did not finish"
        output += result.stdout + result.stderr
        if result.returncode:
            break
    return output


def verdict(output):
    """Return (status, what noticed it). A run that broke is not a caught bug."""
    if "TEST PASSED" in output:
        return "PASSED", ""
    if "TEST FAILED" not in output:
        lines = [line for line in output.splitlines() if line.strip()]
        errors = [line for line in lines if "ERROR" in line]
        return "NO RESULT", (errors or lines or ["no output"])[-1]
    names = sorted(set(re.findall(r"ASSERTION FAILED: \w+ (\w+)", output)))
    found = []
    if names:
        found.append("assertion: " + ", ".join(names))
    if "SCOREBOARD ERROR" in output:
        found.append("scoreboard")
    return "FAILED", " + ".join(found) or "testbench checks"


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--vivado", help="Vivado install folder")
    parser.add_argument("--only", default="", help="only bugs whose name contains this")
    parser.add_argument("--jobs", type=int, default=max(1, min(6, (os.cpu_count() or 2) // 2)),
                        help="simulations to run at the same time")
    args = parser.parse_args()

    vivado = find_vivado(args.vivado)
    bugs = [b for b in BUGS if args.only.lower() in b[0].lower()]
    if not bugs:
        sys.exit("No bug matches --only.")
    tests = [t for t in TESTS if any(b[1] == t for b in bugs)]

    good = True
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as tmp, \
            ThreadPoolExecutor(args.jobs) as pool:
        # The unchanged design must pass, or a failure would prove nothing.
        clean = [pool.submit(simulate, vivado, os.path.join(tmp, t), t) for t in tests]
        runs = [pool.submit(simulate, vivado, os.path.join(tmp, f"bug{i}"), b[1], b)
                for i, b in enumerate(bugs)]

        print("Unchanged design:")
        for test, run in zip(tests, clean):
            status, why = verdict(run.result())
            good &= status == "PASSED"
            print(f"  {status:9} {test}  {why}", flush=True)

        print("With one bug:")
        caught = 0
        for bug, run in zip(bugs, runs):
            status, why = verdict(run.result())
            caught += status == "FAILED"
            word = {"FAILED": "CAUGHT", "PASSED": "MISSED"}.get(status, status)
            print(f"  {word:9} {bug[0]:42} {why}", flush=True)

    print(f"{caught} of {len(bugs)} bugs caught")
    if not good:
        print("The unchanged design did not pass, so these results prove nothing.")
    sys.exit(0 if good and caught == len(bugs) else 1)


if __name__ == "__main__":
    main()
