# Feishu

In Memory → Materials → Import from Feishu, select a document or notes from the past seven days. After authorization, preview and confirm to save a local copy up to 25 MiB. Choose Connect Feishu → Feishu CLI. If no compatible version is found, click Install and connect Feishu to download and verify the official CLI without npm. Follow the browser prompts, verify your account and click Finish setup. To sync chats, click Choose chats to sync, select conversations and click Save & sync. The following steps cover Browser OAuth.

## What to do

1. On the Feishu Open Platform, sign in to the developer console with your work account and open or create an enterprise custom app. Request the permissions below and publish a version.

2. In the app’s Security Settings → Redirect URLs, add `http://127.0.0.1:56330/feishu/callback` and save.

3. On the app’s Credentials & Basic Info page, copy the App ID beginning with `cli_` and the App Secret.

4. In MemoraX Work, open Connectors → Feishu → Connect Feishu (Set up if already connected). Under Browser OAuth, paste the App ID and App Secret.

5. In MemoraX Work, click Authorize in browser and approve the permissions on Feishu. Credentials are saved in Keychain and renewed automatically.

![Enter the app ID and authorize](../../GuideImages/feishu/authorize.png)

6. In MemoraX Work, click Load choices, verify your account and organization, search for groups or people and select conversations.

![Select Feishu chats](../../GuideImages/feishu/chats.png)

7. In MemoraX Work, click Save & sync. Check the numbers added and removed, then click Confirm. When you change the selection later, keep all the items you still want checked. MemoraX Work may clear local copies of excluded items.

## Permissions

1. On the app’s Permissions page, choose user identity and enable `im:chat:read`, `im:message:readonly`, `im:message.p2p_msg:get_as_user`, `im:message.group_msg:get_as_user`, `im:chat.members:read`, `contact:user.base:readonly` and `offline_access` (for auto-renewal).

2. On the app’s Permissions page, for Materials, skip chat permissions and selection. Enable `offline_access`, `docx:document:readonly`, `docs:permission.member:auth` and `docs:document:export`. For documents add `search:docs:read` and `wiki:node:retrieve`. For meetings add `vc:meeting.search:read`, `vc:meeting.meetingevent:read`, `vc:note:read`, `vc:record:readonly` and `minutes:minutes.artifacts:read`.

3. On the Feishu version and release page, create a version, include your account in its availability range and submit it for release.

## Access and limits

In Feishu CLI, select a profile and verify the account. Complete any setup and authorization in your browser. Imports request access by step and do not read chats. Granting more access updates the global profile and requests its existing permissions again. Disconnecting keeps the global login and imported files.

## Verification

In MemoraX Work, click Done to return to the list and reopen the source. Its Last successful sync should now show the time of your test.

If access is missing, enable and publish the required permissions in Feishu, then authorize again. Only Browser OAuth needs the redirect URL and offline_access setup. Review the preview and confirm the import after authorization.

In MemoraX Work, scheduled sync defaults to every 20 minutes. Click the interval on the card to change it, or choose On demand to refresh manually. Existing settings are kept.
