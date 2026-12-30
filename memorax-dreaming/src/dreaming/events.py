"""Selected Responses text/tool items accepted by TaskSnapshot.from_items."""

from __future__ import annotations

import json
from math import isfinite
from typing import Annotated, Literal, Self

from pydantic import (
    AfterValidator,
    BaseModel,
    BeforeValidator,
    ConfigDict,
    Field,
    JsonValue,
    RootModel,
    model_validator,
)

MAX_TEXT_CHARS = 128_000

Identifier = Annotated[str, Field(min_length=1, max_length=255, pattern=r"\S")]
ItemIdentifier = Annotated[str, Field(min_length=1, max_length=512, pattern=r"\S")]


def _omit_instead_of_null(value: object) -> object:
    if value is None:
        raise ValueError("optional fields must be omitted instead of null")
    return value


# Omitted optional fields use their default; an explicit JSON null is rejected.
OmitNull = BeforeValidator(_omit_instead_of_null)


def _bounded_text(value: str) -> str:
    # The plugin's JavaScript string limit counts UTF-16 code units.
    if len(value.encode("utf-16-le")) // 2 > MAX_TEXT_CHARS:
        raise ValueError("item text exceeds the character limit")
    return value


ItemText = Annotated[str, Field(max_length=MAX_TEXT_CHARS), AfterValidator(_bounded_text)]


def canonical_json_bytes(model: BaseModel | dict[str, object]) -> bytes:
    """Serialize present values deterministically, preserving explicit JSON null."""
    value = (
        model.model_dump(mode="json", exclude_unset=True) if isinstance(model, BaseModel) else model
    )
    return json.dumps(
        value,
        ensure_ascii=False,
        separators=(",", ":"),
        sort_keys=True,
        allow_nan=False,
    ).encode("utf-8")


class _StrictModel(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True, allow_inf_nan=False)


class InputText(_StrictModel):
    type: Literal["input_text"]
    text: ItemText


class OutputText(_StrictModel):
    type: Literal["output_text"]
    text: ItemText


class UserMessage(_StrictModel):
    id: Annotated[ItemIdentifier | None, OmitNull] = None
    type: Literal["message"]
    role: Literal["user"]
    content: list[InputText] = Field(min_length=1)


class AssistantMessage(_StrictModel):
    id: Annotated[ItemIdentifier | None, OmitNull] = None
    type: Literal["message"]
    role: Literal["assistant"]
    phase: Literal["commentary", "final_answer"]
    content: list[OutputText] = Field(min_length=1)


class FunctionCall(_StrictModel):
    id: Annotated[ItemIdentifier | None, OmitNull] = None
    type: Literal["function_call"]
    call_id: ItemIdentifier
    name: Identifier
    namespace: Annotated[Identifier | None, OmitNull] = None
    arguments: ItemText


class CustomToolCall(_StrictModel):
    id: Annotated[ItemIdentifier | None, OmitNull] = None
    type: Literal["custom_tool_call"]
    call_id: ItemIdentifier
    name: Identifier
    input: ItemText


class ToolOutput(_StrictModel):
    id: Annotated[ItemIdentifier | None, OmitNull] = None
    type: Literal["function_call_output", "custom_tool_call_output"]
    call_id: ItemIdentifier
    output: ItemText


def _bounded_json(value: JsonValue) -> JsonValue:
    if isinstance(value, str):
        _bounded_text(value)
    elif isinstance(value, float) and not isfinite(value):
        raise ValueError("item values must contain finite JSON numbers")
    elif isinstance(value, list):
        for entry in value:
            _bounded_json(entry)
    elif isinstance(value, dict):
        for key, entry in value.items():
            _bounded_text(key)
            _bounded_json(entry)
    return value


BoundedJson = Annotated[JsonValue, AfterValidator(_bounded_json)]
JsonObject = Annotated[dict[str, JsonValue], AfterValidator(_bounded_json)]
SearchStatus = Annotated[str, Field(min_length=1, max_length=32, pattern=r"\S")]


class WebSearchCall(_StrictModel):
    id: Annotated[ItemIdentifier | None, OmitNull] = None
    type: Literal["web_search_call"]
    status: Annotated[SearchStatus | None, OmitNull] = None
    action: JsonObject


class _ToolSearch(_StrictModel):
    id: Annotated[ItemIdentifier | None, OmitNull] = None
    status: Annotated[SearchStatus | None, OmitNull] = None
    execution: Annotated[Literal["server", "client"] | None, OmitNull] = None
    call_id: ItemIdentifier | None = None

    @model_validator(mode="after")
    def validate_client_identity(self) -> Self:
        if self.execution == "client" and self.call_id is None:
            raise ValueError("client-executed tool search requires call_id")
        return self


class ToolSearchCall(_ToolSearch):
    type: Literal["tool_search_call"]
    arguments: BoundedJson


class ToolSearchOutput(_ToolSearch):
    type: Literal["tool_search_output"]
    tools: list[JsonObject]


class Message(RootModel[Annotated[UserMessage | AssistantMessage, Field(discriminator="role")]]):
    """Name the role union so OpenAPI's outer discriminator maps to a schema reference."""

    @property
    def type(self) -> Literal["message"]:
        return self.root.type


ResponseItem = Annotated[
    Message
    | FunctionCall
    | CustomToolCall
    | ToolOutput
    | WebSearchCall
    | ToolSearchCall
    | ToolSearchOutput,
    Field(discriminator="type"),
]
