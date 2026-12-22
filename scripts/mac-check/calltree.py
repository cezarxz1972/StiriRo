"""Sums a `malloc_history -callTree` report by who allocated: the deepest frame of our own code, and
well-known parts of the system frameworks.  usage: calltree.py <report> <app name>"""
import collections
import re
import sys

LINE = re.compile(r"^([ +!:|]*)(\d+) \(([\d.]+)([KMG]?)\) (.+?)\s+\(in ([^)]+)\)")
UNIT = {"": 1, "K": 1024, "M": 1024**2, "G": 1024**3}
# First match on the path from the root wins.
PARTS = [
    ("menus", r"PlatformItemList|NSMenu|ContextMenu|MenuStyle"),
    ("symbols and vector art", r"CoreSVG|SVG|CUINamedVector|NamedImage|SFSymbols|_CUI"),
    ("toolbar", r"NSToolbar|ToolbarBridge|ToolbarStorage"),
    ("sidebar list", r"NSTableView|NSOutlineView|OutlineListCoordinator|TableViewListCore"),
    ("accessibility", r"Accessibility|NSAX|AXU"),
    ("text layout", r"CoreText|CTLine|CTFont|TextLayout|ResolvedStyledText|StyledTextLayout"),
    ("lazy page rows", r"LazyLayout|LazyVStack|LazySubview"),
    ("display list and layers", r"DisplayList|CALayer|CA::"),
    ("environment and property lists", r"PropertyList|EnvironmentValues"),
    ("attribute graph", r"AG::|AGGraph"),
    ("network", r"CFNetwork|libnetwork|NSURLSession|boringssl|Security"),
    ("database", r"sqlite3"),
]
PARTS = [(name, re.compile(pattern)) for name, pattern in PARTS]

report, app = sys.argv[1:3]
nodes = []
for text in open(report, errors="replace"):
    match = LINE.match(text)
    if match:
        prefix, count, size, unit, symbol, library = match.groups()
        nodes.append([len(prefix), float(size) * UNIT[unit], f"{symbol} ({library})", library])
own, part_sum, total = collections.Counter(), collections.Counter(), 0
stack = []


def close(node):
    """What the children do not account for was allocated here."""
    global total
    rest = node["bytes"] - node["children"]
    if rest <= 0:
        return
    total += rest
    own[node["app"] or "(only system code)"] += rest
    part_sum[node["part"] or "other"] += rest


for depth, size, symbol, library in nodes:
    while stack and stack[-1]["depth"] >= depth:
        close(stack.pop())
    parent = stack[-1] if stack else None
    if parent:
        parent["children"] += size
    app_frame = symbol if library == app and not symbol.startswith("main ") else parent and parent["app"]
    part = parent and parent["part"] or next((name for name, pattern in PARTS if pattern.search(symbol)), None)
    stack.append({"depth": depth, "bytes": size, "children": 0, "app": app_frame, "part": part})
while stack:
    close(stack.pop())

print(f"{len(nodes)} frames, {total / 1024**2:.1f} MB")
for title, counter, limit in (("By part of the system", part_sum, 20), ("By our own deepest frame", own, 70)):
    print(f"\n{title}")
    for name, size in counter.most_common(limit):
        print(f"{size / 1024:9.0f} KB  {name[:230]}")
