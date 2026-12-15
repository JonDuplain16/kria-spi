"""Print the KR260 UART (115200 8N1) for N seconds.   py tools/uart.py [seconds] [port]
The board's USB cable (J4) shows up as four COM ports; the UART is normally the second one."""
import sys, time, serial
secs = float(sys.argv[1]) if len(sys.argv) > 1 else 10
port = sys.argv[2] if len(sys.argv) > 2 else "COM4"
s = serial.Serial(port, 115200, timeout=0.1)
end = time.time() + secs
while time.time() < end:
    d = s.read(4096)
    if d:
        sys.stdout.write(d.decode(errors="replace")); sys.stdout.flush()
