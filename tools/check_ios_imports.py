#!/usr/bin/env python3
"""For a Mach-O, list each dependent library and imported symbols missing from the iOS SDK."""
import subprocess, sys, os, re, glob
SDK = subprocess.check_output(['xcrun', '--sdk', 'iphoneos', '--show-sdk-path'], text=True).strip()
_tbd_cache = {}
def ios_tbd_for(path):
    # map a macOS install name to the iOS SDK .tbd
    name = os.path.basename(path)
    m = re.match(r'/System/Library/(Frameworks|PrivateFrameworks)/([^/]+)\.framework/', path)
    cands = []
    if m: cands.append(f'{SDK}/System/Library/{m.group(1)}/{m.group(2)}.framework/{m.group(2)}.tbd')
    if path.startswith('/usr/lib/'): cands.append(SDK + os.path.splitext(path)[0] + '.tbd')
    for c in cands:
        if os.path.exists(c): return c
    return None
def tbd_symbols(tbd):
    if tbd in _tbd_cache: return _tbd_cache[tbd]
    txt = open(tbd).read()
    syms = set(re.findall(r"[\[ ,']\s*'?(_[A-Za-z0-9_$.:]+)'?", txt))
    for f in re.findall(r're-exports:.*?\]', txt, re.S):   # follow re-exported libs
        for lib in re.findall(r"'?(/[^',\]\s]+)'?", f):
            t = ios_tbd_for(lib)
            if t and t != tbd: syms |= tbd_symbols(t)
    # objc classes listed separately
    for c in re.findall(r'objc-classes:\s*\[([^\]]*)\]', txt, re.S):
        for n in re.findall(r'[A-Za-z0-9_]+', c): syms.add('_OBJC_CLASS_$_' + n); syms.add('_OBJC_METACLASS_$_' + n)
    _tbd_cache[tbd] = syms
    return syms
binary = sys.argv[1]
libs = [l.split(' (')[0].strip() for l in subprocess.check_output(['otool', '-L', binary], text=True).split('\n')[2:] if l.strip()]
imports = subprocess.check_output(['xcrun', 'dyld_info', '-imports', binary], text=True)
byLib = {}
for line in imports.split('\n'):
    m = re.match(r'\s*0x[0-9A-Fa-f]+\s+(\S+)\s+(?:\[weak-import\]\s*)?\(from\s+([^)]+)\)', line)
    if m: byLib.setdefault(m.group(2), []).append(m.group(1))
print('== libs:'); [print('  ', l, '->', ios_tbd_for(l) and 'ok' or ('(bundled)' if not l.startswith('/') else 'MISSING ON iOS')) for l in libs]
for lib, syms in byLib.items():
    full = next((l for l in libs if os.path.basename(l).split('.')[0] == lib or l.endswith('/' + lib)), None)
    tbd = ios_tbd_for(full) if full else None
    if not tbd: print(f'== {lib}: {len(syms)} imports, no iOS tbd'); continue
    have = tbd_symbols(tbd)
    missing = [s for s in syms if s not in have]
    print(f'== {lib}: {len(syms)} imports, missing on iOS: {len(missing)}', missing[:40])
