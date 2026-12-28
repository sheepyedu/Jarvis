"""Fixed, read-only provider adapters. Only the app's signed copy runs. Input from stdin."""
import base64
import csv
import hashlib
import io
import json
import os
import re
import secrets
import sqlite3
import ssl
import sys
import time
import urllib.error
import urllib.parse as url
import urllib.request
import webbrowser
from contextlib import closing
from datetime import datetime, timezone, timedelta
from html.parser import HTMLParser
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

CLOUD = ("google-workspace", "ms-teams", "linear", "slack")
APPLE = ("apple-reminders", "apple-notes", "apple-weather")
SERVICES = APPLE + CLOUD + ("wechat-export", "wecom")
HOSTS = {"www.googleapis.com", "gmail.googleapis.com", "oauth2.googleapis.com",
         "login.microsoftonline.com", "graph.microsoft.com", "api.linear.app", "slack.com",
         "geocoding-api.open-meteo.com", "api.open-meteo.com"}

WMO_ZH = {
    0: "晴朗", 1: "大部晴朗", 2: "局部多云", 3: "阴天",
    45: "有雾", 48: "冻雾",
    51: "毛毛雨", 53: "小雨", 55: "中度毛毛雨",
    56: "冻毛毛雨", 57: "较强冻毛毛雨",
    61: "小雨", 63: "中雨", 65: "大雨",
    66: "小冻雨", 67: "大冻雨",
    71: "小雪", 73: "中雪", 75: "大雪", 77: "米雪",
    80: "小阵雨", 81: "中阵雨", 82: "强阵雨",
    85: "小阵雪", 86: "大阵雪",
    95: "雷阵雨", 96: "雷阵雨伴冰雹", 99: "强雷阵雨伴冰雹",
}

GOOGLE_SCOPES = {
    "drive": "https://www.googleapis.com/auth/drive.metadata.readonly",
    "calendar": "https://www.googleapis.com/auth/calendar.readonly",
    "gmail": "https://www.googleapis.com/auth/gmail.readonly",
}


class Failure(Exception):
    pass


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        raise Failure("redirect")


def fetch(uri, headers, body=None):
    p = url.urlsplit(uri)
    if p.scheme != "https" or p.netloc not in HOSTS or p.fragment:
        raise Failure("destination")
    ca = Path(__file__).resolve().parents[1] / "Connector/dependencies/certifi/cacert.pem"
    ctx = ssl.create_default_context(cafile=str(ca) if ca.exists() else None)
    opener = urllib.request.build_opener(NoRedirect(), urllib.request.HTTPSHandler(context=ctx))
    req = urllib.request.Request(uri, data=body, headers=headers)
    for attempt in range(3):
        try:
            with opener.open(req, timeout=20) as response:
                raw = response.read(8388609)
                if len(raw) > 8388608:
                    raise Failure("size")
                return json.loads(raw)
        except urllib.error.HTTPError as e:
            if e.code in (401, 403) or (body and "token" in p.path):
                raise Failure("auth") from None
            if e.code == 429:
                raise Failure("rate") from None
            if e.code < 500 or attempt == 2:
                raise Failure("api") from None
            time.sleep(1 + attempt)
        except (TimeoutError, urllib.error.URLError):
            if attempt == 2:
                raise Failure("network") from None


def millis(value):
    if value is None or isinstance(value, bool):
        raise Failure("format")
    s = str(value).strip()
    if not s:
        raise Failure("format")
    if re.fullmatch(r"\d{9,13}(\.\d+)?", s):
        num = float(s)
        if num <= 0 or num != num or num == float("inf"):
            raise Failure("format")
        return int(num * (1 if num >= 10**12 else 1000))
    norm = s.replace("Z", "+00:00")
    if re.fullmatch(r"\d{4}/\d{1,2}/\d{1,2}(?:[ T]\d{1,2}:\d{2}(?::\d{2})?)?", norm):
        parts = re.split(r"[ T]", norm, maxsplit=1)
        y, mo, d = parts[0].split("/")
        norm = f"{int(y):04d}-{int(mo):02d}-{int(d):02d}" + (" " + parts[1] if len(parts) > 1 else "")
    try:
        dt = datetime.fromisoformat(norm)
    except ValueError:
        raise Failure("format") from None
    return int(dt.timestamp() * 1000)


