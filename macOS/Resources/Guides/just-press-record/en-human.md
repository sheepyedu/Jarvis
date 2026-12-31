# Just Press Record

MemoraX Work sends clips from the selected folder to Astra 6.3 to create timestamped transcripts. With full memory access, the recording service can look up names and projects and add or update memories independently.

## What to do

1. In Just Press Record on your recording device, open settings and choose iCloud Drive for recordings. If you previously stored recordings locally, check that the files you want are in iCloud too.

2. In System Settings, select your Apple Account → iCloud → Drive and enable Sync this Mac. Check that your recording device and Mac use the same Apple Account.

3. In Finder, open iCloud Drive → Just Press Record. Control-click a file with a cloud icon and choose Download Now. Wait for the download, then play a sample.

4. In MemoraX Work, check the Codex account as described below, then open Connectors → Just Press Record. Review the detected folder and file count.

![Review the iCloud folder and file count](../../GuideImages/just-press-record/recordings.png)

5. In MemoraX Work, if the default location is right, click Connect recordings. To process only a few files, first copy them into a separate folder in Finder, then click Change folder and choose it.

6. In MemoraX Work, review the folder and permissions in Allow Astra 6.3 to process audio. Enable Let recordings read and update all memories, then choose Connect and listen. This works before First Dreaming. With memory access off, choose Connect and wait if First Dreaming has not begun. Keep MemoraX Work open.

7. In MemoraX Work, click Transcripts to read the timestamped text. Click Originals to compare it with the recording.

## Permissions

1. In MemoraX Work, open Settings → Agent setup to check Codex sign-in. If needed, open the Codex sign-in page and authenticate with an account that has Astra 6.3 audio access.

2. In the macOS file access prompt, review the folder requested by MemoraX Work and click Allow. The app asks separately for consent to send recordings.

3. In MemoraX Work, confirm you have permission to process the recordings. Codex sends clips, preceding text and authorized memory excerpts to the model. Usage may apply. Full access includes private and frozen memories. Older spelling permissions never expand automatically.

## Access and limits

Existing and new files in the selected folder and its date subfolders are included. Changes are checked against the saved transcript. Turn off memory access to revoke it. Turn off Use in MemoraX Work to stop sending new clips. Local originals, transcripts and saved memories remain.

## Verification

Check processed files, transcripts and memory changes. A clip may have no new facts. For incomplete audio, check the file in Finder, then click Sync now.

In MemoraX Work, scheduled sync defaults to every 20 minutes. Click the interval on the card to change it, or choose On demand to refresh manually. Existing settings are kept.
