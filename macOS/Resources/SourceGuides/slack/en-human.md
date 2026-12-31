# Slack

Read message history for one authorized conversation.

Third-party connector. Verify the publisher and scope before granting access.

## Steps

![Slack](../../GuideImages/slack/en.svg)

1. Slack · Create an app for your workspace at https://api.slack.com/apps.

2. Slack · Add the relevant history scope in OAuth & Permissions. Use channels:history, groups:history, im:history or mpim:history.

3. Slack · Install the app, invite it to the channel and copy the link and OAuth token.

4. MemoraX Work · Enter the channel link or ID and token. Sync and check the count. Thread replies are not fetched separately.

5. MemoraX Work · If rate-limited, wait before retrying. Reinstall the app after changing scopes.

## Sync and privacy

Refreshes every 20 minutes while MemoraX Work runs. When enabled, matching records may be sent to your selected model for search or review. Pause or disconnect in details.
