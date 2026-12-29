"""Explicit model configuration. No account files or backend settings are read."""

from collections.abc import Awaitable, Callable
from pathlib import Path
from typing import Literal, Self

from pydantic import (
    BaseModel,
    ConfigDict,
    Field,
    SecretStr,
    field_validator,
    model_validator,
)


class ModelSettings(BaseModel):
    model_config = ConfigDict(extra="forbid", frozen=True, str_strip_whitespace=True)
    model: str = Field(min_length=1)
    api_key: SecretStr | None = Field(default=None, min_length=1)
    # Opt in explicitly. Only the Codex binary opens its own credential file.
    codex_login: Path | None = Field(default=None, exclude=True, repr=False)
    effort: Literal["high", "medium"] = "high"
    authorize: Callable[[], None] | None = Field(default=None, exclude=True, repr=False)
    account: str | None = Field(default=None, exclude=True, repr=False)
    bind_owner: Callable[[str], None] | None = Field(default=None, exclude=True, repr=False)
    compact_at: int = Field(default=222000, ge=20000, le=222000)
    brief: str = Field(default="", exclude=True, repr=False)
    observe: Callable[[dict], None] | None = Field(default=None, exclude=True, repr=False)
    completion: Callable[[dict], Awaitable[dict]] | None = Field(
        default=None, exclude=True, repr=False
    )
    base_url: str = "https://ark.cn-beijing.volces.com/api"

    @field_validator("base_url")
    @classmethod
    def validate_base(cls, value: str) -> str:
        from urllib.parse import urlsplit

        url = urlsplit(value)
        if not url.hostname or url.username or url.password or url.query or url.fragment:
            raise ValueError("Use a plain API base URL without credentials, query or fragment")
        if url.scheme != "https" and not (
            url.scheme == "http" and url.hostname in {"localhost", "127.0.0.1", "::1"}
        ):
            raise ValueError("Use HTTPS or a local loopback endpoint")
        return value.rstrip("/")

    @model_validator(mode="after")
    def provider(self) -> Self:
        if sum(v is not None for v in (self.api_key, self.completion, self.codex_login)) != 1:
            raise ValueError("Specify exactly one of callback, API key or Codex login")
        return self

    def record(self, **metrics):
        if self.observe:
            self.observe(metrics)
