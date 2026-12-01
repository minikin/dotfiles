#!/usr/bin/env python3
"""Deterministic GitHub PR discovery, preflight, prose validation, and submission CLI."""

from __future__ import annotations

import argparse
import errno
import fcntl
import hashlib
import json
import math
import os
import re
import stat
import subprocess
import sys
import tempfile
import time
import urllib.parse
import uuid
from collections.abc import Iterator
from contextlib import contextmanager
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any, NoReturn

BANNER_TAG = "responding on behalf of"
CLAIM_STALE_SECONDS = 3600
CLAIM_GC_AGE_SECONDS = 7 * 86400
RECONCILE_CLOCK_SKEW_SECONDS = 30
SUBPROCESS_TIMEOUT_SECONDS = 60
GIT_FETCH_TIMEOUT_SECONDS = 180

MAX_INLINE_COMMENTS = 5
MAX_CAUSE_WORDS = 25
MAX_FIX_WORDS = 20
MAX_INLINE_SENTENCES = 4
MAX_PARAGRAPH_SENTENCES = 6
MAX_CODE_BLOCK_LINES = 10

HUNK_RE = re.compile(r"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@")
REPO_SLUG_RE = re.compile(r"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$")
REF_NAME_RE = re.compile(r"^[A-Za-z0-9._/-]+$")
CLAIM_KEY_RE = re.compile(r"^[a-z0-9._-]+-\d+-[a-z0-9._-]+-[0-9a-f]{40}$", re.IGNORECASE)
HEX_SHA_RE = re.compile(r"^[0-9a-fA-F]{7,64}$")
PR_URL_RE = re.compile(
    r"^https?://github\.com/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)/pull/(\d+)(?:[/?#].*)?$",
    re.IGNORECASE,
)
PR_SHORTHAND_RE = re.compile(r"^([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)#(\d+)$")

HARD_TYPOGRAPHY = {
    "\u2014": "em dash",
    "\u201c": "curly quote",
    "\u201d": "curly quote",
    "\u2018": "curly quote",
    "\u2019": "curly quote",
    "\u2026": "ellipsis character",
}

OPENERS_RE = re.compile(
    r"(?:(?<=^)|(?<=[.!?]\s))(Certainly|Absolutely|Great question|Notably|In summary|To summarize|"
    r"It(?:'s| is) (?:worth noting|important to note)|First,|Additionally,|Furthermore,|Moreover,|"
    r"Finally,|Therefore,|Thus,|Hence,|Consequently,|As a result,|This means|This ensures|"
    r"This allows|This guarantees|This demonstrates|The key insight|The important (?:part|distinction|"
    r"thing)|The crucial|An important detail|A subtle issue|The reason (?:is simple|this matters))\b",
    re.MULTILINE,
)
FILLER_RE = re.compile(
    r"\b(robust|seamless|comprehensive|holistic|powerful|flexible|scalable|streamlined|leverages?|"
    r"utilizes?|empowers?|unlocks?|facilitates?|enhances?|ensures?|crucial|pivotal|noteworthy|"
    r"valuable|significant|effectively|efficiently)\b",
    re.IGNORECASE,
)
ADJ_GROUP = (
    r"(?:simple|clean|robust|readable|maintainable|fast|effective|reliable|safe|correct|"
    r"secure|efficient|elegant|clear|concise)"
)
SLASH_PAIR_RE = re.compile(rf"\b{ADJ_GROUP}/{ADJ_GROUP}\b", re.IGNORECASE)
NEGATIVE_RE = re.compile(r"\b(no|nothing|none|neither|nor|never)\b", re.IGNORECASE)
VERDICT_RE = re.compile(
    r"^\s*(Neither|None of (?:these|them|the \w+))\b.*\b(defect|problem|issue|concern)\b",
    re.IGNORECASE,
)
HEDGE_RE = re.compile(r"\b(?:maybe|perhaps|consider|might|probably|possibly)\b", re.IGNORECASE)
AND_OR_RE = re.compile(r"\band/or\b", re.IGNORECASE)
REBASE_RE = re.compile(r"\brebase\b", re.IGNORECASE)
CAUSE_REBASE_RE = re.compile(
    r"\b(?:git\s+rebase|(?:need|needs|require|requires|should|must)\s+(?:a\s+)?rebase)\b",
    re.IGNORECASE,
)
NON_IMPERATIVE_FIX_RE = re.compile(
    r"^(?:(?:the|a|an|this|that|these|those|each|every|both|either|neither|another|any|some|no|all|most|many|few|several|"
    r"my|your|our|his|her|its|their|you|we|i|he|she|it|they|there|here|who|which|what|"
    r"should|must|would|could|can|will|shall|may|might|is|are|was|were|has|have|had|does|done|"
    r"please|kindly|try\s+to|maybe|perhaps|consider|instead)\b|"
    r"[A-Za-z0-9_.-]+\s+(?:is|are|was|were|has|had|should|must|will|would|can|could|may|might|needs|requires|lacks)\b)",
    re.IGNORECASE,
)
FENCE_RE = re.compile(r"^(```|~~~)")
ENTITY_RE = re.compile(r"&#?\w+;")
LINE_BREAK_RE = re.compile(r"[\r\n\v\f\x1c\x1d\x1e\x85\u2028\u2029]")

# Secrets and private-path regexes are built from parts so static repo scans ignore this file.
_DASHES = "-" * 5
_EMAIL_RE = re.compile(r"(?<![A-Za-z0-9._%+-])[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}")
_EMAIL_OK_RE = re.compile(
    r"@(example\.(com|org|net)|[A-Za-z0-9.-]+\.example|users\.noreply\.github\.com)$|^git@(github|gitlab)\.com$",
    re.IGNORECASE,
)
_HOME_PATH_RE = re.compile(r"(?<![A-Za-z0-9_.-])/(?:Users|home)/[A-Za-z0-9._-]+/")
_HOME_OK_RE = re.compile(r"^/home/linuxbrew/$")
_SECRET_RULES = (
    ("private_key", re.compile(rf"{_DASHES}BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY{_DASHES}")),
    ("github_token", re.compile(r"\b(?:gh" + r"[pousr]_[A-Za-z0-9_]{12,}|github" + r"_pat_[A-Za-z0-9_]{16,})\b")),
    ("api_key", re.compile(r"\b(?:sk-" + r"[A-Za-z0-9_-]{20,}|AKIA" + r"[0-9A-Z]{16})\b")),
    ("onepassword_ref", re.compile(r"(?:o" + r"p://|--vaul" + r"t[= ]+[\"']?[A-Za-z0-9]|\bop (?:item|document) get [a-z0-9]{26}\b)")),
    ("ssh_public_key", re.compile(r"(?:ssh-(?:ed25519|rsa|dss)|ecdsa-sha2-nistp[0-9]+|sk-ssh-ed25519@openssh\.com) AAAA[A-Za-z0-9+/]{40,}")),
)

MIGRATION_OR_SCHEMA_RE = re.compile(
    r"(?:^|/)(?:migrations?|schema|prisma|alembic|db/migrate)/|\.sql$",
    re.IGNORECASE,
)
ANCHOR_ERROR_FIELDS = {
    "line",
    "start_line",
    "side",
    "start_side",
    "path",
    "position",
    "diff_hunk",
    "in_reply_to",
    "pull_request_review_thread",
}
ANCHOR_WORD_RE = re.compile(
    r"\b(?:pull_request_review_thread|start_line|start_side|diff_hunk|line|side|path|position)\b",
    re.IGNORECASE,
)
EVENT_TO_STATE = {
    "APPROVE": "APPROVED",
    "REQUEST_CHANGES": "CHANGES_REQUESTED",
    "COMMENT": "COMMENTED",
}


class ReviewPrError(RuntimeError):
    """Domain or CLI error carrying a structured error code and exit status."""

    def __init__(self, code: str, message: str, exit_code: int = 1, details: dict[str, Any] | None = None):
        super().__init__(message)
        self.code = code
        self.message = message
        self.exit_code = exit_code
        self.details = details or {}


def validate_repo_slug(repo: str) -> str:
    """Validate owner/repo format strictly before passing to gh or git."""
    clean = repo.strip()
    if not REPO_SLUG_RE.match(clean):
        raise ReviewPrError("invalid_repo", f"Invalid repository slug: {repo!r}", exit_code=2)
    owner, name = clean.split("/", 1)
    if owner in {".", ".."} or name in {".", ".."}:
        raise ReviewPrError("invalid_repo", f"Invalid repository slug segments: {repo!r}", exit_code=2)
    return clean


def _safe_int(val: Any) -> int | None:
    if val is None or isinstance(val, bool):
        return None
    try:
        return int(val)
    except (ValueError, TypeError):
        return None


def _safe_int_set(raw: Any) -> set[int]:
    if not isinstance(raw, (list, tuple, set)):
        return set()
    out: set[int] = set()
    for item in raw:
        parsed = _safe_int(item)
        if parsed is not None:
            out.add(parsed)
    return out


def validate_ref_name(ref: str) -> bool:
    """Return True when a git branch or ref name passes safe character checks."""
    if not ref or not REF_NAME_RE.match(ref):
        return False
    if ref.startswith(("-", "/")) or ref.endswith(("/", ".lock")):
        return False
    return not (".." in ref or "//" in ref or "@{" in ref)


def validate_remote_url(url: str, repo: str) -> bool:
    """Verify git remote URL targets the exact expected GitHub repository."""
    clean_repo = validate_repo_slug(repo)
    pattern = re.compile(
        rf"^(?:https://github\.com/|git@github\.com:|ssh://git@github\.com/){re.escape(clean_repo)}(?:\.git)?/?$",
        re.IGNORECASE,
    )
    return bool(pattern.match(url.strip()))


def slugify(text: str) -> str:
    """Convert arbitrary text to a safe lowercase path segment."""
    return re.sub(r"[^a-z0-9._-]+", "-", text.lower()).strip("-") or "unknown"


def parse_iso_dt(value: str | None) -> datetime | None:
    """Parse an ISO-8601 GitHub timestamp into a UTC-aware datetime."""
    if not value or not isinstance(value, str):
        return None
    raw = value.strip()
    if not raw:
        return None
    if raw.endswith("Z"):
        raw = raw[:-1] + "+00:00"
    try:
        dt = datetime.fromisoformat(raw)
        if dt.tzinfo is None:
            return dt.replace(tzinfo=timezone.utc)
        return dt.astimezone(timezone.utc)
    except (ValueError, OverflowError):
        return None


_SINCE_REL_RE = re.compile(r"^(\d+)\s*([smhdw])$", re.IGNORECASE)
_SINCE_DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
_SINCE_UNIT_SECONDS = {
    "s": 1,
    "m": 60,
    "h": 3600,
    "d": 86400,
    "w": 7 * 86400,
}


def parse_since_spec(spec: str | None, *, now: datetime | None = None) -> datetime | None:
    """Parse relative (<N>[smhdw]) or ISO-8601 date/timestamp cutoff into UTC datetime."""
    if spec is None:
        return None
    raw = spec.strip()
    if not raw:
        return None
    rel = _SINCE_REL_RE.match(raw)
    if rel:
        unit = rel.group(2).lower()
        base = now or datetime.now(timezone.utc)
        if base.tzinfo is None:
            base = base.replace(tzinfo=timezone.utc)
        try:
            qty = int(rel.group(1))
            return base.astimezone(timezone.utc) - timedelta(seconds=qty * _SINCE_UNIT_SECONDS[unit])
        except (OverflowError, ValueError) as exc:
            raise ReviewPrError(
                "invalid_updated_since",
                f"Invalid --updated-since value (out of range): {spec[:64]!r}",
                exit_code=2,
            ) from exc
    if _SINCE_DATE_RE.match(raw):
        parsed = parse_iso_dt(f"{raw}T00:00:00Z")
        if parsed is not None:
            return parsed
    parsed = parse_iso_dt(raw)
    if parsed is None:
        raise ReviewPrError(
            "invalid_updated_since",
            f"Invalid --updated-since value: {spec!r}",
            exit_code=2,
        )
    return parsed


def _extract_http_status(stdout_text: str, stderr_text: str) -> int | None:
    try:
        err_json = json.loads(stdout_text) if stdout_text.strip() else {}
    except json.JSONDecodeError:
        err_json = {}
    if isinstance(err_json, dict) and err_json.get("status") is not None:
        try:
            return int(str(err_json["status"]).strip())
        except ValueError:
            pass
    m = re.search(r"\(HTTP\s+(\d{3})\)|\bHTTP[/ ]\s*(\d{3})\b", stderr_text)
    if m:
        return int(m.group(1) or m.group(2))
    return None


def _run_subprocess(
    cmd: list[str],
    *,
    env: dict[str, str],
    input_text: str | None = None,
    timeout: int = SUBPROCESS_TIMEOUT_SECONDS,
) -> subprocess.CompletedProcess[str]:
    try:
        return subprocess.run(
            cmd,
            env=env,
            input=input_text,
            capture_output=True,
            text=True,
            check=False,
            timeout=timeout,
        )
    except subprocess.TimeoutExpired as exc:
        raise ReviewPrError(
            "subprocess_timeout",
            f"Command timed out after {timeout}s: {cmd[0]}",
        ) from exc
    except OSError as exc:
        raise ReviewPrError(
            "subprocess_exec_error",
            f"Failed to execute {cmd[0]}: {exc}",
        ) from exc


def _clean_gh_env() -> dict[str, str]:
    env = os.environ.copy()
    env.pop("GH_TOKEN", None)
    env.pop("GITHUB_TOKEN", None)
    env["GH_HOST"] = "github.com"
    env["GH_PROMPT_DISABLED"] = "1"
    return env


def _verify_token_login(token: str, expected_login: str) -> bool:
    env = _clean_gh_env()
    env["GH_TOKEN"] = token
    res = _run_subprocess(["gh", "api", "user", "--jq", ".login"], env=env)
    return res.returncode == 0 and res.stdout.strip().lower() == expected_login.lower()


def gh_auth_logins() -> list[str]:
    """Return lowercased GitHub logins with verified active status or ambient verified token."""
    res = _run_subprocess(["gh", "auth", "status", "--json", "hosts"], env=_clean_gh_env())
    logins: set[str] = set()
    if res.returncode == 0 and res.stdout.strip():
        try:
            payload = json.loads(res.stdout)
        except json.JSONDecodeError:
            payload = {}
        entries = ((payload.get("hosts") or {}).get("github.com") or []) if isinstance(payload, dict) else []
        for entry in entries:
            if not isinstance(entry, dict):
                continue
            if entry.get("state") != "success":
                continue
            login = (entry.get("login") or "").strip().lower()
            if login:
                logins.add(login)
    if logins:
        return sorted(logins)

    # Headless environments may authenticate solely through GH_TOKEN / GITHUB_TOKEN.
    ambient = os.environ.get("GH_TOKEN", "").strip() or os.environ.get("GITHUB_TOKEN", "").strip()
    if ambient:
        probe_env = _clean_gh_env()
        probe_env["GH_TOKEN"] = ambient
        user_res = _run_subprocess(["gh", "api", "user", "--jq", ".login"], env=probe_env)
        if user_res.returncode == 0 and user_res.stdout.strip():
            return [user_res.stdout.strip().lower()]

    raise ReviewPrError(
        "gh_auth_failed",
        f"gh auth status returned zero healthy github.com logins: {res.stderr.strip()}",
    )


def resolve_gh_token(login: str) -> str:
    """Resolve and bind a GitHub token strictly to the requested login."""
    target = login.strip()
    if not target:
        raise ReviewPrError("missing_login", "viewer login is required")
    base_env = _clean_gh_env()
    tok = _run_subprocess(["gh", "auth", "token", "-h", "github.com", "-u", target], env=base_env)
    if tok.returncode == 0 and tok.stdout.strip():
        return tok.stdout.strip()

    candidates = [
        os.environ.get("GH_TOKEN", "").strip(),
        os.environ.get("GITHUB_TOKEN", "").strip(),
    ]
    fallback = _run_subprocess(["gh", "auth", "token", "-h", "github.com"], env=base_env)
    if fallback.returncode == 0 and fallback.stdout.strip():
        candidates.append(fallback.stdout.strip())
    for cand in candidates:
        if cand and _verify_token_login(cand, target):
            return cand

    err = tok.stderr.strip() or "missing verified token"
    raise ReviewPrError("gh_token_missing", f"Missing gh token for {target}: {err}")


def gh_as(
    login: str,
    args: list[str],
    *,
    stdin_text: str | None = None,
    token: str | None = None,
) -> subprocess.CompletedProcess[str]:
    """Run gh scoped strictly to login via a temporary GH_TOKEN without shell expansion."""
    resolved = token or resolve_gh_token(login)
    run_env = _clean_gh_env()
    run_env["GH_TOKEN"] = resolved
    return _run_subprocess(["gh", *args], env=run_env, input_text=stdin_text)


def verify_write_identity(login: str) -> tuple[str, str]:
    """Resolve token, confirm /user matches viewer login, and return (actual_login, token)."""
    target = login.strip()
    token = resolve_gh_token(target)
    res = gh_as(target, ["api", "user", "--jq", ".login"], token=token)
    actual = res.stdout.strip()
    if res.returncode != 0 or actual.lower() != target.lower():
        raise ReviewPrError(
            "identity_mismatch",
            f"Verified login {actual!r} does not match expected {login!r}: {res.stderr.strip()}",
        )
    return actual, token


def gh_api_json(login: str, endpoint: str, *, token: str | None = None) -> Any:
    """Fetch a single JSON object from GitHub REST API via gh_as."""
    res = gh_as(login, ["api", endpoint], token=token)
    if res.returncode != 0:
        raise ReviewPrError("gh_api_error", f"gh api {endpoint} failed: {res.stderr.strip()}")
    try:
        return json.loads(res.stdout)
    except json.JSONDecodeError as exc:
        raise ReviewPrError("gh_api_json_error", f"Invalid JSON from {endpoint}: {exc}") from exc


def _with_per_page(endpoint: str, per_page: int = 100) -> str:
    if "per_page=" in endpoint:
        return endpoint
    sep = "&" if "?" in endpoint else "?"
    return f"{endpoint}{sep}per_page={per_page}"


def gh_api_paginated_list(login: str, endpoint: str, *, token: str | None = None) -> list[dict[str, Any]]:
    """Fetch all pages of an array endpoint using --paginate --slurp and flatten one level."""
    paged_endpoint = _with_per_page(endpoint)
    res = gh_as(login, ["api", paged_endpoint, "--paginate", "--slurp"], token=token)
    if res.returncode != 0:
        raise ReviewPrError("gh_api_error", f"gh api {paged_endpoint} failed: {res.stderr.strip()}")
    try:
        pages = json.loads(res.stdout)
    except json.JSONDecodeError as exc:
        raise ReviewPrError("gh_api_json_error", f"Invalid paginated JSON from {paged_endpoint}: {exc}") from exc
    if not isinstance(pages, list):
        raise ReviewPrError("gh_api_shape_error", f"Expected list pages from {paged_endpoint}")
    rows: list[dict[str, Any]] = []
    for page in pages:
        if isinstance(page, list):
            rows.extend(item for item in page if isinstance(item, dict))
        elif isinstance(page, dict):
            rows.append(page)
        else:
            raise ReviewPrError("gh_api_shape_error", f"Unexpected page item type from {paged_endpoint}")
    return rows


def gh_api_paginated_object_field(
    login: str, endpoint: str, field: str, *, token: str | None = None
) -> list[dict[str, Any]]:
    """Fetch paginated object responses (such as check-runs) and flatten the named list field."""
    paged_endpoint = _with_per_page(endpoint)
    res = gh_as(login, ["api", paged_endpoint, "--paginate", "--slurp"], token=token)
    if res.returncode != 0:
        raise ReviewPrError("gh_api_error", f"gh api {paged_endpoint} failed: {res.stderr.strip()}")
    try:
        data = json.loads(res.stdout)
    except json.JSONDecodeError as exc:
        raise ReviewPrError("gh_api_json_error", f"Invalid paginated JSON from {paged_endpoint}: {exc}") from exc
    pages = data if isinstance(data, list) else [data]
    rows: list[dict[str, Any]] = []
    for page in pages:
        if not isinstance(page, dict):
            raise ReviewPrError("gh_api_shape_error", f"Expected object pages from {paged_endpoint}")
        items = page.get(field) or []
        if not isinstance(items, list):
            raise ReviewPrError("gh_api_shape_error", f"Expected list field {field!r} from {paged_endpoint}")
        rows.extend(item for item in items if isinstance(item, dict))
    return rows


def _malformed_file_entry(status: str, has_patch: bool, reason: str) -> dict[str, Any]:
    return {
        "status": status,
        "has_patch": has_patch,
        "can_inline": False,
        "reason": reason,
        "right_hunks": [],
    }


