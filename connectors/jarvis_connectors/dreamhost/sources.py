"""Freeze one selected local export. All offsets refer to this canonical text."""

from __future__ import annotations

import hashlib
import io
import json
import re
import zipfile
from dataclasses import dataclass
from pathlib import Path
from uuid import UUID


MAX_FILE = 25 * 1024**2
MAX_TEXT = 25_000_000
CHUNK = 1600
SECTION = 40 * CHUNK


def _stop(text, start, maximum, end):
    stop = min(end, start + maximum)
    if stop == end:
        return stop
    newline = text.rfind("\n", start + maximum // 2, stop)
    if newline >= 0:
        return newline + 1
    # Long unbroken rows: don't bisect an amount when a nearby break is possible.
    if text[stop] in "0123456789,.":
        back = stop
        while back > start and text[back - 1] in "0123456789,.":
            back -= 1
        while back < stop and text[back] in ".,":
            back += 1
        if back > start:
            return back
    return stop


def digest(data: bytes):
    return hashlib.sha256(data).hexdigest()


def _office(raw, suffix):
    with zipfile.ZipFile(io.BytesIO(raw)) as z:
        if (
            len(z.infolist()) > 5000
            or sum(e.file_size for e in z.infolist()) > 80 * 1024**2
        ):
            raise ValueError("Office archive too large")
        if suffix == ".docx":
            from defusedxml.ElementTree import fromstring

            body = fromstring(z.read("word/document.xml"))

            def text(node, deleted=False):
                kind = node.tag.split("}")[-1]
                if kind == "t" or (kind == "delText" and deleted):
                    return node.text or ""
                if kind == "delText":
                    return f"[DEL]{node.text or ''}[/DEL]"
                if kind in ("br", "cr", "tab"):
                    return "\t" if kind == "tab" else "\n"
                value = "".join(text(c, deleted or kind == "del") for c in node)
                if value and kind in ("ins", "del", "moveFrom", "moveTo"):
                    return f"[{kind.upper()}]{value}[/{kind.upper()}]"
                return value

            def blocks(parent):
                for node in parent:
                    kind = node.tag.split("}")[-1]
                    if kind in ("tbl", "p"):
                        yield kind, node
                    else:
                        yield from blocks(node)

            for i, (kind, node) in enumerate(blocks(body), 1):
                if kind == "tbl":
                    for j, row in enumerate(node.findall("{*}tr"), 1):
                        cells = [
                            " ".join(text(p) for p in c.iterfind(".//{*}p"))
                            for c in row.findall("{*}tc")
                        ]
                        if any(cells):
                            yield f"Table {i} · R{j}", "\t".join(cells)
                elif text(node).strip():
                    yield f"¶{i}", text(node)
            return
    from openpyxl import load_workbook
    from openpyxl.worksheet.formula import DataTableFormula

    # Keep formulas literally, never evaluate or silently replace them with blanks.
    book = load_workbook(
        io.BytesIO(raw), read_only=True, data_only=False, keep_links=False
    )
    cache = None
    try:
        cache = load_workbook(
            io.BytesIO(raw), read_only=True, data_only=True, keep_links=False
        )
        for sheet in book:
            if (sheet.max_column or 0) > 2048 or (sheet.max_row or 0) > 100_000:
                raise ValueError("Sheet dimensions too large")
            sheet.reset_dimensions()
            values = cache[sheet.title]
            values.reset_dimensions()
            for i, (row, stored) in enumerate(zip(sheet, values, strict=True), 1):
                if i > 100_000 or len(row) > 2048:
                    raise ValueError("Sheet dimensions too large")
                fields = []
                for c, v in zip(row, stored, strict=True):
                    if c.data_type == "f":
                        literal = getattr(c.value, "text", c.value)
                        if isinstance(c.value, DataTableFormula):
                            literal = (
                                "dataTable("
                                + ", ".join(f"{k}={v}" for k, v in c.value)
                                + ")"
                            )
                        if not isinstance(literal, str):
                            raise ValueError("Unsupported spreadsheet formula")
                        fields.append(
                            f"{c.coordinate}={literal} [cache={v.value if v.value is not None else 'uncached'}]"
                        )
                    elif c.value is not None:
                        fields.append(f"{c.coordinate}={c.value}")
                if fields:
                    yield f"{sheet.title}!{i}", f"[{sheet.title}] " + "\t".join(fields)
    finally:
        book.close()
        if cache is not None:
            cache.close()


def _html(source):
    from bs4 import BeautifulSoup

    tree = BeautifulSoup(source, "html.parser")
    for tag in tree(["script", "style", "template"]):
        tag.decompose()
    return tree.get_text("\n", strip=True)


def _structured(raw, suffix):
    # Some export tools write a JSON array as .jsonl or cut the last record.
    # Preserve malformed records and duplicate fields rather than losing evidence.
    def unique(pairs):
        if len(dict(pairs)) != len(pairs):
            raise ValueError("Duplicate field")
        return dict(pairs)

    def decode(text):
        json.loads(text, object_pairs_hook=unique)
        # Unescape strings without rewriting decimals, dates or exponents.
        if "\\u" not in text:
            return text
        result = re.sub(
            r'"(?:[^"\\]|\\.)*"',
            lambda m: json.dumps(json.loads(m[0]), ensure_ascii=False),
            text,
        )
        result.encode()
        return result

    source = raw.decode("utf-8-sig")
    try:
        return decode(source)
    except (ValueError, RecursionError):
        if suffix == ".json":
            return "[RAW_JSON]\n" + source
    rows = []
    for line in source.split("\n"):
        try:
            rows.append(decode(line) if line.strip() else line)
        except (ValueError, RecursionError):
            rows.append("[RAW_JSON] " + line)
    return "\n".join(rows)


def _blocks(raw, suffix):
    if suffix in (".md", ".txt", ".csv"):
        yield "UTF-8", raw.decode("utf-8-sig")
    elif suffix in (".xlsx", ".docx"):
        yield from _office(raw, suffix)
    elif suffix == ".html":
        yield "HTML", _html(raw.decode("utf-8-sig"))
    elif suffix in (".json", ".jsonl"):
        yield suffix, _structured(raw, suffix)
    elif suffix == ".eml":
        from email import policy
        from email.parser import BytesParser

        msg = BytesParser(policy=policy.default).parsebytes(raw)
        yield "Headers", "\n".join(f"{k}: {v}" for k, v in msg.items())
        for i, part in enumerate(msg.walk(), 1):
            if part.is_multipart():
                continue
            kind = part.get_content_type()
            if kind in ("text/plain", "text/html"):
                body = part.get_content()
                yield f"MIME {i}", _html(body) if kind == "text/html" else body
            else:
                yield f"MIME {i}", f"[UNPARSED_ATTACHMENT] {kind}"
    elif suffix == ".png" and raw.startswith(b"\x89PNG\r\n\x1a\n"):
        yield "p.1", None
    elif suffix == ".pdf":
        from pypdf import PdfReader

        reader = PdfReader(io.BytesIO(raw))
        # Some public PDFs carry a permissions dictionary but open without
        # credentials. Let the reader reject password-protected documents.
        if len(reader.pages) > 2000:
            raise ValueError("Oversized PDF")
        for i, page in enumerate(reader.pages, 1):
            text = page.extract_text()
            if not text.replace("\x00", "").strip():
                yield f"p.{i}", None
                continue
            yield f"p.{i}", text
    else:
        raise ValueError("Unsupported material format")


@dataclass(frozen=True)
class Material:
    title: str
    text: str
    anchors: tuple[tuple[int, str], ...]
    upstream: str
    section: int = SECTION
    chunk: int = CHUNK
    layout: int = 2
    missing_pages: tuple[int, ...] = ()

    def library(self, key: str, revision: int):
        from dreaming.wiki.evidence import EvidenceChunk

        pos = 0
        if min(self.chunk, self.section) < 1:
            raise ValueError("Invalid partition")
        n = 0
        boundary = (
            _stop
            if self.layout == 2
            else lambda text, start, maximum, end: min(start + maximum, end)
        )
        while pos < len(self.text):
            doc = f"{key}.{n:05}"
            title = (
                self.title
                if len(self.text) <= self.section
                else f"§{n + 1} {self.title}"
            )
            chunks = []
            stop = boundary(self.text, pos, self.section, len(self.text))
            while pos < stop:
                i, a = len(chunks), pos
                b = boundary(self.text, a, self.chunk, stop)
                c = EvidenceChunk(
                    f"{doc}.{i}",
                    doc,
                    UUID(key),
                    revision,
                    i,
                    title,
                    self.text[a:b],
                    ((a, b),),
                )
                c.verify_original(self.text)
                if c.source_spans[0][0] != pos:
                    raise ValueError("Discontinuous material")
                pos = c.source_spans[0][1]
                chunks.append(c)
            yield doc, chunks
            n += 1
        if not pos or pos != len(self.text):
            raise ValueError("Incomplete material")

    def locate(self, a, b):
        names = [name for start, name in self.anchors if start < b]
        first = sum(start <= a for start, _ in self.anchors) - 1
        return " – ".join(dict.fromkeys([names[first], names[-1]]))


def extract(path: Path):
    if not path.is_file():
        raise ValueError("Expected a regular file")
    with path.open("rb") as stream:
        raw = stream.read(MAX_FILE + 1)
    if len(raw) > MAX_FILE:
        raise ValueError("File too large")
    parts, anchors, size = [], [], 0
    gaps = []
    for label, text in _blocks(raw, path.suffix.lower()):
        if text is None:
            gaps.append(int(label.split(".")[1]))
            text = f"[UNPARSED_VISUAL_PAGES] {label} 本页无可提取文字，请核对原件 / No text layer"
        elif path.suffix.lower() == ".pdf" and re.search(
            "[\\x00\\ud800-\\udfff]", text
        ):
            gaps.append(int(label.split(".")[1]))
            text = (
                f"[{label} 部分文字无法解码 / Check replacement characters]\n"
                + re.sub("[\\x00\\ud800-\\udfff]", "�", text)
            )
        if parts:
            size += 1
        anchors.append((size, label))
        size += len(text)
        if size > MAX_TEXT or len(parts) >= 100_000:
            raise ValueError("Material too large")
        if "\0" in text:
            raise ValueError("Invalid or oversized material")
        parts.append(text)
    text = "\n".join(parts)
    if not text.strip():
        raise ValueError("Empty material")
    return Material(
        path.name, text, tuple(anchors), digest(raw), missing_pages=tuple(gaps)
    )
