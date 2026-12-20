#!/usr/bin/env python3
"""Adoption metrics from a JSON export of GitHub pull requests and drift issues (docs/adoption/README.md).

Pure computation: stdlib only, no network. Fetching is scripts/collect_pr_export.sh (run by the owner or the weekly workflow).

Definitions (these are the ones docs/CASE.md promises; keep both in step):
  PR lead time      created_at -> merged_at of a MERGED pull request, in hours, median and p90 (nearest rank) per path group.
                    Path group (from the changed files and .github/CODEOWNERS, last matching rule wins):
                      platform     any file is owned by platform-team or security-team, or has no owner (platform triages it)
                      team:<h>     every file is owned by one team handle h (a CODEOWNERS entry that is not platform/security)
                      multi-team   every file is team-owned, by more than one team
                      unclassified no files, or the file list was truncated by the API (never guessed)
                    Time to first review (created_at -> first_review_at, when present) is reported the same way.
  Self-service share  merged PRs whose files are ALL team-owned (group team:* or multi-team) AND that have NO approval from a
                    platform or security reviewer, divided by ALL merged PRs in the window. A PR touching any platform path
                    is never counted here, even if it was approved by nobody. Platform reviewers come from a roster
                    (handle -> logins); without a roster the share is reported as not computable, never guessed. A reviewer's
                    LAST review counts, only state APPROVED, and the author's own review is ignored.
  Drift incidents   issues titled "Terraform drift detected" (opened by .github/workflows/drift.yml, which keeps ONE issue open
                    while drift lasts and rewrites its body each night). One incident = one issue (one drift episode); it is
                    attributed to every owner named in the stack sections of its CURRENT body ("#### `stack` (env)" followed by
                    "Owners (...): @h ..."). A stack that drifted earlier in the episode but was fixed before the last rewrite is
                    not visible. Per owner: incidents, and median hours open for closed episodes. "Terraform drift check FAILED"
                    issues are counted apart (the check broke; that is not drift).
  Ticket-free share merged PRs WITHOUT the label `platform-request` divided by all merged PRs, only when at least one PR in the
                    export carries that label (otherwise the label is not in use and the share is "not derivable").

Privacy: output is aggregated by group or team handle. Authors and reviewers are read to exclude self-review and never printed.
Small samples: a group with fewer than MIN_N (5) PRs is flagged; with 12 teams most groups will be small. Do not rank people.

Input is untrusted: bad JSON, missing fields, wrong types, naive timestamps, negative durations and odd paths exit 2 (fail closed).
Usage: adoption_metrics.py report EXPORT.json [--codeowners F] [--roster F] [--since ISO] [--until ISO] [--md F] [--json F]
       adoption_metrics.py normalize --prs RAW_PRS.json --issues RAW_ISSUES.json --repo OWNER/NAME --limit N [--out F]
"""
import argparse
import importlib.util
import json
import math
import re
import statistics
import sys
from datetime import datetime, timezone
from pathlib import Path

sys.dont_write_bytecode = True  # importing by path must not leave a __pycache__ in scripts/

_spec = importlib.util.spec_from_file_location("drift_owners", Path(__file__).resolve().parent / "drift_owners.py")
do = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(do)
cts = do.cts  # the one CODEOWNERS parser (last match wins), shared with check_team_stacks.py and drift_owners.py

MIN_N = 5
MAX_FILES = 100  # `gh pr list --json files` returns at most 100 files; a list that long is treated as truncated
DRIFT_TITLE = "Terraform drift detected"
DRIFT_FAIL_TITLE = "Terraform drift check FAILED"
TICKET_LABEL = "platform-request"
PATH_RE = re.compile(r"^[A-Za-z0-9._@+=,~ -]+(?:/[A-Za-z0-9._@+=,~ -]+)*$")
LOGIN_RE = re.compile(r"^(?:[A-Za-z0-9](?:[A-Za-z0-9_-]{0,38})(?:\[bot\])?|app/[A-Za-z0-9_-]{1,40})$")
STATES = {"APPROVED", "CHANGES_REQUESTED", "COMMENTED", "DISMISSED", "PENDING"}
SECTION_RE = re.compile(r"^#### `([^`\n]+)` \(([^)\n]*)\)\s*$")
OWNERS_RE = re.compile(r"^Owners \(([^)]*)\):\s+(.+?)\s*$")
OWNERS_NONE_RE = re.compile(r"^Owners: \*\*none found")