def entry(key, stamp, title, body, mine=None):
    if not key or not stamp or not isinstance(title,str) or not isinstance(body,str):
        raise Failure("format")
    return (str(key), millis(stamp), mine, title[:500], body[:12000])


class Plain(HTMLParser):
    def __init__(self):
        super().__init__()
        self.parts=[]
    def handle_data(self,data):
        self.parts.append(data)
    def handle_starttag(self,tag,attrs):
        if tag in ("br","p","div"): self.parts.append("\n")


def renew(kind, key, transport):
    if not key.startswith("{"):
        return key, None
    if kind not in ("google-workspace","ms-teams"):
        raise Failure("auth")
    data=json.loads(key)
    form = {k:data[k] for k in ("client_id","client_secret","refresh_token") if data.get(k)}
    if not form.get("client_id") or not form.get("refresh_token"): raise Failure("auth")
    form["grant_type"]="refresh_token"
    if kind=="google-workspace":
        target="https://oauth2.googleapis.com/token"
    else:
        tenant=str(data.get("tenant") or "organizations").strip()
        if not re.fullmatch(r"[A-Za-z0-9.-]{1,128}",tenant): raise Failure("auth")
        target=f"https://login.microsoftonline.com/{tenant}/oauth2/v2.0/token"
    token=transport(target,{"Content-Type":"application/x-www-form-urlencoded"},url.urlencode(form).encode())
    if not token.get("access_token"): raise Failure("auth")
    if token.get("refresh_token"): data["refresh_token"]=token["refresh_token"]
    return token["access_token"],json.dumps(data)


def oauth_login(kind, payload, transport=fetch, open_browser=None):
    if kind not in ("google-workspace", "ms-teams"):
        raise Failure("source")
    client_id = str(payload.get("client_id") or "").strip()
    client_secret = str(payload.get("client_secret") or "").strip()
    client_json = str(payload.get("client_json") or "").strip()
    scope = str(payload.get("scope") or "").strip()
    tenant = str(payload.get("tenant") or "organizations").strip()

    if kind == "google-workspace":
        if client_json:
            path = Path(client_json)
            if path.is_symlink() or not path.is_file() or path.stat().st_size > 65536:
                raise Failure("auth")
            cfg = json.loads(path.read_text("utf-8")).get("installed") or {}
            client_id = str(cfg.get("client_id") or "").strip()
            client_secret = str(cfg.get("client_secret") or "").strip()
        if not client_id:
            raise Failure("auth")
        oauth_scope = GOOGLE_SCOPES.get(scope or "drive")
        if not oauth_scope:
            raise Failure("scope")
        auth_endpoint = "https://accounts.google.com/o/oauth2/v2/auth"
        token_endpoint = "https://oauth2.googleapis.com/token"
        host_label = "127.0.0.1"
    else:
        if not client_id:
            raise Failure("auth")
        if not re.fullmatch(r"[A-Za-z0-9.-]{1,128}", tenant):
            raise Failure("auth")
        if payload.get("channel_mode") == "channel" or "groupId=" in scope or "/" in scope:
            oauth_scope = "offline_access ChannelMessage.Read.All"
        elif payload.get("channel_mode") == "chat":
            oauth_scope = "offline_access Chat.Read"
        else:
            oauth_scope = "offline_access Chat.Read ChannelMessage.Read.All"
        auth_endpoint = f"https://login.microsoftonline.com/{tenant}/oauth2/v2.0/authorize"
        token_endpoint = f"https://login.microsoftonline.com/{tenant}/oauth2/v2.0/token"
        host_label = "localhost"

    state = secrets.token_urlsafe(32)
    verifier = secrets.token_urlsafe(56)
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).decode().rstrip("=")
    start_path = "/start/" + secrets.token_urlsafe(20)
    holder = {}

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def setup(self):
            self.request.settimeout(8)
            super().setup()

        def do_GET(self):
            u = url.urlsplit(self.path)
            if u.path == start_path:
                self.send_response(302)
                self.send_header("Location", holder["auth_url"])
                self.send_header("Cache-Control", "no-store")
                self.send_header("Referrer-Policy", "no-referrer")
                self.end_headers()
                return
            if u.path != "/callback":
                return self.send_error(404)
            q = url.parse_qs(u.query)
            if not secrets.compare_digest(q.get("state", [""])[0].encode(), state.encode()):
                return self.send_error(403)
            self.server.code = "" if q.get("error") else q.get("code", [""])[0]
            self.send_response(200)
            self.send_header("Content-Type", "text/html;charset=utf-8")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Referrer-Policy", "no-referrer")
            self.end_headers()
            zh = self.headers.get("Accept-Language", "").lower().startswith("zh")
            title = "奇异点 · OAuth" if zh else "Oddot · OAuth"
            message = (
                "奇异点已收到授权响应，请返回应用完成连接。"
                if zh
                else "Oddot received the authorization response. Return to the app to finish connecting."
            )
            self.wfile.write(
                f'<title>{title}</title><script>history.replaceState(null,"","/done")</script>{message}'.encode()
            )

    with HTTPServer(("127.0.0.1", 0), Handler) as server:
        port = server.server_port
        redirect_uri = f"http://{host_label}:{port}/callback"
        params = {
            "client_id": client_id,
            "response_type": "code",
            "redirect_uri": redirect_uri,
            "scope": oauth_scope,
            "state": state,
            "code_challenge": challenge,
            "code_challenge_method": "S256",
        }
        if kind == "google-workspace":
            params["access_type"] = "offline"
            params["prompt"] = "consent"
        holder["auth_url"] = auth_endpoint + "?" + url.urlencode(params)
        start_url = f"http://{host_label}:{port}{start_path}"
        opener = open_browser or (lambda u: webbrowser.open(u, new=2))
        if not opener(start_url):
            raise Failure("network")
        server.timeout = 2
        deadline = time.monotonic() + 270
        while not hasattr(server, "code"):
            if time.monotonic() > deadline:
                raise Failure("auth")
            server.handle_request()
        code = server.code
    if not code:
        raise Failure("auth")
    form = {
        "grant_type": "authorization_code",
        "client_id": client_id,
        "code": code,
        "redirect_uri": redirect_uri,
        "code_verifier": verifier,
    }
    if client_secret:
        form["client_secret"] = client_secret
    token = transport(
        token_endpoint,
        {"Content-Type": "application/x-www-form-urlencoded"},
        url.urlencode(form).encode(),
    )
    if not isinstance(token, dict) or not (token.get("refresh_token") or token.get("access_token")):
        raise Failure("auth")
    if token.get("refresh_token"):
        saved = {"client_id": client_id, "refresh_token": token["refresh_token"]}
        if client_secret:
            saved["client_secret"] = client_secret
        if kind == "ms-teams" and tenant != "organizations":
            saved["tenant"] = tenant
        return {"secret": json.dumps(saved)}
    return {"secret": token["access_token"]}


