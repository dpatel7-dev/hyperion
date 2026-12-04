#!/usr/bin/env python3
"""
Hyperion Lab runner: test a change to Hyperion and write a report you can paste to Claude.

The Lab page on the website sends a job to GitHub Actions (.github/workflows/lab.yml), which runs this
on a fresh Ubuntu machine with iverilog and yosys, then sends the report back to the website. It works
the same on any computer that has iverilog and yosys:

    python3 tools/lab.py job.json --out report.json     # a job from the website
    python3 tools/lab.py --all                          # every test, nothing changed
    python3 tools/lab.py --file verilog/attention_unit.v  # the tests that use this file, as it is on disk

A job looks like this:

    {"id": "...", "which": "affected" | "all", "synth": true, "note": "what I changed",
     "files": [{"path": "verilog/attention_unit.v", "content": "module attention_unit ..."}]}

    files    new versions of Hyperion files, or brand-new files (verilog/ or simulation/ only)
    which    "affected": only the tests that use a changed file (the default when there are files)
             "all": every test, with the changes in place
    synth    also check that it turns into gates (yosys), not just that it simulates

The list of tests comes from run_tests.sh (./run_tests.sh list), so it is only ever written in one place.
Python's standard library only.
"""

import argparse
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
import time

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PATH_OK = re.compile(r'(verilog|simulation)/[A-Za-z0-9_][A-Za-z0-9_.-]{0,80}\.v')
MAX_FILES = 12
MAX_BYTES = 400 * 1024
SIM_TIMEOUT = 180       # seconds, compile or run
SYNTH_TIMEOUT = 420
TAIL_LINES = 40
TAIL_CHARS = 4000
PROBLEM = re.compile(r'error|ERROR|Error|✗|^Timeout|syntax|Unknown module|not found|unable to bind', re.I)
KEYWORDS = {
    'module', 'endmodule', 'input', 'output', 'inout', 'wire', 'reg', 'integer', 'real', 'parameter',
    'localparam', 'assign', 'always', 'initial', 'if', 'else', 'for', 'while', 'case', 'casez', 'casex',
    'begin', 'end', 'function', 'task', 'genvar', 'generate', 'return', 'repeat', 'forever', 'signed',
    'endcase', 'default', 'posedge', 'negedge', 'or', 'and', 'not', 'wait', 'force', 'release', 'logic',
}


# ── small helpers ──────────────────────────────────────────────────────────────────────────────────

def _text(x):
    if x is None:
        return ''
    if isinstance(x, bytes):
        return x.decode('utf-8', 'replace')
    return x


def run(args, timeout):
    """Run a program in the repo. Returns (exit code or None if it ran out of time, output, seconds)."""
    t0 = time.time()
    try:
        p = subprocess.run(args, cwd=REPO, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=timeout)
        return p.returncode, _text(p.stdout), round(time.time() - t0, 1)
    except subprocess.TimeoutExpired as e:
        return None, _text(e.output) + '\n(stopped: it ran longer than %d seconds)' % timeout, round(time.time() - t0, 1)
    except OSError as e:
        return 127, str(e), round(time.time() - t0, 1)


def tail(out):
    lines = out.rstrip().splitlines()[-TAIL_LINES:]
    text = '\n'.join(lines)
    return text[-TAIL_CHARS:]


def problems(out, limit=6):
    seen = []
    for line in out.splitlines():
        s = line.strip()
        if s and PROBLEM.search(s) and s not in seen:
            seen.append(s[:300])
            if len(seen) >= limit:
                break
    return seen


def first_line(args):
    code, out, _ = run(args, 30)
    return out.strip().splitlines()[0][:120] if out.strip() else '?'


def cells(out):
    """yosys's cell count: old yosys says "Number of cells: N", newer says "N cells"."""
    n = None
    for line in out.splitlines():
        m = re.search(r'Number of cells:\s*(\d+)', line) or re.fullmatch(r'\s*(\d+)\s+cells\s*', line)
        if m:
            n = int(m.group(1))
    return n


def strip_comments(src):
    src = re.sub(r'/\*.*?\*/', '', src, flags=re.S)
    src = re.sub(r'//[^\n]*', '', src)
    return re.sub(r'"(\\.|[^"\\])*"', '""', src)


DEF_RE = re.compile(r'^\s*module\s+([A-Za-z_]\w*)', re.M)
INST_RE = re.compile(r'^\s*([A-Za-z_]\w*)\s*(?:#\s*\((?:[^()]|\([^()]*\))*\))?\s+([A-Za-z_]\w*)\s*\(', re.M)


