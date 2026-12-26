"""Send lists of numbers to the FPGA, read them back sorted, and check them.

    python uart_sort.py 17 35 15 48 37          sort these numbers
    python uart_sort.py 0x11 0x23 0xF 0x30 0x25 hex works too
    python uart_sort.py --random 100            test 100 random lists

Use --port to pick the serial port (default COM9). Needs: pip install pyserial
"""
import argparse
import random
import sys

NUM_VALS = 5  # must match NUM_VALS in top_module.v
BAUD_RATE = 115200


def sort_on_fpga(ser, values):
    """Send one list and return the FPGA's reply (largest first)."""
    ser.reset_input_buffer()
    ser.write(b"".join(v.to_bytes(2, "big") for v in values))
    reply = ser.read(2 * len(values))
    if len(reply) != 2 * len(values):
        raise TimeoutError(
            f"got {len(reply)} of {2 * len(values)} bytes. Is the board "
            "programmed, SW0 up, the port right, and NUM_VALS the same as in "
            "top_module.v?")
    return [int.from_bytes(reply[i:i + 2], "big") for i in range(0, len(reply), 2)]


def main():
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("values", nargs="*", type=lambda s: int(s, 0),
                        help=f"{NUM_VALS} numbers from 0 to 65535")
    parser.add_argument("--random", type=int, metavar="N", help="test N random lists")
    parser.add_argument("--port", default="COM9")
    args = parser.parse_args()

    if args.random is not None:
        if args.values or args.random < 1:
            parser.error("--random takes a count of at least 1 and no other numbers")
        lists = [[random.randrange(65536) for _ in range(NUM_VALS)]
                 for _ in range(args.random)]
    else:
        if len(args.values) != NUM_VALS or not all(0 <= v <= 65535 for v in args.values):
            parser.error(f"give exactly {NUM_VALS} numbers from 0 to 65535, or --random N")
        lists = [args.values]

    import serial  # here, so --help works without pyserial

    # Time for the bytes both ways at 10 bits each, plus 2 s of margin
    timeout = 2 + 2 * 2 * NUM_VALS * 10 / BAUD_RATE
    failures = 0
    try:
        with serial.Serial(args.port, BAUD_RATE, timeout=timeout) as ser:
            for values in lists:
                result = sort_on_fpga(ser, values)
                ok = result == sorted(values, reverse=True)
                failures += not ok
                if len(lists) == 1 or not ok:
                    print("sent:    ", *values)
                    print("received:", *result, "" if ok else "  <-- WRONG")
    except (serial.SerialException, TimeoutError) as err:
        sys.exit(f"Error: {err}")

    print(f"{len(lists) - failures} of {len(lists)} lists sorted correctly")
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
