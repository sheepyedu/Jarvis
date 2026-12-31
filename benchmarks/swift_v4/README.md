# Swift V4 offline evaluation

Run `bash macOS/Tools/check-dream2.sh` from the repository root in an isolated profile for the deterministic tests. The test-only build resolves Codex to `mock-assistant.py`. The fake writer calls the real Swift stdio tools and extracts final clauses from synthetic bilingual documents. It never receives the evaluation questions or a gold answer key. This measures transport, evidence binding, writes, reloading and retrieval. It does not estimate an LLM's reasoning quality.

On macOS 26 with Xcode and the locked connector environment, run `bash benchmarks/swift_v4/run.sh` for the full synthetic suite. The wrapper builds a temporary test executable with an isolated profile. No credentials or models are used.

`stress.py` gives the ranker only the question, a shared neutral filename and the document bodies in shuffled order. The scorer keeps the expected revision, identifier and Unicode scalar offsets. The first set uses seed 1077631, with a long current clause, withdrawn draft, repeated circular and near-identical ID per case. It includes 96 answerable and 32 unknown-ID questions. The second set uses seed 1077632 for 48 questions with a short current notice and longer distractions. Each combines English and Chinese sources and queries in both directions. The test requires complete evidence within five hits, no foreign identifiers, empty unknown-ID results and first place for same-language updates. Cross-language ordering is reported separately. These tests measure passages returned, without judging a generated answer.

With authorized frozen inputs, run `bash benchmarks/swift_v4/run.sh /absolute/path/to/gen_v106` to also evaluate the frozen corpus. The evaluation checks the SHA-256 of each bank, manifest and database against the inherited 1.06 lock. SQLite opens the source in read-only immutable mode.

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

## Local original-file readback

Run `bash benchmarks/swift_v4/pool.sh "$CORPUS"` on macOS with an absolute path to an authorized local input folder. Use a temporary HOME, CFFIXED_USER_HOME and TMPDIR outside the input folder. The wrapper compiles the desktop Swift sources in scratch space. Its test process uses a second temporary profile, denies network access, launches no child processes and permits writes only under its own scratch directory. A normal exit or error removes the disposable library and parser diagnostics. Keep the scratch area private and allow several GiB each for memory and disk.

The test imports all regular files except Finder metadata and skips symbolic links. It verifies copies through the material store, extracts line-screened evidence and builds one in-memory FTS5 index. Every indexed source must pass an exact midpoint window check. Each probe uses a quoted 64-character slice around that midpoint with line breaks replaced by spaces and edge ASCII words stripped. If this leaves no searchable terms it uses the opening 64 characters. Ranking uses the production search function with five results. Metrics count returned sources, original file at ranks one and five, and whether the matched segment contains the original midpoint. The reported repeated probes are identical probe strings, independent of file identity. Probe text, titles and references stay in memory.

A decoded image, a readable PDF with no text layer and a restricted PDF are reported separately from extraction failures. An import discrepancy, unclassified parse failure, window mismatch, index count mismatch or empty search result fails the run. A different file ranked first is recorded as a retrieval miss. The task measures self-retrieval under duplication, separate from the question-based benchmarks above. See the [full local run](../../docs/SWIFT_V4_POOL_REPORT.md).
