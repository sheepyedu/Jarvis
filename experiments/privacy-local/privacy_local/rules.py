"""Offline rule decisions and additive localization for both privacy candidate states."""

from __future__ import annotations

import re
import unicodedata
from dataclasses import asdict, dataclass
from datetime import date

import phonenumbers as pn
from email_validator import EmailNotValidError, validate_email
from stdnum import iban, luhn
from stdnum.cn import ric


@dataclass(frozen=True)
class Hit:
    start: int
    end: int
    rule: str
    confirm: bool
    reason: str
    region: str | None = None


def normalized(text):
    """Create a matching view and map each character back to its source code point."""
    out, index = [], []
    for i, ch in enumerate(text):
        if ch in "\u200b\u200c\u200d\ufeff\u2060":
            continue
        if "\uff01" <= ch <= "\uff5e" or ch == "\u3000":
            ch = unicodedata.normalize("NFKC", ch)
        if ch in "‐‑‒–—−":
            ch = "-"
        if ch.isdecimal():
            ch = str(unicodedata.decimal(ch))
        out.append(ch)
        index.append(i)
    return "".join(out), index


# Keep non-ASCII surrounding prose outside an ordinary ASCII email address.
MAIL = re.compile(
    r"(?<![a-z0-9.!#$%&'*+/=?^_{}|~@-])"
    r"[a-z0-9.!#$%&'*+/=?^_{}|~-]{1,64}@"
    r"(?:[a-z0-9-]{1,63}\.){1,12}[a-z]{2,63}(?![a-z0-9_@-])",
    re.IGNORECASE | re.ASCII,
)
MAIL_WORD = re.compile(
    r"""[^\s,;，；。!?"<>()\[\]{}:/@]{1,64}@[^\s,;，；。!?"<>()\[\]{}:/@]{1,253}"""
)
ROLE = re.compile(
    r"^(?:support|help|info|admin|sales|press|office|service|contact|no-?reply|postmaster)@",
    re.IGNORECASE,
)
RIC = re.compile(
    r"(?<![A-Za-z0-9])[0-9](?:[ \t-]?[0-9]){16}[ \t-]?[0-9xX](?![A-Za-z0-9])"
)
LONG_CARD = re.compile(r"(?<![a-zA-Z0-9])\d(?:[ -]?\d){12,18}(?![a-zA-Z0-9])")
IBAN_TEXT = re.compile(
    r"(?<![A-Za-z0-9])[A-Za-z]{2}\d{2}(?:[A-Za-z0-9]{1,30}|(?:[ -][A-Za-z0-9]{1,4}){2,8})(?![A-Za-z0-9])"
)
PHONE_EXT = re.compile(
    r"[ \t]*(?:转(?:分机)?|分机|ext(?:ension)?\.?|x)[ \t]*[:.]?[ \t]*\d{1,6}(?!\d)",
    re.IGNORECASE,
)
MOBILE_CN = re.compile(r"1[3-9]\d{9}$")
DIAL_CN = re.compile(r"0\d{9,11}$")
CUES = re.compile(
    r"例子|示例|举例|样例|假设|假邮箱|虚构|测试|占位|沙箱|模拟|样张|公开|官网|公示|通用邮箱|客服|"
    r"订单号?|快递单|物流单|运单|工单|商品|批次|批号|货号|序列号|零件|色号|数量|总访问量|条形码|条码|"
    r"(?<![a-z])(?:test(?:ing)?|demo|dummy|sandbox|public|placeholder|fictional|sample|example(?!\.)|"
    r"mock|fake|fixture|support desk|hotline|order|invoice|ticket|parcel|shipment|tracking|reference|"
    r"part number|product|batch|isbn|sku)(?![a-z])",
    re.IGNORECASE,
)
# Format alone can justify a private label for structured standalone values, subject to these exclusions.
CONTACT = re.compile(
    r"邮箱|邮件|联系|电话|手机|微信|支付宝|账号|账户|paypal|alipay|username|login|payment|热线|回电|座机|新号|号码|拨打|加我|打给|短信|收信|收件|"
    r"打.{0,3}$|[eE]-?mail|phone|whatsapp|(?:^|[^a-z])(?:mobile|tel|text|sms|inbox|call|reach|landline|fax)(?![a-z])",
    re.IGNORECASE,
)
FINANCE = re.compile(
    r"银行|银行卡|卡号|入账|账户|户头|转账|工资户|汇款|账号|存折|收款|结算户|"
    r"\b(?:bank|card|iban|account|deposit|payroll|pan)\b",
    re.IGNORECASE,
)
BREAK = re.compile(r"[\n\r。!?！？，,;；]")
QUOTE = ' \n\r\t"()[]<>【】“”「」『』‘’.,。'
PERSONAL = re.compile(
    r"我的|个人|私人|本人|找我|我用|我家|\b(?:my|personal|private|mine)\b",
    re.IGNORECASE,
)
WECHAT_ID = re.compile(
    r"(?<![A-Za-z0-9_])wxid_[A-Za-z0-9_-]{5,32}(?![A-Za-z0-9_-])", re.IGNORECASE
)
ACCOUNT_FIELD = re.compile(
    r"(?P<key>微信(?:号|账号|ID)?|(?<![a-zA-Z0-9_])QQ(?:号码|号)?|支付宝(?:账号|帐号)?|抖音号|微博(?:账号|ID)|"
    r"小红书号|学号|工号|用户名|用户ID|登录名|登录账号|账号|帐号|账户|"
    r"(?<![a-zA-Z])(?:WeChat|Weixin|QQ|Alipay|PayPal|Telegram|WhatsApp|Instagram|GitHub|Discord|Steam|"
    r"TikTok|user[ _-]?name|user[ _-]?id|user(?=[\s\x22\x27]*[:=])|login[ _-]?id|account[ _-]?id|handle)(?![a-zA-Z]))"
    r"(?:[ \t]*(?:号|ID|账号|帐号|用户名|handle))?"
    r"""[ \t"']*(?P<bind>[:=]|为|是|(?:上)?搜(?:索)?|加|改成|(?:is|at)\b|[ \t]+|(?=[A-Za-z_0-9@]))"""
    r"""[ \t"'“「]*(?P<value>@?[a-zA-Z0-9_][a-zA-Z0-9_.-]{2,63})(?![a-zA-Z0-9_@-])""",
    re.IGNORECASE,
)
ACCOUNT_ZH = re.compile(
    r"(?:微信号?|用户名|昵称|登录名|账户|账号|帐号)[ \t]*(?:是|为|搜(?:索)?|[:=]|改成)?[ \t]*"
    r'(?:[“「"](?P<q>[^”」"\r\n]{2,32})[”」"]|(?P<c>[\u4e00-\u9fff][\u4e00-\u9fffA-Za-z0-9_]{1,20}?)(?=就能加|就行|加我))'
)
BANK_FIELD = re.compile(
    r"(?:银行(?:账号|帐号|账户)|工资户|结算户|收款(?:账号|帐号|账户)|存折号|"
    r"(?<![a-z])(?:bank[ _-]*account(?:[ _-]*(?:number|no\.?))?|account[ _-]*(?:number|no\.?))(?![a-z]))"
    r"""[ \t"'：:=]*(?:是|为|is\b)?[ \t"'：:=]*(?P<value>\d(?:[ -]?\d){5,21})(?!\d)""",
    re.IGNORECASE,
)
SECRET_FIELD = re.compile(
    r"(?:密码|口令|验证码|校验码|开箱码|取件码|门禁码|(?<![a-z])(?:password|passcode|pwd|pin|otp)(?![a-z]))"
    r"""[ \t"']*(?:[:=]|为|是|改成|设为|is\b)[ \t"'“「]*(?P<value>[^\s,，。;；"”「」]{4,64})""",
    re.IGNORECASE,
)
SKIP_VALUE = re.compile(
    r"(?:none|null|undefined|empty|unknown|guest|admin|user|username|example|password|reset|test|"
    r"forgot|not|invalid|your|here|account|login|locked|support|platform|the|this|notset|[xX*•_]+)",
    re.IGNORECASE,
)


