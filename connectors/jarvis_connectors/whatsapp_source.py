"""WhatsApp local text snapshot exposed as Jarvis Items."""

import json

from .messages_source import MessagesSource
from .whatsapp import Problem, WhatsAppConnector


class WhatsAppSource(MessagesSource):
    def __init__(self, connector=None):
        self.connector = connector or WhatsAppConnector()

    def identity(self):
        if not self.connector.settings.exists():
            raise Problem("not_bound")
        return "whatsapp:" + json.loads(self.connector.settings.read_text())["source"]
