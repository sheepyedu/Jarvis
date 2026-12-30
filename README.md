<p align="center"><strong>English</strong>　 · 　<a href="README.zh-CN.md">简体中文</a></p>

![Jarvis for Mac](docs/assets/en-cover.png)

<!-- DEMO_VIDEO_START -->
<p align="center"><strong>Jarvis in action</strong>　·　1:44　·　1080p60　·　English audio and captions</p>

https://github.com/user-attachments/assets/52e054a1-2859-4aae-a3ff-e69bda23b9db

<!-- DEMO_VIDEO_END -->

<p align="center">
  <strong>Before you even ask.</strong> Most AI waits for a prompt. When your day moves fast, Jarvis has already connected your context, digested what happened, prioritized your to-dos — and with one click, hands work straight to collaborating agents to ship a finished result.
</p>

<p align="center">
  <a href="https://github.com/sheepyedu/Jarvis/releases/tag/v1.06"><strong>Download 1.06 ↗</strong></a>　·　
  <a href="#new-in-106">New in 1.06</a>　·　
  <a href="#why-jarvis">Highlights</a>　·　
  <a href="#connectors">Connectors</a>　·　
  <a href="#native-audio--video">Native Audio</a>　·　
  <a href="#dreaming">Dreaming</a>　·　
  <a href="#to-dos--work">To-dos &amp; Work</a>　·　
  <a href="#daily--weekly-review">Review</a>　·　
  <a href="#how-to-install-jarvis">Install</a>　·　
  <a href="#build-from-source">Build</a>
</p>

> [!IMPORTANT]
> **The host requires an Apple Silicon Mac running macOS 26 or later.** Jarvis uses **Codex CLI** to power its core agent — an active **Codex subscription** is recommended for the best Home chat, background Dreaming, and automation experience.

## Why Jarvis

| Capability | What sets it apart |
| :--- | :--- |
| **Proactive before you ask** | Never set a manual reminder. Jarvis catches deadlines straight from your mail and chats and surfaces timely alerts automatically. |
| **All-in-one connectors** | Feishu, Gmail, Notion, GitHub, Calendar, WhatsApp, Messages, meetings, browser history, and Codex / Claude sessions — unified in one place. |
| **Native audio &amp; video (Astra 6.3)** | Listens directly to raw audio for tone, hesitation, and fleeting ideas — not just rigid transcripts — and files insights straight into your projects. |
| **Background Dreaming &amp; living memory** | Every 2 hours, Jarvis quietly links people, projects, and commitments into editable local memory and an interactive People Map. |
| **AI-prioritized to-dos → One-click Work** | Orders what matters today; tap the paper plane to hand tasks to multi-agent split views that build, audit, and deliver finished results. |
| **Daily &amp; weekly review** | 24-hour cross-source activity heatmap plus automated daily and weekly briefs — all private on your Mac. |

## New in 1.06

Open **Memory → Project research** on Mac to review 11 file formats with DreamLite, inspect supporting evidence and opt into read-only MCP sharing. Use your Codex sign-in or choose Ark directly with optional thinking. The Ark route works without Codex CLI. [Research guide](docs/PROJECT_RESEARCH.md) · [Benchmarks](benchmarks/bitter_race/ROUND_03_REPORT.md). Companion downloads remain at 1.03.

Use chat, tasks, Work and memory on iPhone through your own relay. Jarvis Pulse exchanges Watch tasks and recordings with the Mac over iCloud Drive.

