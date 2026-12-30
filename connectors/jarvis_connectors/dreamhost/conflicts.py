"""Local evidence discovery. A candidate pair is not a conclusion of conflict."""

from __future__ import annotations

import re

from .anchors import amounts

OVERVIEW = re.compile(
    r"对不上|不一致|冲突|矛盾|有出入|contradictions?|inconsistenc(?:y|ies)|discrepanc(?:y|ies)",
    re.IGNORECASE,
)
# Unknown terms are usually an entity, a period or a metric. Preserve the
# caller's specific search rather than promoting unrelated project-wide pairs.
_GENERIC = re.compile(
    r"哪些|有没有|是否|有无|存在|什么|所有|全部|相互|互相|这批|这些|之间|本次|全局|项目|"
    r"文档|文件|资料|材料|披露|报告|数据|数字|金额|数值|口径|哪里|找出|检查|核对|总结|列出|"
    r"一下|帮我|请|[/\s，。？?、,.!的中里有吗了和与下是]|"
    r"\b(?:what|which|any|all|in|this|the|documents|numbers|reports|are|find|check|list|across)\b",
    re.IGNORECASE,
)


def overview(query):
    return bool(OVERVIEW.search(query)) and not _GENERIC.sub(
        "", OVERVIEW.sub("", query)
    )


CORRECTIONS = ("更正", "修订", "重述", "勘误", "修正", "应为", "改为")
_SCENARIO = re.compile(r"预测|假设|推演|情景|预计|敏感性分析")
_YEAR = re.compile(r"(?:19|20)\d{2}")
_TEXT = re.compile(r"[\u3400-\u9fffA-Za-z0-9]+")
# Limit work per overview. Raw hits are always expanded through the regular
# foreground receipt path and must match both the query and the original text.


_BOILERPLATE = re.compile(
    r"更正|修订|重述|修正|勘误|确认|应为|原披露|调整为|更新为|修订为"
)


def _form(text):
    return "".join(_TEXT.findall(_BOILERPLATE.sub("", text)))


def _grams(text):
    return {text[i : i + 2] for i in range(len(text) - 1)}


def _facts(row):
    for sentence in re.split(r"[。；;\n]", row.text):
        if not 8 <= len(sentence) <= 300 or _SCENARIO.search(sentence):
            continue
        for token, a, b in amounts(sentence):
            if token.endswith(("年", "月", "日")) or not re.search(
                r"[.万亿%％元股倍]", token
            ):
                continue
            prefix = _form(sentence[:a])
            if len(prefix) >= 5:
                yield prefix, token, row


def _similar(key, other):
    if _YEAR.findall(key) != _YEAR.findall(other):
        return 0
    a, b = _grams(key), _grams(other)
    return len(a & b) / max(1, len(a | b))


async def candidates(index):
    matched, pending = [], []
    for clue in CORRECTIONS:
        if len(matched) >= 12:
            break
        titled = [row for row in index.rows if clue in row.title][:4]
        for source in titled + await index.sparse(clue, None, 6):
            if (
                clue not in source.text + source.title
                or source in pending
                or source in matched
            ):
                continue
            for key, amount, _ in list(_facts(source))[:3]:
                options = []
                for other in await index.sparse(key, None, 10):
                    if other.input_id == source.input_id:
                        continue
                    for phrase, value, _ in _facts(other):
                        if value != amount:
                            options.append((_similar(key, phrase), other))
                best, partner = max(
                    options, default=(0, None), key=lambda pair: pair[0]
                )
                if best >= 0.46:
                    matched.extend([source, partner])
                    break
            else:
                pending.append(source)
            if len(matched) >= 12:
                break
    # Fallback for repeated line items without an explicit revision word.
    # Keep normal search and catalogue access even when this bounded pass misses.
    known = {}
    for row in index.rows[:512]:
        for key, value, _ in _facts(row):
            if key in known:
                prior, original = known[key]
                if prior != value and original.input_id != row.input_id:
                    matched.extend([original, row])
            else:
                known[key] = (value, row)
        if len(matched) >= 12:
            break
    return list(dict.fromkeys(matched + pending))[:12]
