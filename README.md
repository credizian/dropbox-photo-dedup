# dropbox-photo-dedup

![Dropbox photo dedup](./social-card.png)

Find and remove duplicate photos in Dropbox **without downloading them**.

Designed for the modern macOS File Provider architecture where Dropbox files are online-only placeholders. Computes duplicates from metadata alone (no bandwidth), generates a reviewable HTML report, and deletes via Dropbox's HTTP API (no local materialization, no Trash overhead).

## Why this exists

If you have years of photos in Dropbox with multiple organizational schemes (event folders, "to post" curated subsets, old phone backup dumps, accidental nesting), you likely have thousands of duplicates eating Dropbox storage.

The obvious tools don't work well:

- **`fdupes` / `rdfind`** — require reading file contents. With online-only Dropbox placeholders, that means downloading every file. For a 100+ GB photo library, that's untenable.
- **Finder "Move to Trash"** — works one file at a time and is bottlenecked by Dropbox's File Provider extension to ~1 file/sec. 5,000 files = 90 minutes minimum, with no visibility into progress.
- **macOS bulk `mv` to ~/.Trash/** — blocked by TCC; the kernel refuses moves out of `~/Library/CloudStorage/`.

This project bypasses all of that:

1. **Size + filename matching** finds exact duplicates without ever reading file contents.
2. **Smart keeper selection** picks the canonical copy automatically (prefers date-prefixed event folders, deprioritizes "to post" / "Extras" / deeply-nested folders).
3. **HTML report** lets you sanity-check every group before any deletion.
4. **Dropbox HTTP API** deletes 1,000 files per call directly in the cloud — bypasses local filesystem entirely.

## Quick start

```bash
# 1. Scan for duplicates (no downloads, ~1 sec for 30k files)
./scripts/find-dupes.sh

# 2. Generate the HTML report
./scripts/render-html.sh
open ~/Desktop/dropbox-pictures-dupes.html

# 3. Build a deletion plan (still no deletion happens)
./scripts/plan-deletion.sh

# 4. Generate a Dropbox API token (one-time, see below)
echo "YOUR_TOKEN_HERE" > .dropbox-token
chmod 600 .dropbox-token

# 5. Execute the plan via Dropbox API (~30 sec for 5,000 deletes)
./scripts/delete-via-api.py
```

## Configuration

Set these environment variables (or use the defaults):

| Variable | Default | Purpose |
|---|---|---|
| `PHOTOS_DIR` | `~/Library/CloudStorage/Dropbox/Pictures` | Source folder to scan |
| `OUTPUT_DIR` | `~/Desktop` | Where to write report files |
| `DROPBOX_TOKEN_FILE` | `./.dropbox-token` | Where the API token lives |
| `DROPBOX_ROOT` | `~/Library/CloudStorage/Dropbox` | Used to convert local → cloud paths |

## Getting a Dropbox API token

1. Visit https://www.dropbox.com/developers/apps and click **Create app**.
2. Choose **Scoped access** → **Full Dropbox** → name it anything.
3. On the new app's page, **Permissions** tab — enable `files.metadata.read` and `files.content.write`. Click Submit.
4. **Settings** tab → scroll to **OAuth 2** section → under "Generated access token", click **Generate**.
5. Copy the token, paste into `.dropbox-token`, `chmod 600 .dropbox-token`.
6. After you're done deleting, **revoke** the token from the same page (delete the app or invalidate the token).

The token gives full read/write to your Dropbox — treat it like a password.

## Heuristic — which copy gets kept

When duplicates exist in multiple locations, the script picks the keeper using this score:

| Signal | Score adjustment |
|---|---|
| Path contains `to post` (case-insensitive) | −1000 |
| Path contains `Extras` or `# Extras` | −200 |
| Filename has `(1)` / `copy` suffix | −50 |
| Folder starts with a date prefix (e.g. `2018.04.08_`) | +50 |
| Path contains 2+ date-prefixed folder segments (accidental nesting) | −200 per extra |
| Each additional path segment | −10 |

Highest score wins. For your dataset, this means top-level `YYYY.MM.DD_event/` folders are kept and curated/dumped copies are deleted.

You can override by editing `scripts/plan-deletion.sh`.

## Confidence tiers

Files are grouped into three confidence tiers:

| Tier | Signal | Action |
|---|---|---|
| **1** | Same byte size + same exact filename | Auto-delete duplicates (high confidence) |
| **2** | Same size + filename modulo "(1)" / "copy" suffix | Auto-delete duplicates |
| **3** | Same size, different filenames | **Reported, NOT deleted** — too prone to coincidence (especially for small files where byte-size collisions are routine) |

## Safety

- No file is touched until you run `delete-via-api.py`. The first three scripts are read-only.
- Dropbox API deletions land in the account's "Deleted files" archive — recoverable for 30 days via the Dropbox web UI (`Files → Deleted files → Restore`).
- The plan file (`/tmp/dropbox-dedup-plan.tsv`) lists every file that will be deleted with its size. Inspect it freely before running step 5.

## Why not just hash everything

Modern Dropbox uses macOS's File Provider API. Files appear in the filesystem but the actual data lives in the cloud — locally each file is a 0-byte placeholder until something reads it. Hashing forces materialization (download). For a 100+ GB library you'd:

- Download the entire library (could exceed your disk).
- Eat hours of bandwidth.
- Trigger Dropbox API rate limits.

Size + name catches the duplicates you actually have (folder copies, phone backup dumps, "to post" curated subsets) without paying that cost.

For perceptual duplicates (resized/recompressed copies with different bytes), you'd need to download and run perceptual hashing — out of scope here.

## Limitations

- Won't catch resized or recompressed copies (different file sizes).
- Won't catch files renamed beyond the normalization regex (only handles `(1)` / `copy` suffixes).
- Assumes one Dropbox account at the default path. Multi-account setups need a manual prefix override via `DROPBOX_ROOT`.
- Tested on macOS 26 (Tahoe). Older versions probably work but unverified.

## License

MIT — see `LICENSE`.
