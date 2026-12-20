"""Run with path to a Linux/macOS shared library built from Bridge.swift and core."""
import ctypes as c
import json
import sys

lib = c.CDLL(sys.argv[1])
CALL = c.CFUNCTYPE(None, c.c_void_p, c.c_int32, c.c_int32, c.c_void_p, c.c_int32,
                   c.c_void_p, c.c_int32)
events = []

@CALL
def callback(ctx, kind, op, ident, n, data, k):
    events.append((kind, op, c.string_at(ident, n).decode(), c.string_at(data, k)))

lib.phom_create.argtypes = [c.c_void_p, c.c_int32, c.c_void_p, CALL]
lib.phom_create.restype = c.c_void_p
for name in ("phom_start", "phom_tick", "phom_destroy"):
    getattr(lib, name).argtypes = [c.c_void_p]
    getattr(lib, name).restype = None
lib.phom_command.argtypes = [c.c_void_p, c.c_void_p, c.c_int32]
lib.phom_command.restype = None
config = json.dumps({"name": "Android test", "host": True, "topology": "Full Mesh",
                     "private": True, "radios": [0, 1, 3]}).encode()
ptr = lib.phom_create(config, len(config), None, callback)
assert ptr
lib.phom_start(ptr)
assert {(k, o) for k, o, _, _ in events}.issuperset({(0, 0), (1, 0), (3, 0), (0, 1), (1, 1), (3, 1)})
state = json.loads([e[3] for e in events if e[0] == -1][-1])
assert state["screen"] == "lobby" and state["topology"] == "Full Mesh" and state["invite"].startswith("phom-v2:")
cmd = b'{"action":"refresh"}'
lib.phom_command(ptr, cmd, len(cmd))
new = json.loads([e[3] for e in events if e[0] == -1][-1])
assert new["invite"] != state["invite"]
lib.phom_tick(ptr)
lib.phom_destroy(ptr)
assert {(k, o) for k, o, _, _ in events}.issuperset({(0, 5), (1, 5), (3, 5)})
print("PASS Android C ABI: create/start, radio publication, lobby JSON, refreshed QR, tick, destroy (Linux shared library)")
