# Bubble Sort on FPGA

Hardware bubble sort on a Digilent Basys 3 (Artix-7 `xc7a35tcpg236-1`).
A PC sends a list of 16-bit numbers over UART. The FPGA stores it in block
RAM, bubble-sorts it in place, and sends it back, largest first.

```
PC -> uart_rx -> controller -> BRAM <-> sort engine
PC <- uart_tx <- controller <- BRAM
```

After reset the board first sorts and sends what is already in the BRAM
(`inputs.coe` after programming: `0011 0023 000F 0030 0025` gives
`0030 0025 0023 0011 000F`). Then it waits for lists, one after another,
with no reset in between.

**Status:** verified in simulation, including gate-level simulation of the
placed-and-routed design with real delays. Timing is met at 100 MHz. This
version has not been run on a physical board yet.

## Two sort engines

Both sort the list in the BRAM and have the same start/done interface.
`PARALLEL_SORT` in `top_module.v` picks one.

| | `sort_serial.v` (default, 0) | `sort_parallel.v` (1) |
|---|---|---|
| How it works | One comparator steps through the BRAM: read `A[j]` and `A[j+1]`, swap if needed, next `j`. Stops early when a pass has no swaps. | Reads the whole list, sorts it in one pass of a combinational network (`bubble_sort.v`), writes it back. |
| Clocks for 5 values | 13 to 31 | 16 |
| LUTs for the engine, 5 values | 44 | 451 |
| Longer lists | Same logic, about 1.5 N² clocks at worst. Built for 5 and 1024 values: 218 LUTs in total both times. | Logic grows with N², and the network gets slower. |

## UART format

115200 baud, 8N1. Each value is 2 bytes, most significant byte first.

- **PC to FPGA:** exactly `NUM_VALS` values, in any order.
- **FPGA to PC:** the same number of values, largest first.
- Wait for the reply before sending the next list. Bytes that arrive while
  the FPGA is sorting or sending are ignored.

## Files

| File | Purpose |
|---|---|
| `top_module.v` | Connects the blocks. All parameters are here. |
| `controller.v` | Receives a list into the BRAM, starts the sort engine, sends the result. Drops a list that stops half way for 100 ms. |
| `sort_serial.v` | Step-by-step bubble sort in the BRAM. |
| `sort_parallel.v`, `bubble_sort.v` | Single-pass engine and its sort network. |
| `uart_rx.v`, `uart_tx.v` | UART, 115200 baud, 8N1. |
| `constraints.xdc` | Basys 3 pins, clock, and timing exceptions. |
| `create_bram_ip.tcl`, `inputs.coe` | Create the `bubble_bram` IP and its initial contents. |
| `uart_sort.py` | PC side: sends lists, prints and checks the replies. |
| `uart_input.py` | PC side: only prints the 5 values sent after reset. |
| `testbench.v` | Self-checking system test that plays the role of the PC (needs the IP). |
| `tb_sort_engines.v`, `tb_uart_rx.v`, `tb_bubble_sort.v` | Self-checking unit tests (no IP needed). |
| `tb_sort_coverage.sv` | SystemVerilog test of both sort engines with constrained random lists and functional coverage (no IP needed). |
| `sort_assertions.sv` | SystemVerilog assertions, attached to the sort engines by `tb_sort_coverage.sv`. |
| `bug_injection.py` | Puts one bug at a time into a copy of the design and checks that a testbench catches it. |

## Building in Vivado

1. Create an RTL project for part `xc7a35tcpg236-1`.
2. Add all `.v` files except `testbench.v` and `tb_*.v` as design sources, and `constraints.xdc` as a constraint.
3. In the Tcl console, `cd` to this folder and run `source create_bram_ip.tcl`.
   It creates `bubble_bram`: True Dual Port RAM, 1024 x 16 bits, loaded from
   `inputs.coe`, output registers on. If the project still has the older
   single-port `bubble_bram`, remove that IP first.
4. Add `testbench.v`, `tb_*.v`, `tb_sort_coverage.sv` and `sort_assertions.sv`
   as simulation sources.
5. Run synthesis and implementation, and generate the bitstream.

## Running on the board

