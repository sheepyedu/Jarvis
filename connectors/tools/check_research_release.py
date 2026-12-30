"""Verify the installed Python/Swift bridge against synthetic local copies."""

import base64
import hashlib
import io
import json
import os
import plistlib
import secrets
import subprocess
import sys
import tempfile
import zipfile
from email.message import EmailMessage
from pathlib import Path

from openpyxl import Workbook
from pypdf import PdfWriter


def fixtures(root, marker):
    for ext, text in {
        "txt": f"虚构项目红松。团队验收决定：版本号 {marker}，最终交付 384 件，旧计划失效。",
        "md": "## 红松项目\n批次二由车间五组复核。",
        "csv": "物料,单位,数量\n红松,件,384",
        "json": '{"项目":"红松","交付":384}',
        "jsonl": '{"物料":"红松","状态":"已清点"}\n{"组别":5}',
        "html": "<h1>红松交付记录</h1><script>discarded()</script><p>交付 384 件</p>",
    }.items():
        (root / ("delivery." + ext)).write_text(text)
    mail = EmailMessage()
    mail["Subject"] = "Delivery"
    mail.set_content("红松项目已复核。")
    (root / "delivery.eml").write_bytes(mail.as_bytes())
    with zipfile.ZipFile(root / "revision.docx", "w") as word:
        word.writestr(
            "word/document.xml",
            '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r><w:t>红松交付</w:t></w:r><w:del><w:r><w:delText>270件</w:delText></w:r></w:del><w:ins><w:r><w:t>384件</w:t></w:r></w:ins></w:p></w:body></w:document>',
        )
    sheet = Workbook()
    sheet.active.title = "initial"
    sheet.active.append(["旧计划", 270])
    sheet.create_sheet("current").append(["红松", 384, "=B1+0"])
    stream = io.BytesIO()
    sheet.save(stream)
    with (
        zipfile.ZipFile(stream) as raw,
        zipfile.ZipFile(root / "numbers.xlsx", "w") as out,
    ):
        for name in raw.namelist():
            data = raw.read(name).replace(b"</f><v />", b"</f><v></v>")
            data = data.replace(b"</f><v></v>", b"</f><v>384</v>")
            out.writestr(name, data)
    from pypdf.generic import DecodedStreamObject, DictionaryObject, NameObject

    report = PdfWriter()
    page = report.add_blank_page(width=300, height=100)
    font = DictionaryObject(
        {
            NameObject("/Type"): NameObject("/Font"),
            NameObject("/Subtype"): NameObject("/Type1"),
            NameObject("/BaseFont"): NameObject("/Helvetica"),
        }
    )
    page[NameObject("/Resources")] = DictionaryObject(
        {NameObject("/Font"): DictionaryObject({NameObject("/F"): font})}
    )
    stream = DecodedStreamObject()
    stream.set_data(b"BT /F 12 Tf 20 40 Td (Delivery 384) Tj ET")
    page[NameObject("/Contents")] = stream
    report.write(root / "delivery.pdf")
    writer = PdfWriter()
    writer.add_blank_page(width=120, height=120)
    writer.write(root / "blank.pdf")
    (root / "pixel.png").write_bytes(
        base64.b64decode(
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        )
    )


def check(app):
    app = app.resolve()
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    assert (info["CFBundleShortVersionString"], info["CFBundleVersion"]) == (
        "1.07",
        "76",
    )
    subprocess.run(["codesign", "--verify", "--strict", "--deep", app], check=True)
    retired = subprocess.run(
        [app / "Contents/MacOS/Jarvis", "--connector", "dreaming", "serve-mcp"],
        stdin=subprocess.DEVNULL,
        capture_output=True,
        timeout=30,
    )
    assert retired.returncode == 64 and not retired.stdout
    mac = Path(__file__).resolve().parents[2] / "macOS"
    with tempfile.TemporaryDirectory(prefix="Reading-") as temp:
        root = Path(temp)
        samples = root / "Samples"
        samples.mkdir()
        fixtures(samples, secrets.token_hex(12))
        sys.path.insert(0, str(mac.parent / "connectors"))
        from jarvis_connectors.dreamhost.sources import extract

        hashes = {
            p.name: hashlib.sha256(extract(p).text.encode()).hexdigest()
            for p in samples.iterdir()
            if p.name not in ("blank.pdf", "pixel.png")
        }
        assert len(hashes) == 10
        (root / "canonical.json").write_text(json.dumps(hashes))
        subprocess.run(
            ["bash", mac / "Tools/check-reading.sh", app, root],
            check=True,
            env=dict(os.environ, HOME=temp, TMPDIR=temp + "/", CFFIXED_USER_HOME=temp),
        )


if __name__ == "__main__":
    check(Path(sys.argv[1]))