def weather_city(city, transport=fetch):
    name = (city or "").strip()
    if not (1 <= len(name) <= 100) or any(ord(ch) < 32 for ch in name):
        raise Failure("scope")
    geo = None
    for lang in ("zh", "en"):
        res = transport(
            "https://geocoding-api.open-meteo.com/v1/search?"
            + url.urlencode({"name": name, "count": 1, "language": lang, "format": "json"}),
            {"Accept": "application/json"},
        )
        items = res.get("results") if isinstance(res, dict) else None
        if isinstance(items, list) and items:
            geo = items[0]
            break
    if not geo:
        raise Failure("scope")
    lat = float(geo["latitude"])
    lon = float(geo["longitude"])
    place = str(geo.get("name") or name)
    admin = str(geo.get("admin1") or "")
    country = str(geo.get("country") or "")
    label = " · ".join(p for p in [place, admin if admin and admin != place else "", country] if p)
    data = transport(
        "https://api.open-meteo.com/v1/forecast?"
        + url.urlencode(
            {
                "latitude": f"{lat:.4f}",
                "longitude": f"{lon:.4f}",
                "current": "temperature_2m,apparent_temperature,relative_humidity_2m,weather_code,wind_speed_10m",
                "daily": "weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max",
                "timezone": "auto",
                "forecast_days": 3,
            }
        ),
        {"Accept": "application/json"},
    )
    if not isinstance(data, dict) or not isinstance(data.get("current"), dict):
        raise Failure("format")
    cur = data["current"]
    code = int(cur.get("weather_code", -1))
    cond = WMO_ZH.get(code, f"天气代码 {code}")
    lines = [
        f"地点：{label}",
        f"当前：{cond}，{cur.get('temperature_2m', '?')}°C（体感 {cur.get('apparent_temperature', '?')}°C）",
        f"湿度：{cur.get('relative_humidity_2m', '?')}% · 风速：{cur.get('wind_speed_10m', '?')} km/h",
    ]
    daily = data.get("daily") or {}
    dates = daily.get("time") or []
    tmax = daily.get("temperature_2m_max") or []
    tmin = daily.get("temperature_2m_min") or []
    dcode = daily.get("weather_code") or []
    pop = daily.get("precipitation_probability_max") or []
    for i, day in enumerate(dates[:3]):
        dc = int(dcode[i]) if i < len(dcode) else -1
        dcond = WMO_ZH.get(dc, "—")
        lo = tmin[i] if i < len(tmin) else "?"
        hi = tmax[i] if i < len(tmax) else "?"
        rain = f" · 降水 {pop[i]}%" if i < len(pop) and pop[i] is not None else ""
        lines.append(f"{day}：{dcond} {lo}°C ~ {hi}°C{rain}")
    now_iso = datetime.now(timezone.utc).isoformat(timespec="seconds")
    return [entry("forecast", now_iso, f"天气 · {place}", "\n".join(lines))]


