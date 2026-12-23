<p align="center"><strong>English</strong>　 · 　<a href="README.zh-CN.md">简体中文</a></p>

![Jarvis for Mac](docs/assets/en-cover.png)

<!-- DEMO_VIDEO_START -->
<table>
  <tr>
    <td align="center" width="900">
      <br />
      <strong>🎬 Product Demo Video (Coming Soon)</strong><br />
      <sub>Drop your demo video link here to replace this placeholder.</sub>
      <br /><br />
    </td>
  </tr>
</table>
<!-- DEMO_VIDEO_END -->

<p align="center">
  <strong>In motion before you ask.</strong> Jarvis is a native macOS proactive assistant that connects your scattered messages, emails, calendars, notes, meetings, and coding sessions. In the background, <strong>Dreaming</strong> organizes people, projects, and commitments into editable local memory — and hands concrete work straight to your <strong>Work</strong> multi-agent workspace.
</p>

<p align="center">
  <a href="https://github.com/sheepyedu/Jarvis/releases/tag/v1.0"><strong>Download 1.0 ↗</strong></a>　·　
  <a href="#how-to-install-jarvis">Install</a>　·　
  <a href="#highlights">Highlights</a>　·　
  <a href="#dreaming">Dreaming</a>　·　
  <a href="#work">Work</a>　·　
  <a href="#connectors">Connectors</a>　·　
  <a href="#build-from-source">Build</a>　·　
  <a href="LICENSE">MIT</a>
</p>

> [!IMPORTANT]
> **Apple Silicon Mac (macOS 26+) only.** Jarvis uses **Codex CLI** to power its core agent — an active **Codex subscription** is recommended for the best Home chat, background Dreaming, and automation experience.

## How to Install Jarvis

### 1. Download and move to Applications

