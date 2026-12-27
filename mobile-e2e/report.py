"""Build a self-contained report and fail the run if coverage is incomplete."""
from collections import Counter
from pathlib import Path
from html import escape
from math import ceil
import hashlib, json, re, sys

here = Path(__file__).resolve().parent
out = here.parent / "output/mobile-e2e"
replay = "bash mobile-e2e/run-all.sh"
names = {
    "A": "Pairing, permissions & privacy",
    "B": "Concurrent edits & retries",
    "C": "Offline recovery",
    "D": "Full-duplex voice",
    "E": "Two-phone journeys",
}
minimums = dict(zip(names, [45, 110, 60, 105, 15]))
def read(name):
    return json.loads((out/name).read_bytes())
def lines(name):
    return [json.loads(s) for s in (out/name).read_text().splitlines() if s.strip()]
def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()
def stats(values):
    data = sorted(values)
    return dict(n=len(data),**{f"p{q}":round(data[ceil(q*len(data)/100)-1],5) for q in (50,95,99)})
def table(head, body):
    return "\n".join(["| " + " | ".join(map(str,row)) + " |" for row in (head,["---"]*len(head),*body)])
def number(x):
    if x == 0: return "0"
    if x < 0.1: return f"{x:.5f}"
    return f"{x:,.2f}"

data = read("measurements.json")
records = data["operations"]
errors = data["errors"]
c = data["counters"]
privacy = data["privacy"]
voice = data["voice"]
suites = {}
for key,title in names.items():
    subset = [row for row in records if row["suite"] == key]
    passed = sum(row["pass"] for row in subset)
    suites[key] = dict(name=title,count=len(subset),passed=passed,failed=len(subset)-passed,
                       minimum=minimums[key],groups=dict(Counter(row["group"] for row in subset)))
    if len(subset)<minimums[key]:
        errors.append(f"{key} incomplete, {len(subset)} of at least {minimums[key]}")
counts = dict(total=len(records),passed=sum(x["pass"] for x in records),failed=sum(not x["pass"] for x in records))
if counts["total"]<320 or len({row["id"] for row in records}) != len(records):
    errors.append("Operation count or uniqueness check failed")
faults = lines("faults.ndjson")
wire = {field:sum(x.get(field,0) for x in faults) for field in ("drops","halfFrames","cuts","delays","joins","sent","received","policyCloses")}
for field in ("peakUp","peakDown"):
    wire[field] = max([0]+[x.get(field,0) for x in faults])
pending = lines("pending.ndjson")
logs = lines("relay.log")
wire["queued_items"] = sum(len(x["items"]) for x in pending)
expected = {"merged":30,"conflicts":25,"exactly_once":35,"identical_snapshots":20,"fifo_confirmed":40,
            "held":10,"barge_stops":25,"duplicate_finals_rejected":40,"noise_rejected":20,"slow_turns":20,
            "background_pushes":20,"modeled_handovers":20,"physical_voice_cuts":5,"chained_journeys":15,
            "vector_parity":1,"ledger_reopens":5,"decrypted_pushes":42,"relay_starts":2}
for key,n in expected.items():
    if c.get(key,0) != n:
        errors.append(f"{key} was {c.get(key,0)}, expected {n}")
if not c.get("useMac") or not c.get("keepMobile") or c.get("keepMobile",0)+c.get("useMac",0)!=25:
    errors.append("Both conflict choices must be covered")
if wire["drops"]!=c.get("dropped_receipts") or wire["halfFrames"]<1 or wire["cuts"]<21 or not wire["delays"]:
    errors.append("Fault trace incomplete")
if wire["policyCloses"] or len(faults)!=2 or not all(sum(x["event"]==k for x in logs)==2 for k in ("ready","shutdown")):
    errors.append("Relay did not complete two clean process lifecycles")
if wire["queued_items"]!=c.get("decrypted_pushes") or len(pending)!=c.get("pending_drains"):
    errors.append("Pending audit reconciliation failed")
