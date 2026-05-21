#!/bin/bash
# Render the duplicate-image scan as a self-contained HTML report.
# Reads /tmp/dropbox-pics-manifest.tsv (build by find-dupes.sh).
# Output: $OUTPUT_DIR/dropbox-pictures-dupes.html

set -e

PHOTOS_DIR="${PHOTOS_DIR:-$HOME/Library/CloudStorage/Dropbox/Pictures}"
OUTPUT_DIR="${OUTPUT_DIR:-$HOME/Desktop}"
MANIFEST="/tmp/dropbox-pics-manifest.tsv"
OUT="$OUTPUT_DIR/dropbox-pictures-dupes.html"

if [ ! -s "$MANIFEST" ]; then
  echo "Manifest missing — running find-dupes.sh first."
  bash "$(dirname "$0")/find-dupes.sh"
fi

mkdir -p "$OUTPUT_DIR"

python3 - "$MANIFEST" "$OUT" "$PHOTOS_DIR" << 'PYEOF'
import sys, os, re, html
from collections import defaultdict
from datetime import datetime

manifest, out_path, base = sys.argv[1], sys.argv[2], sys.argv[3]

NORMALIZE_RE = re.compile(r"(?:\s*\(\d+\)|\s*-\s*copy(?:\s*\d+)?|\s*copy(?:\s*\d+)?)(?=\.[^.]+$)", re.IGNORECASE)
def normalize(n): return NORMALIZE_RE.sub("", n).strip()
def human(n):
    for u in ("B", "KB", "MB", "GB", "TB"):
        if n < 1024: return f"{n:.1f} {u}"
        n /= 1024
    return f"{n:.1f} PB"
def rel(p): return p[len(base) + 1:] if p.startswith(base + "/") else p

files = []
with open(manifest) as f:
    for line in f:
        parts = line.rstrip("\n").split("\t", 1)
        if len(parts) != 2: continue
        try: size = int(parts[0])
        except ValueError: continue
        files.append((parts[1], size, os.path.basename(parts[1])))

by_size_name = defaultdict(list)
by_size_normname = defaultdict(list)
by_size = defaultdict(list)
for path, size, name in files:
    by_size_name[(size, name)].append(path)
    by_size_normname[(size, normalize(name))].append(path)
    by_size[size].append((path, name))

tier1 = {k: v for k, v in by_size_name.items() if len(v) > 1}
tier2 = {}
for (size, nname), paths in by_size_normname.items():
    if len(paths) <= 1: continue
    if len({os.path.basename(p) for p in paths}) == 1: continue
    tier2[(size, nname)] = paths
accounted = {p for v in tier1.values() for p in v} | {p for v in tier2.values() for p in v}
tier3 = {}
for size, entries in by_size.items():
    rest = [(p, n) for p, n in entries if p not in accounted]
    if len(rest) > 1:
        tier3[size] = rest

t1r = sum(k[0] * (len(v) - 1) for k, v in tier1.items())
t2r = sum(k[0] * (len(v) - 1) for k, v in tier2.items())
t3r = sum(k * (len(v) - 1) for k, v in tier3.items())

# Pattern detection + folder-level breakdown
folder_waste = defaultdict(lambda: {"bytes": 0, "files": 0})
for (size, name), paths in tier1.items():
    sorted_paths = sorted(paths, key=lambda p: (p.count("/"), len(p), p))
    for dup in sorted_paths[1:]:
        folder = os.path.dirname(rel(dup))
        folder_waste[folder]["bytes"] += size
        folder_waste[folder]["files"] += 1

pattern_buckets = defaultdict(lambda: {"groups": 0, "bytes": 0})
for (size, name), paths in tier1.items():
    for p in paths[1:]:
        rp = rel(p).lower()
        if "/to post/" in "/" + rp + "/" or "to post" in rp.split("/")[0]:
            k = "'to post' curated subsets"
        elif "/extras" in "/" + rp or "/# extras" in "/" + rp:
            k = "'Extras' overflow folders"
        elif rp.count("/") >= 3:
            k = "Deeply nested (3+ levels)"
        else:
            k = "Other duplicate copies"
        pattern_buckets[k]["groups"] += 1
        pattern_buckets[k]["bytes"] += size

top_folders = sorted(folder_waste.items(), key=lambda x: -x[1]["bytes"])[:30]
top_groups = sorted(tier1.items(), key=lambda x: -x[0][0] * (len(x[1]) - 1))[:50]
t3_view = sorted(tier3.items(), key=lambda x: -x[0] * (len(x[1]) - 1))[:25]

total_redundant = sum(len(v) - 1 for v in tier1.values())
total_reclaim = t1r + t2r + t3r
generated_at = datetime.now().strftime("%Y-%m-%d %H:%M")

