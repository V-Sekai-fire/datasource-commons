# SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>
# SPDX-License-Identifier: MIT
#
# specialize.py - the partial evaluator (the Futamura first projection: mix(interp, rules)).
# Input: the fixed rule sets as data. Output: C++ in which each rule's match/unify/body loop is
# UNROLLED into straight-line code specialized to that rule - no rule-table scan, no byte
# deserialization, no generic term-kind branch, no predicate-string dispatch. EDB facts stay
# data (read from the store at runtime), exactly as in the generic engine, so the AOT path and
# the interpreter touch the identical facts. One source of truth also emits corpus.h (the same
# rules serialized for the interpreter + the golden oracle transcribed from RelEngine.lean).
#
# Run (isolated, reads nothing but this file): python3 -I specialize.py <out_dir>

import sys

# ---- rule-set data (var = ('v', index); const = ('c', string)) ----------------------------
def V(i): return ('v', i)
def C(s): return ('c', s)
def lit(pred, *args): return {'pred': pred, 'args': list(args)}

# content_type: ctype(P,T) :- ext_of(P,E), mime(E,T)   (join + the ext_of builtin)
CTYPE = {
    'name': 'ctype',
    'facts': [('mime', 'html', 'text/html'), ('mime', 'css', 'text/css'), ('mime', 'png', 'image/png')],
    'rules': [{'head': lit('ctype', V(0), V(1)), 'varCount': 3,
               'body': [lit('ext_of', V(0), V(2)), lit('mime', V(2), V(1))]}],
}
# REBAC check (Lean rebacDb): can_view(S,O) climbs the folder chain to a viewer grant.
REBAC_VIEW = {
    'name': 'rebac_view',
    'facts': [('parent', 'docA', 'fold1'), ('parent', 'fold1', 'root'), ('viewer', 'root', 'alice')],
    'rules': [{'head': lit('can_view', V(0), V(1)), 'varCount': 2, 'body': [lit('viewer', V(1), V(0))]},
              {'head': lit('can_view', V(0), V(1)), 'varCount': 3,
               'body': [lit('parent', V(1), V(2)), lit('can_view', V(0), V(2))]}],
}
# REBAC guest set (datasource-foundationdb rebac_check_guest.c): transitive membership over a
# CYCLIC subgroup graph (admins -> staff -> everyone -> admins) + object grants.
REBAC_GUEST = {
    'name': 'rebac_guest',
    'facts': [('member', 'alice', 'admins'),
              ('subgroup', 'admins', 'staff'), ('subgroup', 'staff', 'everyone'),
              ('subgroup', 'everyone', 'admins'), ('grant', 'everyone', '/secret')],
    'rules': [{'head': lit('member', V(0), V(1)), 'varCount': 3,
               'body': [lit('member', V(0), V(2)), lit('subgroup', V(2), V(1))]},
              {'head': lit('can_read', V(0), V(1)), 'varCount': 3,
               'body': [lit('member', V(0), V(2)), lit('grant', V(2), V(1))]}],
}
# recursion: reach over a cycle a -> b -> c -> a (transitive closure, terminates on the cycle).
REACH = {
    'name': 'reach',
    'facts': [('edge', 'a', 'b'), ('edge', 'b', 'c'), ('edge', 'c', 'a')],
    'rules': [{'head': lit('reach', V(0), V(1)), 'varCount': 2, 'body': [lit('edge', V(0), V(1))]},
              {'head': lit('reach', V(0), V(1)), 'varCount': 3,
               'body': [lit('edge', V(0), V(2)), lit('reach', V(2), V(1))]}],
}
RULESETS = [CTYPE, REBAC_VIEW, REBAC_GUEST, REACH]

