"""Mock ZL board for testing host/zlink.py without hardware: echo (0x1000), SPI_WRITE (ACK with
fake cycles after a delay, queue of 4), random datagram loss in both directions.
    py host/tests/mock_board.py   (runs a self-test of the host library against it)"""
import os, random, socket, struct, sys, threading, time
sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import zlink

HDR = zlink.HDR

def board(sock, loss, stop):
    msgs = {}
    queue = []                      # (done_time, addr, hdr) pending SPI ACKs
    sock.settimeout(0.001)
    while not stop.is_set():
        now = time.monotonic()
        while queue and queue[0][0] <= now:
            _, addr, (cmd, mid) = queue.pop(0)
            send(sock, addr, cmd, mid, 0, struct.pack("<I", 12345), loss)
        try:
            d, addr = sock.recvfrom(65536)
        except socket.timeout:
            continue
        if random.random() < loss:
            continue
        magic, ver, flags, cmd, st, mid, total, off, idx, cnt = HDR.unpack_from(d)
        key = (addr, mid)
        m = msgs.setdefault(key, [bytearray(total), set(), cnt])
        if idx in m[1]:
            continue
        m[1].add(idx); m[0][off:off + len(d) - 28] = d[28:]
        if len(m[1]) < cnt:
            continue
        del msgs[key]
        if cmd == 0x1000:
            send(sock, addr, cmd, mid, 0, bytes(m[0]), loss)
        elif cmd == 0x0010:
            if len(queue) >= 4:
                send(sock, addr, cmd, mid, 3, b"", loss)          # BUSY
            else:
                t0 = queue[-1][0] if queue else time.monotonic()
                queue.append((t0 + len(m[0]) / 12.5e6, addr, (cmd, mid)))
        else:
            send(sock, addr, cmd, mid, 1, b"", loss)

def send(sock, addr, cmd, mid, st, data, loss):
    cnt = max(1, -(-len(data) // 1408))
    for k in range(cnt):
        part = data[k * 1408:(k + 1) * 1408]
        if random.random() < loss:
            continue
        sock.sendto(HDR.pack(0x4C5A, 1, 2, cmd, st, mid, len(data), k * 1408, k, cnt) + part, addr)

if __name__ == "__main__":
    for loss in (0.0, 0.0002):
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.bind(("127.0.0.1", 0))
        s.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 32 << 20)
        stop = threading.Event()
        th = threading.Thread(target=board, args=(s, loss, stop), daemon=True); th.start()
        z = zlink.ZLink("127.0.0.1", s.getsockname()[1], timeout=0.5, retries=6)
        z.lanes = 4
        ok = True
        for n in (0, 1, 1408, 1409, 100000, 2 << 20):
            d = os.urandom(n)
            ok &= z.echo(d) == d
        t0 = time.perf_counter()
        bufs = [os.urandom(256 << 10) for _ in range(12)]
        cyc = z.spi_write_many(bufs, window=3)
        dt = time.perf_counter() - t0
        ok &= cyc == [12345] * 12
        rate = 12 * (256 << 10) / dt / 1e6
        print("loss %.3f: echo+pipeline %s, pipelined %.2f MB/s (mock SPI limit 12.5)" % (loss, "OK" if ok else "FAIL", rate))
        stop.set(); th.join(); s.close()
        if not ok: sys.exit(1)
    print("MOCK PASS")
