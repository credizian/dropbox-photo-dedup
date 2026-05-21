#!/bin/bash
# Build a deletion plan for Tier 1 + Tier 2 duplicates using priority-based keeper selection.
# Read-only: writes the plan to /tmp/dropbox-dedup-plan.tsv, deletes nothing.
#
# Keeper priority (highest score wins):
#   +50  folder starts with a date prefix (e.g., 2018.04.08_...)
#   -10  per path segment (shorter paths preferred)
#   -1000 path contains "to post"
#   -200 path contains "Extras" or "# Extras"
#   -50  filename has " (1)" / " copy" suffix
#   -200 per extra date-prefixed folder segment (penalizes accidental nesting)
#
# Tier 3 is intentionally excluded — same size + different names is coincidence,
# not a reliable duplicate signal.

set -e

PHOTOS_DIR="${PHOTOS_DIR:-$HOME/Library/CloudStorage/Dropbox/Pictures}"
MANIFEST="/tmp/dropbox-pics-manifest.tsv"
PLAN="/tmp/dropbox-dedup-plan.tsv"

if [ ! -s "$MANIFEST" ]; then
  echo "Regenerating manifest..."
  find "$PHOTOS_DIR" -type f \( \
    -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.png' -o \
    -iname '*.heic' -o -iname '*.gif' -o -iname '*.tiff' -o \
    -iname '*.tif'  -o -iname '*.webp' -o -iname '*.bmp'  -o \
    -iname '*.cr2'  -o -iname '*.nef'  -o -iname '*.dng'  -o \
    -iname '*.raw'  -o -iname '*.arw' \
  \) -print0 2>/dev/null | xargs -0 stat -f '%z	%N' 2>/dev/null > "$MANIFEST"
fi

python3 - "$MANIFEST" "$PLAN" "$PHOTOS_DIR" << 'PYEOF'
import sys, os, re
from collections import defaultdict

manifest, plan, base = sys.argv[1], sys.argv[2], sys.argv[3]

NORM_RE = re.compile(r"(?:\s*\(\d+\)|\s*-\s*copy(?:\s*\d+)?|\s*copy(?:\s*\d+)?)(?=\.[^.]+$)", re.IGNORECASE)
def normalize(n): return NORM_RE.sub("", n).strip()

DATE_PREFIX_RE = re.compile(r"""
    ^(?:
        (?:19|20)\d{2}[.\-_]\d{1,2}[.\-_]\d{1,2}
      | \d{2}[.\-_]\d{2}[.\-_]\d{2,4}
    )
""", re.VERBOSE)

TO_POST_RE = re.compile(r"to\s*post", re.IGNORECASE)
EXTRAS_RE  = re.compile(r"(^|/)\s*#?\s*extras?\s*(/|$)", re.IGNORECASE)
COPY_SUFFIX_RE = re.compile(r"(\s*\(\d+\)|\s+copy(\s*\d+)?)(?=\.[^.]+$)", re.IGNORECASE)

def score_path(rel):
    score = 0
    segments = rel.split("/")
    folder_segments = segments[:-1]
    filename = segments[-1]
    if TO_POST_RE.search(rel): score -= 1000
    if EXTRAS_RE.search(rel):  score -= 200
    if COPY_SUFFIX_RE.search(filename): score -= 50
    date_segments = [s for s in folder_segments if DATE_PREFIX_RE.match(s)]
    if folder_segments and DATE_PREFIX_RE.match(folder_segments[0]): score += 50
    if len(date_segments) > 1: score -= 200 * (len(date_segments) - 1)
    score -= 10 * len(segments)
    return score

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
for path, size, name in files:
    by_size_name[(size, name)].append((path, size))
    by_size_normname[(size, normalize(name))].append((path, size))

tier1 = {k: v for k, v in by_size_name.items() if len(v) > 1}
tier2 = {}
for (size, nname), entries in by_size_normname.items():
    if len(entries) <= 1: continue
    if len({os.path.basename(p) for p, _ in entries}) == 1: continue
    tier2[(size, nname)] = entries

def rel(p): return p[len(base) + 1:] if p.startswith(base + "/") else p

written = set()
keep_rows, delete_rows = [], []

def write_group(entries, label):
    sorted_entries = sorted(entries, key=lambda x: (-score_path(rel(x[0])), x[0]))
    keeper_path, keeper_size = sorted_entries[0]
    if keeper_path in written: return
    written.add(keeper_path)
    keep_rows.append((keeper_size, keeper_path, label))
    for path, size in sorted_entries[1:]:
        if path in written: continue
        written.add(path)
        delete_rows.append((size, path, label))

for g in tier1.values(): write_group(g, "T1")
for g in tier2.values(): write_group(g, "T2")

t1_del_n = sum(1 for _, _, t in delete_rows if t == "T1")
t2_del_n = sum(1 for _, _, t in delete_rows if t == "T2")
total_bytes = sum(s for s, _, _ in delete_rows)

with open(plan, "w") as f:
    for size, path, label in keep_rows:
        f.write(f"KEEP\t{label}\t{size}\t{path}\n")
    for size, path, label in delete_rows:
        f.write(f"DELETE\t{label}\t{size}\t{path}\n")

print(f"Tier 1 — delete: {t1_del_n:,} files")
print(f"Tier 2 — delete: {t2_del_n:,} files")
print(f"Tier 3 — SKIPPED (coincidence territory)")
print(f"Total to delete: {len(delete_rows):,}  ({total_bytes / 1024**3:.2f} GB)")
print(f"Plan: {plan}")
PYEOF
