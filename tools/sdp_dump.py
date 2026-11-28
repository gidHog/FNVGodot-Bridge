"""Lists the shaders in FNV .sdp packages with their D3D9 version and constant-table (CTAB) uniforms.
usage: python sdp_dump.py <Data/Shaders dir> [name filter] [--extract <outdir>]"""
import os, struct, sys

def parse_ctab(code):
    """Find the CTAB comment block in D3D9 bytecode and return [(name, regset, reg, count)]."""
    i = 4
    out = []
    while i + 4 <= len(code):
        tok = struct.unpack_from('<I', code, i)[0]
        if tok & 0xFFFF == 0xFFFE:  # comment
            n = (tok >> 16) & 0x7FFF
            body = code[i + 4:i + 4 + n * 4]
            if body[:4] == b'CTAB':
                c = body[4:]
                size, creator, ver, nconst, cinfo, flags, target = struct.unpack_from('<7I', c, 0)
                for k in range(nconst):
                    name_off, regset, reg, regcount, _, typeinfo, defval = struct.unpack_from('<IHHHHII', c, cinfo + k * 20)
                    name = c[name_off:c.index(b'\0', name_off)].decode('ascii', 'replace')
                    out.append((name, ['bool', 'int4', 'float4', 'sampler'][regset], reg, regcount))
                return out
            i += 4 + n * 4
        else:
            break
    return out

def read_sdp(path):
    d = open(path, 'rb').read()
    magic, count, size = struct.unpack_from('<III', d, 0)
    o = 12
    for _ in range(count):
        name = d[o:o + 0x100].split(b'\0')[0].decode('ascii', 'replace')
        ln = struct.unpack_from('<I', d, o + 0x100)[0]
        code = d[o + 0x104:o + 0x104 + ln]
        o += 0x104 + ln
        yield name, code

def main():
    root = sys.argv[1]
    flt = sys.argv[2].lower() if len(sys.argv) > 2 and not sys.argv[2].startswith('--') else ''
    outdir = sys.argv[sys.argv.index('--extract') + 1] if '--extract' in sys.argv else None
    for fn in sorted(os.listdir(root)):
        if not fn.endswith('.sdp'): continue
        names = []
        for name, code in read_sdp(os.path.join(root, fn)):
            names.append(name)
            if outdir:
                os.makedirs(os.path.join(outdir, fn), exist_ok=True)
                open(os.path.join(outdir, fn, name), 'wb').write(code)
            if flt and flt in name.lower():
                ver = struct.unpack_from('<I', code, 0)[0]
                kind = 'ps' if ver >> 16 == 0xFFFF else 'vs'
                print(f'{fn} {name} {kind}_{(ver >> 8) & 0xFF}_{ver & 0xFF} {len(code)}B')
                for c in parse_ctab(code): print('    ', c)
        if not flt: print(fn, len(names), 'shaders, e.g.', names[:6])

if __name__ == '__main__':
    main()
