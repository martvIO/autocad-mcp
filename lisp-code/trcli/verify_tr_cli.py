#!/usr/bin/env python
"""Static verification for the tr-cli dialog-free MapPit wrapper library.

Run this after editing any tr_cli_*.lsp. It catches the three failure modes
that AutoLISP will not tell you about until the moment the code runs inside
AutoCAD -- which, over an MCP bridge, surfaces as an unexplained timeout:

  1. Unbalanced parentheses / unterminated strings   -> the file will not load
  2. Wrong argument count at a call site             -> runtime error mid-run
  3. A call to a vendor routine that does not exist  -> dead entry point

Check 3 is the interesting one. The vendor's own LISP calls several routines
that are absent from the shipped ARX (c:trghigh -> trghigh_a, c:trgall ->
trgall_a, c:trgerr -> trgerr_a), so "the vendor calls it" is not evidence that
a routine exists. Symbols are read straight out of pit2013_x64.ARX, where the
export names are stored UTF-16LE.

    python verify_tr_cli.py            # exit 0 = clean, 1 = problems found

No AutoCAD required.
"""
import re
import os
import sys
import glob

HERE = os.path.dirname(os.path.abspath(__file__))
LIB_GLOB = os.path.join(HERE, "tr_cli_*.lsp")
MAPPIT = os.path.dirname(HERE)
ARX = os.path.join(MAPPIT, "pit2013_x64.ARX")
BS = chr(92)

BUILTIN = set("""defun setq if progn cond while foreach lambda function quote list cons car cdr cadr
caddr append reverse length member assoc apply eval read type strcat strcase strlen substr ascii chr
atoi atof itoa rtos fix abs max min not null and or nth last mapcar princ prin1 terpri getvar setvar
command ssget ssadd sslength ssname entget entmod entsel getpoint getstring getreal getint getkword
initget open close read-line write-line findfile vl-load-com vl-catch-all-apply vl-catch-all-error-p
vl-catch-all-error-message vl-princ-to-string vl-string-search vl-file-size vl-file-systime numberp
atoms-family boundp trans exit alert load arxload xload set atom equal""".split())


# ---------------------------------------------------------------- tokenizing

def tokenize(src):
    toks, i, line, n = [], 0, 1, len(src)
    while i < n:
        ch = src[i]
        if ch == '\n':
            line += 1
            i += 1
        elif ch == ';':
            while i < n and src[i] != '\n':
                i += 1
        elif ch == '"':
            i += 1
            while i < n:
                if src[i] == BS:
                    i += 2
                    continue
                if src[i] == '"':
                    i += 1
                    break
                if src[i] == '\n':
                    line += 1
                i += 1
            else:
                return None, "unterminated string near line %d" % line
            toks.append(('STR', line))
        elif ch in '()':
            toks.append((ch, line))
            i += 1
        elif ch in " \t\r":
            i += 1
        elif ch == "'":
            toks.append(("'", line))
            i += 1
        else:
            j = i
            while j < n and src[j] not in '()";' + "' \t\r\n":
                j += 1
            toks.append((src[i:j], line))
            i = j
    return toks, None


def parse(toks):
    pos = [0]

    def rd():
        while pos[0] < len(toks):
            t, ln = toks[pos[0]]
            if t == '(':
                pos[0] += 1
                lst = []
                while pos[0] < len(toks) and toks[pos[0]][0] != ')':
                    lst.append(rd())
                pos[0] += 1
                return ('list', lst, ln)
            if t == ')':
                pos[0] += 1
                continue
            if t == "'":
                pos[0] += 1
                return ('quote', rd(), ln)
            pos[0] += 1
            return ('atom', t, ln)
        return None

    out = []
    while pos[0] < len(toks):
        f = rd()
        if f is None:
            break
        out.append(f)
    return out


def walk(form, cb):
    if form is None:
        return
    if form[0] == 'list':
        cb(form)
        for sub in form[1]:
            walk(sub, cb)


# ------------------------------------------------------------------- checks

def check_balance(path):
    src = open(path, encoding='utf-8', errors='replace').read()
    depth, line, instr, esc, incom, stack = 0, 1, False, False, False, []
    for ch in src:
        if ch == '\n':
            line += 1
            incom = False
            continue
        if incom:
            continue
        if instr:
            if esc:
                esc = False
            elif ch == BS:
                esc = True
            elif ch == '"':
                instr = False
            continue
        if ch == ';':
            incom = True
        elif ch == '"':
            instr = True
        elif ch == '(':
            depth += 1
            stack.append(line)
        elif ch == ')':
            depth -= 1
            if depth < 0:
                return "extra ')' at line %d" % line
            stack.pop()
    if instr:
        return "unterminated string"
    if depth:
        return "%d unclosed '(' opened at lines %s" % (depth, stack[-5:])
    return None


def arx_symbols():
    if not os.path.exists(ARX):
        return None
    data = open(ARX, 'rb').read()
    syms = set()
    for enc in ('utf-16-le', 'latin-1'):
        try:
            text = data.decode(enc, errors='ignore')
        except Exception:
            continue
        for m in re.finditer(r'[A-Za-z_][A-Za-z0-9_]{2,40}', text):
            syms.add(m.group(0).lower())
    return syms


