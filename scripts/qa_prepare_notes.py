#!/usr/bin/env python3
"""Prepare <notes-dir>/QA-<N>.json from selected open qa-beta GitHub PRs."""

import argparse
from datetime import date
import json
import os
import re
import sys
import tempfile

UUID_RE = re.compile(
    r"\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b"
)
DIRECTIVE_RE = re.compile(
    r"^(?:[-*•]\s*)?(QA-(?:Title|Check|Link|Highlight)|feedbackURL|feedbackToken)\s*:\s*(.*)$",
    re.IGNORECASE,
)
FOOTER_RE = re.compile(
    r"^(?:---|##\s|#{1,3}\s|"
    r"(?:[-*•]\s*)?(?:Review checklist|Verification|iPad|Guide|Schema impact|Data/CloudKit|"
    r"Strings & Guide|Surfaces|Not verified|Tests|Build|Looked at|Simulator|Screenshots)\b\s*[:(\-])",
    re.IGNORECASE,
)
LEADING_BULLET_RE = re.compile(r"^\s*(?:[-*•]+|\d+\.)\s+")
MD_LINK_RE = re.compile(r"\[([^\]]+)\]\([^)]+\)")


def parse_args() -> argparse.Namespace:
    p = argparse.ArgumentParser(
        description="Generate deterministic QA-<N>.json inside the qa/beta build lock."
    )
    p.add_argument("--prs-json", required=True, help="Path to JSON array of selected open qa-beta PRs")
    p.add_argument("--notes-dir", required=True, help="Directory holding QA-<N>.json files")
    p.add_argument("--last-heads", help="Path to .last-qa-heads.json (default: <notes-dir>/.last-qa-heads.json)")
    p.add_argument("--out", help="Explicit output path (default: <notes-dir>/QA-<next>.json)")
    p.add_argument("--url-scheme", help="Optional app URL scheme to filter/accept QA-Link URLs (e.g. journalmate or daylyhub)")
    p.add_argument("--route-rules", help="Optional JSON array of {keywords: [...], link: '...'} rules for inferring links")
    p.add_argument("--dry-run", action="store_true", help="Print generated JSON to stdout without writing")
    return p.parse_args()


def clean_prose(text: str) -> str:
    s = MD_LINK_RE.sub(r"\1", text)
    s = s.replace("`", "")
    s = re.sub(r"\s+", " ", s).strip()
    return s


def shorten_title(line: str) -> str:
    if len(line) <= 120:
        return line
    for sep in (": ", " - "):
        idx = line.find(sep)
        if 20 <= idx <= 120:
            return line[:idx].rstrip()
    m = re.match(r"^(.{20,120}?)[.!?](?:\s|$)", line)
    if m:
        return m.group(1).strip()
    cut = line[:117]
    if " " in cut[60:]:
        cut = cut.rsplit(" ", 1)[0]
    return cut.rstrip(" ,;:-") + "..."


def split_first_sentence(text: str) -> tuple[str, str]:
    m = re.match(r"^(.+?[.!?])(?:\s+(.*))?$", text)
    if m and m.group(2):
        return m.group(1).strip(), m.group(2).strip()
    return text, ""


def make_link_regex(url_scheme: str | None) -> re.Pattern[str]:
    if url_scheme:
        escaped = re.escape(url_scheme.strip().rstrip(":/"))
        return re.compile(rf"{escaped}://[A-Za-z0-9_/?=&.\-]+", re.IGNORECASE)
    return re.compile(r"(?<![A-Za-z0-9+.\-])(?!https?://)[a-z][a-z0-9+.\-]*://[A-Za-z0-9_/?=&.\-]+", re.IGNORECASE)


def valid_static_link(candidate: str, link_re: re.Pattern[str]) -> str | None:
    if not candidate:
        return None
    m = link_re.search(candidate)
    if not m:
        return None
    url = m.group(0).rstrip(".,);:\"'")
    if UUID_RE.search(url):
        return None
    if link_re.fullmatch(url):
        return url
    return None


def load_route_rules(path: str | None) -> list[dict]:
    if not path:
        return []
    with open(os.path.abspath(os.path.expanduser(path)), "r", encoding="utf-8") as fh:
        rules = json.load(fh)
    if not isinstance(rules, list):
        raise ValueError("--route-rules JSON must be an array")
    return [r for r in rules if isinstance(r, dict) and isinstance(r.get("keywords"), list) and isinstance(r.get("link"), str)]


