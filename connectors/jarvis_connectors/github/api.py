"""Static read-only GitHub queries. No files, patches, credentials or email fields."""

import json
import os
import shutil
import subprocess
import time
from urllib.error import HTTPError, URLError
from urllib.request import HTTPRedirectHandler, Request, build_opener

from .. import accounts


class Problem(Exception):
    pass


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


def checked(obj):
    # Reject partial GraphQL results, even when HTTP returned 200.
    if obj.get("errors"):
        kind = obj["errors"][0].get("type", "")
        raise Problem(
            kind.lower()
            if kind in ("RATE_LIMITED", "FORBIDDEN", "NOT_FOUND", "UNAUTHORIZED")
            else "graphql_error"
        )
    if not isinstance(obj.get("data"), dict):
        raise Problem("invalid_response")
    return obj["data"]


def gh_path():
    return shutil.which("gh") or "/opt/homebrew/bin/gh"


def environment():
    env = {k: v for k, v in os.environ.items() if not k.startswith(("GH_", "GITHUB_"))}
    env.update(
        GH_HOST="github.com",
        GH_PROMPT_DISABLED="1",
        GH_NO_UPDATE_NOTIFIER="1",
        GH_PAGER="cat",
    )
    if accounts.provider == "github":
        env["GH_CONFIG_DIR"] = str(accounts.root() / "github/gh")
    return env


class OfficialCLI:
    def request(self, payload):
        try:
            r = subprocess.run(
                [
                    gh_path(),
                    "api",
                    "--hostname",
                    "github.com",
                    "graphql",
                    "--input",
                    "-",
                ],
                input=payload,
                capture_output=True,
                env=environment(),
                cwd=os.path.expanduser("~"),
                timeout=80,
                check=False,
            )
        except FileNotFoundError:
            raise Problem("install_gh") from None
        except subprocess.TimeoutExpired:
            raise Problem("timeout") from None
        if r.returncode and not r.stdout:
            if b"auth login" in r.stderr or b"401" in r.stderr:
                raise Problem("login_required")
            raise Problem("gh_unavailable")
        try:
            obj = json.loads(r.stdout)
        except ValueError:
            raise Problem("invalid_response") from None
        data = checked(obj)
        if r.returncode:
            raise Problem("gh_failed")
        return data


class UserTokenHTTP:
    """Product host provides a GitHub user token. Never follow credential redirects."""

    def __init__(self, token_provider):
        self.provider = token_provider
        self._open = build_opener(NoRedirect()).open

    def request(self, payload):
        token = self.provider()
        if not token:
            raise Problem("login_required")
        request = Request(
            "https://api.github.com/graphql",
            data=payload,
            headers={
                "Authorization": "Bearer " + token,
                "Content-Type": "application/json",
                "User-Agent": "Jarvis-Connectors",
            },
        )
        try:
            with self._open(request, timeout=80) as r:
                return checked(json.load(r))
        except HTTPError as e:
            raise Problem("http_" + str(e.code)) from None
        except (OSError, URLError, ValueError):
            raise Problem("network_or_response") from None


VIEWER = "viewer {id login}"
INFO = """id nameWithOwner isPrivate isArchived isFork hasDiscussionsEnabled
owner{id login} updatedAt pushedAt url defaultBranchRef{name target{oid}}"""
DISCOVER = (
    """query($after:String){viewer{id login repositories(first:100,after:$after,affiliations:[OWNER,COLLABORATOR,ORGANIZATION_MEMBER]){
pageInfo{hasNextPage endCursor} nodes{"""
    + INFO
    + """}}}}"""
)
AUTHOR = "author { login ... on User { id } }"
SIMPLE = "id createdAt updatedAt bodyText url " + AUTHOR
CONNECTIONS = {
    "commits": (
        "Commit",
        "history",
        "oid message committedDate url author {user{id login}}",
        100,
    ),
    "issues": ("Repository", "issues", SIMPLE + " title state number closedAt", 30),
    "prs": (
        "Repository",
        "pullRequests",
        SIMPLE
        + " title state number closedAt mergedAt mergedBy{login ... on User{id}} isDraft",
        25,
    ),
    "releases": (
        "Repository",
        "releases",
        "id url name tagName description publishedAt createdAt isDraft isPrerelease author{id login}",
        40,
    ),
    "discussions": ("Repository", "discussions", SIMPLE + " title number", 20),
    "pr_comment": ("PullRequest", "comments", SIMPLE, 50),
    "issue_comment": ("Issue", "comments", SIMPLE, 50),
    "review": (
        "PullRequest",
        "reviews",
        "id submittedAt updatedAt state url bodyText " + AUTHOR,
        40,
    ),
    "threads": ("PullRequest", "reviewThreads", "id isResolved", 30),
    "review_comment": ("PullRequestReviewThread", "comments", SIMPLE, 50),
    "discussion_comment": ("Discussion", "comments", SIMPLE, 40),
    "discussion_reply": ("DiscussionComment", "replies", SIMPLE, 50),
}
CHILDREN = {
    "issues": ["issue_comment"],
    "prs": ["pr_comment", "review", "threads"],
    "threads": ["review_comment"],
    "discussions": ["discussion_comment"],
    "discussion_comment": ["discussion_reply"],
}