| Platform | Download | Guide |
| --- | --- | --- |
| Mac | [Apple Silicon app](https://github.com/sheepyedu/Jarvis/releases/tag/v1.06) | [Install and pair](macOS/RELEASE-1.06.md) |
| iPhone | [Simulator and source](https://github.com/sheepyedu/Jarvis/releases/tag/v1.03) | [Launch and sync](ios/RELEASE-1.03.md) |
| Apple Watch | [Simulator and source](https://github.com/sheepyedu/Jarvis/releases/tag/v1.03) | [Tasks and recordings](watchOS/RELEASE-1.03.md) |
| Relay | [Self-hosted relay](https://github.com/sheepyedu/Jarvis/releases/tag/v1.03) | [Deploy and configure push](relay/RELEASE-1.03.md) |

The mobile binaries run in Xcode simulators. Physical devices require your own Apple team signing. The default queue does not deliver Apple lock screen alerts.

## New in 1.02

| What you want to do | Where to start |
| :--- | :--- |
| **Work on a server** | Add an SSH host in **Settings → Remote Servers**. Pick the host and project folder in Work chat or Terminal. Remote sessions have no access to your Mac’s memory tools. Share task updates through a group and its board. |
| **Find a remote conversation** | Connect [Remote Codex](macOS/Resources/Guides/codex-remote/en-human.md) separately. Choose `~/.codex` on the host or a custom directory. Jarvis syncs conversation text incrementally and keeps remote references for attachments. |
| **Connect WeCom** | [Scan the bot authorization code](macOS/Resources/SourceGuides/wecom/en-human.md) on your phone. To-dos are selected initially. You can also select calendars, scheduled meetings, document indexes and bot session metadata. Employee chat text stays in WeCom. |
| **Talk to Jarvis** | Choose Codex realtime or local speech in **Settings → Voice**, then start a conversation in Home. Interrupt playback to ask a follow-up. Local speech handles recognition and synthesis on your Mac. Your selected model still generates replies. |
| **Manage privacy and test hooks** | Open **Connectors → Hook**. Pair a trusted local program under **Privacy filter** to check selected records before storage. **Hook tests** lets you observe events or try a model input sample. Tests are off by default and reset when you quit. |

## Ahead Before You Ask

Skip copying and pasting background context. Ask who’s still blocking tomorrow’s mobile redesign review — Jarvis pulls blockers and deadlines across Feishu, Gmail, Notion, GitHub, and Calendar while proactively flagging a supplier contract due at 5 PM today.

[![Jarvis pulls cross-source blockers together while flagging a contract due today](docs/assets/en-chat.png)](docs/assets/en-chat.png)

| Use case | Try asking |
| :--- | :--- |
| **Unblock a review** | “Before tomorrow’s mobile redesign review, who’s still blocking us? Flag anything unconfirmed.” |
| **Reconcile memory** | “Do these two notes on the purchasing budget conflict? Show me the differences before merging.” |
| **Scheduled briefings** | “Every weekday at 9 AM, list everything waiting on someone else in priority order.” |
| **Ship straight away** | “Build this week’s order dashboard as HTML, and have a second agent independently verify the total.” |

## Connectors

Everything you work in, connected once. Control sync scope per source and configure multiple accounts independently.

[![Jarvis Dark Mode Available connectors tab showing 20+ built-in connectors](docs/assets/en-connectors.png)](docs/assets/en-connectors.png)

| Source family | Examples |
| :--- | :--- |
| Mail &amp; planning | Gmail, IMAP, EML files, Calendar, Reminders |
| Notes &amp; collaboration | Apple Notes, Notion, Feishu, WeCom, GitHub |
| Messages &amp; meetings | Messages, WhatsApp, Just Press Record, Zoom, Tencent Meeting |
| Local activity | Browser history, app usage, X archive |
| Agent sessions | Codex, Remote Codex, Claude, Antigravity, Orca |
| Weather | Apple Weather via Shortcuts or a configured forecast source |

[Browse all bilingual setup guides →](connectors/CONNECTORS.md)　·　[Example snapshot template](macOS/Examples/reading-log.json)

## Native Audio &amp; Video

The best ideas rarely start in a doc. Powered by **Astra 6.3**, Jarvis listens directly to original audio — catching tone, pauses, and passing sparks during lunch breaks or meetings — then files them automatically into the right project.

[![Astra 6.3 listening directly to lunch-break audio and auto-filing an idea into Kitchen Prep](docs/assets/en-audio.png)](docs/assets/en-audio.png)

- **Hears tone, not just text** — understands hesitation, emphasis, and excitement straight from raw audio.
- **Auto-filed to active projects** — a passing remark about rainy-day hot soup automatically lands inside **Kitchen Prep** alongside linked context.
- **Built for real workflows** — works seamlessly with Just Press Record memos, Zoom, and Tencent Meeting audio/video.

## Dreaming

While you focus on your work, Jarvis dreams in the background — turning scattered chats, emails, memos, and commits into connected long-term memory.

![How Jarvis Works: Connectors → Local Index → Background Dreaming → Memory, To-do & Multi-Agent Work](docs/assets/en-architecture.png)

| Stage | What happens |
| :--- | :--- |
| **First Dream** | Indexes records within your selected scope on a unified timeline, highlights recent activity, and links related people, projects, and events. |
| **Draft and verify** | Saves cards in batches, then runs a verification pass to check evidence, deduplicate, and reconcile conflicting details. |
| **Ongoing sync** | Checks for new or revised records every two hours by default. Adjust the interval in Dreaming. After a long absence, Jarvis prioritizes the last 48 hours. |
| **Daily &amp; weekly briefs** | Summarizes what moved, what shipped, and what still needs follow-up — with full weekly history. |

### Not folders. People &amp; living projects.

Browse **People, Projects, Tasks, Knowledge, and Life**. Forget a project name? Jump into the **People** constellation and work backward from anyone involved. Open any project card to see owners, blockers, and linked tasks immediately.

<table>
<tr>
<td width="50%"><a href="docs/assets/en-people.png"><img src="docs/assets/en-people.png" alt="Dark Mode people constellation map centered on the user"></a></td>
<td width="50%"><a href="docs/assets/en-projects.png"><img src="docs/assets/en-projects.png" alt="Projects view showing Mobile Redesign and Kitchen Prep linked to tasks"></a></td>
</tr>
<tr><td><strong>People map</strong> · Re-enter any thread from a person</td><td><strong>Project threads</strong> · Owners &amp; blockers at a glance</td></tr>
</table>

## To-dos &amp; Work

A real assistant doesn’t stop at a checklist. Jarvis lines up what matters today in priority order — **tap the paper plane** to dispatch any task straight into **Work** with its context intact.

<table>
<tr>
<td width="50%"><a href="docs/assets/en-tasks.png"><img src="docs/assets/en-tasks.png" alt="Dark Mode to-do list prioritized for today with paper-plane handoff buttons"></a></td>
<td width="50%"><a href="docs/assets/en-handoff.png"><img src="docs/assets/en-handoff.png" alt="One-click task handoff sheet with Add to-do, Review today, and Hand off to Work actions"></a></td>
</tr>
<tr><td><strong>Prioritized to-dos</strong> · What can’t slip, in order</td><td><strong>One-click handoff</strong> · Straight into Work</td></tr>
</table>

### One builds. One audits. In sync.

Inside **Work**, **Codex** builds this week’s HTML order dashboard while **Claude Code** independently audits `orders.csv` side by side — syncing through the **Shared Board** so what lands in front of you is a verified deliverable, not a rough draft.

[![Work split-pane multi-agent collaboration: Codex builds the 1,248-order dashboard while Claude Code audits orders.csv](docs/assets/en-work.png)](docs/assets/en-work.png)

- **Chat, Terminal &amp; Desktop views** — follow progress conversationally, watch live terminal output, or hand off to desktop apps.
- **2- or 3-pane split views** — run multiple agents and terminals side by side with resizable dividers.
- **Collaboration groups &amp; shared board** — linked sessions exchange updates and verification receipts in real time.
- **Scoped memory controls** — choose **Work**, **Work &amp; life**, **Selected connectors**, or **Off** per thread, separate from file and terminal permissions.
- **Cross-host teams** · Ask Jarvis in Home to create a group, name its members and coordinate work through the board. Share only material intended for the group.
- **Local clients** · Work also supports a configured DeepSeek Harness (DSH) installation.

## Daily &amp; Weekly Review

End every evening knowing what moved, and every weekend seeing how far you came — with hourly cross-source heatmaps, completed tasks, daily notes, and automatic reports kept privately on your Mac.

<table>
<tr>
<td width="50%"><a href="docs/assets/en-review.png"><img src="docs/assets/en-review.png" alt="24-hour cross-source activity heatmap, completed tasks, and daily note"></a></td>
<td width="50%"><a href="docs/assets/en-brief.png"><img src="docs/assets/en-brief.png" alt="Daily brief and weekly reports history generated automatically at 10 PM"></a></td>
</tr>
<tr><td><strong>Daily rhythm</strong> · 24-hour cross-source heatmap</td><td><strong>Daily &amp; weekly briefs</strong> · Auto-generated at 10 PM</td></tr>
</table>

### Local-first &amp; privacy

- **Your memory store and indexes live locally on your Mac**, ready to inspect, edit, or delete anytime.
- **Per-source scope controls** decide exactly which accounts, folders, or records each connector reads.
- **Work memory stays cleanly separated** — private and frozen cards never leak into Work memory tools.
- **Independent permissions** for files, terminal access, and connectors let you turn access on or off at will.
- **Model and filter access** · Your selected model may receive task context. A paired filter can read pending records from selected sources. Model input hooks cover supported text paths only. Images, direct file access and realtime audio fall outside that scope.

## How to Install Jarvis

### 1. Download and move to Applications

Download [**Jarvis-1.06-75-macOS-arm64.zip**](https://github.com/sheepyedu/Jarvis/releases/download/v1.06/Jarvis-1.06-75-macOS-arm64.zip) from Releases, unzip it, and drag **`Jarvis.app`** into **Applications** (`/Applications`).

**1.06 (build 75)** · To check the ZIP before extracting it, run this command in your download folder and compare the SHA-256 digest.

```sh
shasum -a 256 Jarvis-1.06-75-macOS-arm64.zip
```

`b86e58302f21be08c077516f78edbba6ed63a005be9316b25ae1fb55670c8048`

### 2. First launch (unnotarized macOS app)

Because Jarvis is not yet Apple-notarized, macOS asks for a one-time confirmation on first launch (for example, *"Apple could not verify Jarvis"*, *"Unverified developer"*, or *"Jarvis is damaged"*). Pick either option:

- **Option 1 — System Settings (GUI)**
  1. Double-click `Jarvis.app` once and dismiss the dialog (**Done / OK**).
  2. Open **System Settings → Privacy &amp; Security** and scroll down to the **Security** section.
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
2. Open Jarvis, go to **Connectors → Available**, and connect your first everyday source (such as Codex, Feishu, Gmail, or Notion).
3. Start your first **Dreaming** run. Within minutes, browse the organized cards in **Memory** and refine anything directly in conversation.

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
<summary><strong>Run checks &amp; explore the source</strong></summary>

From the repository root, prepare the Python dependencies once, then run the offline checks with `./check`. No sign-in or previous app build is required.

```sh
(cd connectors && uv sync --locked --python 3.12 --managed-python)
./check
```

| Command | Coverage |
|---|---|
| `./check python` | Connectors, interrupted SQLite writes, retries, guide examples and remote protocol checks. Builds a temporary WeChat ZIP from source and checks the Swift index independently of local release archives. |
| `./check swift` | Update feed, message actions, native connectors, account isolation, linked tasks, transaction recovery Dreaming 2.0 recovery and local filtering. |
| `./check gui` | Transcript find, first-use tour layout and a to-do created, completed and reopened in three processes. Requires a logged-in macOS desktop session. |
| `./check build` | A disposable Debug build with full Xcode and zstd, signature verification and an embedded Python runtime check. Also checks remote teams, media and voice. |

The default runs `python swift`. Combine suites with `./check python swift gui`, or use `./check all` for all four [PR checks](.github/workflows/checks.yml). The summary distinguishes passes, failures and unselected checks. Any selected failure returns a nonzero exit code. When Command Line Tools is selected, checks fall back to the full Xcode in /Applications. Set `DEVELOPER_DIR` to select another full Xcode installation.

Checks use temporary home directories and synthetic inputs. Swift and GUI test executables isolate user preferences. The assistant subset covers accounts, transactions, recovery and scheduling. Run `bash macOS/Tools/check-assistant.sh` separately for the full assistant suite. The network-disabled to-do test prefills a title, sends clicks only to its own windows and verifies IDs, counts and completion of both linked records after restart. It excludes typing, live services and production app startup. The separate interactive chat window test uses the system clipboard and stays outside these suites.

| Area | Entry points |
| :--- | :--- |
| Native app | [SwiftUI shell](macOS/Jarvis/JarvisApp.swift) · [Store](macOS/Jarvis/JarvisStore.swift) |
| Dreaming | [Scheduler](macOS/Jarvis/DreamRuntime.swift) · [First-pass index](macOS/Jarvis/FirstDreamIndex.swift) · [Batch receipts](macOS/Jarvis/FirstDreamBatches.swift) |
| Agent tools | [MCP](macOS/Jarvis/JarvisMCP.swift) · [Memory tools](macOS/Jarvis/MemoryTools.swift) · [Work access](macOS/Jarvis/WorkMemory.swift) |
| Sources | [Python adapters](connectors/jarvis_connectors/) · [Extra sources](macOS/Resources/JarvisID/connector_sources.py) · [Directory service](macOS/Tools/Exchange/) |
| Remote &amp; hooks | [Remote runtime](macOS/Resources/JarvisRemote/) · [Hook registry](macOS/Jarvis/JarvisHooks.swift) · [Privacy filter](connectors/jarvis_connectors/filter_gate.py) |
| Tests | [Connector tests](connectors/tests/) · [macOS tools](macOS/Tools/) |

</details>

## E2E sandbox

[Run the isolated test app](e2e-sandbox/README.md) with synthetic data, virtual permissions and local simulators. The ten scenarios cover Dreaming, chat, duplex voice, connector privacy, remote collaboration and the release boundary. The test app has its own bundle identifier. Production builds exclude the sandbox controls.

## License

Jarvis is available under the [MIT License](LICENSE). Bundled third-party software retains its own licenses. See [third-party notices](THIRD_PARTY_NOTICES.md).

<p align="center"><a href="https://github.com/sheepyedu/Jarvis/releases/tag/v1.06">Release notes</a>　·　<a href="https://github.com/sheepyedu/Jarvis/issues">Report an issue</a>　·　<a href="README.zh-CN.md">简体中文</a></p>
