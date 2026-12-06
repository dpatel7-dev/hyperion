#!/usr/bin/env python3
"""
Hyperion Lab runner: test a change to Hyperion and write a report you can paste to Claude.

The Lab page on the website sends a job to GitHub Actions (.github/workflows/lab.yml), which runs this
on a fresh Ubuntu machine with iverilog and yosys, then sends the report back to the website. It works
the same on any computer that has iverilog and yosys:

    python3 tools/lab.py job.json --out report.json     # a job from the website
    python3 tools/lab.py --all                          # every test, nothing changed
    python3 tools/lab.py --file verilog/attention_unit.v  # the tests that use this file, as it is on disk
    python3 tools/lab.py --all --waves all              # waveforms too (they're in report.json)
    python3 tools/lab.py --selftest                     # check the Lab itself works (GitHub runs this)

A job looks like this:

    {"id": "...", "which": "affected" | "all", "synth": true, "waves": "failed", "board": true,
     "note": "what I changed", "files": [{"path": "verilog/attention_unit.v", "content": "module attention_unit ..."}]}

    files    new versions of Hyperion files, or brand-new files (verilog/ or simulation/ only).
             A file with "repo": "hardware" belongs to the hyperion-hardware repo: the board check uses
             it, these tests leave it alone.
    which    "affected": only the tests that use a changed file (the default when there are files)
             "all": every test, with the changes in place
    synth    also check that it turns into gates (yosys), not just that it simulates
    waves    "failed": record the signals of any simulation that fails, so you can see where it went wrong
             "all": record them for the first few simulations, passed or not
             "off": don't record anything
    board    check it on the Arty A7-100T too (the hyperion-hardware repo does that, on its own GitHub machine)
    tests    just these tests, by name (as run_tests.sh lists them); [] runs none (a board check on its own)
    ping     true: run nothing, just answer (the Lab's "check the connection": is the secret right?)

While it runs, it can send what it's doing to the Lab's terminal on the website, line by line
(--log-url, with the log key the website put in the job). The signed report at the end is what counts:
these lines are only there so you can watch.

Tests run side by side, one per processor. The board check's results (board.json, made by
tools/board.py in github.com/dpatel7-dev/hyperion-hardware) join the report with
"python3 tools/lab.py --merge report.json board.json --out final.json".

The list of tests comes from run_tests.sh (./run_tests.sh list), so it is only ever written in one place.
Python's standard library only.
"""

import argparse
import concurrent.futures
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PATH_OK = re.compile(r'(verilog|simulation)/[A-Za-z0-9_][A-Za-z0-9_.-]{0,80}\.v')
MAX_FILES = 12
MAX_BYTES = 400 * 1024
SIM_TIMEOUT = 180       # seconds, compile or run
SYNTH_TIMEOUT = 420
TAIL_LINES = 40
TAIL_CHARS = 4000
WORKERS = max(1, min(4, os.cpu_count() or 2))   # tests side by side
WAVE_TESTS = 4          # waveforms in one report, at most
WAVE_DEPTH = 2          # the testbench, and one level inside what it tests
WAVE_SIGNALS = 40       # signals kept from each waveform
WAVE_CHANGES = 6000     # value changes kept from each waveform (the last ones, where things go wrong)
WAVE_MAX_MB = 400       # a bigger recording is left out
REPORT_MAX = 800 * 1024  # bytes: the website takes 900 KB
PROBLEM = re.compile(r'error|ERROR|Error|✗|^Timeout|syntax|Unknown module|not found|unable to bind', re.I)
KEYWORDS = {
    'module', 'endmodule', 'input', 'output', 'inout', 'wire', 'reg', 'integer', 'real', 'parameter',
    'localparam', 'assign', 'always', 'initial', 'if', 'else', 'for', 'while', 'case', 'casez', 'casex',
    'begin', 'end', 'function', 'task', 'genvar', 'generate', 'return', 'repeat', 'forever', 'signed',
    'endcase', 'default', 'posedge', 'negedge', 'or', 'and', 'not', 'wait', 'force', 'release', 'logic',
}


# ── the Lab's terminal: what's happening, while it happens ────────────────────────────────────────