# ---- corpus queries + golden oracle (transcribed from domain/spec/Hidama/RelEngine.lean) ----
# pattern entries: a string = bound arg, None = output variable. golden = set of full tuples.
CORPUS = [
    ('ctype /index.html = text/html', 'ctype', 'ctype', ['/index.html', None],
     [['/index.html', 'text/html']]),
    ('ctype /site/main.css = text/css', 'ctype', 'ctype', ['/site/main.css', None],
     [['/site/main.css', 'text/css']]),
    ('ctype /archive.zip = {} (unknown ext absent, not null)', 'ctype', 'ctype', ['/archive.zip', None],
     []),
    ('mime html = text/html (fact lookup)', 'ctype', 'mime', ['html', None], [['html', 'text/html']]),
    ('REBAC view: alice can_view docA (ALLOW via root)', 'rebac_view', 'can_view', ['alice', 'docA'],
     [['alice', 'docA']]),
    ('REBAC view: bob can_view docA (DENY, absent)', 'rebac_view', 'can_view', ['bob', 'docA'], []),
    ('REBAC guest: member(alice) = {admins,staff,everyone} (cyclic closure)', 'rebac_guest', 'member',
     ['alice', None], [['alice', 'admins'], ['alice', 'staff'], ['alice', 'everyone']]),
    ('REBAC guest: can_read(alice) contains /secret (ALLOW)', 'rebac_guest', 'can_read', ['alice', None],
     [['alice', '/secret']]),
    ('REBAC guest: can_read(carol) excludes /secret (DENY)', 'rebac_guest', 'can_read', ['carol', None],
     []),
    ('recursion: reach(a) = {b,c,a} (transitive, terminates on cycle)', 'reach', 'reach', ['a', None],
     [['a', 'b'], ['a', 'c'], ['a', 'a']]),
    ('recursion: reach(a,c) present (a->b->c)', 'reach', 'reach', ['a', 'c'], [['a', 'c']]),
]

# ---- C++ emit helpers ----------------------------------------------------------------------
def cstr(s):
    out = '"'
    for ch in s:
        if ch in '"\\':
            out += '\\' + ch
        elif ch == '\n':
            out += '\\n'
        else:
            out += ch
    return out + '"'

def idb_preds(rs):
    return sorted({r['head']['pred'] for r in rs['rules']})

def fn_name(rs, pred):
    return 'aot_%s_%s' % (rs['name'], pred)

# ---- emit the specialized recursive function for one IDB predicate -------------------------
# The generic evaluateGoal/continueBody is partially evaluated against this predicate's rules.
def emit_pred_function(rs, pred, idbs, lines):
    fn = fn_name(rs, pred)
    lines.append('// Specialized %s(%s): rules unrolled into straight-line code (no scan/decode).'
                 % (pred, rs['name']))
    lines.append('void %s(rel::Store& store, const Pat& pattern, Sols& out, int* fuel, int depth) {'
                 % fn)
    lines.append('\tif (*fuel <= 0) return;')
    lines.append('\t--*fuel;')
    lines.append('\tif (depth > 0) {')
    rules = [r for r in rs['rules'] if r['head']['pred'] == pred]
    for ri, r in enumerate(rules):
        emit_rule(rs, r, idbs, lines, ri)
    lines.append('\t}')
    # The same binary-EDB resolution as the generic engine's second half: a predicate that is
    # also stored (e.g. `member`) unions its base facts. Kept identical - facts stay data.
    lines.append('\taot_edb(store, %s, pattern, out);' % cstr(pred))
    lines.append('}')
    lines.append('')

def emit_rule(rs, r, idbs, lines, ri):
    head = r['head']
    vc = r['varCount']
    p = '\t\t'
    lines.append('%s{ // rule %d: %s :- ...' % (p, ri, head['pred']))
    # local binding slots replace the generic Bindings vector + term-kind branches
    for i in range(vc):
        lines.append('%s\tstd::optional<rel::Value> b%d;' % (p, i))
    lines.append('%s\tbool unified = true;' % p)
    # head unification against the bound pattern positions (output positions skipped)
    for ai, a in enumerate(head['args']):
        lines.append('%s\tif (unified && pattern[%d]) {' % (p, ai))
        if a[0] == 'v':
            i = a[1]
            lines.append('%s\t\tif (b%d && *b%d != *pattern[%d]) unified = false; else b%d = pattern[%d];'
                         % (p, i, i, ai, i, ai))
        else:
            lines.append('%s\t\tif (%s != *pattern[%d]) unified = false;' % (p, cstr(a[1]), ai))
        lines.append('%s\t}' % p)
    lines.append('%s\tif (unified) {' % p)
    emit_body(rs, r, 0, idbs, lines, depth_indent=p + '\t\t')
    lines.append('%s\t}' % p)
    lines.append('%s}' % p)

