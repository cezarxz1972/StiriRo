"""How smooth the scrolling was.  usage: scroll.py <probe file> <marks file>
A mark is a line "<name> <start> <end>" in wall-clock seconds."""
import sys

frames, busy, usage = [], [], []
for line in open(sys.argv[1]):
    kind, time, *rest = line.split()
    {"F": frames, "B": busy, "C": usage}[kind].append((float(time), *map(float, rest)))
print("| pagina | cadre/s | cadre întârziate | cel mai lung cadru | fir principal ocupat >16 ms | >50 ms | procesor | memorie max |")
print("|---|---|---|---|---|---|---|---|")
for mark in open(sys.argv[2]):
    name, start, end = mark.split()
    start, end = float(start), float(end)
    inside = lambda rows: [row for row in rows if start <= row[0] <= end]
    f, b, u = inside(frames), inside(busy), inside(usage)
    if not f or len(u) < 2:
        print(f"| {name} | fără date |")
        continue
    late = sum(1 for row in f if row[1] > 25)
    cpu = (u[-1][1] - u[0][1]) / (u[-1][0] - u[0][0]) * 100
    print(f"| {name} | {len(f) / (end - start):.1f} | {late} ({late / len(f) * 100:.1f}%) | {max(row[1] for row in f):.0f} ms "
          f"| {sum(1 for row in b if row[1] > 16.7)} | {sum(1 for row in b if row[1] > 50)} | {cpu:.0f}% | {max(row[2] for row in u):.0f} MB |")
