import ctypes, sys, os
d3d = ctypes.WinDLL('d3dcompiler_47.dll')
class Blob(ctypes.Structure): pass
def dis(path):
    data = open(path, 'rb').read()
    out = ctypes.c_void_p()
    hr = d3d.D3DDisassemble(data, len(data), 0, None, ctypes.byref(out))
    if hr != 0: return 'hr=%x' % (hr & 0xffffffff)
    vt = ctypes.cast(ctypes.cast(out, ctypes.POINTER(ctypes.c_void_p))[0], ctypes.POINTER(ctypes.c_void_p))
    GetPtr = ctypes.WINFUNCTYPE(ctypes.c_void_p, ctypes.c_void_p)(vt[3])
    GetSize = ctypes.WINFUNCTYPE(ctypes.c_size_t, ctypes.c_void_p)(vt[4])
    return ctypes.string_at(GetPtr(out), GetSize(out)).decode('ascii', 'replace')
if __name__ == "__main__":
  for p in sys.argv[1:]:
    print('=====', os.path.basename(p)); print(dis(p))