if any(set(x)-{"event","timestamp","status","rid_prefix","bytes"} for x in logs):
    errors.append("Unexpected relay log fields")
if any(set(item)!={"id","device_id","enc"} or not re.fullmatch(r"[a-zA-Z0-9_-]{1,3000}",item["enc"])
       for result in pending for item in result["items"]):
    errors.append("Unexpected pending push shape")
if privacy.get("hits")!=0 or len(privacy.get("sinks",[]))!=3 or privacy.get("outbox_reads",0)<40:
    errors.append("Privacy gate failed or missing")
for sink in privacy.get("sinks",[]):
    if digest(out/sink["path"])!=sink["sha256"]: errors.append("Audit source changed")
inputs = read("inputs.json")
for filename,sha in inputs.items():
    if digest(here.parent/filename)!=sha: errors.append("Build input changed during run: "+filename)
matrix = [v for v in voice if v["group"]!="wall clock"]
wall = [v for v in voice if v["group"]=="wall clock"]
rtts = [150,500,1200,2000,2500]
losses = [0,5,15,25]
cells = [[sum(v["rtt_ms"]==t and v["loss_pct"]==l for v in matrix) for l in losses] for t in rtts]
if not all(min(row)>0 for row in cells) or len(matrix)!=105 or [v["rtt_ms"] for v in wall]!=rtts:
    errors.append("Incomplete voice matrix")
if any(v.get("stale_played",0) or v.get("logical_stop_ms",0) or v.get("false_interruptions",0) for v in matrix):
    errors.append("Voice safety invariant failed")
for key,minimum in {"disjoint fields":30,"same field":25,"lost receipts":35,"interleaved":20}.items():
    if suites["B"]["groups"].get(key,0)<minimum: errors.append("Missing B coverage for "+key)
