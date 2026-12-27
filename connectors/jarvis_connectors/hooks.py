"""Thread-safe lifecycle hooks. Registration uses copy-on-write snapshots."""

from threading import RLock


class FilterUnavailableError(RuntimeError):
    def __init__(self, code="filter_unavailable"):
        super().__init__(code)


class FilterPendingError(FilterUnavailableError):
    """An asynchronous plugin has not made a decision yet."""


class HookRegistry:
    """Callbacks run synchronously, outside the lock, in registration order.

    before_store receives (rows, source=..., scope=..., record_type=...) and
    returns the transformed iterable. Preserve record IDs. Notifications take
    keyword arguments and cannot invalidate an already committed transaction.
    """

    names = frozenset(
        (
            "connector.before_store",
            "connector.after_sync",
            "dream.before_pass",
            "dream.after_commit",
            "work.before_dispatch",
            "work.after_result",
        )
    )

    def __init__(self):
        self._lock = RLock()
        self._handlers = {name: () for name in self.names}

    def register(self, name, handler):
        if not callable(handler):
            raise TypeError("handler")
        with self._lock:
            handlers = self._handlers[name]
            if handler not in handlers:
                self._handlers[name] = handlers + (handler,)
        return lambda: self.unregister(name, handler)

    def unregister(self, name, handler):
        with self._lock:
            self._handlers[name] = tuple(
                h for h in self._handlers[name] if h != handler
            )

    def active(self, name):
        return bool(self._handlers[name])

    def transform(self, name, rows, **context):
        for handler in self._handlers[name]:
            rows = handler(rows, **context)
        return rows

    def emit(self, name, **context):
        for handler in self._handlers[name]:
            try:
                handler(**context)
            except Exception:
                # A failed notification must not turn a commit into a retry.
                if name != "connector.after_sync":
                    raise


registry = HookRegistry()


def after_sync(source, **summary):
    if registry.active("connector.after_sync"):
        registry.emit("connector.after_sync", source=source, **summary)