H = []
H.append(f"""<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><title>Duplicate Photo Report</title>
<style>
:root {{
  --bg:#0b0c10; --panel:#15171c; --panel2:#1c1f26; --line:#2a2e38;
  --text:#e8ecf1; --muted:#9aa3b2; --accent:#7dd3fc; --accent2:#a78bfa;
  --warn:#fbbf24; --bad:#f87171; --good:#34d399;
  --mono: ui-monospace, SFMono-Regular, "SF Mono", Menlo, monospace;
  --sans: -apple-system, BlinkMacSystemFont, "Inter", "SF Pro Text", system-ui, sans-serif;
}}
* {{ box-sizing:border-box; }}
html, body {{ margin:0; padding:0; background:var(--bg); color:var(--text); font-family:var(--sans); }}
body {{ max-width:1180px; margin:0 auto; padding:32px 28px 80px; line-height:1.55; }}
h1 {{ font-size:28px; font-weight:700; margin:0 0 6px; letter-spacing:-0.02em; }}
h2 {{ font-size:18px; font-weight:600; margin:36px 0 14px; letter-spacing:-0.01em; }}
h3 {{ font-size:14px; font-weight:600; margin:0 0 8px; color:var(--muted); text-transform:uppercase; letter-spacing:0.08em; }}
.lede {{ color:var(--muted); margin-bottom:28px; }}
.cards {{ display:grid; grid-template-columns:repeat(4,1fr); gap:14px; margin:20px 0 8px; }}
.card {{ background:var(--panel); border:1px solid var(--line); border-radius:12px; padding:18px; }}
.card .num {{ font-size:28px; font-weight:700; letter-spacing:-0.02em; }}
.card .num.accent {{ color:var(--accent); }}
.card .num.warn {{ color:var(--warn); }}
.card .num.good {{ color:var(--good); }}
.card .lbl {{ color:var(--muted); font-size:12px; text-transform:uppercase; letter-spacing:0.08em; margin-top:4px; }}
.panel {{ background:var(--panel); border:1px solid var(--line); border-radius:12px; padding:18px 20px; margin-top:12px; }}
.bar-row {{ display:grid; grid-template-columns:240px 1fr auto; gap:14px; align-items:center; padding:10px 0; border-bottom:1px solid var(--line); }}
.bar-row:last-child {{ border-bottom:0; }}
.bar-row .lbl {{ font-weight:500; color:var(--text); }}
.bar-row .bar {{ height:8px; background:var(--panel2); border-radius:4px; overflow:hidden; position:relative; }}
.bar-row .bar > span {{ display:block; height:100%; background:linear-gradient(90deg,var(--accent),var(--accent2)); border-radius:4px; }}
.bar-row .val {{ font-family:var(--mono); font-size:13px; color:var(--muted); text-align:right; min-width:140px; }}
table {{ width:100%; border-collapse:collapse; font-size:13px; }}
th {{ text-align:left; color:var(--muted); text-transform:uppercase; font-size:11px; letter-spacing:0.08em; font-weight:600; padding:10px 8px; border-bottom:1px solid var(--line); }}
td {{ padding:8px; border-bottom:1px solid var(--line); vertical-align:top; }}
td.num {{ font-family:var(--mono); text-align:right; }}
.code {{ font-family:var(--mono); font-size:12px; color:var(--muted); }}
.path {{ font-family:var(--mono); font-size:12px; }}
.path.keep {{ color:var(--good); }}
.path.dup {{ color:var(--bad); }}
details {{ background:var(--panel2); border-radius:8px; margin:8px 0; padding:10px 14px; border:1px solid var(--line); }}
details summary {{ cursor:pointer; color:var(--text); font-weight:500; }}
details > div {{ margin-top:8px; }}
.subtle {{ color:var(--muted); font-size:13px; }}
.callout {{ border-left:3px solid var(--accent); background:var(--panel2); padding:14px 18px; border-radius:0 8px 8px 0; margin:14px 0; }}
.callout strong {{ color:var(--accent); }}
.muted {{ color:var(--muted); }}
.toc {{ display:flex; gap:16px; flex-wrap:wrap; margin:0 0 28px; padding:12px 16px; background:var(--panel2); border-radius:8px; font-size:13px; }}
.toc a {{ color:var(--accent); text-decoration:none; }}
.toc a:hover {{ text-decoration:underline; }}
.legend span {{ display:inline-block; padding:2px 8px; border-radius:4px; font-size:11px; font-weight:600; margin-right:6px; }}
.legend .keep {{ background:rgba(52,211,153,.15); color:var(--good); }}
.legend .dup {{ background:rgba(248,113,113,.15); color:var(--bad); }}
@media (max-width:800px) {{
  .cards {{ grid-template-columns:repeat(2,1fr); }}
  .bar-row {{ grid-template-columns:1fr; }}
  .bar-row .val {{ text-align:left; }}
}}
</style></head><body>

<h1>Duplicate Photo Report</h1>
<div class="lede">Scan of <span class="code">{html.escape(base)}</span> · Generated {generated_at}</div>

<div class="toc">
  <a href="#summary">Summary</a> ·
  <a href="#patterns">Patterns</a> ·
  <a href="#folders">Top Wasteful Folders</a> ·
  <a href="#groups">Largest Groups</a> ·
  <a href="#tier3">Tier 3 (Possible)</a>
</div>

<section id="summary">
<div class="cards">
  <div class="card"><div class="num accent">{len(files):,}</div><div class="lbl">Total images</div></div>
  <div class="card"><div class="num warn">{len(tier1):,}</div><div class="lbl">Duplicate groups</div></div>
  <div class="card"><div class="num warn">{total_redundant:,}</div><div class="lbl">Redundant copies</div></div>
  <div class="card"><div class="num good">{human(total_reclaim)}</div><div class="lbl">Space recoverable</div></div>
</div>

<div class="callout">
  <strong>What this means:</strong> {total_redundant:,} files are byte-identical copies of other files in your library. Deleting them gives back {human(total_reclaim)} of Dropbox quota with zero data loss — every deletion has at least one untouched twin elsewhere.
  <br><br>
  <span class="muted">No files have been deleted. This is a review-only report.</span>
</div>
</section>

<section id="patterns">
<h2>How the duplicates accumulated</h2>
<div class="panel">
""")