class BadInput(Exception):
    pass


# ------------------------------------------------------------------ validation
def parse_ts(v, what):
    if not isinstance(v, str):
        raise BadInput(f"{what}: timestamp must be a string, got {type(v).__name__}")
    try:
        t = datetime.fromisoformat(v[:-1] + "+00:00" if v.endswith("Z") else v)
    except ValueError:
        raise BadInput(f"{what}: not an ISO 8601 timestamp: {v!r}") from None
    if t.tzinfo is None or t.utcoffset() is None:
        raise BadInput(f"{what}: timezone-naive timestamp refused: {v!r}")
    return t.astimezone(timezone.utc)


def _need(d, key, typ, what):
    if not isinstance(d, dict) or key not in d:
        raise BadInput(f"{what}: missing field {key!r}")
    if not isinstance(d[key], typ) or isinstance(d[key], bool) and typ is int:
        raise BadInput(f"{what}: field {key!r} must be {typ.__name__}")
    return d[key]


def _label_names(labels, what):
    out = []
    for lb in labels:
        if isinstance(lb, dict):
            lb = lb.get("name")
        if not isinstance(lb, str):
            raise BadInput(f"{what}: label must be a string or {{name}}")
        out.append(lb)
    return out


def validate_pr(p, i):
    what = f"prs[{i}]"
    num = _need(p, "number", int, what)
    what = f"PR #{num}"
    _need(p, "author", str, what)
    created = parse_ts(_need(p, "created_at", str, what), f"{what} created_at")
    merged_raw = p.get("merged_at")
    if "merged_at" not in p:
        raise BadInput(f"{what}: missing field 'merged_at'")
    merged = None if merged_raw is None else parse_ts(merged_raw, f"{what} merged_at")
    if merged is not None and merged < created:
        raise BadInput(f"{what}: negative lead time (merged_at before created_at)")
    fr = p.get("first_review_at")
    first = None if fr is None else parse_ts(fr, f"{what} first_review_at")
    if first is not None and first < created:
        raise BadInput(f"{what}: first_review_at before created_at")
    files = _need(p, "files", list, what)
    for f in files:
        if not isinstance(f, str) or not PATH_RE.fullmatch(f) or ".." in f.split("/") or "." in f.split("/"):
            raise BadInput(f"{what}: odd file path {f!r}")
    reviews = _need(p, "reviews", list, what)
    for r in reviews:
        if not isinstance(r, dict) or not isinstance(r.get("user"), str) or not LOGIN_RE.fullmatch(r["user"]) or r.get("state") not in STATES:
            raise BadInput(f"{what}: review needs a user login and a known state")
    labels = _label_names(_need(p, "labels", list, what), what)
    return {"number": num, "author": p["author"], "created": created, "merged": merged, "first_review": first,
            "files": files, "truncated": bool(p.get("files_truncated")) or len(files) >= MAX_FILES,
            "reviews": reviews, "labels": labels}


def validate_issue(it, i):
    what = f"issues[{i}]"
    num = _need(it, "number", int, what)
    what = f"issue #{num}"
    title = _need(it, "title", str, what)
    body = _need(it, "body", str, what)
    created = parse_ts(_need(it, "created_at", str, what), f"{what} created_at")
    closed = it.get("closed_at")
    closed = None if closed is None else parse_ts(closed, f"{what} closed_at")
    if closed is not None and closed < created:
        raise BadInput(f"{what}: closed before created")
    return {"number": num, "title": title, "body": body, "created": created, "closed": closed}