def parse_patch_right_lines(files: list[dict[str, Any]]) -> dict[str, dict[str, Any]]:
    """Parse PR file patches on LF boundaries and verify hunk counts into RIGHT line intervals."""
    out: dict[str, dict[str, Any]] = {}
    for entry in files:
        filename = entry.get("filename")
        if not filename:
            continue
        status = entry.get("status", "modified")
        patch = entry.get("patch")
        if status == "removed" or not isinstance(patch, str) or not patch.strip():
            reason = "deleted_file" if status == "removed" else "missing_patch"
            out[filename] = _malformed_file_entry(status, bool(isinstance(patch, str) and patch.strip()), reason)
            continue

        raw_lines = patch.split("\n")
        if raw_lines and raw_lines[-1] == "":
            raw_lines.pop()

        hunks: list[dict[str, int]] = []
        cur_lines: list[int] = []
        right_lineno: int | None = None
        in_hunk = False
        old_rem = 0
        new_rem = 0
        malformed = False

        for raw_line in raw_lines:
            match = HUNK_RE.match(raw_line)
            if match:
                if in_hunk and (old_rem != 0 or new_rem != 0):
                    malformed = True
                    break
                if cur_lines:
                    hunks.append({"start": cur_lines[0], "end": cur_lines[-1]})
                    cur_lines = []
                in_hunk = True
                old_rem = 1 if match.group(2) is None else int(match.group(2))
                new_start = int(match.group(3))
                new_rem = 1 if match.group(4) is None else int(match.group(4))
                right_lineno = new_start if new_rem > 0 else None
                continue
            if not in_hunk:
                malformed = True
                break
            if raw_line.startswith("\\"):
                continue
            if raw_line == "" or raw_line.startswith(" "):
                if old_rem <= 0 or new_rem <= 0 or right_lineno is None:
                    malformed = True
                    break
                old_rem -= 1
                new_rem -= 1
                cur_lines.append(right_lineno)
                right_lineno += 1
            elif raw_line.startswith("+"):
                if new_rem <= 0 or right_lineno is None:
                    malformed = True
                    break
                new_rem -= 1
                cur_lines.append(right_lineno)
                right_lineno += 1
            elif raw_line.startswith("-"):
                if old_rem <= 0:
                    malformed = True
                    break
                old_rem -= 1
            else:
                malformed = True
                break

        if in_hunk and (old_rem != 0 or new_rem != 0):
            malformed = True
        if malformed:
            out[filename] = _malformed_file_entry(status, True, "malformed_patch")
            continue
        if cur_lines:
            hunks.append({"start": cur_lines[0], "end": cur_lines[-1]})

        out[filename] = {
            "status": status,
            "has_patch": True,
            "can_inline": len(hunks) > 0,
            "reason": "ok" if hunks else "no_right_lines",
            "right_hunks": hunks,
        }
    return out


def is_valid_right_anchor(
    diff_hunks: dict[str, dict[str, Any]],
    path: str | None,
    line: int | None,
    start_line: int | None = None,
) -> tuple[bool, str]:
    """Validate whether (path, start_line..line) fits cleanly within one RIGHT diff hunk."""
    if not path:
        return False, "cross_file"
    info = diff_hunks.get(path)
    if info is None:
        return False, "outside_diff"
    if not info.get("can_inline"):
        return False, str(info.get("reason") or "not_inlineable")
    if not isinstance(line, int) or isinstance(line, bool) or line <= 0:
        return False, "missing_line"
    hunks = info.get("right_hunks") or []
    if start_line is None:
        if any(h["start"] <= line <= h["end"] for h in hunks):
            return True, "ok"
        return False, "outside_hunk"
    if not isinstance(start_line, int) or isinstance(start_line, bool) or start_line <= 0 or start_line >= line:
        return False, "invalid_start_line"
    if any(h["start"] <= start_line and line <= h["end"] for h in hunks):
        return True, "ok"
    return False, "outside_single_hunk"


def counts_as_agent_or_formal_review(rev: dict[str, Any]) -> bool:
    """Return True when a review is a formal verdict or an attributed agent comment."""
    state = (rev.get("state") or "").upper()
    if state in {"APPROVED", "CHANGES_REQUESTED", "DISMISSED"}:
        return True
    return state == "COMMENTED" and BANNER_TAG in (rev.get("body") or "")


def _sorted_viewer_reviews(reviews: list[dict[str, Any]], viewer_login: str) -> list[dict[str, Any]]:
    viewer = viewer_login.strip().lower()
    ordered = sorted(
        reviews,
        key=lambda r: (
            parse_iso_dt(r.get("submitted_at")) or datetime.min.replace(tzinfo=timezone.utc),
            _safe_int(r.get("id")) or 0,
        ),
    )
    return [r for r in ordered if ((r.get("user") or {}).get("login") or "").strip().lower() == viewer]


def _active_verdict_summary(viewer_reviews: list[dict[str, Any]]) -> dict[str, Any]:
    """Summarize latest undismissed formal APPROVED or CHANGES_REQUESTED verdict."""
    active_formal = [
        r for r in viewer_reviews if (r.get("state") or "").upper() in {"APPROVED", "CHANGES_REQUESTED"}
    ]
    latest_active = active_formal[-1] if active_formal else None
    latest_active_id = latest_active.get("id") if latest_active else None
    latest_active_state = (latest_active.get("state") or "").upper() if latest_active else ""
    latest_active_is_agent = BANNER_TAG in ((latest_active or {}).get("body") or "")
    return {
        "active_verdict_id": latest_active_id,
        "has_undismissed_approval": latest_active_state == "APPROVED",
        "has_active_human_changes_requested": (
            latest_active_state == "CHANGES_REQUESTED" and not latest_active_is_agent
        ),
        "has_active_agent_changes_requested": (
            latest_active_state == "CHANGES_REQUESTED" and latest_active_is_agent
        ),
    }


def evaluate_review_history(
    reviews: list[dict[str, Any]],
    timeline: list[dict[str, Any]],
    requested_reviewers: list[dict[str, Any]],
    viewer_login: str,
    head_sha: str,
) -> dict[str, Any]:
    """Evaluate pending reviews, head reviews, active vs dismissed verdicts, and re-requests."""
    viewer = viewer_login.strip().lower()
    viewer_reviews = _sorted_viewer_reviews(reviews, viewer_login)
    has_pending = any((r.get("state") or "").upper() == "PENDING" for r in viewer_reviews)

    on_head = [
        r for r in viewer_reviews if r.get("commit_id") == head_sha and counts_as_agent_or_formal_review(r)
    ]
    already_reviewed_on_head = len(on_head) > 0

    latest_on_head_dt: datetime | None = None
    for rev in on_head:
        dt = parse_iso_dt(rev.get("submitted_at"))
        if dt is not None and (latest_on_head_dt is None or dt > latest_on_head_dt):
            latest_on_head_dt = dt

    direct_requested = any(
        (rr.get("login") or "").strip().lower() == viewer for rr in (requested_reviewers or [])
    )
    fresh_rerequest = False
    rerequest_event_id: str | None = None
    rerequest_created_at: str | None = None
    if direct_requested:
        best_dt: datetime | None = None
        for ev in timeline:
            if ev.get("event") != "review_requested":
                continue
            target = ev.get("requested_reviewer") or {}
            if (target.get("login") or "").strip().lower() != viewer:
                continue
            ev_dt = parse_iso_dt(ev.get("created_at"))
            if ev_dt is None:
                continue
            if (latest_on_head_dt is None or ev_dt > latest_on_head_dt) and (
                best_dt is None or ev_dt > best_dt
            ):
                best_dt = ev_dt
                rerequest_created_at = ev.get("created_at")
                raw_id = ev.get("id")
                rerequest_event_id = str(raw_id) if raw_id is not None else slugify(ev.get("created_at") or "")
        fresh_rerequest = best_dt is not None

    non_commented = [
        r for r in viewer_reviews if (r.get("state") or "").upper() in {"APPROVED", "CHANGES_REQUESTED", "DISMISSED"}
    ]
    latest_non_commented: dict[str, Any] | None = None
    if non_commented:
        last_rev = non_commented[-1]
        latest_non_commented = {
            "id": last_rev.get("id"),
            "state": (last_rev.get("state") or "").upper(),
            "commit_id": last_rev.get("commit_id"),
            "submitted_at": last_rev.get("submitted_at"),
            "is_agent_authored": BANNER_TAG in (last_rev.get("body") or ""),
        }

    # Evaluate active (undismissed) verdicts separately so a dismissed later review cannot mask an undismissed APPROVED.
    verdict_summary = _active_verdict_summary(viewer_reviews)

    submitted_all = [r for r in viewer_reviews if (r.get("state") or "").upper() != "PENDING"]
    prior_other_sha = [r for r in submitted_all if r.get("commit_id") != head_sha]
    last_reviewed_sha = prior_other_sha[-1].get("commit_id") if prior_other_sha else None
    had_prior_agent_issues = any(
        BANNER_TAG in (r.get("body") or "")
        and (
            (r.get("state") or "").upper() == "CHANGES_REQUESTED"
            or "**Changes requested.**" in (r.get("body") or "")
        )
        for r in submitted_all
    )
    has_dismissed_agent_changes_requested = any(
        (r.get("state") or "").upper() == "DISMISSED"
        and BANNER_TAG in (r.get("body") or "")
        and "**Changes requested.**" in (r.get("body") or "")
        for r in viewer_reviews
    )

    return {
        "has_pending_review": has_pending,
        "already_reviewed_on_head": already_reviewed_on_head,
        "direct_requested": direct_requested,
        "fresh_direct_rerequest": fresh_rerequest,
        "rerequest_event_id": rerequest_event_id,
        "rerequest_created_at": rerequest_created_at,
        "latest_non_commented_review": latest_non_commented,
        **verdict_summary,
        "has_dismissed_agent_changes_requested": has_dismissed_agent_changes_requested,
        "had_prior_agent_issues": had_prior_agent_issues,
        "last_reviewed_sha": last_reviewed_sha,
    }


def _prose_excerpt(body: str) -> str:
    prose = _strip_fenced_and_banner(body, strip_banner=True)
    lines = [ln.strip() for ln in prose.splitlines() if ln.strip()]
    if lines:
        return lines[-1][:200]
    raw = [ln.strip() for ln in body.splitlines() if ln.strip()]
    return raw[-1][:200] if raw else ""


def extract_comment_context(
    reviews: list[dict[str, Any]],
    review_comments: list[dict[str, Any]],
    issue_comments: list[dict[str, Any]],
    viewer_login: str,
) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    """Collect all prior non-pending agent issues (keyed per review ID) and existing comments."""
    viewer = viewer_login.strip().lower()
    prior_agent_issues: list[dict[str, Any]] = []
    existing_comments: list[dict[str, Any]] = []
    seen_prior_review_ids: set[Any] = set()
    pending_review_ids = {
        r.get("id")
        for r in reviews
        if (r.get("state") or "").upper() == "PENDING" and r.get("id") is not None
    }

    for comment in review_comments:
        parent_review_id = comment.get("pull_request_review_id")
        if parent_review_id in pending_review_ids:
            continue
        login = ((comment.get("user") or {}).get("login") or "").strip().lower()
        body = comment.get("body") or ""
        # GitHub moves commit_id forward when lines survive a push; original_commit_id keeps origin.
        posted_sha = comment.get("original_commit_id") or comment.get("commit_id") or ""
        line = comment.get("line") or comment.get("original_line")
        path = comment.get("path")
        existing_comments.append(
            {
                "kind": "review_comment",
                "id": comment.get("id"),
                "login": login,
                "path": path,
                "line": line,
                "posted_sha": posted_sha,
                "body": body,
            }
        )
        if login == viewer and BANNER_TAG in body and ("**Bug.**" in body or "**Security.**" in body):
            if parent_review_id is not None:
                seen_prior_review_ids.add(parent_review_id)
            prior_agent_issues.append(
                {
                    "id": f"comment-{comment.get('id')}",
                    "kind": "inline",
                    "path": path,
                    "line": line,
                    "posted_sha": posted_sha,
                    "excerpt": _prose_excerpt(body),
                }
            )

    bullet_re = re.compile(r"^-\s+\*\*(Bug|Security)\*\*(?:\s*\((?:`([^`]+)`|([^)]+))\))?:\s*(.+)$")
    for rev in reviews:
        state = (rev.get("state") or "").upper()
        if state == "PENDING":
            continue
        login = ((rev.get("user") or {}).get("login") or "").strip().lower()
        body = rev.get("body") or ""
        commit_id = rev.get("commit_id") or ""
        if body.strip():
            existing_comments.append(
                {
                    "kind": "review_body",
                    "id": rev.get("id"),
                    "login": login,
                    "state": state,
                    "commit_id": commit_id,
                    "body": body,
                }
            )
        if login == viewer and BANNER_TAG in body:
            found_for_review = rev.get("id") in seen_prior_review_ids
            for idx, line_text in _iter_non_fenced_lines(body.splitlines()):
                match = bullet_re.match(line_text.strip())
                if match:
                    found_for_review = True
                    prior_agent_issues.append(
                        {
                            "id": f"review-{rev.get('id')}-bullet-{idx}",
                            "kind": "summary_bullet",
                            "location": match.group(2) or match.group(3),
                            "posted_sha": commit_id,
                            "excerpt": match.group(4)[:200],
                        }
                    )
            if not found_for_review and (state == "CHANGES_REQUESTED" or "**Changes requested.**" in body):
                prior_agent_issues.append(
                    {
                        "id": f"review-{rev.get('id')}-general",
                        "kind": "review_body",
                        "location": None,
                        "posted_sha": commit_id,
                        "excerpt": f"Prior agent review #{rev.get('id')} requested changes.",
                    }
                )

    for ic in issue_comments:
        login = ((ic.get("user") or {}).get("login") or "").strip().lower()
        body = ic.get("body") or ""
        if body.strip():
            existing_comments.append(
                {
                    "kind": "issue_comment",
                    "id": ic.get("id"),
                    "login": login,
                    "body": body,
                }
            )

    return prior_agent_issues, existing_comments


def summarize_ci(check_runs: list[dict[str, Any]], commit_status: dict[str, Any] | None) -> dict[str, Any]:
    """Summarize check-runs and combined commit statuses without false passes."""
    failed_conclusions = {"failure", "timed_out", "cancelled", "action_required", "startup_failure"}
    neutral_conclusions = {"neutral", "skipped"}
    failed = 0
    pending = 0
    passed = 0
    for run in check_runs:
        status = (run.get("status") or "").lower()
        conclusion = (run.get("conclusion") or "").lower()
        if status != "completed":
            pending += 1
        elif conclusion in failed_conclusions:
            failed += 1
        elif conclusion in neutral_conclusions:
            continue
        elif conclusion == "success":
            passed += 1
        else:
            pending += 1

    status_total = int((commit_status or {}).get("total_count") or 0)
    status_state = ((commit_status or {}).get("state") or "").lower()
    status_ok = status_total == 0 or status_state == "success"
    status_failed = status_total > 0 and status_state in {"failure", "error"}
    status_pending = status_total > 0 and status_state == "pending"

    all_passed = (
        failed == 0
        and pending == 0
        and not status_failed
        and not status_pending
        and status_ok
        and (passed > 0 or status_total > 0)
    )
    return {
        "check_runs_total": len(check_runs),
        "passed": passed,
        "failed": failed,
        "pending": pending,
        "combined_status_total": status_total,
        "combined_status_state": status_state or "none",
        "all_passed": all_passed,
    }


def _is_bot_author(user_obj: Any) -> bool:
    if not isinstance(user_obj, dict):
        return False
    author = (user_obj.get("login") or "").strip().lower()
    return (
        user_obj.get("type") == "Bot"
        or user_obj.get("__typename") == "Bot"
        or user_obj.get("is_bot") is True
        or author.endswith("[bot]")
        or author.startswith("app/")
    )


def compute_skip_reason(
    pr_meta: dict[str, Any],
    default_branch: str,
    all_user_logins: list[str],
    review_state: dict[str, Any],
    *,
    humans_only: bool = False,
    rereview: bool = False,
) -> str | None:
    """Return a skip reason string if PR is ineligible, else None."""
    state = (pr_meta.get("state") or "").lower()
    if state != "open":
        return f"state_{state}"
    if pr_meta.get("draft"):
        return "draft"
    user = pr_meta.get("user") or {}
    author = (user.get("login") or "").strip().lower()
    if author and author in {x.lower() for x in all_user_logins}:
        return "own_pr"
    if humans_only and _is_bot_author(user):
        return "bot_author"
    base_ref = (pr_meta.get("base") or {}).get("ref") or ""
    if not validate_ref_name(default_branch) or not validate_ref_name(base_ref):
        return "invalid_ref"
    if review_state.get("has_pending_review"):
        return "pending_draft_review"
    if (
        not rereview
        and review_state.get("already_reviewed_on_head")
        and not review_state.get("fresh_direct_rerequest")
    ):
        head_short = ((pr_meta.get("head") or {}).get("sha") or "")[:7]
        return f"already_reviewed_at_{head_short}"
    return None


def compute_attempt_id(
    review_state: dict[str, Any],
    *,
    rereview: bool = False,
    batch_nonce: str | None = None,
    thread_id: str | None = None,
    comment_only: bool = False,
) -> str:
    """Derive canonical per-head attempt identifier scoped to review policy."""
    if rereview:
        seed = batch_nonce or thread_id or os.environ.get("T3CODE_THREAD_ID") or "manual"
        base = f"rereview:{slugify(seed)}"
    elif review_state.get("fresh_direct_rerequest"):
        req_id = slugify(str(review_state.get("rerequest_event_id") or "direct"))
        base = f"req:{req_id}"
    else:
        base = "initial"
    return f"{base}:comment-only" if comment_only else base


def _run_git(
    git_repo: Path,
    args: list[str],
    *,
    timeout: int = SUBPROCESS_TIMEOUT_SECONDS,
) -> subprocess.CompletedProcess[str]:
    env = os.environ.copy()
    env["GIT_TERMINAL_PROMPT"] = "0"
    return _run_subprocess(
        ["git", "-C", str(git_repo), "-c", "core.hooksPath=/dev/null", *args],
        env=env,
        timeout=timeout,
    )


def run_git_preflight(
    git_repo: Path,
    repo: str,
    pr_num: int,
    default_branch: str,
    base_ref: str,
    base_sha: str,
    head_sha: str,
    pr_paths: set[str],
    upstream_remote: str = "origin",
    verify_clean_head: bool = False,
) -> dict[str, Any]:
    """Fetch PR refs read-only into remote-tracking refs and compute fork-point merge skew."""
    if not validate_ref_name(upstream_remote) or not validate_ref_name(default_branch) or not validate_ref_name(base_ref):
        raise ReviewPrError(
            "invalid_ref",
            f"Invalid ref or remote name: {upstream_remote!r}, {default_branch!r}, {base_ref!r}",
        )

    remote_res = _run_git(git_repo, ["remote", "get-url", upstream_remote])
    if remote_res.returncode != 0 or not validate_remote_url(remote_res.stdout, repo):
        raise ReviewPrError(
            "remote_mismatch",
            f"Configured URL for remote {upstream_remote!r} does not match {repo!r}",
        )

    if verify_clean_head:
        st = _run_git(git_repo, ["status", "--porcelain"])
        if st.returncode != 0 or st.stdout.strip():
            raise ReviewPrError("dirty_worktree", "Worker worktree is not clean before object inspection")

    default_remote_ref = f"refs/remotes/{upstream_remote}/{default_branch}"
    base_remote_ref = f"refs/remotes/{upstream_remote}/pr-base/{pr_num}"
    head_remote_ref = f"refs/remotes/{upstream_remote}/pr-head/{pr_num}"

    fetch_args = [
        "fetch",
        upstream_remote,
        f"+refs/heads/{default_branch}:{default_remote_ref}",
        f"+refs/heads/{base_ref}:{base_remote_ref}",
        f"+refs/pull/{pr_num}/head:{head_remote_ref}",
    ]
    fetch_res = _run_git(git_repo, fetch_args, timeout=GIT_FETCH_TIMEOUT_SECONDS)
    if fetch_res.returncode != 0:
        raise ReviewPrError("git_fetch_failed", f"git fetch failed: {fetch_res.stderr.strip()}")

    if verify_clean_head:
        anc_head = _run_git(git_repo, ["merge-base", "--is-ancestor", "HEAD", default_remote_ref])
        if anc_head.returncode != 0:
            raise ReviewPrError(
                "unexpected_head",
                f"Worker HEAD is not an ancestor of trusted {default_remote_ref}",
            )

    cat_base = _run_git(git_repo, ["cat-file", "-e", f"{base_sha}^{{commit}}"])
    if cat_base.returncode != 0:
        _run_git(git_repo, ["fetch", upstream_remote, base_sha], timeout=GIT_FETCH_TIMEOUT_SECONDS)
        cat_base = _run_git(git_repo, ["cat-file", "-e", f"{base_sha}^{{commit}}"])
        if cat_base.returncode != 0:
            raise ReviewPrError("missing_base_sha", f"base.sha {base_sha} could not be fetched")

    anc = _run_git(git_repo, ["merge-base", "--is-ancestor", base_sha, base_remote_ref])
    if anc.returncode != 0:
        raise ReviewPrError("base_not_ancestor", f"base.sha {base_sha} is not an ancestor of {base_remote_ref}")

    head_res = _run_git(git_repo, ["rev-parse", head_remote_ref])
    head_oid = head_res.stdout.strip() if head_res.returncode == 0 else ""
    if head_oid != head_sha:
        _run_git(
            git_repo,
            ["fetch", upstream_remote, f"+refs/pull/{pr_num}/head:{head_remote_ref}"],
            timeout=GIT_FETCH_TIMEOUT_SECONDS,
        )
        head_res = _run_git(git_repo, ["rev-parse", head_remote_ref])
        head_oid = head_res.stdout.strip() if head_res.returncode == 0 else ""
        if head_oid != head_sha:
            raise ReviewPrError(
                "head_sha_mismatch",
                f"Fetched PR head {head_oid!r} does not match GitHub head.sha {head_sha!r}",
                exit_code=3,
            )

    def_res = _run_git(git_repo, ["rev-parse", default_remote_ref])
    if def_res.returncode != 0 or not def_res.stdout.strip():
        raise ReviewPrError("merge_skew_failed", f"Unable to resolve {default_remote_ref}")
    def_sha = def_res.stdout.strip()

    # Compute fork point against the pinned def_sha so skew reflects one immutable snapshot.
    mb_res = _run_git(git_repo, ["merge-base", head_sha, def_sha])
    if mb_res.returncode != 0 or not mb_res.stdout.strip():
        raise ReviewPrError(
            "merge_skew_failed",
            f"Unable to compute merge-base for {head_sha} and {def_sha}: {mb_res.stderr.strip()}",
        )
    merge_base_sha = mb_res.stdout.strip()

    count_res = _run_git(git_repo, ["rev-list", "--count", f"{merge_base_sha}..{def_sha}"])
    if count_res.returncode != 0 or not count_res.stdout.strip().isdigit():
        raise ReviewPrError("merge_skew_failed", f"git rev-list failed: {count_res.stderr.strip()}")
    commits_since_fork_point = int(count_res.stdout.strip())

    changed_res = _run_git(git_repo, ["diff", "-z", "--name-only", f"{merge_base_sha}..{def_sha}"])
    if changed_res.returncode != 0:
        raise ReviewPrError("merge_skew_failed", f"git diff default skew failed: {changed_res.stderr.strip()}")
    default_changed = [p for p in changed_res.stdout.split("\0") if p]

    pr_changed_res = _run_git(git_repo, ["diff", "-z", "--name-only", f"{merge_base_sha}..{head_sha}"])
    if pr_changed_res.returncode != 0:
        raise ReviewPrError("merge_skew_failed", f"git diff PR files failed: {pr_changed_res.stderr.strip()}")
    all_pr_paths = set(pr_paths) | {p for p in pr_changed_res.stdout.split("\0") if p}

    overlapping = sorted(all_pr_paths & set(default_changed))
    migrations = sorted(p for p in default_changed if MIGRATION_OR_SCHEMA_RE.search(p))
    return {
        "default_branch_ref": default_remote_ref,
        "default_branch_sha": def_sha,
        "merge_base_sha": merge_base_sha,
        "pr_base_ref": base_remote_ref,
        "pr_head_ref": head_remote_ref,
        "commits_since_fork_point": commits_since_fork_point,
        "commits_since_base": commits_since_fork_point,
        "default_branch_changed_files": default_changed,
        "overlapping_files": overlapping,
        "migration_or_schema_files_on_default": migrations,
    }


