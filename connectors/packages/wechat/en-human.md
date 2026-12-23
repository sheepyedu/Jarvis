# WeChat

To look up a message, choose a chat file you exported. For scheduled updates, Home search or First Dream, this Mac also needs a separately configured and authorized read-only tool. The copy it saves after a successful sync is called a snapshot.

## What to do

1. In Finder, locate the official `Jarvis-WeChat.zip` supplied for your version of Jarvis. Keep the original ZIP. If your browser extracted it, retrieve the original download. Compressing the folder again changes the file that Jarvis checks.

2. In Jarvis, choose Connectors → Import in the sidebar and click Choose file. Select the original ZIP and click Preview at the bottom right of the file dialog. Check the name and access shown, then click Import. The WeChat details open automatically. If you can already see this guide, start at the next step.

3. On the WeChat card in Jarvis, turn on Use in Jarvis at the top right. Search chats and Connect WeChat will appear below. If you’ve synced before, the button says Sync now. To come back later, open Import → Imported → WeChat.

4. In Jarvis, click Search chats → Choose archive. Select a ChatLab WeChat JSON export you have permission to read, enter part of a message and click Search. To try a sample, extract a copy of the ZIP in Finder and select `example.chatlab.json`. Searching for 展览 should return one example. For file searches, you’re all set.

5. In Jarvis, if a local reader is already configured, open Search chats → Snapshot. Click Use snapshot first if a file is selected. Check the last sync time and search for a familiar message. If you have yet to create a snapshot, continue to step 6.

6. On the WeChat card in Jarvis, click Connect WeChat or Sync now. Review the scope and click Sync. When it finishes, check that Last successful sync shows the time of this attempt. Check the chat and message counts too. For access errors, follow Permissions below.

7. In Jarvis, for regular updates, choose Scheduled under Sync mode and check the interval, for example every 20 minutes. Version 0.994 may start in On demand mode. Keep Jarvis running for scheduled updates.

8. On the WeChat card in Jarvis, review what the snapshot includes before turning on Include in Dreaming and Home search. This allows the selected model to read text from direct and group chats in the snapshot. For personal searches only, leave the switch off.

9. On Jarvis Home, if you’re preparing your first review, click First Dream. Check that WeChat appears in Review your sources, then click Confirm sources and Start First Dream. If First Dream has already finished, future reviews use the permissions currently in effect.

## Permissions

1. In the Mac file picker, select the JSON file you want to search. If prompted, check that Jarvis is requesting access and click Allow. Searching an archive requires access only to the selected file.

2. In Jarvis, if the local reader is unavailable or its authorization has expired, ask the person who set it up to check the installation and authorization. The ZIP supplies the connector and its guides. The reader is set up separately. You can still search a file using step 4.

3. In Finder, if you see `permission_denied` or a local file access error, identify the app that needs access. Control-click the running Jarvis icon in the Dock and choose Options → Show in Finder. Note its location. If the message specifically names the Jarvis WeChat helper, check the helper’s location and permissions instead.

4. In System Settings, open Privacy & Security → Full Disk Access. This permits access to protected files, so grant it only to the trusted app that reads the data. Even if an app with the same name is enabled, check that it’s the copy in use. Click +, choose the app you located in step 3 and click Open. Authenticate when prompted and enable its switch.

5. In Jarvis, save your drafts. Follow the Mac prompt to quit and reopen the app. Return to the WeChat card and click Connect WeChat or Sync now. If access still fails, note the time and error for the person who set up the reader. Keep chat files, passwords and verification codes private.

## Access and limits

Archive search accepts UTF-8 ChatLab WeChat JSON files up to 32 MiB. Each search returns up to ten matches. Queries and results stay in the local search window. Choose the file again after closing it. A successful archive search verifies the file only. Connection status, scheduled sync and First Dream all depend on a local snapshot.

Scheduled sync updates the snapshot. Memory reviews follow their own schedule and check for changes. To see when you sent messages, enable Include in Dreaming and Home search. Open Review → Activity by hour → Sources, select WeChat sent in Review sources and click Done. The chart counts text messages you sent in direct and group chats.

## Verification

In Jarvis, open Search chats → Snapshot. Search for a text message you know arrived after the previous sync and compare its date and content. If only older messages appear, check Last successful sync and try Refresh first. For scheduled sync, wait a full interval and check the time again.

In Jarvis, turn off Use in Jarvis to pause updates. When resuming, turn on Include in Dreaming and Home search again if you want reviews to use the snapshot. Click Remove connector and confirm to remove the local package. Original exports, existing snapshots, separate permissions and previously created memories remain in place.