def context(s, a, b):
    """Read the surrounding clause, without treating example.org inside an address as a cue."""
    before = s[max(0, a - 76) : a]
    after = s[b : b + 48]
    left = BREAK.split(before)[-1]
    right = BREAK.split(after)[0]
    alone = (
        a <= 76
        and len(s) - b <= 48
        and not before.strip(QUOTE)
        and not after.strip(QUOTE)
    )
    return left + " " + right, alone


def is_card(number):
    n = len(number)
    prefix = int(number[:2])
    brand = (
        number.startswith("4")
        and n in (13, 16, 19)
        or (51 <= prefix <= 55 or 2221 <= int(number[:4]) <= 2720)
        and n == 16
        or prefix in (34, 37)
        and n == 15
        or prefix == 62
        and 16 <= n <= 19
        or number.startswith(("6011", "65"))
        and n in (16, 19)
        or 3528 <= int(number[:4]) <= 3589
        and n == 16
    )
    return brand and len(set(number)) > 1 and luhn.is_valid(number)


def phones(s, region):
    # Translate 00 into a plus while keeping every original position stable.
    spoken = str.maketrans(
        "零〇一幺二两三四五六七八九壹贰叁肆伍陆柒捌玖", "0011223456789123456789"
    )
    s = re.sub(
        r"[零〇一幺二两三四五六七八九壹贰叁肆伍陆柒捌玖0-9]{2,}",
        lambda m: m[0].translate(spoken),
        s,
    )
    s = re.sub(r"(?<=\d)·(?=\d)", "-", s)

    def international_prefix(m):
        preceding = s[max(0, m.start() - 20) : m.start()].rstrip(" \t().-")
        if preceding and preceding[-1].isdigit():
            return "00"
        return " +"

    dial = re.sub(r"(?<![\d+])00(?=[ -]?[1-9](?:[ -]?\d){5})", international_prefix, s)
    for m in pn.PhoneNumberMatcher(
        dial, region, leniency=pn.Leniency.VALID, max_tries=2000
    ):
        start, end = m.start, m.end
        if start > 0 and dial[start] == "+" and s[start - 1 : start + 1] == "00":
            start -= 1
        n = m.number
        if not pn.is_valid_number(n):
            continue
        international = m.raw_string.lstrip(" (").startswith("+") or s[
            start:end
        ].startswith("00")
        compact = re.sub(r"\D", "", s[start:end])
        if not international:
            if not pn.is_valid_number_for_region(n, region):
                continue
            if region == "CN":
                national = pn.national_significant_number(n)
                if not (
                    MOBILE_CN.fullmatch(national)
                    or (compact.startswith("0") and DIAL_CN.fullmatch("0" + national))
                ):
                    continue
        ext = PHONE_EXT.match(s, end)
        if ext:
            end = ext.end()
        if (
            start
            and s[start - 1].isascii()
            and s[start - 1].isalnum()
            or end < len(s)
            and s[end].isascii()
            and s[end].isalnum()
        ):
            continue
        yield start, end, pn.region_code_for_number(n) or region