def _compute_comments_digest(
    existing_comments: list[dict[str, Any]],
    reviews: list[dict[str, Any]] | None = None,
) -> str:
    rows = [
        (
            str(c.get("kind") or ""),
            str(c.get("id") or ""),
            str(c.get("login") or ""),
            str(c.get("state") or ""),
            str(c.get("path") or ""),
            str(c.get("line") or ""),
            str(c.get("posted_sha") or c.get("commit_id") or ""),
            str(c.get("body") or ""),
        )
        for c in existing_comments
    ]
    for rev in reviews or []:
        if not isinstance(rev, dict):
            continue
        state = (rev.get("state") or "").upper()
        if state == "PENDING":
            continue
        rows.append(
            (
                "review_meta",
                str(rev.get("id") or ""),
                ((rev.get("user") or {}).get("login") or "").strip().lower(),
                state,
                "",
                "",
                str(rev.get("commit_id") or ""),
                str(rev.get("body") or ""),
            )
        )
    raw = json.dumps(sorted(rows), separators=(",", ":")).encode("utf-8")
    return hashlib.sha256(raw).hexdigest()[:16]


def fetch_pr_snapshot(
    repo: str,
    pr_num: int,
    viewer_login: str,
    all_user_logins: list[str],
    *,
    token: str | None = None,
    humans_only: bool = False,
    rereview: bool = False,
    comment_only: bool = False,
    batch_nonce: str | None = None,
    thread_id: str | None = None,
    claims_root: Path | None = None,
    git_repo: Path | None = None,
    upstream_remote: str = "origin",
    verify_clean_head: bool = False,
) -> dict[str, Any]:
    """Fetch canonical PR metadata, review state, comment context, diff hunks, and git merge skew."""
    clean_repo = validate_repo_slug(repo)
    resolved_token = token or resolve_gh_token(viewer_login)
    repo_meta = gh_api_json(viewer_login, f"repos/{clean_repo}", token=resolved_token)
    default_branch = repo_meta.get("default_branch") or ""
    pr_meta = gh_api_json(viewer_login, f"repos/{clean_repo}/pulls/{pr_num}", token=resolved_token)

    base_info = pr_meta.get("base") or {}
    head_info = pr_meta.get("head") or {}
    head_sha = head_info.get("sha") or ""
    base_sha = base_info.get("sha") or ""
    base_ref = base_info.get("ref") or ""
    base_full_name = ((base_info.get("repo") or {}).get("full_name") or clean_repo).lower()
    head_repo = head_info.get("repo")
    is_cross_repo = head_repo is None or (head_repo.get("full_name") or "").lower() != base_full_name

    reviews = gh_api_paginated_list(viewer_login, f"repos/{clean_repo}/pulls/{pr_num}/reviews", token=resolved_token)
    review_comments = gh_api_paginated_list(
        viewer_login, f"repos/{clean_repo}/pulls/{pr_num}/comments", token=resolved_token
    )
    issue_comments = gh_api_paginated_list(
        viewer_login, f"repos/{clean_repo}/issues/{pr_num}/comments", token=resolved_token
    )
    timeline = gh_api_paginated_list(
        viewer_login, f"repos/{clean_repo}/issues/{pr_num}/timeline", token=resolved_token
    )
    files = gh_api_paginated_list(
        viewer_login, f"repos/{clean_repo}/pulls/{pr_num}/files", token=resolved_token
    )
    check_runs = (
        gh_api_paginated_object_field(
            viewer_login,
            f"repos/{clean_repo}/commits/{head_sha}/check-runs",
            "check_runs",
            token=resolved_token,
        )
        if head_sha
        else []
    )
    commit_status = (
        gh_api_json(viewer_login, f"repos/{clean_repo}/commits/{head_sha}/status", token=resolved_token)
        if head_sha
        else {}
    )

    review_state = evaluate_review_history(
        reviews,
        timeline,
        pr_meta.get("requested_reviewers") or [],
        viewer_login,
        head_sha,
    )
    prior_issues, existing_comments = extract_comment_context(
        reviews, review_comments, issue_comments, viewer_login
    )
    comments_digest = _compute_comments_digest(existing_comments, reviews)
    diff_hunks = parse_patch_right_lines(files)
    ci_summary = summarize_ci(check_runs, commit_status)
    skip_reason = compute_skip_reason(
        pr_meta,
        default_branch,
        all_user_logins,
        review_state,
        humans_only=humans_only,
        rereview=rereview,
    )

    attempt_id = compute_attempt_id(
        review_state,
        rereview=rereview,
        batch_nonce=batch_nonce,
        thread_id=thread_id,
        comment_only=comment_only,
    )
    if skip_reason is None and claims_root is not None and head_sha:
        completed, noop_map = _read_claim_history(claims_root, clean_repo, pr_num, viewer_login, head_sha)
        if attempt_id in completed:
            skip_reason = f"already_completed_{attempt_id}"
        else:
            noop_entry = noop_map.get(attempt_id)
            if (
                isinstance(noop_entry, dict)
                and noop_entry.get("active_review_id") == review_state.get("active_verdict_id")
            ):
                skip_reason = f"already_completed_{attempt_id}"

    merge_skew = None
    if git_repo is not None and skip_reason is None and head_sha and base_sha:
        pr_paths = {f.get("filename", "") for f in files if f.get("filename")}
        merge_skew = run_git_preflight(
            git_repo,
            clean_repo,
            pr_num,
            default_branch,
            base_ref,
            base_sha,
            head_sha,
            pr_paths,
            upstream_remote=upstream_remote,
            verify_clean_head=verify_clean_head,
        )

    known_review_ids = sorted(int(r["id"]) for r in reviews if r.get("id") is not None)

    return {
        "eligible": skip_reason is None,
        "skip_reason": skip_reason,
        "attempt_id": attempt_id,
        "all_user_logins": all_user_logins,
        "known_review_ids": known_review_ids,
        "comments_digest": comments_digest,
        "pr": {
            "repo": clean_repo,
            "number": pr_num,
            "url": pr_meta.get("html_url") or f"https://github.com/{clean_repo}/pull/{pr_num}",
            "title": pr_meta.get("title") or "",
            "state": pr_meta.get("state") or "",
            "draft": bool(pr_meta.get("draft")),
            "updated_at": pr_meta.get("updated_at") or "",
            "author": (pr_meta.get("user") or {}).get("login") or "",
            "viewer_login": viewer_login,
            "default_branch": default_branch,
            "base_ref": base_ref,
            "base_sha": base_sha,
            "head_sha": head_sha,
            "is_cross_repository": is_cross_repo,
            "auto_merge": pr_meta.get("auto_merge") is not None,
            "mergeable": pr_meta.get("mergeable"),
            "mergeable_state": pr_meta.get("mergeable_state"),
        },
        "ci": ci_summary,
        "review_state": review_state,
        "prior_agent_issues": prior_issues,
        "existing_comments": existing_comments,
        "diff_hunks": diff_hunks,
        "merge_skew": merge_skew,
    }


def _iter_non_fenced_lines(lines: list[str]) -> Iterator[tuple[int, str]]:
    """Yield (1-based line number, line) entries outside fenced code blocks."""
    fence: str | None = None
    for idx, line in enumerate(lines, 1):
        stripped = line.strip()
        if fence is None and FENCE_RE.match(stripped):
            ch = stripped[0]
            k = 0
            while k < len(stripped) and stripped[k] == ch:
                k += 1
            if not (ch == "`" and "`" in stripped[k:]):
                fence = stripped[:k]
                continue
        elif fence is not None and stripped.startswith(fence):
            rest = stripped[len(fence) :]
            if not rest.strip(fence[0]).strip():
                fence = None
                continue
        if fence is None:
            yield idx, line


def _strip_fenced_and_banner(markdown: str, strip_banner: bool = True) -> str:
    lines = markdown.splitlines()
    if strip_banner and len(lines) >= 2 and lines[0].strip() == "> [!NOTE]" and BANNER_TAG in lines[1]:
        lines = lines[2:]
        while lines and not lines[0].strip():
            lines.pop(0)
    return "\n".join(line for _, line in _iter_non_fenced_lines(lines))


def _replace_inline_code(text: str, repl: str = "CODE") -> str:
    """Replace backtick spans of any backtick length while preserving newlines."""
    out: list[str] = []
    i = 0
    n_len = len(text)
    while i < n_len:
        idx = text.find("`", i)
        if idx == -1:
            out.append(text[i:])
            break
        out.append(text[i:idx])
        tick_count = 0
        while idx + tick_count < n_len and text[idx + tick_count] == "`":
            tick_count += 1
        closer = "`" * tick_count
        pos = idx + tick_count
        end_at = -1
        while pos <= n_len - tick_count:
            if text[pos : pos + tick_count] == closer and (
                pos + tick_count == n_len or text[pos + tick_count] != "`"
            ):
                end_at = pos
                break
            if text[pos] == "`":
                while pos < n_len and text[pos] == "`":
                    pos += 1
            else:
                pos += 1
        if end_at != -1 and "\n" not in text[idx + tick_count : end_at]:
            out.append(repl)
            i = end_at + tick_count
        else:
            out.append(closer)
            i = idx + tick_count
    return "".join(out)


def _split_sentences(prose_without_code: str) -> list[str]:
    # Preserve dots inside identifiers/versions/URLs that lack trailing whitespace before splitting.
    masked = re.sub(r"(?<=\S)\.(?=\S)", "__DOT__", prose_without_code)
    parts = re.split(r"(?<=[.!?])(?:\s+|$)", masked.strip())
    return [p.replace("__DOT__", ".").strip() for p in parts if p.strip()]


_URL_ENCLOSING_CLOSERS = {'"': '"', "'": "'", "`": "`", "<": ">", "[": "]", "(": ")", "{": "}"}
_STANDALONE_EMAIL_RE = re.compile(r"^[A-Za-z0-9._%+-]+@(?:[A-Za-z0-9-]+\.)+[A-Za-z]{2,}$")


def _is_ascii_scheme_char(ch: str) -> bool:
    return ("A" <= ch <= "Z") or ("a" <= ch <= "z") or ("0" <= ch <= "9") or ch in "+.-"


def _is_ascii_alpha(ch: str) -> bool:
    return ("A" <= ch <= "Z") or ("a" <= ch <= "z")


def _is_plain_hostport(candidate: str) -> bool:
    """Return True when candidate looks like host[:port] without user:password."""
    if not candidate:
        return False
    if candidate.startswith("["):
        close = candidate.find("]")
        if close < 0:
            return False
        rest = candidate[close + 1 :]
        return not rest or (rest.startswith(":") and len(rest) > 1 and rest[1:].isascii() and rest[1:].isdigit())
    host, sep, port = candidate.partition(":")
    if not host:
        return False
    return not sep or (bool(port) and port.isascii() and port.isdigit())


def _is_separate_trailing_email(
    opener: str,
    closer: str,
    before_closer: str,
    after_closer: str,
    next_delim_after_full: str,
    stopped_at_post_closer: bool,
) -> bool:
    """Return True only when closer ends a plain host[:port] URL followed by `,`/`;` and standalone email(s)."""
    if (next_delim_after_full and next_delim_after_full in "/?#") or not _is_plain_hostport(before_closer):
        return False
    if len(after_closer) < 4 or after_closer[0] not in ",;":
        return False
    tail = after_closer[1:]
    second_opener = closer if opener in {'"', "'", "`"} else opener
    if tail.startswith(second_opener):
        if not stopped_at_post_closer:
            return False
        cand = tail[1:]
        if closer in cand:
            return False
        return bool(_STANDALONE_EMAIL_RE.match(cand))
    if stopped_at_post_closer or closer in tail:
        return False
    cand = tail.rstrip(").,:;}")
    parts = [seg for seg in re.split(r"[,;]", cand) if seg]
    return bool(parts) and all(_STANDALONE_EMAIL_RE.match(seg) for seg in parts)


def _is_exempt_ssh_authority(scheme: str, userinfo: str, hostport: str) -> bool:
    """Allow standard passwordless ssh://git@github.com or ssh://git@gitlab.com URLs only."""
    if scheme.lower() != "ssh://" or userinfo.lower() != "git" or not hostport:
        return False
    host, sep, port = hostport.partition(":")
    if sep and (not port or not port.isascii() or not port.isdigit()):
        return False
    return host.lower() in {"github.com", "gitlab.com"}


def _iter_url_credential_spans(text: str) -> Iterator[tuple[int, int, str, str]]:
    """Yield (start, end, scheme_with_slashes, hostport) for every non-exempt credentialed URL."""
    n = len(text)
    search_from = 0
    min_back = 0
    while search_from < n:
        pos = text.find("://", search_from)
        if pos < 0:
            break
        raw_start = pos
        while raw_start > min_back and _is_ascii_scheme_char(text[raw_start - 1]):
            raw_start -= 1
        scheme_start = raw_start
        while scheme_start < pos and not _is_ascii_alpha(text[scheme_start]):
            scheme_start += 1
        if scheme_start == pos:
            min_back = pos + 3
            search_from = pos + 3
            continue
        opener = text[raw_start - 1] if raw_start > 0 else ""
        closer = _URL_ENCLOSING_CLOSERS.get(opener)
        auth_start = pos + 3
        auth_end = auth_start
        seen_at = False
        first_pre_at_closer: int | None = None
        stopped_at_post_closer = False
        in_ipv6 = False
        at_host_start = True
        while auth_end < n:
            ch = text[auth_end]
            if ch == "/" and auth_end > auth_start and text[auth_end - 1 : auth_end + 2] == "://":
                back = auth_end - 1
                while back > auth_start and _is_ascii_scheme_char(text[back - 1]):
                    back -= 1
                next_scheme = back
                while next_scheme < auth_end - 1 and not _is_ascii_alpha(text[next_scheme]):
                    next_scheme += 1
                if next_scheme < auth_end - 1:
                    auth_end = back - 1 if back > auth_start and text[back - 1] in ",;:|([{'\"`<=" else next_scheme
                break
            if ch in "/?#" or ch.isspace() or ch in "\x1c\x1d\x1e\x85\u2028\u2029":
                break
            if at_host_start and ch == "[":
                in_ipv6 = True
                at_host_start = False
                auth_end += 1
                continue
            if in_ipv6 and ch == "]":
                in_ipv6 = False
                auth_end += 1
                continue
            if closer is not None and ch == closer and (auth_end == auth_start or text[auth_end - 1] != "\\"):
                if not seen_at and first_pre_at_closer is None:
                    first_pre_at_closer = auth_end
                elif seen_at:
                    after_ok = (auth_end + 1 == n) or text[auth_end + 1].isspace() or text[auth_end + 1] in ",;:)]}>}"
                    if after_ok:
                        stopped_at_post_closer = True
                        break
            if ch == "@":
                seen_at = True
                in_ipv6 = False
                at_host_start = True
            else:
                at_host_start = False
            auth_end += 1
        next_delim = text[auth_end] if auth_end < n and not stopped_at_post_closer else ""
        if (
            seen_at
            and closer is not None
            and first_pre_at_closer is not None
            and _is_separate_trailing_email(
                opener,
                closer,
                text[auth_start:first_pre_at_closer],
                text[first_pre_at_closer + 1 : auth_end],
                next_delim,
                stopped_at_post_closer,
            )
        ):
            resume = auth_end + 1 if stopped_at_post_closer else auth_end
            min_back = resume
            search_from = max(pos + 3, resume)
            continue
        authority = text[auth_start:auth_end]
        if "@" in authority:
            userinfo, _, host_and_tail = authority.rpartition("@")
            ipv6_close = host_and_tail.find("]") if host_and_tail.startswith("[") else -1
            trail = len(host_and_tail)
            while trail > 0 and (
                host_and_tail[trail - 1] in ").,:;>'\"`}"
                or (host_and_tail[trail - 1] == "]" and (trail - 1) != ipv6_close)
            ):
                trail -= 1
            hostport = host_and_tail[:trail]
            span_end = auth_start + len(userinfo) + 1 + trail
            scheme = text[scheme_start : pos + 3]
            if not _is_exempt_ssh_authority(scheme, userinfo, hostport):
                yield (scheme_start, span_end, scheme, hostport)
        min_back = auth_end
        search_from = max(pos + 3, auth_end)


def _has_url_credentials(text: str) -> bool:
    return any(True for _ in _iter_url_credential_spans(text))


def _redact_url_credentials(text: str) -> str:
    out: list[str] = []
    last = 0
    for start, end, scheme, hostport in _iter_url_credential_spans(text):
        out.append(text[last:start])
        out.append(f"{scheme}[REDACTED]@{hostport}")
        last = end
    if last == 0:
        return text
    out.append(text[last:])
    return "".join(out)


def check_secrets_and_private_paths(text: str) -> list[str]:
    """Scan text for tokens, private keys, emails, and workstation paths without echoing secrets."""
    errors: list[str] = []
    for label, pattern in _SECRET_RULES:
        if pattern.search(text):
            errors.append(f"Secret or credential pattern detected: {label}")
    if _has_url_credentials(text):
        errors.append("Secret or credential pattern detected: url_credentials")
    for addr in _EMAIL_RE.findall(text):
        if not _EMAIL_OK_RE.search(addr):
            errors.append("Non-example email address detected")
            break
    for path in _HOME_PATH_RE.findall(text):
        if not _HOME_OK_RE.match(path):
            errors.append("Absolute workstation home path detected")
            break
    return errors


def _redact_sensitive_text(text: str) -> str:
    """Mask detected URL credentials, secrets, non-example emails, and private home prefixes."""
    masked = _redact_url_credentials(text)
    for _, pattern in _SECRET_RULES:
        masked = pattern.sub("[REDACTED]", masked)
    masked = _EMAIL_RE.sub(
        lambda m: m.group(0) if _EMAIL_OK_RE.search(m.group(0)) else "[REDACTED]",
        masked,
    )
    return _HOME_PATH_RE.sub(
        lambda m: m.group(0) if _HOME_OK_RE.match(m.group(0)) else "/[REDACTED]/",
        masked,
    )


def _redact_value(val: Any) -> Any:
    """Recursively mask sensitive strings inside structured error details."""
    if isinstance(val, str):
        return _redact_sensitive_text(val)
    if isinstance(val, list):
        return [_redact_value(item) for item in val]
    if isinstance(val, tuple):
        return [_redact_value(item) for item in val]
    if isinstance(val, dict):
        return {k: _redact_value(v) for k, v in val.items()}
    return val


