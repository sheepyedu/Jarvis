"""No GitHub account or private data required."""

import io
import json
import sqlite3
from contextlib import closing

import pytest

from jarvis_connectors.github import GitHubConnector, Problem, UserTokenHTTP
from jarvis_connectors.github.api import API, checked
from jarvis_connectors.github.engine import clean
from jarvis_connectors.github_source import GitHubSource

SELF = {"id": "usr", "login": "owner"}
OTHER = {"id": "peer", "login": "peer"}
TIME = "2026-10-01T01:02:03Z"


def page(*items, after=None):
    return {
        "nodes": list(items),
        "pageInfo": {"endCursor": after, "hasNextPage": after is not None},
    }


def repo(key):
    return {
        "id": key,
        "owner": SELF,
        "nameWithOwner": "owner/" + key,
        "isPrivate": key == "private",
        "isArchived": False,
        "hasDiscussionsEnabled": False,
        "defaultBranchRef": {"name": "main", "target": {"oid": "sha1"}},
    }


def event(key, author=SELF):
    return {
        "id": key,
        "author": author,
        "url": "https://github.com/owner/private/pull/1",
        "createdAt": TIME,
        "updatedAt": TIME,
        "bodyText": "review text",
    }


class Mock:
    def __init__(self):
        self.viewer = SELF
        self.repos = [repo("private")]
        self.mode = "initial"
        self.queries = []

    def request(self, payload):
        doc, v = json.loads(payload).values()
        self.queries.append(doc)
        assert (
            doc.startswith("query") and "mutation" not in doc and "diffHunk" not in doc
        )
        result = {"viewer": self.viewer.copy()}
        if "repositories(" in doc:
            result["viewer"]["repositories"] = page(*self.repos)
        elif "history(" in doc:
            result["node"] = {
                "object": {
                    "history": page(
                        {
                            "oid": "sha1",
                            "message": "feat\nsecret=DO_NOT_STORE",
                            "author": {"user": None},
                            "committedDate": TIME,
                            "url": "https://github.com/owner/private/commit/sha1",
                        }
                    )
                }
            }
        elif "pullRequests(" in doc:
            if self.mode == "fail":
                raise Problem("network_or_response")
            if self.mode == "denied":
                raise Problem("forbidden")
            if self.mode == "empty":
                result["node"] = {
                    "issues": page(),
                    "pullRequests": page(),
                    "releases": page(),
                }
                return result
            review = {**event("R", OTHER), "state": "APPROVED", "submittedAt": TIME}
            thread = {"id": "T", "comments": page(event("inline", OTHER))}
            pr = {
                **event("PR"),
                "number": 1,
                "title": "Add parser",
                "mergedAt": TIME,
                "mergedBy": OTHER,
                "state": "MERGED",
                "comments": page(event("C"), after="next"),
                "reviews": page(review),
                "reviewThreads": page(thread),
            }
            issue = {
                **event("I", OTHER),
                "number": 2,
                "title": "Question",
                "closedAt": TIME,
                "state": "CLOSED",
                "comments": page(),
            }
            result["node"] = {
                "issues": page(issue),
                "pullRequests": page(pr),
                "releases": page(),
            }
        elif "comments(" in doc:
            assert v["after"] == "next"
            result["node"] = {"comments": page(event("C2", OTHER))}
        return result


def test_history(tmp_path):
    api = Mock()
    c = GitHubConnector(tmp_path, api)
    assert not c.status()["bound"]
    with pytest.raises(Problem):
        c.bind()
    with pytest.raises(Problem):
        c.bind(include=["owner/fake"])
    assert c.bind(include=["owner/private"])["private"] == 1
    api.repos.append(repo("new"))
    r = c.sync()
    assert r["succeeded"] == 1 and r["changed_or_new"] == 9
    assert c.sync()["changed_or_new"] == 0
    assert sum("history(" in x for x in api.queries) == 1
    assert c.sync(full=True)["changed_or_new"] == 0
    assert c.search(kind="merge")[0]["actor"] == "peer"
    assert c.search(kind="review_comment")[0]["parent"] == "PR"
    assert c.search(kind="issue_closed")[0]["mine"] is None
    assert c.search(kind="commit")[0]["mine"] is None
    assert len(c.search(mine=True)) == 2
    assert c.search(public_only=True) == []
    assert c.search(end="2026-10-01T09:02:03") == []
    assert c.search() == c.search(limit=3) + c.search(
        cursor=c.search(limit=3)[-1]["cursor"]
    )
    assert len(list(GitHubSource(c, mine=True).items(20, {}))) == 2
    assert b"DO_NOT_STORE" not in c.db.read_bytes()
    assert c.repos()[0]["available"] == 9
    api.mode = "fail"
    assert c.sync()["errors"] and len(c.search()) == 9
    api.mode = "denied"
    assert c.sync()["errors"] and c.search() == []
    api.mode = "empty"
    assert c.sync()["removed"] == 8
    assert len(c.search()) == 1
    api.repos = []
    assert c.sync()["errors"] and not c.search()
    with closing(sqlite3.connect(c.db)) as db:
        assert db.execute("pragma integrity_check").fetchone()[0] == "ok"


def test_identity_guard_lock_and_pause(tmp_path):
    api = Mock()
    c = GitHubConnector(tmp_path, api)
    c.bind(all_repos=True)
    api.viewer = OTHER
    assert c.sync()["errors"] == {"sync": "account_changed"}
    with pytest.raises(Problem, match="account_changed"):
        GitHubConnector(tmp_path, api).bind(all_repos=True)
    with c.locked(), pytest.raises(Problem, match="sync_busy"):
        c.sync()
    c.paused.touch()
    assert c.sync()["paused"]


def test_graphql_partial_and_repeated_cursor():
    with pytest.raises(Problem, match="forbidden"):
        checked({"data": {}, "errors": [{"type": "FORBIDDEN", "message": "ignored"}]})

    class Loop:
        def request(self, payload):
            return {"viewer": SELF, "node": {"comments": page(after="same")}}

    with pytest.raises(Problem, match="pagination"):
        list(API(Loop()).nodes("pr_comment", "p"))


def test_direct_transport(tmp_path):
    mock = Mock()

    def respond(req, timeout):
        assert req.full_url == "https://api.github.com/graphql"
        assert req.get_header("Authorization") == "Bearer example_only"
        return io.BytesIO(json.dumps({"data": mock.request(req.data)}).encode())

    http = UserTokenHTTP(lambda: "example_only")
    http._open = respond
    c = GitHubConnector(tmp_path, http)
    c.bind(all_repos=True)
    assert c.sync()["succeeded"] == 1
    assert not any(b"example_only" in f.read_bytes() for f in tmp_path.iterdir())


def test_redaction():
    for text in [
        "password: HIDE",
        "https://example.org/?key=HIDE",
        "HIDE@example.org",
        "@@ hunk\nHIDE",
        "```python\nHIDE\n```",
    ]:
        assert "HIDE" not in clean(text, 200)
