# Mail Files

To include just one email, save its original message as an EML file. Choose the exact message while keeping your account in your usual mail app.

## What to do

1. In your mail app, open the message. Use File → Save As and choose the raw message format. In Gmail on the web, open More → Download message on the individual message.

2. In Finder, check the file name and location. Look for the original `.eml` message. If you saved a PDF by printing, use the mail app’s message download instead.

3. In MemoraX Work, open Connectors → Mail Files and click Import EML.

![Import an EML file](../../GuideImages/eml/import.png)

4. In the file picker, select the saved message, click Import and wait for the import result on the card.

5. In MemoraX Work, return to Mail Files and check when the message was imported. MemoraX Work rereads that file every 20 minutes by default. For a single import, select On demand.

![Check the sync interval](../../GuideImages/eml/reread.png)

## Permissions

1. In the macOS prompt, check that MemoraX Work is asking to read the folder you selected and click Allow.

2. In System Settings, if you previously denied access to Documents, open Privacy & Security → Files & Folders, expand MemoraX Work and enable Documents Folder. Return to the card and try again.

## Access and limits

MemoraX Work parses the message and attachment details. Only attachment names are retained. Scheduled sync rereads the same selected file.

## Verification

In MemoraX Work, click Done to return to the list and reopen the source. Its Last successful sync should now show the time of your test.

In MemoraX Work, select the original file again if asked about a changed location. To keep up with multiple messages, connect Gmail or Other Mail.

In MemoraX Work, scheduled sync defaults to every 20 minutes. Click the interval on the card to change it, or choose On demand to refresh manually. Existing settings are kept.
