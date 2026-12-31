# Gmail

Connect Gmail in two ways: personal accounts can sign in in a minute with a 16-character App Password, or import a Google desktop OAuth client JSON for broader mailbox coverage.

## What to do

1. In your Google Account, for an app password, turn on 2-Step Verification and create a 16-character password for MemoraX Work at `https://myaccount.google.com/apppasswords`. Skip to step 4 for OAuth.

2. In your Google Account, personal Gmail already has IMAP enabled. If app passwords are unavailable (such as on managed accounts), skip to step 4 and use Google OAuth.

3. In MemoraX Work, open Connectors → Gmail → Set up. On the default App password tab, enter your Gmail address and 16-character password (spaces are ignored), then click Verify & save.

![Connect your Gmail account](../../GuideImages/gmail/oauth.png)

4. In MemoraX Work, for OAuth, switch to Google OAuth JSON, click Choose file to pick your desktop client JSON, and click Sign in with Google. To create one, enable Gmail API in Google Cloud, configure Audience (publish the app to avoid 7-day test expiry), and download a Desktop app OAuth client JSON.

5. In MemoraX Work, click Sync, review the scope and click Confirm. When it finishes, click Check background access to see whether MemoraX Work can retrieve the saved sign-in from Keychain next time.

## Permissions

1. In your Google Account, app passwords require 2-Step Verification and can be revoked individually at any time. MemoraX Work connects read-only over TLS IMAP (port 993) and leaves mail status unchanged.

2. On the Google authorization page, for OAuth, verify your account and the `gmail.readonly` scope. Test apps expire after 7 days; publish the app under Audience in Google Cloud for ongoing access.

## Access and limits

App password mode reads recent inbox mail; OAuth mode covers inbox, sent and archived mail while skipping drafts, spam and trash.

## Verification

In MemoraX Work, click Done to return to the list and reopen the source. Its Last successful sync should now show the time of your test.

If sign-in fails, confirm you used a fresh 16-character app password rather than your regular password. For OAuth, check Audience, test users or organization policy.

In MemoraX Work, scheduled sync defaults to every 20 minutes. Click the interval on the card to change it, or choose On demand to refresh manually. Existing settings are kept.

In MemoraX Work, turn off Use in MemoraX Work to pause updates. Set up → Remove saved credential removes the saved sign-in on this Mac and leaves existing copies in place. To end the grant at the provider, revoke the connection or app password in your account’s security settings.