def check_prose_and_ste(markdown: str, *, is_inline: bool = False) -> list[str]:
    """Validate ASD-STE100 and anti-AI prose rules on rendered review markdown."""
    errors: list[str] = []
    prose = _strip_fenced_and_banner(markdown, strip_banner=True)
    if not prose.strip():
        return errors

    no_code = _replace_inline_code(prose, "CODE")
    for lineno, line in enumerate(no_code.splitlines(), 1):
        for ch, name in HARD_TYPOGRAPHY.items():
            if ch in line:
                errors.append(f"Line {lineno}: forbidden {name}")
        if ";" in ENTITY_RE.sub("", line) and not line.lstrip().startswith(">"):
            errors.append(f"Line {lineno}: forbidden semicolon")
        if "!" in re.sub(r"!\[", "", line) and not line.lstrip().startswith(("!", "<!--")):
            errors.append(f"Line {lineno}: exclamation mark outside banner")
        if SLASH_PAIR_RE.search(line):
            errors.append(f"Line {lineno}: slash pair in prose")
        if AND_OR_RE.search(line):
            errors.append(f"Line {lineno}: forbidden 'and/or' pair")
        hedge = HEDGE_RE.search(line)
        if hedge:
            errors.append(f"Line {lineno}: banned hedge word {hedge.group()!r}")
        filler = FILLER_RE.search(line)
        if filler:
            errors.append(f"Line {lineno}: filler word {filler.group()!r}")

    opener = OPENERS_RE.search(no_code)
    if opener:
        errors.append(f"Banned opener {opener.group()!r}")

    for para in re.split(r"\n\s*\n", no_code.strip()):
        lines_in_para = [ln for ln in para.splitlines() if ln.strip()]
        if not lines_in_para:
            continue
        is_bullet_list = all(ln.lstrip().startswith(("- ", "* ")) for ln in lines_in_para)
        if not is_bullet_list:
            para_sentences = _split_sentences(" ".join(lines_in_para))
            if len(para_sentences) > MAX_PARAGRAPH_SENTENCES:
                errors.append(
                    f"Paragraph has {len(para_sentences)} sentences (max {MAX_PARAGRAPH_SENTENCES})"
                )

    sent_source = re.sub(
        r"(?m)^-\s+\*\*(?:Bug|Security|Suggestion)\*\*\s*\([^)]*\):\s*",
        "",
        no_code,
    )
    for sent in _split_sentences(sent_source):
        _, colon, tail = sent.partition(":")
        if colon and tail.count(",") >= 4:
            errors.append("Long inventory after a colon; convert to a Markdown list")
        if len(NEGATIVE_RE.findall(sent)) >= 3:
            errors.append("Chain of three or more negative words in one sentence")
        if VERDICT_RE.match(sent):
            errors.append("Closing verdict sentence pattern")

    if is_inline:
        stripped = re.sub(r"^\*\*(?:Bug|Security|Suggestion)\.\*\*\s*", "", no_code.strip())
        inline_sentences = _split_sentences(stripped)
        if len(inline_sentences) > MAX_INLINE_SENTENCES:
            errors.append(
                f"Inline comment has {len(inline_sentences)} sentences (max {MAX_INLINE_SENTENCES})"
            )

    return errors


def _validate_finding_parts(finding: dict[str, Any], allow_rebase_advice: bool) -> list[str]:
    errors: list[str] = []
    severity = finding.get("severity")
    if not isinstance(severity, str) or severity not in {"Bug", "Security", "Suggestion"}:
        errors.append(f"Invalid finding severity: {severity!r}")
    line = finding.get("line")
    if line is not None and (not isinstance(line, int) or isinstance(line, bool) or line <= 0):
        errors.append(f"Invalid finding line: {line!r}")
    start_line = finding.get("start_line")
    if start_line is not None:
        if not isinstance(start_line, int) or isinstance(start_line, bool) or start_line <= 0:
            errors.append(f"Invalid start_line: {start_line!r}")
        elif not isinstance(line, int) or isinstance(line, bool) or start_line >= line:
            errors.append(f"start_line ({start_line}) must be strictly less than line ({line})")
    raw_inline = finding.get("inline_eligible")
    if raw_inline is not None and not isinstance(raw_inline, bool):
        errors.append(f"Invalid inline_eligible: {raw_inline!r}")

    raw_cause = finding.get("cause")
    raw_fix = finding.get("fix")
    cause = (raw_cause or "").strip() if isinstance(raw_cause, str) else ""
    fix = (raw_fix or "").strip() if isinstance(raw_fix, str) else ""
    if not cause:
        errors.append("Finding cause cannot be empty")
    elif LINE_BREAK_RE.search(raw_cause) or "```" in raw_cause or "~~~" in raw_cause:
        errors.append("Finding cause must be single-line prose without code fences")
    if not fix:
        errors.append("Finding fix cannot be empty")
    elif LINE_BREAK_RE.search(raw_fix) or "```" in raw_fix or "~~~" in raw_fix:
        errors.append("Finding fix must be single-line prose without code fences")

    raw_path = finding.get("path")
    if raw_path is not None and not isinstance(raw_path, str):
        errors.append("Invalid finding path: must be a string or null")
    elif isinstance(raw_path, str):
        if LINE_BREAK_RE.search(raw_path) or "`" in raw_path:
            errors.append("Invalid finding path: cannot contain line breaks or backticks")
        if raw_path:
            errors.extend(check_secrets_and_private_paths(raw_path))
    errors.extend(check_secrets_and_private_paths(cause))
    errors.extend(check_secrets_and_private_paths(fix))

    if not allow_rebase_advice:
        if REBASE_RE.search(fix):
            errors.append("Fix advises rebase without --allow-rebase-advice")
        if CAUSE_REBASE_RE.search(cause):
            errors.append("Cause recommends rebase without --allow-rebase-advice")

    cause_prose = _replace_inline_code(cause, "CODE")
    for sent in _split_sentences(cause_prose):
        words = len(re.findall(r"\b[\w'-]+\b", sent))
        if words > MAX_CAUSE_WORDS:
            errors.append(f"Descriptive cause sentence has {words} words (max {MAX_CAUSE_WORDS})")

    fix_prose = _replace_inline_code(fix, "CODE")
    for sent in _split_sentences(fix_prose):
        if NON_IMPERATIVE_FIX_RE.match(sent.lstrip()):
            errors.append("Fix sentence must start with an imperative verb")
        words = len(re.findall(r"\b[\w'-]+\b", sent))
        if words > MAX_FIX_WORDS:
            errors.append(f"Imperative fix sentence has {words} words (max {MAX_FIX_WORDS})")

    code_block = finding.get("code_block")
    if code_block is not None:
        if isinstance(code_block, str):
            errors.extend(check_secrets_and_private_paths(code_block))
        elif isinstance(code_block, dict):
            if isinstance(code_block.get("lang"), str) and code_block["lang"]:
                errors.extend(check_secrets_and_private_paths(code_block["lang"]))
            if isinstance(code_block.get("code"), str) and code_block["code"]:
                errors.extend(check_secrets_and_private_paths(code_block["code"]))
        _, cb_lines, cb_err = _parse_code_block(code_block)
        if cb_err is not None:
            errors.append(cb_err)
        elif len(cb_lines) > MAX_CODE_BLOCK_LINES:
            errors.append(
                f"Finding code_block has {len(cb_lines)} lines (max {MAX_CODE_BLOCK_LINES})"
            )
    return errors


def _version_sort_key(path: Path) -> tuple[int, ...]:
    nums = [int(n) for n in re.findall(r"\d+", path.parent.parent.name)]
    return tuple(nums) if nums else (0,)


def _find_humanize_script() -> Path | None:
    override = os.environ.get("REVIEW_PRS_HUMANIZE_SCRIPT")
    if override is not None:
        return Path(override) if override.strip() else None
    cache_root = Path.home() / ".claude" / "plugins" / "cache"
    if not cache_root.is_dir():
        return None
    matches = sorted(cache_root.glob("*/human-writing/*/scripts/humanize.py"), key=_version_sort_key)
    return matches[-1] if matches else None


def run_humanize_offline(files_content: list[tuple[str, str]]) -> tuple[str, list[str]]:
    """Run installed humanize.py --json --offline and return (status, errors)."""
    script = _find_humanize_script()
    if script is None or not script.is_file():
        return "skipped_absent", []
    errors: list[str] = []
    with tempfile.TemporaryDirectory(prefix="review-prs-prose-") as tmp:
        os.chmod(tmp, 0o700)
        paths: list[str] = []
        for name, markdown in files_content:
            prose = _strip_fenced_and_banner(markdown, strip_banner=True).strip()
            if not prose:
                continue
            target = Path(tmp) / name
            target.write_text(prose + "\n", encoding="utf-8")
            paths.append(str(target))
        if not paths:
            return "passed", []
        res = _run_subprocess(
            [sys.executable, str(script), "--json", "--offline", *paths],
            env=os.environ.copy(),
        )
        if res.returncode not in {0, 1}:
            return "failed", [f"humanize.py failed with exit {res.returncode}: {res.stderr.strip()}"]
        try:
            payload = json.loads(res.stdout)
        except json.JSONDecodeError as exc:
            return "failed", [f"humanize.py printed invalid JSON: {exc}"]
        for entry in payload.get("prose", []):
            if entry.get("hard") or entry.get("warnings") or entry.get("filler"):
                errors.append(
                    f"humanize.py {Path(entry['path']).name}: "
                    f"hard={entry.get('hard')} warnings={entry.get('warnings')} "
                    f"filler={entry.get('filler')}"
                )
    return ("failed" if errors else "passed"), errors


def decide_review_action(
    *,
    n_issues: int,
    m_suggestions: int,
    p_open_prior: int,
    latest_non_commented: dict[str, Any] | None = None,
    has_undismissed_approval: bool | None = None,
    has_active_human_changes_requested: bool | None = None,
    has_active_agent_changes_requested: bool | None = None,
    has_dismissed_agent_changes_requested: bool | None = None,
    comment_only: bool = False,
) -> tuple[str | None, str]:
    """Apply the Section 0 decision matrix and return (GitHub event or None, reason)."""
    if has_undismissed_approval is None and latest_non_commented is not None:
        has_undismissed_approval = (latest_non_commented.get("state") or "").upper() == "APPROVED"
    if has_active_human_changes_requested is None and latest_non_commented is not None:
        has_active_human_changes_requested = (
            (latest_non_commented.get("state") or "").upper() == "CHANGES_REQUESTED"
            and not latest_non_commented.get("is_agent_authored")
        )
    if has_active_agent_changes_requested is None and latest_non_commented is not None:
        has_active_agent_changes_requested = (
            (latest_non_commented.get("state") or "").upper() == "CHANGES_REQUESTED"
            and bool(latest_non_commented.get("is_agent_authored"))
        )
    if has_dismissed_agent_changes_requested is None and latest_non_commented is not None:
        has_dismissed_agent_changes_requested = (
            (latest_non_commented.get("state") or "").upper() == "DISMISSED"
            and bool(latest_non_commented.get("is_agent_authored"))
        )

    total = n_issues + m_suggestions
    if comment_only:
        return ("COMMENT", "comment_only_with_findings") if total >= 1 else (None, "comment_only_zero_findings")
    if has_active_human_changes_requested:
        if total >= 1:
            return "COMMENT", "human_block_with_findings" if n_issues >= 1 else "human_block_with_suggestions"
        return None, "blocked_by_human_changes_requested"
    if n_issues >= 1:
        return "REQUEST_CHANGES", "new_issues_found"
    if has_undismissed_approval:
        if m_suggestions >= 1:
            return "COMMENT", "already_approved_with_suggestions"
        return None, "already_approved"
    if p_open_prior >= 1:
        if not has_active_agent_changes_requested and bool(has_dismissed_agent_changes_requested):
            return "REQUEST_CHANGES", "restore_dismissed_agent_block"
        if m_suggestions >= 1:
            return "COMMENT", "prior_issues_open_with_suggestions"
        return None, "prior_agent_issues_still_open"
    return "APPROVE", "clean_approve"


def _plural(count: int, singular: str, plural_word: str) -> str:
    return f"{count} {singular if count == 1 else plural_word}"


def _format_banner(model: str, viewer_login: str) -> str:
    return f"> [!NOTE]\n> \U0001f916 **{model} responding on behalf of {viewer_login}**"


def _parse_code_block(code_block: Any) -> tuple[str, list[str], str | None]:
    if code_block is None:
        return "", [], None
    if isinstance(code_block, dict):
        raw_lang = code_block.get("lang")
        if raw_lang is not None and (
            not isinstance(raw_lang, str) or bool(LINE_BREAK_RE.search(raw_lang)) or "`" in raw_lang or "~" in raw_lang
        ):
            return (
                "",
                [],
                "Invalid finding code_block.lang: must be a single-line string without fence characters",
            )
        cand_code = code_block.get("code")
        if not isinstance(cand_code, str) or not cand_code.strip():
            return "", [], "Invalid finding code_block.code: must be a non-empty string"
        lines = cand_code.rstrip("\r\n").splitlines()
        if any(FENCE_RE.match(ln.strip()) for ln in lines):
            return "", [], "Invalid finding code_block.code: must not contain fence delimiters"
        return ((raw_lang or "").strip(), lines, None)
    if isinstance(code_block, str):
        stripped = code_block.strip()
        if not stripped:
            return "", [], None
        lines = stripped.splitlines()
        first = lines[0].strip()
        if FENCE_RE.match(first):
            ch = first[0]
            k = 0
            while k < len(first) and first[k] == ch:
                k += 1
            info = first[k:].strip()
            if any(c in info for c in ("\n", "\r", "`", "~")):
                return "", [], "Invalid finding code_block: malformed opening fence"
            if len(lines) < 2:
                return "", [], "Invalid finding code_block: unclosed or trailing text after fenced block"
            last = lines[-1].strip()
            if not (last.startswith(ch * k) and not last[k:].strip(ch).strip()):
                return "", [], "Invalid finding code_block: unclosed or trailing text after fenced block"
            inner = lines[1:-1]
            if not any(ln.strip() for ln in inner):
                return "", [], "Invalid finding code_block: fenced block cannot be empty"
            if any(FENCE_RE.match(ln.strip()) or ln.strip().startswith(ch * k) for ln in inner):
                return "", [], "Invalid finding code_block: multiple or nested fenced blocks are not allowed"
            return info, inner, None
        if any(FENCE_RE.match(ln.strip()) for ln in lines):
            return "", [], "Invalid finding code_block: unexpected fence delimiter in unfenced code"
        return "", lines, None
    return "", [], "Invalid finding code_block: must be a string, {lang, code} object, or null"


def _render_code_block(code_block: Any, *, allow_suggestion: bool) -> str:
    cb_lang, cb_lines, cb_err = _parse_code_block(code_block)
    if cb_err is not None or not cb_lines:
        return ""
    eff_lang = cb_lang
    if not allow_suggestion and eff_lang and eff_lang.split()[0].lower() == "suggestion":
        eff_lang = ""
    max_ticks = max([2, *(len(m.group(0)) for ln in cb_lines for m in re.finditer(r"`+", ln))])
    fence = "`" * (max_ticks + 1)
    return f"{fence}{eff_lang}\n" + "\n".join(cb_lines) + f"\n{fence}"


def _ensure_period(text: str) -> str:
    clean = text.strip()
    if not clean:
        return ""
    return clean if clean[-1] in ".!?" else f"{clean}."


def _validate_prior_issue_accounting(
    draft: dict[str, Any],
    preflight: dict[str, Any] | None,
) -> tuple[list[str], list[str]]:
    errors: list[str] = []
    has_open_key = "still_open_prior_issue_ids" in draft
    has_resolved_key = "resolved_prior_issue_ids" in draft
    raw_open = draft.get("still_open_prior_issue_ids")
    raw_resolved = draft.get("resolved_prior_issue_ids")

    open_ids = [] if raw_open is None else raw_open
    resolved_ids = [] if raw_resolved is None else raw_resolved
    if not isinstance(open_ids, list) or not all(isinstance(x, str) and x for x in open_ids):
        errors.append("still_open_prior_issue_ids must be a list of non-empty strings")
        return [], errors
    if not isinstance(resolved_ids, list) or not all(isinstance(x, str) and x for x in resolved_ids):
        errors.append("resolved_prior_issue_ids must be a list of non-empty strings")
        return [], errors

    if len(open_ids) != len(set(open_ids)):
        errors.append("still_open_prior_issue_ids contains duplicate IDs")
    if len(resolved_ids) != len(set(resolved_ids)):
        errors.append("resolved_prior_issue_ids contains duplicate IDs")
    overlap = set(open_ids) & set(resolved_ids)
    if overlap:
        errors.append(f"Prior issue IDs cannot be both open and resolved: {sorted(overlap)}")

    if preflight is None:
        return open_ids, errors

    expected_set = {p["id"] for p in (preflight.get("prior_agent_issues") or []) if p.get("id")}
    if expected_set:
        if not has_open_key or not has_resolved_key:
            errors.append(
                "Draft must declare both still_open_prior_issue_ids and resolved_prior_issue_ids when prior issues exist"
            )
            return open_ids, errors
        accounted = set(open_ids) | set(resolved_ids)
        missing = sorted(expected_set - accounted)
        unknown = sorted(accounted - expected_set)
        if missing:
            errors.append(f"Unaccounted prior agent issue IDs: {missing}")
        if unknown:
            errors.append(f"Unknown prior agent issue IDs: {unknown}")
    elif open_ids or resolved_ids:
        errors.append("Unexpected prior issue IDs when preflight found zero prior agent issues")
    return open_ids, errors


def _render_summary_headline(
    event: str,
    decision_reason: str,
    sha7: str,
    n_issues: int,
    m_suggestions: int,
    p_open_prior: int,
    had_prior: bool,
    ci_clean: bool,
    mergeable_clean: bool,
) -> str:
    if event == "APPROVE":
        if had_prior:
            if m_suggestions == 0:
                return "**Approved.** The new commit resolves prior issues."
            return (
                f"**Approved.** The new commit resolves prior issues. "
                f"This review found {_plural(m_suggestions, 'suggestion', 'suggestions')} at `{sha7}`."
            )
        if ci_clean and mergeable_clean and m_suggestions == 0:
            return f"**Approved.** The pull request is ready to merge at `{sha7}`."
        if m_suggestions == 0:
            return f"**Approved.** This review found zero code issues at `{sha7}`."
        return (
            f"**Approved.** This review found zero issues and "
            f"{_plural(m_suggestions, 'suggestion', 'suggestions')} at `{sha7}`."
        )
    if event == "REQUEST_CHANGES":
        if decision_reason == "restore_dismissed_agent_block" and n_issues == 0:
            prior_phrase = _plural(p_open_prior, "prior issue", "prior issues")
            verb = "remains" if p_open_prior == 1 else "remain"
            if m_suggestions == 0:
                return f"**Changes requested.** {prior_phrase} {verb} unresolved at `{sha7}`."
            return (
                f"**Changes requested.** {prior_phrase} {verb} unresolved and "
                f"this review found {_plural(m_suggestions, 'suggestion', 'suggestions')} at `{sha7}`."
            )
        if m_suggestions == 0:
            return f"**Changes requested.** This review found {_plural(n_issues, 'issue', 'issues')} at `{sha7}`."
        return (
            f"**Changes requested.** This review found "
            f"{_plural(n_issues, 'issue', 'issues')} and "
            f"{_plural(m_suggestions, 'suggestion', 'suggestions')} at `{sha7}`."
        )
    if n_issues >= 1 and m_suggestions >= 1:
        return (
            f"**Reviewed.** This review found "
            f"{_plural(n_issues, 'issue', 'issues')} and "
            f"{_plural(m_suggestions, 'suggestion', 'suggestions')} at `{sha7}`."
        )
    if n_issues >= 1:
        return f"**Reviewed.** This review found {_plural(n_issues, 'issue', 'issues')} at `{sha7}`."
    return f"**Reviewed.** This review found {_plural(m_suggestions, 'suggestion', 'suggestions')} at `{sha7}`."


def _validate_preflight_shape(preflight: Any) -> None:
    if not isinstance(preflight, dict):
        raise ReviewPrError("invalid_preflight_shape", "Preflight root must be an object", exit_code=2)
    for key in ("pr", "review_state", "ci", "merge_skew", "diff_hunks"):
        if key in preflight and preflight[key] is not None and not isinstance(preflight[key], dict):
            raise ReviewPrError(
                "invalid_preflight_shape",
                f"Preflight {key} must be an object or null",
                exit_code=2,
            )
    pr_obj = preflight.get("pr")
    if isinstance(pr_obj, dict):
        for str_key in ("viewer_login", "head_sha", "mergeable_state"):
            val = pr_obj.get(str_key)
            if val is not None and not isinstance(val, str):
                raise ReviewPrError(
                    "invalid_preflight_shape",
                    f"Preflight pr.{str_key} must be a string or null",
                    exit_code=2,
                )
        if pr_obj.get("mergeable") is not None and not isinstance(pr_obj.get("mergeable"), bool):
            raise ReviewPrError(
                "invalid_preflight_shape",
                "Preflight pr.mergeable must be a boolean or null",
                exit_code=2,
            )
    ci_obj = preflight.get("ci")
    if isinstance(ci_obj, dict) and ci_obj.get("all_passed") is not None and not isinstance(ci_obj.get("all_passed"), bool):
        raise ReviewPrError(
            "invalid_preflight_shape",
            "Preflight ci.all_passed must be a boolean or null",
            exit_code=2,
        )
    rs_obj = preflight.get("review_state")
    if isinstance(rs_obj, dict):
        for bool_key in (
            "has_undismissed_approval",
            "has_active_human_changes_requested",
            "has_active_agent_changes_requested",
            "has_dismissed_agent_changes_requested",
            "had_prior_agent_issues",
            "has_pending_review",
            "already_reviewed_on_head",
            "direct_requested",
            "fresh_direct_rerequest",
        ):
            val = rs_obj.get(bool_key)
            if val is not None and not isinstance(val, bool):
                raise ReviewPrError(
                    "invalid_preflight_shape",
                    f"Preflight review_state.{bool_key} must be a boolean or null",
                    exit_code=2,
                )
        latest = rs_obj.get("latest_non_commented_review")
        if latest is not None:
            if not isinstance(latest, dict):
                raise ReviewPrError(
                    "invalid_preflight_shape",
                    "Preflight review_state.latest_non_commented_review must be an object or null",
                    exit_code=2,
                )
            if latest.get("state") is not None and not isinstance(latest.get("state"), str):
                raise ReviewPrError(
                    "invalid_preflight_shape",
                    "Preflight latest_non_commented_review.state must be a string or null",
                    exit_code=2,
                )
            if latest.get("is_agent_authored") is not None and not isinstance(latest.get("is_agent_authored"), bool):
                raise ReviewPrError(
                    "invalid_preflight_shape",
                    "Preflight latest_non_commented_review.is_agent_authored must be a boolean or null",
                    exit_code=2,
                )
    ms_obj = preflight.get("merge_skew")
    if isinstance(ms_obj, dict):
        def_sha = ms_obj.get("default_branch_sha")
        if def_sha is not None and not isinstance(def_sha, str):
            raise ReviewPrError(
                "invalid_preflight_shape",
                "Preflight merge_skew.default_branch_sha must be a string or null",
                exit_code=2,
            )
    raw_digest = preflight.get("comments_digest")
    if raw_digest is not None and not isinstance(raw_digest, str):
        raise ReviewPrError(
            "invalid_preflight_shape",
            "Preflight comments_digest must be a string or null",
            exit_code=2,
        )
    prior_list = preflight.get("prior_agent_issues")
    if prior_list is not None and (
        not isinstance(prior_list, list)
        or not all(isinstance(x, dict) and (x.get("id") is None or isinstance(x.get("id"), str)) for x in prior_list)
    ):
        raise ReviewPrError(
            "invalid_preflight_shape",
            "Preflight prior_agent_issues must be a list of objects",
            exit_code=2,
        )
    diff_hunks = preflight.get("diff_hunks")
    if isinstance(diff_hunks, dict):
        for k, v in diff_hunks.items():
            if not isinstance(k, str) or not isinstance(v, dict):
                raise ReviewPrError(
                    "invalid_preflight_shape",
                    "Preflight diff_hunks entries must be objects",
                    exit_code=2,
                )
            right_hunks = v.get("right_hunks")
            if right_hunks is not None and (
                not isinstance(right_hunks, list)
                or not all(
                    isinstance(h, dict)
                    and isinstance(h.get("start"), int)
                    and not isinstance(h.get("start"), bool)
                    and isinstance(h.get("end"), int)
                    and not isinstance(h.get("end"), bool)
                    for h in right_hunks
                )
            ):
                raise ReviewPrError(
                    "invalid_preflight_shape",
                    "Preflight diff_hunks right_hunks entries must be {start, end} integer objects",
                    exit_code=2,
                )