def validate_export(data):
    if not isinstance(data, dict):
        raise BadInput("export must be a JSON object")
    prs = _need(data, "prs", list, "export")
    issues = _need(data, "issues", list, "export")
    meta = data.get("meta", {})
    if not isinstance(meta, dict):
        raise BadInput("meta must be an object")
    return meta, [validate_pr(p, i) for i, p in enumerate(prs)], [validate_issue(x, i) for i, x in enumerate(issues)]


def validate_roster(data):
    """{"@org/team": ["login", ...]} -> {handle: set(login)}."""
    if not isinstance(data, dict):
        raise BadInput("roster must be an object of handle -> [logins]")
    out = {}
    for h, logins in data.items():
        if not do.HANDLE_RE.fullmatch(h) or not isinstance(logins, list) or not all(isinstance(x, str) and LOGIN_RE.fullmatch(x) for x in logins):
            raise BadInput(f"roster entry {h!r} is not a handle with a list of logins")
        out[h] = set(logins)
    return out


# ------------------------------------------------------------------ classification
def classify_file(rules, path):
    """(kind, handles): platform | team | unowned. An unowned file is handled like platform (the platform team triages it)."""
    handles = [h for h in cts.owners_of(rules, path) if do.HANDLE_RE.fullmatch(h)]
    if not handles:
        return "unowned", []
    if any(cts._is(h, r) for h in handles for r in do.PLATFORM_ROLES):
        return "platform", handles
    return "team", handles


def group_of(rules, pr):
    if pr["truncated"] or not pr["files"]:
        return "unclassified"
    teams = set()
    for f in pr["files"]:
        kind, handles = classify_file(rules, f)
        if kind != "team":
            return "platform"
        teams.add(tuple(sorted(handles)))
    if len(teams) == 1:
        return "team:" + " ".join(next(iter(teams)))
    return "multi-team"


def platform_reviewers(roster):
    return {u for h, logins in roster.items() if any(cts._is(h, r) for r in do.PLATFORM_ROLES) for u in logins}


def has_platform_approval(pr, reviewers):
    last = {}
    for r in pr["reviews"]:  # export order = chronological; a reviewer's last decisive review stands
        if r["state"] in ("APPROVED", "CHANGES_REQUESTED", "DISMISSED"):
            last[r["user"]] = r["state"]
    # GitHub logins are case-insensitive (review checkpoint 4, M3): compare lower-cased.
    roster = {x.lower() for x in reviewers}
    return any(s == "APPROVED" and u.lower() in roster and u.lower() != pr["author"].lower() for u, s in last.items())


# ------------------------------------------------------------------ metrics
def percentile(values, q):
    """Nearest rank, q in (0,100]."""
    s = sorted(values)
    return s[max(1, math.ceil(q / 100 * len(s))) - 1]


def stats(hours):
    if not hours:
        return {"n": 0, "median_h": None, "p90_h": None, "small_sample": True}
    return {"n": len(hours), "median_h": round(statistics.median(hours), 2), "p90_h": round(percentile(hours, 90), 2), "small_sample": len(hours) < MIN_N}


def in_window(t, since, until):
    return (since is None or t >= since) and (until is None or t < until)


