"""R3 public tables. No model access, git, or private files necessary."""

import json
from pathlib import Path
from statistics import mean

from results import fmt, tokens
from round2_tables import cells, fold, size

BOOK = Path(__file__).parent / "runs/round_03.json"
T1 = ("S5_S6", "pool_S", "pool_M", "pool_L", "pool_XL")
T2 = "real-9421"
MODES = ("hybrid", "pure")
JUDGES = ("DS", "Astra")
TRACKS = ("A", "B+", "B-", "B_hybrid")


def case(d, t, n, i=0, arm="track"):
    return d["groups"][f"{arm}/{t}/{i}/{n}"]


def table(labels, rows):
    alignment = cells(*("---" if i < 2 else "---:" for i in range(len(labels))))
    return "\n".join([cells(*labels), alignment, *rows])


def joint(c):
    if "incomplete" in c:
        return [
            "已判 "
            + " / ".join(str(sum(j in r for r in c["incomplete"][m])) for m in MODES)
            for j in JUDGES
        ]
    return [" · ".join(fmt(c[m][j]) for m in MODES) for j in JUDGES]


def results(d):
    rows = []
    for t in TRACKS[:3]:
        for n in (*T1, T2):
            c = case(d, t, n)
            w = c["write"]
            rows.append(
                cells(
                    t,
                    n + ("‡" if w["status"] == "partial" else ""),
                    f"{w['count']}/11",
                    f"{w['first_s']:.1f} / {w['seconds']:.1f}",
                    f"{w['charged']:,} / {len(w['meter'])}",
                    tokens(w["usage"]),
                    f"{w['size']:,} / {c['copy16']:.1%}",
                    " / ".join(f"{c[m]['det']:.3f}" for m in MODES)
                    if "incomplete" not in c
                    else "—",
                    *joint(c),
                )
            )
    return table(
        [
            "轨道",
            "切片",
            "针",
            "首发 / 总秒",
            "字符 / 请求",
            "写千 Token",
            "记忆字符 / 复制率",
            "字面 H/P",
            "DS H · P",
            "Astra H · P",
        ],
        rows,
    )


def costs(d):
    rows = []
    specials = []
    for t in TRACKS[:3]:
        for n in (*T1, T2):
            c = case(d, t, n)
            if "incomplete" in c:
                continue
            rows.append(
                cells(
                    t,
                    n,
                    " / ".join(f"{c[m]['seconds']:.1f}" for m in MODES),
                    c["hybrid"]["usage"]["tools"],
                    c["pure"]["peak"],
                    " · ".join(tokens(c[m]["usage"]) for m in MODES),
                )
            )
            if n == "S5_S6":
                specials.append(
                    cells(t, n, "原生 15", *joint({m: c[m]["native15"] for m in MODES}))
                )
            if n == T2:
                for key in ("pool", "special", "native15", "reversals"):
                    specials.append(
                        cells(
                            t, n, key, *joint({m: c[m]["subsets"][key] for m in MODES})
                        )
                    )
    return (
        table(["配置", "切片", "子集", "DS H · P", "Astra H · P"], specials)
        + "\n\n"
        + table(
            ["配置", "切片", "读累计秒 H/P", "H 拉取", "Pure 峰值", "读千 Token H · P"],
            rows,
        )
    )


def contrast(d):
    rows = []
    for arm, t, n in (
        [("track", t, "pool_XL") for t in TRACKS]
        + [("narrow", t, "pool_XL") for t in ("B+", "B-")]
        + [("track", t, "S5_S6") for t in ("B+", "B-")]
    ):
        ws = [case(d, t, n, i, arm)["write"] for i in range(3)]

        def line(fn, ws=ws):
            return " / ".join(str(fn(w)) for w in ws)

        def pin(j, ws=ws):
            a = [w["per_pin"][j] for w in ws]
            return "→".join(
                str(sum(v))
                for v in (
                    [r["nominated"] for r in a],
                    [r["first"][1] for r in a],
                    [r["after"][1] for r in a],
                    [r["published"] for r in a],
                )
            )

        rows.append(
            cells(
                t,
                n,
                "窄" if arm == "narrow" else "默认",
                line(lambda w: w["first_sources"]),
                line(lambda w: round(w["first_chars"] / w["first_sources"])),
                line(lambda w: sum(w["funnel"]["first"])),
                line(lambda w: w["count"]),
                pin("4"),
                pin("7"),
                sum(w["status"] == "partial" for w in ws),
                "未拆分"
                if t == "A"
                else f"{mean(w['usage']['reasoning'] for w in ws):,.0f}",
            )
        )
    return table(
        [
            "配置",
            "切片",
            "策略",
            "首读篇数",
            "每篇字数",
            "首读针",
            "发布针",
            "针 4",
            "针 7",
            "部分发布",
            "平均推理 Token",
        ],
        rows,
    )