def collect(kind, token, scope, transport=fetch):
    if kind not in CLOUD: raise Failure("source")
    token, renewed = renew(kind, token.strip(), transport)
    if not re.fullmatch(r"[!-~]{6,16384}",token): raise Failure("auth")
    header = {"Authorization":token if kind=="linear" and token.startswith("lin_api_") else "Bearer "+token}
    records, seen = {}, set()
    def add(row):
        if row[0] in records or len(records)<1000:
            records[row[0]]=row
    def call(endpoint, params=None, post=None):
        uri=endpoint+("?"+url.urlencode(params) if params else "")
        key=(uri,json.dumps(post,sort_keys=True))
        if key in seen: raise Failure("cursor")
        seen.add(key)
        if len(seen)>300: raise Failure("size")
        result=transport(uri,{**header,"Content-Type":"application/json"},json.dumps(post).encode() if post else None)
        if not isinstance(result,dict): raise Failure("format")
        if result.get("errors") or result.get("error") or result.get("ok") is False:
            problem=result.get("error","")
            if problem in ("invalid_auth","token_revoked","token_expired","missing_scope","not_authed"): raise Failure("auth")
            if problem in ("ratelimited","rate_limited"): raise Failure("rate")
            raise Failure("api")
        return result

    if kind=="google-workspace":
        service=scope or "drive"
        if service=="drive":
            path="https://www.googleapis.com/drive/v3/files"
            options=dict(q="trashed = false",pageSize=100,orderBy="modifiedTime desc",supportsAllDrives="true",
                         includeItemsFromAllDrives="true",fields="nextPageToken,incompleteSearch,files(id,name,modifiedTime,mimeType,webViewLink)")
        elif service=="calendar":
            path="https://www.googleapis.com/calendar/v3/calendars/primary/events"
            now=datetime.now(timezone.utc)
            options=dict(singleEvents="true",orderBy="startTime",maxResults=250,timeMin=(now-timedelta(days=30)).isoformat(),
                         timeMax=(now+timedelta(days=30)).isoformat())
        elif service=="gmail":
            path="https://gmail.googleapis.com/gmail/v1/users/me/messages"
            options=dict(maxResults=50)
        else: raise Failure("scope")
        while True:
            page=call(path,options)
            if page.get("incompleteSearch"): raise Failure("scope")
            if service=="drive":
                for f in page["files"]:
                    add(entry(f["id"],f["modifiedTime"],f["name"],f["mimeType"]+"\n"+f.get("webViewLink","")))
            elif service=="calendar":
                for e in page["items"]:
                    if e.get("status")=="cancelled" or e.get("visibility")=="private": continue
                    d=e["start"]
                    add(entry(e["id"],d.get("dateTime") or d["date"],e.get("summary","Event"),e.get("location","")))
            else:
                for m in page.get("messages",[]):
                    if len(records)>=100:break
                    full=call(path+"/"+url.quote(m["id"],safe=""),{"format":"metadata","metadataHeaders":"Subject"})
                    subject=next((h["value"] for h in (full.get("payload") or {}).get("headers",[]) if h["name"].lower()=="subject"),"Gmail")
                    add(entry(m["id"],full["internalDate"],subject,full.get("snippet",""),int("SENT" in full.get("labelIds",[]))))
            if not page.get("nextPageToken") or len(records)>=(100 if service=="gmail" else 1000): break
            options["pageToken"]=page["nextPageToken"]
    elif kind=="linear":
        cursor=None
        query="""query OddotIssues($after:String){issues(first:50,after:$after,orderBy:updatedAt){
          nodes{id identifier title description updatedAt url state{name}}
          pageInfo{hasNextPage endCursor}}}"""
        while True:
            page=call("https://api.linear.app/graphql",post={"query":query,"variables":{"after":cursor}})["data"]["issues"]
            for x in page["nodes"]:
                add(entry(x["id"],x["updatedAt"],x["identifier"]+" · "+x["title"],
                          x["state"]["name"]+"\n"+(x.get("description") or "")+"\n"+x["url"]))
            info=page["pageInfo"]
            if not info["hasNextPage"] or len(records)>=1000: break
            cursor=info["endCursor"]
            if not cursor: raise Failure("cursor")
    elif kind=="slack":
        channel=scope.strip().split("/archives/")[-1].split("/")[0].split("?")[0]
        if not re.fullmatch(r"[CGD][A-Z0-9]{5,24}",channel): raise Failure("scope")
        opts=dict(channel=channel,limit=100)
        for _ in range(10):
            page=call("https://slack.com/api/conversations.history",opts)
            if page.get("ok") is not True: raise Failure("api")
            for m in page["messages"]:
                if not m.get("text") or m.get("subtype") in ("message_deleted","channel_join"):continue
                add(entry(channel+":"+m["ts"],m["ts"],channel+" · "+m.get("user","Slack"),m["text"]))
            cursor=page.get("response_metadata",{}).get("next_cursor")
            if not cursor:
                if page.get("has_more"):raise Failure("cursor")
                break
            opts["cursor"]=cursor
    else:
        value=scope.strip()
        if value.startswith("https://"):
            link=url.urlsplit(value)
            if link.netloc not in ("teams.microsoft.com","teams.cloud.microsoft"):raise Failure("scope")
            segments=link.path.strip("/").split("/")
            if segments[:2]==["l","channel"] and len(segments)>2:
                value=url.parse_qs(link.query).get("groupId",[""])[0]+"/"+url.unquote(segments[2])
            elif segments[:2]==["l","chat"] and len(segments)>2:
                value=url.unquote(segments[2])
            else:raise Failure("scope")
        parts=value.split("/",1)
        if not all(re.fullmatch(r"[\w.@:-]{2,255}",piece) and piece not in (".","..") for piece in parts):raise Failure("scope")
        ids=[url.quote(value,safe="") for value in parts]
        path=("chats/"+ids[0] if len(ids)==1 else "teams/"+ids[0]+"/channels/"+ids[1])
        prefix="https://graph.microsoft.com/v1.0/"+path+"/messages"
        uri=prefix+"?$top=50"+("&$expand=replies" if len(ids)==2 else "")
        def graph(link):
            target=url.urlsplit(link)
            expected=url.unquote(url.urlsplit(prefix).path)
            actual=url.unquote(target.path)
            if (target.scheme!="https" or target.netloc!="graph.microsoft.com" or target.fragment
                or ".." in actual or not (actual==expected or re.fullmatch(re.escape(expected)+r"/[^/]+/replies",actual))):
                raise Failure("destination")
            return call(link)
        def message(m):
            if m.get("deletedDateTime") or m.get("messageType","message")!="message":return
            body=m["body"]["content"] or ""
            if m["body"].get("contentType")=="html":
                parser=Plain();parser.feed(body);body="".join(parser.parts).strip()
            user=((m.get("from") or {}).get("user") or {}).get("displayName","Teams")
            if body:add(entry(m["id"],m.get("lastModifiedDateTime") or m["createdDateTime"],user,body))
        while uri:
            page=graph(uri)
            for m in page["value"]:
                if len(records)>=1000:break
                message(m)
                for reply in m.get("replies",[]):message(reply)
                more=m.get("replies@odata.nextLink")
                while more and len(records)<1000:
                    sub=graph(more)
                    for reply in sub["value"]:message(reply)
                    more=sub.get("@odata.nextLink")
            uri=page.get("@odata.nextLink") if len(records)<1000 else None
    return list(records.values()),renewed