def compute_pr_metrics(prs, rules, roster, since=None, until=None):
    merged = [p for p in prs if p["merged"] is not None and in_window(p["merged"], since, until)]
    lead, review, group_counts = {}, {}, {}
    for p in merged:
        g = group_of(rules, p)
        p["group"] = g
        group_counts[g] = group_counts.get(g, 0) + 1
        lead.setdefault(g, []).append((p["merged"] - p["created"]).total_seconds() / 3600)
        if p["first_review"] is not None:
            review.setdefault(g, []).append((p["first_review"] - p["created"]).total_seconds() / 3600)
    out = {"merged_prs": len(merged), "groups": {g: {"lead_time": stats(lead[g]), "first_review": stats(review.get(g, []))} for g in sorted(lead)},
           "overall_lead_time": stats([h for v in lead.values() for h in v])}
    team_only = [p for p in merged if p["group"].startswith("team:") or p["group"] == "multi-team"]
    ss = {"team_only_prs": len(team_only), "unclassified_prs": group_counts.get("unclassified", 0)}
    if not merged:
        ss.update(computable=False, reason="no merged PRs in the window", share=None)
    elif not roster or not platform_reviewers(roster):
        ss.update(computable=False, reason="no platform/security reviewer roster supplied; review membership cannot be determined", share=None)
    else:
        rv = platform_reviewers(roster)
        free = [p for p in team_only if not has_platform_approval(p, rv)]
        ss.update(computable=True, reason="", without_platform_review=len(free), team_only_with_platform_review=len(team_only) - len(free),
                  share=round(len(free) / len(merged), 4), small_sample=len(merged) < MIN_N)
    out["self_service"] = ss
    used = any(TICKET_LABEL in p["labels"] for p in prs)
    if not merged or not used:
        out["ticket_free"] = {"computable": False, "reason": f"no PR carries the label {TICKET_LABEL!r}" if merged else "no merged PRs", "share": None}
    else:
        n = sum(TICKET_LABEL not in p["labels"] for p in merged)
        out["ticket_free"] = {"computable": True, "share": round(n / len(merged), 4), "with_ticket_label": len(merged) - n}
    return out


def parse_drift_body(body):
    """-> list of (stack, env, owners) from the sections outside code fences; owners is [] for 'none found'."""
    sections, fence, cur = [], False, None
    for line in body.splitlines():
        if line.startswith("```"):
            fence = not fence
            continue
        if fence:
            continue
        m = SECTION_RE.match(line)
        if m:
            cur = [m.group(1), m.group(2), None]
            sections.append(cur)
            continue
        if cur is not None and cur[2] is None:
            if OWNERS_NONE_RE.match(line):
                cur[2] = []
            else:
                m = OWNERS_RE.match(line)
                if m:
                    cur[2] = [h for h in m.group(2).split() if do.HANDLE_RE.fullmatch(h)]
    return [(s, e, o) for s, e, o in sections if o is not None]


def compute_drift(issues, since=None, until=None):
    drift = [i for i in issues if i["title"] == DRIFT_TITLE and in_window(i["created"], since, until)]
    failed = [i for i in issues if i["title"] == DRIFT_FAIL_TITLE and in_window(i["created"], since, until)]
    per, unparsed, unowned = {}, 0, 0
    for i in drift:
        secs = parse_drift_body(i["body"])
        if not secs:
            unparsed += 1
            continue
        owners = set()
        for _s, _e, o in secs:
            if not o:
                unowned += 1
            owners.update(o)
        for h in owners:
            d = per.setdefault(h, {"incidents": 0, "open_hours": []})
            d["incidents"] += 1
            if i["closed"] is not None:
                d["open_hours"].append((i["closed"] - i["created"]).total_seconds() / 3600)
    return {"incidents": len(drift), "check_failures": len(failed), "unparsed_incidents": unparsed, "unowned_stack_sections": unowned,
            "per_owner": {h: {"incidents": d["incidents"], "closed": len(d["open_hours"]),
                              "median_open_h": round(statistics.median(d["open_hours"]), 2) if d["open_hours"] else None}
                          for h, d in sorted(per.items())}}


def compute(data, codeowners_text, roster=None, since=None, until=None):
    meta, prs, issues = validate_export(data)
    rules = cts.parse_codeowners(codeowners_text)
    res = {"window": {"since": since.isoformat() if since else None, "until": until.isoformat() if until else None},
           "prs": compute_pr_metrics(prs, rules, roster, since, until), "drift": compute_drift(issues, since, until), "warnings": []}
    lim = meta.get("limit")
    if isinstance(lim, int) and len(prs) >= lim:
        res["warnings"].append(f"the export holds {len(prs)} PRs, equal to the collection limit {lim}: older PRs may be missing")
    if res["prs"]["merged_prs"] < MIN_N:
        res["warnings"].append(f"only {res['prs']['merged_prs']} merged PRs: every figure below is anecdote, not statistics")
    if not res["prs"]["self_service"]["computable"]:
        res["warnings"].append("self-service share: " + res["prs"]["self_service"]["reason"])
    return res


