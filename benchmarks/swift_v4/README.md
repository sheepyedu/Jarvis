# Swift V4 offline evaluation

Run `bash macOS/Tools/check-dream2.sh` from the repository root in an isolated profile for the deterministic tests. The test-only build resolves Codex to `mock-assistant.py`. The fake writer calls the real Swift stdio tools and extracts final clauses from synthetic bilingual documents. It never receives the evaluation questions or a gold answer key. This measures transport, evidence binding, writes, reloading and retrieval. It does not estimate an LLM's reasoning quality.

With authorized frozen inputs, run `bash benchmarks/swift_v4/run.sh /absolute/path/to/gen_v106` on macOS 26 with Xcode and the locked connector environment. The wrapper uses a temporary profile, runs the synthetic suite and then evaluates the frozen corpus. The evaluation checks the SHA-256 of each bank, manifest and database against the inherited 1.06 lock. SQLite opens the source in read-only immutable mode. No credentials or models are used.

The frozen run feeds canonical source text directly to the production in-memory segment ranker. It measures retrieval independently of new file extraction, redaction and authorization. Each original question is one unexpanded query. Only document ordinals, half-open Unicode scalar offsets and timings return to the scorer. Swift Character offsets are converted on the exact original strings. The scorer separately retains the evidence windows and counts complete containment. It prints aggregate counts only.

| Column | Meaning |
| --- | --- |
| with_evidence | Questions with at least one gold interval / all questions |
| R@1, R@5 | Recalled distinct question–document pairs / target pairs |
| span@5 | Gold intervals wholly contained in a returned passage / gold intervals |
| all@5 | Questions with all evidence returned / questions with evidence |
| legacy_visible | Gold intervals visible in the original first and last 800 characters, ignoring other losses |
| p95_ms | Nearest-rank p95 of warm query and passage extraction times for evidence-bearing questions |
| wall_s | Per-group elapsed time including verification, input and indexing |

The public [1.06 audit](../generalization_v106/README.md) reproduces historical scores. Rebuilding historical model runs requires the original tag and dependencies. This regression set was used during development. New generalization claims require a new holdout.