# Emit the body-literal chain as nested loops/branches (continueBody, specialized).
def emit_body(rs, r, idx, idbs, lines, depth_indent):
    p = depth_indent
    body = r['body']
    if idx == len(body):
        # completion: snapshot the head arguments as a solution tuple
        parts = []
        for a in r['head']['args']:
            parts.append('b%d ? *b%d : rel::Value()' % (a[1], a[1]) if a[0] == 'v' else cstr(a[1]))
        lines.append('%sout.push_back({ %s });' % (p, ', '.join(parts)))
        return
    L = body[idx]
    if L['pred'] == 'ext_of':
        pa, oa = L['args']
        src = ('b%d' % pa[1]) if pa[0] == 'v' else ('std::optional<rel::Value>(%s)' % cstr(pa[1]))
        lines.append('%sif (%s) { // ext_of builtin, inlined' % (p, src))
        lines.append('%s\trel::Value ext = rel::extensionOf(*%s);' % (p, src))
        if oa[0] == 'v':
            i = oa[1]
            lines.append('%s\tstd::optional<rel::Value> saved%d = b%d; bool ok = !b%d || *b%d == ext;'
                         % (p, i, i, i, i))
            lines.append('%s\tif (ok) { b%d = ext;' % (p, i))
            emit_body(rs, r, idx + 1, idbs, lines, p + '\t\t')
            lines.append('%s\t} b%d = saved%d;' % (p, i, i))
        else:
            lines.append('%s\tif (%s == ext) {' % (p, cstr(oa[1])))
            emit_body(rs, r, idx + 1, idbs, lines, p + '\t\t')
            lines.append('%s\t}' % p)
        lines.append('%s}' % p)
        return
    # a relation sub-goal: build the concrete sub-pattern from locals, solve, bind, continue
    sp = []
    for a in L['args']:
        sp.append(('b%d' % a[1]) if a[0] == 'v' else ('std::optional<rel::Value>(%s)' % cstr(a[1])))
    lines.append('%s{ Pat sp = { %s }; Sols sub;' % (p, ', '.join(sp)))
    if L['pred'] in idbs:
        lines.append('%s\t%s(store, sp, sub, fuel, depth - 1);' % (p, fn_name(rs, L['pred'])))
    else:
        lines.append('%s\taot_edb(store, %s, sp, sub);' % (p, cstr(L['pred'])))
    lines.append('%s\tfor (auto const& s : sub) {' % p)
    lines.append('%s\t\tif (s.size() != %d) continue;' % (p, len(L['args'])))
    # per-position unification extending the local bindings (concrete, no term-kind dispatch)
    saved = []
    body_indent = p + '\t\t'
    for ai, a in enumerate(L['args']):
        if a[0] == 'v':
            i = a[1]
            lines.append('%s\tstd::optional<rel::Value> sv%d_%d = b%d;' % (p, idx, i, i))
            saved.append((i, 'sv%d_%d' % (idx, i)))
            lines.append('%s\t\tbool u%d_%d = (!b%d || *b%d == s[%d]); if (u%d_%d) b%d = s[%d];'
                         % (p, idx, ai, i, i, ai, idx, ai, i, ai))
        else:
            lines.append('%s\t\tbool u%d_%d = (%s == s[%d]);' % (p, idx, ai, cstr(a[1]), ai))
    conds = ' && '.join('u%d_%d' % (idx, ai) for ai in range(len(L['args']))) or 'true'
    lines.append('%s\t\tif (%s) {' % (p, conds))
    emit_body(rs, r, idx + 1, idbs, lines, body_indent + '\t')
    lines.append('%s\t\t}' % p)
    for i, sv in saved:
        lines.append('%s\t\tb%d = %s;' % (p, i, sv))
    lines.append('%s\t}' % p)
    lines.append('%s}' % p)