# ------------------------------------------------------------------ rendering
def _h(v):
    return "-" if v is None else f"{v:g}"


def _pct(v):
    return "n/a" if v is None else f"{v * 100:.1f}%"


def render_md(r):
    p, d = r["prs"], r["drift"]
    w = r["window"]
    L = ["# Adoption metrics", "", f"Window: {w['since'] or 'start'} to {w['until'] or 'now'}. Source: GitHub export only (see docs/adoption/README.md). "
         "Aggregated by group or team; no individual is named or ranked. Handles are in backticks so GitHub does not notify them.", ""]
    for x in r["warnings"]:
        L.append(f"> WARNING: {x}")
    if r["warnings"]:
        L.append("")
    L += [f"## PR lead time (created to merged, hours; {p['merged_prs']} merged PRs)", "", "| Path group | n | median | p90 | first review median | note |", "|---|---|---|---|---|---|"]
    for g, v in p["groups"].items():
        lt, fr = v["lead_time"], v["first_review"]
        L.append(f"| `{g}` | {lt['n']} | {_h(lt['median_h'])} | {_h(lt['p90_h'])} | {_h(fr['median_h'])} | {'n<%d, indicative only' % MIN_N if lt['small_sample'] else ''} |")
    o = p["overall_lead_time"]
    L += [f"| all | {o['n']} | {_h(o['median_h'])} | {_h(o['p90_h'])} | | |", "", "## Self-service share (merged without platform review)", ""]
    s = p["self_service"]
    if s["computable"]:
        L.append(f"**{_pct(s['share'])}** of merged PRs touched only team-owned paths and had no platform or security approval "
                 f"({s['without_platform_review']} of {p['merged_prs']}). Team-only PRs: {s['team_only_prs']}, of which {s['team_only_with_platform_review']} had a platform approval anyway. "
                 f"Unclassified PRs (no files or truncated list): {s['unclassified_prs']}.")
    else:
        L.append(f"Not computable: {s['reason']}.")
    t = p["ticket_free"]
    L += ["", "## Ticket-free share", "", f"**{_pct(t['share'])}** of merged PRs had no `{TICKET_LABEL}` label." if t["computable"] else f"Not derivable: {t['reason']}.",
          "", "## Drift incidents per owner", "",
          f"Drift episodes: {d['incidents']}; check failures (not drift): {d['check_failures']}; episodes without a parseable stack section: {d['unparsed_incidents']}; "
          f"stack sections with no owner: {d['unowned_stack_sections']}.", ""]
    if d["per_owner"]:
        L += ["| Owner | incidents | closed | median hours open |", "|---|---|---|---|"]
        L += [f"| `{h}` | {v['incidents']} | {v['closed']} | {_h(v['median_open_h'])} |" for h, v in d["per_owner"].items()]
    else:
        L.append("No drift incidents attributed to an owner.")
    return "\n".join(L) + "\n"


# ------------------------------------------------------------------ normalizing raw `gh --json` output
def _real_time(v):
    """gh may print an unset time as the zero time 0001-01-01T00:00:00Z (review M2): treat it as unset."""
    return None if not v or str(v).startswith("0001-") else v


