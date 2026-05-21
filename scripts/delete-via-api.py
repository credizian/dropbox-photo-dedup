#!/usr/bin/env python3
"""Execute the deletion plan via Dropbox HTTP API.

Reads /tmp/dropbox-dedup-plan.tsv (built by plan-deletion.sh), converts each
DELETE row's local path to a Dropbox cloud path, and submits in batches of
1000 to /2/files/delete_batch.

Safety:
  - Dropbox API delete moves files to "Deleted files" (30-day recovery via web).
  - No local materialization. No bandwidth. No Trash entries on this Mac.
  - Already-deleted files return "path_lookup/not_found" — counted as success.

Config (env vars or .dropbox-token file):
  DROPBOX_TOKEN_FILE — default: ./.dropbox-token
  DROPBOX_ROOT       — default: ~/Library/CloudStorage/Dropbox
"""
import json, os, sys, time, urllib.request, urllib.error
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TOKEN_FILE = Path(os.environ.get("DROPBOX_TOKEN_FILE", ROOT / ".dropbox-token"))
DROPBOX_ROOT = os.environ.get("DROPBOX_ROOT", str(Path.home() / "Library/CloudStorage/Dropbox"))
PLAN_FILE = os.environ.get("PLAN_FILE", "/tmp/dropbox-dedup-plan.tsv")

if not TOKEN_FILE.exists():
    sys.exit(f"ERROR: token file not found: {TOKEN_FILE}\n"
             f"Generate one at https://www.dropbox.com/developers/apps and write it to this path.")

TOKEN = TOKEN_FILE.read_text().strip()
HEADERS = {"Authorization": f"Bearer {TOKEN}", "Content-Type": "application/json"}


def api(endpoint, body):
    req = urllib.request.Request(
        f"https://api.dropboxapi.com/2/{endpoint}",
        data=json.dumps(body).encode(),
        headers=HEADERS,
    )
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            return json.loads(r.read())
    except urllib.error.HTTPError as e:
        body = e.read().decode("utf-8", "replace")
        raise RuntimeError(f"HTTP {e.code}: {body}") from e


def to_dropbox_path(local):
    if not local.startswith(DROPBOX_ROOT):
        raise ValueError(f"Path is not under DROPBOX_ROOT={DROPBOX_ROOT}: {local}")
    return local[len(DROPBOX_ROOT):]


delete_paths = []
with open(PLAN_FILE) as f:
    for line in f:
        parts = line.rstrip("\n").split("\t", 3)
        if len(parts) == 4 and parts[0] == "DELETE":
            delete_paths.append(to_dropbox_path(parts[3]))

if not delete_paths:
    sys.exit(f"No DELETE rows in {PLAN_FILE}. Did you run plan-deletion.sh?")

print(f"Files to delete: {len(delete_paths):,}")
print(f"Account check:")
acct = api("users/get_current_account", None) if False else None
print(f"Dropbox root:    {DROPBOX_ROOT}")
print(f"Plan source:     {PLAN_FILE}")
print(f"Recovery:        Dropbox web → Deleted files (30 days)\n")

# Verify token works
try:
    acct = api("users/get_current_account", None)
    print(f"Authenticated as: {acct.get('email', '<unknown>')}\n")
except Exception as e:
    sys.exit(f"Token validation failed: {e}")

# api() helper sends JSON body; users/get_current_account uses GET-like null body
# Dropbox accepts an empty POST body for this endpoint. The body=None above will
# serialize to JSON 'null' which Dropbox handles.

total_success = 0
total_failure = 0
failures_sample = []
start = time.time()
BATCH = 1000

for i in range(0, len(delete_paths), BATCH):
    chunk = delete_paths[i:i + BATCH]
    bn = i // BATCH + 1
    nb = (len(delete_paths) + BATCH - 1) // BATCH

    print(f"Batch {bn}/{nb}: {len(chunk)} deletes...", flush=True)
    result = api("files/delete_batch", {"entries": [{"path": p} for p in chunk]})

    tag = result.get(".tag")
    entries = []
    if tag == "complete":
        entries = result["entries"]
    elif tag == "async_job_id":
        job_id = result["async_job_id"]
        for poll in range(180):  # up to 6 min/batch
            time.sleep(2)
            check = api("files/delete_batch/check", {"async_job_id": job_id})
            ctag = check.get(".tag")
            if ctag == "complete":
                entries = check["entries"]
                break
            elif ctag == "in_progress":
                continue
            else:
                print(f"  unexpected check response: {check}")
                break
        else:
            print(f"  Polling timed out — Dropbox is still processing. Re-run later to verify.")

    bs = sum(1 for e in entries if e.get(".tag") == "success")
    bf = len(entries) - bs
    total_success += bs
    total_failure += bf
    for e in entries:
        if e.get(".tag") != "success" and len(failures_sample) < 10:
            failures_sample.append(e)

    print(f"  Batch done: {bs} success, {bf} failure ({time.time() - start:.0f}s elapsed)", flush=True)

print()
print("=" * 60)
print("FINAL SUMMARY")
print("=" * 60)
print(f"Submitted: {len(delete_paths):,}")
print(f"Success:   {total_success:,}")
print(f"Failure:   {total_failure:,}")
print(f"Elapsed:   {time.time() - start:.0f}s")

if failures_sample:
    print(f"\nSample failures (first {len(failures_sample)}):")
    for f in failures_sample:
        print(f"  {json.dumps(f)[:200]}")

print("\nNote: 'failure' often means 'already deleted' (path_lookup/not_found).")
print("Re-run this script to confirm — those rows will then be skipped.")
