#!/usr/bin/env python3
"""Left-click at points on a headless compositor, through
zwlr_virtual_pointer_v1, speaking the Wayland wire protocol directly (no
libraries). For the headless tests only: nothing here is installed.

  vpointer.py WIDTH HEIGHT X,Y[,N] [X,Y[,N] ...]

WIDTH and HEIGHT are the output's size; each X,Y is clicked in turn, a
quarter of a second apart, or with N, scrolled N wheel steps there
(negative: up). Needs WAYLAND_DISPLAY and XDG_RUNTIME_DIR.
"""
import os
import socket
import struct
import sys
import time

BTN_LEFT = 0x110


class Conn:
    def __init__(self):
        path = os.path.join(os.environ["XDG_RUNTIME_DIR"], os.environ["WAYLAND_DISPLAY"])
        self.s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.s.connect(path)
        self.next_id = 2  # 1 is wl_display
        self.buf = b""

    def new_id(self):
        i = self.next_id
        self.next_id += 1
        return i

    def send(self, obj, opcode, payload=b""):
        size = 8 + len(payload)
        self.s.sendall(struct.pack("<II", obj, (size << 16) | opcode) + payload)

    def events(self):
        """Every event the compositor sends, as (object, opcode, payload)."""
        while True:
            while len(self.buf) >= 8:
                obj, word = struct.unpack_from("<II", self.buf)
                size = word >> 16
                if len(self.buf) < size:
                    break
                payload = self.buf[8:size]
                self.buf = self.buf[size:]
                yield obj, word & 0xFFFF, payload
            data = self.s.recv(65536)
            if not data:
                raise SystemExit("compositor closed the connection")
            self.buf += data

    def roundtrip(self):
        cb = self.new_id()
        self.send(1, 0, struct.pack("<I", cb))  # wl_display.sync
        for obj, op, payload in self.events():
            if obj == 1 and op == 0:  # wl_display.error
                raise SystemExit("protocol error: %r" % (payload,))
            if obj == cb:
                return


def wl_string(s):
    b = s.encode() + b"\0"
    return struct.pack("<I", len(b)) + b + b"\0" * (-len(b) % 4)


def read_string(payload, off):
    (n,) = struct.unpack_from("<I", payload, off)
    s = payload[off + 4: off + 4 + n - 1].decode()
    return s, off + 4 + n + (-n % 4)


def main():
    if len(sys.argv) < 4:
        raise SystemExit(__doc__)
    width, height = int(sys.argv[1]), int(sys.argv[2])
    points = [tuple(int(v) for v in p.split(",")) for p in sys.argv[3:]]

    c = Conn()
    registry = c.new_id()
    c.send(1, 1, struct.pack("<I", registry))  # wl_display.get_registry
    cb = c.new_id()
    c.send(1, 0, struct.pack("<I", cb))
    manager_name = None
    for obj, op, payload in c.events():
        if obj == registry and op == 0:  # global
            (name,) = struct.unpack_from("<I", payload)
            iface, _ = read_string(payload, 4)
            if iface == "zwlr_virtual_pointer_manager_v1":
                manager_name = name
        elif obj == cb:
            break
    if manager_name is None:
        raise SystemExit("the compositor has no zwlr_virtual_pointer_manager_v1")
    manager = c.new_id()
    c.send(registry, 0, struct.pack("<I", manager_name) + wl_string("zwlr_virtual_pointer_manager_v1")
           + struct.pack("<II", 1, manager))  # wl_registry.bind
    pointer = c.new_id()
    c.send(manager, 0, struct.pack("<II", 0, pointer))  # create_virtual_pointer(seat=null)
    c.roundtrip()

    def now():
        return int(time.monotonic() * 1000) & 0xFFFFFFFF

    for point in points:
        x, y = point[0], point[1]
        c.send(pointer, 1, struct.pack("<IIIII", now(), x, y, width, height))  # motion_absolute
        c.send(pointer, 4)  # frame
        c.roundtrip()
        time.sleep(0.08)
        if len(point) == 3:
            step = 1 if point[2] > 0 else -1
            for _ in range(abs(point[2])):
                c.send(pointer, 5, struct.pack("<I", 0))  # axis_source(wheel)
                c.send(pointer, 7, struct.pack("<IIii", now(), 0, step * 10 * 256, step))  # axis_discrete
                c.send(pointer, 4)
                c.roundtrip()
                time.sleep(0.05)
            time.sleep(0.4)
            continue
        for state in (1, 0):
            c.send(pointer, 2, struct.pack("<III", now(), BTN_LEFT, state))  # button
            c.send(pointer, 4)
            c.roundtrip()
            time.sleep(0.04)
        time.sleep(0.25)


if __name__ == "__main__":
    main()