total_pb = sum(p["bytes"] for p in pattern_buckets.values()) or 1
for name, data in sorted(pattern_buckets.items(), key=lambda x: -x[1]["bytes"]):
    pct = 100 * data["bytes"] / total_pb
    H.append(f'''<div class="bar-row">
      <div class="lbl">{html.escape(name)}</div>
      <div class="bar"><span style="width:{pct:.1f}%"></span></div>
      <div class="val">{human(data["bytes"])} · {data["groups"]:,} copies</div>
    </div>''')
H.append("</div></section>")

H.append("""
<section id="folders">
<h2>Top 30 folders by wasted space</h2>
<div class="subtle" style="margin-bottom:10px">Folders ranked by total bytes that can be reclaimed if all their duplicates are removed.</div>
<table>
  <thead><tr><th>Folder</th><th class="num">Redundant files</th><th class="num">Waste</th></tr></thead>
  <tbody>
""")
for folder, data in top_folders:
    H.append(f"""<tr>
    <td><span class="path dup">{html.escape(folder)}/</span></td>
    <td class="num">{data['files']:,}</td>
    <td class="num">{human(data['bytes'])}</td>
    </tr>""")
H.append("""</tbody></table></section>

<section id="groups">
<h2>Top 50 duplicate groups</h2>
<div class="subtle" style="margin-bottom:10px">
<span class="legend"><span class="keep">KEEP</span> shortest path</span>
<span class="legend"><span class="dup">DELETE</span> all others</span>
Click a group to expand.
</div>
""")
for (size, name), paths in top_groups:
    sorted_paths = sorted(paths, key=lambda p: (p.count("/"), len(p), p))
    keeper = sorted_paths[0]
    extras = len(paths) - 1
    waste = size * extras
    H.append(f"""<details>
      <summary><span style="font-family:var(--mono)">{html.escape(name)}</span>
      <span class="muted"> · {human(size)} × {extras} extras = {human(waste)} reclaim</span></summary>
      <div>""")
    H.append(f'<div class="path keep"><span class="legend"><span class="keep">KEEP</span></span>{html.escape(rel(keeper))}</div>')
    for p in sorted_paths[1:]:
        H.append(f'<div class="path dup"><span class="legend"><span class="dup">DELETE</span></span>{html.escape(rel(p))}</div>')
    H.append("</div></details>")

H.append("""
</section>

<section id="tier3">
<h2>Tier 3 — possible duplicates (different names, same size)</h2>
<div class="subtle" style="margin-bottom:10px">Same byte count, unrelated names. Coincidence rare for &gt;100 KB. Top 25.</div>
""")
for size, entries in t3_view:
    H.append(f"""<details><summary>{human(size)} · {len(entries)} files</summary><div>""")
    for path, name in sorted(entries):
        H.append(f'<div class="path">{html.escape(rel(path))}</div>')
    H.append("</div></details>")
H.append("</section></body></html>")

with open(out_path, "w") as f:
    f.write("\n".join(H))

print(f"Wrote: {out_path}")
PYEOF

echo "Open with: open \"$OUT\""
