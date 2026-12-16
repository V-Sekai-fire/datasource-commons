#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""fzn_to_vsrel.py: MiniZinc challenge problems as relational programs.

  fzn_to_vsrel.py <in.fzn> <out.vsrel>        translate; exit 3 when the FlatZinc uses what is not supported
  fzn_to_vsrel.py --check <in.fzn> <answers>   exit 0 when the first answer satisfies the FlatZinc, checked by
                                                MiniZinc (Gecode) with every variable fixed to it; exit 4 when the
                                                answers say there is none and Gecode agrees

The program is generate-and-test, since the language has no finite-domain constraints yet: each variable not
defined by a constraint takes its domain as an inline conde (no relation call, so the search is depth first),
in the solve annotation's search order, then the declaration order; each constraint is placed right after the
last of its variables is bound, so a failed constraint prunes at once; a variable that a constraint defines
(defines_var) is computed by it. The answer is the list of every variable, in declaration order. Optimisation
problems are run as satisfaction problems: the first solution, not the best.
"""
import os, re, subprocess, sys

MINIZINC = os.environ.get('MINIZINC', '/mnt/fire/5-repository/toolchains/MiniZincIDE-2.11.0-x86_64-linux-gnu/bin/minizinc')


class Unsupported(Exception):
    pass


def split_top(s, sep=','):
    out, depth, cur = [], 0, ''
    for ch in s:
        if ch in '([{': depth += 1
        if ch in ')]}': depth -= 1
        if ch == sep and depth == 0:
            out.append(cur.strip()); cur = ''
        else:
            cur += ch
    if cur.strip(): out.append(cur.strip())
    return out


def strip_ann(s):
    depth, i = 0, 0
    while i < len(s):
        ch = s[i]
        if ch in '([{': depth += 1
        elif ch in ')]}': depth -= 1
        elif depth == 0 and s.startswith('::', i): return s[:i].strip(), s[i:]
        i += 1
    return s.strip(), ''


class Fzn:
    def __init__(self, text):
        self.params, self.vars, self.order, self.arrays, self.cons, self.search, self.defined = {}, {}, [], {}, [], [], set()
        text = re.sub(r'%[^\n]*', '', text)
        for stmt in text.split(';'):
            st = stmt.strip()
            if not st or st.startswith('predicate'): continue
            if st.startswith('constraint'):
                body, ann = strip_ann(st[len('constraint'):].strip())
                m = re.match(r'(\w+)\((.*)\)$', body, re.S)
                args = split_top(m.group(2))
                dv = re.search(r'defines_var\((\w+)\)', ann)
                self.cons.append((m.group(1), args, dv.group(1) if dv else None))
            elif st.startswith('solve'):
                m = re.search(r'int_search\((\w+|\[[^\]]*\])', st) or re.search(r'bool_search\((\w+|\[[^\]]*\])', st)
                if m:
                    v = m.group(1)
                    self.search = self.arrays.get(v, split_top(v[1:-1]) if v.startswith('[') else [v])
                self.solve = st
            elif st.startswith('array'):
                head, _, rhs = st.partition('=')
                head, _ = strip_ann(head)
                name = head.split(':')[-1].strip()
                items = split_top(rhs.strip()[1:-1]) if rhs.strip().startswith('[') else []
                if ' var ' in head or head.split(':')[0].strip().endswith('var int') or 'of var' in head:
                    self.arrays[name] = items
                else:
                    self.params[name] = items
            elif st.startswith('var'):
                decl, _, rhs = st.partition('=')
                decl, ann = strip_ann(decl)
                dom, _, name = decl[3:].rpartition(':')
                name, dom = name.strip(), dom.strip()
                self.vars[name] = dom
                self.order.append(name)
                if rhs.strip(): self.cons.append(('int_eq' if dom != 'bool' else 'bool_eq', [name, rhs.strip()], name))
            else:
                # bool/int/set parameters
                m = re.match(r'(?:bool|int|float|set of int)\s*:\s*(\w+)\s*=\s*(.*)$', st, re.S)
                if m: self.params[m.group(1)] = m.group(2).strip()
        for _, _, d in self.cons:
            if d: self.defined.add(d)

    def domain(self, name):
        d = self.vars[name]
        if d == 'bool': return ['true', 'false']
        m = re.match(r'(-?\d+)\.\.(-?\d+)$', d)
        if m:
            lo, hi = int(m.group(1)), int(m.group(2))
            if hi - lo > 4096: raise Unsupported('domain of %s too large' % name)
            return [str(v) for v in range(lo, hi + 1)]
        m = re.match(r'\{(.*)\}$', d)
        if m: return [x.strip() for x in m.group(1).split(',') if x.strip()]
        raise Unsupported('domain %s of %s' % (d, name))

    def array(self, a):
        a = a.strip()
        if a.startswith('['): return split_top(a[1:-1])
        if a in self.arrays: return self.arrays[a]
        if a in self.params: return self.params[a]
        raise Unsupported('array ' + a)


class Out:
    def __init__(self, fz):
        self.fz, self.lines, self.n, self.bound = fz, [], 0, set()

    def tmp(self):
        self.n += 1
        return 't%d' % self.n
    # every temporary is declared in the one fresh at the top, so the program stays flat

    def term(self, x):
        x = x.strip()
        if x in self.fz.vars: return 'x_' + x
        if x in self.fz.params and not isinstance(self.fz.params[x], list): return self.term(self.fz.params[x])
        if re.match(r'-?\d+$', x): return x if not x.startswith('-') else 'sub(0, %s)' % x[1:]
        if x in ('true', 'false'): return x
        raise Unsupported('term ' + x)

    def emit(self, ind, line): self.lines.append(' ' * ind + line)

    def num(self, ind, x):
        """An int term usable on the right of ==: negative literals are computed into a temporary."""
        x = x.strip()
        if re.match(r'-\d+$', x):
            t = self.tmp(); self.emit(ind, '%s == sub(0, %s)' % (t, x[1:])); return t, ind
        return self.term(x), ind

    def lin(self, ind, coefs, xs):
        """sum coefs[i] * xs[i] into a fresh temporary; returns (name, indentation)."""
        acc = None
        for a, x in zip(coefs, xs):
            a = a.strip()
            t = self.tmp()
            pass
            xv, ind = self.num(ind, x)
            if a == '1': self.emit(ind, '%s == add(%s, 0)' % (t, xv))
            elif a.startswith('-'): self.emit(ind, '%s == sub(0, mul(%s, %s))' % (t, a[1:], xv)) if a != '-1' else self.emit(ind, '%s == sub(0, %s)' % (t, xv))
            else: self.emit(ind, '%s == mul(%s, %s)' % (t, a, xv))
            if acc is None: acc = t
            else:
                s = self.tmp(); pass
                self.emit(ind, '%s == add(%s, %s)' % (s, acc, t)); acc = s
        if acc is None:
            acc = self.tmp(); pass; self.emit(ind, '%s == add(0, 0)' % acc)
        return acc, ind

    def test(self, ind, lhs, op, rhs):
        """A goal that holds when lhs op rhs, with op one of < <= == !=; returns the new indentation."""
        t = self.tmp()
        pass
        if op in ('<', '<='):
            self.emit(ind, '%s == %s(%s, %s)' % (t, {'<': 'lt', '<=': 'le'}[op], lhs, rhs)); self.emit(ind, '%s == true' % t)
        elif op == '==':
            self.emit(ind, '%s == %s' % (lhs, rhs))
        else:  # !=
            self.emit(ind, 'conde'); self.emit(ind, '| %s == lt(%s, %s)' % (t, lhs, rhs)); self.emit(ind + 2, '%s == true' % t)
            self.emit(ind, '| %s == lt(%s, %s)' % (t, rhs, lhs)); self.emit(ind + 2, '%s == true' % t)
        return ind

    def reif(self, ind, lhs, op, rhs, r):
        """r is whether lhs op rhs."""
        t = self.tmp(); pass
        if op in ('<', '<='):
            self.emit(ind, '%s == %s(%s, %s)' % (r, {'<': 'lt', '<=': 'le'}[op], lhs, rhs)); return ind
        yes, no = ('true', 'false') if op == '==' else ('false', 'true')
        self.emit(ind, 'conde')
        self.emit(ind, '| %s == lt(%s, %s)' % (t, lhs, rhs)); self.emit(ind + 2, '%s == true' % t); self.emit(ind + 2, '%s == %s' % (r, no))
        self.emit(ind, '| %s == lt(%s, %s)' % (t, rhs, lhs)); self.emit(ind + 2, '%s == true' % t); self.emit(ind + 2, '%s == %s' % (r, no))
        self.emit(ind, '| %s == %s' % (lhs, rhs)); self.emit(ind + 2, '%s == %s' % (r, yes))
        return ind

    def disj(self, ind, alts):
        """conde over alternatives, each a list of single-line goals."""
        if not alts: self.emit(ind, 'conde'); self.emit(ind, '| 0 == 1'); return ind
        self.emit(ind, 'conde')
        for alt in alts:
            self.emit(ind, '| ' + alt[0])
            for g in alt[1:]: self.emit(ind + 2, g)
        return ind

    def constraint(self, ind, name, args, defined=None):
        T = self.term
        if name == 'int_lin_eq' and defined:
            # a defining equation: solve it for the defined variable (its coefficient must be 1 or -1)
            coefs, xs = self.fz.array(args[0]), [x.strip() for x in self.fz.array(args[1])]
            if defined not in xs: raise Unsupported('int_lin_eq defines a variable it does not hold')
            k = xs.index(defined); a = coefs[k].strip()
            if a not in ('1', '-1'): raise Unsupported('int_lin_eq defines a variable with coefficient ' + a)
            others = [(c, x) for j, (c, x) in enumerate(zip(coefs, xs)) if j != k]
            s, ind = self.lin(ind, [c for c, _ in others], [x for _, x in others])
            c, ind = self.num(ind, args[2])
            self.emit(ind, '%s == sub(%s, %s)' % (T(defined), c, s) if a == '1' else '%s == sub(%s, %s)' % (T(defined), s, c))
            return ind
        if name in ('int_lin_eq', 'int_lin_le', 'int_lin_ne', 'int_lin_lt', 'bool_lin_eq', 'bool_lin_le'):
            s, ind = self.lin(ind, self.fz.array(args[0]), self.fz.array(args[1]))
            c, ind = self.num(ind, args[2])
            return self.test(ind, s, {'eq': '==', 'le': '<=', 'ne': '!=', 'lt': '<'}[name.split('_')[-1]], c)
        if name in ('int_lin_eq_reif', 'int_lin_le_reif', 'int_lin_ne_reif'):
            s, ind = self.lin(ind, self.fz.array(args[0]), self.fz.array(args[1]))
            c, ind = self.num(ind, args[2])
            return self.reif(ind, s, {'eq': '==', 'le': '<=', 'ne': '!='}[name.split('_')[2]], c, T(args[3]))
        if name in ('int_eq', 'int_le', 'int_lt', 'int_ne', 'bool_eq', 'bool_le', 'bool_lt'):
            a, ind = self.num(ind, args[0]); b, ind = self.num(ind, args[1])
            op = {'eq': '==', 'le': '<=', 'lt': '<', 'ne': '!='}[name.split('_')[1]]
            if name.startswith('bool') and op != '==':
                return self.disj(ind, [[f'{a} == false'], [f'{b} == true']] if op == '<=' else [[f'{a} == false', f'{b} == true']])
            return self.test(ind, a, op, b)
        if name in ('int_eq_reif', 'int_le_reif', 'int_lt_reif', 'int_ne_reif'):
            a, ind = self.num(ind, args[0]); b, ind = self.num(ind, args[1])
            return self.reif(ind, a, {'eq': '==', 'le': '<=', 'lt': '<', 'ne': '!='}[name.split('_')[1]], b, T(args[2]))
        if name in ('int_plus', 'int_times', 'int_div', 'int_mod'):
            a, ind = self.num(ind, args[0]); b, ind = self.num(ind, args[1])
            self.emit(ind, '%s == %s(%s, %s)' % (T(args[2]), {'plus': 'add', 'times': 'mul', 'div': 'div', 'mod': 'rem'}[name[4:]], a, b)); return ind
        if name in ('int_min', 'int_max'):
            a, ind = self.num(ind, args[0]); b, ind = self.num(ind, args[1]); c = T(args[2]); t = self.tmp()
            pass
            small, big = (a, b) if name == 'int_min' else (b, a)
            return self.disj(ind, [[f'{t} == le({a}, {b})', f'{t} == true', f'{c} == {small}'], [f'{t} == lt({b}, {a})', f'{t} == true', f'{c} == {big}']])
        if name == 'int_abs':
            a, ind = self.num(ind, args[0]); b = T(args[1]); t = self.tmp()
            pass
            return self.disj(ind, [[f'{t} == le(0, {a})', f'{t} == true', f'{b} == add({a}, 0)'], [f'{t} == lt({a}, 0)', f'{t} == true', f'{b} == sub(0, {a})']])
        if name == 'bool2int':
            return self.disj(ind, [[f'{T(args[0])} == true', f'{T(args[1])} == 1'], [f'{T(args[0])} == false', f'{T(args[1])} == 0']])
        if name == 'bool_not':
            return self.disj(ind, [[f'{T(args[0])} == true', f'{T(args[1])} == false'], [f'{T(args[0])} == false', f'{T(args[1])} == true']])
        if name == 'bool_clause':
            pos, neg = self.fz.array(args[0]), self.fz.array(args[1])
            return self.disj(ind, [[f'{T(p)} == true'] for p in pos] + [[f'{T(n)} == false'] for n in neg])
        if name in ('array_bool_or', 'array_bool_and'):
            xs, r = self.fz.array(args[0]), T(args[1])
            want, other = ('true', 'false') if name == 'array_bool_or' else ('false', 'true')
            # or: r is true and some x is true, or r is false and every x is false (and dually)
            self.emit(ind, 'conde')
            self.emit(ind, f'| {r} == {"true" if want == "true" else "false"}')
            self.disj(ind + 2, [[f'{T(x)} == {want}'] for x in xs])
            self.emit(ind, f'| {r} == {"false" if want == "true" else "true"}')
            for x in xs: self.emit(ind + 2, f'{T(x)} == {other}')
            return ind
        if name == 'bool_xor' and len(args) == 3:
            a, b, r = T(args[0]), T(args[1]), T(args[2])
            return self.disj(ind, [[f'{a} == {b}', f'{r} == false'], [f'{a} == true', f'{b} == false', f'{r} == true'], [f'{a} == false', f'{b} == true', f'{r} == true']])
        if name == 'bool_eq_reif':
            a, b, r = T(args[0]), T(args[1]), T(args[2])
            return self.disj(ind, [[f'{a} == {b}', f'{r} == true'], [f'{a} == true', f'{b} == false', f'{r} == false'], [f'{a} == false', f'{b} == true', f'{r} == false']])
        if name in ('array_int_element', 'array_var_int_element', 'array_bool_element', 'array_var_bool_element'):
            i, xs, v = T(args[0]), self.fz.array(args[1]), T(args[2])
            return self.disj(ind, [[f'{i} == {k + 1}', f'{v} == {T(x)}'] for k, x in enumerate(xs)])
        if name == 'set_in':
            m = re.match(r'(-?\d+)\.\.(-?\d+)$', args[1].strip())
            vals = [str(v) for v in range(int(m.group(1)), int(m.group(2)) + 1)] if m else [x.strip() for x in args[1].strip()[1:-1].split(',')]
            return self.disj(ind, [[f'{T(args[0])} == {v}'] for v in vals])
        raise Unsupported('constraint ' + name)


def vars_of(fz, args):
    out = set()
    for a in args:
        a = a.strip()
        items = fz.array(a) if (a.startswith('[') or a in fz.arrays or a in fz.params) else [a]
        for x in items:
            if isinstance(x, str) and x.strip() in fz.vars: out.add(x.strip())
    return out


def reorder(fz, seq, cons, how):
    """The enumeration order: 'given' (the solve annotation's, then the declarations'), 'ff' (first fail: the
    smallest domain first), or 'connected' (next, the variable that completes the most constraints, ties to the
    smaller domain): a constraint is checked when its last variable is bound, so completing them early prunes."""
    if how == 'given': return seq
    size = {v: len(fz.domain(v)) for v in seq}
    if how == 'ff': return sorted(seq, key=lambda v: (size[v], seq.index(v)))
    # free variables of each constraint (defined variables are computed, so they are bound by their definition)
    need = [set(vs) - fz.defined - ({d} if d else set()) for _, _, d, vs in cons]
    users = {v: [k for k, n in enumerate(need) if v in n] for v in seq}
    left = [len(n) for n in need]
    out, rest = [], set(seq)
    while rest:
        best = max(rest, key=lambda v: (sum(1 for k in users[v] if left[k] == 1), sum(1 for k in users[v] if left[k] > 0), -size[v], -seq.index(v)))
        out.append(best); rest.remove(best)
        for k in users[best]: left[k] -= 1
    return out


def translate(text):
    fz = Fzn(text)
    o = Out(fz)
    order = [v.strip() for v in fz.search if v.strip() in fz.vars] + fz.order
    seen, seq = set(), []
    for v in order:
        if v not in seen and v not in fz.defined: seen.add(v); seq.append(v)
    cons = [(n, a, d, vars_of(fz, a)) for n, a, d in fz.cons]
    seq = reorder(fz, seq, cons, os.environ.get('VSREL_ORDER', 'given'))
    done = [False] * len(cons)
    bound = set()
    ind = 4
    o.emit(0, 'run 1 (sol):')
    head = len(o.lines)

    def place():
        nonlocal ind
        progress = True
        while progress:
            progress = False
            for k, (n, a, d, vs) in enumerate(cons):
                if done[k]: continue
                need = vs - ({d} if d else set())
                if need <= bound:
                    ind = o.constraint(ind, n, a, d); done[k] = True; progress = True
                    if d: bound.add(d)
    place()
    for v in seq:
        dom = fz.domain(v)
        o.emit(ind, 'conde')
        for x in dom: o.emit(ind, '| x_%s == %s' % (v, x) if not x.startswith('-') else '| x_%s == sub(0, %s)' % (v, x[1:]))
        bound.add(v)
        place()
    if not all(done):
        raise Unsupported('a defined variable is never computed')
    o.emit(ind, 'sol == [%s]' % ', '.join('x_' + v for v in fz.order))
    names = ['x_' + v for v in fz.order] + ['t%d' % k for k in range(1, o.n + 1)]
    o.lines.insert(head, '  fresh (%s):' % ', '.join(names))
    return '\n'.join(o.lines) + '\n'


def check(fzn_path, answers_path):
    fz = Fzn(open(fzn_path).read())
    ans = open(answers_path).read()
    first = ans.split('--\n')[0].strip() if '--' in ans else ''
    fixed = open(fzn_path).read()
    fixed = fixed[:fixed.rindex('solve')]
    if first:
        vals = first.strip('()').split()
        if len(vals) != len(fz.order): return 1
        for v, x in zip(fz.order, vals):
            fixed += 'constraint %s(%s, %s);\n' % ('bool_eq' if fz.vars[v] == 'bool' else 'int_eq', v, x)
    fixed += 'solve satisfy;\n'
    p = fzn_path + '.check.fzn'
    open(p, 'w').write(fixed)
    r = subprocess.run([MINIZINC, '--solver', 'gecode', p], capture_output=True, text=True, timeout=120)
    sat = '=====UNSATISFIABLE=====' not in r.stdout and '----------' in r.stdout
    if first: return 0 if sat else 1
    return 4 if not sat else 1


if __name__ == '__main__':
    if sys.argv[1] == '--check':
        sys.exit(check(sys.argv[2], sys.argv[3]))
    try:
        open(sys.argv[2], 'w').write(translate(open(sys.argv[1]).read()))
    except (Unsupported, KeyError, AttributeError, ValueError) as e:
        sys.stderr.write('fzn_to_vsrel: %s\n' % e)
        sys.exit(3)