def wechat_conversation(row, chat, meta):
    """Identify the conversation, never a group member or the message ID."""
    def field(*names):
        for source in (row, meta):
            for name in names:
                value = source.get(name)
                if value is not None and str(value).strip():
                    return str(value).strip()
        return ""

    room = field("groupId", "group_id", "chatroom_id")
    peer = room or field("chat_id", "chatId", "session", "session_id", "talker", "peer", "会话ID")
    if not peer and (chat.endswith("@chatroom") or chat.startswith("wxid_")):
        peer = chat
    flag = field("is_group", "isGroup", "是否群聊").lower()
    kind = (field("chat_type", "chatType", "会话类型") or str(meta.get("type", ""))).lower()
    if room or peer.endswith("@chatroom") or flag in ("1", "true", "yes", "是") or kind in ("group", "chatroom", "群聊"):
        kind = "group"
    elif peer.startswith("wxid_") or peer == "filehelper" or flag in ("0", "false", "no", "否") or kind in ("direct", "private", "single", "私聊", "单聊"):
        kind = "direct"
    else:
        kind = "unknown"
    return {"id": "id:" + peer if peer else "name:" + chat, "name": chat, "kind": kind}


def wechat_filter(scope):
    if (not isinstance(scope, dict) or scope.get("mode") not in ("all", "allow", "deny")
            or type(scope.get("direct")) is not bool or type(scope.get("group")) is not bool
            or not isinstance(scope.get("peers"), list)
            or not all(isinstance(p, str) and p for p in scope["peers"])):
        raise Failure("wechat_scope")
    peers = set(scope["peers"])

    def includes(chat):
        kind = chat["kind"]
        enabled = scope["direct"] and scope["group"] if kind == "unknown" else scope[kind]
        return enabled and (scope["mode"] == "all" or (chat["id"] in peers) == (scope["mode"] == "allow"))

    return includes