def fields(kind, nested=False):
    _, name, attrs, count = CONNECTIONS[kind]
    args = "first:8" if nested else f"first:{count},after:$after"
    sub = " ".join(fields(k, True) for k in CHILDREN.get(kind, []))
    return f"{name}({args}){{pageInfo{{hasNextPage endCursor}} nodes{{{attrs} {sub}}}}}"


def query(kind):
    parent = CONNECTIONS[kind][0]
    if parent == "Commit":
        return (
            "query($repo:ID!,$oid:GitObjectID!,$after:String){"
            + VIEWER
            + " node(id:$repo){... on Repository{object(oid:$oid){... on Commit{"
            + fields(kind)
            + "}}}}}"
        )
    return (
        "query($id:ID!,$after:String){"
        + VIEWER
        + " node(id:$id){... on "
        + parent
        + "{"
        + fields(kind)
        + "}}}"
    )


class API:
    def __init__(self, transport=None):
        self.transport = transport or OfficialCLI()
        self.expected = None

    def fetch(self, document, variables):
        if not document.startswith("query") or "mutation" in document:
            raise Problem("read_only")
        payload = json.dumps({"query": document, "variables": variables}).encode()
        for attempt in range(3):
            try:
                data = self.transport.request(payload)
                break
            except Problem as e:
                if (
                    str(e)
                    not in (
                        "timeout",
                        "network_or_response",
                        "gh_unavailable",
                        "http_502",
                        "http_503",
                    )
                    or attempt == 2
                ):
                    raise
                time.sleep(2**attempt)
        user = data.get("viewer") or {}
        if not user.get("id") or not user.get("login"):
            raise Problem("login_required")
        if self.expected and user["id"] != self.expected:
            raise Problem("account_changed")
        self.expected = user["id"]
        return data

    def identity(self):
        return self.fetch("query{" + VIEWER + "}", {})["viewer"]

    def discover(self):
        seen = set()
        after = None
        repos = {}
        while True:
            viewer = self.fetch(DISCOVER, {"after": after})["viewer"]
            page = viewer["repositories"]
            for r in page["nodes"]:
                if not r:
                    raise Problem("partial_repository_list")
                repos[r["id"]] = r
            if not page["pageInfo"]["hasNextPage"]:
                break
            after = page["pageInfo"]["endCursor"]
            if not after or after in seen:
                raise Problem("pagination")
            seen.add(after)
        return {"id": viewer["id"], "login": viewer["login"]}, repos

    def overview(self, rid, groups):
        sections = " ".join(
            fields(kind).replace(",after:$after", "") for kind in groups
        )
        doc = (
            "query($id:ID!){"
            + VIEWER
            + " node(id:$id){... on Repository{"
            + sections
            + "}}}"
        )
        repo = self.fetch(doc, {"id": rid}).get("node")
        if not repo:
            raise Problem("missing_node")
        return {kind: repo[CONNECTIONS[kind][1]] for kind in groups}

    def nodes(self, kind, parent, first=None, oid=None):
        after = None
        seen = set()
        while True:
            if first is None:
                variables = {"repo": parent, "oid": oid} if oid else {"id": parent}
                node = self.fetch(query(kind), {**variables, "after": after}).get(
                    "node"
                )
                if node and oid:
                    node = node.get("object")
                if not node:
                    raise Problem("missing_node")
                page = node.get(CONNECTIONS[kind][1])
            else:
                page = first
                first = None
            if not page or not isinstance(page.get("nodes"), list):
                raise Problem("incomplete_page")
            for item in page["nodes"]:
                if not item:
                    raise Problem("incomplete_page")
                yield item
            if not page["pageInfo"]["hasNextPage"]:
                return
            after = page["pageInfo"]["endCursor"]
            if not after or after in seen:
                raise Problem("pagination")
            seen.add(after)
