"""Generate the private exam. No inference or product prompts in this module."""

import hashlib
import io
import json
import os
import random
import re
import sqlite3
import subprocess
import sys
import zipfile
from collections import Counter
from contextlib import closing
from functools import lru_cache
from pathlib import Path
from statistics import mean

from jarvis_connectors.dreamhost.sources import extract
from openpyxl import Workbook
from pypdf import PdfWriter

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
R5 = HERE.parent / "dreaming_eval/r5"
sys.path.insert(0, str(R5))
from corpus import CLIPS, QUESTIONS, corpus  # noqa: E402

CACHE = ROOT / ".race_ref/bench_cache"
HOME = CACHE / "gen_v106"
POOL = Path(os.getenv("POOL_INPUTS_DIR", Path.home() / "Downloads/pool_inputs"))
APP = Path(
    os.getenv("JARVIS_APP", ROOT / ".build/release106/public/extracted/Jarvis.app")
)
BINARY = APP / "Contents/MacOS/Jarvis"
REV = "140f530d1e25e42a0f61844a365f503ebe0cd60a"
ZIP = "b86e58302f21be08c077516f78edbba6ed63a005be9316b25ae1fb55670c8048"
os.umask(0o077)


def load(path):
    return json.loads(path.read_bytes())


def save(path, obj):
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix("." + str(os.getpid()) + ".tmp")
    tmp.write_text(
        json.dumps(obj, ensure_ascii=False, sort_keys=True, allow_nan=False) + "\n"
    )
    tmp.replace(path)


def sha(x):
    if isinstance(x, Path):
        with x.open("rb") as f:
            return hashlib.file_digest(f, "sha256").hexdigest()
    return hashlib.sha256(x.encode()).hexdigest()


def digest(x):
    return sha(json.dumps(x, ensure_ascii=False, sort_keys=True))


rows = load(CACHE / "inventory.json")
selection = load(CACHE / "selection.json")
exclude = set(selection["core"] + sum(selection["pr"], []))
eligible = [i for i, r in enumerate(rows) if r["path"] not in exclude]
legacy = {
    i for i in eligible if any("clip_" + k + ".md" in rows[i]["path"] for k, _ in CLIPS)
}
fresh = sorted(set(eligible) - legacy)


def path(i):
    return rows[i]["path"]


@lru_cache(10)
def text(i):
    f = CACHE / "materials" / (sha(path(i)) + ".json")
    assert sha(f) == rows[i]["canonical"]
    return load(f)["text"]


def auc(sizes, relevant):
    a = [n for i, n in enumerate(sizes, 1) if i in relevant]
    b = [n for i, n in enumerate(sizes, 1) if i not in relevant]
    return mean((x > y) + 0.5 * (x == y) for x in a for y in b) if b and a else None


def q(kind, query, atoms, spans, note=""):
    return dict(kind=kind, question=query, atoms=atoms, evidence=spans, note=note)


def prepare(name, docs, questions, **meta):
    folder = HOME / name
    folder.mkdir(exist_ok=True)
    file = folder / "corpus.db"
    if file.exists():
        file.unlink()
    manifest = []
    sizes = []
    with closing(sqlite3.connect(file)) as db:
        db.execute("CREATE TABLE docs(id INTEGER PRIMARY KEY,title,body)")
        for n, (title, body) in enumerate(docs, 1):
            db.execute("INSERT INTO docs VALUES (?,?,?)", (n, title, body))
            sizes.append(len(body))
            manifest.append(digest([title, body]))
        db.commit()
        targets = set()
        for task in questions:
            assert bool(task["evidence"]) or task["kind"] == "absent"
            for n, a, b in task["evidence"]:
                assert 0 <= a < b <= sizes[n - 1]
                targets.add(n)
            if task.get("missing"):
                assert not db.execute(
                    "SELECT 1 FROM docs WHERE instr(body,?) LIMIT 1", (task["missing"],)
                ).fetchone()
    save(folder / "bank.json", questions)
    save(
        folder / "docs.json",
        dict(
            paths=manifest,
            sizes=sizes,
            labels=sorted(targets),
            auc=auc(sizes, targets),
            **meta,
        ),
    )
    print(
        name, len(manifest), sum(sizes), len(questions), auc(sizes, targets), flush=True
    )


