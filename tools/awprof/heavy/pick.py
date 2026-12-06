import csv, os, sys
R = os.path.expanduser('~/awprof/results_op')
for g in sys.argv[1:]:
    rows = [{k: int(v) for k, v in r.items()} for r in csv.DictReader(open(R + '/' + g + '.frames.csv'))]
    c = [(r['issue_cyc'] - r['idle_issue_cyc'], r['frame']) for r in rows if r['frame'] >= 900 and r['renders'] > 0 and rows[r['frame'] - 1]['renders'] > 0]
    c.sort()
    # two frames: about p97 and about p80 of the single-vblank game frames
    for q in (0.97, 0.80):
        cyc, f = c[int(q * len(c))]
        at = sum(r['instr'] for r in rows if r['frame'] < f)
        print(g, f, at, cyc, rows[f]['instr'], rows[f]['idle_instr'])
