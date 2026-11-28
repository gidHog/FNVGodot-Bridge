"""Lists room-shell refs (paths containing a filter) with position/yaw from the live game stream.
usage: python list_pieces.py [substring ...]"""
import socket, struct, math, sys

filters = sys.argv[1:] or ['Rm', 'Hall', 'door', 'Door']
s = socket.create_connection(('127.0.0.1', 47800))
def rn(n):
    b = b''
    while len(b) < n: b += s.recv(n - len(b))
    return b
m, v, l = struct.unpack('<III', rn(12)); p = rn(l); o = 0; defs = {}; xf = {}; cam = None
while o + 8 <= len(p):
    t, ln = struct.unpack_from('<II', p, o); b = o + 8
    if t == 2: cam = struct.unpack_from('<13f', p, b)
    if t == 5:
        n = struct.unpack_from('<I', p, b)[0]; q = b + 4
        for _ in range(n):
            rid, base, ft, pl = struct.unpack_from('<IIBH', p, q); defs[rid] = (ft, p[q + 11:q + 11 + pl].decode()); q += 11 + pl
    if t == 6:
        n = struct.unpack_from('<I', p, b)[0]
        for i in range(n):
            rid = struct.unpack_from('<I', p, b + 4 + i * 60)[0]; xf[rid] = struct.unpack_from('<13fI', p, b + 8 + i * 60)
    o = b + ln
print('cam', [round(x) for x in cam[9:12]], 'fwd', [round(cam[i], 2) for i in (0, 3, 6)])
rows = []
for rid, x in xf.items():
    ft, path = defs.get(rid, (0, ''))
    if any(f in path for f in filters):
        yaw = round(math.degrees(math.atan2(x[3], x[0])))
        rows.append((round(x[9]), round(x[10]), round(x[11]), yaw, hex(rid), ft, x[13], path.replace('\\', '/').split('/')[-1]))
for r in sorted(rows): print(r)
