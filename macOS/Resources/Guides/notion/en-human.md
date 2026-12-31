# Notion

Use selected Notion pages in your reviews. The pages you share with this connection in Notion determine what MemoraX Work can read.

## What to do

1. In the Notion developer portal, sign in as a workspace owner and choose the workspace in the sidebar. Open Developer connections → New connection, enter a name, select API token as the authentication method and click Create connection.

2. On the new connection page, open Configuration. Under Capabilities, enable Read content and save your settings.

3. On the connection’s Content access tab, add the pages or databases MemoraX Work should read. Check which subpages are included and save. Start with one recognizable page.

4. On Notion’s Configuration tab, copy the connection’s API token. Keep the token private and enter it only in MemoraX Work.

5. In MemoraX Work, open Connectors → Notion → Set up, paste the token into Integration token and click Verify & save.

![Verify your connection](../../GuideImages/notion/integration.png)

6. In MemoraX Work, click Sync, review the scope and click Confirm. When it finishes, click Check background access to see whether MemoraX Work can retrieve the saved sign-in from Keychain next time.

## Permissions

1. In the Notion workspace, a workspace owner must create the connection. If you’re a member, ask an owner to create it and arrange secure setup on your Mac.

2. At the top right of a Notion page, you can also use … → Connections to add the connection. Check its name and the included subpages before confirming.

## Access and limits

The default first sync reads up to 20 items. Sharing a parent page also grants access to its children. To include a single note, share that page directly.

## Verification

In MemoraX Work, click Done to return to the list and reopen the source. Its Last successful sync should now show the time of your test.

In Notion, check the workspace and Content access list for a missing page. Save changes, then click Sync in MemoraX Work.

Review records the page revisions observed during successful syncs, once per page and edit time. Edits overwritten between syncs are unavailable. When a page leaves the selected scope, the next successful sync removes its local history.

In MemoraX Work, scheduled sync defaults to every 20 minutes. Click the interval on the card to change it, or choose On demand to refresh manually. Existing settings are kept.

In MemoraX Work, turn off Use in MemoraX Work to pause updates. Set up → Remove saved credential removes the saved sign-in on this Mac and leaves existing copies in place. To end the grant at the provider, revoke the connection or app password in your account’s security settings.