def normalize(raw_prs, raw_issues, repo, limit):
    """Raw `gh pr list --json number,createdAt,mergedAt,author,files,reviews,labels` + `gh issue list --json ...` -> export format."""
    if not isinstance(raw_prs, list) or not isinstance(raw_issues, list):
        raise BadInput("raw gh output must be two JSON arrays")
    prs = []
    for p in raw_prs:
        try:
            author = (p.get("author") or {}).get("login") or "ghost"  # a deleted account comes back as null (review M1)
            reviews = [{"user": r["author"]["login"], "state": r["state"], "at": r.get("submittedAt")} for r in p["reviews"]
                       if isinstance(r.get("author"), dict) and r["author"].get("login")]
            reviews.sort(key=lambda r: r["at"] or "")
            firsts = [r["at"] for r in reviews if r["user"] != author and r["at"]]
            all_files = p["files"]
            files = [f["path"] for f in all_files if PATH_RE.fullmatch(f["path"])]
            # Anything we cannot classify with confidence makes the PR "unclassified" instead of killing the report or counting it
            # as self-service: an odd file name (M1), a rename/copy/delete whose old, possibly platform-owned path gh does not show (M4).
            unsure = len(files) != len(all_files) or any(f.get("changeType") in ("RENAMED", "COPIED", "DELETED") for f in all_files)
            prs.append({"number": p["number"], "created_at": p["createdAt"], "merged_at": _real_time(p.get("mergedAt")), "author": author,
                        "first_review_at": min(firsts) if firsts else None, "files": files, "files_truncated": unsure or len(all_files) >= MAX_FILES,
                        "reviews": [{"user": r["user"], "state": r["state"]} for r in reviews], "labels": [x["name"] for x in p["labels"]]})
        except (KeyError, TypeError) as e:
            raise BadInput(f"raw PR has an unexpected shape: {e!r}") from None
    issues = []
    for it in raw_issues:
        try:
            issues.append({"number": it["number"], "title": it["title"], "body": it["body"] or "", "created_at": it["createdAt"],
                           "closed_at": _real_time(it.get("closedAt")), "labels": [x["name"] for x in it["labels"]]})
        except (KeyError, TypeError) as e:
            raise BadInput(f"raw issue has an unexpected shape: {e!r}") from None
    out = {"meta": {"repo": repo, "limit": limit}, "prs": prs, "issues": issues}
    validate_export(out)  # never write an export this script would refuse
    return out


# ------------------------------------------------------------------ CLI
def _load(path):
    try:
        return json.loads(Path(path).read_text())
    except (OSError, ValueError) as e:
        raise BadInput(f"cannot read JSON {path}: {e}") from None


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    r = sub.add_parser("report")
    r.add_argument("export")
    r.add_argument("--codeowners", default=".github/CODEOWNERS")
    r.add_argument("--roster")
    r.add_argument("--since")
    r.add_argument("--until")
    r.add_argument("--md")
    r.add_argument("--json")
    n = sub.add_parser("normalize")
    n.add_argument("--prs", required=True)
    n.add_argument("--issues", required=True)
    n.add_argument("--repo", required=True)
    n.add_argument("--limit", type=int, required=True)
    n.add_argument("--out")
    a = ap.parse_args(argv)
    try:
        if a.cmd == "normalize":
            if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", a.repo) or a.limit < 1:
                raise BadInput("--repo must be OWNER/NAME and --limit positive")
            text = json.dumps(normalize(_load(a.prs), _load(a.issues), a.repo, a.limit), indent=1) + "\n"
            Path(a.out).write_text(text) if a.out else sys.stdout.write(text)
            return 0
        co = Path(a.codeowners)
        if not co.is_file():
            raise BadInput(f"CODEOWNERS not found: {co}")
        since = parse_ts(a.since, "--since") if a.since else None
        until = parse_ts(a.until, "--until") if a.until else None
        if since and until and until <= since:
            raise BadInput("--until must be after --since")
        roster = validate_roster(_load(a.roster)) if a.roster else None
        res = compute(_load(a.export), co.read_text(), roster, since, until)
        md = render_md(res)
        if a.json:
            Path(a.json).write_text(json.dumps(res, indent=1) + "\n")
        Path(a.md).write_text(md) if a.md else sys.stdout.write(md)
        return 0
    except BadInput as e:
        print(f"adoption_metrics: {e}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
