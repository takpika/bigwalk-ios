#!/usr/bin/env python3
"""Patch Unity iOS player's SerializedFile::ReadMetadata so data built for another target
(macOS = 2) is accepted and treated as iOS (9).
  orig: str w9,[x20,#0x94]; str xzr,[x20,#0x98]; str wzr,[x20,#0xa0]; cmp w9,#9; b.ne fail
  new : mov w9,#9; str w9,[x20,#0x94]; str xzr,[x20,#0x98]; str wzr,[x20,#0xa0]; nop
"""
import struct, sys, subprocess
src, dst = sys.argv[1], sys.argv[2]
data = bytearray(open(src, 'rb').read())
# locate __text section file offset
out = subprocess.check_output(['otool', '-l', src], text=True).split('\n')
for i, l in enumerate(out):
    if l.strip() == 'sectname __text':
        off = int([x for x in out[i:i+8] if x.strip().startswith('offset')][0].split()[1]); break
FUNC_OFF = 0x3618
orig = struct.unpack('<5I', data[off+FUNC_OFF:off+FUNC_OFF+20])
new = [0x52800129,              # mov w9,#9
       orig[0],                 # str w9,[x20,#0x94]
       orig[1],                 # str xzr,[x20,#0x98]
       orig[2],                 # str wzr,[x20,#0xa0]
       0xD503201F]              # nop
assert (orig[3] & 0xFFFFFC1F) == (0x7100253F & 0xFFFFFC1F), 'unexpected cmp'
assert (orig[4] & 0xFF00001F) == 0x54000001, 'unexpected b.ne'
data[off+FUNC_OFF:off+FUNC_OFF+20] = struct.pack('<5I', *new)
open(dst, 'wb').write(data)
print('patched ->', dst)
