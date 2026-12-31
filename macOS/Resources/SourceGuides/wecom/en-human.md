# WeCom

Use WeCom on your phone to authorize a bot for selected work data. Your organization must allow bots and the features you select. An admin session in Chrome does not grant this permission.

## Connect

![WeCom](../../GuideImages/wecom/en.svg)

1. Click “Scan with WeCom” and scan within five minutes. Check the organization, bot and permissions on your phone before confirming. No password, verification code or browser cookie is needed.

2. Choose a scope that contains records. Only To-dos is selected initially. Ask your administrator for access or deselect any unavailable scopes.

3. Click “Connect and sync”. Check the time and count, then expand “Recent local records”. An empty result verifies access but adds no memories.

## Data included

- To-dos created in the last 30 calendar days, both open and completed.
- Calendar items and scheduled meetings covering the previous 21 days, today and the next seven days. A scheduled meeting does not prove attendance. No media or transcripts are downloaded.
- Document index for files visited within 30 days. Includes titles, types, modification times and available links. File contents stay in WeCom.
- Bot sessions include recent conversation names and last activity times. No employee chat text is read or sent.

## Privacy and removal

MemoraX Work uses read operations only. The bundled official client reports calling process names to WeCom. Its credentials are encrypted locally in a dedicated directory with a local key fallback. Protect access to your Mac account.

Sync runs every 20 minutes by default while MemoraX Work is running. A successful sync replaces the snapshot with your selected scope. With “Use in MemoraX Work” on, selected records can inform search, Dreaming and reviews, and may be shared with your chosen model.

If changing scope fails, sync still uses the last successful selection. Turn off “Use in MemoraX Work” to pause.

Before scanning again, including after authorization expires or when switching bots or organizations, click “Disconnect” to remove local authorization files and the snapshot. Revoke the bot separately in WeCom. Existing memories are managed separately.