def validate_and_render_draft(
    draft: dict[str, Any],
    *,
    preflight: dict[str, Any] | None = None,
    git_repo: Path | None = None,
    comment_only: bool = False,
    allow_rebase_advice: bool = False,
    force_fold_inline: bool = False,
) -> dict[str, Any]:
    """Validate findings against Section 0/8, hunk placement, caps, secrets, and STE rules."""
    if not isinstance(draft, dict):
        raise ReviewPrError("invalid_draft_shape", "Draft root must be an object", exit_code=2)
    if preflight is not None:
        _validate_preflight_shape(preflight)
    errors: list[str] = []
    if "custom_body" in draft or "custom_comments" in draft:
        errors.append("custom_body and custom_comments overrides are unsupported")

    raw_model = draft.get("model")
    raw_viewer = draft.get("viewer_login")
    model = raw_model.strip() if isinstance(raw_model, str) else ""
    viewer_login = raw_viewer.strip() if isinstance(raw_viewer, str) else ""
    head_sha = (draft.get("head_sha") or "").strip() if isinstance(draft.get("head_sha"), str) else ""

    if (
        not model
        or "<" in model
        or ">" in model
        or (isinstance(raw_model, str) and bool(LINE_BREAK_RE.search(raw_model)))
    ):
        errors.append("Draft model must be a concrete resolved model identifier")
    if (
        not viewer_login
        or "<" in viewer_login
        or ">" in viewer_login
        or (
            isinstance(raw_viewer, str)
            and (bool(LINE_BREAK_RE.search(raw_viewer)) or any(ch.isspace() for ch in viewer_login))
        )
    ):
        errors.append("Draft viewer_login must be a concrete GitHub login")
    if not head_sha:
        errors.append("Draft head_sha is required")
    elif not HEX_SHA_RE.match(head_sha):
        errors.append("Draft head_sha must be a hexadecimal commit SHA")

    if model:
        errors.extend(check_secrets_and_private_paths(model))
    if viewer_login:
        errors.extend(check_secrets_and_private_paths(viewer_login))
    if head_sha:
        errors.extend(check_secrets_and_private_paths(head_sha))
    raw_digest = draft.get("inspected_comments_digest")
    if raw_digest is not None and not isinstance(raw_digest, str):
        errors.append("Draft inspected_comments_digest must be a string")
    elif isinstance(raw_digest, str) and raw_digest:
        errors.extend(check_secrets_and_private_paths(raw_digest))

    raw_def_sha = draft.get("inspected_default_sha")
    if raw_def_sha is not None and not isinstance(raw_def_sha, str):
        errors.append("Draft inspected_default_sha must be a string")
    elif isinstance(raw_def_sha, str) and raw_def_sha:
        errors.extend(check_secrets_and_private_paths(raw_def_sha))
        if not HEX_SHA_RE.match(raw_def_sha.strip()):
            errors.append("Draft inspected_default_sha must be a hexadecimal commit SHA")

    if preflight is not None:
        pf_pr = preflight.get("pr") or {}
        if pf_pr.get("viewer_login") and viewer_login.lower() != pf_pr["viewer_login"].lower():
            errors.append(
                f"Draft viewer_login {viewer_login!r} mismatches preflight viewer {pf_pr['viewer_login']!r}"
            )
        if pf_pr.get("head_sha") and head_sha and head_sha != pf_pr["head_sha"]:
            errors.append(f"Draft head_sha {head_sha!r} mismatches preflight {pf_pr['head_sha']!r}")
        if isinstance(raw_digest, str) and raw_digest != preflight.get("comments_digest"):
            errors.append(
                f"Existing PR comments changed since inspection (expected {raw_digest!r}, got {preflight.get('comments_digest')!r})"
            )
        pf_def_sha = (preflight.get("merge_skew") or {}).get("default_branch_sha") or ""
        if isinstance(raw_def_sha, str) and raw_def_sha and pf_def_sha and raw_def_sha != pf_def_sha:
            errors.append(
                f"Default branch SHA changed since inspection (expected {raw_def_sha!r}, got {pf_def_sha!r})"
            )

    findings = draft.get("findings")
    if findings is None:
        findings = []
    if not isinstance(findings, list) or not all(isinstance(f, dict) for f in findings):
        raise ReviewPrError("invalid_draft_shape", "findings must be a list of objects", exit_code=2)

    open_prior_ids, prior_errors = _validate_prior_issue_accounting(draft, preflight)
    errors.extend(prior_errors)

    for finding in findings:
        errors.extend(_validate_finding_parts(finding, allow_rebase_advice))

    n_issues = sum(
        1
        for f in findings
        if isinstance(f.get("severity"), str) and f.get("severity") in {"Bug", "Security"}
    )
    m_suggestions = sum(1 for f in findings if f.get("severity") == "Suggestion")

    # Fail closed before rendering, git object checks, or prose checks if findings/header/secrets already failed.
    if errors:
        redacted_errors = [_redact_sensitive_text(e) for e in errors]
        has_secret_hit = any("Secret" in e or "email" in e or "workstation" in e for e in redacted_errors)
        return {
            "valid": False,
            "errors": redacted_errors,
            "humanize_status": "skipped_secrets" if has_secret_hit else "skipped_invalid",
            "action": "invalid",
            "reason": "validation_failed",
            "event": None,
            "counts": {
                "issues": n_issues,
                "suggestions": m_suggestions,
                "open_prior": len(open_prior_ids),
            },
            "payload": None,
        }

    review_state = (preflight or {}).get("review_state") or {}
    event, decision_reason = decide_review_action(
        n_issues=n_issues,
        m_suggestions=m_suggestions,
        p_open_prior=len(open_prior_ids),
        latest_non_commented=review_state.get("latest_non_commented_review"),
        has_undismissed_approval=review_state.get("has_undismissed_approval"),
        has_active_human_changes_requested=review_state.get("has_active_human_changes_requested"),
        has_active_agent_changes_requested=review_state.get("has_active_agent_changes_requested"),
        has_dismissed_agent_changes_requested=review_state.get("has_dismissed_agent_changes_requested"),
        comment_only=comment_only,
    )

    if event is None:
        return {
            "valid": True,
            "errors": [],
            "humanize_status": "skipped_noop",
            "action": "noop",
            "reason": decision_reason,
            "event": None,
            "counts": {
                "issues": n_issues,
                "suggestions": m_suggestions,
                "open_prior": len(open_prior_ids),
            },
            "payload": None,
        }

    has_hunk_map = preflight is not None and "diff_hunks" in preflight
    diff_hunks = (preflight or {}).get("diff_hunks") or {}
    if git_repo is not None and head_sha:
        checked_paths: set[str] = set()
        for f in findings:
            path = f.get("path")
            if not path or not isinstance(path, str) or path in checked_paths:
                continue
            checked_paths.add(path)
            if (diff_hunks.get(path) or {}).get("status") == "removed":
                continue
            res = _run_git(git_repo, ["cat-file", "-e", f"{head_sha}:{path}"])
            if res.returncode != 0:
                errors.append(
                    f"Cited file path does not exist at head {head_sha[:7]}: {_redact_sensitive_text(path)}"
                )

    severity_rank = {"Security": 0, "Bug": 1, "Suggestion": 2}
    indexed = sorted(
        enumerate(findings),
        key=lambda item: (
            severity_rank.get(item[1].get("severity"), 9)
            if isinstance(item[1].get("severity"), str)
            else 9,
            item[0],
        ),
    )
    inline_items: list[dict[str, Any]] = []
    summary_items: list[tuple[dict[str, Any], str]] = []
    placements: list[dict[str, Any]] = []

    for orig_idx, finding in indexed:
        path = finding.get("path")
        line = finding.get("line")
        start_line = finding.get("start_line")
        wants_inline = (finding.get("inline_eligible") is not False) and not force_fold_inline

        if not wants_inline:
            reason = "folded_for_retry" if force_fold_inline else "marked_summary"
            summary_items.append((finding, reason))
            placements.append({"index": orig_idx, "placement": "summary", "reason": reason})
            continue

        if has_hunk_map:
            ok, reason = is_valid_right_anchor(diff_hunks, path, line, start_line)
        elif not path or not isinstance(line, int) or isinstance(line, bool) or line <= 0:
            ok, reason = False, "missing_path_or_line"
        elif start_line is not None and (
            not isinstance(start_line, int) or isinstance(start_line, bool) or start_line <= 0 or start_line >= line
        ):
            ok, reason = False, "invalid_start_line"
        else:
            ok, reason = True, "ok"

        if ok and len(inline_items) < MAX_INLINE_COMMENTS:
            inline_items.append(finding)
            placements.append({"index": orig_idx, "placement": "inline", "reason": "ok"})
        else:
            fold_reason = "cap_overflow" if ok else reason
            summary_items.append((finding, fold_reason))
            placements.append({"index": orig_idx, "placement": "summary", "reason": fold_reason})

    banner = _format_banner(model, viewer_login)
    sha7 = head_sha[:7]
    api_comments: list[dict[str, Any]] = []
    for f in inline_items:
        cause_text = _ensure_period(f.get("cause", ""))
        fix_text = _ensure_period(f.get("fix", ""))
        body_parts = [banner, "", f"**{f['severity']}.** {cause_text} {fix_text}".strip()]
        rendered_block = _render_code_block(f.get("code_block"), allow_suggestion=True)
        if rendered_block:
            body_parts.extend(["", rendered_block])
        comment_obj: dict[str, Any] = {
            "path": f["path"],
            "line": int(f["line"]),
            "side": "RIGHT",
            "body": "\n".join(body_parts),
        }
        if f.get("start_line") is not None:
            comment_obj["start_line"] = int(f["start_line"])
            comment_obj["start_side"] = "RIGHT"
        api_comments.append(comment_obj)

    ci_clean = bool(((preflight or {}).get("ci") or {}).get("all_passed"))
    pf_pr = (preflight or {}).get("pr") or {}
    mergeable_clean = pf_pr.get("mergeable") is True and pf_pr.get("mergeable_state") == "clean"
    had_prior = bool(review_state.get("had_prior_agent_issues")) or bool(
        (preflight or {}).get("prior_agent_issues")
    )
    headline = _render_summary_headline(
        event,
        decision_reason,
        sha7,
        n_issues,
        m_suggestions,
        len(open_prior_ids),
        had_prior,
        ci_clean,
        mergeable_clean,
    )

    summary_lines = [banner, "", headline]
    if summary_items:
        summary_lines.append("")
        for f, _ in summary_items:
            path = f.get("path")
            line = f.get("line")
            loc = f"{path}:{line}" if path and line else (path or "cross-file")
            cause_text = _ensure_period(f.get("cause", ""))
            fix_text = _ensure_period(f.get("fix", ""))
            summary_lines.append(f"- **{f['severity']}** (`{loc}`): {cause_text} {fix_text}".strip())
            folded_block = _render_code_block(f.get("code_block"), allow_suggestion=False)
            if folded_block:
                for blk_ln in folded_block.splitlines():
                    summary_lines.append(f"  {blk_ln}" if blk_ln else "")
    summary_body = "\n".join(summary_lines)

    prose_targets: list[tuple[str, str]] = [("summary.md", summary_body)]
    secret_errors: list[str] = []
    if not summary_body.startswith(banner):
        errors.append("Top-level review body must start with exact attribution banner")
    secret_errors.extend(f"summary: {msg}" for msg in check_secrets_and_private_paths(summary_body))
    errors.extend(f"summary: {msg}" for msg in check_prose_and_ste(summary_body, is_inline=False))

    for idx, comment_obj in enumerate(api_comments):
        c_body = comment_obj.get("body") or ""
        if not c_body.startswith(banner):
            errors.append(f"inline-{idx}: comment must start with exact attribution banner")
        if has_hunk_map:
            ok, reason = is_valid_right_anchor(
                diff_hunks, comment_obj.get("path"), comment_obj.get("line"), comment_obj.get("start_line")
            )
            if not ok:
                errors.append(f"inline-{idx}: invalid RIGHT anchor ({reason})")
        secret_errors.extend(f"inline-{idx}: {msg}" for msg in check_secrets_and_private_paths(c_body))
        errors.extend(f"inline-{idx}: {msg}" for msg in check_prose_and_ste(c_body, is_inline=True))
        prose_targets.append((f"inline-{idx}.md", c_body))

    errors.extend(secret_errors)
    if secret_errors:
        humanize_status = "skipped_secrets"
    else:
        humanize_status, hum_errors = run_humanize_offline(prose_targets)
        errors.extend(hum_errors)

    redacted_errors = [_redact_sensitive_text(e) for e in errors]
    valid = len(redacted_errors) == 0
    payload: dict[str, Any] | None = None
    if valid:
        payload = {
            "commit_id": head_sha,
            "event": event,
            "body": summary_body,
        }
        if api_comments:
            payload["comments"] = api_comments

    return {
        "valid": valid,
        "errors": redacted_errors,
        "humanize_status": humanize_status,
        "action": "post",
        "reason": decision_reason,
        "event": event,
        "counts": {
            "issues": n_issues,
            "suggestions": m_suggestions,
            "open_prior": len(open_prior_ids),
            "inline": len(api_comments),
            "folded": len(findings) - len(api_comments),
        },
        "placements": placements,
        "payload": payload,
    }


def _claim_dir_path(claims_root: Path, repo: str, pr_num: int, viewer_login: str, head_sha: str) -> Path:
    key = f"{slugify(repo)}-{pr_num}-{slugify(viewer_login)}-{head_sha}"
    return claims_root / key