def vendor_lisp_defuns():
    names = set()
    pats = [os.path.join(MAPPIT, '**', '*.lsp'), os.path.join(MAPPIT, '**', '*.LSP')]
    for pat in pats:
        for f in glob.glob(pat, recursive=True):
            if 'CustomScripts' in f:
                continue
            try:
                s = open(f, encoding='utf-8', errors='replace').read()
            except OSError:
                continue
            for m in re.finditer(r'\(defun\s+([^\s()]+)', s):
                names.add(m.group(1).lower())
    return names


def main():
    files = sorted(glob.glob(LIB_GLOB))
    if not files:
        print("no tr_cli_*.lsp found in %s" % HERE)
        return 1

    problems = 0

    # 1 - balance
    print("== parentheses & strings ==")
    trees = {}
    for f in files:
        err = check_balance(f)
        if err:
            print("  FAIL %-20s %s" % (os.path.basename(f), err))
            problems += 1
            continue
        toks, terr = tokenize(open(f, encoding='utf-8', errors='replace').read())
        if terr:
            print("  FAIL %-20s %s" % (os.path.basename(f), terr))
            problems += 1
            continue
        trees[f] = parse(toks)
        print("  ok   %s" % os.path.basename(f))

    # 2 - arity
    print("\n== call arity (our own functions) ==")
    defs = {}
    for f, tree in trees.items():
        def collect(form, _f=f):
            it = form[1]
            if len(it) >= 3 and it[0][0] == 'atom' and it[0][1].lower() == 'defun':
                name = it[1][1] if it[1][0] == 'atom' else '?'
                req = 0
                if it[2][0] == 'list':
                    for a in it[2][1]:
                        if a[0] == 'atom':
                            if a[1] == '/':
                                break
                            req += 1
                defs[name.lower()] = (req, os.path.basename(_f), it[0][2])
        for form in tree:
            walk(form, collect)

    bad = []
    for f, tree in trees.items():
        def chk(form, _f=f):
            it = form[1]
            if not it or it[0][0] != 'atom':
                return
            nm = it[0][1].lower()
            if nm in defs and nm != 'defun':
                req = defs[nm][0]
                got = len(it) - 1
                if got != req:
                    bad.append((os.path.basename(_f), form[2], nm, got, req))
        for form in tree:
            walk(form, chk)

    if bad:
        for b in bad:
            print("  FAIL %s:%d (%s ...) %d args, defined %d" % b)
        problems += len(bad)
    else:
        print("  ok   %d definitions, every call site matches" % len(defs))

    # 3 - vendor symbols
    print("\n== vendor routines referenced ==")
    syms = arx_symbols()
    lisp = vendor_lisp_defuns()
    if syms is None:
        print("  SKIP  %s not found" % ARX)
    else:
        called = {}
        for f in files:
            s = open(f, encoding='utf-8', errors='replace').read()
            s = re.sub(r';[^\n]*', '', s)          # drop comments: paths look like calls
            for pat in (r'\(([A-Za-z_][A-Za-z0-9_:\-]*)',
                        r"'([A-Za-z_][A-Za-z0-9_:\-]*)",
                        r'"([A-Za-z_][A-Za-z0-9_:]*_[aA])"'):
                for m in re.finditer(pat, s):
                    called.setdefault(m.group(1).lower(), set()).add(os.path.basename(f))

        # These two files reference names that are SUPPOSED to be absent:
        # tr_cli_probe.lsp lists candidates whose existence is the open
        # question, and tr_cli_selftest.lsp feeds known-absent names to the
        # guards to prove they get rejected. A missing name is only a real
        # defect when something outside those two calls it for effect.
        EXPECTATION_FILES = set(['tr_cli_probe.lsp', 'tr_cli_selftest.lsp'])
        missing = []
        resolved = 0
        for nm, fs in sorted(called.items()):
            if nm in defs or nm in BUILTIN or nm.startswith(('mpc:', 'tr-cli-', '*')):
                continue
            if not re.match(r'^(tr|pit)', nm):
                continue
            if nm in lisp or nm in syms or nm.replace('c:', '') in lisp:
                resolved += 1
            else:
                missing.append((nm, sorted(fs)))

        print("  ok   %d vendor routines resolve" % resolved)
        hard = [m for m in missing if not set(m[1]).issubset(EXPECTATION_FILES)]
        soft = [m for m in missing if set(m[1]).issubset(EXPECTATION_FILES)]
        if soft:
            print("  note %d name(s) referenced only as probe/test candidates "
                  "(expected -- absence is the thing being checked): %s"
                  % (len(soft), ", ".join(n for n, _ in soft)))
        if hard:
            for nm, fs in hard:
                print("  FAIL %-22s not in the ARX or any LISP source -- called from %s"
                      % (nm, ", ".join(fs)))
            problems += len(hard)

    print("\n%s" % ("PROBLEMS: %d" % problems if problems else "ALL CHECKS PASSED"))
    return 1 if problems else 0


if __name__ == '__main__':
    sys.exit(main())