def scan(text: str, region="CN"):
    """Return rule evidence on original [start,end) offsets. No network lookup."""
    if not isinstance(text, str):
        raise TypeError("text must be a string")
    region = region.upper()
    if region not in pn.SUPPORTED_REGIONS:
        raise ValueError(
            "provide an ISO region supported by phonenumbers, e.g. CN, US or GB"
        )
    s, index = normalized(text)
    hits = []
    used = bytearray(len(s))

    def add(a, b, kind, reason=None, country=None):
        if b <= a or any(used[a:b]):
            return
        around, bare = context(s, a, b)
        nearby = s[max(a - 70, 0) : a].split("\n")[-1].split("。")[-1]
        demo = re.search(
            r"示例|虚构|举例|假邮箱|公开|官网|沙箱|样例|模拟|测试|占位|(?:^|\s)(?:demo|test|public|sandbox|dummy|placeholder|sample|example)(?:\s|$)",
            nearby,
            re.IGNORECASE,
        )
        if CUES.search(around) or demo:
            reason = "public_example_or_nonpersonal_context"
        if kind in ("phone", "email") and not (
            bare or CONTACT.search(around) or PERSONAL.search(around)
        ):
            reason = reason or "no_contact_context"
        if kind in ("card", "iban") and not (bare or FINANCE.search(around)):
            reason = reason or "no_financial_context"
        if kind == "phone" and FINANCE.search(around) and not CONTACT.search(around):
            reason = reason or "ambiguous_number"
        hits.append(
            Hit(
                index[a],
                index[b - 1] + 1,
                kind,
                not reason,
                reason or "strong_match",
                country,
            )
        )
        used[a:b] = b"\x01" * (b - a)

    for rx in (MAIL, MAIL_WORD):
        for m in rx.finditer(s):
            address = m[0].rstrip(".")
            if rx is MAIL_WORD and address.isascii():
                continue
            try:
                validate_email(address, check_deliverability=False, allow_smtputf8=True)
            except EmailNotValidError:
                continue
            add(
                m.start(),
                m.start() + len(address),
                "email",
                "role_address" if ROLE.match(address) else None,
            )
    for m in RIC.finditer(s):
        ident = re.sub(r"[ \t-]", "", m[0]).upper()
        # Avoid promoting an unrelated 18-digit bank number as an identity document.
        if ident[6:8] not in ("18", "19", "20") and not ident.endswith("X"):
            continue
        valid = ric.is_valid(ident) and ric.get_birth_date(ident) <= date.today()
        add(*m.span(), "cn_id", None if valid else "unverified_id")
    for m in IBAN_TEXT.finditer(s):
        parts = m[0]
        # A following short English word can look like a final IBAN group.
        for stop in [len(parts)] + [
            i for i in reversed(range(len(parts))) if parts[i] in " -"
        ]:
            number = re.sub("[ -]", "", parts[:stop].upper())
            if not 15 <= len(number) <= 34:
                continue
            if iban.is_valid(number, check_country=False):
                add(
                    m.start(),
                    m.start() + stop,
                    "iban",
                    None if iban.is_valid(number) else "country_check_failed",
                )
                break
    for m in LONG_CARD.finditer(s):
        n = re.sub("[ -]", "", m[0])
        if is_card(n):
            add(*m.span(), "card")
    for m in BANK_FIELD.finditer(s):
        add(*m.span("value"), "bank_account")
    for m in WECHAT_ID.finditer(s):
        add(*m.span(), "wechat")
    for m in ACCOUNT_FIELD.finditer(s):
        key = m["key"].casefold()
        val = m["value"].rstrip(".")
        if len(val) < 3 or SKIP_VALUE.fullmatch(val):
            continue
        if (
            not m["bind"]
            and not key.startswith("qq")
            and key
            not in {
                "微信号",
                "微信账号",
                "抖音号",
                "微博账号",
                "小红书号",
                "学号",
                "工号",
                "登录账号",
                "账号",
                "帐号",
                "账户",
            }
        ):
            continue
        if key in ("账号", "帳號", "帐号", "账户") and re.search(
            r"银行|卡号|银行卡", s[max(m.start() - 5, 0) : m.start()]
        ):
            continue
        if key.startswith("qq") and not re.fullmatch("[1-9][0-9]{4,11}", val):
            continue
        if not m["bind"].strip() and val.isalpha() and not val.startswith("@"):
            continue
        if key in ("微信", "微信号", "wechat", "weixin") and not re.fullmatch(
            r"[a-zA-Z][\w-]{5,31}", val, re.ASCII
        ):
            continue
        add(m.start("value"), m.start("value") + len(val), "account")
    for m in ACCOUNT_ZH.finditer(s):
        name = "q" if m["q"] else "c"
        if not SKIP_VALUE.fullmatch(m[name]):
            add(*m.span(name), "account")
    for m in SECRET_FIELD.finditer(s):
        val = m["value"]
        if SKIP_VALUE.fullmatch(val) or not any(c.isdigit() for c in val):
            continue
        if re.fullmatch(r"[A-Za-z0-9@#_+*%$!?.&/=-]{4,64}", val):
            add(*m.span("value"), "credential_field")
    for a, b, country in phones(s, region):
        add(a, b, "phone", country=country)
    return sorted(hits, key=lambda h: (h.start, h.end))


def merge(spans):
    out = []
    for a, b in sorted(spans):
        if out and a < out[-1][1]:
            out[-1][1] = max(out[-1][1], b)
        else:
            out.append([a, b])
    return out


def apply_rules(text, previous, region="CN", explain=False):
    """Require positive rule evidence for private, keeping all candidate positions."""
    before = previous["decision"]
    if before not in {"review", "private", "no_evidence"}:
        raise ValueError("invalid previous decision")
    spans = [list(pair) for pair in previous["spans"]]
    if any(
        type(a) is not int or type(b) is not int or not 0 <= a < b <= len(text)
        for a, b in spans
    ):
        raise ValueError("invalid input span")
    rules_ran = before in {"review", "private"}
    hits = scan(text, region) if rules_ran else []
    decision = before
    if rules_ran:
        decision = "private" if any(h.confirm for h in hits) else "review"
    result = {
        "decision": decision,
        "spans": merge(spans + [[h.start, h.end] for h in hits]) if hits else spans,
    }
    if explain:
        result.update(
            before=before,
            prior_spans=spans,
            rules_ran=rules_ran,
            hits=[asdict(h) for h in hits],
        )
    return result