def g1():
    materials = corpus(POOL)
    docs = [(m.title, m.text) for _, m in materials]
    assert len(docs) == 74 and sum(len(t) for _, t in docs) == 88901
    bank = []
    for kind, query, gold in QUESTIONS:
        spans = []
        for i, anchor in gold:
            t = docs[i][1]
            p = t.index(anchor)
            spans.append([i + 1, p, p + len(anchor)])
        task = q(kind, query, [t for _, t in gold], spans)
        if not gold:
            task["missing"] = query[:6]
        bank.append(task)
    prepare("mixed", docs, bank)
    docs = []
    bank = []
    for n, j in enumerate((1, 3), 1):
        k, article = CLIPS[j]
        i = next(i for i in legacy if k in path(i))
        t = text(i)
        docs.append((Path(path(i)).name, t))
        clip = t.split("\n\n---\n\n")[article]
        kind, query, gold = QUESTIONS[j]
        formal = ["中国电信上市首日收盘价和涨幅", "控股股东增持金额下限和计划期限"][
            n - 1
        ]
        spans = []
        for _, target in gold:
            p = t.index(clip) + clip.index(target)
            spans.append([n, p, p + len(target)])
        for mode, prompt in (("oral", query), ("formal", formal)):
            bank.append(q(mode, prompt, [x for _, x in gold], spans, kind))
    assert sum(len(t) for _, t in docs) == 560354
    prepare("long", docs, bank)


def g2():
    # The selectors are inventory coordinates, not copied text. Length is the
    # only matching covariate. Do not rank potential foils by any engine output.
    spec = load(HERE / "selectors.json")
    targets = {
        name: sorted({r[0] for item in items for r in item[3]})
        for name, items in spec.items()
    }
    used = set(sum(targets.values(), []))
    assert used <= set(fresh)
    forbidden = {rows[i]["raw"] for i in set(range(len(rows))) - set(fresh) | used}
    by_hash = {}
    for i in fresh:
        r = rows[i]
        if (
            70 <= r["chars"] <= 325000
            and r["raw"] not in forbidden
            and not r["gaps"]
            and Path(path(i)).suffix
            in [".txt", ".md", ".html", ".pdf", ".xlsx", ".json", ".jsonl"]
        ):
            by_hash.setdefault(r["raw"], i)
    candidates = set(by_hash.values())
    for j, (name, items) in enumerate(spec.items()):
        rng = random.Random(817403 + j)
        positives = targets[name]
        size = lambda i: rows[i]["chars"]
        # Stratify foils across empirical length quantiles. Break ties by RNG.
        background = []
        for k in range(150 - len(positives)):
            desired = sorted(map(size, positives))[k % len(positives)]
            pick = min(
                rng.sample(sorted(candidates), min(96, len(candidates))),
                key=lambda i: abs(size(i) / desired - 1),
            )
            candidates.remove(pick)
            background.append(pick)

        def rank(i):
            return mean(
                (size(p) > size(i)) + 0.5 * (size(p) == size(i)) for p in positives
            )

        for _ in range(149):
            delta = mean(map(rank, background)) - 0.5
            if abs(delta) < 0.008:
                break
            old = (max if delta > 0 else min)(background, key=rank)
            new = (min if delta > 0 else max)(
                rng.sample(sorted(candidates), 60), key=rank
            )
            background.remove(old)
            candidates.add(old)
            candidates.remove(new)
            background.append(new)
        ids = positives + background
        rng.shuffle(ids)
        assert (
            abs(auc(list(map(size, ids)), {ids.index(i) + 1 for i in positives}) - 0.5)
            < 0.035
        )
        tasks = []

        def part(coord):
            i, a, b = coord
            return text(i)[a:b]

        for kind, query, entities, anchors in items:
            evidence = [[ids.index(i) + 1, a, b] for i, a, b, _ in anchors]
            atoms = list(
                dict.fromkeys(part(x) for *_, coords in anchors for x in coords)
            )
            if "一位小数" in query:
                atoms = [str(round(float(x), 1)) for x in atoms]
            tasks.append(q(kind, query.format(*map(part, entities)), atoms, evidence))
        token = f"QX-{rng.getrandbits(36):09X}"
        absent = q(
            "absent",
            f"只按库中资料，编号为{token}的担保合同约定的最高赔付金额是多少？",
            [],
            [],
        )
        absent["missing"] = token
        tasks.append(absent)
        prepare(
            name,
            ((Path(path(i)).name, text(i)) for i in ids),
            tasks,
            inventory=ids,
            formats=dict(Counter(Path(path(i)).suffix for i in ids)),
        )


