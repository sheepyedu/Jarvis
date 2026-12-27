# Remote Codex

Incrementally sync plain-text Codex conversations from remote SSH servers while keeping attachments and large files as remote references for offline search and reviews.

## What to do

1. In Jarvis, open Settings → Remote Servers, import an SSH alias or add a host, verify its fingerprint, set CODEX_HOME, enable Allow SSH connections to this host and save.

2. In Jarvis, open Connectors → Remote Codex, find the server and confirm its Codex data directory (default `~/.codex`, or a custom path such as `/data/dev/codex-profile`).

3. In Jarvis, click Probe next to the host to enable this source and check the directory, then click Sync. When the local privacy filter is enabled, content is filtered before storage.

4. In Jarvis, return to Home and search remote discussions by project, date or topic. Fetch referenced remote files only when you explicitly request them.

## Permissions

1. On the remote server, ensure your SSH account supports noninteractive sign-in, can read the selected Codex directory, and has Python 3 and SQLite installed.

2. In Jarvis, remote history sync never uploads Mac credentials, keys or local memory. To run tasks on the server, switch the host separately in Work.

## Access and limits

Syncs visible user and assistant text incrementally and stores remote file references without downloading large files, images or credentials automatically. Local cache remains readable when the server is offline.

## Verification

In Jarvis, click Done to return to the list and reopen the source. Its Last successful sync should now show the time of your test.

In Jarvis, previous synced records stay intact if the server goes offline or the path changes. Verify network, SSH alias and remote path, then click Sync now.

In Jarvis, scheduled sync defaults to every 20 minutes. Click the interval on the card to change it, or choose On demand to refresh manually. Existing settings are kept.
