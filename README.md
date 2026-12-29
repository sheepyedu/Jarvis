<p align="center"><strong>English</strong>　 · 　<a href="README.zh-CN.md">简体中文</a></p>

# Oddot · 奇异点

Organize local records, build long-term memory and follow up on tasks with Work. Connect an iPhone over your local network or a self-hosted relay. Sync Apple Watch recordings and tasks over iCloud.

![Oddot · 奇异点 · macOS](docs/assets/en-cover.png)

<p align="center">
  <a href="docs/UPGRADE.zh-CN.md"><strong>Upgrade checklist (中文)</strong></a>　·
  <a href="#new-in-103">New in 1.03</a>　·
  <a href="#why-oddot">Highlights</a>　·
  <a href="#connectors">Connectors</a>　·
  <a href="#native-audio--video">Native Audio</a>　·
  <a href="#dreaming">Dreaming</a>　·
  <a href="#to-dos--work">To-dos &amp; Work</a>　·
  <a href="#daily--weekly-review">Review</a>　·
  <a href="#how-to-install-oddot">Install</a>　·
  <a href="#build-from-source">Build</a>
</p>

> [!IMPORTANT]
> **The host requires an Apple Silicon Mac running macOS 26 or later.** Oddot uses **Codex CLI** to power its core agent — an active **Codex subscription** is recommended for the best Home chat, background Dreaming, and automation experience.

## Why Oddot

| Capability | What sets it apart |
| :--- | :--- |
| **Proactive before you ask** | Never set a manual reminder. Oddot catches deadlines straight from your mail and chats and surfaces timely alerts automatically. |
| **All-in-one connectors** | Feishu, Gmail, Notion, GitHub, Calendar, WhatsApp, Messages, meetings, browser history, and Codex / Claude sessions — unified in one place. |
| **Native audio &amp; video (Astra 6.3)** | Listens directly to raw audio for tone, hesitation, and fleeting ideas — not just rigid transcripts — and files insights straight into your projects. |
| **Background Dreaming &amp; living memory** | Every 2 hours, Oddot quietly links people, projects, and commitments into editable local memory and an interactive People Map. |
| **To-dos and Work drafts** | Review tasks in priority order. Click the paper plane to preview your Work draft and choose which links and sources to include. |
| **Daily &amp; weekly review** | 24-hour cross-source activity heatmap plus automated daily and weekly briefs — all private on your Mac. |

## New in 1.03

Use chat, tasks, Work and memory on iPhone through your own relay. Oddot Pulse exchanges Watch tasks and recordings with the Mac over iCloud Drive.

| Platform | Build directory | Guide |
| --- | --- | --- |
| Mac | [macOS/](macOS/) | [Install and pair](macOS/RELEASE-1.03.md) |
| iPhone | [ios/](ios/) | [Launch and sync](ios/RELEASE-1.03.md) |
| Apple Watch | [watchOS/](watchOS/) | [Tasks and recordings](watchOS/RELEASE-1.03.md) |
| Relay | [relay/](relay/) | [Deploy and configure push](relay/RELEASE-1.03.md) |

Simulator builds run only in simulators. Configure signing and capabilities for physical devices. The default relay queue does not deliver lock screen notifications.

## New in 1.02

| What you want to do | Where to start |
| :--- | :--- |
| **Work on a server** | Add an SSH host in **Settings → Remote Servers**. Pick the host and project folder in Work chat or Terminal. Remote sessions have no access to your Mac’s memory tools. Share task updates through a group and its board. |
| **Find a remote conversation** | Connect [Remote Codex](macOS/Resources/Guides/codex-remote/en-human.md) separately. Choose `~/.codex` on the host or a custom directory. Oddot syncs conversation text incrementally and keeps remote references for attachments. |
| **Connect WeCom** | [Scan the bot authorization code](macOS/Resources/SourceGuides/wecom/en-human.md) on your phone. To-dos are selected initially. You can also select calendars, scheduled meetings, document indexes and bot session metadata. Employee chat text stays in WeCom. |
| **Talk to Oddot** | Choose Codex realtime or local speech in **Settings → Voice**, then start a conversation in Home. Interrupt playback to ask a follow-up. Local speech handles recognition and synthesis on your Mac. Your selected model still generates replies. |
| **Manage privacy and test hooks** | Open **Connectors → Hook**. Pair a trusted local program under **Privacy filter** to check selected records before storage. **Hook tests** lets you observe events or try a model input sample. Tests are off by default and reset when you quit. |

## Ahead Before You Ask

Skip copying and pasting background context. Ask who’s still blocking tomorrow’s mobile redesign review — Oddot pulls blockers and deadlines across Feishu, Gmail, Notion, GitHub, and Calendar while proactively flagging a supplier contract due at 5 PM today.

[![Reviewing preparations for a gallery opening](docs/assets/en-chat.png)](docs/assets/en-chat.png)

