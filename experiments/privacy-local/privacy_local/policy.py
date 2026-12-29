"""Offline candidate generation and context scoring for PrivacyLocal."""

import re
from dataclasses import dataclass

import numpy as np

# Scores are uncalibrated. The two thresholds have different jobs.
MASK_SCORE = 0.10
JOINT_SCORE = 0.99
REVIEW_SCORE = 0.03
MIN_CONTEXT_SCORE = 0.90

CREDENTIAL = (
    r"密[码碼]|口令|密钥|验证码|校验码|动态码|提取码|取件码|开箱码|门禁码|解压|"
    r"\b(?:pass(?:word|code|phrase)|pass(?=\s*[:=])|pwd|pin|otp|token|secret|unlock code|security code|"
    r"access code|verification code|one[ -]time code|recovery phrase|cvv|cvc)\b"
)
CONTACT = (
    r"账号|帳號|帐号|账户|户名|用户名|登录名|昵称|微信|学号|姓名|收件人|"
    r"电话|手机号?|号码|邮箱|邮件地址|地址|住址|住在|我家|身份证|护照|证件|"
    r"生日|出生|卡号|银行卡|存折|银行账户|车牌|病历号|患者编号|"
    r"\b(?:account|user[ -]?(?:name|id)|login|sign[ -]?in|handle|e-?mail|phone|mobile|"
    r"landline|contact|call|text me|address|apartment|home|residence|iban|bank|card|"
    r"passport|ssn|date of birth|dob|name|telegram|whatsapp|patient id)\b"
)
CUE = re.compile("(?:" + CREDENTIAL + "|" + CONTACT + ")", re.IGNORECASE)
STRONG = re.compile(CREDENTIAL, re.IGNORECASE)
PERSONAL = re.compile(
    r"我(?:的|家|自己|本人|现在|个人|私人|用|这|爸|妈)|本人|私人|个人|名下|给我|找我|"
    r"联系我|打给我|发到我|寄到我|\b(?:my|mine|me|personal|private|his|her)\b",
    re.IGNORECASE,
)
BOUND = re.compile(
    r"(?:" + CREDENTIAL + "|" + CONTACT + r""")["' \t]*[:=：]["' \t]*$""", re.IGNORECASE
)
EXAMPLE = re.compile(
    r"示例|举例|样例|虚构|测试|占位|公开|官网|沙箱|样张|掩码|尾号|"
    r"\b(?:example(?!\.)|fictional|public|placeholder|tutorial|dummy|sandbox|demo|"
    r"fixture|mock|test|masked|last four)\b|[*＊•]{2,}|[xX]{4,}",
    re.IGNORECASE,
)
EXT = re.compile(
    r"\s*(?:转|分机|ext(?:ension)?\.?|x)\s*[:：]?\s*\d{1,6}\b", re.IGNORECASE
)
GAP = re.compile(r"[\s\-./·+_@#():：（）\u200b\u200c]{1,4}")
LITERAL = re.compile(r"[A-Za-z0-9_+.!#$%&'*=?^@~/-]+")
FIELD = re.compile(
    r"(?:" + CREDENTIAL + r"|用户名|账号|帐号|登录名|昵称|微信号?|"
    r"\b(?:user[ -]?(?:name|id)|handle|account id)\b)",
    re.IGNORECASE,
)
END = re.compile(r"[\r\n，。；、;,！？]|[.!?](?=\s|$)")
HAN = re.compile(r"[\u3400-\u9fff]")
TAIL = re.compile(r"[\u3400-\u9fff]{1,3}(?=[，。；、,;\r\n]|$)")
BINDING = re.compile(r"\b(?:is|was|to)\s+|[:：=]\s*", re.IGNORECASE)
LEADING = re.compile(r"""(?:[ \t"':=：]|是|为|设成|改成|\bis\b)*""", re.IGNORECASE)
MAIL = re.compile(
    r"(?<![\w.+-])[a-z0-9_+.-]{1,64}[@＠][a-z0-9.-]{1,128}\.[a-z]{2,24}\b",
    re.IGNORECASE | re.ASCII,
)
DIGITS = re.compile(r"(?<!\d)[+＋]?\d(?:[ .·()（）-]?\d){6,21}(?!\d)")
SIGNIN = re.compile(
    r"\b(?:to (?:log|sign) in|is my (?:password|username|login|pin))\b", re.IGNORECASE
)


