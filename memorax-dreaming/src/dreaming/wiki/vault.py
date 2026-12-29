"""A shared, versioned working copy. Only the final delta goes to the host."""

from __future__ import annotations

import re
import sqlite3
from collections import Counter
from dataclasses import dataclass, field, replace
from types import MappingProxyType
from uuid import UUID, uuid5

from pydantic import TypeAdapter

from .evidence import EvidenceChunk


@dataclass(frozen=True)
class Document:
    path: str
    chunks: tuple[EvidenceChunk, ...]
    text: str = field(init=False, repr=False)
    offsets: MappingProxyType = field(init=False, repr=False)

    def __post_init__(self):
        object.__setattr__(self, "chunks", tuple(self.chunks))
        object.__setattr__(self, "text", "".join(c.text for c in self.chunks))
        offsets = {}
        pos = 0
        for chunk in self.chunks:
            offsets[chunk.chunk_id] = pos
            pos += len(chunk.text)
        object.__setattr__(self, "offsets", MappingProxyType(offsets))

    @property
    def matter(self):
        return self.path.split("/")[1]

    @property
    def id(self):
        return self.chunks[0].document_id

    def intersect(self, start, size):
        for c in self.chunks:
            pos = self.offsets[c.chunk_id]
            if pos < start + size and pos + len(c.text) > start:
                yield c.chunk_id


@dataclass(frozen=True)
class Page:
    wiki_id: UUID
    version: int
    title: str
    body: str
    sources: list[int]
    links: list[int]
    chunks: list[str]
    page_type: str | None = None


_PAGES = TypeAdapter(dict[int, Page])
_WORD = re.compile(r"[a-z0-9]{2,}|[\u3400-\u9fff]", re.IGNORECASE)
_STOP = {
    "this",
    "the",
    "for",
    "now",
    "these",
    "find",
    "any",
    "from",
    "where",
    "each",
    "are",
    "how",
    "when",
    "need",
    "should",
    "could",
    "would",
    "have",
    "must",
    "like",
    "your",
    "and",
    "not",
    "both",
    "their",
    "all",
    "some",
    "that",
    "firms",
    "whom",
    "will",
    "what",
    "who",
    "why",
    "been",
    "may",
    "was",
    "has",
    "use",
    "did",
    "our",
    "which",
    "does",
    "into",
    "there",
    "after",
    "other",
    "those",
    "want",
    "relevant",
    "across",
    "over",
    "documents",
}


def _terms(query):
    return list(dict.fromkeys(t for t in _WORD.findall(query.lower()) if t not in _STOP))[:22]


