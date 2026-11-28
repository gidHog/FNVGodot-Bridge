"""Stand-in for the GodotBridge plugin (protocol v2): serves the same wire format so the Godot
side can be tested without launching Fallout. Mirrors plugin/main.cpp BuildAndQueueFrame().

usage: python mock_game.py [seconds] [--exterior]
"""
import math, socket, struct, sys, time

MAGIC, VERSION, PORT = 0x52424746, 2, 47800
CH_FRAME, CH_CAMERA, CH_SUN, CH_ENV, CH_DEFS, CH_XFORMS, CH_REMOVED, CH_LIGHTS, CH_LAND, CH_LAND_REMOVED = range(1, 11)
EXTERIOR = '--exterior' in sys.argv

def rotz(a):
    c, s = math.cos(a), math.sin(a)
    return [c, -s, 0, s, c, 0, 0, 0, 1]

def height(x, y):  # synthetic terrain, game units
    return 120 * math.sin(x / 700) * math.cos(y / 900) - 30

REFS = [
    (0x100, 0x10, 0x20, r"Clutter\Barrel01.nif", (0, 0, 0), 0.0),
    (0x101, 0x11, 0x20, r"Furniture\Chair01.nif", (80, 40, 0), 1.2),
    (0x102, 0x12, 0x20, r"Clutter\nvwoodbarrel\nvwoodbarrel.nif", (-90, 30, 0), 0.0),
    (0x103, 0x13, 0x20, r"Architecture\Strip\fillerhotelmidblank.nif", (0, 600, 0), 0.0),
    (0x104, 0x14, 0x2A, r"Characters\_Male\skeleton.nif", (40, -60, 0), 0.0),
    (0x105, 0x15, 0x2A, r"Characters\_Male\skeleton.nif", (-40, -160, 0), 0.0),
]

def camera(t):
    ang = t * 0.3
    eye = (math.cos(ang) * 380, math.sin(ang) * 380 - 100, 150)
    tgt = (0, 80, 40)
    f = [tgt[i] - eye[i] for i in range(3)]; fl = math.sqrt(sum(x * x for x in f)); f = [x / fl for x in f]
    r = [f[1], -f[0], 0.0]; rl = math.sqrt(sum(x * x for x in r)); r = [x / rl for x in r]
    u = [r[1] * f[2] - r[2] * f[1], r[2] * f[0] - r[0] * f[2], r[0] * f[1] - r[1] * f[0]]
    return [f[0], u[0], r[0], f[1], u[1], r[1], f[2], u[2], r[2]], eye

def chunk(t, body):
    return struct.pack('<II', t, len(body)) + body

MOCK_MID = -30.0

