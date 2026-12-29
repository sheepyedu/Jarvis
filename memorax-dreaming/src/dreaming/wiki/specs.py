"""Document and Wiki tools available to the Dreaming Agent."""

from dreaming.agent.specs import A, I, S, tool

TOOLS = [
    tool(
        "fast_search",
        "Search original texts via Fast, top k up to 8. Use focused queries. Optional exact matter number or numeric doc_ids restrict scope.",
        {"query": S, "matter": S, "doc_ids": A, "k": I},
        ["query"],
    ),
    tool(
        "list_sources",
        "List original document IDs and paths by case insensitive path substring (including matter, file or folder name). Use blank for all. Pagination: start from zero, limit up to 140.",
        {"contains": S, "start": I, "limit": I},
        ["contains"],
    ),
    tool(
        "read_sources",
        "Read original texts by numeric doc_ids (up to 12). Use one shared literal phrase using find to centre on a match or set start (characters) for consecutive reading. size per doc optional (total up to 19000 chars).",
        {"doc_ids": A, "find": S, "start": I, "size": I},
        ["doc_ids"],
    ),
    tool(
        "search_wiki",
        "Find cross-source research notes with source document IDs. Use concise query words or filter by matter or reverse citation doc_ids, k up to 20. Or read up to three specific page_ids as integers. Wiki is provisional, verify important details against original documents.",
        {"query": S, "matter": S, "doc_ids": A, "k": I, "page_ids": A},
        [],
    ),
    tool(
        "list_wiki",
        "Browse titles, IDs, versions and linked matters. Optional title substring, exact matter, or links_to page number; start=0, limit up to 100.",
        {"contains": S, "matter": S, "links_to": I, "start": I, "limit": I},
        [],
    ),
    tool(
        "read_wiki",
        "Read full text, links, source file numbers, versions for up to six numeric page IDs, optionally with character start and size.",
        {"page_ids": A, "start": I, "size": I},
        ["page_ids"],
    ),
    tool(
        "create_wiki",
        "Publish a new searchable page. Give numeric sources for document text you inspected (not just filenames). Optional links are existing numeric page IDs.",
        {"title": S, "body": S, "sources": A, "links": A},
        ["title", "body", "sources"],
    ),
    tool(
        "update_wiki",
        "Revise existing page by ID and current version. Send replacement values only for fields you want to change. Can link pages using links.",
        {"page_id": I, "version": I, "title": S, "body": S, "sources": A, "links": A},
        ["page_id", "version"],
    ),
    tool(
        "merge_wiki",
        "Replace page with a synthesis and retire the other page. Preserves both sets of citations, links and redirects.",
        {"page_id": I, "version": I, "other_id": I, "other_version": I, "title": S, "body": S},
        ["page_id", "version", "other_id", "other_version", "title", "body"],
    ),
    tool(
        "delete_wiki",
        "Retire an obsolete page, keeping revision history.",
        {"page_id": I, "version": I, "reason": S},
        ["page_id", "version", "reason"],
    ),
    tool("catalog", "All matters with file count, top folders, and one example filename.", {}, []),
    tool(
        "scan_sources",
        "Read short original excerpts in bulk. Select by numeric doc_ids or exact matters. If both omitted uses your starting set. Optional path substring contains, start is zero-based document offset, limit up to 80. size is characters per file, default 650. Maximum 36000 excerpt characters combined. Includes beginning and end.",
        {
            "doc_ids": A,
            "matters": {"type": "array", "items": S},
            "contains": S,
            "start": I,
            "limit": I,
            "size": I,
        },
        [],
    ),
]
INDEX = tool(
    "create_index",
    "Create a navigational page pointing to existing Wiki pages from list_wiki, read_wiki or search_wiki results seen this session. Use numeric page IDs in links, not document IDs. Cite Wiki pages in the body. No direct source citations or new unverified facts.",
    {"title": S, "body": S, "links": A},
    ["title", "body", "links"],
)
AGENDA = tool(
    "set_agenda",
    "Publish operating guidance for reading contexts. Choose matter order, target files per context (230–430), and up to 6 independent follow-up investigations. Last valid agenda wins.",
    {
        "guidance": S,
        "order": {"type": "string", "enum": ["matter", "size", "folder"]},
        "target_files": {"type": "integer", "minimum": 230, "maximum": 430},
        "followups": {"type": "array", "items": S, "maxItems": 6},
    },
    ["guidance", "order", "target_files"],
)
