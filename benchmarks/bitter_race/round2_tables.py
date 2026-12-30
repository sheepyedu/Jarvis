"""Render compact public R2 tables from the numerical ledger alone."""

from statistics import mean

from r2 import MAIN, OLD, REAL, TRACKS
from results import fmt, tokens

MODES = ("hybrid", "pure")
JUDGES = ("DS", "Astra")


def cells(*columns):
    return "| " + " | ".join(map(str, columns)) + " |"


def times(r, k):
    return "/".join(f"{r[m][k]:.1f}" for m in MODES)


def summary(r):
    return [" · ".join(fmt(r[m][j]) for m in MODES) for j in JUDGES]


def main_rows(d, names):
    rows = [
        "| 轨道 | 切片 | 完成 / 有产出 | 首发 / 总秒 | 发送字符 / 次 | 写千 Token | 记忆条 / 字符 | 复制率 | 针 | 字面 H / P | DS H · P | Astra H · P |",
        "|---|---|---:|---:|---:|---|---:|---:|---:|---|---|---|",
    ]
    for t in TRACKS:
        for n in names:
            r = d["main"][t][n]
            w = r["write"]
            rows.append(
                cells(
                    t,
                    n + ("‡" if w["status"] == "partial" else ""),
                    f"{w['waves']} / {w['nonempty']}",
                    f"{w.get('first_s', 0):.1f} / {w['seconds']:.1f}",
                    f"{w['charged']:,} / {len(w['meter'])}",
                    tokens(w["usage"]),
                    f"{w['entries']} / {w['size']:,}",
                    f"{r['copy16']:.1%}",
                    f"{w['count']}/11",
                    " / ".join(f"{r[m]['det']:.3f}" for m in MODES),
                    *summary(r),
                )
            )
    return "\n".join(rows)


def read_costs(d):
    rows = [
        "| 轨道 | 切片 | 读累计秒 H/P | 单题 p95 秒 H/P | H 拉取 | Pure 峰值 | 千 Token H · P |",
        "|---|---|---|---|---|---|---|",
    ]
    for t in TRACKS:
        for n, r in d["main"][t].items():
            rows.append(
                cells(
                    t,
                    n,
                    times(r, "seconds"),
                    times(r, "p95_s"),
                    r["hybrid"]["usage"]["tools"],
                    r["pure"]["peak"],
                    " · ".join(tokens(r[m]["usage"]) for m in MODES),
                )
            )
    return "\n".join(rows)


def special(d):
    rows = ["| 轨道 | 切片 | 子集 | DS H · P | Astra H · P |", "|---|---|---|---|---|"]
    for t in TRACKS:
        for n in ("S5_S6", *REAL):
            r = d["main"][t][n]
            for key in (
                ("native15",)
                if n == "S5_S6"
                else ("pool", "special", "native15", "reversals")
            ):
                part = {
                    m: (r[m]["native15"] if n == "S5_S6" else r[m]["subsets"][key])
                    for m in MODES
                }
                rows.append(cells(t, n, key, *summary(part)))
    return "\n".join(rows)


def noise(d):
    rows = [
        "| 轨道 | 切片 | 各次针数 | DS H · P | Astra H · P |",
        "|---|---|---|---|---|",
    ]
    for t in TRACKS:
        for n in ("S5_S6", "pool_XL"):
            allruns = [d["main"][t][n], *d["noise"][t][n]]

            def cell(j, m, allruns=allruns):
                vals = [x[m][j]["capped"] for x in allruns]
                return f"{mean(vals):.3f}/{max(vals) - min(vals):.3f}/{sum(x[m][j]['fatal'] for x in allruns)}"

            rows.append(
                cells(
                    t,
                    n,
                    " / ".join(str(x["write"]["count"]) for x in allruns),
                    *[" · ".join(cell(j, m) for m in MODES) for j in JUDGES],
                )
            )
    return "\n".join(rows)


