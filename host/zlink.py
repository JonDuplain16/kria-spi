#!/usr/bin/env python3
"""zlink -- host side of the kria-net-spi (KR260) "ZL" UDP protocol (standard library only).

Library:
    from zlink import ZLink
    z = ZLink("192.168.50.10")
    z.ping()
    z.spi_write(data)                 # split into N equal parts, one per SPI lane; send and forget
    cyc = z.spi_write(data, ack=True) # same, but wait for the board's confirmation (DMA cycles)
    rx = z.spi_xfer(data)             # same, returns the MISO bytes
    z.gpio_dir(GPIO_HDR, 0x04, 0x04); z.gpio_write(GPIO_HDR, 0x04, 0x04)    # J21 pin 7 high
    z.spi_sync()                      # lockstep state + misalignment counter
    st, reply = z.request(0x1000, b"hello")   # your own commands (app_main.c)

Send and forget is the default: commands that return no data (spi_write, spi_cfg, gpio_write,
gpio_dir, reg_write, stats_clear) are sent without asking for a confirmation, the board sends
nothing back, and the call returns as soon as the datagrams are out. Pass ack=True to a call,
or ZLink(..., ack=True) / --ack for all calls, to wait for the board's status reply (with
retries). Commands that return data (spi_xfer, spi_read, ping, stats, ...) always wait.
Without confirmations nothing tells you about a lost or refused message: the board counts
them (stats: unacked_errors, rx_no_slot, spi_busy, rx_timeout), and flush() waits until it
has taken everything sent so far.

CLI:
    zlink.py [--ip IP] [--ack] ping | stats | bench | info
    zlink.py sync [on|off]   lockstep (all lanes cycle-identical SCLK/CS) state / switch
    zlink.py test            full hardware verification (uses SPI internal loopback; drives the
                             spare header + Pmod GPIO pins unless --no-pads)
    zlink.py soak [-n N]     random transfers, every byte checked
    zlink.py send FILE       spi_write a file
"""
import argparse
import os
import random
import socket
import struct
import sys
import time

MAGIC, VERSION = 0x4C5A, 1
F_ACK_REQ, F_REPLY = 0x01, 0x02
HDR = struct.Struct("<HBBHHIIIII")          # 28 bytes
CHUNK = 1408

CMD = dict(PING=0x0001, STATS=0x0002, STATS_CLEAR=0x0003, BENCH=0x0004,
           SPI_WRITE=0x0010, SPI_XFER=0x0011, SPI_READ=0x0012, SPI_CFG=0x0013, SPI_INFO=0x0014, SPI_SYNC=0x0015,
           GPIO_WRITE=0x0020, GPIO_READ=0x0021, GPIO_DIR=0x0022, REG_WRITE=0x0030, REG_READ=0x0031,
           ECHO=0x1000)
STATUS = {0: "OK", 1: "UNKNOWN_CMD", 2: "BAD_ARG", 3: "BUSY", 4: "TOO_BIG", 5: "HW_ERROR"}
GPIO_BOARD_OUT, GPIO_HDR, GPIO_PMOD1, GPIO_PMOD2, GPIO_PMOD3, GPIO_PMOD4 = 0, 1, 2, 3, 4, 5
LED0, LED1, FAN_OFF = 1, 2, 4               # GPIO_BOARD_OUT bits (fan_en_b: leave 0)
HDR_PINS = (3, 5, 7, 8, 10, 13, 18, 22, 26, 27, 28, 37)    # J21 pin of GPIO_HDR bit 0..11 (4 SPI domains)
PL_CLK_HZ = 100e6

STATS_FIELDS = ("rx_datagrams rx_bytes rx_msgs rx_bad rx_dup rx_filtered rx_no_slot rx_timeout rx_too_big "
                "tx_datagrams tx_retry tx_fail spi_jobs spi_bytes spi_errors spi_busy lwip_mem_err lwip_drop "
                "last_msg_us last_spi_cycles loop_max_us lwip_drop_sw rx_resets spi_sync_err unacked_errors").split()
BENCH_FIELDS = ("bytes memcpy_libc_kBps memcpy_neon_kBps memcpy_libc_hot_kBps memcpy_neon_hot_kBps flush_kBps "
                "rxpath_kBps gpio_write_ps reg_read_ns spi_cycles spi_kBps spi_lane_kbit").split()