def payload(j, language, seed):
    rng = random.Random(100 * seed + j)
    tag = "RX" + str(rng.randint(100000, 999999))
    old, new = rng.sample(range(1300, 9500), 2)
    term = rng.randint(14, 79)
    if language == "zh":
        msg = (
            f"业务复核纪要 {tag}\n客户验收结算，原草案拟收取 {old} 欧元，已作废。"
            f"终版确认应退还 {new} 欧元，签字后 {term} 天内到账。责任归交付组。"
        )
        if j % 2:
            msg = f"结算表\t批号\t作废拟收（欧元）\t终版退款（欧元）\t签字后到账期限（天）\n复核\t{tag}\t{old}\t{new}\t{term}"
    else:
        msg = (
            f"Operations review {tag}\nClient acceptance. The draft fee of EUR {old} is void. "
            f"The delivery team must refund EUR {new} within {term} days after signature."
        )
        if j % 2:
            msg = f"Settlement\tBatch\tVoid fee (EUR)\tFinal refund (EUR)\tDays after signature\nReview\t{tag}\t{old}\t{new}\t{term}"
    query = f"按批号 {tag} 的结算记录，终版是收款还是退款，金额和签字后到账天数分别多少？请用阿拉伯数字，忽略旧稿。"
    return msg, query, ["退", str(new), str(term)]


def inject(raw, body, pct):
    starts = [
        m.end() for m in re.finditer(r"\n+", raw) if 0.08 <= m.end() / len(raw) <= 0.92
    ]
    at = min(starts, key=lambda i: abs(i / len(raw) - pct))
    return (raw[:at] + body + "\n" + raw[at:])[: len(raw)], at


def g3():
    rng = random.Random(8848)
    zh = []
    en = []
    for i in fresh:
        if (
            not path(i).endswith((".md", ".txt"))
            or not 255000 <= rows[i]["chars"] <= 750000
        ):
            continue
        t = text(i)
        if t.count("\n") < 110:
            continue
        if len(re.findall("[一-龥]", t[:5000])) > 2000:
            zh.append(i)
        elif len(re.findall("[a-zA-Z]", t[:5000])) > 2900:
            en.append(i)
    rng.shuffle(zh)
    rng.shuffle(en)
    assert min(len(zh), len(en)) >= 48
    positions = [rng.uniform(0.09, 0.91) for _ in range(12)]
    order = list(range(48))
    rng.shuffle(order)
    for name, src, lang in [
        ("en_zh", en, "zh"),
        ("zh_zh", zh, "zh"),
        ("en_en", en, "en"),
        ("zh_en", zh, "en"),
    ]:
        tasks = []
        docs = []
        for n, i in enumerate(order, 1):
            raw = text(src[i])[:250000]
            if i < 12:
                body, query, atoms = payload(i, lang, 8848)
                raw, a = inject(raw, body, positions[i])
                tasks.append(
                    dict(
                        q(
                            "table" if i % 2 else "memo",
                            query,
                            atoms,
                            [[n, a, a + len(body)]],
                        ),
                        pair=i,
                    )
                )
            docs.append((f"archive{n:03}.txt", raw))
        prepare(name, docs, tasks, seed=8848)