def modules_in(path):
    """{module defined in this file: set of module types it uses}"""
    try:
        with open(os.path.join(REPO, path), encoding='utf-8', errors='replace') as f:
            code = strip_comments(f.read())
    except OSError:
        return {}
    out = {}
    for m in re.finditer(r'^\s*module\s+([A-Za-z_]\w*)(.*?)^\s*endmodule', code, re.S | re.M):
        out[m.group(1)] = {t for t, _ in INST_RE.findall(m.group(2)) if t not in KEYWORDS}
    return out


# ── the tests, from run_tests.sh ───────────────────────────────────────────────────────────────────

def load_tests():
    code, out, _ = run(['bash', 'run_tests.sh', 'list'], 60)
    if code != 0:
        raise RuntimeError('run_tests.sh list failed:\n' + tail(out))
    tests = []
    for line in out.splitlines():
        parts = line.split('|')
        if len(parts) != 4:
            continue
        name, files, expect, top = [p.strip() for p in parts]
        tests.append({'name': name, 'files': files.split(), 'expect': expect, 'top': top})
    if not tests:
        raise RuntimeError('run_tests.sh list gave no tests')
    return tests


def sim_test(t, n):
    binary = os.path.join(tempfile.gettempdir(), 'hyperion_lab_%d' % n)
    code, out, secs = run(['iverilog', '-o', binary] + t['files'], SIM_TIMEOUT)
    compiled = code == 0
    if compiled:
        code2, out2, secs2 = run(['vvp', '-n', binary], SIM_TIMEOUT)
        out, secs = out + out2, secs + secs2
        finished = code2 is not None
    else:
        finished = False
    has_text = t['expect'] in out
    bad = bool(re.search(r'✗|^Timeout', out, re.M))
    ok = compiled and finished and has_text and not bad
    why = ''
    if not compiled:
        why = 'did not compile'
    elif not finished:
        why = 'ran out of time'
    elif not has_text:
        why = 'never printed its pass text'
    elif bad:
        why = 'a check inside the testbench failed'
    return {'name': t['name'], 'kind': 'sim', 'ok': ok, 'why': why, 'expect': t['expect'], 'seconds': secs,
            'problems': problems(out), 'tail': tail(out), 'files': t['files']}


def synth_test(name, top, files):
    script = 'read_verilog %s; synth -top %s; stat' % (' '.join(files), top)
    code, out, secs = run(['yosys', '-p', script], SYNTH_TIMEOUT)
    n = cells(out)
    ok = code == 0 and n is not None
    why = '' if ok else ('ran out of time' if code is None else 'yosys stopped with an error')
    return {'name': name, 'kind': 'synth', 'ok': ok, 'why': why, 'top': top, 'gates': n, 'seconds': secs,
            'problems': [] if ok else problems(out), 'tail': '' if ok else tail(out), 'files': files}


# ── files that no test uses yet: check them on their own ─────────────────────────────────────────

def module_index():
    """{module: the verilog/ file that defines it} (a file named after the module wins)."""
    index = {}
    for name in sorted(os.listdir(os.path.join(REPO, 'verilog'))):
        if not name.endswith('.v'):
            continue
        path = 'verilog/' + name
        for mod in modules_in(path):
            if mod not in index or name == mod + '.v':
                index[mod] = path
    return index


def needed_files(path, index):
    """The file, and every verilog/ file it needs, in an order iverilog is happy with."""
    want, todo, seen_mods = [path], [path], set()
    while todo:
        f = todo.pop()
        for mod, used in modules_in(f).items():
            seen_mods.add(mod)
            for u in used:
                src = index.get(u)
                if src and src not in want and u not in seen_mods:
                    want.append(src)
                    todo.append(src)
    return [f for f in want if f != path] + [path]