class ZLError(Exception):
    def __init__(self, status, cmd):
        super().__init__("command 0x%04x failed: %s" % (cmd, STATUS.get(status, status)))
        self.status = status


class ZLink:
    def __init__(self, ip="192.168.50.10", port=5001, timeout=2.0, chunk=CHUNK, retries=3, pace_us=0, ack=False):
        self.addr = (ip, port)
        self.ack = ack                  # default for commands without return data: False = send and forget
        self.timeout = timeout
        self.chunk = chunk
        self.retries = retries
        self.pace_us = pace_us
        self.msg_id = random.randrange(1 << 31)
        self.s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        for opt in (socket.SO_RCVBUF, socket.SO_SNDBUF):
            try:
                self.s.setsockopt(socket.SOL_SOCKET, opt, 64 << 20)
            except OSError:
                pass
        self.s.connect(self.addr)
        self.lanes = None

    # ------------------------------------------------------------------ transport
    def _send(self, cmd, payload, flags, msg_id):
        n = len(payload)
        cnt = max(1, -(-n // self.chunk))
        mv = memoryview(payload)
        t_next = time.perf_counter()
        for k in range(cnt):
            off = k * self.chunk
            part = mv[off:off + self.chunk]
            self.s.send(HDR.pack(MAGIC, VERSION, flags, cmd, 0, msg_id, n, off, k, cnt) + part)
            if self.pace_us:
                t_next += self.pace_us * 1e-6
                while time.perf_counter() < t_next:
                    pass

    def _pump(self, partial, timeout):
        """receive until one reply message is complete -> (msg_id, status, data), or None on timeout.
        `partial` holds the replies still being reassembled (several can be in flight)."""
        deadline = time.monotonic() + timeout
        while True:
            left = deadline - time.monotonic()
            if left <= 0:
                return None
            self.s.settimeout(left)
            try:
                d = self.s.recv(65536)
            except socket.timeout:
                return None
            if len(d) < HDR.size:
                continue
            magic, ver, flags, cmd, st, mid, total, off, idx, ccnt = HDR.unpack_from(d)
            if magic != MAGIC or not flags & F_REPLY:
                continue
            e = partial.get(mid)
            if e is None:
                e = partial[mid] = [bytearray(total), set(), ccnt, st]
            if idx not in e[1]:
                e[1].add(idx)
                e[0][off:off + len(d) - HDR.size] = d[HDR.size:]
                deadline = time.monotonic() + timeout          # progress: extend
            if len(e[1]) == e[2]:
                del partial[mid]
                return mid, e[3], bytes(e[0])

    def _recv_reply(self, msg_id, timeout):
        """collect all chunks of the reply to msg_id -> (status, bytes); stale replies are dropped"""
        partial = {}
        while True:
            r = self._pump(partial, timeout)
            if r is None:
                return None
            if r[0] == msg_id:
                return r[1], r[2]

    def _next_id(self):
        self.msg_id = (self.msg_id + 1) & 0xFFFFFFFF
        return self.msg_id

    def pipeline(self, cmd, payloads, window=3, timeout=None):
        """send many messages with up to `window` in flight (the board queues them, so the
        network transfer of message k+1 overlaps the SPI clocking of message k).
        Returns [(status, data)] in order. Lost or BUSY messages are resent."""
        payloads = list(payloads)
        timeout = timeout or self._timeout_for(max(len(p) for p in payloads) if payloads else 0) * window
        out, inflight, partial, nxt = [None] * len(payloads), {}, {}, 0

        def send(i, tries):
            mid = self._next_id()
            self._send(cmd, payloads[i], F_ACK_REQ, mid)
            inflight[mid] = (i, tries)

        while nxt < len(payloads) or inflight:
            while nxt < len(payloads) and len(inflight) < window:
                send(nxt, 0)
                nxt += 1
            r = self._pump(partial, timeout)
            if r is None:                                   # nothing for `timeout`: resend all in flight
                for mid, (i, tries) in sorted(inflight.items(), key=lambda kv: kv[1][0]):
                    del inflight[mid]
                    if tries >= self.retries:
                        raise TimeoutError("message %d of %d lost %d times" % (i, len(payloads), tries + 1))
                    send(i, tries + 1)
                continue
            mid, st, data = r
            if mid not in inflight:
                continue
            i, tries = inflight.pop(mid)
            if st == 3 and tries < self.retries:            # BUSY: board queue full
                time.sleep(0.005)
                send(i, tries + 1)
                continue
            if st:
                raise ZLError(st, cmd)
            out[i] = (st, data)
        return out

    def request(self, cmd, payload=b"", timeout=None, check=True, want_reply=True):
        """send a message, wait for the reply -> (status, data). Retries the whole message."""
        payload = bytes(payload) if not isinstance(payload, (bytes, bytearray)) else payload
        timeout = timeout or self.timeout
        for attempt in range(self.retries + 1):
            mid = self._next_id()
            self._send(cmd, payload, F_ACK_REQ if want_reply else 0, mid)
            if not want_reply:
                return 0, b""
            r = self._recv_reply(mid, timeout)
            if r is None:
                continue
            st, data = r
            if st == 3 and attempt < self.retries:      # BUSY: board queue full, back off
                time.sleep(0.01 * (attempt + 1))
                continue
            if check and st:
                raise ZLError(st, cmd)
            return st, data
        raise TimeoutError("no reply to command 0x%04x after %d attempts" % (cmd, self.retries + 1))

    def command(self, cmd, payload=b"", ack=None, timeout=None):
        """a command that returns no data. ack=None uses the ZLink default (send and forget unless
        ack=True was given): returns None at once. With ack: waits for the status reply, raises
        ZLError on failure, returns the reply payload."""
        if not (self.ack if ack is None else ack):
            self._send(cmd, payload, 0, self._next_id())
            return None
        return self.request(cmd, payload, timeout=timeout)[1]

    def flush(self, timeout=None):
        """wait until the board has received and dispatched everything sent so far (a ping round
        trip: the board handles messages in order). SPI jobs may still be clocking out."""
        self.request(CMD["PING"], timeout=timeout)

    # ------------------------------------------------------------------ commands
    def ping(self):
        _, d = self.request(CMD["PING"])
        fw, dma_id, lanes, nports, rchunk, slot, nslots, up = struct.unpack("<IIBBHIIQ", d[:28])
        self.lanes = lanes
        return dict(fw="%d.%d.%d" % (fw >> 16, fw >> 8 & 255, fw & 255), dma_id="%08x" % dma_id, lanes=lanes,
                    gpio_ports=nports, reply_chunk=rchunk, slot_size=slot, slots=nslots, uptime_s=up / 1e6)

    def stats(self):
        _, d = self.request(CMD["STATS"])
        return dict(zip(STATS_FIELDS, struct.unpack("<%dI" % (len(d) // 4), d)))

    def stats_clear(self, ack=None):
        self.command(CMD["STATS_CLEAR"], ack=ack)

    def bench(self):
        _, d = self.request(CMD["BENCH"], timeout=20)
        return dict(zip(BENCH_FIELDS, struct.unpack("<%dI" % (len(d) // 4), d)))

    def _timeout_for(self, nbytes):
        n = self.lanes or 4
        return max(self.timeout, nbytes / n * 8 / 1e6 * 4 / 1e3 + 2)     # >= 4x the 1 Mbit/s-per-lane time

    def spi_write(self, data, ack=None):
        """clock data out, split into N equal lane parts. Send and forget by default (returns
        None at once). With ack=True: waits until the data is fully clocked out and returns the
        DMA cycles (100 MHz). The board holds 4 messages (one clocking, the rest queued): if you
        send faster than the SPI lanes drain, without ack the excess is dropped and counted."""
        d = self.command(CMD["SPI_WRITE"], data, ack=ack, timeout=self._timeout_for(len(data)))
        return struct.unpack("<I", d[:4])[0] if d is not None and len(d) >= 4 else None

    def spi_write_many(self, chunks, window=3):
        """spi_write a sequence of buffers back to back with confirmations as flow control
        (pipelined, nothing is ever dropped); returns DMA cycles of each"""
        return [struct.unpack("<I", d[:4])[0] for _, d in self.pipeline(CMD["SPI_WRITE"], chunks, window)]

    def spi_xfer(self, data):
        _, d = self.request(CMD["SPI_XFER"], data, timeout=self._timeout_for(len(data)))
        return d

    def spi_read(self, bytes_per_lane, fill=0xFF):
        _, d = self.request(CMD["SPI_READ"], struct.pack("<IB3x", bytes_per_lane, fill),
                            timeout=self._timeout_for(bytes_per_lane * (self.lanes or 4)))
        return d

    def spi_cfg(self, lane_mask=0xFFFF, sclk_div=2, mode=0, lsb_first=0, cs_active_high=0, loopback=0,
                cs_setup=2, cs_hold=4, cs_idle=4, miso_delay=0, frame_bytes=0, ack=None):
        self.command(CMD["SPI_CFG"], struct.pack("<IBBBBBBBBBBH", lane_mask, sclk_div, mode, lsb_first,
                                                 cs_active_high, loopback, cs_setup, cs_hold, cs_idle,
                                                 miso_delay, 0, frame_bytes), ack=ack)

    def spi_sync(self, enable=None, clear=False):
        """lockstep: enable True/False switches it, None leaves it. Returns (enabled, sync_err):
        sync_err = FPGA clock cycles in which SCLK/CS differed between lanes (read before the clear)"""
        _, d = self.request(CMD["SPI_SYNC"], struct.pack("<BB2x", 0xFF if enable is None else int(bool(enable)), int(clear)))
        en, err = struct.unpack("<II", d[:8])
        return bool(en), err

    def spi_info(self):
        _, d = self.request(CMD["SPI_INFO"])
        keys = "mask sclk_div mode lsb_first cs_active_high loopback cs_setup cs_hold cs_idle miso_delay pad frame_bytes"
        return [dict(zip(keys.split(), struct.unpack_from("<IBBBBBBBBBBH", d, o))) for o in range(0, len(d), 16)]

    def gpio_write(self, port, mask, value, ack=None):
        self.command(CMD["GPIO_WRITE"], struct.pack("<B3xII", port, mask, value), ack=ack)

    def gpio_dir(self, port, mask, outputs, ack=None):
        self.command(CMD["GPIO_DIR"], struct.pack("<B3xII", port, mask, outputs), ack=ack)

    def gpio_read(self, port):
        _, d = self.request(CMD["GPIO_READ"], struct.pack("<B3xII", port, 0, 0))
        return struct.unpack("<I", d)[0]

    def reg_write(self, addr, value, ack=None):
        self.command(CMD["REG_WRITE"], struct.pack("<II", addr, value), ack=ack)

    def reg_read(self, addr):
        _, d = self.request(CMD["REG_READ"], struct.pack("<II", addr, 0))
        return struct.unpack("<I", d)[0]

    def echo(self, data):
        return self.request(CMD["ECHO"], data, timeout=10)[1]


# ====================================================================== verification
class Suite:
    def __init__(self, z):
        self.z, self.ok, self.fail = z, 0, 0

    def check(self, cond, name, detail=""):
        if cond:
            self.ok += 1
            print("  PASS %s %s" % (name, detail))
        else:
            self.fail += 1
            print("  FAIL %s %s" % (name, detail))
        return cond


def rnd(n):
    return os.urandom(n)


def cmd_test(z, args):
    t = Suite(z)
    z.ack = True                      # functional checks use confirmations; send-and-forget has its own section
    info = z.ping()
    print("board:", info)
    n = info["lanes"]
    t.check(n >= 1, "lanes", n)
    z.stats_clear()

    print("[echo / reassembly]")
    for size in (0, 1, 27, 1407, 1408, 1409, 2 * 1408, 10000, 65536, 1 << 20, 4 << 20):
        d = rnd(size)
        t0 = time.perf_counter()
        r = z.echo(d)
        dt = time.perf_counter() - t0
        t.check(r == d, "echo %d B" % size, "%.1f ms, %.1f MB/s round trip" % (dt * 1e3, 2 * size / dt / 1e6))

    print("[gpio]")
    z.gpio_write(GPIO_BOARD_OUT, LED0 | LED1, LED1)
    t.check(z.gpio_read(GPIO_BOARD_OUT) & 7 == LED1, "LED register readback (fan enable untouched)")
    z.gpio_write(GPIO_BOARD_OUT, LED0 | LED1, LED0)
    if args.no_pads:
        print("  skipped: header / Pmod pad tests (--no-pads)")
    else:
        for port, name, width in ((GPIO_HDR, "header", info["gpio_ports"] and 12), (GPIO_PMOD1, "pmod 1", 8),
                                  (GPIO_PMOD2, "pmod 2", 8), (GPIO_PMOD3, "pmod 3", 8), (GPIO_PMOD4, "pmod 4", 8)):
            m = (1 << width) - 1
            z.gpio_dir(port, m, m)
            ok = True
            for v in (0x000, 0xFFF, 0xA5A, 0x5A5, 0x001, 0x800):
                z.gpio_write(port, m, v & m)
                got = z.gpio_read(port) & m
                ok &= got == v & m
            t.check(ok, "%s drive + pad readback" % name)
            z.gpio_write(port, m, 0)
            z.gpio_dir(port, m, 0x00)

    print("[spi: MISO pins, nothing attached -> pull-ups read 0xFF]")
    z.spi_cfg(loopback=0)
    r = z.spi_read(1000, fill=0x00)
    t.check(len(r) == 1000 * n and r == b"\xff" * len(r), "spi_read idle MISO", "%d B" % len(r))

    print("[spi: internal loopback, every mode / bit order / divider]")
    en, _ = z.spi_sync(enable=True, clear=True)
    t.check(en, "lockstep enabled")
    for div in (1, 2, 4):
        for mode in range(4):
            for lsb in (0, 1):
                z.spi_cfg(sclk_div=div, mode=mode, lsb_first=lsb, loopback=1)
                d = rnd(4096 * n)
                r = z.spi_xfer(d)
                t.check(r == d, "xfer div%d mode%d lsb%d" % (div, mode, lsb))
    z.spi_cfg(sclk_div=2, loopback=1)
    print("[spi: sizes and alignment]")
    for per in (1, 3, 7, 8, 9, 1000, 1408, 1409, 65536, 262147):
        d = rnd(per * n)
        r = z.spi_xfer(d)
        t.check(r == d, "xfer %d B/lane" % per)
    st, _ = z.request(CMD["SPI_XFER"], rnd(n * 10 + 1), check=False)
    t.check(st == 2, "length not divisible by lanes rejected", STATUS.get(st))
    r = z.spi_read(5000, fill=0xC3)
    t.check(r == b"\xc3" * (5000 * n), "spi_read fill (loopback)")
    print("[spi: lane split -- each lane gets exactly its quarter]")
    per = 4096
    d = b"".join(bytes([0x11 * (i + 1)]) * per for i in range(n))
    r = z.spi_xfer(d)
    t.check(r == d, "lane i carries part i")

    print("[spi: lockstep -- SCLK/CS of all lanes cycle-identical (FPGA monitor)]")
    en, err = z.spi_sync()
    t.check(en and err == 0, "no misaligned cycle in any transfer so far", "sync_err=%d" % err)
    if n > 1:
        z.spi_cfg(lane_mask=1, sclk_div=2, mode=2, loopback=1)        # lane 0 alone: CPOL = 1
        d = rnd(256 * n)
        r = z.spi_xfer(d)
        _, err = z.spi_sync(clear=True)
        t.check(r == d and err > 0, "monitor sees a lane with different settings", "sync_err=%d" % err)
        z.spi_cfg(sclk_div=2, loopback=1)
        z.spi_sync(enable=False)
        d = rnd(1000 * n)
        r = z.spi_xfer(d)
        en, err = z.spi_sync(enable=True)
        t.check(r == d and en and err == 0, "free-running lanes (lockstep off) still transfer; back on")
    d = rnd(3 * 1000 * n)
    z.spi_cfg(sclk_div=2, loopback=1, frame_bytes=3)
    r = z.spi_xfer(d)
    z.spi_cfg(sclk_div=2, loopback=1)
    t.check(r == d and z.spi_sync()[1] == 0, "lockstep with CS framing every 3 bytes")

    print("[send and forget: the default mode, no confirmations]")
    z.ack = False
    z.flush()
    polls, s0 = 0, z.stats()
    k, per = 8, 64 << 10
    lane_Bps = 25e6 / 8
    t0 = time.perf_counter()
    for i in range(k):
        r = z.spi_write(rnd(per * n))                    # returns at once
        t_next = t0 + (i + 1) * per / lane_Bps * 1.15    # stay just under the SPI drain rate
        while time.perf_counter() < t_next:
            pass
    t_send = time.perf_counter() - t0
    t.check(r is None, "spi_write returns without waiting")
    z.gpio_write(GPIO_BOARD_OUT, LED1, LED1)             # unconfirmed GPIO write ...
    z.spi_write(rnd(n * 10 + 1))                         # ... and a bad one (length): refused silently
    z.flush()
    deadline = time.time() + 10
    while True:
        s1 = z.stats(); polls += 1
        if s1["spi_jobs"] - s0["spi_jobs"] >= k or time.time() > deadline:
            break
        time.sleep(0.02)
    t.check(s1["spi_jobs"] - s0["spi_jobs"] == k and s1["spi_bytes"] - s0["spi_bytes"] == k * per * n,
            "all %d unconfirmed writes clocked out" % k, "%.2f MB/s sent" % (k * per * n / t_send / 1e6))
    t.check(z.gpio_read(GPIO_BOARD_OUT) & LED1 == LED1, "unconfirmed gpio_write took effect")
    s2 = z.stats()
    # the only datagrams the board sent: one per stats / ping / gpio_read request made here
    t.check(s2["tx_datagrams"] - s0["tx_datagrams"] == polls + 3, "board sent no confirmations",
            "%d datagrams for %d data requests" % (s2["tx_datagrams"] - s0["tx_datagrams"], polls + 3))
    t.check(s2["unacked_errors"] - s0["unacked_errors"] == 1, "refused unconfirmed command is counted, not answered")
    cyc = z.spi_write(rnd(4096 * n), ack=True)
    t.check(isinstance(cyc, int) and cyc > 4096 * 16, "confirmation on request (ack=True) returns DMA cycles", cyc)
    st, _ = z.request(CMD["SPI_WRITE"], rnd(n * 10 + 1), check=False)
    t.check(st == 2, "with confirmation the refusal is reported", STATUS.get(st))
    z.gpio_write(GPIO_BOARD_OUT, LED0 | LED1, LED0, ack=True)
    z.stats_clear(ack=True)
    z.ack = True

    print("[spi: clock rate measured by the DMA cycle counter]")
    per = 1 << 20
    cyc = z.spi_write(rnd(per * n))
    mbit = per * 8 / (cyc / PL_CLK_HZ) / 1e6
    t.check(abs(mbit - 25.0) < 0.25, "25 MHz SCLK, %d lanes in parallel, lockstep" % n,
            "%.3f Mbit/s per lane, %.2f MB/s total, %d cycles for %d B/lane" % (mbit, mbit * n / 8, cyc, per))

    print("[pipelining: messages queue on the board while the SPI lanes run]")
    k, per = 16, 256 << 10
    bufs = [rnd(per * n) for _ in range(k)]
    t0 = time.perf_counter()
    z.spi_write_many(bufs, window=3)
    dt = time.perf_counter() - t0
    rate, limit = k * per * n / dt / 1e6, 25e6 / 8 * n / 1e6
    t.check(rate > (0.80 if args.sim else 0.95) * limit, "%d x %d KB pipelined" % (k, per * n >> 10),
            "%.2f MB/s end to end = %.1f%% of the SPI limit %.2f MB/s" % (rate, 100 * rate / limit, limit))

    print("[board counters]")
    s = z.stats()
    for key in ("rx_bad", "rx_timeout", "tx_fail", "spi_errors", "rx_no_slot", "spi_sync_err"):
        t.check(s[key] == 0, key, s[key])
    print("  info", {k: s[k] for k in ("rx_datagrams", "rx_msgs", "rx_dup", "tx_retry", "loop_max_us", "lwip_drop")})
    print("[bench]")
    b = z.bench()
    for k_, v in b.items():
        print("  %-22s %d" % (k_, v))
    z.spi_cfg(loopback=0)
    z.ack = args.ack
    print("\nRESULT: %d passed, %d failed" % (t.ok, t.fail))
    return t.fail == 0


def report_mismatch(i, sent, got):
    """print where a reply differs: byte ranges, reply chunk indexes and SPI lanes"""
    print("MISMATCH iteration %d: sent %d B, got %d B" % (i, len(sent), len(got)))
    n = min(len(sent), len(got))
    bad = [k for k in range(n) if sent[k] != got[k]]
    if not bad:
        return
    chunks = sorted({k // CHUNK for k in bad})
    print("  %d bytes differ, first at %d, last at %d; reply chunks %s" % (len(bad), bad[0], bad[-1], chunks[:20]))
    k = bad[0]
    print("  sent[%d:+16] %s" % (k, sent[k:k + 16].hex()))
    print("  got [%d:+16] %s" % (k, got[k:k + 16].hex()))
    j = got.find(got[k:k + 16]) if got[k:k + 16] in sent else -1
    print("  the wrong bytes appear in the sent data at offset %d" % sent.find(got[k:k + 16]) if j >= 0 else
          "  the wrong bytes do not appear in the sent data")


def cmd_soak(z, args):
    info = z.ping()
    n = info["lanes"]
    z.spi_cfg(loopback=1, ack=True)
    z.stats_clear(ack=True)
    t0 = time.perf_counter()
    total = errors = 0
    for i in range(args.n):
        per = random.choice(args.sizes)
        d = rnd(per * n)
        if args.echo and i % 2:
            r = z.echo(d)                     # exercises the reply path without SPI
        else:
            r = z.spi_xfer(d)
        total += len(d)
        if r != d:
            errors += 1
            report_mismatch(i, d, r)
        if i % 50 == 49:
            dt = time.perf_counter() - t0
            print("  %d transfers, %.1f MB, %d errors, %.2f MB/s" % (i + 1, total / 1e6, errors, total / dt / 1e6))
    s = z.stats()
    z.spi_cfg(loopback=0, ack=True)
    print("SOAK: %d transfers, %.1f MB, %d data errors, board: rx_bad=%d timeouts=%d spi_errors=%d retries(host)=?"
          % (args.n, total / 1e6, errors, s["rx_bad"], s["rx_timeout"], s["spi_errors"]))
    return errors == 0


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--ip", default="192.168.50.10")
    ap.add_argument("--port", type=int, default=5001)
    ap.add_argument("--pace-us", type=float, default=0, help="gap between datagrams (if the link drops bursts)")
    ap.add_argument("--ack", action="store_true", help="wait for the board's confirmation of every command "
                    "(default: send and forget for commands that return no data)")
    sub = ap.add_subparsers(dest="cmd", required=True)
    for c in ("ping", "stats", "bench", "info"):
        sub.add_parser(c)
    p = sub.add_parser("test")
    p.add_argument("--no-pads", action="store_true", help="do not drive the spare header / Pmod GPIO pins")
    p.add_argument("--sim", action="store_true", help="target is host/fwsim (relaxed throughput limit)")
    p = sub.add_parser("sync"); p.add_argument("state", nargs="?", choices=("on", "off"))
    p = sub.add_parser("soak"); p.add_argument("-n", type=int, default=500)
    p.add_argument("--sizes", type=lambda v: [int(x) for x in v.split(",")],
                   default=[1, 8, 100, 1408, 4096, 50000, 300000], help="bytes per lane, comma separated")
    p.add_argument("--echo", action="store_true", help="alternate SPI transfers with echo (reply-path stress)")
    p = sub.add_parser("send"); p.add_argument("file")
    a = ap.parse_args()
    z = ZLink(a.ip, a.port, pace_us=a.pace_us, ack=a.ack)
    if a.cmd == "ping":
        t0 = time.perf_counter(); r = z.ping(); dt = time.perf_counter() - t0
        print(r, "rtt %.3f ms" % (dt * 1e3))
    elif a.cmd == "stats":
        for k, v in z.stats().items():
            print("%-16s %d" % (k, v))
    elif a.cmd == "bench":
        for k, v in z.bench().items():
            print("%-22s %d" % (k, v))
    elif a.cmd == "info":
        z.ping()
        for i, c in enumerate(z.spi_info()):
            print("lane", i, c)
        print("lockstep %s, sync_err %d" % z.spi_sync())
    elif a.cmd == "sync":
        en, err = z.spi_sync(enable=None if a.state is None else a.state == "on")
        print("lockstep %s, sync_err %d" % ("on" if en else "off", err))
    elif a.cmd == "test":
        sys.exit(0 if cmd_test(z, a) else 1)
    elif a.cmd == "soak":
        sys.exit(0 if cmd_soak(z, a) else 1)
    elif a.cmd == "send":
        data = open(a.file, "rb").read()
        z.ping()
        cyc = z.spi_write(data)
        print("cycles %d" % cyc if cyc is not None else "sent (no confirmation requested; use --ack to wait for it)")


if __name__ == "__main__":
    main()
