"""Projected corrections of the two background classifier rows."""

import numpy as np

from .validation import InputError

HEAD_DIM = 384
MAX_NORM = 3.5
MAX_STEP = 2.0
MIN_LOGIT_CHANGE = 4.0
MIN_ALIGNMENT = 0.42


def normalized_scores(logits):
    # Log-odds of any privacy tag vs the background tag.
    return np.logaddexp.reduce(logits[:, 1:].astype(np.float64), axis=1) - logits[:, 0]


def local_shift(x, delta):
    """Apply a weight change only when the token features align with it."""
    shift = x @ delta
    size = np.linalg.norm(x, axis=1) * np.linalg.norm(delta)
    keep = (np.abs(shift) >= MIN_LOGIT_CHANGE) & (np.abs(shift) >= MIN_ALIGNMENT * size)
    return np.where(keep, shift, 0.0)


def update_row(old, features, score, positive, axes):
    """Projected binary cross entropy steps on -delta(W_O). Encoder stays frozen."""
    x = features.astype(np.float64)
    # Orthogonal projection avoids moving the output along common token directions.
    x -= (x @ axes.T) @ axes
    squared = np.einsum("ij,ij->i", x, x)
    w = old.copy()
    target = 1.0 if positive else 0.0
    current = score + local_shift(x, old)
    if not positive and (current < -3.7).all():
        return w
    # Retain most of the previous update's direction. This mitigates interference
    # between corrections without retaining examples or token representations.
    grad_x = x.copy()
    cap = MAX_STEP
    if np.linalg.norm(old) > 1e-8:
        v = old / np.linalg.norm(old)
        grad_x -= 0.88 * np.outer(x @ v, v)
        cap = MAX_STEP * 1.25
    for _ in range(40):
        logodds = score + x @ w
        # Move borderline examples past the inference guard without pushing
        # very low-scoring ones further than necessary.
        active = (
            logodds < np.maximum(0.5, np.minimum(2.2, score + 4.15))
            if positive
            else logodds > np.minimum(-4.8, np.maximum(-7.6, score - 4.15))
        )
        active &= squared > 1e-8
        if not active.any():
            break
        prob = 1 / (1 + np.exp(-np.clip(logodds[active], -60, 60)))
        # Normalize each per-token gradient and cap every step.
        grad = (target - prob) / np.maximum(squared[active], 1e-8)
        step = 4.0 * (grad @ grad_x[active]) / len(grad)
        norm = np.linalg.norm(step)
        if norm < 1.0e-10:
            break
        w += step * np.clip(norm, 0.035, 0.28) / norm
        w = old + (w - old) * min(1.0, cap / max(1.0e-10, np.linalg.norm(w - old)))
        w *= min(1.0, MAX_NORM / max(1.0e-10, np.linalg.norm(w)))
    if not np.isfinite(w).all():
        raise InputError("non_finite_update")
    return w
