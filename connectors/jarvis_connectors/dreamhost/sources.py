"""Freeze one selected local export. All offsets refer to this canonical text."""

from __future__ import annotations

import hashlib
import io
import json
import re
import zipfile
from dataclasses import dataclass
from pathlib import Path

MAX_FILE = 25 * 1024**2
MAX_TEXT = 25_000_000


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
    if suffix in (".md", ".markdown", ".txt", ".csv", ".tsv"):
        yield "UTF-8", raw.decode("utf-8-sig")
    elif suffix in (".xlsx", ".docx"):
        yield from _office(raw, suffix)
    elif suffix in (".html", ".htm"):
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
        if reader.is_encrypted:
            raise ValueError("Encrypted PDF")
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
    missing_pages: tuple[int, ...] = ()

    def locate(self, a, b):
        names = [name for start, name in self.anchors if start < b]
        first = sum(start <= a for start, _ in self.anchors) - 1
        return " – ".join(dict.fromkeys([names[first], names[-1]]))


def extract(path: Path):
    if not path.is_file():
        raise ValueError("Expected a regular file")
    with path.open("rb") as stream:
        raw = stream.read(MAX_FILE + 1)
    return parse(path.name, raw)


def parse(name: str, raw: bytes):
    path = Path(name)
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
