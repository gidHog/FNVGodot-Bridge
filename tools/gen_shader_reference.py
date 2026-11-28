"""Writes godot/shader_reference/<FAMILY>.txt: disassembly (vertex + pixel) of the first variant of
every game shader family, from extracted .sdp shader folders. Used by the F8 shader editor to show
the game's original shader for anything Godot doesn't port yet.
usage: python gen_shader_reference.py <extracted sdp dir> <out dir>"""
import os, re, sys
sys.path.insert(0, os.path.dirname(__file__))
from d3d9_disasm import dis
src, out = sys.argv[1], sys.argv[2]
os.makedirs(out, exist_ok=True)
open(os.path.join(out, '.gdignore'), 'w').close()
first = {}
for pkg in sorted(os.listdir(src)):
    d = os.path.join(src, pkg)
    if not os.path.isdir(d): continue
    for f in sorted(os.listdir(d)):
        m = re.match(r'^(.*?)(\d*)\.(vso|pso)$', f)
        if not m: continue
        fam, kind = m.group(1), m.group(3)
        first.setdefault(fam, {}).setdefault(kind, os.path.join(d, f))
for fam, kinds in first.items():
    with open(os.path.join(out, fam + '.txt'), 'w', encoding='utf-8') as fo:
        fo.write('// Game shader family %s (FalloutNV Data/Shaders, D3D9 bytecode disassembled)\n' % fam)
        for kind in ('vso', 'pso'):
            if kind in kinds:
                fo.write('\n// ===== %s : %s =====\n' % (kind.upper(), os.path.basename(kinds[kind])))
                fo.write(dis(kinds[kind]).replace('\x00', ''))
print('families:', len(first))
