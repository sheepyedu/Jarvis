# Tencent Meeting

Use Tencent Meeting recordings saved on this Mac to review meeting times and durations. Choose a folder dedicated to meeting recordings so other videos are kept separate.

## What to do

1. In Tencent Meeting, open Settings and look for local recording under Recording and review. Note the save location or open its folder. For a recent recording, wait for conversion to finish.

2. In Finder, find a recent MP4 in that folder and play a few seconds. Connect the external drive first if you use one.

3. In MemoraX Work, open Connectors → Tencent Meeting. Check the folder and count. MemoraX Work looks in `~/Documents/TencentMeeting` by default. If correct, click Connect and sync, review the prompt and click Sync.

4. In MemoraX Work, for a different location, choose Set up → Change folder. Select the recording folder, click Sync this folder, review the path and click Confirm. MemoraX Work remembers a successful selection.

![Check the recording folder](../../GuideImages/tencent-meeting/directory.png)

5. In MemoraX Work, click Sync now for future updates. To switch back, open Set up, click Use default, then Sync this folder.

## Permissions

1. In the macOS prompt, check that MemoraX Work is asking to read the folder you selected and click Allow.

2. In System Settings, if you previously denied access to Documents, open Privacy & Security → Files & Folders, expand MemoraX Work and enable Documents Folder. Return to the card and try again.

3. In MemoraX Work, if you previously linked Calendar or App Usage, sync those cards first. Changing the recording folder preserves those choices.

## Access and limits

MemoraX Work checks MP4 files in the selected folder and its subfolders. Recording duration can differ from time attended. Use an attendance report to verify participation.

## Verification

In MemoraX Work, click Done to return to the list and reopen the source. Its Last successful sync should now show the time of your test.

In MemoraX Work, if the count is zero, check that conversion to MP4 has finished and click the refresh icon beside the folder.

In MemoraX Work, scheduled sync defaults to every 20 minutes. Click the interval on the card to change it, or choose On demand to refresh manually. Existing settings are kept.