@contextmanager
def _claim_mutex(claims_root: Path, key: str) -> Iterator[None]:
    """Acquire an inode-verified POSIX advisory lock for a claim directory key."""
    if claims_root.is_symlink():
        raise ReviewPrError("invalid_claim_dir", "Claims root cannot be a symlink", exit_code=1)
    os.makedirs(claims_root, mode=0o700, exist_ok=True)
    lock_path = claims_root / f".{key}.lock"
    while True:
        try:
            fd = os.open(lock_path, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
        except OSError as exc:
            if exc.errno in (errno.ELOOP, errno.EMLINK) or lock_path.is_symlink():
                raise ReviewPrError("invalid_claim_dir", "Claim lock file cannot be a symlink", exit_code=1) from exc
            if exc.errno == errno.ENXIO:
                raise ReviewPrError("invalid_claim_dir", "Claim lock file is not a regular file", exit_code=1) from exc
            raise
        try:
            st_fd = os.fstat(fd)
            if not stat.S_ISREG(st_fd.st_mode):
                raise ReviewPrError("invalid_claim_dir", "Claim lock file is not a regular file", exit_code=1)
            fcntl.flock(fd, fcntl.LOCK_EX)
            try:
                st_path = os.lstat(lock_path)
                if st_path.st_ino == st_fd.st_ino and st_path.st_dev == st_fd.st_dev:
                    break
            except FileNotFoundError:
                pass
            fcntl.flock(fd, fcntl.LOCK_UN)
        except BaseException:
            os.close(fd)
            raise
        os.close(fd)
    try:
        yield
    finally:
        try:
            fcntl.flock(fd, fcntl.LOCK_UN)
        finally:
            os.close(fd)


def _safe_finite_float(val: Any) -> float | None:
    if val is None or isinstance(val, bool) or not isinstance(val, (int, float, str)):
        return None
    try:
        num = float(val)
    except (ValueError, TypeError):
        return None
    return num if math.isfinite(num) and num >= 0 else None


def _normalize_completed_attempts(raw: Any) -> list[str]:
    if not isinstance(raw, list):
        return []
    return [x for x in raw if isinstance(x, str) and x]


def _bodies_match(a: str, b: str) -> bool:
    return a.replace("\r\n", "\n").strip() == b.replace("\r\n", "\n").strip()


def _read_owner_data(claim_dir: Path) -> dict[str, Any]:
    if claim_dir.is_symlink():
        return {}
    dir_fd = -1
    file_fd = -1
    try:
        dir_fd = os.open(claim_dir, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_NONBLOCK)
        if not stat.S_ISDIR(os.fstat(dir_fd).st_mode):
            return {}
        owner_st = os.stat("owner.json", dir_fd=dir_fd, follow_symlinks=False)
        if not stat.S_ISREG(owner_st.st_mode):
            return {}
        file_fd = os.open("owner.json", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=dir_fd)
        if not stat.S_ISREG(os.fstat(file_fd).st_mode):
            return {}
        chunks: list[bytes] = []
        while True:
            chunk = os.read(file_fd, 65536)
            if not chunk:
                break
            chunks.append(chunk)
        data = json.loads(b"".join(chunks).decode("utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError):
        return {}
    finally:
        if file_fd >= 0:
            os.close(file_fd)
        if dir_fd >= 0:
            os.close(dir_fd)
    if not isinstance(data, dict):
        return {}
    out: dict[str, Any] = {
        "attempt_token": data["attempt_token"] if isinstance(data.get("attempt_token"), str) else "",
        "attempt_id": data["attempt_id"] if isinstance(data.get("attempt_id"), str) else "",
        "thread_id": data["thread_id"] if isinstance(data.get("thread_id"), str) else "",
        "state": data["state"] if isinstance(data.get("state"), str) else "",
        "completed_attempts": _normalize_completed_attempts(data.get("completed_attempts")),
        "noop_attempts": _normalize_noop_attempts(data.get("noop_attempts")),
        "expected_body": data["expected_body"] if isinstance(data.get("expected_body"), str) else "",
        "expected_event": data["expected_event"] if isinstance(data.get("expected_event"), str) else "",
        "landed": bool(data["landed"]) if isinstance(data.get("landed"), bool) else False,
    }
    created = _safe_finite_float(data.get("created_at"))
    if created is not None:
        out["created_at"] = created
    if isinstance(data.get("known_review_ids"), list):
        out["known_review_ids"] = sorted(_safe_int_set(data["known_review_ids"]))
    return out


def _write_owner_data(claim_dir: Path, data: dict[str, Any]) -> None:
    if claim_dir.is_symlink():
        raise ReviewPrError("invalid_claim_dir", "Claim path is not a regular directory", exit_code=1)
    encoded = json.dumps(data, indent=2).encode("utf-8")
    dir_fd = -1
    tmp_fd = -1
    try:
        try:
            dir_fd = os.open(claim_dir, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_NONBLOCK)
        except OSError as exc:
            if exc.errno in (errno.ELOOP, errno.EMLINK, errno.ENOTDIR, errno.ENXIO):
                raise ReviewPrError("invalid_claim_dir", "Claim path is not a regular directory", exit_code=1) from exc
            raise
        if not stat.S_ISDIR(os.fstat(dir_fd).st_mode):
            raise ReviewPrError("invalid_claim_dir", "Claim path is not a regular directory", exit_code=1)
        try:
            owner_st = os.stat("owner.json", dir_fd=dir_fd, follow_symlinks=False)
            if not stat.S_ISREG(owner_st.st_mode):
                raise ReviewPrError("invalid_claim_dir", "Claim metadata file is not a regular file", exit_code=1)
        except FileNotFoundError:
            pass
        try:
            tmp_fd = os.open(
                "owner.json.tmp",
                os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW | os.O_NONBLOCK,
                0o600,
                dir_fd=dir_fd,
            )
        except OSError as exc:
            if exc.errno in (errno.ELOOP, errno.EMLINK):
                raise ReviewPrError("invalid_claim_dir", "Claim temp file cannot be a symlink", exit_code=1) from exc
            if exc.errno == errno.ENXIO:
                raise ReviewPrError("invalid_claim_dir", "Claim temp file is not a regular file", exit_code=1) from exc
            raise
        if not stat.S_ISREG(os.fstat(tmp_fd).st_mode):
            raise ReviewPrError("invalid_claim_dir", "Claim temp file is not a regular file", exit_code=1)
        view = memoryview(encoded)
        written = 0
        while written < len(view):
            written += os.write(tmp_fd, view[written:])
        os.close(tmp_fd)
        tmp_fd = -1
        os.replace("owner.json.tmp", "owner.json", src_dir_fd=dir_fd, dst_dir_fd=dir_fd)
    finally:
        if tmp_fd >= 0:
            os.close(tmp_fd)
        if dir_fd >= 0:
            os.close(dir_fd)


def _normalize_noop_attempts(raw: Any) -> dict[str, dict[str, Any]]:
    if not isinstance(raw, dict):
        return {}
    out: dict[str, dict[str, Any]] = {}
    for k, v in raw.items():
        if isinstance(k, str) and isinstance(v, dict):
            out[k] = dict(v)
    return out


def _noop_entry_still_valid(noop_entry: Any, review_state: dict[str, Any]) -> bool:
    if not isinstance(noop_entry, dict):
        return False
    if noop_entry.get("active_review_id") != review_state.get("active_verdict_id"):
        return False
    reason = noop_entry.get("reason")
    if reason == "blocked_by_human_changes_requested":
        return bool(review_state.get("has_active_human_changes_requested"))
    if reason == "already_approved":
        return bool(review_state.get("has_undismissed_approval"))
    if reason == "prior_agent_issues_still_open":
        return bool(
            review_state.get("has_active_agent_changes_requested")
            or review_state.get("has_active_human_changes_requested")
        )
    return True


def _read_claim_history(
    claims_root: Path, repo: str, pr_num: int, viewer_login: str, head_sha: str
) -> tuple[list[str], dict[str, dict[str, Any]]]:
    claim_dir = _claim_dir_path(claims_root, repo, pr_num, viewer_login, head_sha)
    if claim_dir.is_symlink() or not claim_dir.is_dir():
        return [], {}
    owner_data = _read_owner_data(claim_dir)
    completed = _normalize_completed_attempts(owner_data.get("completed_attempts"))
    noop_map = _normalize_noop_attempts(owner_data.get("noop_attempts"))
    return completed, noop_map


def _has_claim_metadata(claim_dir: Path) -> bool:
    """Check via no-follow directory fd whether owner metadata exists as a regular file."""
    if claim_dir.is_symlink():
        return False
    dir_fd = -1
    try:
        dir_fd = os.open(claim_dir, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_NONBLOCK)
        if not stat.S_ISDIR(os.fstat(dir_fd).st_mode):
            return False
        for name in ("owner.json", "owner.json.tmp"):
            try:
                st = os.stat(name, dir_fd=dir_fd, follow_symlinks=False)
                if stat.S_ISREG(st.st_mode):
                    return True
            except OSError:
                continue
        return False
    except OSError:
        return False
    finally:
        if dir_fd >= 0:
            os.close(dir_fd)


def _remove_claim_dir(claim_dir: Path) -> bool:
    """Safely remove a canonical claim dir without following symlinks on dir or entries."""
    if claim_dir.is_symlink():
        return False
    dir_fd = -1
    try:
        dir_fd = os.open(claim_dir, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_NONBLOCK)
        if not stat.S_ISDIR(os.fstat(dir_fd).st_mode):
            return False
        names = os.listdir(dir_fd)
        for name in names:
            if name not in {"owner.json", "owner.json.tmp"}:
                return False
            st = os.stat(name, dir_fd=dir_fd, follow_symlinks=False)
            if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
                return False
        for name in names:
            try:
                os.unlink(name, dir_fd=dir_fd)
            except FileNotFoundError:
                pass
        os.close(dir_fd)
        dir_fd = -1
        os.rmdir(claim_dir)
        return True
    except OSError:
        return not os.path.lexists(claim_dir)
    finally:
        if dir_fd >= 0:
            os.close(dir_fd)


def _prune_old_claims(claims_root: Path, active_name: str, now: float) -> None:
    if claims_root.is_symlink():
        return
    try:
        entries = list(claims_root.iterdir())
    except OSError:
        return
    candidates: set[str] = set()
    for entry in entries:
        if entry.is_symlink():
            continue
        if entry.name.startswith(".") and entry.name.endswith(".lock"):
            key_name = entry.name[1:-5]
            if key_name and key_name != active_name and CLAIM_KEY_RE.match(key_name) and entry.is_file():
                candidates.add(key_name)
        elif entry.is_dir() and entry.name != active_name and CLAIM_KEY_RE.match(entry.name):
            candidates.add(entry.name)

    for cand_key in sorted(candidates):
        cand_dir = claims_root / cand_key
        lock_path = claims_root / f".{cand_key}.lock"
        if cand_dir.is_symlink() or lock_path.is_symlink():
            continue
        try:
            dir_st = os.lstat(cand_dir) if os.path.lexists(cand_dir) else None
            if dir_st is not None and not stat.S_ISDIR(dir_st.st_mode):
                continue
            lock_st = os.lstat(lock_path) if os.path.lexists(lock_path) else None
            if lock_st is not None and not stat.S_ISREG(lock_st.st_mode):
                continue
            dir_old = dir_st is not None and (now - dir_st.st_mtime > CLAIM_GC_AGE_SECONDS)
            lock_old = lock_st is not None and (now - lock_st.st_mtime > CLAIM_GC_AGE_SECONDS)
            if not (dir_old or (dir_st is None and lock_old)):
                continue
        except OSError:
            continue

        fd = -1
        try:
            fd = os.open(lock_path, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
            st_fd = os.fstat(fd)
            if not stat.S_ISREG(st_fd.st_mode):
                continue
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            try:
                try:
                    st_path = os.lstat(lock_path)
                except FileNotFoundError:
                    continue
                if st_path.st_ino != st_fd.st_ino or st_path.st_dev != st_fd.st_dev:
                    continue
                removed_dir = False
                if cand_dir.is_symlink():
                    continue
                if os.path.lexists(cand_dir):
                    st_cand = os.lstat(cand_dir)
                    if not stat.S_ISDIR(st_cand.st_mode) or (now - st_cand.st_mtime <= CLAIM_GC_AGE_SECONDS):
                        continue
                    if not _has_claim_metadata(cand_dir):
                        continue
                    owner = _read_owner_data(cand_dir)
                    created_ts = owner.get("created_at")
                    owner_old = True if created_ts is None else (now - created_ts) > CLAIM_GC_AGE_SECONDS
                    if owner_old:
                        removed_dir = _remove_claim_dir(cand_dir)
                if not os.path.lexists(cand_dir) and (removed_dir or (now - st_fd.st_mtime > CLAIM_GC_AGE_SECONDS)):
                    lock_path.unlink(missing_ok=True)
            finally:
                fcntl.flock(fd, fcntl.LOCK_UN)
        except OSError:
            continue
        finally:
            if fd >= 0:
                os.close(fd)


def _matching_live_review_for_attempt(
    reviews: list[dict[str, Any]],
    viewer_login: str,
    head_sha: str,
    attempt_id: str,
    *,
    owner_data: dict[str, Any] | None = None,
    owner_created_at: float | None = None,
    rerequest_created_at: str | None = None,
) -> bool:
    viewer_lower = viewer_login.strip().lower()
    base_attempt = attempt_id.split(":", 1)[0]
    owner_state = (owner_data or {}).get("state") or ""
    owner_attempt_id = (owner_data or {}).get("attempt_id") or ""
    stale_same_attempt = owner_state in {"in_flight", "uncertain"} and owner_attempt_id == attempt_id
    expected_body = (
        (owner_data or {}).get("expected_body") or ""
        if stale_same_attempt and isinstance((owner_data or {}).get("expected_body"), str)
        else ""
    )
    raw_known = (owner_data or {}).get("known_review_ids")
    known_ids = _safe_int_set(raw_known) if isinstance(raw_known, list) else None
    req_dt = parse_iso_dt(rerequest_created_at)

    for rev in reviews:
        if ((rev.get("user") or {}).get("login") or "").strip().lower() != viewer_lower:
            continue
        if rev.get("commit_id") != head_sha:
            continue
        if not counts_as_agent_or_formal_review(rev):
            continue
        rev_body = rev.get("body") or ""
        if base_attempt == "initial":
            if expected_body:
                if BANNER_TAG in rev_body and _bodies_match(rev_body, expected_body):
                    return True
                continue
            return True
        rev_id = _safe_int(rev.get("id"))
        sub_dt = parse_iso_dt(rev.get("submitted_at"))
        if base_attempt == "rereview":
            if not stale_same_attempt:
                continue
            if BANNER_TAG not in rev_body:
                continue
            if expected_body and not _bodies_match(rev_body, expected_body):
                continue
            if rev_id is not None and known_ids is not None:
                if rev_id not in known_ids:
                    return True
            elif (
                sub_dt is not None
                and owner_created_at is not None
                and sub_dt.timestamp() >= owner_created_at - RECONCILE_CLOCK_SKEW_SECONDS
            ):
                return True
            continue
        if base_attempt == "req":
            if req_dt is not None and sub_dt is not None and sub_dt > req_dt:
                return True
            if (
                stale_same_attempt
                and BANNER_TAG in rev_body
                and (not expected_body or _bodies_match(rev_body, expected_body))
                and rev_id is not None
                and known_ids is not None
                and rev_id not in known_ids
            ):
                return True
    return False


def acquire_claim(
    claims_root: Path,
    repo: str,
    pr_num: int,
    viewer_login: str,
    head_sha: str,
    attempt_id: str,
    *,
    token: str | None = None,
    thread_id: str | None = None,
    rerequest_created_at: str | None = None,
    known_review_ids: list[int] | set[int] | None = None,
) -> tuple[bool, Path, str, str | None]:
    """Acquire canonical per-head claim dir; check network outside flock and serialize on head."""
    os.makedirs(claims_root, mode=0o700, exist_ok=True)
    claim_dir = _claim_dir_path(claims_root, repo, pr_num, viewer_login, head_sha)
    key = claim_dir.name
    attempt_token = str(uuid.uuid4())
    clean_repo = validate_repo_slug(repo)
    now = time.time()
    initial_known_ids = sorted(_safe_int_set(known_review_ids))

    with _claim_mutex(claims_root, key):
        _prune_old_claims(claims_root, key, now)
        if os.path.lexists(claim_dir) and (claim_dir.is_symlink() or not claim_dir.is_dir()):
            raise ReviewPrError("invalid_claim_dir", "Claim path is not a regular directory", exit_code=1)
        dir_exists = claim_dir.is_dir()
        if not dir_exists:
            os.mkdir(claim_dir, 0o700)
            _write_owner_data(
                claim_dir,
                {
                    "attempt_token": attempt_token,
                    "attempt_id": attempt_id,
                    "thread_id": thread_id or os.environ.get("T3CODE_THREAD_ID") or "",
                    "created_at": now,
                    "state": "in_flight",
                    "known_review_ids": initial_known_ids,
                    "completed_attempts": [],
                    "noop_attempts": {},
                },
            )
            return True, claim_dir, attempt_token, None

        snap_owner = _read_owner_data(claim_dir)
        snap_token = snap_owner.get("attempt_token") or ""
        snap_state = snap_owner.get("state") or ""
        try:
            snap_created = (
                snap_owner["created_at"] if "created_at" in snap_owner else os.lstat(claim_dir).st_mtime
            )
        except OSError:
            snap_created = now
        completed = _normalize_completed_attempts(snap_owner.get("completed_attempts"))
        if attempt_id in completed:
            return False, claim_dir, attempt_token, "already_completed_attempt"
        if snap_state in {"in_flight", "uncertain"} and now - snap_created <= CLAIM_STALE_SECONDS:
            return False, claim_dir, attempt_token, "active_claim_exists"

    # Fetch live GitHub reviews outside flock so slow network calls never stall sibling mutex checks.
    reviews = gh_api_paginated_list(viewer_login, f"repos/{clean_repo}/pulls/{pr_num}/reviews", token=token)
    live_verdict = _active_verdict_summary(_sorted_viewer_reviews(reviews, viewer_login))
    live_known_ids = sorted(
        set(initial_known_ids) | _safe_int_set([r.get("id") for r in reviews if isinstance(r, dict)])
    )

    with _claim_mutex(claims_root, key):
        now2 = time.time()
        if os.path.lexists(claim_dir) and (claim_dir.is_symlink() or not claim_dir.is_dir()):
            raise ReviewPrError("invalid_claim_dir", "Claim path is not a regular directory", exit_code=1)
        if not claim_dir.is_dir():
            os.mkdir(claim_dir, 0o700)
            cur_completed: list[str] = []
            cur_noop: dict[str, dict[str, Any]] = {}
        else:
            cur_owner = _read_owner_data(claim_dir)
            cur_completed = _normalize_completed_attempts(cur_owner.get("completed_attempts"))
            cur_noop = _normalize_noop_attempts(cur_owner.get("noop_attempts"))
            if attempt_id in cur_completed:
                return False, claim_dir, attempt_token, "already_completed_attempt"
            if attempt_id in cur_noop:
                if _noop_entry_still_valid(cur_noop[attempt_id], live_verdict):
                    return False, claim_dir, attempt_token, "already_completed_noop"
                cur_noop.pop(attempt_id, None)
            try:
                cur_created = (
                    cur_owner["created_at"] if "created_at" in cur_owner else os.lstat(claim_dir).st_mtime
                )
            except OSError:
                cur_created = now2
            if cur_owner.get("attempt_token") != snap_token:
                cur_state = cur_owner.get("state") or ""
                if cur_state in {"in_flight", "uncertain"} and now2 - cur_created <= CLAIM_STALE_SECONDS:
                    return False, claim_dir, attempt_token, "active_claim_exists"
            if _matching_live_review_for_attempt(
                reviews,
                viewer_login,
                head_sha,
                attempt_id,
                owner_data=cur_owner,
                owner_created_at=cur_created,
                rerequest_created_at=rerequest_created_at,
            ):
                if attempt_id not in cur_completed:
                    cur_completed.append(attempt_id)
                _write_owner_data(
                    claim_dir,
                    {
                        **cur_owner,
                        "state": "landed",
                        "completed_attempts": cur_completed,
                        "noop_attempts": cur_noop,
                    },
                )
                return False, claim_dir, attempt_token, "already_landed"

            cur_state = cur_owner.get("state") or ""
            if cur_state in {"in_flight", "uncertain"} and now2 - cur_created <= CLAIM_STALE_SECONDS:
                return False, claim_dir, attempt_token, "active_claim_exists"

        _write_owner_data(
            claim_dir,
            {
                "attempt_token": attempt_token,
                "attempt_id": attempt_id,
                "thread_id": thread_id or os.environ.get("T3CODE_THREAD_ID") or "",
                "created_at": now2,
                "state": "in_flight",
                "known_review_ids": live_known_ids,
                "completed_attempts": cur_completed,
                "noop_attempts": cur_noop,
            },
        )
        return True, claim_dir, attempt_token, None


def _verify_claim_ownership_unlocked(claim_dir: Path, attempt_token: str) -> None:
    data = _read_owner_data(claim_dir)
    if data.get("attempt_token") != attempt_token:
        raise ReviewPrError(
            "claim_lost",
            "Review claim ownership was lost to another attempt before POST",
            exit_code=1,
        )


def verify_claim_ownership(claim_dir: Path, attempt_token: str) -> None:
    """Fail closed before POST if another attempt took over this claim directory."""
    with _claim_mutex(claim_dir.parent, claim_dir.name):
        _verify_claim_ownership_unlocked(claim_dir, attempt_token)


def _mark_claim_completed_unlocked(
    claim_dir: Path,
    attempt_token: str,
    attempt_id: str,
    *,
    state: str = "landed",
    noop_reason: str | None = None,
    active_review_id: Any = None,
) -> None:
    data = _read_owner_data(claim_dir)
    if data.get("attempt_token") != attempt_token:
        return
    completed = _normalize_completed_attempts(data.get("completed_attempts"))
    noop_map = _normalize_noop_attempts(data.get("noop_attempts"))
    if state == "noop":
        noop_map[attempt_id] = {
            "reason": noop_reason or "noop",
            "active_review_id": active_review_id,
        }
    else:
        noop_map.pop(attempt_id, None)
        if attempt_id not in completed:
            completed.append(attempt_id)
    data["state"] = state
    data["completed_attempts"] = completed
    data["noop_attempts"] = noop_map
    data["landed"] = state == "landed"
    _write_owner_data(claim_dir, data)


def mark_claim_completed(
    claim_dir: Path,
    attempt_token: str,
    attempt_id: str,
    *,
    state: str = "landed",
    noop_reason: str | None = None,
    active_review_id: Any = None,
) -> None:
    """Record landed or noop completion in owner.json while preserving active-verdict context."""
    with _claim_mutex(claim_dir.parent, claim_dir.name):
        _mark_claim_completed_unlocked(
            claim_dir,
            attempt_token,
            attempt_id,
            state=state,
            noop_reason=noop_reason,
            active_review_id=active_review_id,
        )


def _mark_claim_uncertain_unlocked(claim_dir: Path, attempt_token: str) -> None:
    data = _read_owner_data(claim_dir)
    if data.get("attempt_token") != attempt_token:
        return
    data["state"] = "uncertain"
    _write_owner_data(claim_dir, data)


def mark_claim_uncertain(claim_dir: Path, attempt_token: str) -> None:
    """Retain claim in uncertain state after an ambiguous network or server outcome."""
    with _claim_mutex(claim_dir.parent, claim_dir.name):
        _mark_claim_uncertain_unlocked(claim_dir, attempt_token)


def release_claim_if_owned(claim_dir: Path, attempt_token: str) -> None:
    """Release an in-flight lock if still owned, preserving uncertain/landed/noop records."""
    with _claim_mutex(claim_dir.parent, claim_dir.name):
        if claim_dir.is_symlink() or not claim_dir.is_dir():
            return
        data = _read_owner_data(claim_dir)
        if data.get("attempt_token") != attempt_token:
            return
        if data.get("state") in {"uncertain", "landed", "noop"}:
            return
        if data.get("completed_attempts") or data.get("noop_attempts"):
            data["state"] = "idle"
            data["attempt_token"] = ""
            _write_owner_data(claim_dir, data)
        else:
            _remove_claim_dir(claim_dir)


def _is_anchor_422(stdout_text: str, stderr_text: str) -> bool:
    if _extract_http_status(stdout_text, stderr_text) != 422:
        return False
    try:
        err_json = json.loads(stdout_text) if stdout_text.strip() else {}
    except json.JSONDecodeError:
        err_json = {}
    errors_list = err_json.get("errors") if isinstance(err_json, dict) else None
    if isinstance(errors_list, list):
        for err in errors_list:
            if isinstance(err, dict):
                field = str(err.get("field") or "").strip().lower()
                msg = str(err.get("message") or "")
                if field in ANCHOR_ERROR_FIELDS or ANCHOR_WORD_RE.search(msg):
                    return True
            elif isinstance(err, str) and ANCHOR_WORD_RE.search(err):
                return True
    msg_top = str(err_json.get("message") or "") if isinstance(err_json, dict) else ""
    return bool(ANCHOR_WORD_RE.search(f"{msg_top}\n{stderr_text}"))


def _is_retryable_network_or_5xx(returncode: int, stdout_text: str, stderr_text: str) -> bool:
    if returncode == 0:
        return False
    status = _extract_http_status(stdout_text, stderr_text)
    return status is None or 500 <= status < 600


def _post_review_json(
    login: str, repo: str, pr_num: int, payload: dict[str, Any], *, token: str | None = None
) -> subprocess.CompletedProcess[str]:
    with tempfile.TemporaryDirectory(prefix="review-prs-post-") as tmp:
        os.chmod(tmp, 0o700)
        body_file = Path(tmp) / "review.json"
        body_file.write_text(json.dumps(payload), encoding="utf-8")
        return gh_as(
            login,
            [
                "api",
                f"repos/{repo}/pulls/{pr_num}/reviews",
                "--method",
                "POST",
                "--input",
                str(body_file),
            ],
            token=token,
        )


def _bind_viewer_from_search_hits(
    repo: str, pr_num: int, matched_logins: list[str], fallback_reader: str
) -> tuple[str | None, str]:
    if len(matched_logins) == 1:
        return matched_logins[0], "ok"
    pr_meta = gh_api_json(fallback_reader, f"repos/{repo}/pulls/{pr_num}")
    req_logins = {
        (rr.get("login") or "").strip().lower() for rr in (pr_meta.get("requested_reviewers") or [])
    }
    direct = [lg for lg in matched_logins if lg.lower() in req_logins]
    if len(direct) == 1:
        return direct[0], "ok"
    owner = repo.split("/", 1)[0].lower()
    owner_matches = [lg for lg in matched_logins if lg.lower() == owner]
    if len(owner_matches) == 1:
        return owner_matches[0], "ok"
    return None, "ambiguous_account"


def _cached_repo_probe(
    login: str,
    repo: str,
    repo_probe_cache: dict[tuple[str, str], subprocess.CompletedProcess[str]] | None,
) -> subprocess.CompletedProcess[str]:
    cache_key = (login.lower(), repo.lower())
    if repo_probe_cache is not None and cache_key in repo_probe_cache:
        return repo_probe_cache[cache_key]
    res = gh_as(login, ["api", f"repos/{repo}"])
    if repo_probe_cache is not None:
        repo_probe_cache[cache_key] = res
    return res


def _bind_viewer_explicit(
    repo: str,
    pr_meta: dict[str, Any],
    all_live_logins: list[str],
    *,
    repo_probe_cache: dict[tuple[str, str], subprocess.CompletedProcess[str]] | None = None,
) -> tuple[str | None, str]:
    req_logins = {
        (rr.get("login") or "").strip().lower() for rr in (pr_meta.get("requested_reviewers") or [])
    }
    direct = [lg for lg in all_live_logins if lg.lower() in req_logins]
    if len(direct) == 1:
        return direct[0], "ok"
    if len(direct) > 1:
        return None, "ambiguous_account"

    if len(all_live_logins) == 1:
        solo = all_live_logins[0]
        res = _cached_repo_probe(solo, repo, repo_probe_cache)
        if res.returncode == 0:
            return solo, "ok"
        status = _extract_http_status(res.stdout, res.stderr)
        if status in {403, 404}:
            return None, "repo_inaccessible"
        return None, "permission_probe_failed"

    owner = repo.split("/", 1)[0].lower()
    qualifying: list[str] = []
    for login in all_live_logins:
        res = _cached_repo_probe(login, repo, repo_probe_cache)
        if res.returncode != 0:
            status = _extract_http_status(res.stdout, res.stderr)
            if status in {403, 404}:
                continue
            return None, "permission_probe_failed"
        try:
            repo_obj = json.loads(res.stdout) if res.stdout.strip() else None
        except json.JSONDecodeError:
            return None, "permission_probe_failed"
        perms = repo_obj.get("permissions") if isinstance(repo_obj, dict) else None
        if not isinstance(perms, dict):
            return None, "permission_probe_failed"
        if perms.get("admin") or perms.get("maintain") or perms.get("push") or perms.get("triage"):
            qualifying.append(login)

    if len(qualifying) == 1:
        return qualifying[0], "ok"
    owner_matches = [lg for lg in qualifying if lg.lower() == owner]
    if len(owner_matches) == 1:
        return owner_matches[0], "ok"
    return None, "ambiguous_account"


def _parse_gh_json(stdout_text: str, endpoint_label: str, *, empty_fallback: Any = None) -> Any:
    if not stdout_text.strip() and empty_fallback is not None:
        return empty_fallback
    try:
        return json.loads(stdout_text)
    except json.JSONDecodeError as exc:
        raise ReviewPrError("gh_api_json_error", f"Invalid JSON from {endpoint_label}: {exc}") from exc


def _read_pr_with_any_login(repo: str, pr_num: int, logins: list[str]) -> tuple[str, dict[str, Any]]:
    owner = repo.split("/", 1)[0].lower()
    ordered = sorted(logins, key=lambda lg: (0 if lg.lower() == owner else 1, lg))
    last_err = ""
    for login in ordered:
        res = gh_as(login, ["api", f"repos/{repo}/pulls/{pr_num}"])
        if res.returncode == 0:
            return login, _parse_gh_json(res.stdout, f"repos/{repo}/pulls/{pr_num}")
        last_err = res.stderr.strip()
    raise ReviewPrError("pr_read_failed", f"Unable to read {repo}#{pr_num}: {last_err}")


def _parse_explicit_target(raw: str, default_repo: str | None) -> tuple[str, int]:
    m_url = PR_URL_RE.match(raw.strip())
    if m_url:
        return validate_repo_slug(m_url.group(1)), int(m_url.group(2))
    m_short = PR_SHORTHAND_RE.match(raw.strip())
    if m_short:
        return validate_repo_slug(m_short.group(1)), int(m_short.group(2))
    if raw.strip().isdigit() and default_repo:
        return validate_repo_slug(default_repo), int(raw.strip())
    raise ReviewPrError(
        "ambiguous_explicit_target",
        f"Cannot resolve repository for PR target {raw!r}; pass --repo <owner>/<repo> or full PR URL",
        exit_code=2,
    )


def _precheck_list_row(
    row: dict[str, Any],
    all_user_set: set[str],
    *,
    humans_only: bool,
    since_dt: datetime | None,
    is_direct_or_requested: bool,
) -> str | None:
    if row.get("isDraft") is True:
        return "draft"
    author_obj = row.get("author") or {}
    author_login = ((author_obj.get("login") or "") if isinstance(author_obj, dict) else "").strip().lower()
    if author_login and author_login in all_user_set:
        return "own_pr"
    if humans_only and _is_bot_author(author_obj):
        return "bot_author"
    if since_dt is not None and not is_direct_or_requested:
        upd_dt = parse_iso_dt(row.get("updatedAt"))
        if upd_dt is not None and upd_dt < since_dt:
            return "older_than_updated_since"
    return None


def cmd_discover(args: argparse.Namespace) -> int:
    since_dt = parse_since_spec(args.updated_since)
    target_repos = [validate_repo_slug(r) for r in args.repo]
    registered_repos = [validate_repo_slug(r) for r in (args.registered_repo or args.repo)]
    reg_set = {r.lower() for r in registered_repos}
    target_set = {r.lower() for r in target_repos}
    claims_root = Path(args.claims_dir).expanduser() if args.claims_dir else None

    explicit_targets: list[tuple[str, int]] = []
    if args.explicit:
        default_repo = target_repos[0] if len(target_repos) == 1 else None
        for raw_target in args.explicit:
            explicit_targets.append(_parse_explicit_target(raw_target, default_repo))
    elif args.mode == "all-open" and not target_repos:
        raise ReviewPrError("missing_repos", "--all-open requires at least one --repo", exit_code=2)

    live_logins = gh_auth_logins()
    all_user_logins = sorted(set(live_logins) | {x.strip().lower() for x in args.extra_user_login if x.strip()})
    all_user_set = {x.lower() for x in all_user_logins}

    eligible: list[dict[str, Any]] = []
    skipped: list[dict[str, Any]] = []
    hit_limit_100 = False
    candidates: dict[tuple[str, int], dict[str, Any]] = {}
    pre_skipped: dict[tuple[str, int], dict[str, Any]] = {}
    repo_probe_cache: dict[tuple[str, str], subprocess.CompletedProcess[str]] = {}

    if args.explicit:
        for repo, pr_num in explicit_targets:
            key = (repo.lower(), pr_num)
            candidates[key] = {"repo": repo, "number": pr_num, "matched_logins": []}
    elif args.mode == "all-open":
        live_lower_map = {lg.lower(): lg for lg in live_logins}
        for repo in target_repos:
            owner = repo.split("/", 1)[0].lower()
            ordered_logins = sorted(live_logins, key=lambda lg: (0 if lg.lower() == owner else 1, lg))
            rows = None
            last_err = ""
            for reader_login in ordered_logins:
                res = gh_as(
                    reader_login,
                    [
                        "pr",
                        "list",
                        "-R",
                        repo,
                        "--state",
                        "open",
                        "--limit",
                        "100",
                        "--json",
                        "number,url,title,author,isDraft,headRefOid,updatedAt,reviewRequests",
                    ],
                )
                if res.returncode == 0:
                    rows = _parse_gh_json(res.stdout, f"gh pr list -R {repo}", empty_fallback=[])
                    break
                last_err = res.stderr.strip()
            if rows is None:
                raise ReviewPrError("gh_pr_list_failed", f"gh pr list -R {repo} failed: {last_err}")
            if len(rows) >= 100:
                hit_limit_100 = True
            for row in rows:
                num = int(row["number"])
                key = (repo.lower(), num)
                req_entries = row.get("reviewRequests") or []
                req_matched: list[str] = []
                for rr in req_entries:
                    if not isinstance(rr, dict):
                        continue
                    req_login = (rr.get("login") or "").strip().lower()
                    if not req_login and isinstance(rr.get("requestedReviewer"), dict):
                        req_login = (rr["requestedReviewer"].get("login") or "").strip().lower()
                    if req_login and req_login in live_lower_map:
                        canon = live_lower_map[req_login]
                        if canon not in req_matched:
                            req_matched.append(canon)
                skip_pre = _precheck_list_row(
                    row,
                    all_user_set,
                    humans_only=args.humans_only,
                    since_dt=since_dt,
                    is_direct_or_requested=bool(req_matched),
                )
                if skip_pre is not None:
                    skipped.append({"repo": repo, "number": num, "reason": skip_pre})
                    continue
                candidates[key] = {"repo": repo, "number": num, "matched_logins": req_matched}
    else:
        scope_flags: list[str] = []
        if target_repos:
            if len(target_repos) <= 10:
                for repo in target_repos:
                    scope_flags.extend(["--repo", repo])
            else:
                for owner in sorted({r.split("/", 1)[0] for r in target_repos}):
                    scope_flags.extend(["--owner", owner])

        for login in live_logins:
            query_args = ["search", "prs"]
            if args.mode == "direct-only":
                query_args.append("user-review-requested:@me")
            else:
                query_args.append("--review-requested=@me")
            query_args.extend(
                [
                    "--state=open",
                    "--draft=false",
                    "--archived=false",
                    "--limit",
                    "100",
                    "--json",
                    "repository,number,url,title,author,isDraft,updatedAt",
                    *scope_flags,
                ]
            )
            res = gh_as(login, query_args)
            if res.returncode != 0:
                raise ReviewPrError("gh_search_failed", f"gh search failed for {login}: {res.stderr.strip()}")
            rows = _parse_gh_json(res.stdout, f"gh search prs for {login}", empty_fallback=[])
            if len(rows) >= 100:
                hit_limit_100 = True
            for row in rows:
                repo = ((row.get("repository") or {}).get("nameWithOwner") or "").strip()
                if not repo:
                    continue
                if target_set and repo.lower() not in target_set:
                    continue
                num = int(row["number"])
                key = (repo.lower(), num)
                skip_pre = _precheck_list_row(
                    row,
                    all_user_set,
                    humans_only=args.humans_only,
                    since_dt=since_dt,
                    is_direct_or_requested=True,
                )
                if skip_pre is not None:
                    if key not in candidates:
                        pre_skipped[key] = {"repo": repo, "number": num, "reason": skip_pre}
                    continue
                pre_skipped.pop(key, None)
                entry = candidates.setdefault(key, {"repo": repo, "number": num, "matched_logins": []})
                if login not in entry["matched_logins"]:
                    entry["matched_logins"].append(login)

    for key, item in pre_skipped.items():
        if key not in candidates:
            skipped.append(item)

    for key in sorted(candidates, key=lambda k: (k[0], -k[1])):
        cand = candidates[key]
        repo = cand["repo"]
        pr_num = cand["number"]
        if reg_set and repo.lower() not in reg_set:
            skipped.append({"repo": repo, "number": pr_num, "reason": "missing_project"})
            continue

        try:
            matched = cand["matched_logins"]
            if matched:
                viewer, bind_reason = _bind_viewer_from_search_hits(repo, pr_num, matched, matched[0])
            else:
                _, pr_meta = _read_pr_with_any_login(repo, pr_num, live_logins)
                viewer, bind_reason = _bind_viewer_explicit(
                    repo, pr_meta, live_logins, repo_probe_cache=repo_probe_cache
                )
            if not viewer:
                skipped.append({"repo": repo, "number": pr_num, "reason": bind_reason})
                continue

            snap = fetch_pr_snapshot(
                repo,
                pr_num,
                viewer,
                all_user_logins,
                humans_only=args.humans_only,
                rereview=args.rereview,
                comment_only=args.comment_only,
                batch_nonce=args.batch_nonce,
                thread_id=args.thread_id,
                claims_root=claims_root,
            )
        except ReviewPrError as exc:
            skipped.append({"repo": repo, "number": pr_num, "reason": f"snapshot_error:{exc.code}"})
            continue

        if (
            not args.explicit
            and since_dt is not None
            and snap["eligible"]
            and not (snap.get("review_state") or {}).get("direct_requested")
        ):
            upd_dt = parse_iso_dt(snap["pr"].get("updated_at"))
            if upd_dt is not None and upd_dt < since_dt:
                snap = {**snap, "eligible": False, "skip_reason": "older_than_updated_since"}

        summary = {
            "repo": repo,
            "number": pr_num,
            "url": snap["pr"]["url"],
            "title": snap["pr"]["title"],
            "author": snap["pr"]["author"],
            "viewer_login": viewer,
            "viewer_requested": bool((snap.get("review_state") or {}).get("direct_requested")),
            "default_branch": snap["pr"]["default_branch"],
            "base_ref": snap["pr"]["base_ref"],
            "base_sha": snap["pr"]["base_sha"],
            "head_sha": snap["pr"]["head_sha"],
            "is_cross_repository": snap["pr"]["is_cross_repository"],
            "auto_merge": snap["pr"]["auto_merge"],
            "attempt_id": snap["attempt_id"],
        }
        if snap["eligible"]:
            eligible.append(summary)
        else:
            skipped.append({**summary, "reason": snap["skip_reason"]})

    eligible.sort(key=lambda item: (item["repo"].lower(), 0 if item.get("viewer_requested") else 1, -int(item["number"])))

    print(
        json.dumps(
            {
                "live_logins": live_logins,
                "all_user_logins": all_user_logins,
                "hit_limit_100": hit_limit_100,
                "eligible": eligible,
                "skipped": skipped,
            },
            indent=2,
        )
    )
    return 0


def cmd_preflight(args: argparse.Namespace) -> int:
    repo = validate_repo_slug(args.repo)
    live_logins = gh_auth_logins()
    all_user_logins = sorted(set(live_logins) | {x.strip().lower() for x in args.extra_user_login if x.strip()})
    git_repo = Path(args.git_repo) if args.git_repo else None
    claims_root = Path(args.claims_dir).expanduser() if args.claims_dir else None
    snap = fetch_pr_snapshot(
        repo,
        args.pr,
        args.viewer,
        all_user_logins,
        humans_only=args.humans_only,
        rereview=args.rereview,
        comment_only=args.comment_only,
        batch_nonce=args.batch_nonce,
        thread_id=args.thread_id,
        claims_root=claims_root,
        git_repo=git_repo,
        upstream_remote=args.upstream_remote,
        verify_clean_head=args.verify_clean_head,
    )
    print(json.dumps(snap, indent=2))
    return 0


def _read_json_input(path_arg: str) -> dict[str, Any]:
    try:
        if path_arg == "-":
            raw = sys.stdin.read()
        else:
            with open(path_arg, encoding="utf-8") as fh:
                raw = fh.read()
    except OSError as exc:
        reason = exc.strerror or type(exc).__name__
        raise ReviewPrError(
            "input_read_error",
            f"Unable to read JSON input ({reason}): {_redact_sensitive_text(path_arg)}",
            exit_code=2,
        ) from exc
    except UnicodeDecodeError as exc:
        raise ReviewPrError("invalid_json", "Input JSON must be valid UTF-8", exit_code=2) from exc
    try:
        data = json.loads(raw)
    except json.JSONDecodeError as exc:
        raise ReviewPrError("invalid_json", f"Invalid JSON input: {exc}", exit_code=2) from exc
    if not isinstance(data, dict):
        raise ReviewPrError("invalid_json", "Input JSON root must be an object", exit_code=2)
    return data


def cmd_validate_draft(args: argparse.Namespace) -> int:
    draft = _read_json_input(args.input)
    preflight = _read_json_input(args.preflight) if args.preflight else None
    git_repo = Path(args.git_repo) if args.git_repo else None
    result = validate_and_render_draft(
        draft,
        preflight=preflight,
        git_repo=git_repo,
        comment_only=args.comment_only,
        allow_rebase_advice=args.allow_rebase_advice,
    )
    print(json.dumps(result, indent=2))
    return 0 if result["valid"] else 2


def _reconcile_landed_review(
    viewer_login: str,
    repo: str,
    pr_num: int,
    head_sha: str,
    claimed_after: float,
    known_review_ids: set[int],
    expected_event: str | None,
    *,
    expected_body: str | None = None,
    token: str | None = None,
) -> dict[str, Any] | None:
    reviews = gh_api_paginated_list(viewer_login, f"repos/{repo}/pulls/{pr_num}/reviews", token=token)
    viewer = viewer_login.strip().lower()
    expected_state = EVENT_TO_STATE.get((expected_event or "").upper())
    for rev in reversed(reviews):
        rev_id = _safe_int(rev.get("id"))
        if rev_id is not None and rev_id in known_review_ids:
            continue
        if ((rev.get("user") or {}).get("login") or "").strip().lower() != viewer:
            continue
        if rev.get("commit_id") != head_sha:
            continue
        if not counts_as_agent_or_formal_review(rev):
            continue
        rev_body = rev.get("body") or ""
        if BANNER_TAG not in rev_body:
            continue
        if expected_body is not None and not _bodies_match(rev_body, expected_body):
            continue
        rev_state = (rev.get("state") or "").upper()
        if expected_state and rev_state != expected_state:
            continue
        sub_dt = parse_iso_dt(rev.get("submitted_at"))
        if sub_dt is None or sub_dt.timestamp() >= claimed_after - RECONCILE_CLOCK_SKEW_SECONDS:
            return rev
    return None


def _post_and_reconcile(
    viewer_login: str,
    repo: str,
    pr_num: int,
    payload: dict[str, Any],
    head_sha: str,
    claimed_after: float,
    known_review_ids: set[int],
    claim_dir: Path,
    attempt_token: str,
    attempt_id: str,
    action_label: str,
    counts: dict[str, Any],
    event: str | None,
    *,
    token: str,
) -> tuple[subprocess.CompletedProcess[str] | None, dict[str, Any] | None, bool]:
    """Hold claim mutex across ownership check, POST, and completion/uncertain state write."""
    res: subprocess.CompletedProcess[str] | None = None
    post_timeout_exc: ReviewPrError | None = None
    immediate_result: dict[str, Any] | None = None
    needs_reconcile = False
    expected_body = payload.get("body") or ""

    with _claim_mutex(claim_dir.parent, claim_dir.name):
        _verify_claim_ownership_unlocked(claim_dir, attempt_token)
        owner_pre = _read_owner_data(claim_dir)
        owner_pre["expected_body"] = expected_body
        owner_pre["expected_event"] = event or ""
        _write_owner_data(claim_dir, owner_pre)
        try:
            res = _post_review_json(viewer_login, repo, pr_num, payload, token=token)
        except ReviewPrError as exc:
            if exc.code == "subprocess_timeout":
                post_timeout_exc = exc
                _mark_claim_uncertain_unlocked(claim_dir, attempt_token)
                needs_reconcile = True
            else:
                raise
        else:
            if res.returncode == 0:
                posted: dict[str, Any] | None = None
                if res.stdout.strip():
                    try:
                        parsed = json.loads(res.stdout)
                        if isinstance(parsed, dict) and parsed.get("id") is not None:
                            posted = parsed
                    except json.JSONDecodeError:
                        posted = None
                if posted is not None:
                    _mark_claim_completed_unlocked(claim_dir, attempt_token, attempt_id, state="landed")
                    immediate_result = {
                        "action": action_label,
                        "event": event,
                        "head_sha": head_sha,
                        "review_id": posted.get("id"),
                        "html_url": posted.get("html_url"),
                        "counts": counts,
                    }
                else:
                    _mark_claim_uncertain_unlocked(claim_dir, attempt_token)
                    needs_reconcile = True
            elif _is_retryable_network_or_5xx(res.returncode, res.stdout, res.stderr):
                _mark_claim_uncertain_unlocked(claim_dir, attempt_token)
                needs_reconcile = True

    if immediate_result is not None:
        return None, immediate_result, True

    if needs_reconcile:
        reconciled = _reconcile_landed_review(
            viewer_login,
            repo,
            pr_num,
            head_sha,
            claimed_after,
            known_review_ids,
            event,
            expected_body=expected_body,
            token=token,
        )
        if reconciled is not None:
            mark_claim_completed(claim_dir, attempt_token, attempt_id, state="landed")
            return None, {
                "action": "submitted_reconciled",
                "event": reconciled.get("state"),
                "head_sha": head_sha,
                "review_id": reconciled.get("id"),
                "html_url": reconciled.get("html_url"),
            }, True
        if post_timeout_exc is not None:
            raise ReviewPrError(
                "submit_uncertain_timeout",
                "GitHub review POST timed out locally; retaining claim",
            ) from post_timeout_exc
        if res is not None and res.returncode == 0:
            raise ReviewPrError(
                "submit_ambiguous_response",
                "GitHub review POST exited 0 without a valid review ID; retaining claim",
            )
        assert res is not None
        raise ReviewPrError(
            "submit_uncertain_server_error",
            f"GitHub review POST returned ambiguous 5xx/timeout; retaining claim: {res.stderr.strip()}",
        )

    assert res is not None
    return res, None, False


def _verify_expected_refs(
    pr_info: dict[str, Any],
    *,
    expected_head_sha: str,
    expected_base_sha: str,
    expected_base_ref: str,
) -> None:
    if pr_info.get("head_sha") != expected_head_sha:
        raise ReviewPrError(
            "stale_head_sha",
            f"PR head changed from {expected_head_sha} to {pr_info.get('head_sha')}",
            exit_code=3,
        )
    if pr_info.get("base_sha") != expected_base_sha:
        raise ReviewPrError(
            "stale_base_sha",
            f"PR base.sha changed from {expected_base_sha} to {pr_info.get('base_sha')}",
            exit_code=3,
        )
    if pr_info.get("base_ref") != expected_base_ref:
        raise ReviewPrError(
            "stale_base_ref",
            f"PR base.ref changed from {expected_base_ref} to {pr_info.get('base_ref')}",
            exit_code=3,
        )


def _verify_live_default_sha(
    viewer_login: str,
    repo: str,
    default_branch: str,
    expected_default_sha: str,
    *,
    token: str,
) -> None:
    if not default_branch.strip():
        raise ReviewPrError("gh_api_shape_error", f"Repository {repo} metadata missing default_branch")
    ref_encoded = urllib.parse.quote(default_branch, safe="")
    commit_obj = gh_api_json(viewer_login, f"repos/{repo}/commits/{ref_encoded}", token=token)
    live_sha = (commit_obj.get("sha") or "").strip() if isinstance(commit_obj, dict) else ""
    if live_sha != expected_default_sha:
        raise ReviewPrError(
            "stale_default_sha",
            f"Default branch {default_branch} moved from {expected_default_sha} to {live_sha}",
            exit_code=3,
        )


def _verify_snapshot_alignment(
    snap: dict[str, Any],
    viewer_login: str,
    repo: str,
    *,
    expected_head_sha: str,
    expected_base_sha: str,
    expected_base_ref: str,
    expected_comments_digest: str,
    expected_default_sha: str,
    token: str,
) -> None:
    pr_info = snap["pr"]
    _verify_expected_refs(
        pr_info,
        expected_head_sha=expected_head_sha,
        expected_base_sha=expected_base_sha,
        expected_base_ref=expected_base_ref,
    )
    if not expected_comments_digest or snap.get("comments_digest") != expected_comments_digest:
        raise ReviewPrError(
            "stale_comments",
            f"Existing PR comments changed since inspection (expected {expected_comments_digest!r}, got {snap.get('comments_digest')!r})",
            exit_code=3,
        )
    if not expected_default_sha:
        raise ReviewPrError("missing_inspection_pin", "submit requires inspected_default_sha", exit_code=2)
    _verify_live_default_sha(
        viewer_login,
        repo,
        pr_info["default_branch"],
        expected_default_sha,
        token=token,
    )


def _verify_final_live_pr_before_post(
    viewer_login: str,
    repo: str,
    pr_num: int,
    *,
    expected_head_sha: str,
    expected_base_sha: str,
    expected_base_ref: str,
    expected_default_sha: str,
    expected_comments_digest: str,
    expected_review_state: dict[str, Any],
    token: str,
) -> set[int]:
    """Confirm PR state, head/base refs, default-branch tip, and review/comment state right before POST."""
    live = gh_api_json(viewer_login, f"repos/{repo}/pulls/{pr_num}", token=token)
    if (live.get("state") or "").lower() != "open" or bool(live.get("draft")):
        raise ReviewPrError(
            "stale_pr_state",
            f"PR {repo}#{pr_num} is no longer open and ready (state={live.get('state')!r}, draft={bool(live.get('draft'))})",
            exit_code=3,
        )
    live_base = live.get("base") or {}
    live_head = live.get("head") or {}
    _verify_expected_refs(
        {
            "head_sha": live_head.get("sha") or "",
            "base_sha": live_base.get("sha") or "",
            "base_ref": live_base.get("ref") or "",
        },
        expected_head_sha=expected_head_sha,
        expected_base_sha=expected_base_sha,
        expected_base_ref=expected_base_ref,
    )
    if not expected_default_sha:
        raise ReviewPrError("missing_inspection_pin", "submit requires inspected_default_sha", exit_code=2)
    repo_meta = gh_api_json(viewer_login, f"repos/{repo}", token=token)
    _verify_live_default_sha(
        viewer_login,
        repo,
        repo_meta.get("default_branch") or "",
        expected_default_sha,
        token=token,
    )
    reviews = gh_api_paginated_list(viewer_login, f"repos/{repo}/pulls/{pr_num}/reviews", token=token)
    review_comments = gh_api_paginated_list(viewer_login, f"repos/{repo}/pulls/{pr_num}/comments", token=token)
    issue_comments = gh_api_paginated_list(viewer_login, f"repos/{repo}/issues/{pr_num}/comments", token=token)
    viewer_revs = _sorted_viewer_reviews(reviews, viewer_login)
    if any((r.get("state") or "").upper() == "PENDING" for r in viewer_revs):
        raise ReviewPrError(
            "stale_review_state",
            "Viewer has a pending review created before POST",
            exit_code=3,
        )
    live_verdict = _active_verdict_summary(viewer_revs)
    for state_key in ("active_verdict_id", "has_active_human_changes_requested", "has_undismissed_approval"):
        if live_verdict.get(state_key) != expected_review_state.get(state_key):
            raise ReviewPrError(
                "stale_review_state",
                f"PR review state changed before POST ({state_key})",
                exit_code=3,
            )
    _, live_existing = extract_comment_context(reviews, review_comments, issue_comments, viewer_login)
    live_digest = _compute_comments_digest(live_existing, reviews)
    if live_digest != expected_comments_digest:
        raise ReviewPrError(
            "stale_comments",
            f"Existing PR comments or reviews changed before POST (expected {expected_comments_digest!r}, got {live_digest!r})",
            exit_code=3,
        )
    return _safe_int_set([r.get("id") for r in reviews if isinstance(r, dict)])


_UNCERTAIN_KEEP_CODES = {
    "submit_ambiguous_response",
    "submit_uncertain_server_error",
    "submit_uncertain_timeout",
    "gh_api_error",
    "gh_api_json_error",
    "gh_api_shape_error",
    "subprocess_timeout",
    "claim_lost",
}


def _resolve_inspection_pin(
    draft: dict[str, Any],
    cli_value: str | None,
    field_name: str,
    cli_flag: str,
    mismatch_code: str,
) -> str:
    resolved = cli_value.strip() if isinstance(cli_value, str) and cli_value.strip() else None
    if field_name in draft and draft[field_name] is not None:
        if not isinstance(draft[field_name], str):
            raise ReviewPrError("invalid_draft_shape", f"{field_name} must be a string", exit_code=2)
        draft_val = draft[field_name].strip()
        if not draft_val:
            raise ReviewPrError("invalid_draft_shape", f"{field_name} cannot be empty", exit_code=2)
        if resolved is not None and draft_val != resolved:
            raise ReviewPrError(
                mismatch_code,
                f"Draft {field_name} mismatches {cli_flag}",
                exit_code=3,
            )
        resolved = draft_val
    if not resolved:
        raise ReviewPrError(
            "missing_inspection_pin",
            "submit requires both inspected_default_sha and inspected_comments_digest "
            "(via CLI flags or draft JSON)",
            exit_code=2,
        )
    return resolved


def cmd_submit(args: argparse.Namespace) -> int:
    if args.canonical_thread_id:
        eff_thread = (args.thread_id or os.environ.get("T3CODE_THREAD_ID") or "").strip()
        if not eff_thread or eff_thread != args.canonical_thread_id.strip():
            print(
                json.dumps(
                    {
                        "action": "noop",
                        "reason": "non_canonical_owner",
                        "head_sha": args.inspected_head_sha,
                    },
                    indent=2,
                )
            )
            return 0
    repo = validate_repo_slug(args.repo)
    draft = _read_json_input(args.input)
    git_repo = Path(args.git_repo) if args.git_repo else None
    claims_root = Path(args.claims_dir).expanduser()

    draft_head = (draft.get("head_sha") or "").strip() if isinstance(draft.get("head_sha"), str) else ""
    if draft_head != args.inspected_head_sha:
        raise ReviewPrError(
            "draft_head_mismatch",
            f"Draft head_sha {draft_head!r} does not match --inspected-head-sha {args.inspected_head_sha!r}",
            exit_code=3,
        )

    expected_comments_digest = _resolve_inspection_pin(
        draft,
        args.inspected_comments_digest,
        "inspected_comments_digest",
        "--inspected-comments-digest",
        "stale_comments",
    )
    expected_default_sha = _resolve_inspection_pin(
        draft,
        args.inspected_default_sha,
        "inspected_default_sha",
        "--inspected-default-sha",
        "stale_default_sha",
    )

    viewer, pinned_token = verify_write_identity(args.viewer)
    live_logins = gh_auth_logins()
    all_user_logins = sorted(set(live_logins) | {x.strip().lower() for x in args.extra_user_login if x.strip()})

    pre_snap = fetch_pr_snapshot(
        repo,
        args.pr,
        viewer,
        all_user_logins,
        token=pinned_token,
        humans_only=args.humans_only,
        rereview=args.rereview,
        comment_only=args.comment_only,
        batch_nonce=args.batch_nonce,
        thread_id=args.thread_id,
        claims_root=claims_root,
    )
    _verify_snapshot_alignment(
        pre_snap,
        viewer,
        repo,
        expected_head_sha=args.inspected_head_sha,
        expected_base_sha=args.inspected_base_sha,
        expected_base_ref=args.inspected_base_ref,
        expected_comments_digest=expected_comments_digest,
        expected_default_sha=expected_default_sha,
        token=pinned_token,
    )
    pr_info = pre_snap["pr"]
    if not pre_snap["eligible"]:
        print(
            json.dumps(
                {"action": "noop", "reason": pre_snap["skip_reason"], "head_sha": pr_info["head_sha"]},
                indent=2,
            )
        )
        return 0

    acquired, claim_dir, attempt_token, claim_reason = acquire_claim(
        claims_root,
        repo,
        args.pr,
        viewer,
        pr_info["head_sha"],
        pre_snap["attempt_id"],
        token=pinned_token,
        thread_id=args.thread_id,
        rerequest_created_at=(pre_snap["review_state"] or {}).get("rerequest_created_at"),
        known_review_ids=pre_snap.get("known_review_ids"),
    )
    if not acquired:
        print(
            json.dumps(
                {
                    "action": "noop",
                    "reason": claim_reason,
                    "claim_dir": str(claim_dir),
                    "head_sha": pr_info["head_sha"],
                },
                indent=2,
            )
        )
        return 0

    keep_claim = False
    claimed_after = time.time()
    try:
        # Run Unified Pre-Post Gate strictly inside the canonical claim before POST.
        snap = fetch_pr_snapshot(
            repo,
            args.pr,
            viewer,
            all_user_logins,
            token=pinned_token,
            humans_only=args.humans_only,
            rereview=args.rereview,
            comment_only=args.comment_only,
            batch_nonce=args.batch_nonce,
            thread_id=args.thread_id,
        )
        _verify_snapshot_alignment(
            snap,
            viewer,
            repo,
            expected_head_sha=args.inspected_head_sha,
            expected_base_sha=args.inspected_base_sha,
            expected_base_ref=args.inspected_base_ref,
            expected_comments_digest=expected_comments_digest,
            expected_default_sha=expected_default_sha,
            token=pinned_token,
        )
        live_pr = snap["pr"]
        if not snap["eligible"]:
            if str(snap["skip_reason"]).startswith("already_reviewed"):
                mark_claim_completed(claim_dir, attempt_token, snap["attempt_id"], state="landed")
                keep_claim = True
            print(
                json.dumps(
                    {"action": "noop", "reason": snap["skip_reason"], "head_sha": live_pr["head_sha"]},
                    indent=2,
                )
            )
            return 0

        rendered = validate_and_render_draft(
            draft,
            preflight=snap,
            git_repo=git_repo,
            comment_only=args.comment_only,
            allow_rebase_advice=args.allow_rebase_advice,
            force_fold_inline=False,
        )
        if not rendered["valid"]:
            raise ReviewPrError(
                "validation_failed",
                "Draft failed pre-post validation: " + "; ".join(rendered["errors"]),
                exit_code=2,
            )
        if rendered["action"] == "noop":
            mark_claim_completed(
                claim_dir,
                attempt_token,
                snap["attempt_id"],
                state="noop",
                noop_reason=rendered["reason"],
                active_review_id=(snap["review_state"] or {}).get("active_verdict_id"),
            )
            keep_claim = True
            print(
                json.dumps(
                    {
                        "action": "noop",
                        "reason": rendered["reason"],
                        "head_sha": live_pr["head_sha"],
                        "counts": rendered["counts"],
                    },
                    indent=2,
                )
            )
            return 0

        known_ids = _verify_final_live_pr_before_post(
            viewer,
            repo,
            args.pr,
            expected_head_sha=args.inspected_head_sha,
            expected_base_sha=args.inspected_base_sha,
            expected_base_ref=args.inspected_base_ref,
            expected_default_sha=expected_default_sha,
            expected_comments_digest=expected_comments_digest,
            expected_review_state=snap.get("review_state") or {},
            token=pinned_token,
        )
        assert rendered["payload"] is not None
        try:
            err_res, ok_payload, keep_res = _post_and_reconcile(
                viewer,
                repo,
                args.pr,
                rendered["payload"],
                live_pr["head_sha"],
                claimed_after,
                known_ids,
                claim_dir,
                attempt_token,
                snap["attempt_id"],
                "submitted",
                rendered["counts"],
                rendered["event"],
                token=pinned_token,
            )
        except ReviewPrError as exc:
            if exc.code in _UNCERTAIN_KEEP_CODES:
                keep_claim = True
            raise
        if ok_payload is not None:
            keep_claim = keep_res
            print(json.dumps(ok_payload, indent=2))
            return 0

        assert err_res is not None
        if _is_anchor_422(err_res.stdout, err_res.stderr) and rendered["payload"].get("comments"):
            retry_snap = fetch_pr_snapshot(
                repo,
                args.pr,
                viewer,
                all_user_logins,
                token=pinned_token,
                humans_only=args.humans_only,
                rereview=args.rereview,
                comment_only=args.comment_only,
                batch_nonce=args.batch_nonce,
                thread_id=args.thread_id,
            )
            _verify_snapshot_alignment(
                retry_snap,
                viewer,
                repo,
                expected_head_sha=args.inspected_head_sha,
                expected_base_sha=args.inspected_base_sha,
                expected_base_ref=args.inspected_base_ref,
                expected_comments_digest=expected_comments_digest,
                expected_default_sha=expected_default_sha,
                token=pinned_token,
            )
            retry_pr = retry_snap["pr"]
            if not retry_snap["eligible"]:
                if str(retry_snap["skip_reason"]).startswith("already_reviewed"):
                    mark_claim_completed(claim_dir, attempt_token, retry_snap["attempt_id"], state="landed")
                    keep_claim = True
                print(
                    json.dumps(
                        {
                            "action": "noop",
                            "reason": retry_snap["skip_reason"],
                            "head_sha": retry_pr["head_sha"],
                        },
                        indent=2,
                    )
                )
                return 0

            retry_rendered = validate_and_render_draft(
                draft,
                preflight=retry_snap,
                git_repo=git_repo,
                comment_only=args.comment_only,
                allow_rebase_advice=args.allow_rebase_advice,
                force_fold_inline=True,
            )
            if not retry_rendered["valid"]:
                raise ReviewPrError(
                    "retry_validation_failed",
                    "Folded 422 fallback failed validation: " + "; ".join(retry_rendered["errors"]),
                    exit_code=2,
                )
            if retry_rendered["action"] == "noop":
                mark_claim_completed(
                    claim_dir,
                    attempt_token,
                    retry_snap["attempt_id"],
                    state="noop",
                    noop_reason=retry_rendered["reason"],
                    active_review_id=(retry_snap["review_state"] or {}).get("active_verdict_id"),
                )
                keep_claim = True
                print(
                    json.dumps(
                        {
                            "action": "noop",
                            "reason": retry_rendered["reason"],
                            "head_sha": retry_pr["head_sha"],
                        },
                        indent=2,
                    )
                )
                return 0

            retry_known_ids = _verify_final_live_pr_before_post(
                viewer,
                repo,
                args.pr,
                expected_head_sha=args.inspected_head_sha,
                expected_base_sha=args.inspected_base_sha,
                expected_base_ref=args.inspected_base_ref,
                expected_default_sha=expected_default_sha,
                expected_comments_digest=expected_comments_digest,
                expected_review_state=retry_snap.get("review_state") or {},
                token=pinned_token,
            )
            assert retry_rendered["payload"] is not None
            try:
                retry_err, retry_ok, retry_keep = _post_and_reconcile(
                    viewer,
                    repo,
                    args.pr,
                    retry_rendered["payload"],
                    retry_pr["head_sha"],
                    claimed_after,
                    retry_known_ids,
                    claim_dir,
                    attempt_token,
                    retry_snap["attempt_id"],
                    "submitted_folded_fallback",
                    retry_rendered["counts"],
                    retry_rendered["event"],
                    token=pinned_token,
                )
            except ReviewPrError as exc:
                if exc.code in _UNCERTAIN_KEEP_CODES:
                    keep_claim = True
                raise
            if retry_ok is not None:
                keep_claim = retry_keep
                print(json.dumps(retry_ok, indent=2))
                return 0
            assert retry_err is not None
            raise ReviewPrError(
                "submit_retry_failed",
                f"Folded 422 retry failed: {retry_err.stderr.strip()} {retry_err.stdout.strip()}",
            )

        raise ReviewPrError(
            "submit_rejected",
            f"GitHub review POST rejected: {err_res.stderr.strip()} {err_res.stdout.strip()}",
        )
    finally:
        if not keep_claim:
            release_claim_if_owned(claim_dir, attempt_token)


class _RedactingArgumentParser(argparse.ArgumentParser):
    """ArgumentParser subclass that emits redacted structured JSON on CLI syntax errors."""

    def error(self, message: str) -> NoReturn:
        self.exit(
            2,
            json.dumps(
                {
                    "error": "invalid_cli_args",
                    "message": _redact_sensitive_text(message),
                    "details": {},
                }
            )
            + "\n",
        )


def build_parser() -> argparse.ArgumentParser:
    parser = _RedactingArgumentParser(description="Deterministic helper CLI for $review-prs.")
    sub = parser.add_subparsers(dest="command", required=True)

    p_disc = sub.add_parser("discover", help="Discover ready-for-review colleague PRs.")
    p_disc.add_argument("--repo", action="append", default=[], help="Target owner/repo (repeatable).")
    p_disc.add_argument(
        "--registered-repo",
        action="append",
        default=[],
        help="Registered T3 project owner/repo filter (defaults to --repo).",
    )
    p_disc.add_argument("--explicit", action="append", default=[], help="Explicit PR number, owner/repo#num, or URL.")
    p_disc.add_argument(
        "--mode",
        choices=("review-requested", "direct-only", "all-open"),
        default="review-requested",
    )
    p_disc.add_argument("--humans-only", action="store_true")
    p_disc.add_argument(
        "--updated-since",
        default=None,
        help="Skip unrequested open PRs updated before <ISO|Nh|Nd> cutoff.",
    )
    p_disc.add_argument("--rereview", "--force", dest="rereview", action="store_true")
    p_disc.add_argument("--comment-only", action="store_true")
    p_disc.add_argument("--batch-nonce", default=None)
    p_disc.add_argument("--thread-id", default=None)
    p_disc.add_argument("--extra-user-login", action="append", default=[])
    p_disc.add_argument("--claims-dir", default="~/.cache/review-prs/claims")
    p_disc.set_defaults(func=cmd_discover)

    p_pre = sub.add_parser("preflight", help="Run PR metadata, hunk, comment, and optional git preflight.")
    p_pre.add_argument("--repo", required=True)
    p_pre.add_argument("--pr", required=True, type=int)
    p_pre.add_argument("--viewer", required=True)
    p_pre.add_argument("--extra-user-login", action="append", default=[])
    p_pre.add_argument("--humans-only", action="store_true")
    p_pre.add_argument("--rereview", "--force", dest="rereview", action="store_true")
    p_pre.add_argument("--comment-only", action="store_true")
    p_pre.add_argument("--batch-nonce", default=None)
    p_pre.add_argument("--thread-id", default=None)
    p_pre.add_argument("--claims-dir", default="~/.cache/review-prs/claims")
    p_pre.add_argument("--git-repo", default=None)
    p_pre.add_argument("--upstream-remote", default="origin")
    p_pre.add_argument("--verify-clean-head", action="store_true")
    p_pre.set_defaults(func=cmd_preflight)

    p_val = sub.add_parser("validate-draft", help="Validate and render review JSON draft.")
    p_val.add_argument("--input", required=True, help="Draft JSON file path or - for stdin.")
    p_val.add_argument("--preflight", default=None, help="Optional preflight JSON path.")
    p_val.add_argument("--git-repo", default=None)
    p_val.add_argument("--comment-only", action="store_true")
    p_val.add_argument("--allow-rebase-advice", action="store_true")
    p_val.set_defaults(func=cmd_validate_draft)

    p_sub = sub.add_parser("submit", help="Acquire claim, run pre-post gate, validate, and POST review.")
    p_sub.add_argument("--repo", required=True)
    p_sub.add_argument("--pr", required=True, type=int)
    p_sub.add_argument("--viewer", required=True)
    p_sub.add_argument("--input", required=True, help="Draft JSON file path or - for stdin.")
    p_sub.add_argument("--inspected-base-ref", required=True)
    p_sub.add_argument("--inspected-base-sha", required=True)
    p_sub.add_argument("--inspected-head-sha", required=True)
    p_sub.add_argument("--inspected-default-sha", default=None)
    p_sub.add_argument("--inspected-comments-digest", default=None)
    p_sub.add_argument("--git-repo", default=None)
    p_sub.add_argument("--extra-user-login", action="append", default=[])
    p_sub.add_argument("--humans-only", action="store_true")
    p_sub.add_argument("--rereview", "--force", dest="rereview", action="store_true")
    p_sub.add_argument("--batch-nonce", default=None)
    p_sub.add_argument("--comment-only", action="store_true")
    p_sub.add_argument("--allow-rebase-advice", action="store_true")
    p_sub.add_argument("--thread-id", default=None)
    p_sub.add_argument("--canonical-thread-id", default=None)
    p_sub.add_argument("--claims-dir", default="~/.cache/review-prs/claims")
    p_sub.set_defaults(func=cmd_submit)

    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    try:
        args = parser.parse_args(argv)
        return int(args.func(args))
    except SystemExit as exc:
        if isinstance(exc.code, int):
            return exc.code
        return 0 if exc.code is None else 2
    except ReviewPrError as exc:
        print(
            json.dumps(
                {
                    "error": exc.code,
                    "message": _redact_sensitive_text(exc.message),
                    "details": _redact_value(exc.details),
                }
            ),
            file=sys.stderr,
        )
        return exc.exit_code
    # Redact unexpected failures at the CLI boundary instead of printing raw tracebacks.
    except Exception as exc:  # noqa: BLE001
        print(
            json.dumps(
                {
                    "error": "internal_error",
                    "message": _redact_sensitive_text(f"{type(exc).__name__}: {exc}"),
                    "details": {},
                }
            ),
            file=sys.stderr,
        )
        return 1


if __name__ == "__main__":
    sys.exit(main())