def infer_link(title: str, check: str, pr_title: str, rules: list[dict]) -> str | None:
    if not rules:
        return None
    blob = f"{title} {check} {pr_title}".lower()
    for rule in rules:
        if any(str(k).lower() in blob for k in rule["keywords"]):
            return rule["link"]
    return None


def parse_pr_body(pr: dict, link_re: re.Pattern[str]) -> dict:
    body = pr.get("body") or ""
    pr_title = (pr.get("title") or "").strip()
    directives: dict[str, str] = {}
    prose_lines: list[str] = []

    for raw_line in body.splitlines():
        stripped = raw_line.strip()
        if not stripped:
            continue
        dm = DIRECTIVE_RE.match(stripped)
        if dm:
            key = dm.group(1).lower()
            val = dm.group(2).strip()
            if key in ("feedbackurl", "feedbacktoken"):
                continue
            directives[key] = val
            continue
        if FOOTER_RE.match(stripped):
            break
        cleaned = clean_prose(LEADING_BULLET_RE.sub("", stripped))
        if cleaned:
            prose_lines.append(cleaned)
        if len(prose_lines) >= 2:
            break

    raw_line1 = directives.get("qa-title") or (prose_lines[0] if prose_lines else pr_title)
    raw_line2 = directives.get("qa-check") or (prose_lines[1] if len(prose_lines) >= 2 else "")

    if directives.get("qa-title"):
        title = clean_prose(directives["qa-title"])
    else:
        title = shorten_title(clean_prose(raw_line1)) or pr_title or f"PR #{pr['number']}"

    if raw_line2:
        check = clean_prose(raw_line2)
    else:
        _, rest = split_first_sentence(clean_prose(raw_line1))
        check = rest or f"Check PR #{pr['number']} changes on device."

    link = valid_static_link(directives.get("qa-link", ""), link_re)
    if not link:
        for line in (raw_line2, raw_line1, body):
            found = valid_static_link(line, link_re)
            if found:
                link = found
                break

    hl_raw = (directives.get("qa-highlight") or "").strip()
    highlight = hl_raw if hl_raw and hl_raw.lower() not in ("true", "false") else None

    return {
        "title": title,
        "check": check,
        "link": link,
        "highlight": highlight,
    }


