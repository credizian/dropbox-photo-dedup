#!/bin/bash
# Scan a Dropbox photo folder for duplicate images (no downloads).
#
# Bash walks the tree (needs macOS Full Disk Access for ~/Library/CloudStorage/)
# and writes a manifest. Python (via stdin) groups by size + name.
#
# Output:
#   /tmp/dropbox-pics-manifest.tsv  — full file listing
#   $OUTPUT_DIR/dropbox-pictures-dupes.txt — human-readable report
#
# Configuration (env vars, all optional):
#   PHOTOS_DIR  default: ~/Library/CloudStorage/Dropbox/Pictures
#   OUTPUT_DIR  default: ~/Desktop

set -e

PHOTOS_DIR="${PHOTOS_DIR:-$HOME/Library/CloudStorage/Dropbox/Pictures}"
OUTPUT_DIR="${OUTPUT_DIR:-$HOME/Desktop}"
MANIFEST="/tmp/dropbox-pics-manifest.tsv"
REPORT="$OUTPUT_DIR/dropbox-pictures-dupes.txt"

if [ ! -d "$PHOTOS_DIR" ]; then
  echo "ERROR: PHOTOS_DIR not found: $PHOTOS_DIR" >&2
  exit 1
fi

mkdir -p "$OUTPUT_DIR"

echo "Step 1/2: Walking $PHOTOS_DIR..."
START=$(date +%s)

find "$PHOTOS_DIR" -type f \( \
    -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.png' -o \
    -iname '*.heic' -o -iname '*.gif' -o -iname '*.tiff' -o \
    -iname '*.tif'  -o -iname '*.webp' -o -iname '*.bmp'  -o \
    -iname '*.cr2'  -o -iname '*.nef'  -o -iname '*.dng'  -o \
    -iname '*.raw'  -o -iname '*.arw' \
\) -print0 2>/dev/null \
| xargs -0 stat -f '%z	%N' 2>/dev/null > "$MANIFEST"

COUNT=$(wc -l < "$MANIFEST" | tr -d ' ')
echo "Found $COUNT images. Walk took $(($(date +%s) - START))s"

if [ "$COUNT" = "0" ]; then
  echo "ERROR: no images found. macOS may be blocking access to $PHOTOS_DIR." >&2
  echo "Grant Full Disk Access to your terminal app:" >&2
  echo "  System Settings → Privacy & Security → Full Disk Access" >&2
  exit 2
fi

echo "Step 2/2: Analyzing duplicates..."

python3 - "$MANIFEST" "$REPORT" "$PHOTOS_DIR" << 'PYEOF'
import sys, os, re
from collections import defaultdict

manifest_path, out_path, base = sys.argv[1], sys.argv[2], sys.argv[3]
NORMALIZE_RE = re.compile(
    r"(?:\s*\(\d+\)|\s*-\s*copy(?:\s*\d+)?|\s*copy(?:\s*\d+)?)(?=\.[^.]+$)",
    re.IGNORECASE,
)

def normalize(name): return NORMALIZE_RE.sub("", name).strip()
def human(n):
    for u in ("B", "KB", "MB", "GB", "TB"):
        if n < 1024: return f"{n:.1f} {u}"
        n /= 1024
    return f"{n:.1f} PB"

files = []
with open(manifest_path) as f:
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

def sum_redundant(groups, get_size):
    return sum(get_size(k, paths) * (len(paths) - 1) for k, paths in groups.items())

t1r = sum_redundant(tier1, lambda k, _: k[0])
t2r = sum_redundant(tier2, lambda k, _: k[0])
t3r = sum_redundant(tier3, lambda k, _: k)

def rel(p): return p[len(base) + 1:] if p.startswith(base + "/") else p

with open(out_path, "w") as o:
    o.write(f"Dropbox Pictures duplicate scan\n================================\n")
    o.write(f"Base:        {base}\n")
    o.write(f"Total files: {len(files):,}\n\n")
    o.write(f"Tier 1 (same size + same exact name): {len(tier1):,} groups, "
            f"{sum(len(v) for v in tier1.values()) - len(tier1):,} extra copies, "
            f"reclaimable: {human(t1r)}\n")
    o.write(f"Tier 2 (same size + normalized name): {len(tier2):,} groups, "
            f"{sum(len(v) for v in tier2.values()) - len(tier2):,} extra copies, "
            f"reclaimable: {human(t2r)}\n")
    o.write(f"Tier 3 (same size, different names):  {len(tier3):,} groups, "
            f"{sum(len(v) for v in tier3.values()) - len(tier3):,} extra copies, "
            f"reclaimable: {human(t3r)}\n")
    o.write(f"\nTotal potentially reclaimable: {human(t1r + t2r + t3r)}\n\n")

    o.write("=" * 80 + "\nTIER 1 — Same size + same exact filename (HIGH CONFIDENCE)\n" + "=" * 80 + "\n\n")
    for (size, name), paths in sorted(tier1.items(), key=lambda x: -x[0][0] * (len(x[1]) - 1)):
        o.write(f"[{human(size)}] {name}  ({len(paths)} copies)\n")
        for p in sorted(paths): o.write(f"  {rel(p)}\n")
        o.write("\n")

    o.write("=" * 80 + "\nTIER 2 — Same size + normalized name (renamed copies)\n" + "=" * 80 + "\n\n")
    for (size, nname), paths in sorted(tier2.items(), key=lambda x: -x[0][0] * (len(x[1]) - 1)):
        names = sorted({os.path.basename(p) for p in paths})
        o.write(f"[{human(size)}] base={nname}  ({len(paths)} files, variants: {', '.join(names)})\n")
        for p in sorted(paths): o.write(f"  {rel(p)}\n")
        o.write("\n")

    o.write("=" * 80 + "\nTIER 3 — Same exact size, different filenames (POSSIBLE)\n" + "=" * 80 + "\n")
    o.write("Same byte count, unrelated names. Coincidence rare for >100KB. Review before deleting.\n\n")
    for size, entries in sorted(tier3.items(), key=lambda x: -x[0] * (len(x[1]) - 1)):
        o.write(f"[{human(size)}]  ({len(entries)} files)\n")
        for path, name in sorted(entries): o.write(f"  {name}  <-  {rel(path)}\n")
        o.write("\n")

print(f"Tier 1: {len(tier1)} groups → reclaim ~{human(t1r)}")
print(f"Tier 2: {len(tier2)} groups → reclaim ~{human(t2r)}")
print(f"Tier 3: {len(tier3)} groups → reclaim ~{human(t3r)}")
print(f"Report: {out_path}")
PYEOF

echo "Done. Total: $(($(date +%s) - START))s"