def emit_generated(path):
    lines = []
    # REUSE-IgnoreStart
    lines.append('// SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>')
    lines.append('// SPDX-License-Identifier: MIT')
    # REUSE-IgnoreEnd
    lines.append('// GENERATED by specialize.py - the rules specialized into the engine. Do not edit.')
    lines.append('#ifndef AOT_GENERATED_H')
    lines.append('#define AOT_GENERATED_H')
    lines.append('#include "engine.h"')
    lines.append('using Pat = std::vector<std::optional<rel::Value>>;')
    lines.append('using Sols = std::vector<std::vector<rel::Value>>;')
    lines.append('')
    lines.append('// Specialized function + EDB-primitive declarations (always visible). Definitions')
    lines.append('// live in one TU (AOT_GENERATED_IMPL = generated.cpp) so -flto fuses them across TUs.')
    lines.append('void aot_edb(rel::Store& store, const std::string& pred, const Pat& pattern, Sols& out);')
    for rs in RULESETS:
        for pred in idb_preds(rs):
            lines.append('void %s(rel::Store&, const Pat&, Sols&, int*, int);' % fn_name(rs, pred))
    lines.append('')
    lines.append('#ifdef AOT_GENERATED_IMPL')
    lines.append('// The one primitive kept from the generic engine: binary-EDB fact resolution')
    lines.append('// (point / forward-range / reverse-range). Facts are data, read at runtime.')
    lines.append('void aot_edb(rel::Store& store, const std::string& pred, const Pat& pattern, Sols& out) {')
    lines.append('\tif (pattern.size() != 2) return;')
    lines.append('\tbool fb = pattern[0].has_value(), sb = pattern[1].has_value();')
    lines.append('\tif (fb && sb) {')
    lines.append('\t\tif (store.get(rel::encodeTuple({ "edb", pred, *pattern[0], *pattern[1] })))')
    lines.append('\t\t\tout.push_back({ *pattern[0], *pattern[1] });')
    lines.append('\t} else if (fb) {')
    lines.append('\t\tstd::string pre = rel::encodeTuple({ "edb", pred, *pattern[0] });')
    lines.append('\t\tstore.meter.factReads++;')
    lines.append('\t\tfor (auto const& f : store.getRange(pre, rel::strinc(pre)))')
    lines.append('\t\t\tout.push_back({ *pattern[0], rel::decodeTrailingElement(f.key, pre) });')
    lines.append('\t} else if (sb) {')
    lines.append('\t\tstd::string pre = rel::encodeTuple({ "edbr", pred, *pattern[1] });')
    lines.append('\t\tstore.meter.factReads++;')
    lines.append('\t\tfor (auto const& f : store.getRange(pre, rel::strinc(pre)))')
    lines.append('\t\t\tout.push_back({ rel::decodeTrailingElement(f.key, pre), *pattern[1] });')
    lines.append('\t}')
    lines.append('}')
    lines.append('')
    for rs in RULESETS:
        idbs = idb_preds(rs)
        for pred in idbs:
            emit_pred_function(rs, pred, idbs, lines)
    lines.append('#endif // AOT_GENERATED_IMPL')
    lines.append('')
    # the dispatch entry used by the harness (label -> specialized call + the SAME nub pass)
    lines.append('inline Sols aot_query(const std::string& label, rel::Store& store) {')
    lines.append('\tint fuel = 100000; Sols raw;')
    first = True
    for (label, rsname, pred, pat, _gold) in CORPUS:
        rs = next(r for r in RULESETS if r['name'] == rsname)
        pat_c = ', '.join(('std::optional<rel::Value>(%s)' % cstr(x)) if x is not None
                          else 'std::optional<rel::Value>()' for x in pat)
        kw = 'if' if first else 'else if'
        first = False
        if pred in idb_preds(rs):
            call = '%s(store, { %s }, raw, &fuel, rel::DEFAULT_DEPTH);' % (fn_name(rs, pred), pat_c)
        else:
            call = 'aot_edb(store, %s, { %s }, raw);' % (cstr(pred), pat_c)
        lines.append('\t%s (label == %s) { Pat _p = { %s }; (void)_p; %s }'
                     % (kw, cstr(label), pat_c, call))
    lines.append('\treturn rel::nub(raw);')
    lines.append('}')
    lines.append('#endif')
    open(path, 'w').write('\n'.join(lines) + '\n')

