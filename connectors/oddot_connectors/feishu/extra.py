"""Supplement chat history with thread replies and explicitly attributed forwarded quotes."""


from contextlib import nullcontext

from .. import filter_gate


def supplement(db, uid, end, full, get, pages, save_batch, body, Problem, home, gated):
    db.execute("DELETE FROM quotes WHERE wrapper IN (SELECT id FROM messages WHERE deleted=1)")
    errors = []
    # Parent and reply rows can share a thread. Poll only once per thread.
    threads = db.execute("""SELECT m.thread,m.chat,max(m.ts),coalesce(c.at,0) FROM messages m
        JOIN chats h ON h.id=m.chat LEFT JOIN checked c ON c.id=m.thread
        WHERE h.active AND m.thread IS NOT NULL AND m.thread!='' AND NOT m.deleted GROUP BY m.thread,m.chat""").fetchall()
    for thread, cid, ts, at in threads:
        if not full and end - at < (1100 if ts > 1000 * (end - 86400) else 86400):
            continue
        try:
            replies = pages(
                "messages", container_id_type="thread", container_id=thread, page_size=50,
            )
            for batch in filter_gate.chunks(replies, 50):
                save_batch(db, batch, cid, uid)
            db.execute("INSERT OR REPLACE INTO checked VALUES(?,?)", (thread, end))
            if not gated:
                db.commit()
        except Problem as e:
            errors.append("thread:" + str(e))
    wrappers = db.execute(
        """SELECT m.id FROM messages m JOIN chats h ON m.chat=h.id
        LEFT JOIN checked c ON c.id=m.id WHERE h.active AND NOT m.deleted AND m.kind='merge_forward'
        AND (c.at IS NULL OR ? OR m.updated>c.at*1000)""",
        (full,),
    ).fetchall()
    for (mid,) in wrappers:
        try:
            items = get("messages/" + mid)["items"]
            if not items or items[0]["message_id"] != mid:
                raise Problem("forward_mismatch")
            rows = [
                (mid, m["message_id"], int(m["create_time"]), m.get("sender", {}).get("id", ""),
                 m["msg_type"], body(m))
                for m in items[1:] if not m.get("deleted") and m.get("upper_message_id")
            ]
            kept, _ = filter_gate.filter_tuples(
                home, "feishu", rows, "wrapper ref ts sender kind text",
                scope=(uid, mid), record_type="quote", key=1, rev=2,
            )
            with nullcontext() if gated else db:
                db.execute("DELETE FROM quotes WHERE wrapper=?", (mid,))
                db.executemany("INSERT OR REPLACE INTO quotes VALUES(?,?,?,?,?,?)", kept)
                db.execute("INSERT OR REPLACE INTO checked VALUES(?,?)", (mid, end))
        except Problem as e:
            errors.append("quote:" + str(e))
    return errors