class LiveLog:
    """Lines for the Lab's terminal on the website, sent in small batches while the run goes.
    With no website to send to (in a Codespace, say), it does nothing."""

    def __init__(self, url='', key='', prefix=''):
        self.url, self.key, self.prefix = url, key, prefix
        self.lines, self.lock, self.done = [], threading.Lock(), threading.Event()
        self.thread = None
        if url and key:
            self.thread = threading.Thread(target=self._loop, daemon=True)
            self.thread.start()

    def __call__(self, line=''):
        if self.thread:
            with self.lock:
                self.lines.append((self.prefix + str(line))[:400])

    def _send(self):
        with self.lock:
            batch, self.lines = self.lines[:200], self.lines[200:]
        if not batch:
            return
        req = urllib.request.Request(self.url, data=json.dumps({'lines': batch}).encode('utf-8'), method='POST', headers={
            'Content-Type': 'application/json', 'X-Lab-Log-Key': self.key, 'User-Agent': 'hyperion-lab'})
        try:
            urllib.request.urlopen(req, timeout=10).read()
        except Exception:  # noqa: BLE001 (the terminal is a nice extra; the report is what counts)
            pass

    def _loop(self):
        while not self.done.wait(1.5):
            self._send()
        for _ in range(20):
            if not self.lines:
                break
            self._send()

    def close(self):
        if self.thread:
            self.done.set()
            self.thread.join(timeout=30)


LOG = LiveLog()


def live_log(job, url, prefix=''):
    """Start sending lines to the website, if the job came with a log key."""
    global LOG
    key = job.get('log_key') if isinstance(job.get('log_key'), str) else ''
    if url and re.fullmatch(r'[0-9a-f]{16,64}', key):
        LOG = LiveLog(url, key, prefix)
    return LOG


def line_for(r):
    """One result, as a line in the terminal."""
    kind = {'sim': 'SIM  ', 'synth': 'SYNTH', 'check': 'CHECK'}[r['kind']]
    if r['ok']:
        extra = (' — %s gates' % format(r['gates'], ',')) if r.get('gates') else ''
        return '✓ %s %s%s  (%s s)' % (kind, r['name'], extra, r.get('seconds', '?'))
    return '✗ %s %s — %s' % (kind, r['name'], r['why'])


# ── small helpers ──────────────────────────────────────────────────────────────────────────────────

def _text(x):
    if x is None:
        return ''
    if isinstance(x, bytes):
        return x.decode('utf-8', 'replace')
    return x


def run(args, timeout, cwd=None):
    """Run a program (in the repo, unless cwd says otherwise). Returns (exit code or None if it ran out of time, output, seconds)."""
    t0 = time.time()
    try:
        p = subprocess.run(args, cwd=cwd or REPO, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=timeout)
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


def roots_of(files):
    """The modules nothing else uses: the testbench, usually."""
    defined, used = {}, set()
    for f in files:
        for mod, uses in modules_in(f).items():
            defined.setdefault(mod, f)
            used |= uses
    roots = [m for m in defined if m not in used]
    tbs = [m for m in roots if defined[m].startswith('simulation/') or os.path.isabs(defined[m])]
    return tbs or roots


def simulate(files, work, dump):
    """Compile and run one simulation in its own folder. With dump, the signals are recorded too."""
    binary = os.path.join(work, 'sim')
    full = [f if os.path.isabs(f) else os.path.join(REPO, f) for f in files]
    if dump:
        roots = roots_of(files)
        wave = os.path.join(work, 'hyperion_lab_wave.v')
        with open(wave, 'w', encoding='utf-8') as fh:
            fh.write('module hyperion_lab_wave;\n  initial begin\n    $dumpfile("%s");\n' % os.path.join(work, 'wave.vcd'))
            for r in roots:
                fh.write('    $dumpvars(%d, %s);\n' % (WAVE_DEPTH, r))
            fh.write('  end\nendmodule\n')
        full.append(wave)
    code, out, secs = run(['iverilog', '-o', binary] + full, SIM_TIMEOUT, cwd=work)
    compiled = code == 0
    finished = False
    if compiled:
        code2, out2, secs2 = run(['vvp', '-n', binary], SIM_TIMEOUT, cwd=work)
        out, secs = out + out2, secs + secs2
        finished = code2 is not None
    vcd = None
    if dump:
        found = sorted((os.path.join(work, n) for n in os.listdir(work) if n.endswith('.vcd')), key=lambda p: p.endswith('wave.vcd'), reverse=True)
        vcd = found[0] if found else None
    return compiled, finished, out, secs, vcd


