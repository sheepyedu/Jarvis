# Other Mail

Connect mailboxes that support IMAP with an app password. Gmail has its own connector. For Outlook.com, export a message as EML and use Mail Files. MemoraX Work uses an encrypted connection and initially reads the latest three inbox messages, keeping their read status intact.

## What to do

1. On your mail provider’s website, sign in and open Settings. Look for Mail clients, Send and receive, or POP3/IMAP. Enable IMAP and save.

2. On the account security page, find App passwords or Authorization codes. Verify your identity, generate an app password for this Mac and keep the page open.

3. In the provider’s setup instructions, look up the incoming IMAP server. Note the official hostname and required username format. This connector uses TLS on port 993.

4. In MemoraX Work, open Connectors → Other Mail and click Connect mailbox.

5. In MemoraX Work, enter the login your provider specifies in Email address or IMAP username. MemoraX Work suggests an incoming server for common providers. Check it against your provider’s instructions and edit it if needed. Click Use suggestion to restore the suggested value.

![Check the mail server](../../GuideImages/imap/mailbox.png)

6. In MemoraX Work, enter only the server hostname, for example `imap.example.org`. Paste the code from step 2 into Authorization code or app password and click Connect and read. Changing the account or server clears the code. Enter it again if needed.

7. In MemoraX Work, check the login and incoming server in the dialog. Click Confirm connection to proceed or Go back to make changes.

8. In MemoraX Work, after the first sync, choose Set up → Check background access to test whether MemoraX Work can retrieve the sign-in from Keychain.

![Check background access](../../GuideImages/imap/verify.png)

## Permissions

1. On your mail provider’s website, for QQ Mail, enable IMAP in Account or Security settings and verify your identity to generate a code. In NetEase Mail, choose Settings → POP3/SMTP/IMAP, enable IMAP and generate an app password.

2. On the Apple Account website, for iCloud Mail, open Sign-In and Security → App-Specific Passwords and generate one for MemoraX Work. MemoraX Work uses the part before @ by default. Choose Use the full address to sign in if needed.

3. On your mail provider’s website, review what the app password permits. The provider may grant wider access than reading your inbox. For web-only sign-in, export an individual message and use Mail Files.

4. In MemoraX Work, your sign-in goes to the server you entered. Use printable ASCII for the username and app password. Remove only spaces the provider added to group the code.

## Access and limits

The sign-in is saved in Mac Keychain. Synced mail is stored locally. This option reads the inbox only.

## Verification

In MemoraX Work, click Done to return to the list and reopen the source. Its Last successful sync should now show the time of your test.

On the provider’s website, check that IMAP is enabled and the code is current. Verify whether the login needs the full email address.

In MemoraX Work, scheduled sync defaults to every 20 minutes. Click the interval on the card to change it, or choose On demand to refresh manually. Existing settings are kept.

In MemoraX Work, turn off Use in MemoraX Work to pause updates. Set up → Remove saved credential removes the saved sign-in on this Mac and leaves existing copies in place. To end the grant at the provider, revoke the connection or app password in your account’s security settings.