| Use case | Try asking |
| :--- | :--- |
| **Unblock a review** | “Before tomorrow’s mobile redesign review, who’s still blocking us? Flag anything unconfirmed.” |
| **Reconcile memory** | “Do these two notes on the purchasing budget conflict? Show me the differences before merging.” |
| **Scheduled briefings** | “Every weekday at 9 AM, list everything waiting on someone else in priority order.” |
| **Ship straight away** | “Build this week’s order dashboard as HTML, and have a second agent independently verify the total.” |

## Connectors

Everything you work in, connected once. Control sync scope per source and configure multiple accounts independently.

[![Available connectors in dark mode](docs/assets/en-connectors.png)](docs/assets/en-connectors.png)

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

The best ideas rarely start in a doc. Powered by **Astra 6.3**, Oddot listens directly to original audio — catching tone, pauses, and passing sparks during lunch breaks or meetings — then files them automatically into the right project.

[![Voice conversation in dark mode](docs/assets/en-audio.png)](docs/assets/en-audio.png)

- **Hears tone, not just text** — understands hesitation, emphasis, and excitement straight from raw audio.
- **Auto-filed to active projects** — a passing remark about rainy-day hot soup automatically lands inside **Kitchen Prep** alongside linked context.
- **Built for real workflows** — works seamlessly with Just Press Record memos, Zoom, and Tencent Meeting audio/video.

## Dreaming

While you focus on your work, Oddot dreams in the background — turning scattered chats, emails, memos, and commits into connected long-term memory.

![How Oddot Works: Connectors → Local Index → Background Dreaming → Memory, To-do & Multi-Agent Work](docs/assets/en-architecture.png)

| Stage | What happens |
| :--- | :--- |
| **First Dream** | Indexes records within your selected scope on a unified timeline, highlights recent activity, and links related people, projects, and events. |
| **Draft and verify** | Saves cards in batches, then runs a verification pass to check evidence, deduplicate, and reconcile conflicting details. |
| **Ongoing sync** | Checks for new or revised records every two hours by default. Adjust the interval in Dreaming. After a long absence, Oddot prioritizes the last 48 hours. |
| **Daily &amp; weekly briefs** | Summarizes what moved, what shipped, and what still needs follow-up — with full weekly history. |

**Dreaming** stays in the sidebar. If you skipped setup, review and confirm your sources first. Use ▶ to run a pass now, or open Dreaming from the moon icon when the sidebar is hidden. Browse, search and use Work while memories and to-dos are read-only. Pause the pass to edit.

New imports from authorized sources trigger a check. WeChat snapshots and exports, EML files and X archives also get checked for new or revised records predating your first pass. For a WeChat snapshot, review the chat selection and turn on **Include in Dreaming and Home search** in Connectors.

### People and projects

In **Memory → People**, find someone on the network map or browse by project. A person counts as a project member if they link directly to the project or share a task with it. Private memories are hidden by default. Choose **Include private memories** to see links through private people, tasks and projects on this Mac. The setting turns off when you leave the project view. Frozen memories always stay hidden.

Select two or three projects and click an overlap on the Venn diagram to see who works on them together. Each person counts once. With A, B and C selected, the AB region includes people in A and B who are outside C. With more projects, expand any combination to see its members. Click a person to open their profile on the right.

<table>
<tr>
<td width="50%"><a href="docs/assets/en-people.png"><img src="docs/assets/en-people.png" alt="People map"></a></td>
<td width="50%"><a href="docs/assets/en-projects.png"><img src="docs/assets/en-projects.png" alt="Active projects and members"></a></td>
</tr>
<tr><td><strong>People map</strong> · Re-enter any thread from a person</td><td><strong>Project threads</strong> · Owners &amp; blockers at a glance</td></tr>
</table>

## To-dos &amp; Work

Click a to-do to inspect the task and its sources on the right. Click a highlighted time, person or project to jump to the relevant information. Cards matched by name alone stay out of the draft. Times mentioned in the text leave the scheduled deadline unchanged.

**Click the paper plane to preview a Work draft.** Start with the to-do itself, then choose whether to include linked details or sources. The preview updates as you choose. Confirm to open the exact text in a new local Work chat with Oddot memory access off. Existing drafts and attachments stay in place. Click Send in Work when ready. To attach the to-do to an Oddot chat, use the row’s More menu.

<table>
<tr>
<td width="50%"><a href="docs/assets/en-tasks.png"><img src="docs/assets/en-tasks.png" alt="Tasks by priority"></a></td>
<td width="50%"><a href="docs/assets/en-handoff.png"><img src="docs/assets/en-handoff.png" alt="A task attached to a conversation"></a></td>
</tr>
<tr><td><strong>To-dos</strong> · Review tasks in priority order</td><td><strong>Oddot chat</strong> · Attach a to-do to a chat draft</td></tr>
</table>

### Split-pane collaboration

One session checks the gallery layout while a second counts the prints and signs. You can also ask one agent to implement a task and another to review it.

[![Two Work panes for checking the exhibition layout and signage](docs/assets/en-work.png)](docs/assets/en-work.png)