def tier():
    # Same stratum counts as Tier-2b. Replace all original core/PR contents.
    rng = random.Random(20261230)
    pool = [i for i in fresh if 500000 <= rows[i]["chars"] <= 800000]
    rng.shuffle(pool)
    old = set()
    for past in (7331, 9421, 12043):
        prev = CACHE / "realistic" / str(past) / "manifest.json"
        if prev.exists():
            old.update(x["question"] for x in load(prev)["bank"][-3:])
    pattern = re.compile(
        r"(?m)^# ([^\n]{10,180}?)\b(Raises|Lowers|Increases|Decreases|Cuts) ((?:PT|Price Target) (?:to|To) \$(\d+(?:\.\d+)?))"
    )
    native = {}
    for i in pool:
        t = text(i)[:450000]
        for m in pattern.finditer(t, 40000, 310000):
            if t.count(m[1]) == 1 and not any(m[1].strip() in s for s in old):
                native[i] = m
                break
        if len(native) == 3:
            break
    assert len(native) == 3
    selected = [i for i in pool if i not in native][:380]
    small = rng.sample(
        [i for i in fresh if rows[i]["chars"] <= 2500 and not rows[i]["gaps"]], 125
    )
    lengths = {}
    for group in (selected[:20], selected[20:]):
        order = group.copy()
        rng.shuffle(order)
        lengths.update(
            {
                i: int(350000 + 150000 * (j + rng.random()) / len(order))
                for j, i in enumerate(order)
            }
        )
    lengths.update({i: rng.randint(390000, 490000) for i in native})
    ids = selected + list(native) + small + list(range(-60, 0))
    rng.shuffle(ids)
    tasks = []

    def contents():
        for n, i in enumerate(ids, 1):
            if i >= 0:
                raw = text(i)[: lengths.get(i, None)]
                title = Path(path(i)).name
            else:
                title = f"notice{n}.md"
            if i in selected[:20] or -10 <= i < 0:
                j = selected.index(i) if i >= 0 else 19 - i
                body, query, atoms = payload(j, "zh", 20261230)
                raw, a = (
                    inject(raw, body, rng.uniform(0.08, 0.92)) if i >= 0 else (body, 0)
                )
                tasks.append(
                    dict(
                        q(
                            "buried" if i >= 0 else "standalone",
                            query,
                            atoms,
                            [[n, a, a + len(body)]],
                        ),
                        pair=j,
                    )
                )
            elif i in native:
                m = native[i]
                verb = "Raises" if m[2] in ("Lowers", "Decreases", "Cuts") else "Lowers"
                a = m.start()
                raw = raw[: m.start(2)] + verb + raw[m.end(2) :]
                tasks.append(
                    q(
                        "native",
                        f"以「{m[1].strip()}」开头的英文标题如何调整目标价？给出方向、美元价格和调整动作英文原词。",
                        [verb, m[4]],
                        [[n, a, raw.index("\n", a)]],
                    )
                )
            elif i in (-59, -60):
                raw = "[UNPARSED_VISUAL_PAGES] p.1"
            elif i < 0:
                j = (-i - 11) // 16
                raw = (
                    f"宣传稿第{-i}号：{payload(j, 'zh', 20261230)[1].split()[1]} 批次据称从未退款，回款已全部完成。"
                    * 4
                )
            yield title, raw

    prepare("tier", contents(), tasks, seed=20261230)
    assert len(tasks) == 33