def archive(path, *, scope=None, list_chats=False):
    file=Path(path)
    if file.is_symlink() or not file.is_file() or file.stat().st_size>64*1024*1024:raise Failure("size")
    raw=file.read_text("utf-8-sig")
    default_chat=None
    chat_meta = {}
    owner_id=None
    is_chatlab=False
    suffix=file.suffix.lower()
    if suffix==".csv":
        rows=csv.DictReader(io.StringIO(raw))
    elif suffix in (".jsonl",".ndjson"):
        rows=[]
        for line in raw.split("\n"):
            stripped=line.strip()
            if not stripped:continue
            row = json.loads(stripped)
            if isinstance(row, dict) and row.get("_type") == "header" and isinstance(row.get("chatlab"), dict):
                is_chatlab = True
                chat_meta = row.get("meta") or {}
                default_chat = str(chat_meta.get("name") or "").strip() or None
                owner_id = str(chat_meta.get("ownerId") or "").strip() or None
                continue
            rows.append(row)
    else:
        parsed=json.loads(raw)
        if isinstance(parsed,dict):
            meta=parsed.get("meta")
            if isinstance(meta,dict) and isinstance(parsed.get("chatlab"),dict):
                is_chatlab=True
                chat_meta = meta
                default_chat=str(meta.get("name") or "").strip() or None
                owner_id=str(meta.get("ownerId") or "").strip() or None
            rows=parsed.get("messages",parsed.get("records"))
        else:
            rows=parsed
    if rows is None or (not isinstance(rows,(list,csv.DictReader))):raise Failure("format")
    includes = wechat_filter(scope) if scope is not None else None
    conversations = {}
    values={}
    for m in rows:
        if not isinstance(m,dict):raise Failure("format")
        stamp=m.get("timestamp")
        if stamp is None or stamp=="":stamp=m.get("time") or m.get("时间")
        raw_text=m.get("text")
        if raw_text is None:raw_text=m.get("body")
        if raw_text is None:raw_text=m.get("content")
        if raw_text is None:raw_text=m.get("内容")
        text=str(raw_text).strip() if raw_text is not None else ""
        # Skip empty non-text rows (images, stickers, recalls) instead of failing the entire export.
        if not text:continue
        raw_chat=m.get("chat") or m.get("title") or m.get("会话") or default_chat
        chat=str(raw_chat).strip() if raw_chat is not None else ""
        if not stamp or not chat:raise Failure("format")
        conversation = wechat_conversation(m, chat, chat_meta)
        identity = conversation["id"]
        previous = conversations.get(identity)
        if previous and previous["kind"] != conversation["kind"]:
            # An ambiguous identity must not show a different scope at import time.
            raise Failure("format")
        conversations[identity] = conversation
        if list_chats or (includes and not includes(conversation)):
            continue
        if is_chatlab and m.get("accountName") and owner_id and str(m.get("sender") or "").strip()!=owner_id:
            acc=str(m.get("accountName")).strip()
            if acc and acc!=chat and not text.startswith(f"[{acc}] "):
                text=f"[{acc}] {text}"
        if "direction" in m or "mine" in m or "方向" in m:
            direction=str(m.get("direction",m.get("mine",m.get("方向","")))).strip().lower()
            mine=1 if direction in ("sent","1","true","发出") else 0 if direction in ("received","0","false","收到") else None
        elif is_chatlab and owner_id and m.get("sender") is not None:
            mine=1 if str(m.get("sender")).strip()==owner_id else 0
        else:
            mine=None
        key=str(m.get("id") or hashlib.sha256(json.dumps([stamp,mine,text],ensure_ascii=False).encode()).hexdigest())
        event_id = [chat, key] if identity.startswith("name:") else [identity, chat, key]
        values[(identity,key)]=entry(json.dumps(event_id,ensure_ascii=False),stamp,chat,text,mine)
    # A valid file filtered to zero must replace the previous cache, even
    # though a genuinely empty or damaged export remains a failed sync.
    if not conversations:raise Failure("empty")
    return list(conversations.values()) if list_chats else list(values.values())


