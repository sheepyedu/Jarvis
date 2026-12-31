# Remote Codex · Agent

- id · `codex-remote`
- cwd · `~`
- Source reference (optional) · `jarvis_connectors/codex_remote/ONBOARDING.md`
- Data · Incrementally fetch plain-text remote Codex conversations over SSH and store pointer-only file references.

## What to do

1. In MemoraX Work, open Settings → Remote Servers, import an SSH alias or add a host, verify its fingerprint and enable Sync remote Codex.

2. In MemoraX Work, open Connectors → Remote Codex, select the server and confirm its Codex data directory (default `~/.codex`, or a custom path such as `/data/dev/codex-profile`).

3. In MemoraX Work, click Probe folder to verify the resolved directory and readable session count, then click Sync now. When the local privacy filter is enabled, content is filtered before storage.

4. In MemoraX Work, return to Home and search remote discussions by project, date or topic. Fetch referenced remote files only when you explicitly request them.

## CLI notes

Each remote server requires verified noninteractive SSH access plus Python 3 and SQLite. Read-only history sync does not require a remote daemon or copying remote credentials.

## Permissions

Requires user-approved SSH host access and read permission on the chosen remote Codex data directory. When the local privacy filter is active, batches are filtered before commit and never bypass protection.

## Procedure

Use the installed MemoraX Work app directly. Replace uppercase placeholders with confirmed server IDs and paths.

```sh
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli codex-remote probe --server-id SERVER_ID
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli codex-remote sync-all
```

## Verification

```sh
"$HOME/Applications/MemoraX Work.app/Contents/MacOS/MemoraX Work" --connector --cli codex-remote status --server-id SERVER_ID
```

Check the resolved remote path, latest sync timestamp, and synced thread/message counts. Offline hosts keep prior local cache intact.

## Recovery and handoff

1. Stop immediately on host fingerprint change or unreadable directory while preserving existing cache.

2. Keep syncing paused when the local privacy filter is offline or times out; never write unfiltered text.

3. Never log secrets, private paths, or raw conversation text.
