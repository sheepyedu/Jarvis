# Proposal for a separate classifier trained on frozen Nano features

[简体中文](FINETUNE.zh-CN.md) · [Current API and detection flowchart](README.md)

**Design only.** The current engine supports single-span `learn` and rejects `finetune` requests. Closing the batch discards row labels and session hints. Explicitly saved [clip hints](REVIEW_MEMORY.md) persist across batches and never enter training. Neither the review list nor a `.plocal` profile contains source text for retraining.

## Goal

A number can be an account or an ordinary reference. Users could train a personal classifier on previously uncertain messages they have labeled and approved for training. Once enabled, it would make the first assessment of new messages flagged for review. Nano would supply features. Nano, Large, their classification layers, strong rules and all 768 existing deltas would stay fixed. Disabling or removing the personal model would restore the original path.

## Training eligibility

| Human action | Proposed use |
| --- | --- |
| Confirm private or non-private and consent to training | Include in the preview as a positive or negative example |
| Defer, leave unreviewed, rely on a machine label or encounter a detection error | Exclude entirely. Never infer a negative label |
| Change or undo a label, or withdraw permission | Rebuild the preview and invalidate candidates based on stale state |
| Expand context | Help the reviewer only. Keep neighbors out of both the target text and the training set |

The first version would classify **whole messages**. A positive label means at least one private value is present. It cannot label every token as private. The current detector would continue to locate spans for masking. Span corrections would stay separate. Before clearing the batch, the user would confirm which rows may be used, for what purpose and how many.

## Candidate architecture and training

1. Reuse the pinned tokenizer and Nano with 256-token windows and 64-token overlap. Exclude special tokens, count each overlapping position once and mean-pool valid vectors from the target message into 384 features. Stop training on empty inputs or invalid features.
2. Initialize fresh weights for a `384 → 32 → 1` classifier with a tanh hidden layer and a single privacy score. Including biases, this is 12,353 parameters or 49,412 bytes in float32, before metadata and runtime overhead. Keep these weights separate throughout.
3. Set a reproducible seed. Deduplicate and keep near duplicates together before splitting by conversation or time. Train with class-weighted binary cross-entropy and stop early based on validation performance. Keep the previous version if samples are scarce, only one class is present or independent validation is impossible.
4. Validate locally and set separate thresholds for private and non-private recommendations on held-out data. Once validated and enabled by the user, the classifier would assess every review item first. Scores meeting either threshold yield the corresponding recommendation. Scores between the thresholds, an unavailable model or an inference error route the item to a person. Recommendations cannot become training labels on their own, override strong rules, authorize release or send messages.

## Proposed API

This draft references a batch in the current session to avoid placing chat text, names or paths in commands or logs.

```json
{
  "action": "finetune",
  "batch_id": "demo-batch",
  "revision": 7,
  "label_revision": 3,
  "dry_run": true
}
```

- Default to a preview. Validate consent, model and label revisions, duplicate or conflicting labels and data sufficiency. Report only class counts, exclusion reasons, split counts and a preview ID.
- After confirmation, submit `dry_run: false` with the same preview ID and revisions. Stale inputs, invalid data, failure or cancellation must leave the active model untouched. Success produces a candidate for evaluation.
- Provide separate inspect, activate, rollback and delete operations. Bind candidates to Nano and tokenizer hashes, the feature algorithm and the parameter format version. Activate atomically and keep one prior version for rollback. Treat personal weights as sensitive. Keep them in memory by default and require separate consent and encryption for persistence. Exclude text, surrounding messages and intermediate features from exports.
- Existing `.plocal` files remain specific to `learn`. On withdrawal, disable affected versions and retrain only with remaining authorized examples.

## Evaluation and integration order

1. **Offline evaluation.** Compare the baseline, current feedback and independent classifier on the same held-out data. Report misses, false positives, review volume, private items found at a fixed review budget, latency and peak memory. Sample “no evidence” rows as well as review items to avoid undercounting misses. Test offline operation, withdrawal, version mismatch, corrupt files and rollback.
2. **Model input.** After validation, propose a separate opt-in [Jarvis text hook](../../docs/hooks.md) at `model.input`. Default to off and let users choose the scope. Test field coverage, redaction and deadlines with invented inputs. When protection is active, block submission on error, timeout or unresolved review. Handle human review outside the hook.
3. **Before storage.** Evaluate `connector.before_store` separately. The current [Python filter contract](../../connectors/jarvis_connectors/filter_gate.py) uses `X-Keep` to select an ordered subset of unchanged rows. It cannot replace message bodies. Keep pending and rejected rows out of publication. The browser `/api` does not implement this protocol.
4. **Other media.** Images, live audio and file uploads follow separate paths. Coverage would require local extraction, scoped consent and tests that block unsafe uploads before transmission.