Download [**Jarvis-1.0-65-macOS-arm64.zip**](https://github.com/sheepyedu/Jarvis/releases/download/v1.0/Jarvis-1.0-65-macOS-arm64.zip) from Releases, unzip it, and drag **`Jarvis.app`** into **Applications** (`/Applications`).

### 2. First launch (unnotarized macOS app)

Because Jarvis is not yet Apple-notarized, macOS asks for a one-time confirmation on first launch (for example, *"Apple could not verify Jarvis"*, *"Unverified developer"*, or *"Jarvis is damaged"*). Pick either option:

- **Option 1 — System Settings (GUI)**
  1. Double-click `Jarvis.app` once and dismiss the dialog (**Done / OK**).
  2. Open **System Settings → Privacy & Security** and scroll down to the **Security** section.
  3. Click **Open Anyway** next to Jarvis, then confirm with Touch ID or your password.

- **Option 2 — One-line Terminal command (fastest, also fixes the "damaged" prompt — works from any folder)**
  Type `xattr -dr com.apple.quarantine ` (with a **trailing space**), drag **`Jarvis.app`** from Finder straight into Terminal so macOS fills in its exact path (works from Applications, Downloads, Desktop, or anywhere), and press Return:
  ```sh
  xattr -dr com.apple.quarantine <drag Jarvis.app here>
  ```
  If you already moved it to Applications, you can run:
  ```sh
  xattr -dr com.apple.quarantine /Applications/Jarvis.app
  ```
  Then double-click **`Jarvis.app`** to open it normally.

### 3. Connect Codex CLI and start your first Dream

1. Make sure **Codex CLI** is installed and signed in on your Mac (an active **Codex subscription** is recommended).
2. Open Jarvis, go to **Connectors → Available**, and connect your first everyday source (such as Codex, Calendar, Gmail, or WeChat).
3. Start your first **Dreaming** run. Within minutes, browse the organized cards in **Memory** and refine anything directly in conversation.

## Highlights

The exhibition floor plan lives in Notion. The photographer rotated two prints in an email. The opening time is buried in a meeting transcript. Ask Jarvis what still needs attention before Saturday and see every update stitched together — down to the two frames left of the entrance.

[![Jarvis turns scattered exhibition notes into an opening checklist with times and owners](docs/assets/en-chat.png)](docs/assets/en-chat.png)

| In Jarvis | Try asking |
| :--- | :--- |
| **Chat** | “What changed after the last walkthrough? Flag anything we haven’t confirmed.” |
| **Memory** | “Do these two notes describe the same exhibition? Show me the differences before merging.” |
| **To-do** | “Every weekday at 9, tell me which opening tasks are still waiting on someone.” |
| **Work** | “Check the gallery site for missing descriptions. Report the filenames before making edits.” |

## Dreaming

**Dreaming** is the background engine that continuously revisits your chosen sources. A new deadline in a chat automatically links to the right project, updates your to-do list, and primes your next conversation before you even open it.

![How Jarvis Works: Connectors → Local Index → Background Dreaming → Memory, To-do & Multi-Agent Work](docs/assets/en-architecture.png)

| Stage | What happens |
| :--- | :--- |
| **First Dream** | Indexes records within your selected scope on a unified timeline, highlights recent activity, and links related people, projects, and events. |
| **Draft and verify** | Saves cards in batches, then runs a verification pass to check evidence, deduplicate, and reconcile conflicting details. |
| **Ongoing sync** | Runs every two hours by default (adjustable in Dreaming). Missed intervals catch up cleanly when you return. |
| **Daily & weekly briefs** | Summarizes what moved, what shipped, and what still needs follow-up — with full weekly history. |

### Editable memory & people map

Browse **People, Projects, Tasks, Knowledge, and Life**. Open any card to trace its links or correct details right in chat. Forget a project name? Jump into the **People** map and work backward from anyone involved.

<table>
<tr>
<td width="50%"><a href="docs/assets/en-memory.png"><img src="docs/assets/en-memory.png" alt="Memory overview with five editable categories and a conversation field"></a></td>
<td width="50%"><a href="docs/assets/en-people.png"><img src="docs/assets/en-people.png" alt="People map with contacts around the current user"></a></td>
</tr>
<tr><td><strong>Memory</strong> · See what changed at a glance</td><td><strong>People</strong> · Re-enter any relationship thread</td></tr>
</table>

### Proactive to-dos & daily review

Create one-off reminders or recurring briefings in plain language. Open **Auto-archive** to inspect tasks Jarvis marked complete. At night, open **Review** for your hourly activity heatmap across sources and jot down a quick daily note.

<table>
<tr>
<td width="50%"><a href="docs/assets/en-tasks.png"><img src="docs/assets/en-tasks.png" alt="Tasks, due dates, schedules and shortcuts to send a task to chat"></a></td>
<td width="50%"><a href="docs/assets/en-review.png"><img src="docs/assets/en-review.png" alt="Hourly activity, completed tasks and a daily note"></a></td>
</tr>
<tr><td><strong>To-do</strong> · Line up next steps &amp; briefings</td><td><strong>Review</strong> · Replay the rhythm of your day</td></tr>
</table>

## Work

Dispatch a task straight from Jarvis or open a fresh **Work** thread. Pick a working directory, scope its memory access, and let multiple agents collaborate side by side.

[![Work multi-agent workspace](docs/assets/en-work.png)](docs/assets/en-work.png)

- **Chat, Terminal & Desktop views** — follow progress conversationally, watch live terminal output, or hand off to desktop apps.
- **2- or 3-pane split views** — keep multiple conversations and terminals open side by side with resizable dividers.
- **Collaboration groups & shared board** — linked sessions exchange updates and track shared progress; agent subtasks stay cleanly attached to their parent thread.
- **Scoped memory controls** — choose **Work**, **Work & life**, **Selected connectors**, or **Off** per conversation, separate from file and terminal permissions.

## Connectors

Start with the one source you always end up searching twice, and expand anytime.

[![Available connectors in the macOS app](docs/assets/en-connectors.png)](docs/assets/en-connectors.png)

| Source family | Examples |
| :--- | :--- |
| Mail & planning | Gmail, IMAP, EML files, Calendar, Reminders |
| Notes & collaboration | Apple Notes, Notion, Feishu, GitHub |
| Messages & meetings | Messages, WhatsApp, Just Press Record, Zoom, Tencent Meeting |
| Local activity | Browser history, app usage, X archive |
| Agent sessions | Codex, Claude, Antigravity, Orca |
| Weather | Apple Weather via Shortcuts or a configured forecast source |
| Downloadable extensions | WeChat local bridge & exports, Google Workspace, Microsoft Teams, Linear, Slack |

- **Multi-account ready** — connect multiple Notion, Feishu, GitHub, and Gmail accounts, each with independent settings.
- **Extensible snapshots** — bring in community templates to index additional local data sources.

[Browse all bilingual setup guides →](connectors/CONNECTORS.md)　·　[Example snapshot template](macOS/Examples/reading-log.json)

## Local-first & privacy

- **Your memory store and indexes live locally on your Mac**, ready to inspect, edit, or delete anytime.
- **Per-source scope controls** decide exactly which accounts, folders, or records each connector reads.
- **Work memory stays cleanly separated** — private and frozen cards never leak into Work memory tools.
- **Independent permissions** for files, terminal access, and connectors let you turn access on or off at will.

## Build from source

Requires an Apple Silicon Mac, macOS 26 or later, Xcode with the macOS 26 SDK, Homebrew, and Git. The build embeds a standalone Python 3.12 runtime from the checked-in lockfile.

```sh
git clone https://github.com/sheepyedu/Jarvis.git
cd Jarvis
brew install uv zstd
cd connectors
uv sync --locked --python 3.12 --managed-python
cd ../macOS
CONFIGURATION=Release ./build.sh
```

The built app is written to `macOS/.build/Derived/Build/Products/Release/Jarvis.app`. Run `./build.sh` once before opening the Xcode project so the embedded connector runtime is ready.

<details>
<summary><strong>Run checks & explore the source</strong></summary>

From the repository root, after installing the dependencies above:

```sh
(cd connectors && .venv/bin/python -m pytest -q)
connectors/.venv/bin/python connectors/tools/package_wechat.py
connectors/.venv/bin/python macOS/Tools/check-connector-guides.py
(cd macOS && bash Tools/check-first-use-tour.sh)
```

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