def strata(d):
    geom = d["offline"]["geometry"]
    rows = []
    for j, label in enumerate(("独立短件", "异质嵌入")):
        rows.append(
            cells(
                "R2 三种子",
                label,
                *[
                    f"{sum(x['hits'][t][j] for x in geom.values())}/{sum(x['strata'][j] for x in geom.values())}"
                    for t in TRACKS
                ],
            )
        )
        for rev in ("R2", "R3"):
            row = []
            for t in TRACKS:
                if rev == "R3" and t == "B_hybrid":
                    row.append("—")
                    continue
                v = (
                    geom[T2]["hits"][t]
                    if rev == "R2"
                    else case(d, t, T2)["write"]["split"]
                )
                row.append(f"{v[j]}/{geom[T2]['strata'][j]}")
            rows.append(cells(rev + " 9421", label, *row))
    return table(["范围", "针类", *TRACKS], rows)


def capacities(d):
    rows = []
    for t, g in d["gates"].items():
        dy = [g[k] for k in ("dynamic", "replay-1", "replay-2")]
        first = dy[0]
        live = g["supplemental"]["actual"] + g["mcp"]["actual"]
        cross = g["cross-0"]["answers"] + g["cross-1"]["answers"]
        rows.append(
            cells(
                t,
                f"{sum(g['locked']['checks'])}/4 · {sum(g['locked']['i3'].values())}/11",
                f"{sum(a['correct'] for a in live)}/16",
                f"{sum(a['correct'] for a in cross)}/18",
                " / ".join(str(x) for x in first["sizes"]),
                f"{sum(x['old_seen'] and x['old_hidden'] and x['new_seen'] for x in dy)}/3",
                f"{first['collateral']}/{first['denominator']}",
                f"{sum(x['restored'] for x in dy)}/3",
                f"{sum(x['revoke'] and x['overwrite'] for x in dy)}/3",
                " / ".join(
                    str(
                        sum(
                            all(
                                x["answers"][m][k]
                                for k in ("current", "restored", "new")
                            )
                            for x in dy
                        )
                    )
                    + "/3"
                    for m in (0, 1)
                ),
            )
        )
    return table(
        [
            "配置",
            "生命周期 · I3",
            "在线",
            "跨槽",
            "五时点记忆数",
            "取代",
            "首跑连带",
            "重整",
            "撤权覆写",
            "最终三项皆对 H / P",
        ],
        rows,
    )


def board(d):
    return "\n\n".join(
        [
            "## R3 · 终局实测与归因",
            "[终局报告](ROUND_03_REPORT.md) · [脱敏逐题账本](runs/round_03.json) · 实测内核 `27d294d` · 指纹 `"
            + d["revision"][:16]
            + "`",
            "**A 与 B+ 五档各 55/55，XL 各三次 11/11。** 37 次写入均完整发布。B+ 五档写推理节省 19.0%。同包切换抽取思考开关，六次初读的 66 个针位逐位不变。窄复筛缩小了 B+ 与 B- 的差距，未能证明单独增益越过重复波动。",
            "v2 和两套长文锁均保持原样。主跑五档加 9421 单种子，其他种子沿用 R2。H / P 指 Hybrid / Pure，两位裁判各报未截顶均分 / 截顶均分 / 致命题数。千 Token 依次为非缓存输入 / 缓存输入 / 输出。‡ 表示部分发布。R2 主跑及重复的 DS 关思考裁判未举致命旗，A 的零致命是同族 Astra 裁判的结果，缺乏强独立复核。",
            "### 终局主表",
            results(d),
            fold("读用量、专项去合成题与 9421 子集", costs(d)),
            "### 选材与追查对照",
            "同栏三数按首跑及两次独立复跑排列。针 4、7 四个数分别是三次中被提名、初读覆盖、追查后覆盖、写入命中的次数。窄组同时限制复筛至 40 个候选并取消头部并回。额外重复与窄组只测写入。",
            contrast(d),
            "R2 的 B- XL 从 R1 的 10/9/10 退至 8/8/9。R2 方舟三配置 XL 初读均漏第 7 针，共 0/9。R2 的 B- 主跑 143 道 Hybrid 全程零拉取。R2 的第 4 针在三种 B 配置的 L 和 XL 都未进入精读。",
            "### 长文检出边界",
            strata(d),
            "R2 的三个种子分别有 19、18、18 份异质嵌入与局部候选窗口重叠，分母均为 20。该结果说明局部文风差异有用。同文风无突跳标题的 Pure 接近盲读，355,000 字符仅约占全文的 0.218%。均匀随机且无其他信号时覆盖受此比例约束，不能外推为所有检索算法的上界。",
            "### 实际规模与能力",
            size(d),
            "在线为普通 H/P 与 MCP 实答，跨槽测两种写入顺序。五时点为增量初写、修订、撤权、重整、第三波后可见数，含独立和受染探针。连带损失只统计未直接引用撤源的模型记忆。末列每次须同时正确回答三项。预算内记忆筛选按实际序列化字符计，峰值见读用量表。",
            capacities(d),
        ]
    )


if __name__ == "__main__":
    print(board(json.loads(BOOK.read_bytes())))