def emit_corpus(path):
    lines = []
    # REUSE-IgnoreStart
    lines.append('// SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>')
    lines.append('// SPDX-License-Identifier: MIT')
    # REUSE-IgnoreEnd
    lines.append('// GENERATED by specialize.py - facts + rules-as-data + the golden oracle. Do not edit.')
    lines.append('#ifndef AOT_CORPUS_H')
    lines.append('#define AOT_CORPUS_H')
    lines.append('#include "engine.h"')
    lines.append('')
    # store builders: facts + the SAME rules, serialized to bytes (the interpreter reads them)
    for rs in RULESETS:
        lines.append('inline void buildStore_%s(rel::Store& s) {' % rs['name'])
        for (rel_, a, b) in rs['facts']:
            lines.append('\ts.addFact(%s, %s, %s);' % (cstr(rel_), cstr(a), cstr(b)))
        for ri, r in enumerate(rs['rules']):
            lines.append('\t{ rel::Rule r; r.variableCount = %d;' % r['varCount'])
            lines.append('\t  r.head = %s;' % emit_literal_cpp(r['head']))
            for L in r['body']:
                lines.append('\t  r.body.push_back(%s);' % emit_literal_cpp(L))
            lines.append('\t  s.addRule(%s, %d, rel::serializeRule(r)); }'
                         % (cstr(r['head']['pred']), ri))
        lines.append('}')
    lines.append('')
    lines.append('struct CorpusQuery {')
    lines.append('\tstd::string label; std::string ruleset; std::string predicate;')
    lines.append('\tstd::vector<std::optional<rel::Value>> pattern;')
    lines.append('\tstd::vector<std::vector<rel::Value>> golden;')
    lines.append('};')
    lines.append('inline std::vector<CorpusQuery> corpusQueries() {')
    lines.append('\tstd::vector<CorpusQuery> q;')
    for (label, rsname, pred, pat, gold) in CORPUS:
        pat_c = ', '.join(('std::optional<rel::Value>(%s)' % cstr(x)) if x is not None
                          else 'std::optional<rel::Value>()' for x in pat)
        gold_c = ', '.join('{ %s }' % ', '.join(cstr(v) for v in t) for t in gold)
        lines.append('\tq.push_back({ %s, %s, %s, { %s }, { %s } });'
                     % (cstr(label), cstr(rsname), cstr(pred), pat_c, gold_c))
    lines.append('\treturn q;')
    lines.append('}')
    lines.append('inline void buildStoreFor(const std::string& rs, rel::Store& s) {')
    first = True
    for rs in RULESETS:
        kw = 'if' if first else 'else if'
        first = False
        lines.append('\t%s (rs == %s) buildStore_%s(s);' % (kw, cstr(rs['name']), rs['name']))
    lines.append('}')
    lines.append('#endif')
    open(path, 'w').write('\n'.join(lines) + '\n')

def emit_literal_cpp(L):
    args = []
    for a in L['args']:
        if a[0] == 'v':
            args.append('rel::Term{true, %d, {}}' % a[1])
        else:
            args.append('rel::Term{false, 0, %s}' % cstr(a[1]))
    return 'rel::Literal{%s, { %s }}' % (cstr(L['pred']), ', '.join(args))

if __name__ == '__main__':
    out = sys.argv[1] if len(sys.argv) > 1 else '.'
    emit_generated(out + '/generated_aot.h')
    emit_corpus(out + '/corpus.h')
    print('emitted generated_aot.h + corpus.h into', out)
