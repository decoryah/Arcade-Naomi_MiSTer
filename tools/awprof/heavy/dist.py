# dist.py <game> <frame> <clocks>...: how many of a game's frames fit a field. Flycast's per-frame busy cycles
# (~/awprof/results_op/<game>.frames.csv), scaled by the clocks the trace bench needs for the measured frame (hw.sh):
# for each clocks figure, the busy cycles a field (1,227,000 CPU clocks) has room for and the share of the frames
# within it, of all frames and of the busy ones (above a third of the measured frame's cycles: the fights).
import csv, os, sys
R = os.path.expanduser('~/awprof/results_op')
g, f97 = sys.argv[1], int(sys.argv[2])
rows = [{k: int(v) for k, v in r.items()} for r in csv.DictReader(open(R + '/' + g + '.frames.csv'))]
c = sorted((r['issue_cyc'] - r['idle_issue_cyc'], r['frame']) for r in rows
           if r['frame'] >= 900 and r['renders'] > 0 and rows[r['frame'] - 1]['renders'] > 0)
n = len(c)
b97 = [x for x, f in c if f == f97][0]
busy = [x for x, f in c if x > b97 / 3]
print(g, 'frames', n, 'busy cycles:', ' '.join('p%d=%d' % (q, c[int(q * n / 100)][0]) for q in (5, 20, 35, 50, 65, 80, 90, 97)))
for clk in sys.argv[3:]:
    lim = 1227000 / int(clk) * b97
    print('  %s clocks: a field has room for %d busy cycles: %.1f%% of the frames, %.1f%% of the %d busy ones' % (
        clk, lim, 100.0 * sum(1 for x, f in c if x <= lim) / n, 100.0 * sum(1 for x in busy if x <= lim) / len(busy), len(busy)))