def sim_test(t, n, waves='off'):
    """One simulation test. waves: 'all' records the signals, 'failed' records them only if it fails."""
    work = tempfile.mkdtemp(prefix='hyperion_lab_%d_' % n)
    try:
        compiled, finished, out, secs, vcd = simulate(t['files'], work, waves == 'all')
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
        res = {'name': t['name'], 'kind': 'sim', 'ok': ok, 'why': why, 'expect': t['expect'], 'seconds': secs,
               'problems': problems(out), 'tail': tail(out), 'files': t['files']}
        if waves == 'failed' and not ok and compiled:
            _, _, _, _, vcd = simulate(t['files'], work, True)   # again, recording this time
        if vcd:
            res['wave'] = read_vcd(vcd)
        return res
    finally:
        shutil.rmtree(work, ignore_errors=True)


# ── waveforms: what every signal did, over time ─────────────────────────────────────────────────────

def _value(raw, width):
    """A VCD value in a short form: 0/1/x/z for one bit, hex for a clean bus ('3f'),
    'u' and the bits when some are unknown ('u10x1'), and 'x' or 'z' for a bus that's all unknown."""
    bits = raw.lower()
    if width == 1:
        return bits[-1]
    if set(bits) <= {'0', '1'}:
        return format(int(bits, 2), 'x')
    if set(bits) == {'x'} or set(bits) == {'z'}:
        return bits[0]
    return 'u' + bits


