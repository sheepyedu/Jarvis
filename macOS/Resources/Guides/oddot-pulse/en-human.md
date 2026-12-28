# Oddot Pulse

Oddot Pulse is the standalone Apple Watch speech-filtered recorder and to-do companion. On the watch it separates human conversation from ambient noise, drops pure noise automatically, syncs complete time-named dialogue clips over iCloud Drive, and syncs to-dos both ways with Oddot on Mac.

## What to do

1. In Oddot Pulse on Apple Watch, check that your Apple Watch and Mac share the same Apple Account with iCloud Drive enabled, then open Oddot Pulse and allow microphone access.

2. In System Settings, select your Apple Account → iCloud → Drive and enable Sync this Mac so macOS syncs the Oddot Pulse iCloud container.

3. In Finder, open iCloud Drive → Oddot Pulse → Recordings and verify that time-named speech clips appear after a conversation.

4. In Oddot, check Codex sign-in as described below, then open Connectors → Oddot Pulse. Review the detected iCloud folder, clip count, and 2-way to-do sync status.

![Review Oddot Pulse iCloud folder and to-do sync](../../GuideImages/oddot-pulse/recordings.png)

5. In Oddot, click Connect recordings once the folder looks right, then choose Connect and listen; click Sync to-dos now to push your latest non-private to-dos to the watch.

6. In Oddot, click Transcripts to inspect timeline-accurate dialogue logs, or Originals to audition the kept speech clips.

## Permissions

1. In Oddot, open Settings → Agent setup and confirm Codex is signed in with Astra 6.3 audio access.

2. In the macOS file access prompt, review the Oddot Pulse iCloud folder requested by Oddot and click Allow. Audio upload and memory access are confirmed separately.

3. In Oddot, confirm permission to process these recordings. Watch to-do sync excludes private to-dos by default and can be toggled in Connectors → Oddot Pulse or Settings → General.

## Access and limits

Reads only the Oddot Pulse iCloud Drive container (Recordings speech clips and Todos snapshots). On-watch noise filtering trims ambient noise before upload. Turning off Use in Oddot stops new processing while preserving local originals, transcripts and memories.

## Verification

Check processed clips, on-watch noise savings, and to-do sync status on the card; if a clip is still uploading from the watch, click Sync now shortly after.

In Oddot, scheduled sync defaults to every 20 minutes. Click the interval on the card to change it, or choose On demand to refresh manually. Existing settings are kept.
