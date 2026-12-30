"""Synthetic exports only. Every assertion targets canonical input or provenance."""

import io
import re
import zipfile
from email.message import EmailMessage
from uuid import uuid4

import pytest
from jarvis_connectors.dreamhost.sources import extract
from openpyxl import Workbook
from pypdf import PdfWriter


def test_docx_tracked_paragraph_and_table(tmp_path):
    path = tmp_path / "diff.docx"
    with zipfile.ZipFile(path, "w") as archive:
        archive.writestr(
            "word/document.xml",
            """<w:document xmlns:w="urn:word"><w:body><w:p>
            <w:del><w:r><w:delText>before</w:delText></w:r></w:del>
            <w:ins><w:r><w:t>af</w:t><w:t>ter</w:t></w:r></w:ins></w:p>
            <w:tbl><w:tr><w:tc><w:p><w:r><w:delText>X</w:delText></w:r>
            </w:p></w:tc></w:tr></w:tbl></w:body></w:document>""",
        )
    m = extract(path)
    assert m.text == "[DEL]before[/DEL][INS]after[/INS]\n[DEL]X[/DEL]"
    assert m.locate(0, len(m.text)) == "¶1 – Table 2 · R1"


def test_xlsx_versions_preserve_formula_and_cached_zero(tmp_path):
    book = Workbook()
    book.active.append(["=4-4"])
    book.create_sheet("later").append(["=1+2"])
    data = io.BytesIO()
    book.save(data)
    path = tmp_path / "cells.xlsx"
    with zipfile.ZipFile(data) as original, zipfile.ZipFile(path, "w") as target:
        for name in original.namelist():
            raw = original.read(name)
            if name.endswith("sheet1.xml"):
                raw = re.sub(rb"<v(?:\s*/>|></v>)", b"<v>0</v>", raw)
            target.writestr(name, raw)
    text = extract(path).text
    assert "[Sheet] A1==4-4 [cache=0]" in text
    assert "[later] A1==1+2 [cache=uncached]" in text


def test_visual_gap_without_fabricated_text(tmp_path):
    path = tmp_path / "pages.pdf"
    writer = PdfWriter()
    for _ in range(3):
        writer.add_blank_page(width=30, height=30)
    writer.write(path)
    m = extract(path)
    assert m.missing_pages == (1, 2, 3)
    assert m.text.count("[UNPARSED_VISUAL_PAGES]") == 3
    assert m.locate(*[m.anchors[i][0] for i in (1, 2)]) == "p.2"
    path = tmp_path / "image.png"
    path.write_bytes(b"\x89PNG\r\n\x1a\n")
    assert extract(path).missing_pages == (1,)
    assert extract(path).text.startswith("[UNPARSED_VISUAL_PAGES]")


def test_html_and_encoded_multipart(tmp_path):
    html = "<style>.secret</style><b>先&amp;后</b><script>hidden()</script>"
    path = tmp_path / "news.html"
    path.write_text(html)
    assert extract(path).text == "先&后"
    message = EmailMessage()
    message["Subject"] = "转发周末安排"
    message.set_content("前半段", cte="base64")
    message.add_alternative(html, subtype="html", cte="quoted-printable")
    message.add_attachment(b"secret", maintype="application", subtype="octet-stream")
    path = tmp_path / "mail.eml"
    path.write_bytes(message.as_bytes())
    text = extract(path).text
    for item in ("转发周末安排", "前半段", "先&后", "[UNPARSED_ATTACHMENT]"):
        assert item in text
    assert "hidden" not in text and "secret" not in text


@pytest.mark.parametrize("suffix", ["txt", "md", "csv", "json", "jsonl"])
def test_record_integrity_and_unicode_offsets(tmp_path, suffix):
    source = '{"x":"\\u8bfb", "d":1.2000e-2}'
    path = tmp_path / f"file.{suffix}"
    path.write_text(source, encoding="utf-8-sig")
    m = extract(path)
    assert m.text == (
        source.replace("\\u8bfb", "读") if suffix.startswith("json") else source
    )
    for _, chunks in m.library(str(uuid4()), 1):
        for chunk in chunks:
            chunk.verify_original(m.text)
    if suffix.startswith("json"):
        path.write_text(source + '\n{"x":')
        assert "[RAW_JSON]" in extract(path).text and extract(path).text.endswith(
            '{"x":'
        )
        path.write_text('{"a":1,"a":2}')
        assert '"a":1,"a":2' in extract(path).text