def read_vcd(path):
    """The important part of a VCD file, small enough to send to the website."""
    try:
        size = os.path.getsize(path)
    except OSError:
        return None
    if size > WAVE_MAX_MB * 1024 * 1024:
        return {'error': 'The recording was too big to show (%d MB).' % (size // (1024 * 1024))}
    with open(path, encoding='utf-8', errors='replace') as f:
        # the header: which signals there are, and where
        head, scale, words = [], '1ns', []
        for line in f:
            head.append(line)
            if '$enddefinitions' in line:
                break
        words = ' '.join(head).split()
        scope, sigs, i = [], {}, 0
        while i < len(words):
            w = words[i]
            if w == '$timescale':
                j = words.index('$end', i)
                scale = ''.join(words[i + 1:j])
                i = j
            elif w == '$scope':
                scope.append(words[i + 2])
                i += 3
            elif w == '$upscope':
                if scope:
                    scope.pop()
                i += 1
            elif w == '$var':
                j = words.index('$end', i)
                kind, width, code, name = words[i + 1], words[i + 2], words[i + 3], words[i + 4]
                if code not in sigs:
                    try:
                        width = int(width)
                    except ValueError:
                        width = 1
                    sigs[code] = {'name': '.'.join(scope + [name]), 'w': width, 'depth': len(scope), 'kind': kind}
                i = j
            i += 1
        # keep the testbench's own signals first, clocks and resets at the top
        def rank(item):
            code, s = item
            leaf = s['name'].rsplit('.', 1)[-1].lower()
            first = 0 if re.fullmatch(r'clk|clock|clk_?i?|i_clk', leaf) else 1 if 'rst' in leaf or 'reset' in leaf else 2
            return (s['depth'], first, s['kind'] in ('parameter', 'integer'), s['name'])
        chosen = dict(sorted(sigs.items(), key=rank)[:WAVE_SIGNALS])
        changes = {c: [] for c in chosen}
        now = 0
        for line in f:
            line = line.strip()
            if not line:
                continue
            ch = line[0]
            if ch == '#':
                try:
                    now = int(line[1:])
                except ValueError:
                    pass
            elif ch in '01xzXZ':
                code = line[1:]
                if code in changes:
                    changes[code].append((now, line[0].lower()))
            elif ch in 'bBrR':
                parts = line.split()
                if len(parts) == 2 and parts[1] in changes:
                    raw = parts[0][1:]
                    val = ('r' + raw) if ch in 'rR' else _value(raw, chosen[parts[1]]['w'])
                    changes[parts[1]].append((now, val))
    end = now
    # clocks become one line each: when they start and how fast they tick
    out, rest = [], []
    for code, s in chosen.items():
        ch = changes[code]
        sig = {'name': s['name'], 'w': s['w']}
        if s['w'] == 1 and len(ch) >= 20:
            gaps = {b[0] - a[0] for a, b in zip(ch[1:], ch[2:])}
            alternates = all(a[1] != b[1] and a[1] in '01' and b[1] in '01' for a, b in zip(ch[1:], ch[2:]))
            if len(gaps) == 1 and alternates:
                sig['clock'] = {'half': gaps.pop(), 't0': ch[1][0], 'v0': ch[1][1], 'start': ch[0][1]}
                out.append(sig)
                continue
        sig['_ch'] = ch
        out.append(sig)
        rest.append(sig)
    # too many changes: keep the end of the run, which is where things go wrong
    times = sorted(t for sig in rest for t, _ in sig['_ch'])
    start = times[-WAVE_CHANGES] if len(times) > WAVE_CHANGES else 0
    for sig in rest:
        ch = sig.pop('_ch')
        before = [c for c in ch if c[0] < start]
        after = [c for c in ch if c[0] >= start]
        if before and (not after or after[0][0] > start):
            after.insert(0, (start, before[-1][1]))
        sig['c'] = [x for pair in after for x in pair]
    return {'timescale': scale, 'start': start, 'end': end, 'cut': start > 0, 'signals': out,
            'more': max(0, len(sigs) - len(chosen))}


def final_values(wave, limit=24):
    """name = value at the end of the recording, for the text report."""
    lines = []
    for s in (wave or {}).get('signals', []):
        if 'clock' in s:
            continue
        c = s.get('c') or []
        if not c:
            continue
        v = c[-1]
        if s['w'] > 1 and re.fullmatch(r'[0-9a-f]+', str(v)):
            v = '0x%s (%d)' % (v, int(v, 16))
        lines.append('%s = %s' % (s['name'], v))
        if len(lines) >= limit:
            break
    return lines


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
    if rep.get('hardware_only'):
        out.append('tested: no chip tests (only hyperion-hardware files changed: the board check tests those)')
    else:
        out.append('tested: ' + {'all': 'every test', 'picked': 'the tests you picked', 'none': 'no tests (a board check on its own)'}.get(
            rep['which'], 'the tests that use the changed files')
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
    if s['total']:
        result = ('RESULT: all %d passed' % s['total']) if not s['failed'] else 'RESULT: %d of %d failed' % (s['failed'], s['total'])
    elif rep.get('board'):
        result = 'RESULT: ' + board_result(rep['board'])
    elif rep.get('hardware_only'):
        result = 'RESULT: no chip tests needed'
    else:
        result = 'RESULT: nothing ran'
    out += ['', result, '  ' + ' · '.join(parts) if parts else '']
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
            if r.get('wave') and r['wave'].get('signals'):
                out.append('  signals when it stopped (t=%s %s):' % (r['wave']['end'], r['wave']['timescale']))
                out += ['    ' + line for line in final_values(r['wave'])]
    if rep.get('board'):
        # the board check writes its own words (tools/board.py in the hyperion-hardware repo)
        b = rep['board']
        out += ['', str(b.get('text') or ('──── board check ────\nERROR: ' + str(b.get('error') or 'no results')))]
    if rep.get('diff'):
        out += ['', '──── the change ────', rep['diff']]
    return '\n'.join(out).rstrip() + '\n'


def board_result(b):
    """One line for a run with no chip tests: how the board check went."""
    if b.get('error'):
        return 'the board check didn\'t finish'
    scenarios = (b.get('virtual') or {}).get('scenarios') or []
    passed = sum(1 for x in scenarios if x.get('ok'))
    said = ' (the virtual board: %d of %d scenarios passed)' % (passed, len(scenarios)) if scenarios else ''
    return ('the board check passed' if b.get('ok') else 'the board check found a problem') + said


def pong(job, run_url=''):
    """The Lab's "check the connection": nothing runs, GitHub just answers. If the website takes this
    answer, GitHub can reach the website and both have the same secret."""
    now = time.strftime('%Y-%m-%d %H:%M UTC')
    LOG('connection check: GitHub has the job, and is answering')
    rep = {'id': job.get('id', ''), 'ping': True, 'ok': True, 'run_url': run_url, 'started': now, 'finished': now,
           'seconds': 0, 'results': [], 'changed': [], 'which': 'none', 'synth': False, 'waves': 'off',
           'commit': first_line(['git', 'rev-parse', '--short', 'HEAD']), 'tools': {}, 'summary': summary([])}
    rep['text'] = ('HYPERION LAB: connection check\n'
                   'GitHub got the job from the website, and signed this answer with HYPERION_LAB_SECRET.\n'
                   'The website only shows answers whose signature matches its own Lab secret,\n'
                   'so if you can read this, everything is connected. Commit %s.\n%s\n' % (rep['commit'], run_url))
    return rep


def lab(job, run_url=''):
    if job.get('ping'):
        return pong(job, run_url)
    started = time.time()
    rep = {'id': job.get('id', ''), 'note': str(job.get('note', ''))[:500], 'run_url': run_url,
           'started': time.strftime('%Y-%m-%d %H:%M UTC', time.gmtime(started)), 'results': [], 'changed': [],
           'synth': bool(job.get('synth', True)), 'waves': job.get('waves') if job.get('waves') in ('failed', 'all', 'off') else 'failed'}
    rep['commit'] = first_line(['git', 'rev-parse', '--short', 'HEAD'])
    rep['commit_full'] = first_line(['git', 'rev-parse', 'HEAD'])
    rep['tools'] = {'iverilog': first_line(['iverilog', '-V']), 'yosys': first_line(['yosys', '-V'])}
    # files for the hyperion-hardware repo are the board check's business
    every = job.get('files') or []
    files = [f for f in every if isinstance(f, dict) and f.get('repo', 'chip') in ('chip', '', None)]
    names = job.get('tests') if isinstance(job.get('tests'), list) else None
    if names is not None:
        rep['which'] = 'picked' if names else 'none'
    else:
        rep['which'] = 'all' if not every else ('all' if job.get('which') == 'all' else 'affected')
        rep['hardware_only'] = bool(every) and not files and rep['which'] == 'affected'
        if rep['hardware_only']:
            LOG('only hyperion-hardware files changed: the board check tests those')
    try:
        rep['changed'] = apply_files(files)
        rep['diff'] = diff_of(rep['changed'])
        tests = load_tests()
        touched = {c['path'] for c in rep['changed']}
        if names is not None:
            wanted = {str(n) for n in names}
            pick = [t for t in tests if t['name'] in wanted]
            unknown = sorted(wanted - {t['name'] for t in tests})
            if unknown:
                rep['unknown_tests'] = unknown
        else:
            pick = tests if rep['which'] == 'all' else [t for t in tests if touched & set(t['files'])]
        sims = [t for t in pick if t['expect'] != '-']
        synths = [t for t in pick if t['top'] != '-'] if rep['synth'] else []
        # tests that use a changed file go first, so their waveforms are the ones kept
        sims.sort(key=lambda t: not (touched & set(t['files'])))
        LOG('GitHub computer ready: %s · %s' % (rep['tools']['iverilog'], rep['tools']['yosys']))
        for c in rep['changed']:
            LOG('your change: %s (%s, %d lines)' % (c['path'], 'new' if c['new'] else 'edited', c['lines']))
        if rep.get('unknown_tests'):
            LOG('no test called: ' + ', '.join(rep['unknown_tests']))
        if sims or synths:
            LOG('running %d simulation and %d synthesis tests, %d at a time…' % (len(sims), len(synths), WORKERS))
        with concurrent.futures.ThreadPoolExecutor(max_workers=WORKERS) as pool:
            jobs = []
            for i, t in enumerate(sims):
                w = rep['waves']
                if w == 'all' and i >= WAVE_TESTS:
                    w = 'failed'
                jobs.append(pool.submit(sim_test, t, i + 1, w))
            for t in synths:
                jobs.append(pool.submit(synth_test, t['name'], t['top'], [f for f in t['files'] if not f.startswith('simulation/')]))
            for j in concurrent.futures.as_completed(jobs):   # each line as soon as its test is done
                r = j.result()
                LOG(line_for(r))
                for p in (r.get('problems') or [])[:2] if not r['ok'] else []:
                    LOG('    > ' + p)
            done = [j.result() for j in jobs]
        order = {t['name']: i for i, t in enumerate(pick)}
        rep['results'] = sorted([r for r in done if r['kind'] == 'sim'], key=lambda r: order.get(r['name'], 0)) + \
            [r for r in done if r['kind'] == 'synth']
        covered = {f for t in tests for f in t['files']}
        n = len(sims)
        if names is None:
            for c in rep['changed']:
                if c['path'] not in covered:
                    n += 1
                    LOG('checking %s on its own…' % c['path'])
                    more = own_checks(c['path'], rep['synth'], n)
                    for r in more:
                        LOG(line_for(r))
                    rep['results'] += more
    except (ValueError, RuntimeError) as e:
        rep['error'] = str(e)
        LOG('ERROR: ' + str(e))
    keep_waves(rep)
    rep['finished'] = time.strftime('%Y-%m-%d %H:%M UTC')
    rep['seconds'] = round(time.time() - started, 1)
    rep['summary'] = summary(rep['results'])
    rep['ok'] = not rep.get('error') and rep['summary']['failed'] == 0 and (rep['summary']['total'] > 0 or bool(rep.get('hardware_only')))
    rep['text'] = as_text(rep)
    fit_report(rep)
    s = rep['summary']
    if s['total']:
        LOG(('RESULT: all %d passed' % s['total']) if not s['failed'] else 'RESULT: %d of %d failed' % (s['failed'], s['total']))
    LOG('the tests are done (%d s); the report is on its way' % round(rep['seconds']))
    return rep


def keep_waves(rep):
    """At most WAVE_TESTS waveforms, failed tests first."""
    with_wave = [r for r in rep['results'] if r.get('wave')]
    with_wave.sort(key=lambda r: r['ok'])
    for r in with_wave[WAVE_TESTS:]:
        r.pop('wave', None)


def fit_report(rep):
    """Keep the report small enough for the website: drop waveforms until it fits."""
    while len(json.dumps(rep)) > REPORT_MAX:
        waves = [r for r in rep['results'] if r.get('wave')]
        if not waves:
            break
        waves.sort(key=lambda r: r['ok'])
        waves[-1]['wave'] = {'error': 'Left out: the report was getting too big for the website.'}
        if all(r['wave'].get('error') for r in waves):
            for r in waves:
                r.pop('wave', None)
            break


def merge(report_path, board_path):
    """The report, with the board check's results added."""
    with open(report_path, encoding='utf-8') as f:
        rep = json.load(f)
    try:
        with open(board_path, encoding='utf-8') as f:
            board = json.load(f)
        assert isinstance(board, dict)
    except (OSError, ValueError, AssertionError):
        board = {'error': 'The board check didn\'t finish. Open the GitHub run to see why.', 'parts': []}
    rep['board'] = board
    if rep.get('summary') and rep.get('results') is not None and rep.get('tools'):
        rep['text'] = as_text(rep)
    else:
        rep['text'] = rep.get('text', '') + '\n' + str(board.get('text') or board.get('error') or '') + '\n'
    fit_report(rep)
    while len(json.dumps(rep)) > REPORT_MAX and board.get('parts'):
        board['parts'] = board['parts'][:len(board['parts']) // 2]
    return rep


SELFTEST_TB = """`timescale 1ns/1ps
module lab_selftest;
    reg clk = 0;
    always #5 clk = ~clk;
    reg [7:0] count = 0;
    reg reset = 1;
    always @(posedge clk) if (!reset) count <= count + 1;
    initial begin
        #22 reset = 0;
        #400;
        $display("count is %0d", count);
        $display("  ✗ this test is meant to fail, so the Lab can show its waveform");
        $finish;
    end
endmodule
"""


def selftest():
    """Check the Lab works with the real tools: a real test, and one that's meant to fail."""
    problems_found = []
    tests = load_tests()
    # picking tests by name
    names = [tests[0]['name'], tests[-1]['name']]
    picked = lab({'tests': names, 'synth': False, 'waves': 'off'})
    ran = [r['name'] for r in picked['results']]
    print('%s picking tests by name: %s' % ('✓' if sorted(set(ran)) == sorted(n for n in names if any(t['name'] == n and t['expect'] != '-' for t in tests)) else '✗', ', '.join(ran)))
    if picked['which'] != 'picked' or not ran or set(ran) - set(names):
        problems_found.append('picking tests by name ran: %s' % ran)
    nothing = lab({'tests': [], 'synth': False})
    if nothing['results'] or nothing['which'] != 'none':
        problems_found.append('an empty test list still ran tests')
    p = lab({'ping': True, 'id': 'selftest'})
    print('%s connection check answers without running anything' % ('✓' if p.get('ping') and p['ok'] and not p['results'] else '✗'))
    if not (p.get('ping') and p['ok'] and not p['results']):
        problems_found.append('a connection check (ping) ran tests or failed')
    hw = lab({'files': [{'repo': 'hardware', 'path': 'rtl/hb_uart.v', 'content': 'module x; endmodule'}], 'synth': False})
    if hw['changed'] or hw.get('error'):
        problems_found.append('a hardware file was put into this repo: %s' % (hw.get('error') or hw['changed']))
    tile = [t for t in tests if t['name'].startswith('Hyperion tile')]
    if tile:
        r = sim_test(tile[0], 900, 'all')
        print('%s %s%s' % ('✓' if r['ok'] else '✗', r['name'], '' if r['ok'] else ' — ' + r['why']))
        if not r['ok']:
            problems_found.append(r['name'] + ': ' + r['why'] + '\n' + r['tail'])
        w = r.get('wave') or {}
        names = [s['name'] for s in w.get('signals', [])]
        print('  waveform: %d signals, %s' % (len(names), ', '.join(names[:6])))
        if not any(s.get('clock') for s in w.get('signals', [])):
            problems_found.append('the Hyperion tile waveform has no clock in it')
    work = tempfile.mkdtemp(prefix='hyperion_selftest_')
    try:
        tb = os.path.join(work, 'lab_selftest.v')
        with open(tb, 'w', encoding='utf-8') as f:
            f.write(SELFTEST_TB)
        r = sim_test({'name': 'Lab self-test (meant to fail)', 'files': [tb], 'expect': 'never printed', 'top': '-'}, 901, 'failed')
        print('%s %s — %s' % ('✓' if not r['ok'] else '✗', r['name'], r['why']))
        w = r.get('wave') or {}
        counts = [s for s in w.get('signals', []) if s['name'].endswith('.count')]
        print('  waveform: %s' % ('; '.join(final_values(w)) or 'none'))
        if r['ok']:
            problems_found.append('the meant-to-fail test passed')
        if not counts or not counts[0].get('c'):
            problems_found.append('the waveform of the failed test has no "count" signal')
        elif int(counts[0]['c'][-1], 16) < 30:
            problems_found.append('"count" should end above 30, got 0x%s' % counts[0]['c'][-1])
    finally:
        shutil.rmtree(work, ignore_errors=True)
    for p in problems_found:
        print('PROBLEM: ' + p)
    print('Lab self-test: ' + ('passed' if not problems_found else 'FAILED'))
    return 0 if not problems_found else 1


def main(argv):
    ap = argparse.ArgumentParser(description='Test Hyperion (or a change to it) and write a report.')
    ap.add_argument('job', nargs='?', help='a job file from the website (JSON)')
    ap.add_argument('--out', help='write the report here (JSON)')
    ap.add_argument('--all', action='store_true', help='every test, with nothing changed')
    ap.add_argument('--file', action='append', default=[], help='test the tests that use this file, as it is on disk')
    ap.add_argument('--sim-only', action='store_true', help='skip synthesis')
    ap.add_argument('--waves', choices=('failed', 'all', 'off'), help='record signals: of failed tests (the default), of the first few, or none')
    ap.add_argument('--run-url', default='', help='the GitHub run, for the report')
    ap.add_argument('--merge', nargs=2, metavar=('REPORT', 'BOARD'), help='add the board check to a report (with --out)')
    ap.add_argument('--selftest', action='store_true', help='check the Lab itself works')
    ap.add_argument('--log-url', default='', help='send what it\'s doing to the Lab\'s terminal here, while it runs')
    ap.add_argument('--say', nargs=2, metavar=('JOB', 'TEXT'), help='send one line to the Lab\'s terminal (with --log-url)')
    args = ap.parse_args(argv)
    if args.selftest:
        return selftest()
    if args.say:
        with open(args.say[0], encoding='utf-8') as f:
            live_log(json.load(f), args.log_url)(args.say[1])
        LOG.close()
        return 0
    if args.merge:
        rep = merge(*args.merge)
        if args.out:
            with open(args.out, 'w', encoding='utf-8') as f:
                json.dump(rep, f)
        print(rep.get('text', ''))
        return 0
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
    if args.waves:
        job['waves'] = args.waves
    live_log(job, args.log_url)
    rep = lab(job, args.run_url)
    LOG.close()
    if args.out:
        with open(args.out, 'w', encoding='utf-8') as f:
            json.dump(rep, f)
    print(rep['text'])
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
