# Microsoft Teams

Read a selected chat or channel and its replies with built-in browser PKCE OAuth.

Third-party connector. Verify the publisher and scope before granting access.

## Steps

![Microsoft Teams](../../GuideImages/ms-teams/en.svg)

1. Microsoft Entra · Register a public desktop app at https://entra.microsoft.com/ with redirect URI http://localhost.

2. Graph · Add delegated Chat.Read or ChannelMessage.Read.All plus offline_access. Obtain admin consent if required.

3. Teams · Copy a channel link (with groupId) or chat link and paste it into MemoraX Work.

4. MemoraX Work · Under Browser OAuth enter your Client ID and click Authorize with Microsoft. MemoraX Work saves renewable credentials in Keychain.

5. MemoraX Work · Confirm below and click Connect and sync. Manual token/JSON remains available as a fallback.

## Sync and privacy

Refreshes every 20 minutes while MemoraX Work runs. When enabled, matching records may be sent to your selected model for search or review. Pause or disconnect in details.
