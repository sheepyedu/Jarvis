"""Small synthetic Open XML packages. No Office runtime or network."""

import sys
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile

root = Path(sys.argv[1])
with ZipFile(root / "report.xlsx", "w", ZIP_DEFLATED) as book:
    book.writestr(
        "xl/workbook.xml",
        """<workbook xmlns:r="r"><sheets>
        <sheet name="现金流" r:id="rId2"/><sheet name="Chart" r:id="rId4"/><sheet name="Empty" r:id="rId3"/></sheets></workbook>""",
    )
    book.writestr(
        "xl/_rels/workbook.xml.rels",
        """<Relationships>
        <Relationship Id="rId2" Target="worksheets/sheet9.xml"/>
        <Relationship Id="rId4" Type="office/chartsheet" Target="chartsheets/sheet1.xml"/>
        <Relationship Id="rId3" Target="/xl/worksheets/sheet1.xml"/></Relationships>""",
    )
    book.writestr(
        "xl/sharedStrings.xml", "<sst><si><r><t>Fund</t></r><r><t>🪙</t></r></si></sst>"
    )
    book.writestr(
        "xl/worksheets/sheet9.xml",
        """<worksheet><sheetData>
        <row><c r="A1" t="s"><v>0</v></c><c r="B1" t="inlineStr"><is><t>账面</t></is></c></row>
        <row><c r="A7"><f>1-1</f><v>0</v></c><c r="B7"><f>32+7</f><v>39</v></c></row>
        <row><c r="C8" t="b"><v>0</v></c><c r="D8"><f>SUM(A:A)</f></c></row></sheetData></worksheet>""",
    )
    book.writestr("xl/chartsheets/sheet1.xml", "<chartsheet/>")
    book.writestr("xl/worksheets/sheet1.xml", "<worksheet><sheetData/></worksheet>")
with ZipFile(root / "deck.pptx", "w", ZIP_DEFLATED) as deck:
    for number in (10, 2, 1):
        text = f"<a:r><a:t>Slide {number}</a:t></a:r>" if number != 2 else ""
        deck.writestr(
            f"ppt/slides/slide{number}.xml",
            f'<a:sld xmlns:a="urn:test"><a:p>{text}</a:p></a:sld>',
        )
with ZipFile(root / "blocked.docx", "w", ZIP_DEFLATED) as doc:
    doc.writestr(
        "word/document.xml",
        """<!DOCTYPE foo [<!ENTITY sample "sensitive">]>
        <p><t>&sample;</t></p>""",
    )
