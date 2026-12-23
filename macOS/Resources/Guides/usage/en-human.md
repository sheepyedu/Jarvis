# App Usage

Review which apps were in front on this Mac during the last seven calendar days. This can help reconstruct an afternoon, though an app can stay in front while you’re away.

## What to do

1. In Jarvis, open Connectors → App Usage. These records come from macOS. Follow the Full Disk Access steps below first.

2. In Jarvis, reopen App Usage and check the sync interval. Choose a day within the last seven days to review.

![Check the sync interval](../../GuideImages/usage/sync.png)

3. In Jarvis, click Sync now. Check what Jarvis will read and the period covered, then click Sync and wait for the time on the card to update.

![Confirm the seven-day range](../../GuideImages/usage/confirm.png)

4. In Jarvis, open Review → Activity by hour → Sources. Select App sessions in Review sources and click Done. Check when you brought an app to the foreground.

![Show app activity in the review](../../GuideImages/usage/review.png)

## Permissions

1. In Jarvis, return to Connectors and open Sync & permissions at the top right. Click Full Disk Access. This grants access to protected files across your Mac, so check that you trust the installed copy of Jarvis.

2. In System Settings, choose Privacy & Security → Full Disk Access and turn on Jarvis. If it’s missing, click +, press ⇧⌘G, enter `~/Applications/Jarvis.app` and press Return. If you installed it in the main Applications folder, select that copy instead.

3. In System Settings, confirm with Touch ID or your Mac login password. If asked to restart Jarvis, save any drafts and choose Quit & Reopen.

4. In Jarvis, reopen Jarvis and click Recheck in Settings → General → System permissions. Once protected folders are readable, return to the connector and click Load choices or Sync now.

5. In System Settings, if the switch is on but Jarvis still reports that protected folders cannot be read, check the path to your current copy. Select the old Jarvis entry, click minus, then click plus and add the copy you use. Reopen the app as prompted and check again.

## Access and limits

Intervals follow changes in the foreground app. Existing exclusions still apply. Use the durations as a guide to the sequence of events.

## Verification

In Jarvis, click Done to return to the list and reopen the source. Its Last successful sync should now show the time of your test.

In Jarvis, if an hour is empty, check the date, review sources, exclusions and most recent sync time.

In Jarvis, scheduled sync defaults to every 20 minutes. Click the interval on the card to change it, or choose On demand to refresh manually. Existing settings are kept.
