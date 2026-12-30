"""Regenerate the detailed public appendix from the sanitized ledger."""

import sys
from pathlib import Path

from audit import G2, LEDGER, QUADS, comparison, data, select
from drill import combine


def show(headers, body, *, last=False):
    print("| " + " | ".join(headers.split()) + " |")
    print("|:---|" + "---:|" * (len(headers.split()) - 1))
    for cells in body:
        assert len(cells) == len(headers.split()), cells
        print("| " + " | ".join(map(str, cells)) + " |")
    if not last:
        print()


def scores(rows):
    n, got, det, a, b, c, d, e, f, both, tools, pull, rawcite, atoms = combine(rows)
    return [
        f"{got}/{n}",
        det,
        tools,
        f"{a:.3f}",
        f"{b:.3f}",
        c,
        f"{d:.3f}",
        f"{e:.3f}",
        f,
        both,
    ]


def emit(r):
    print(
        """# 1.06 泛化评测明细

[主报告](GENERALIZATION_REPORT.md) · [逐题数据](runs/generalization_v106.json)

A 为登录态 Astra，B+ 为开思考方舟，B- 为关思考方舟。host 为桌面宿主，zip 为解压实包，native 为独立内核。base 为默认条件，conflict 为额外勾选更正核对。实包三波均勾选核对。planLow 和 planHigh 为额外写入对照，没有作答。long 的 W1 至 W3 是同一项目连续三次研究。实包每个配置在这里合计三波。

## 写入

发布后累计精读区间和记忆规模按当前可见状态计，发送量和请求只计当轮。文件命中统计读到过正文片段的目标文件，读齐统计覆盖全部原文金标区间的题，挂接统计发布记忆的引用并集覆盖全部区间的题，字面统计挂接且能在对应记忆中匹配全部原子的题。无答案题不算目标，视觉题计标记区间但无字面原子。字面无法识别所有语言转换。时长为并发负载下的研究秒数，不含导入、外部检索和复判。
"""
    )
    records = []
    for v in r["runs"]:
        w = v["writer"]
        if "pages" not in w:
            continue
        s = v["case"]
        z = r["sets"][s]
        records.append(
            [
                s,
                v["track"],
                v["route"],
                v["arm"],
                v["wave"],
                w["status"],
                round(w["wall_s"], 1),
                w["calls"],
                w["charged"],
                w["tokens"],
                w["coverage"],
                w["pages"],
                w["memory_chars"],
                f"{w['target_files']}/{z['positive_files']}",
                f"{w['seen']}/{w['positive']}",
                w["cited"],
                w["retained"],
            ]
        )
    show(
        "卷 轨 通路 设置 波 发布 秒 请求 发送字符 Token 精读字符 条数 记忆包字符 文件命中 读齐 挂接 字面",
        records,
    )
    print("""## 作答与两位独立裁判

H 可查原件，P 只能访问选出的记忆，数字表示千字符上限。确定性通过包括全原子与引用区间规则，无答案及视觉题按拒答规则。调用为有工具调用的题数，非调用次数。两位裁判各列原始均分、严重错误截顶后均分和举旗数。双旗为同一答卷两位均举旗，严重理由可以不同。
""")
    head = "完成 确定性 调用 A原 A截 A旗 DS原 DS截 DS旗 双旗"
    records = []
    for v in r["runs"]:
        for mode in sorted(v["summary"]):
            records.append(
                [
                    v["case"],
                    v["track"],
                    v["arm"],
                    v["wave"],
                    mode,
                    *scores([q["answers"][mode] for q in v["questions"]]),
                ]
            )
    show("卷 轨 设置 波 模式 " + head, records)
    print("## G2 正例和无依据题分开计\n")
    show(
        "类型 轨 模式 " + head,
        [
            [
                group,
                t,
                m,
                *scores(
                    [
                        q["answers"][m]
                        for q in select(r, G2, t)
                        if (q["kind"] == "absent") == absent
                    ]
                ),
            ]
            for group, absent in (("正例", False), ("无依据", True))
            for t in ("A", "B+")
            for m in ("H24", "P24", "P8")
        ],
    )
    print("""## G3 结构分组

列名“救回”要求写后引用并集漏掉目标，Hybrid 实际返回的原文覆盖整段，且确定性作答通过。救回数不等于语义正确数。
""")
    detail = []
    high = []
    for s in [*QUADS, "tier"]:
        for t in ("A", "B+"):
            for k in (
                ("memo", "table") if s != "tier" else ("standalone", "buried", "native")
            ):
                qs = list(select(r, [s], t, kind=k))
                if not qs:
                    continue
                detail.append([s, t, k, *comparison(qs)])
                for m in sorted(qs[0]["answers"]):
                    high.append([s, t, k, m, *scores([q["answers"][m] for q in qs])])
    show("卷 轨 类型 题 首读 最终读齐 挂接 字面 漏挂 回查覆盖 救回", detail)
    show("卷 轨 类型 模式 " + head, high)
    print("""## G1 固定成本原文区间复算

沿用 1.05 的 combined，paired 只在金融库启用原先的全局更正追查。格内依次为三档展开上限下拿齐全部目标区间的正例题数。原文组不使用生成页面。1.05 对照来自历史记录，无方舟同条件历史写入。
""")
    old = []
    for v in r["runs"]:
        if v["case"] not in ("mixed", "long") or "extra" not in v["writer"]:
            continue

        def counts(ver, k):
            d = v["writer"]["extra"][ver].get(k)
            return "/".join(str(d["caps"][str(n)]) for n in [4, 8, 12]) if d else "—"

        old.append(
            [
                v["case"],
                v["track"],
                v["arm"],
                v["wave"],
                *[
                    counts(ver, k)
                    for ver in ("v105", "v106")
                    for k in ["raw", "combined", "combined_paired"]
                ],
            ]
        )
    show("卷 轨 设置 波 旧原文 旧组合 旧配对 新原文 新组合 新配对", old, last=True)


if __name__ == "__main__":
    path = Path(sys.argv[1]) if len(sys.argv) > 1 else LEDGER
    emit(data(path))