1. Program the board and put SW0 (`rst_n`) up.
2. `pip install pyserial`, then, with your own COM port:

```
python uart_sort.py --port COM9 17 35 15 48 37
python uart_sort.py --port COM9 --random 100
```

## Parameters that must agree

| Parameter (`top_module.v`) | Must match |
|---|---|
| `NUM_VALS` (up to 1024 with the serial engine) | `NUM_VALS` in `uart_sort.py` |
| `DATA_WIDTH`, `ADDR_WIDTH` | Width and depth of the BRAM IP |
| `READ_LATENCY` | The IP's "Primitives Output Register" setting: 2 if on, 1 if off |
| `SORT_CYCLES` (parallel engine) | `set_multicycle_path` in `constraints.xdc`: setup = `SORT_CYCLES`, hold = `SORT_CYCLES - 1` |

If you change `NUM_VALS` with the parallel engine, check the timing report:
5 values need 3 clocks, more values need more.

## Simulation

Set one of the testbenches as the simulation top, run **Run Simulation ->
Behavioral**, then `run all`. Each prints `TEST PASSED` or `TEST FAILED`.
The modules are `tb_top_module`, `tb_sort_engines`, `tb_uart_rx`,
`tb_bubble_sort` and `tb_sort_coverage`.

Bug injection runs outside the Vivado project and does not change any file here:

```
python bug_injection.py
```

## Verification

| Check | Result |
|---|---|
| Sort engines against a software bubble sort: about 4,500 lists, 2 to 1024 values, BRAM latency 1 and 2 | Pass. The serial engine's clock and swap counts match the software version exactly. |
| `bubble_sort` network alone: 1010 tests | Pass |
| UART receiver: all 256 byte values at the exact baud rate and 3% slow and fast, plus glitch and bad stop bit | Pass |
| Full system with the BRAM IP: 6 configurations (both engines, latency 1 and 2, 64 values, real 115200 baud) | Pass |
| Functional coverage of both sort engines, 5 values | 100% of the defined coverage points. 1,000 plain random lists alone reached about 80%. |
| Assertions on both sort engines: 19 rules | No failures |
| Bug injection: 21 deliberate bugs, one at a time | All 21 caught |
| `uart_sort.py` talking to the simulated FPGA | 5 of 5 lists correct |
| Gate-level timing simulation after place and route, both engines | Pass at 100 MHz |

The system test covers random lists, a list that stops half way, a corrupted
byte, and a reset in the middle of a reply. The testbenches and the bug
injection script are in this repo. The Python and gate-level runs were done
separately.

**Coverage** records which cases were really tested: the starting order,
duplicates, the values 0000 and FFFF, values on both sides of 8000 (finds signed
compares), every number of swaps (0 to 10) and passes (1 to 4), the position of
the smallest and largest value, back-to-back lists, and the state the engine was
in when it was reset.

**Assertions** check rules on every clock, for example: `done` lasts one clock,
the serial engine swaps exactly when the left value is greater, and it never
goes past the end of the list.

One injected bug shows why the assertions are needed. If the parallel engine
captures its result one clock too early, the simulated result is still correct,
because a behavioral simulation has no gate delays. On a real chip it would
break the 3-clock rule in `constraints.xdc`. Only the assertion catches it.

## Results (Vivado 2022.2, after implementation, 100 MHz)

| | Serial, 5 values | Serial, 1024 values | Parallel, 5 values |
|---|---|---|---|
| LUTs / FFs | 218 / 180 | 218 / 180 | 616 / 327 |
| Block RAM | 1 RAMB18 | 1 RAMB18 | 1 RAMB18 |
| Worst setup slack | 4.185 ns | 4.237 ns | 4.108 ns |
| Worst hold slack | 0.094 ns | 0.113 ns | 0.043 ns |
| Power (Vivado estimate) | 0.077 W | 0.077 W | 0.079 W |

The serial design uses about 1% of the chip's 20,800 LUTs.

## Limitations

- The list length is fixed when the design is built (`NUM_VALS`).
- Values are unsigned 16-bit numbers.
- The serial engine takes on the order of N² clocks, so it is small rather
  than fast for long lists: up to 1,571,329 clocks (about 16 ms) for 1024 values.
