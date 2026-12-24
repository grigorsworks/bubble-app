import sys, json, statistics as st
for path in sys.argv[1:]:
    rows = [json.loads(l) for l in open(path) if l.startswith('{')]
    m = lambda k, r=rows: st.median([x[k] for x in r if x[k] >= 0] or [0])
    print(f"== {path.split('/')[-1]}: {sum(x['ok'] for x in rows)} of {len(rows)} right; first reaction {m('first')/1000:.2f} s, total {m('total')/1000:.2f} s (medians), all totals {sum(x['total'] for x in rows)/1000:.1f} s, round trips {sum(x['trips'] for x in rows)}, calls {sum(len(x['calls']) for x in rows)}, answer words {m('words')}")
    for x in rows:
        print(f"{'ok ' if x['ok'] else 'BAD'} {x['kind'][:7]:8}{x['id']:12}{x['first']/1000:6.2f}{x['total']/1000:7.2f}  trips {x['trips']} calls {len(x['calls'])}  {x['answer'][:110]!r}" + ('' if x['ok'] else f"\n      WHY {x['why'][:200]}\n      DID {[c[:90] for c in x['calls']]}"))
