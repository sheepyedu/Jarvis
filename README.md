<p align="center"><strong>English</strong>　 · 　<a href="README.zh-CN.md">简体中文</a></p>

![Jarvis for Mac — Pick up where you left off](docs/assets/en-cover.png)

<p align="center">
  <strong>A native Mac assistant that remembers decisions, tracks commitments and hands work to your agents.</strong>
</p>
<p align="center">
  <a href="https://github.com/sheepyedu/Jarvis/releases/tag/v1.0"><strong>Download 1.0 ↗</strong></a>　·　
  <a href="#first-run">First run</a>　·　
  <a href="#dreaming">Dreaming</a>　·　
  <a href="#connectors">Connectors</a>　·　
  <a href="#privacy">Privacy</a>　·　
  <a href="#build-from-source">Build</a>　·　
  <a href="LICENSE">MIT</a>
</p>

> [!IMPORTANT]
> **Apple Silicon · macOS 26+**　Build 65 is ad hoc signed and has no Apple Developer ID signature or notarization. It did not pass the Gatekeeper distribution assessment. macOS may prevent it from opening. Keep your security protections on. You can [build from source](#build-from-source).

## What changed since yesterday?

The floor plan is in Notion. The photographer changed two prints in an email. The opening time is buried in a meeting. Ask Jarvis what still needs attention before Saturday and see the changes together, including the two frames that now need rotating.

[![Jarvis turns scattered exhibition notes into an opening checklist with times and owners](docs/assets/en-chat.png)](docs/assets/en-chat.png)

| In Jarvis | Try asking |
| :--- | :--- |
| **Chat** | “What changed after the last walkthrough? Flag anything we haven’t confirmed.” |
| **Memory** | “Do these two notes describe the same exhibition? Show me the differences before merging.” |
| **To-do** | “Every weekday at 9, tell me which opening tasks are still waiting on someone.” |
| **Work** | “Check the gallery site for missing descriptions. Report the filenames before making edits.” |

## First run

1. **Prepare your Mac.** Install and sign in to the Codex CLI. Home chat and Dreaming run through the local CLI even when you configure an API key. Model usage can incur charges. Other Work providers have their own setup.
2. **Get the app.** Download the [macOS archive](https://github.com/sheepyedu/Jarvis/releases/download/v1.0/Jarvis-1.0-65-macOS-arm64.zip) and its [SHA-256 file](https://github.com/sheepyedu/Jarvis/releases/download/v1.0/Jarvis-1.0-65-macOS-arm64.zip.sha256). Verify the files together, unzip and move Jarvis.app to Applications before granting permissions.
3. **Connect one source.** In **Connectors → Available**, open a source such as Codex. Review its guide and scope, connect, then check the last sync. Use manual sync until you are happy with the selection.
4. **Start your first Dream.** Confirm which sources to include. Inspect the resulting cards in **Memory** and correct a name or date in conversation. The next time you return, ask what changed.

<details>
<summary><strong>Verify build 65</strong> · 33,658,848 bytes</summary>

Run in the directory containing both downloads.

```sh
shasum -a 256 -c Jarvis-1.0-65-macOS-arm64.zip.sha256
```

Expected SHA-256

```text
9fe59f221d3490ff66639482812a3b9f1906bee81f394fc68b8b8b305b052577
```

</details>

## Dreaming

Dreaming is the background process that revisits your selected sources. A message about a new deadline can update an existing project, change a to-do and give your next conversation a useful starting point.

![From authorized sources through a local index and model-assisted review to editable memories](docs/assets/en-architecture.png)

| Stage | What happens |
| :--- | :--- |
| **First Dream** | Jarvis builds a timeline from the records available in scope, marks recent activity and lets the model explore related people, projects and events. |
| **Draft and verify** | The model can save batches as it goes. A second pass checks the draft against evidence, looks for duplicate cards and reconciles updates. |
| **Ongoing review** | The default interval is two hours. Adjust it in Dreaming. Missed intervals can be combined when you return. |
| **Daily and weekly reports** | Review what changed, what you finished and what still needs attention. Open the history to revisit a previous week. |

### A memory you can correct

Browse **People, Projects, Tasks, Knowledge and Life**. Open a card to inspect its links, or ask Jarvis to find conflicting notes. The people map offers another way back into a conversation.

<table>
<tr>
<td width="50%"><a href="docs/assets/en-memory.png"><img src="docs/assets/en-memory.png" alt="Memory overview with five editable categories and a conversation field"></a></td>
<td width="50%"><a href="docs/assets/en-people.png"><img src="docs/assets/en-people.png" alt="People map with contacts around the current user"></a></td>
</tr>
<tr><td><strong>Memory</strong> · Find related notes</td><td><strong>People</strong> · Return to a relationship</td></tr>
</table>

### From a promise to a follow-up

Create a one-off reminder or schedule a recurring briefing in the to-do conversation. Open **Auto-archive** to check which tasks Jarvis considered complete. In **Review**, compare hourly activity across selected sources and keep your own daily notes.

<table>
<tr>
<td width="50%"><a href="docs/assets/en-tasks.png"><img src="docs/assets/en-tasks.png" alt="Tasks, due dates, schedules and shortcuts to send a task to chat"></a></td>
<td width="50%"><a href="docs/assets/en-review.png"><img src="docs/assets/en-review.png" alt="Hourly activity, completed tasks and a daily note"></a></td>
</tr>
<tr><td><strong>To-do</strong> · Decide what happens next</td><td><strong>Review</strong> · Look back at the day</td></tr>
</table>

## Work

Hand a task to an agent from Jarvis, or open a Work conversation directly. Follow up in the same thread, choose a working directory and set a memory scope for that conversation.

[![Work conversation reviewing a gallery website with a selected working directory](docs/assets/en-work.png)](docs/assets/en-work.png)

- **Chat, Terminal and Desktop** give you different ways to follow a task. Some desktop providers open their own application.
- **Split views** put two or three conversations or terminals side by side. Drag a divider to resize them.
- **Collaboration groups** let connected sessions exchange messages and share progress on a board. Agent-created subtasks stay in the parent conversation.
- **Memory access** can be set to Work, Work & life, Selected connectors or Off. File and terminal access have separate controls.

## Connectors

Start with the source that holds the information you usually have to find twice.

[![Available connectors in the macOS app, including mail, notes, meetings and developer tools](docs/assets/en-connectors.png)](docs/assets/en-connectors.png)

| Source family | Examples |
| :--- | :--- |
| Mail and planning | Gmail, IMAP, EML files, Calendar, Reminders |
| Notes and collaboration | Apple Notes, Notion, Feishu, GitHub |
| Messages and meetings | Messages, WhatsApp, Just Press Record, Zoom, Tencent Meeting |
| Local activity | Browser history, app usage, X archive |
| Agent sessions | Codex, Claude, Antigravity, Orca |
| Weather | Apple Weather via Shortcuts or a configured forecast source |
| Downloadable third-party connectors | Google Workspace, Microsoft Teams, Linear, Slack, WeChat exports |

**Multiple accounts** are supported for Notion, Feishu, GitHub and Gmail. After your first connection, return to Available to add another account. Each has its own settings.

**Community templates** describe how to read a local snapshot. A template cannot add arbitrary executable code. The supported downloadable services use adapters shipped with the app. Review the publisher and requested permissions before connecting.

[Browse all bilingual setup guides →](connectors/CONNECTORS.md)　·　[Example snapshot template](macOS/Examples/reading-log.json)

## Privacy

**Jarvis keeps its memory store and indexes on your Mac.** AI features can send relevant messages, files, memory excerpts or audio to the model provider you select. Connected cloud services also receive requests when syncing.

| Control | What it governs |
| :--- | :--- |
| Connector selection | Which accounts, folders or records a source can read. Available choices vary by service. |
| Work memory | Private and frozen cards stay out of Work memory tools. Directly attached files and terminal permissions are separate. |
| Recording access | If you grant full memory access, the recording service can consult private and frozen memories and add or revise memories while transcribing. |
| Sharing | Submitting a community template sends its name, scope and guide for review. Check those fields for sensitive text. |

Review important conclusions before acting on them. If you report an issue, remove account details, tokens, personal paths, transcripts and message content.

## Build from source

Use Apple Silicon with macOS 26 or later, Xcode with the macOS 26 SDK, Homebrew, and Git. The build embeds a standalone Python 3.12 runtime and uses the checked-in dependency lock.

```sh
git clone https://github.com/sheepyedu/Jarvis.git
cd Jarvis
brew install uv zstd
cd connectors
uv sync --locked --python 3.12 --managed-python
cd ../macOS
CONFIGURATION=Release ./build.sh
```

The app is written to `macOS/.build/Derived/Build/Products/Release/Jarvis.app`. Build locally before opening the Xcode project so the embedded connector runtime is available.

<details>
<summary><strong>Run the checks and explore the source</strong></summary>

From the repository root, after installing the dependencies above.

```sh
(cd connectors && .venv/bin/python -m pytest -q)
connectors/.venv/bin/python connectors/tools/package_wechat.py
connectors/.venv/bin/python macOS/Tools/check-connector-guides.py
(cd macOS && bash Tools/check-first-use-tour.sh)
```

The packaging command recreates the data-only template used by guide checks. The last check renders macOS views in an isolated profile and needs a graphical macOS session.

| Area | Entry points |
| :--- | :--- |
| Native app | [SwiftUI shell](macOS/Jarvis/JarvisApp.swift) · [Store](macOS/Jarvis/JarvisStore.swift) |
| Dreaming | [Scheduler](macOS/Jarvis/DreamRuntime.swift) · [First-pass index](macOS/Jarvis/FirstDreamIndex.swift) · [Batch receipts](macOS/Jarvis/FirstDreamBatches.swift) |
| Agent tools | [MCP](macOS/Jarvis/JarvisMCP.swift) · [Memory tools](macOS/Jarvis/MemoryTools.swift) · [Work access](macOS/Jarvis/WorkMemory.swift) |
| Sources | [Python adapters](connectors/jarvis_connectors/) · [Extra sources](macOS/Resources/JarvisID/connector_sources.py) · [Directory service](macOS/Tools/Exchange/) |
| Tests | [Connector tests](connectors/tests/) · [macOS tools](macOS/Tools/) |

</details>

## License

Jarvis is available under the [MIT License](LICENSE). Bundled third-party software retains its own licenses. See [third-party notices](THIRD_PARTY_NOTICES.md).

<p align="center"><a href="https://github.com/sheepyedu/Jarvis/releases/tag/v1.0">Release notes</a>　·　<a href="https://github.com/sheepyedu/Jarvis/issues">Report an issue</a>　·　<a href="README.zh-CN.md">简体中文</a></p>