latency = {"operation_ms":stats([row["elapsed_ms"] for row in records])} if records else {}
latency.update({k:stats(v) for k,v in data["timings"].items() if v})
labels = {
    "rpc_ms":"Direct phone RPC", "ws_handshake_ms":"Core connect + handshake",
    "mac_handler_ms":"Mac handler", "pending_decrypt_ms":"Queue drain + decryption",
    "revoke_notice_ms":"Revoke to client close", "automatic_reconnect_ms":"Automatic reconnect",
    "wall_first_pcm_ms":"First PCM • real wait", "wall_first_playout_ms":"First playout • real wait",
    "wall_first_pcm_16000_ms":"First PCM • 16 kHz, real wait", "wall_first_pcm_24000_ms":"First PCM • 24 kHz, real wait",
    "synchronous_stop_ms":"Barge-in to stop callback", "journey_reconnect_ms":"Journey outage + resync",
    "modeled_first_pcm_16000_ms":"First PCM • 16 kHz, modeled", "modeled_first_pcm_24000_ms":"First PCM • 24 kHz, modeled",
    "codex_fixture_http_ms":"Mac to fixture HTTP", "operation_ms":"Whole recorded operation",
}
scope = [
    "The Swift executable uses JarvisMobileCore on macOS, a real Node relay and compiled Mac pairing, crypto, sync, push and voice code. A separate smoke test exercises MobileGateway. Authoritative records use MobileTestBackend in an isolated home.",
    "The lab uses a loopback WS adapter to reach the relay’s actual client room. The adapter forwards encrypted frames. No public TLS, Keychain sharing, physical iPhone or production user data was used.",
    "Private-memory lease and volatile outbox checks use a legacy grant injected by the test harness. The current iPhone app only shows non-private memories. These protocol checks do not exercise a biometric sensor or a mobile unlock screen.",
    "The 105 seeded voice cases use real encrypted traffic and virtual packet and thinking clocks. The five real-wait controls use a timed TCP proxy and a separate local HTTP Codex fixture. Audio is synthetic PCM. The radio switch and sleep are simulated by disconnecting sessions.",
    "The zero-millisecond stop means the player callback ran synchronously before network emission. The table reports measured callback times. Speaker hardware latency, live model responses and physical radio quality remain unmeasured.",
    "Work and Codex completions are scripted. Encrypted notifications use the relay queue and Core decryptor. Delivery to Apple, a signed notification extension and real external Work executions are outside this test.",
    "Privacy scanning covers captured stdout and stderr, serialized live queue records, all pending responses and sampled outbox rewrites. It does not cover swap, unrelated OS logs or forensic disk recovery.",
]
summary = [
    f"{c.get('merged',0)} disjoint edits merged. All {c.get('conflicts',0)} same-field conflicts preserved both versions. Resolutions retained {c.get('keepMobile',0)} phone edits and {c.get('useMac',0)} Mac edits.",
    f"The proxy dropped {wire['drops']} encrypted receipts. The Mac committed exactly one effect in {c.get('exactly_once',0)} retry scenarios. {c.get('identical_snapshots',0)} interleavings ended with identical full snapshots.",
    f"{c.get('fifo_confirmed',0)} offline edits drained FIFO. {c.get('held',0)} stale commands were held. {suites['C']['groups'].get('confirm',0)} were confirmed and {suites['C']['groups'].get('discard',0)} discarded.",
    f"{c.get('barge_stops',0)} interruptions fenced {c.get('stale_media_rejected',0)} late frames. {c.get('duplicate_finals_rejected',0)} duplicate finals were ignored. {c.get('background_pushes',0)} detached turns delivered one encrypted alert each.",
    f"{c.get('chained_journeys',0)} independent two-phone journeys each crossed a four-second outage, approved a Work gate, decrypted the alert and opened the correct result.",
]
status = "PASS" if not errors and not counts["failed"] else "FAIL"
report = dict(status=status,counts=counts,suites=suites,latency_ms=latency,latency_method="Nearest rank across raw samples",
              proxy=wire,replay=replay,summary=summary,scope=scope,source_sha256=inputs,**data)
(out/"report.json").write_text(json.dumps(report,ensure_ascii=False,indent=2)+"\n")
columns = ["Suite","Operations","Passed","Failed","Minimum"]
suite_rows = [[k+" · "+s["name"],s["count"],s["passed"],s["failed"],s["minimum"]] for k,s in suites.items()]
timing_rows = [[label,latency[k]["n"],*[number(latency[k][q]) for q in ("p50","p95","p99")]] for k,label in labels.items() if k in latency]
wall_rows = [[v["rtt_ms"],v["sample_rate"],number(v["first_pcm_arrival_ms"]),number(v["first_playout_ms"]),number(v["recovery_ms"])] for v in wall]
sinks = [[s["path"],s["bytes"],s["hits"]] for s in privacy.get("sinks",[])]
headline = f'{counts["passed"]}/{counts["total"]} passed · {counts["failed"]} failed · {privacy.get("hits","unknown")} relay canary hits'
md = ["# Jarvis Mobile · "+status,headline, data["recorded_at"]+" · "+number(data["elapsed_ms"]/1000)+" s wall time",
      "## Five suites",table(columns,suite_rows),
      "One row represents a verified operation or an entire chained scenario. Retries, individual assertions and packets add no rows.",
      "\n".join("- "+s for s in summary),
      "## Latency in milliseconds",table(["Metric","n","p50","p95","p99"],timing_rows),
      "Nearest-rank percentiles. Direct RPCs cover successful Phone.rpc calls. Whole-operation duration includes deliberate waits. The modeled PCM series includes thinking, jitter and packet scheduling.",
      "### Real-wait voice controls",table(["Target RTT","Hz","First PCM","Playout","Reconnect"],wall_rows),
      "### Seeded scenarios by latency and packet loss",table(["RTT in ms",*[str(x)+"%" for x in losses]],[[t,*row] for t,row in zip(rtts,cells)]),
      "## Privacy and fault evidence",table(["Scanned artifact","Bytes","Canary hits"],sinks),
      f'{privacy.get("markers",0)} distinct markers, {privacy.get("outbox_reads",0)} outbox reads, {wire["queued_items"]} drained encrypted notifications. The relay started {c.get("relay_starts",0)} times. The TCP proxy recorded {wire["cuts"]} connection cuts and {wire["halfFrames"]} mid-frame cuts.',
      "## What ran", "\n".join("- "+s for s in scope),"## Replay","~~~bash\n"+replay+"\n~~~",
      "See [report.json](report.json) for all operation results, timings, source digests and voice observations. The [interactive report](report.html) is self-contained."]
