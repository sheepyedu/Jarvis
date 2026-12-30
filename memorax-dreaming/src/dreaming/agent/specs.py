"""Dynamic tool declarations shared by the Codex research contexts."""

S = {"type": "string"}
I = {"type": "integer"}
A = {"type": "array", "items": I}


def tool(name, description, properties, required=()):
    return {
        "type": "function",
        "name": name,
        "description": description,
        "inputSchema": {
            "type": "object",
            "properties": properties,
            "required": list(required),
            "additionalProperties": False,
        },
    }