def own_checks(path, synth, n):
    index = module_index()
    files = needed_files(path, index)
    mods = modules_in(path)
    defined = set().union(*[set(modules_in(f)) for f in files])
    missing = sorted({u for f in files for used in modules_in(f).values() for u in used} - defined)
    out = []
    binary = os.path.join(tempfile.gettempdir(), 'hyperion_lab_own_%d' % n)
    code, text, secs = run(['iverilog', '-o', binary] + files, SIM_TIMEOUT)
    label = path.split('/', 1)[1]
    if path.startswith('simulation/'):
        ok, why = code == 0, ''
        if code != 0:
            why = 'did not compile'
        else:
            code2, text2, secs2 = run(['vvp', '-n', binary], SIM_TIMEOUT)
            text, secs = text + text2, secs + secs2
            if code2 is None:
                ok, why = False, 'ran out of time (does it call $finish?)'
            elif re.search(r'✗|^Timeout|FAIL', text, re.M):
                ok, why = False, 'a check inside the testbench failed'
        out.append({'name': label + ' (your testbench)', 'kind': 'sim', 'ok': ok, 'why': why, 'expect': '', 'seconds': secs,
                    'problems': problems(text), 'tail': tail(text), 'files': files, 'missing': missing})
        return out
    out.append({'name': label + ' (compiles)', 'kind': 'check', 'ok': code == 0, 'why': '' if code == 0 else 'did not compile',
                'seconds': secs, 'problems': problems(text), 'tail': '' if code == 0 else tail(text), 'files': files, 'missing': missing})
    if synth and code == 0:
        used_here = set().union(*mods.values()) if mods else set()
        tops = [m for m in mods if m not in used_here][:3]
        for top in tops:
            out.append(synth_test(label + ' — ' + top, top, files))
    return out


# ── putting the changes in place ───────────────────────────────────────────────────────────────────

