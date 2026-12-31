# Zoom

Review Zoom files on your Mac or connect your account for meetings you host. For local files, use steps 1–3. For the online schedule, start at step 4.

## What to do

1. In the Zoom desktop app, open recording settings and check the computer recording location. Wait for conversion and check Finder for the meeting chat, captions or recording files.

2. In MemoraX Work, open Connectors → Zoom. Check the detected `~/Documents/Zoom` folder and file count. If correct, click Connect and sync and confirm.

![Review the recording folder](../../GuideImages/zoom/local.png)

3. In MemoraX Work, if files are elsewhere, choose Set up → Recording folder → Change folder. Select the dedicated Zoom folder, click Sync this folder and confirm.

4. On the Zoom App Marketplace, prepare the public client ID using the instructions below.

5. In MemoraX Work, open Connectors → Zoom → Set up → Cloud. Paste the public client ID into Zoom OAuth Client ID and click Authorize in browser.

![Choose the cloud date range](../../GuideImages/zoom/cloud.png)

6. On the Zoom sign-in page, sign in, review the app and access requested and approve. When the browser returns to the local page, check the sign-in result in MemoraX Work.

7. In MemoraX Work, choose a range of 1 to 30 recent days. Select Include Team Chat if you also want chat history.

8. In MemoraX Work, click Sync, review the scope and click Confirm. When it finishes, click Check background access to see whether MemoraX Work can retrieve the saved sign-in from Keychain next time.

## Permissions

1. In the Mac file access dialog, for local files, check the folder and allow MemoraX Work to read it. The remaining steps are for the person configuring the cloud app.

2. On the Zoom App Marketplace, open Develop → Build App, create a General App and choose user-managed access. Ask your administrator to configure it if your account is restricted.

3. In the app’s OAuth settings, enable Use Public Client OAuth with PKCE. Enter `http://127.0.0.1:56329/zoom/callback` as the redirect URL, add the same URL to the allow list and copy the Public Client ID.

4. On the app’s Scopes page, add `user:read:user` and `meeting:read:list_meetings`. For chat, also add `team_chat:read:list_user_sessions` and `team_chat:read:list_user_messages`. Save and complete any required approval.

## Access and limits

Local data can include exported meeting chat, captions and recording details. Cloud data includes meetings you host. If Zoom requests Team Chat access, the switch on the card only controls what gets synced.

## Verification

In MemoraX Work, Latest local or cloud sync shows the most recent success from either source. For sign-in errors, check the public client ID, redirect URL and organization approval.

In MemoraX Work, scheduled sync defaults to every 20 minutes. Click the interval on the card to change it, or choose On demand to refresh manually. Existing settings are kept.