def size(d):
    rows = [
        "| 计量范围 | 文件 / SLOC | AST 语句 / 节点 | 词法单元 | 提示字符 | Python 依赖 |",
        "|---|---|---|---|---|---|",
    ]
    for k, label in [
        ("shared", "共享"),
        ("A", "A"),
        ("A*", "A 独有"),
        ("B+", "B 三种配置各"),
        ("B+*", "B 独有"),
        ("active_union", "执行并集"),
        ("all_runtime", "含旧实现"),
    ]:
        r = d["size"][k.rstrip("*")]
        if k.endswith("*"):
            r = r["exclusive"]
        rows.append(
            cells(
                label,
                f"{r['files']} / {r['sloc']:,}",
                f"{r['statements']:,} / {r['nodes']:,}",
                f"{r['lexemes']:,}",
                r.get("prompt_chars", "—"),
                ", ".join(r["dependencies"]) or "—",
            )
        )
    return "\n".join(rows)


def capacity(d):
    rows = [
        "| 轨道 | Lifecycle / I3 | H、P、MCP 回答 | 三波增量与重整 | 跨波取代 | 连带损失 | 重整恢复 | 新槽覆写 | 最终问答 H / P | Pure 峰值 1 / 2b |",
        "|---|---|---:|---|---|---:|---|---|---|---:|",
    ]
    for t in TRACKS:
        g = d["gates"][t]
        dyn = g["dynamic"]
        online = [*g["supplemental"]["actual"], *g["mcp"]["actual"]]
        passed = sum(x["correct"] for x in online)
        rows.append(
            cells(
                t,
                f"{sum(g['locked']['checks'])}/4 · {sum(g['locked']['i3'].values())}/11",
                f"{passed}/{len(online)}",
                " / ".join(str(x) for x in dyn["sizes"]),
                dyn["old_seen"] and dyn["old_hidden"] and dyn["new_seen"],
                f"{dyn['collateral']}/{dyn['denominator']}",
                dyn["restored"],
                dyn["overwrite"],
                " / ".join(
                    str(sum(a[k] for k in ("current", "restored", "new"))) + "/3"
                    for a in dyn["answers"]
                ),
                " / ".join(
                    str(max(d["main"][t][n]["pure"]["peak"] for n in group))
                    for group in (MAIN, REAL)
                ),
            )
        )
    return "\n".join(rows)


def controls(d):
    rows = [
        "| 轨道 | 切片 | 原文实际 / 上限 | 盲读 DS · Astra | 截断原文 DS · Astra | 匹配实耗记忆 DS · Astra | 主跑 Pure DS · Astra | 预知 DS · Astra |",
        "|---|---|---:|---|---|---|---|---|",
    ]
    for t in TRACKS:
        for n, r in d["controls"][t].items():
            ratios = [
                row[d["columns"].index("actual_bytes")]
                / row[d["columns"].index("target_bytes")]
                for row in r["equal"]["pure"]["rows"]
            ]
            rows.append(
                cells(
                    t,
                    n,
                    f"{mean(ratios):.1%}",
                    *[
                        " · ".join(fmt(a["pure"][j]) for j in JUDGES)
                        for a in (
                            r["blind"],
                            r["equal"],
                            d["matched_bytes"][t][n],
                            d["main"][t][n],
                            r["upper"],
                        )
                    ],
                )
            )
    return "\n".join(rows)


def funnel(d):
    rows = [
        "| 切片 | 轨道 | 不带局部候选，初读 / 追查后 / 写入 | 带局部候选，初读 / 追查后 / 引文 / 写入 |",
        "|---|---|---|---|",
    ]

    def line(a, keys):
        return " / ".join(str(sum(sum(r["funnel"][k]) for r in a)) for k in keys)

    for label, names in [("旧长文", OLD), ("2b", REAL)]:
        for t in TRACKS:
            main = [
                d["main"][t][n]["write"] if n in REAL else d["historical_results"][t][n]
                for n in names
            ]
            plain = [d["headers"][t][n] for n in names] if t in d["headers"] else []
            rows.append(
                cells(
                    label,
                    t,
                    line(plain, ("first", "after", "published")) if plain else "—",
                    line(main, ("first", "after", "cited", "published")),
                )
            )
    return "\n".join(rows)


def fold(title, content):
    return f"<details>\n<summary>{title}</summary>\n\n{content}\n\n</details>"


