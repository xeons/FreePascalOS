#!/usr/bin/env python3
"""Finds functions that read a constant named like themselves.

Inside a Free Pascal function, the function's own name is its result
variable, so a constant of the same name in scope (from the unit or a unit
it uses) is hidden there: `PutLe32(@Command[0], BmiExecute)` inside
`function BmiExecute` read the result, 0, instead of the command id 4, and
the Atheros Wi-Fi chip on an Acer laptop was sent "no command" and never
answered. This fails on any function whose body reads its own name as a
value (not as the target of an assignment, not as a call) while a constant
of that name is visible to its unit. Rename the constant.

    check-result-names.py
"""
import os, re, subprocess, sys
root = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..')
files = [f for f in subprocess.run(['git','-C',root,'ls-files','*.pas','*.inc','*.pp'],capture_output=True,text=True).stdout.split()]
const_re = re.compile(r'^\s*([A-Za-z_]\w*)\s*(?::\s*[\w.]+\s*)?=\s*[^=;]+;', re.M)
consts = {}
texts = {}
for f in files:
    try: t = open(os.path.join(root,f),encoding='utf-8',errors='replace').read()
    except: continue
    texts[f]=t
    # const sections only
    for m in re.finditer(r'\bconst\b(.*?)(?=\b(?:type|var|procedure|function|implementation|begin|resourcestring|threadvar|constructor|destructor|class|end\.)\b)', t, re.S|re.I):
        for c in const_re.finditer(m.group(1)):
            consts.setdefault(c.group(1).lower(), set()).add(f)
func_re = re.compile(r'^\s*function\s+(?:[\w]+\.)?(\w+)\s*[(:;]', re.M|re.I)
unit_file = {}
for f in texts:
    m = re.search(r'^\s*(?:unit|program|library)\s+([\w.]+)\s*;', texts[f], re.M|re.I)
    if m: unit_file[m.group(1).lower()] = f
def visible(f):
    t = texts[f]
    names = set()
    for u in re.finditer(r'\buses\b(.*?);', t, re.S|re.I):
        for n in re.split(r'[\s,]+', re.sub(r'\{.*?\}|//[^\n]*|\bin\s+\'[^\']*\'', '', u.group(1))):
            if n: names.add(n.lower())
    out = {f}
    for n in names:
        if n in unit_file: out.add(unit_file[n])
    return out
hits = []
for f,t in texts.items():
    impl = t.lower().find('\nimplementation')
    for m in func_re.finditer(t):
        if impl >= 0 and m.start() < impl: continue
        name = m.group(1)
        if name.lower() not in consts or not (consts[name.lower()] & visible(f)): continue
        # body: from 'begin' after header to matching function end (approx: next top-level 'end;' at column 0)
        b = re.search(r'^begin\b', t[m.end():], re.M)
        if not b: continue
        start = m.end()+b.end()
        e = re.search(r'^end;', t[start:], re.M)
        body = t[start:start+(e.start() if e else 0)]
        # uses of the bare name not followed by ( or := (i.e. read as value), and not assignment target
        for u in re.finditer(r'(?<![\w.])'+re.escape(name)+r'(?!\w)(?!\s*\()(?!\s*:=)', body, re.I):
            line = t[:start+u.start()].count('\n')+1
            hits.append((f,line,name))
            break
for path, line, name in hits:
    print(f'{path}:{line}: function {name} reads {name}, which is its own result, not the constant {name} its unit can see; rename the constant')
if hits:
    print(f'result-name-check: {len(hits)} problem(s)')
    sys.exit(1)
print(f'result-name-check: {len(files)} source files, no function reads a constant named like itself')