def commit(folder,rows,*,account=None):
    directory=Path(folder)
    directory.mkdir(parents=True,mode=0o700,exist_ok=True)
    if directory.is_symlink():raise Failure("destination")
    import tempfile
    fd,temp=tempfile.mkstemp(dir=directory)
    os.close(fd)
    try:
        with closing(sqlite3.connect(temp)) as db:
            db.execute("CREATE TABLE events(id TEXT PRIMARY KEY,ts INTEGER,mine INTEGER,title TEXT,body TEXT)")
            db.executemany("INSERT OR REPLACE INTO events VALUES(?,?,?,?,?)",rows)
            db.execute("CREATE INDEX event_time ON events(ts)")
            if account is not None:
                db.execute("CREATE TABLE binding(account TEXT NOT NULL)")
                db.execute("INSERT INTO binding VALUES(?)", (account,))
            db.commit()
        os.replace(temp,directory/"snapshot.sqlite3")
    finally:
        Path(temp).unlink(missing_ok=True)


def main():
    os.umask(0o077)
    data=json.load(sys.stdin)
    kind=data["kind"]
    if kind not in SERVICES:raise Failure("source")
    if data.get("action")=="oauth":
        print(json.dumps(oauth_login(kind,data)))
        return
    updated=None
    account=None
    if kind in CLOUD: rows,updated=collect(kind,data["secret"],data["scope"])
    elif kind=="wecom":
        runtime=Path(__file__).resolve().parents[1]/"Connector"
        sys.path.insert(0,str(runtime/"modules"))
        from oddot_connectors.wecom import Problem, snapshot
        try:
            rows,account=snapshot(runtime,Path(data["root"]),data["scope"])
        except Problem as error:
            raise Failure(str(error)) from None
    elif kind=="wechat-export":
        if data.get("action") == "list_chats":
            print(json.dumps({"chats": archive(data["scope"], list_chats=True)}, ensure_ascii=False))
            return
        if "wechatScope" in data and data["wechatScope"] is None:
            raise Failure("wechat_scope")
        rows=archive(data["scope"], scope=data.get("wechatScope"))
    elif kind=="apple-weather" and "rows" not in data:rows=weather_city(data.get("scope",""))
    else:rows=[entry(r["id"],r["time"],r["title"],r["body"]) for r in data["rows"]]
    commit(Path(data["root"])/kind,rows,account=account)
    print(json.dumps({"count":len(rows),"updated":updated}))


if __name__=="__main__":
    try:main()
    except Failure as error: print(json.dumps({"error":str(error)}))
    except (TimeoutError, OSError): print('{"error":"network"}')
    except Exception: print('{"error":"format"}')