def stress_totals(d):
    rows = [
        "### R2 · 两套长文追加卷",
        "",
        "每组为三个种子累计。旧卷 101、307、509 只测写入。2b 的 7331、9421、12043 每模式各有 87 份答卷。千 Token 依次为非缓存输入 / 缓存输入 / 输出，裁判为未截顶 / 截顶 / 致命题数。",
        "",
        "| 压力卷 | 轨道 | 各次针数 | 写累计秒 | 写千 Token | 读累计秒 H / P | 读千 Token H · P | DS H · P | Astra H · P |",
        "|---|---|---|---:|---|---|---|---|---|",
    ]
    for label, names in (("旧长文", OLD), ("2b", REAL)):
        for t in TRACKS:
            cases = [d["main"][t][n] for n in names if n in REAL]
            writes = (
                [case["write"] for case in cases]
                if cases
                else [d["historical_results"][t][n] for n in names]
            )
            end = ["—"] * 4
            if cases:
                grades = {
                    m: {
                        j: {
                            k: (sum if k == "fatal" else mean)(
                                c[m][j][k] for c in cases
                            )
                            for k in ("uncapped", "capped", "fatal")
                        }
                        for j in JUDGES
                    }
                    for m in MODES
                }
                end = [
                    " / ".join(
                        f"{sum(c[m]['seconds'] for c in cases):.1f}" for m in MODES
                    ),
                    " · ".join(total_usage([c[m] for c in cases]) for m in MODES),
                    *summary(grades),
                ]
            rows.append(
                cells(
                    label,
                    t,
                    " / ".join(str(w["count"]) for w in writes),
                    f"{sum(w['seconds'] for w in writes):.1f}",
                    total_usage(writes),
                    *end,
                )
            )
    return "\n".join(rows)


def total_usage(records):
    return tokens({k: sum(r["usage"][k] for r in records) for k in records[0]["usage"]})


def board(d):
    return "\n\n".join(
        [
            "### R2 · 全库分诊、长文发现与动态更新",
            "[报告](ROUND_02_REPORT.md) · [脱敏逐题账本](runs/round_02.json) · [Tier-2b 追加锁](TIER2B_REALISTIC_LOCK.json)",
            "A 为 Astra，规划和整理 medium、读 low。B+ 全程开思考，规划 low、其余 high。B_hybrid 只在规划时关思考。B- 全关。冻结 v2 两位裁判与原题不变。各裁判为未截顶均分 / 截顶均分 / 致命题数，H / P 为 Hybrid / Pure。千 Token 依次为非缓存输入 / 缓存输入 / 输出。‡ 标记部分发布。写入逐次计发送字符，最多 355,000 字符、48 次。复制率按连续匹配至少 16 字符的位置并集计算。",
            "#### Tier-1 · 主跑",
            main_rows(d, MAIN),
            "#### Tier-2b · 每种子 568 份、29 题、Pure 上限 8,000 字符",
            main_rows(d, REAL),
            fold("专项去合成题及长文子集双审", special(d)),
            fold("在线读耗时与两种模式的 Token 分列", read_costs(d)),
            "#### 重复组",
            "各配置首跑及两次独立重复，裁判列为截顶均分 / 极差 / 累计致命题数。未挑优。",
            noise(d),
            "#### 复杂度与已验能力",
            size(d),
            "增量列依次是首写、修订、撤权、重整、第三波后的可见条数。撤权前另加独立与受染探针。连带损失分母是模型生成且未直接引用敏感来源的条目。最终问答检查现行口径、恢复凭据、新授权。",
            capacity(d),
            "#### 长文消融",
            "每格 3 个种子共 33 根原针。初读、追查后和引文只核原文区间，写入同时要求正文命中。关闭局部候选保留分片、复筛与追查。",
            funnel(d),
            fold(
                "相同 Pure 读模型的三组原文对照",
                "裁判按未截顶 / 截顶 / 致命排列。截断原文使用同题选中记忆的序列化 UTF-8 字节数作上限，同时遵守字符预算。表列实际字节与上限之比的逐题均值。匹配实耗记忆另将同题选中记忆裁到截断原文的实际字节数，最多差 4 字节。\n\n"
                + controls(d),
            ),
        ]
    )


if __name__ == "__main__":
    from freeze import HERE, load

    data = load(HERE / "runs/round_02.json")
    print(board(data))
    print(stress_totals(data))