if errors: md += ["## Errors", "\n".join("- "+s for s in errors)]
(out/"report.md").write_text("\n\n".join(md)+"\n")

def html_table(cols,rows):
    return ('<div class="scroll"><table><thead><tr>'+''.join('<th>'+escape(str(x))+'</th>' for x in cols)
            +'</tr></thead><tbody>'+''.join('<tr>'+''.join('<td>'+escape(str(x))+'</td>' for x in row)+'</tr>' for row in rows)
            +'</tbody></table></div>')
def bullet(items):
    return '<ul>'+''.join('<li>'+escape(x)+'</li>' for x in items)+'</ul>'
def sub(key, value):
    global template
    template = template.replace('@@'+key+'@@',str(value))

template = (here/"report-template.html").read_text()
sub("STATUS",status); sub("STAMP",escape(data["recorded_at"]))
sub("PASS",counts["passed"]); sub("TOTAL",counts["total"]); sub("FAIL",counts["failed"])
sub("PUSH",wire["queued_items"]); sub("HITS",privacy.get("hits","—")); sub("DURATION",number(data["elapsed_ms"]/1000))
sub("RPC",number(latency["rpc_ms"]["p95"]) if "rpc_ms" in latency else "—")
sub("OVERVIEW",bullet(summary))
sub("ERRORS",'<section><h2>Failures</h2>'+bullet(errors)+'</section>' if errors else "")
sub("SUITES",html_table(columns,suite_rows))
sub("LATENCY",html_table(["Milliseconds","n","p50","p95","p99"],timing_rows))
sub("MATRIX",html_table(["RTT",*[str(x)+"%" for x in losses]],[[str(t)+" ms",*row] for t,row in zip(rtts,cells)]))
sub("WALL",html_table(["RTT","Hz","First PCM","Playout","Recovery"],wall_rows))
sub("AUDIT",html_table(["Audit source","Bytes","Hits"],sinks))
sub("MARKERS",privacy.get("markers",0)); sub("OUTBOX",privacy.get("outbox_reads",0))
sub("PEAK",f'{wire["peakUp"]} ↑ / {wire["peakDown"]} ↓')
sub("REPLAY",escape(replay)); sub("SCOPE",bullet(scope))
sub("RECORDS",json.dumps(records,ensure_ascii=False,separators=(",",":")).replace("<",r"\u003c"))
sub("CUTS",wire["cuts"]); sub("DROP",wire["drops"])
sub("STALE",sum(row.get("stale_played",0) for row in matrix))
sub("WAVES",''.join(f'<div class="wave"><b>{x["rtt_ms"]} ms</b><span><i style="width:{x["first_pcm_arrival_ms"] / max(y["first_playout_ms"] for y in wall)*100:.2f}%"></i></span><em>{round(x["first_pcm_arrival_ms"]):,} ms</em></div>' for x in wall))
if re.search("@@[A-Z]+@@",template): raise ValueError("Incomplete template")
(out/"report.html").write_text(template)
print(status,headline)
print("Reports in",out)
for err in errors: print("FAIL",err,file=sys.stderr)
if status!="PASS": sys.exit(1)
