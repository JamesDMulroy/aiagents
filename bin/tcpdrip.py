"""ssh ProxyCommand: forward stdin/stdout to host:port, but write to the socket in small
chunks with SO_SNDBUF=0 + TCP_NODELAY so no TCP segment exceeds CHUNK bytes of payload.
Works around a path-MTU black hole on the WireGuard path (inner PMTU ~1358) without
changing any ssh/WireGuard/system config. Usage: python -I tcpdrip.py HOST PORT [CHUNK]"""
import os
import socket
import sys
import threading

host, port = sys.argv[1], int(sys.argv[2])
CHUNK = int(sys.argv[3]) if len(sys.argv) > 3 else 1150

s = socket.create_connection((host, port), timeout=30)
s.settimeout(None)
s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
s.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 0)


def down():
    out = sys.stdout.buffer
    try:
        while True:
            b = s.recv(65536)
            if not b:
                break
            out.write(b)
            out.flush()
    except OSError:
        pass
    finally:
        os._exit(0)


threading.Thread(target=down, daemon=True).start()
inp = sys.stdin.buffer.raw
try:
    while True:
        b = inp.read(CHUNK)
        if not b:
            break
        mv = memoryview(b)
        while mv:
            n = s.send(mv[:CHUNK])
            mv = mv[n:]
    s.shutdown(socket.SHUT_WR)
except OSError:
    pass
threading.Event().wait(5)
os._exit(0)
