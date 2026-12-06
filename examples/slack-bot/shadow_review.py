"""Review what the shadow-mode bot would have done, and mark each record right or wrong (read-only otherwise).

Run it on the bot host, where the shadow records are (shadow.py; ``SLACK_SHADOW_PATH``):

    python shadow_review.py threads                         # threads with records, newest first
    python shadow_review.py list [--thread C…:ts] [--unmarked] [--decision reply] [--limit 30]
    python shadow_review.py show <record id>                # the whole record (real Slack text: do not paste it around)
    python shadow_review.py mark <record id> right|wrong [--note "…"] [--expected silent]
    python shadow_review.py prune                           # apply SLACK_SHADOW_RETENTION_DAYS now

Marks go to shadow-marks.jsonl next to the records; ``apps/api/eval/thread_eval.py --shadow-marks`` scores them.
A record id may be given by its first characters when they are unique.
"""

from __future__ import annotations

import argparse
import getpass
import json
import sys
import time

from shadow import DECISIONS, VERDICTS, ShadowConfig, ShadowLog


def _when(at: float) -> str:
    return time.strftime("%m-%d %H:%M", time.localtime(float(at or 0)))


def _line(record: dict, mark: dict | None, width: int = 60) -> str:
    verdict = mark["verdict"] if mark else "·"
    route = record.get("route") or {}
    text = " ".join(str(record.get("text") or (record.get("card") or {}).get("prompt") or "").split())
    if len(text) > width:
        text = text[: width - 1] + "…"
    question = "Q " if (record.get("link_question") or {}).get("question") else ""
    return (f"{record['id']}  {_when(record.get('at'))}  {record.get('thread', ''):<28}  {verdict:<5}  "
            f"{record.get('decision', ''):<13} {route.get('intent', record.get('kind', '')):<15} {question}{text}")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--path", default="", help="shadow records (default: SLACK_SHADOW_PATH or ~/.baryon-ax/shadow/shadow.jsonl)")
    parser.add_argument("--marks", default="", help="marks file (default: shadow-marks.jsonl next to the records)")
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("threads")
    listing = sub.add_parser("list")
    listing.add_argument("--thread", default="")
    listing.add_argument("--unmarked", action="store_true")
    listing.add_argument("--decision", choices=DECISIONS)
    listing.add_argument("--limit", type=int, default=30)
    show = sub.add_parser("show")
    show.add_argument("record")
    mark = sub.add_parser("mark")
    mark.add_argument("record")
    mark.add_argument("verdict", choices=VERDICTS)
    mark.add_argument("--note", default="")
    mark.add_argument("--expected", choices=DECISIONS, help="when wrong: what the bot should have done")
    sub.add_parser("prune")
    args = parser.parse_args(argv)

    config = ShadowConfig.from_env()
    log = ShadowLog(args.path or config.path, args.marks or config.marks_path, config.retention_days)
    marks = log.marks()

    if args.command == "threads":
        threads: dict[str, dict] = {}
        for record in log.records():
            row = threads.setdefault(record.get("thread", ""), {"records": 0, "marked": 0, "last": 0.0, "decisions": {}})
            row["records"] += 1
            row["marked"] += record["id"] in marks
            row["last"] = max(row["last"], float(record.get("at") or 0))
            decision = record.get("decision", "")
            row["decisions"][decision] = row["decisions"].get(decision, 0) + 1
        for thread, row in sorted(threads.items(), key=lambda item: -item[1]["last"]):
            decisions = ", ".join(f"{k} {v}" for k, v in sorted(row["decisions"].items()))
            print(f"{thread:<28}  {_when(row['last'])}  {row['records']:>3} records  {row['marked']:>3} marked  {decisions}")
        return 0
    if args.command == "list":
        records = log.records(args.thread)
        if args.unmarked:
            records = [r for r in records if r["id"] not in marks]
        if args.decision:
            records = [r for r in records if r.get("decision") == args.decision]
        for record in records[-args.limit:]:
            print(_line(record, marks.get(record["id"])))
        return 0
    if args.command == "show":
        record = log.get(args.record)
        if record is None:
            print(f"no single record matches {args.record!r}", file=sys.stderr)
            return 1
        print(json.dumps({**record, "mark": marks.get(record["id"])}, ensure_ascii=False, indent=1))
        return 0
    if args.command == "mark":
        if args.expected and args.verdict == "right":
            parser.error("--expected is for a wrong record")
        try:
            row = log.mark(args.record, args.verdict, note=args.note, expected=args.expected or "", by=getpass.getuser())
        except KeyError:
            print(f"no single record matches {args.record!r}", file=sys.stderr)
            return 1
        print(f"marked {row['record_id']} {row['verdict']} ({row['decision']})")
        return 0
    if args.command == "prune":
        print(f"dropped {log.prune()} record(s) older than {config.retention_days:g} day(s)")
        return 0
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