def main() -> int:
    args = parse_args()
    notes_dir = os.path.abspath(os.path.expanduser(args.notes_dir))
    last_heads_path = os.path.abspath(
        os.path.expanduser(args.last_heads or os.path.join(notes_dir, ".last-qa-heads.json"))
    )
    link_re = make_link_regex(args.url_scheme)
    route_rules = load_route_rules(args.route_rules)

    with open(args.prs_json, "r", encoding="utf-8") as fh:
        prs = json.load(fh)

    if not isinstance(prs, list) or not prs:
        sys.stderr.write("ERROR: selected PRs JSON must be a non-empty list.\n")
        return 1

    prev_qa = None
    prev_path = None
    if os.path.isdir(notes_dir):
        for name in os.listdir(notes_dir):
            m = re.fullmatch(r"QA-(\d+)\.json", name)
            if m:
                num = int(m.group(1))
                if prev_qa is None or num > prev_qa:
                    prev_qa = num
                    prev_path = os.path.join(notes_dir, name)

    next_qa = (prev_qa + 1) if prev_qa is not None else 1

    prev_by_pr: dict[int, dict] = {}
    if prev_path:
        try:
            with open(prev_path, "r", encoding="utf-8") as fh:
                prev_data = json.load(fh)
            for pitem in prev_data.get("items", []):
                ppr = pitem.get("pr")
                if isinstance(ppr, int) and not isinstance(ppr, bool):
                    prev_by_pr[ppr] = pitem
        except Exception:
            prev_by_pr = {}

    last_heads: dict[str, str] | None = None
    if os.path.isfile(last_heads_path):
        try:
            with open(last_heads_path, "r", encoding="utf-8") as fh:
                lh_data = json.load(fh)
            if isinstance(lh_data, dict) and isinstance(lh_data.get("heads"), dict):
                last_heads = {str(k): str(v) for k, v in lh_data["heads"].items()}
        except Exception:
            last_heads = None

    items_with_sort: list[tuple[tuple, dict]] = []

    for pr in prs:
        num = pr["number"]
        pr_key = str(num)
        head_sha = (pr.get("headRefOid") or "").strip()
        pr_state = "draft" if pr.get("isDraft") else "open"
        updated_at = (pr.get("updatedAt") or "").strip()
        parsed = parse_pr_body(pr, link_re)
        prev_item = prev_by_pr.get(num)

        since_val: int | None = None
        final_title = parsed["title"]
        final_check = parsed["check"]
        final_link = (
            parsed["link"]
            or (prev_item.get("link") if prev_item else None)
            or infer_link(parsed["title"], parsed["check"], pr.get("title") or "", route_rules)
        )
        prev_hl = prev_item.get("highlight") if prev_item else None
        final_hl = parsed["highlight"] or (
            prev_hl if isinstance(prev_hl, str) and prev_hl.strip() else None
        )

        if last_heads is not None:
            old_sha = last_heads.get(pr_key)
            changed = old_sha != head_sha
            if not changed and prev_item is not None:
                since_raw = prev_item.get("since")
                since_val = since_raw if isinstance(since_raw, int) and not isinstance(since_raw, bool) else prev_qa
                final_title = str(prev_item.get("title") or final_title).strip()
                final_check = str(prev_item.get("check") or final_check).strip()
                if prev_item.get("link"):
                    final_link = prev_item.get("link")
            else:
                if old_sha is not None and prev_item is not None:
                    prev_text = (
                        str(prev_item.get("title", "")).strip(),
                        str(prev_item.get("check", "")).strip(),
                    )
                    if (final_title.strip(), final_check.strip()) == prev_text:
                        sys.stderr.write(
                            f"PR #{num} has new commits ({old_sha[:8]} -> {head_sha[:8]}) since QA {prev_qa}, "
                            f"but its top 2 PR body lines match QA-{prev_qa}.json. Update the PR body (`gh pr edit {num} --body ...`) with what changed and what to test.\n"
                        )
                        return 1
        else:
            if prev_item is not None:
                prev_text = (
                    str(prev_item.get("title", "")).strip(),
                    str(prev_item.get("check", "")).strip(),
                )
                if (final_title.strip(), final_check.strip()) == prev_text:
                    since_raw = prev_item.get("since")
                    since_val = since_raw if isinstance(since_raw, int) and not isinstance(since_raw, bool) else prev_qa

        entry: dict = {
            "pr": num,
            "prState": pr_state,
            "title": final_title,
            "check": final_check,
        }
        if since_val is not None:
            entry["since"] = since_val
        if final_link:
            entry["link"] = final_link
        if final_hl:
            entry["highlight"] = final_hl

        items_with_sort.append(((0 if since_val is None else 1, -(since_val or 0), updated_at, num), entry))

    if all("since" in entry for _, entry in items_with_sort):
        best_idx = max(
            range(len(items_with_sort)),
            key=lambda i: (items_with_sort[i][0][2], items_with_sort[i][1]["pr"]),
        )
        meta, best_entry = items_with_sort[best_idx]
        best_entry.pop("since", None)
        items_with_sort[best_idx] = ((0, 0, meta[2], best_entry["pr"]), best_entry)

    fresh = [(meta, e) for meta, e in items_with_sort if "since" not in e]
    carried = [(meta, e) for meta, e in items_with_sort if "since" in e]
    fresh.sort(key=lambda x: (x[0][2], x[1]["pr"]), reverse=True)
    carried.sort(key=lambda x: (x[1]["since"], x[1]["pr"]), reverse=True)
    ordered_items = [e for _, e in fresh] + [e for _, e in carried]

    out_doc = {
        "qa": next_qa,
        "date": date.today().isoformat(),
        "items": ordered_items,
    }

    if args.dry_run:
        print(json.dumps(out_doc, ensure_ascii=False, indent=2))
        return 0

    out_path = os.path.abspath(os.path.expanduser(args.out or os.path.join(notes_dir, f"QA-{next_qa}.json")))
    os.makedirs(os.path.dirname(out_path), exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=f".QA-{next_qa}.", dir=os.path.dirname(out_path))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(out_doc, fh, ensure_ascii=False, indent=2)
            fh.write("\n")
        os.replace(tmp, out_path)
    except Exception:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise

    sys.stderr.write(
        f"Prepared {out_path} (QA {next_qa}, {len(fresh)} fresh, {len(carried)} carried).\n"
    )
    print(out_path)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