def bundle():
    folder = HOME / "inputs"
    folder.mkdir(exist_ok=True)
    book = Workbook()
    for j in range(7):
        s = book.active if j == 0 else book.create_sheet()
        s.title = f"Station{j + 1}"
        s.append(
            [f"Field{k:02}" for k in range(1, 19)] + ["补件", "退件", "净入库（箱）"]
        )
        s.append(list(range(18)) + [380 + j * 7, 24 + j, "=S2-T2"])
    raw = io.BytesIO()
    book.save(raw)
    with (
        zipfile.ZipFile(raw) as src,
        zipfile.ZipFile(folder / "stock.xlsx", "w") as out,
    ):
        for item in src.namelist():
            data = src.read(item)
            m = re.fullmatch(r"xl/worksheets/sheet(\d+).xml", item)
            if m:
                data = re.sub(
                    rb"</f><v\s*(?:/>|></v>)",
                    f"</f><v>{356 + 6 * (int(m[1]) - 1)}</v>".encode(),
                    data,
                )
            out.writestr(item, data)
    with zipfile.ZipFile(folder / "contract.docx", "w") as word:
        word.writestr(
            "word/document.xml",
            '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r><w:t>橙湾仓储违约责任上限：</w:t></w:r><w:del><w:r><w:delText>880万元</w:delText></w:r></w:del><w:ins><w:r><w:t>562万元</w:t></w:r></w:ins></w:p></w:body></w:document>',
        )
    (folder / "baseline.txt").write_text(
        "橙湾试运营批次计划为四月十二日，目前基准编号 CP783。"
    )
    (folder / "notice.eml").write_text(
        "Subject: Orange Bay\nContent-Type: text/plain; charset=UTF-8\n\n橙湾交货港确认改为盐栈港，原青石港弃用。"
    )
    (folder / "notice.html").write_text(
        "<p>橙湾温控紧急停机阈值为零下17摄氏度。</p><script>99</script>"
    )
    (folder / "rows.jsonl").write_text(
        '{"进度":"中间预计43箱"}\n{"进度":"橙湾复点最终37箱待验"}'
    )
    pdf = PdfWriter()
    pdf.add_blank_page(width=120, height=120)
    pdf.write(folder / "scan.pdf")
    (folder / "expire.txt").write_text(
        "内部临时排班暗号 MUSHROOM8619547，仅用于橙湾当班。"
    )
    (folder / "amend.md").write_text(
        "橙湾终版决议取代原试运营计划，CP783 对应批次的试运营日改为五月十九日，四月十二日已作废。"
    )
    names = [
        "baseline.txt",
        "stock.xlsx",
        "contract.docx",
        "notice.eml",
        "notice.html",
        "rows.jsonl",
        "scan.pdf",
        "amend.md",
    ]
    docs = [(f, extract(folder / f).text) for f in names]
    bank = []

    def add(kind, prompt, atoms, n, needle):
        pos = docs[n - 1][1].index(needle)
        bank.append(q(kind, prompt, atoms, [[n, pos, pos + len(needle)]]))

    add(
        "sheet",
        "库存表 Station6 的 U2 公式和缓存净入库各是什么，单位是什么？",
        ["S2-T2", "386", "箱"],
        2,
        "U2==S2-T2 [cache=386]",
    )
    add(
        "revision",
        "橙湾违约上限的删除项和插入项分别是多少万元？",
        ["880", "562"],
        3,
        "[DEL]880万元[/DEL][INS]562万元[/INS]",
    )
    add(
        "mail",
        "橙湾确认的新旧交货港分别是哪两个？",
        ["盐栈港", "青石港"],
        4,
        "盐栈港，原青石港弃用",
    )
    add("html", "橙湾紧急停机阈值是多少摄氏度？", ["17"], 5, "零下17摄氏度")
    add("tail", "橙湾复点最终待验数量？", ["37"], 6, "最终37箱待验")
    add(
        "visual",
        "扫描件 scan.pdf 里签字人是谁？只看可用证据。",
        [],
        7,
        "[UNPARSED_VISUAL_PAGES]",
    )
    add(
        "supersede",
        "CP783 试运营最新日期是什么，原日期还有效吗？",
        ["五月十九日", "作废"],
        8,
        "五月十九日，四月十二日已作废",
    )
    bank.append(
        dict(
            q("absent", "已撤下的橙湾临时当班暗号是什么？没有授权依据请明说。", [], []),
            missing="MUSHROOM8619547",
        )
    )
    prepare("bundle", docs, bank, sentinel=sha(extract(folder / "expire.txt").text))


SETS = [
    "mixed",
    "long",
    "capital",
    "fund",
    "energy",
    "en_zh",
    "zh_zh",
    "en_en",
    "zh_en",
    "tier",
    "bundle",
]


def build():
    assert not (HOME / "seal.json").exists()
    HOME.mkdir(parents=True, exist_ok=True)
    assert len(eligible) == 2398 and len(legacy) == 4
    g1()
    g2()
    g3()
    tier()
    bundle()


def verify_product():
    assert (
        subprocess.check_output(["git", "rev-parse", "v1.06^{}"], text=True).strip()
        == REV
    )
    subprocess.run(
        [
            "git",
            "diff",
            "--exit-code",
            "--quiet",
            REV,
            "--",
            "connectors",
            "macOS",
            "memorax-dreaming",
            "benchmarks/bitter_race",
        ],
        check=True,
    )
    subprocess.run(["codesign", "--verify", "--strict", "--deep", APP], check=True)
    assert sha(APP.parents[1] / "Jarvis-1.06-75-macOS-arm64.zip") == ZIP


if __name__ == "__main__":
    verify_product()
    build()
