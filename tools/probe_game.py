"""Connects to the running game's GodotBridge plugin (protocol v2) and sanity-checks the stream.
usage: python probe_game.py [seconds] [--dump <hex refID>] [--wait-refs] [--wait-land]"""
import math, socket, struct, sys, time
from collections import Counter

args = sys.argv[1:]
dur = float(args[0]) if args and not args[0].startswith('-') else 10
dump = args[args.index('--dump') + 1] if '--dump' in args else None
wait_refs, wait_land = '--wait-refs' in args, '--wait-land' in args

deadline = time.time() + max(dur, 60)
s = None
while time.time() < deadline:
    try: s = socket.create_connection(('127.0.0.1', 47800), timeout=60); break
    except OSError: time.sleep(2)
if not s: print('NO CONNECTION'); sys.exit(1)
print('connected')
if dump: s.sendall(f'DUMP {dump}\n'.encode())

def recvn(n):
    b = b''
    while len(b) < n:
        c = s.recv(n - len(b))
        if not c: raise EOFError
        b += c
    return b

defs, refs, xf_last = {}, set(), {}
lights, lands, env, cam, frame = [], {}, None, None, None
t0 = time.time(); msgs = 0; bytes_total = 0; xf_counts = []
while True:
    magic, ver, ln = struct.unpack('<III', recvn(12)); p = recvn(ln)
    assert magic == 0x52424746 and ver == 2, (hex(magic), ver)
    msgs += 1; bytes_total += 12 + ln
    o = 0
    while o + 8 <= len(p):
        t, l = struct.unpack_from('<II', p, o); b = o + 8
        if t == 1: frame = struct.unpack_from('<IBBHII', p, b)
        elif t == 2: cam = struct.unpack_from('<13f6ff', p, b)
        elif t == 4: env = p[b:b + l]
        elif t == 5:
            n = struct.unpack_from('<I', p, b)[0]; q = b + 4
            for _ in range(n):
                rid, base, ft, pl = struct.unpack_from('<IIBH', p, q); defs[rid] = (ft, p[q + 11:q + 11 + pl].decode('ascii', 'replace')); q += 11 + pl
        elif t == 6:
            n = struct.unpack_from('<I', p, b)[0]; xf_counts.append(n)
            for i in range(n):
                rid = struct.unpack_from('<I', p, b + 4 + i * 60)[0]; refs.add(rid)
                xf_last[rid] = struct.unpack_from('<13fI', p, b + 8 + i * 60)
        elif t == 7:
            n = struct.unpack_from('<I', p, b)[0]
            for i in range(n):
                rid = struct.unpack_from('<I', p, b + 4 + i * 4)[0]; refs.discard(rid); defs.pop(rid, None); xf_last.pop(rid, None)
        elif t == 8:
            n = struct.unpack_from('<I', p, b)[0]
            lights = [struct.unpack_from('<IBBBB3f3f3f3f', p, b + 4 + i * 56) for i in range(n)]
        elif t == 9:
            n = struct.unpack_from('<I', p, b)[0]; q = b + 4
            for _ in range(n):
                lid, cx, cy = struct.unpack_from('<Iii', p, q); q += 12
                hasxf = p[q]; lxf = struct.unpack_from('<13f', p, q + 1); mm = struct.unpack_from('<2f', p, q + 53); q += 61; tex = []
                for _ in range(4):
                    tl = struct.unpack_from('<H', p, q)[0]; tex.append(p[q + 2:q + 2 + tl].decode('ascii', 'replace')); q += 2 + tl
                for _ in range(4):
                    ng = p[q]; q += 1
                    for _ in range(ng):
                        gl = struct.unpack_from('<H', p, q)[0]; q += 2 + gl + 11
                verts = struct.unpack_from('<3468f', p, q); q += 3468 * 4 * 2 + 4624 * 4
                lands[lid] = (cx, cy, tex, verts, hasxf, lxf, mm)
        elif t == 10:
            n = struct.unpack_from('<I', p, b)[0]
            for i in range(n): lands.pop(struct.unpack_from('<I', p, b + 4 + i * 4)[0], None)
        o = b + l
    done = time.time() - t0 > dur
    if wait_refs and not refs: done = False
    if wait_land and not lands: done = False
    if done: break

el = time.time() - t0
print(f'{msgs} msgs in {el:.1f}s ({msgs / el:.0f}/s), {bytes_total / el / 1024:.0f} KiB/s; xform counts first/last {xf_counts[:3]} .. {xf_counts[-3:]}')
print(f'frame {frame}')
if cam:
    print(f'camera pos {[round(x) for x in cam[9:12]]} frustum {[round(x, 3) for x in cam[13:19]]}')
print(f'refs {len(refs)} defs {len(defs)} types {Counter(v[0] for v in defs.values()).most_common(6)}')
if env:
    hf, hs, hc = env[0], env[1], env[2]
    f = struct.unpack_from('<6f', env, 4); sk = struct.unpack_from('<19f', env, 28); cl = struct.unpack_from('<12f', env, 104)
    print(f'env fog={hf} sky={hs} cell={hc} fogColor {[round(x, 2) for x in f[:3]]} fog {f[3]:.0f}-{f[4]:.0f} pow {f[5]:.2f}')
    if hs: print(f'  sky upper {[round(x, 2) for x in sk[:3]]} horizon {[round(x, 2) for x in sk[6:9]]} sunAmb {[round(x, 2) for x in sk[12:15]]} hour {sk[18]:.2f}')
    if hc: print(f'  cell ambient {[round(x, 2) for x in cl[:3]]} dir {[round(x, 2) for x in cl[3:6]]} fog {[round(x, 2) for x in cl[6:9]]} {cl[9]:.0f}-{cl[10]:.0f}')
print(f'lights {len(lights)}')
ligh_pos = [v[9:12] for k, v in xf_last.items() if defs.get(k, (0,))[0] == 0x1E]
for L in lights[:12]:
    key, ty, on, _, _, *rest = L
    pos, col, rad, dim = rest[0:3], rest[6:9], rest[9], rest[10]
    near = min((math.dist(pos, q) for q in ligh_pos), default=-1)
    print(f'  {key:08X} type {ty} on {on} pos {[round(x) for x in pos]} col {[round(x, 2) for x in col]} radius {rad:.0f} dimmer {dim:.2f} nearest LIGH ref {near:.0f}')
print(f'lands {len(lands)}')
for lid, (cx, cy, tex, v, hasxf, lxf, mm) in list(lands.items())[:4]:
    xs, ys, zs = v[0::3], v[1::3], v[2::3]
    print(f'  {lid:08X} cell ({cx},{cy}) x {min(xs):.0f}..{max(xs):.0f} y {min(ys):.0f}..{max(ys):.0f} z {min(zs):.0f}..{max(zs):.0f} node xf={hasxf} pos {[round(a) for a in lxf[9:12]]} minmax {[round(a) for a in mm]} tex {tex}')
if lands and cam:
    print(f'  camera z {cam[11]:.0f} (land under player should be ~120 below a first-person camera)')
