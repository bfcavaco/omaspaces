#!/usr/bin/env python3
"""Minimal Wayland wire proxy: nested Hyprland  <->  headless sway host.

Why: aquamarine 0.16 (Hyprland 0.57.2) binds xdg_wm_base version 6 whatever
the host compositor advertises. sway 1.12 / wlroots 0.20 advertises 5, so
libwayland-server kills the connection ("invalid version for global
xdg_wm_base (N): expected at most 5, got 6") and Hyprland aborts with "no
allocator available". xdg-shell v6 only added an enum value (the toplevel
"suspended" state), no request, so binding v5 instead is harmless.

What: forwards every byte and every fd (SCM_RIGHTS) unchanged, except the
version argument of wl_registry.bind, clamped to the version the host
advertised for that global. One thread per direction (blocking sockets, so
no deadlock), whole messages only, fds always sent with (or before) the
bytes of the message that uses them.

usage: wlproxy.py LISTEN_PATH UPSTREAM_PATH [LOGFILE]
"""
import array
import os
import socket
import struct
import sys
import threading
import time

MAX_FDS = 28  # libwayland's per-message fd limit (MAX_FDS_OUT)
LOG = None


def log(msg):
    line = f"{time.strftime('%H:%M:%S')} {msg}\n"
    if LOG:
        with open(LOG, "a") as f:
            f.write(line)
    else:
        sys.stderr.write(line)


class Conn:
    def __init__(self, client, upstream, cid):
        self.client, self.upstream, self.cid = client, upstream, cid
        self.registries = set()
        self.advertised = {}  # (registry_id, global_name) -> (interface, version)
        self.lock = threading.Lock()
        self.closed = False

    def close(self):
        with self.lock:
            if self.closed:
                return
            self.closed = True
        for s in (self.client, self.upstream):
            try:
                s.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            s.close()
        log(f"conn {self.cid}: closed")


def read_string(buf, off):
    """Wayland string at absolute offset off -> (text, absolute offset after it)."""
    (n,) = struct.unpack_from("=I", buf, off)
    text = bytes(buf[off + 4 : off + 4 + max(n - 1, 0)]).decode("utf-8", "replace")
    return text, off + 4 + ((n + 3) & ~3)


def inspect(conn, buf, start, size, is_request):
    obj, word = struct.unpack_from("=II", buf, start)
    opcode = word & 0xFFFF
    if is_request:
        if obj == 1 and opcode == 1 and size >= 12:  # wl_display.get_registry(new_id)
            (rid,) = struct.unpack_from("=I", buf, start + 8)
            conn.registries.add(rid)
        elif obj in conn.registries and opcode == 0 and size >= 24:  # wl_registry.bind
            (name,) = struct.unpack_from("=I", buf, start + 8)
            iface, voff = read_string(buf, start + 12)
            (ver,) = struct.unpack_from("=I", buf, voff)
            adv = conn.advertised.get((obj, name))
            if adv and ver > adv[1]:
                struct.pack_into("=I", buf, voff, adv[1])
                log(f"conn {conn.cid}: bind {iface}: client asked v{ver}, host advertises v{adv[1]} -> clamped")
    elif obj in conn.registries and opcode == 0 and size >= 20:  # wl_registry.global
        (name,) = struct.unpack_from("=I", buf, start + 8)
        iface, voff = read_string(buf, start + 12)
        (ver,) = struct.unpack_from("=I", buf, voff)
        conn.advertised[(obj, name)] = (iface, ver)


def pump(conn, src, dst, is_request):
    direction = "client->host" if is_request else "host->client"
    buf = bytearray()
    fds = []
    try:
        while True:
            data, anc, _flags, _addr = src.recvmsg(1 << 16, socket.CMSG_SPACE(MAX_FDS * 4))
            for level, ctype, cdata in anc:
                if level == socket.SOL_SOCKET and ctype == socket.SCM_RIGHTS:
                    a = array.array("i")
                    a.frombytes(cdata[: len(cdata) - (len(cdata) % a.itemsize)])
                    fds.extend(a)
            if not data:
                break
            buf += data
            off = 0
            while len(buf) - off >= 8:
                (word,) = struct.unpack_from("=I", buf, off + 4)
                size = word >> 16
                if size < 8:
                    log(f"conn {conn.cid}: {direction}: malformed message (size {size}), forwarding raw")
                    off = len(buf)
                    break
                if len(buf) - off < size:
                    break
                inspect(conn, buf, off, size, is_request)
                off += size
            chunk = bytes(buf[:off])
            del buf[:off]
            # Pending fds go out with the first bytes of this chunk; more than
            # MAX_FDS are spread over several one-byte sends.
            while chunk:
                send_fds, fds = fds[:MAX_FDS], fds[MAX_FDS:]
                piece = chunk[:1] if fds else chunk
                anc_out = [(socket.SOL_SOCKET, socket.SCM_RIGHTS, array.array("i", send_fds))] if send_fds else []
                n = dst.sendmsg([piece], anc_out)
                for fd in send_fds:
                    os.close(fd)
                chunk = chunk[n:]
    except OSError as e:
        log(f"conn {conn.cid}: {direction}: {e}")
    finally:
        for fd in fds:
            try:
                os.close(fd)
            except OSError:
                pass
        conn.close()


def main():
    global LOG
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    listen_path, upstream_path = sys.argv[1], sys.argv[2]
    LOG = sys.argv[3] if len(sys.argv) > 3 else None
    try:
        os.unlink(listen_path)
    except FileNotFoundError:
        pass
    srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    srv.bind(listen_path)
    os.chmod(listen_path, 0o600)
    srv.listen(8)
    log(f"listening on {listen_path}, upstream {upstream_path}")
    cid = 0
    while True:
        client, _ = srv.accept()
        cid += 1
        upstream = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            upstream.connect(upstream_path)
        except OSError as e:
            log(f"conn {cid}: cannot reach host: {e}")
            client.close()
            continue
        conn = Conn(client, upstream, cid)
        log(f"conn {cid}: open")
        threading.Thread(target=pump, args=(conn, client, upstream, True), daemon=True).start()
        threading.Thread(target=pump, args=(conn, upstream, client, False), daemon=True).start()


if __name__ == "__main__":
    main()