def combine(items):
    result = []
    for a, b in sorted(items):
        if a >= b:
            continue
        if result and a <= result[-1][1]:
            result[-1] = (result[-1][0], max(b, result[-1][1]))
        else:
            result.append((a, b))
    return result


def trim(text, a, b):
    while a < b and text[a].isspace():
        a += 1
    while a < b and text[b - 1].isspace():
        b -= 1
    return a, b


def complete(text, spans):
    """Preserve the original union, close separator gaps and truncated Latin literals."""
    pieces = combine(spans)
    if not pieces:
        return []
    added = []
    j = 0
    for m in LITERAL.finditer(text):
        while j < len(pieces) and pieces[j][1] <= m.start():
            j += 1
        if j == len(pieces):
            break
        if pieces[j][0] < m.end() and len(m[0]) <= 160:
            added.append(m.span())
    result = []
    for a, b in combine(pieces + added):
        if result and GAP.fullmatch(text, result[-1][1], a):
            a = result.pop()[0]
        match = EXT.match(text, b)
        if match and any(c.isdigit() for c in text[a:b]):
            b = match.end()
        # Boundary recovery for a long unsegmented CJK piece near a clause delimiter.
        if b - a >= 4 and len(HAN.findall(text[a:b])) >= 4:
            tail = TAIL.match(text, b)
            if tail:
                b = tail.end()
        result.append((a, b))
    return combine(result)


def extra_values(text):
    """Conservative coverage of field values. May include surrounding words."""
    candidates = [m.span() for rx in (MAIL, DIGITS) for m in rx.finditer(text)]
    for m in FIELD.finditer(text):
        start = m.end()
        limit = min(start + 64, len(text))
        cut = END.search(text, start, limit)
        stop = cut.start() if cut else limit
        # Bound the extra mask to the nearby clause, even when a value has spaces.
        if stop <= start:
            continue
        piece = text[start:stop]
        a = start + LEADING.match(piece).end()
        # For English prose, skip intervening phrases such as "for my account is".
        if m[0].isascii():
            bind = BINDING.search(piece, 0, 42)
            if bind and not piece[: bind.start()].strip().startswith(('"', "'")):
                a = start + bind.end()
            if not bind and a == start and not STRONG.fullmatch(m[0]):
                continue
        # A terminal mark may be part of a password. Prefer covering that character.
        if cut and STRONG.fullmatch(m[0]) and cut[0] in ".?!！？":
            stop += 1
        if a < stop:
            candidates.append(trim(text, a, stop))
    for m in SIGNIN.finditer(text):
        prefix = text[max(0, m.start() - 48) : m.start()]
        prev = re.search(r"\S+\s*$", prefix)
        if prev:
            candidates.append(
                trim(text, m.start() - len(prefix) + prev.start(), m.start())
            )
    return candidates


@dataclass
class Evidence:
    text: str
    union: list
    offsets: list
    high: np.ndarray
    joint: np.ndarray

    def relaxed(self, threshold):
        additions = [self.offsets[i] for i in np.flatnonzero(self.high >= threshold)]
        # Trimming is done per token to match the baseline's outer boundary convention.
        return combine(self.union + additions)

    def contextual(self):
        """Joint score with evidence of personal use near the same position."""
        best = 0.0
        for i in np.flatnonzero(self.joint >= MIN_CONTEXT_SCORE):
            a, b = self.offsets[i]
            left = self.text[max(0, a - 56) : a]
            left = left[max(left.rfind("\n"), left.rfind("。")) + 1 :]
            region = left + self.text[a : b + 32].split("\n")[0].split("。")[0]
            if EXAMPLE.search(region):
                continue
            if BOUND.search(left) or (PERSONAL.search(region) and CUE.search(region)):
                best = max(best, float(self.joint[i]))
        return best

    def decision(self, guarded, context_score):
        if guarded and context_score >= JOINT_SCORE:
            return "private"
        if (
            guarded
            or CUE.search(self.text)
            or self.high.max(initial=0.0) >= REVIEW_SCORE
            or not self.text.strip()
            or not len(self.high)
        ):
            return "review"
        return "no_evidence"