def window(text, query, size):
    if len(text) <= size:
        return 0, text
    terms = set(_terms(query))
    scores = {}
    step = max(1, size // 3)
    for match in _WORD.finditer(text.lower()):
        if match[0] in terms:
            scores.setdefault(match.start() // step, set()).add(match[0])
    best = max(scores, key=lambda j: len(scores[j] | scores.get(j + 1, set())), default=0)
    start = max(0, min(len(text) - size, best * step - size // 7))
    return start, text[start : start + size]


class Vault:
    def __init__(self, task_id, docs, pages, *, scope=None):
        self.scope = scope
        self.task_id = task_id
        self.docs = MappingProxyType(dict(docs))
        self.base = pages
        self.pages = pages.copy()
        self.serial = max(pages, default=0)
        self.retired = {}
        self.agenda = None

    def snapshot(self):
        return {
            "pages": _PAGES.dump_python(self.pages, mode="json"),
            "serial": self.serial,
            "retired": self.retired,
            "agenda": self.agenda,
        }

    def restore(self, state):
        self.pages = _PAGES.validate_python(state["pages"])
        self.serial = state["serial"]
        self.retired = {int(i): v for i, v in state["retired"].items()}
        self.agenda = state["agenda"]

    def matters(self, p):
        return sorted({self.docs[n].matter for n in p.sources})

    def _rank(self, query):
        terms = _terms(query)
        if not terms:
            return sorted(self.pages)
        db = sqlite3.connect(":memory:")
        try:
            db.execute(
                "CREATE VIRTUAL TABLE pages USING fts5(title,body,tokenize='porter unicode61')"
            )

            # Separate CJK characters for unicode61, which treats a sentence as one token.
            def split(text):
                return re.sub(r"([\u3400-\u9fff])", r" \1 ", text)

            db.executemany(
                "INSERT INTO pages(rowid,title,body) VALUES(?,?,?)",
                [(i, split(p.title), split(p.body)) for i, p in self.pages.items()],
            )
            results = db.execute(
                "SELECT rowid FROM pages WHERE pages MATCH ? ORDER BY bm25(pages,4,1),rowid",
                (" OR ".join(f'"{t}"' for t in terms),),
            )
            return [i for (i,) in results]
        finally:
            db.close()

    def browse(self, fn, a):
        start = max(0, a.get("start", 0))
        query = a.get("query", "")
        ids = a.get("page_ids", [])
        if fn == "read_wiki":
            ids = ids[:6]
            size = min(max(100, a.get("size", 18000)), 18000 // max(1, len(ids)))
            return [
                {
                    "page_id": i,
                    "title": p.title,
                    "version": p.version,
                    "links": p.links,
                    "sources": p.sources,
                    "matters": self.matters(p),
                    "text": p.body[start : start + size],
                    "start": start,
                    "chars": len(p.body),
                }
                for i in ids
                if (p := self.pages.get(i))
            ]
        if fn == "list_wiki":
            rows = [
                {"page_id": i, "title": p.title, "version": p.version, "matters": self.matters(p)}
                for i, p in sorted(self.pages.items())
                if a.get("contains", "").lower() in p.title.lower()
                and (not a.get("matter") or a["matter"] in self.matters(p))
                and (not a.get("links_to") or a["links_to"] in p.links)
            ]
            return rows[start : start + min(100, max(1, a.get("limit", 80)))]
        k = min(20, max(1, a.get("k", 8)))
        cap = 5400 if ids else min(2600, 17700 // k)
        if ids:
            ids = ids[:3]
        else:
            first, deferred, seen = [], [], Counter()
            for i in self._rank(query):
                p = self.pages[i]
                group = tuple(self.matters(p))
                if a.get("matter") and a["matter"] not in group:
                    continue
                if a.get("doc_ids") and not set(p.sources).intersection(a["doc_ids"]):
                    continue
                threshold = 3 if a.get("matter") or a.get("doc_ids") else 1
                (first if seen[group] < threshold else deferred).append(i)
                seen[group] += 1
            ids = (first + deferred)[:k]
        rows = []
        for i in ids:
            if p := self.pages.get(i):
                pos, s = window(p.body, query, cap)
                rows.append(
                    {
                        "page": f"W{i}",
                        "page_id": i,
                        "title": p.title,
                        "version": p.version,
                        "links": p.links,
                        "matters": self.matters(p)[:20],
                        "doc_ids": p.sources[:35],
                        "text": s,
                        "chars": len(p.body),
                        "start": pos,
                    }
                )
        return rows

    def _current(self, i, version):
        if i not in self.pages or self.pages[i].version != version:
            raise ValueError("Missing page or version conflict. Read current page.")
        return self.pages[i]

    def edit(self, fn, a, seen, viewed):
        if fn == "create_index" and (not a["links"] or not set(a["links"]) <= viewed):
            raise ValueError("Only link pages seen in this session. Use list_wiki first.")
        i = a.get("page_id", self.serial + 1)
        old = self._current(i, a["version"]) if "page_id" in a else None
        drop = None
        if fn == "delete_wiki":
            if not a["reason"].strip():
                raise ValueError("Reason required")
            for j, page in self.pages.items():
                if not page.sources and page.links == [i]:
                    raise ValueError(f"Relink or retire dependent page W{j} first")
            drop = i
        else:
            p = old or Page(uuid5(self.task_id, f"codex:{i}"), 0, "", "", [], [], [])
            title = a.get("title", p.title).strip()
            body = a.get("body", p.body).strip()
            if not title or not body or "memorax://chunk/" in body or "\x00" in title + body:
                raise ValueError("Provide a title and body. Cite numeric IDs only.")
            sources = list(dict.fromkeys(a.get("sources", p.sources)))
            links = list(dict.fromkeys(a.get("links", p.links)))
            prior = set(p.chunks)
            if fn == "merge_wiki":
                drop = a["other_id"]
                other = self._current(drop, a["other_version"])
                if drop == i:
                    raise ValueError("Cannot merge the same page")
                sources = sorted(set(sources + other.sources))
                links = sorted(set(links + other.links) - {i, drop})
                prior.update(other.chunks)
            if i in links or not set(links) <= self.pages.keys():
                raise ValueError("Links must be existing other pages")
            # An invalidated source page has no retained body or citations.
            # A link alone must not let it masquerade as a navigation page.
            navigation = fn == "create_index" or (old and old.body and not old.sources)
            if not sources and not (links and navigation):
                raise ValueError("Read and cite source texts first")
            chunks = []
            for n in sources:
                if n not in self.docs:
                    raise ValueError(f"Unknown document {n}")
                valid = [cid for cid in self.docs[n].offsets if cid in prior or cid in seen]
                if not valid:
                    raise ValueError(f"Read source text before citing document {n}")
                chunks.extend(valid)
            self.pages[i] = Page(
                p.wiki_id, p.version + 1, title, body, sources, links, chunks, p.page_type
            )
            self.serial = max(self.serial, i)
        if drop is not None:
            del self.pages[drop]
            self.retired[drop] = {
                "reason": a.get("reason", "merge"),
                "redirect": i if drop != i else None,
            }
            for j, p in list(self.pages.items()):
                if drop in p.links:
                    links = (set(p.links) - {drop}) | ({i} if i != drop else set())
                    self.pages[j] = replace(p, links=sorted(links), version=p.version + 1)
        return {
            "saved": True,
            "page_id": i,
            "version": self.pages[i].version if i in self.pages else None,
            "retired": drop,
        }
