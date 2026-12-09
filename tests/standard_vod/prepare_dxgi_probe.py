"""Insert a guarded Present callback in the isolated pinned toolchain copy."""

from hashlib import sha256
from pathlib import Path
import sys

ORIGINAL = 'b79fea5feb7c7a24ada8cc001c0ddd80eb932cb277518943199cfffcb0d91e82'
CALL = b'  _sapp_dxgi_Present(_sapp.d3d11.swap_chain, (UINT)_sapp.swap_interval, flags);'
HOOK = b'''  extern void nico_probe_present(int returned, int status);
  nico_probe_present(0, 0);
  HRESULT nico_result = _sapp_dxgi_Present(_sapp.d3d11.swap_chain, (UINT)_sapp.swap_interval, flags);
  nico_probe_present(1, (int)nico_result);'''

path = Path(sys.argv[1])
source = path.read_bytes()
assert sha256(source.replace(b'\r\n', b'\n')).hexdigest() == ORIGINAL, 'Unexpected pinned Sokol header'
assert source.count(CALL) == 1, 'Unexpected Present call site'
hook = HOOK.replace(b'\n', b'\r\n') if b'\r\n' in source else HOOK
patched = source.replace(CALL, hook)
path.write_bytes(patched)
print('Sokol header SHA-256 before and after:', sha256(source).hexdigest(), sha256(patched).hexdigest())