def land_entry(land_id, cx, cy):
    b = struct.pack('<Iii', land_id, cx, cy) + struct.pack('<B13f2f', 0, 1,0,0, 0,1,0, 0,0,1, 0,0,0, 1, MOCK_MID - 200, MOCK_MID + 200)
    for q in range(4):
        p = b'landscape\\dirt02.dds' if q % 2 == 0 else b'landscape\\sand01.dds'
        b += struct.pack('<H', len(p)) + p
    for q in range(4):  # grass per quad (v2.2)
        g = b'landscape/plants/nvsagebrush.nif'
        b += struct.pack('<B', 1) + struct.pack('<H', len(g)) + g + struct.pack('<BBBff', 20, 0, 0, 32.0, 0.3)
    verts, norms, cols = [], [], []
    for q in range(4):
        ox, oy = (q % 2) * 2048, (q // 2) * 2048
        for i in range(289):
            x, y = ox + (i % 17) * 128, oy + (i // 17) * 128  # cell-local from corner
            wx, wy = x + cx * 4096, y + cy * 4096
            verts += [x - 2048, y - 2048, height(wx, wy) - MOCK_MID]  # game layout: centered
            dx = (height(wx + 1, wy) - height(wx - 1, wy)) / 2; dy = (height(wx, wy + 1) - height(wx, wy - 1)) / 2
            n = [-dx, -dy, 1]; nl = math.sqrt(sum(v * v for v in n)); norms += [v / nl for v in n]
            cols += [1, 1, 1, 1]
    return b + struct.pack(f'<{len(verts)}f', *verts) + struct.pack(f'<{len(norms)}f', *norms) + struct.pack(f'<{len(cols)}f', *cols)

def frame(no, st, t):
    out = b''
    out += chunk(CH_FRAME, struct.pack('<IBBHII', no, 0 if EXTERIOR else 1, 0, 0, 0 if EXTERIOR else 0x00ABCDEF, 0xDA726 if EXTERIOR else 0))
    m, eye = camera(t)
    th = math.tan(math.radians(65) / 2)
    out += chunk(CH_CAMERA, struct.pack('<13f6ff', *m, *eye, 1.0, -th * 16 / 9, th * 16 / 9, th, -th, 10.0, 300000.0, 75.0))
    out += chunk(CH_SUN, struct.pack('<10f', -0.4, 0.3, -0.85, 1.0, 0.95, 0.85, 0.3, 0.3, 0.32, 1.0))
    env = struct.pack('<4B', 1, 1 if EXTERIOR else 0, 0 if EXTERIOR else 1, 0)
    env += struct.pack('<6f', 0.6, 0.55, 0.5, 2000.0, 60000.0, 1.0)
    env += struct.pack('<19f', 0.35, 0.5, 0.8, 0.5, 0.45, 0.4, 0.85, 0.75, 0.6, 1, 0.9, 0.7, 0.4, 0.38, 0.35, 1, 0.95, 0.85, 14.0)
    env += struct.pack('<12f', 0.12, 0.11, 0.1, 0.5, 0.45, 0.4, 0.05, 0.05, 0.06, 200.0, 4000.0, 1.0)
    env += struct.pack('<f', float('nan'))
    out += chunk(CH_ENV, env)
    defs = [r for r in REFS if r[0] not in st['defs']]
    body = struct.pack('<I', len(defs))
    for rid, base, ft, path, _, _ in defs:
        p = path.encode('ascii'); body += struct.pack('<IIBH', rid, base, ft, len(p)) + p
        st['defs'].add(rid)
    out += chunk(CH_DEFS, body)
    xf = []
    for rid, _, _, _, pos, yaw in REFS:
        z = height(pos[0], pos[1]) if EXTERIOR else 0
        if rid == 0x105: pos = (pos[0] + 80 * math.sin(t), pos[1], pos[2])  # a moving actor
        rec = struct.pack('<I13fI', rid, *rotz(yaw), pos[0], pos[1], z, 1.0, 0)
        if st['xf'].get(rid) != rec: xf.append(rec); st['xf'][rid] = rec
    out += chunk(CH_XFORMS, struct.pack('<I', len(xf)) + b''.join(xf))
    out += chunk(CH_REMOVED, struct.pack('<I', 0))
    lights = [
        (0xAAA1, 2, (0, -40, 120), (1.0, 0.75, 0.45), 600.0),
        (0xAAA2, 2, (-150, 300, 100), (0.4, 0.6, 1.0), 500.0),
    ]
    body = struct.pack('<I', len(lights))
    for key, ty, pos, col, rad in lights:
        body += struct.pack('<IBBBB3f3f3f3f', key, ty, 1, 0, 0, *pos, 1, 0, 0, *col, rad, 1.0, 0.0)
    out += chunk(CH_LIGHTS, body)
    if EXTERIOR:
        body = b''
        n = 0
        for cx in (-1, 0):
            for cy in (-1, 0):
                lid = 0x5000 + (cx + 1) * 2 + (cy + 1)
                if lid not in st['land']:
                    body += land_entry(lid, cx, cy); st['land'].add(lid); n += 1
        out += chunk(CH_LAND, struct.pack('<I', n) + body)
        out += chunk(CH_LAND_REMOVED, struct.pack('<I', 0))
    name = b'Doc Mitchell'
    out += chunk(20, struct.pack('<4fB3x', 85.0, 110.0, 60.0, 90.0, 0) + struct.pack('<H', len(name)) + name)  # CH_HUD
    return struct.pack('<III', MAGIC, VERSION, len(out)) + out

def main():
    dur = float(sys.argv[1]) if len(sys.argv) > 1 and not sys.argv[1].startswith('-') else 30
    srv = socket.socket(); srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(('127.0.0.1', PORT)); srv.listen(1); srv.settimeout(dur)
    print('mock game listening', 'exterior' if EXTERIOR else 'interior'); sys.stdout.flush()
    c, _ = srv.accept(); print('client connected'); sys.stdout.flush()
    st, no, t0 = {'defs': set(), 'xf': {}, 'land': set()}, 0, time.time()
    while time.time() - t0 < dur:
        no += 1
        try: c.sendall(frame(no, st, time.time() - t0))
        except OSError: break
        time.sleep(1 / 60)
    print('frames sent', no)

if __name__ == '__main__':
    main()
