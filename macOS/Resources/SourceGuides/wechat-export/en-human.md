# WeChat

Offline local bridge with automatic sync, or direct plaintext export import.

Third-party connector. Verify the publisher and scope before granting access.

## Steps

![WeChat](../../GuideImages/wechat-export/en.svg)

1. Download & unzip · Download and unzip wechat-export.zip into a stable folder (e.g. ~/Applications/wechat-export/). Double-clickable .command launchers and JarvisWeChatBridge.app are included.

2. Configure permissions first · Install Xcode Command Line Tools (xcode-select --install for lldb), then click Open Full Disk Access below and add both Terminal and JarvisWeChatBridge.app from the unzipped folder upfront. Reopen Terminal afterward.

3. Install & key setup · Double-click launcher 1 (installs offline using MemoraX Work’s bundled Python 3.12 and wheels) and launcher 2 (opens a temporary sign-in window; open 1–2 chats to finish, then reopen official WeChat). Right-click and choose Open if macOS prompts on first launch.

4. Enable automatic sync · Double-click launcher 3 to install the background LaunchAgent so ~/.local/share/jarvis-wechat-bridge/messages.jsonl updates continuously (passes directly since JarvisWeChatBridge.app is already permitted).

5. Link & auto-sync · In MemoraX Work, click Use bridge file (or Choose export for CSV/JSON/JSONL/ChatLab), confirm and click Connect and sync. MemoraX Work refreshes automatically on your sync interval (default every 20 minutes).

6. Manage & formats · Double-click the doctor/manager .command file anytime to run checks, do a one-shot export, check status, or uninstall the agent (CLI equivalents ./install.sh and ./scripts/*.sh remain available). Plain UTF-8 exports up to 64 MB are also supported.

## Sync and privacy

Refreshes every 20 minutes while MemoraX Work runs. When enabled, matching records may be sent to your selected model for search or review. Pause or disconnect in details.
