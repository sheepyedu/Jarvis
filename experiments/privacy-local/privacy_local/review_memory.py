"""Optional batch-review hints. Never modify the model's decisions or spans."""

import secrets
import threading
import time

from .review_store import LABELS, tag
from .validation import InputError

OFFLINE = "记忆不可用，保留人工复核。请检查钥匙串和本地文件后重新评测。"
EXPIRED = "本批记忆已失效，请重新评测。"
IDLE_SECONDS = 15 * 60
MAX_CANDIDATES = 4096


class ReviewMemory:
    def __init__(self, store):
        self.store = store
        self.lock = threading.RLock()
        self.close()

    def close(self):
        with self.lock:
            self.batch = self.secret = None
            self.expires = 0
            self.tickets = {}
            self.session = {}
            self.saved = {}

    def expire(self):
        with self.lock:
            if self.batch and time.monotonic() >= self.expires:
                self.close()

    def _check(self, batch):
        self.expire()
        if not self.batch or batch != self.batch:
            raise InputError(EXPIRED)
        self.expires = time.monotonic() + IDLE_SECONDS

    def _state(self, token):
        if token in self.saved:
            return {"token": token, "scope": "saved", "label": self.saved[token]}
        return {"token": token, "scope": "session", "label": self.session.get(token)}

    def _suggest(self, text, result):
        current = result["current"]
        if (
            current["decision"] != "review"
            or current["strong"]
            or result["original"]["decision"] == "private"
        ):
            return []
        spans = [
            (a, b)
            for a, b in current["spans"]
            if 0 < b - a <= 512 and text[a:b].strip()
        ]
        if not spans:
            return []
        if len(spans) > 64:
            raise InputError("本批候选过多，请分批复核。")
        clips = [text[a:b] for a, b in spans]
        keys = [tag(self.secret, clip) for clip in clips]
        new_keys = set(keys).difference(self.tickets)
        if len(self.tickets) + len(new_keys) > MAX_CANDIDATES:
            raise InputError("本批候选过多，请分批复核。")
        saved = self.store.lookup(clips)
        # Random tickets let the page group duplicates without seeing any MACs.
        for key in new_keys:
            self.tickets[key] = secrets.token_urlsafe(18)
        hints = []
        for key, span, label in zip(keys, spans, saved, strict=True):
            token = self.tickets[key]
            if label is not None:
                self.saved[token] = label
                self.session.pop(token, None)
            else:
                self.saved.pop(token, None)
            hints.append({"span": span, **self._state(token)})
        return hints

    def _mark(self, request):
        clip = request.get("clip")
        token = self.tickets.get(tag(self.secret, clip))
        if not token or token != request.get("token"):
            raise InputError("请选择本批已检测的候选片段。")
        label, scope = request.get("label"), request.get("scope")
        if label not in (*LABELS, "forget") or scope not in ("session", "saved"):
            raise InputError("标注无效。")
        if scope == "saved":
            expected = self.saved.get(token)
            if label == "forget" and expected is None:
                raise InputError("该片段没有长期标注。")
            self.store.change(clip, None if label == "forget" else label, expected)
            self.session.pop(token, None)
            if label == "forget":
                self.saved.pop(token)
            else:
                self.saved[token] = label
        elif token in self.saved:
            raise InputError("请先移除长期标注，再作临时标注。")
        elif label == "forget":
            self.session.pop(token, None)
        else:
            self.session[token] = label
        return self._state(token)

    def call(self, engine, request):
        if not isinstance(request, dict):
            raise InputError("请求无效。")
        action = request.get("action")
        if action == "info":
            return {**engine.call(request), "reviewMemory": True}
        if action == "detect" and "batch" in request:
            result = engine.call(request)
            try:
                with self.lock:
                    self._check(request["batch"])
                    result["hints"] = self._suggest(request["text"], result)
            except InputError as exc:
                result["memoryError"] = str(exc)
            except Exception:  # no OS details or input in a response
                result["memoryError"] = OFFLINE
            return result
        if action not in ("review-open", "review-close", "review-mark"):
            return engine.call(request)
        with self.lock:
            if action == "review-open":
                self.close()
                self.batch = secrets.token_urlsafe(24)
                self.secret = secrets.token_bytes(32)
                self.expires = time.monotonic() + IDLE_SECONDS
                return {"batch": self.batch}
            self._check(request.get("batch"))
            if action == "review-close":
                self.close()
                return {}
            try:
                return self._mark(request)
            except InputError:
                raise
            except Exception:
                self.close()
                raise InputError(OFFLINE) from None