- **Chat, Terminal &amp; Desktop views** — follow progress conversationally, watch live terminal output, or hand off to desktop apps.
- **2- or 3-pane split views** — run multiple agents and terminals side by side with resizable dividers.
- **Collaboration groups &amp; shared board** — linked sessions exchange updates and verification receipts in real time.
- **Scoped memory controls** — choose **Work**, **Work &amp; life**, **Selected connectors**, or **Off** per thread, separate from file and terminal permissions.
- **Cross-host teams** · Ask Oddot in Home to create a group, name its members and coordinate work through the board. Share only material intended for the group.
- **Local clients** · Work also supports a configured DeepSeek Harness (DSH) installation.

## Daily &amp; Weekly Review

End every evening knowing what moved, and every weekend seeing how far you came — with hourly cross-source heatmaps, completed tasks, daily notes, and automatic reports kept privately on your Mac.

<table>
<tr>
<td width="50%"><a href="docs/assets/en-review.png"><img src="docs/assets/en-review.png" alt="Hourly activity by source"></a></td>
<td width="50%"><a href="docs/assets/en-brief.png"><img src="docs/assets/en-brief.png" alt="Sample weekly brief"></a></td>
</tr>
<tr><td><strong>Daily rhythm</strong> · 24-hour cross-source heatmap</td><td><strong>Daily &amp; weekly briefs</strong> · Auto-generated at 10 PM</td></tr>
</table>

### Local-first &amp; privacy

- **Your memory store and indexes live locally on your Mac**, ready to inspect, edit, or delete anytime.
- **Per-source scope controls** decide exactly which accounts, folders, or records each connector reads.
- **Work memory stays cleanly separated** — private and frozen cards never leak into Work memory tools.
- **Independent permissions** for files, terminal access, and connectors let you turn access on or off at will.
- **Model and filter access** · Your selected model may receive task context. A paired filter can read pending records from selected sources. Model input hooks cover supported text paths only. Images, direct file access and realtime audio fall outside that scope.

## How to Install Oddot

Use the build from this branch or build from source below. The internal Mac build is 1.03 (74).

1. Save drafts, finish active work, pause scheduled sync and quit the previous app. Back up its entire local data folder.
2. Verify the distributor’s ZIP checksum and app signature, then move `Oddot.app` to Applications. Public distribution requires release signing and notarization.
3. First launch imports local history for the same Mac account. Original files stay in place. Preferences and the sidebar start fresh. Check memories, chats and Work before granting access again. Review Dreaming, scheduled jobs and SSH, then pair devices again.

### First use

1. Make sure **Codex CLI** is installed and signed in on your Mac (an active **Codex subscription** is recommended).
2. Open Oddot, go to **Connectors → Available**, and connect your first everyday source (such as Codex, Feishu, Gmail, or Notion).
3. Start your first **Dreaming** run. Within minutes, browse the organized cards in **Memory** and refine anything directly in conversation.

## Build from source

Requires an Apple Silicon Mac, macOS 26 or later, Xcode with the macOS 26 SDK, Homebrew, and Git. The build embeds a standalone Python 3.12 runtime from the checked-in lockfile.

```sh
# From this checkout’s root directory
brew install uv zstd
cd connectors
uv sync --locked --python 3.12 --managed-python
cd ../macOS
CONFIGURATION=Release ./build.sh
```

The built app is written to `macOS/.build/Derived/Build/Products/Release/Oddot.app`. Run `./build.sh` once before opening the Xcode project so the embedded connector runtime is ready.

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
| Native app | [SwiftUI shell](macOS/Oddot/OddotApp.swift) · [Store](macOS/Oddot/OddotStore.swift) |
| Dreaming | [Scheduler](macOS/Oddot/DreamRuntime.swift) · [First-pass index](macOS/Oddot/FirstDreamIndex.swift) · [Batch receipts](macOS/Oddot/FirstDreamBatches.swift) |
| Agent tools | [MCP](macOS/Oddot/OddotMCP.swift) · [Memory tools](macOS/Oddot/MemoryTools.swift) · [Work access](macOS/Oddot/WorkMemory.swift) |
| Sources | [Python adapters](connectors/oddot_connectors/) · [Extra sources](macOS/Resources/OddotID/connector_sources.py) · [Directory service](macOS/Tools/Exchange/) |
| Remote &amp; hooks | [Remote runtime](macOS/Resources/OddotRemote/) · [Hook registry](macOS/Oddot/OddotHooks.swift) · [Privacy filter](connectors/oddot_connectors/filter_gate.py) |
| Tests | [Connector tests](connectors/tests/) · [macOS tools](macOS/Tools/) |

</details>

## E2E sandbox

[Run the isolated test app](e2e-sandbox/README.md) with synthetic data, virtual permissions and local simulators. The ten scenarios cover Dreaming, chat, duplex voice, connector privacy, remote collaboration and the release boundary. The test app has its own bundle identifier. Production builds exclude the sandbox controls.

## License

Oddot is available under the [MIT License](LICENSE). Bundled third-party software retains its own licenses. See [third-party notices](THIRD_PARTY_NOTICES.md).

[Mac release notes](macOS/RELEASE-1.03.md) · [Upgrade checklist (中文)](docs/UPGRADE.zh-CN.md) · [简体中文](README.zh-CN.md)