def apply_files(files):
    if len(files) > MAX_FILES:
        raise ValueError('at most %d files at a time' % MAX_FILES)
    total, changed = 0, []
    for f in files:
        path, content = str(f.get('path', '')).strip(), f.get('content', '')
        if not PATH_OK.fullmatch(path) or '..' in path:
            raise ValueError('not a Hyperion file: %r (use verilog/NAME.v or simulation/NAME.v)' % path)
        if not isinstance(content, str):
            raise ValueError('%s has no text' % path)
        total += len(content.encode('utf-8'))
        if total > MAX_BYTES:
            raise ValueError('too much code at once (%d KB at most)' % (MAX_BYTES // 1024))
        full = os.path.join(REPO, path)
        existed = os.path.exists(full)
        if not content.endswith('\n'):
            content += '\n'
        with open(full, 'w', encoding='utf-8') as fh:
            fh.write(content)
        changed.append({'path': path, 'new': not existed, 'lines': content.count('\n'),
                        'sha': hashlib.sha1(content.encode('utf-8')).hexdigest()[:10]})
    return changed


def diff_of(changed, limit=160):
    paths = [c['path'] for c in changed if not c['new']]
    if not paths:
        return ''
    code, out, _ = run(['git', 'diff', '--no-color', '--unified=2', '--'] + paths, 30)
    lines = out.splitlines()
    if len(lines) > limit:
        lines = lines[:limit] + ['... (%d more lines of changes)' % (len(lines) - limit)]
    return '\n'.join(lines)


# ── the report ─────────────────────────────────────────────────────────────────────────────────────

def summary(results):
    s = {'sim_pass': 0, 'sim_fail': 0, 'synth_pass': 0, 'synth_fail': 0, 'check_pass': 0, 'check_fail': 0}
    for r in results:
        s['%s_%s' % (r['kind'], 'pass' if r['ok'] else 'fail')] += 1
    s['total'] = len(results)
    s['failed'] = s['sim_fail'] + s['synth_fail'] + s['check_fail']
    return s


def as_text(rep):
    """The report as plain text: what to paste to Claude."""
    s = rep['summary']
    out = ['HYPERION LAB REPORT',
           'run %s · %s · commit %s' % (rep.get('id') or 'local', rep['finished'], rep.get('commit', '?')),
           'tools: %s · %s' % (rep['tools'].get('iverilog', '?'), rep['tools'].get('yosys', '?'))]
    if rep.get('run_url'):
        out.append('github: ' + rep['run_url'])
    out.append('tested: ' + ('every test' if rep['which'] == 'all' else 'the tests that use the changed files')
               + (', simulation + synthesis' if rep['synth'] else ', simulation only'))
    if rep.get('note'):
        out.append('note: ' + rep['note'])
    if rep['changed']:
        out.append('changed: ' + ', '.join('%s (%s, %d lines)' % (c['path'], 'new' if c['new'] else 'edited', c['lines']) for c in rep['changed']))
    if rep.get('error'):
        out += ['', 'ERROR: ' + rep['error']]
    parts = []
    for kind, label in (('sim', 'simulation'), ('synth', 'synthesis'), ('check', 'own checks')):
        p, f = s['%s_pass' % kind], s['%s_fail' % kind]
        if p or f:
            parts.append('%s %d/%d' % (label, p, p + f))
    out += ['', ('RESULT: all %d passed' % s['total']) if not s['failed'] and s['total'] else
            ('RESULT: %d of %d failed' % (s['failed'], s['total'])) if s['total'] else 'RESULT: nothing ran',
            '  ' + ' · '.join(parts) if parts else '']
    out.append('')
    for r in rep['results']:
        mark = '✓' if r['ok'] else '✗'
        kind = {'sim': 'SIM  ', 'synth': 'SYNTH', 'check': 'CHECK'}[r['kind']]
        extra = (' — %s gates' % format(r['gates'], ',')) if r.get('gates') else ''
        out.append('%s %s %s%s%s' % (mark, kind, r['name'], extra, '' if r['ok'] else '  ← ' + r['why']))
    fails = [r for r in rep['results'] if not r['ok']]
    if fails:
        out += ['', '──── what went wrong ────']
        for r in fails:
            out.append('')
            out.append('[%s · %s] %s' % (r['name'], r['kind'], r['why']))
            if r.get('expect'):
                out.append('  pass text it looks for: ' + r['expect'])
            if r.get('missing'):
                out.append('  modules nobody defines: ' + ', '.join(r['missing']))
            out.append('  files: ' + ' '.join(r['files']))
            for p in r.get('problems') or []:
                out.append('  > ' + p)
            if r.get('tail'):
                out.append('  last lines:')
                out += ['    ' + line for line in r['tail'].splitlines()[-15:]]
    if rep.get('diff'):
        out += ['', '──── the change ────', rep['diff']]
    return '\n'.join(out).rstrip() + '\n'


def lab(job, run_url=''):
    started = time.time()
    rep = {'id': job.get('id', ''), 'note': str(job.get('note', ''))[:500], 'run_url': run_url,
           'started': time.strftime('%Y-%m-%d %H:%M UTC', time.gmtime(started)), 'results': [], 'changed': [],
           'synth': bool(job.get('synth', True))}
    rep['commit'] = first_line(['git', 'rev-parse', '--short', 'HEAD'])
    rep['tools'] = {'iverilog': first_line(['iverilog', '-V']), 'yosys': first_line(['yosys', '-V'])}
    files = job.get('files') or []
    rep['which'] = 'all' if not files else ('all' if job.get('which') == 'all' else 'affected')
    try:
        rep['changed'] = apply_files(files)
        rep['diff'] = diff_of(rep['changed'])
        tests = load_tests()
        touched = {c['path'] for c in rep['changed']}
        pick = tests if rep['which'] == 'all' else [t for t in tests if touched & set(t['files'])]
        n = 0
        for t in pick:
            if t['expect'] != '-':
                n += 1
                rep['results'].append(sim_test(t, n))
        if rep['synth']:
            for t in pick:
                if t['top'] != '-':
                    rep['results'].append(synth_test(t['name'], t['top'], [f for f in t['files'] if not f.startswith('simulation/')]))
        covered = {f for t in tests for f in t['files']}
        for c in rep['changed']:
            if c['path'] not in covered:
                n += 1
                rep['results'] += own_checks(c['path'], rep['synth'], n)
    except (ValueError, RuntimeError) as e:
        rep['error'] = str(e)
    rep['finished'] = time.strftime('%Y-%m-%d %H:%M UTC')
    rep['seconds'] = round(time.time() - started, 1)
    rep['summary'] = summary(rep['results'])
    rep['ok'] = not rep.get('error') and rep['summary']['failed'] == 0 and rep['summary']['total'] > 0
    rep['text'] = as_text(rep)
    return rep


def main(argv):
    ap = argparse.ArgumentParser(description='Test Hyperion (or a change to it) and write a report.')
    ap.add_argument('job', nargs='?', help='a job file from the website (JSON)')
    ap.add_argument('--out', help='write the report here (JSON)')
    ap.add_argument('--all', action='store_true', help='every test, with nothing changed')
    ap.add_argument('--file', action='append', default=[], help='test the tests that use this file, as it is on disk')
    ap.add_argument('--sim-only', action='store_true', help='skip synthesis')
    ap.add_argument('--run-url', default='', help='the GitHub run, for the report')
    args = ap.parse_args(argv)
    if args.job:
        with open(args.job, encoding='utf-8') as f:
            job = json.load(f)
    else:
        files = []
        for p in args.file:
            with open(os.path.join(REPO, p), encoding='utf-8') as f:
                files.append({'path': p, 'content': f.read()})
        job = {'files': files, 'which': 'all' if args.all else 'affected'}
    if args.sim_only:
        job['synth'] = False
    rep = lab(job, args.run_url)
    if args.out:
        with open(args.out, 'w', encoding='utf-8') as f:
            json.dump(rep, f)
    print(rep['text'])
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
