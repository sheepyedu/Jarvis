# Chat and Work checks

Run from the macOS project folder. Tests use a temporary home, an offscreen window and synthetic CLI replies. The drag test sends mouse events directly to its own transparent window. It does not send system-wide events.

```sh
Tools/check-work-chat.sh --drag
bash Tools/check-chat-stream.sh
bash Tools/check-work-rendering.sh
bash Tools/check-message-actions.sh
bash Tools/check-transcript-find.sh
bash Tools/check-timing-people.sh
```

For video decoding, set `JARVIS_SAMPLE_VIDEO` to a short local MP4 fixture before running the first script. The test captures the first frame and checks AVFoundation playback support. Use synthetic material for any screenshots you intend to share.

The chat tests create four PDFs and four images in a second synthetic project to check streaming links, preview windows and file access boundaries.

## Installed Codex CLI

```sh
fixture=$(mktemp -d)
JARVIS_TEST_COPY="$fixture" Tools/check-work-chat.sh --drag
/usr/bin/python3 Tools/check-codex-input.py "$fixture/check"
/usr/bin/python3 Tools/check-codex-input.py --goal "$fixture/check"
/usr/bin/python3 Tools/check-codex-input.py --home "$fixture/check"
```

The loopback server returns a fixed Responses API exchange. The Home case verifies a native goal, a confirmed local schedule and the completion receipt in one turn. These checks cover the installed CLI and Jarvis RPC bridge, including goal activation, prior context, completion, resuming the persisted thread and clearing it. They do not check remote availability or model quality. The normal test suite separately exercises pause, resume, controls, usage and multiple turns with a test double.

## Page benchmark

Pass an isolated `ChatLog` JSON object with unique message IDs. Keep private samples out of the source tree and report directory.

```sh
Tools/check-work-chat.sh --bench "$CHAT_FIXTURE" >timing.csv 2>tail.log
```

Each run reports three cycles, including cold layout and warm switching. Each cycle visits the main screens, the memory categories, Work chat, terminal and Desktop, then a twelvefold expanded transcript. The timer covers route changes through the next forced layout and transaction flush. Main-thread stalls are sampled for 400 ms, and peak RSS covers only the host process. Network data loading, Desktop discovery and interactive terminals are excluded. A positive tail gap means there is content below the viewport.
