"""Unit and stubbed-CLI tests for agents/skills/review-prs/scripts/review_pr.py."""

from __future__ import annotations

import importlib.util
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest import mock

sys.dont_write_bytecode = True

REPO_ROOT = Path(__file__).resolve().parent.parent
SCRIPT_PATH = REPO_ROOT / "agents" / "skills" / "review-prs" / "scripts" / "review_pr.py"

SPEC = importlib.util.spec_from_file_location("review_pr", SCRIPT_PATH)
assert SPEC is not None and SPEC.loader is not None
review_pr = importlib.util.module_from_spec(SPEC)
sys.modules["review_pr"] = review_pr
SPEC.loader.exec_module(review_pr)


def _write_gh_stub(bin_dir: Path, state_file: Path) -> None:
    stub = bin_dir / "gh"
    script = f"""#!{sys.executable}
import json, os, sys
from pathlib import Path

state_path = Path({str(state_file)!r})
state = json.loads(state_path.read_text(encoding="utf-8"))
args = sys.argv[1:]
state.setdefault("invocations", []).append({{
    "args": args,
    "gh_token": os.environ.get("GH_TOKEN", ""),
    "github_token_present": "GITHUB_TOKEN" in os.environ,
}})
state_path.write_text(json.dumps(state, indent=2), encoding="utf-8")

def respond(entry):
    if isinstance(entry, list):
        item = entry.pop(0) if entry else {{"rc": 1, "stderr": "stub list exhausted"}}
        state_path.write_text(json.dumps(state, indent=2), encoding="utf-8")
    else:
        item = entry
    if item.get("stdout"):
        sys.stdout.write(item["stdout"])
    if item.get("stderr"):
        sys.stderr.write(item["stderr"])
    sys.exit(int(item.get("rc", 0)))

if args[:2] == ["auth", "status"]:
    entries = state.get("auth_entries")
    if entries is None:
        entries = [{{"login": lg, "state": "success", "active": i == 0}} for i, lg in enumerate(state.get("auth_logins", ["reviewer"]))]
    if "--jq" in args:
        logins = [e["login"] for e in entries if e.get("state") == "success"]
        sys.stdout.write("\\n".join(logins) + ("\\n" if logins else ""))
    else:
        sys.stdout.write(json.dumps({{"hosts": {{"github.com": entries}}}}))
    sys.exit(int(state.get("auth_status_rc", 0)))

if args[:2] == ["auth", "token"]:
    toks = state.get("tokens", {{}})
    if "-u" in args:
        user = args[args.index("-u") + 1]
        if user in toks:
            sys.stdout.write(toks[user] + "\\n")
            sys.exit(0)
        sys.stderr.write(f"no token for {{user}}\\n")
        sys.exit(1)
    default_tok = state.get("default_token", "")
    if default_tok:
        sys.stdout.write(default_tok + "\\n")
        sys.exit(0)
    sys.exit(1)

if args[:2] == ["search", "prs"]:
    tok = os.environ.get("GH_TOKEN", "")
    per_tok = state.get("search_by_token", {{}})
    if tok in per_tok:
        respond(per_tok[tok])
    respond(state.get("search_default", {{"rc": 0, "stdout": "[]"}}))

if args[:2] == ["pr", "list"]:
    respond(state.get("pr_list", {{"rc": 0, "stdout": "[]"}}))

if args[0] == "api":
    endpoint = args[1]
    base_endpoint = endpoint.split("?", 1)[0]
    method = "GET"
    if "--method" in args:
        method = args[args.index("--method") + 1]
    tok = os.environ.get("GH_TOKEN", "")
    if "--input" in args:
        body_path = args[args.index("--input") + 1]
        try:
            body_obj = json.loads(Path(body_path).read_text(encoding="utf-8"))
        except Exception:
            body_obj = None
        state.setdefault("post_payloads", []).append({{"endpoint": endpoint, "token": tok, "payload": body_obj}})
        state_path.write_text(json.dumps(state, indent=2), encoding="utf-8")
    if endpoint == "user":
        if tok in state.get("user_rc_by_token", {{}}):
            sys.exit(int(state["user_rc_by_token"][tok]))
        users = state.get("user_by_token", {{}})
        login = users.get(tok, state.get("default_user", "reviewer"))
        sys.stdout.write(login + "\\n")
        sys.exit(0)
    key = f"{{method}} {{endpoint}}"
    base_key = f"{{method}} {{base_endpoint}}"
    for candidate in (f"{{tok}}:{{key}}", f"{{tok}}:{{base_key}}"):
        if candidate in state.get("api_by_token", {{}}):
            respond(state["api_by_token"][candidate])
    for candidate in (key, base_key):
        if candidate in state.get("api_queues", {{}}):
            respond(state["api_queues"][candidate])
    for candidate in (key, base_key, endpoint, base_endpoint):
        if candidate in state.get("api", {{}}):
            respond(state["api"][candidate])
    sys.stderr.write(f"unmocked gh endpoint: {{key}}\\n")
    sys.exit(4)

sys.stderr.write(f"unmocked gh command: {{args!r}}\\n")
sys.exit(5)
"""
    stub.write_text(script, encoding="utf-8")
    os.chmod(stub, 0o755)


def _banner(model: str = "claude-opus-5-5", viewer: str = "reviewer") -> str:
    return f"> [!NOTE]\n> \U0001f916 **{model} responding on behalf of {viewer}**"


class ReviewPrUnitTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="review-pr-test-")
        self.tmp_path = Path(self._tmp.name)
        self.bin_dir = self.tmp_path / "bin"
        self.bin_dir.mkdir(parents=True)
        self.state_file = self.tmp_path / "gh_state.json"
        self.orig_env = os.environ.copy()
        os.environ["HOME"] = str(self.tmp_path / "home")
        Path(os.environ["HOME"]).mkdir(parents=True, exist_ok=True)
        os.environ["GIT_CONFIG_GLOBAL"] = str(self.tmp_path / "gitconfig")
        os.environ["GIT_CONFIG_NOSYSTEM"] = "1"
        os.environ["REVIEW_PRS_HUMANIZE_SCRIPT"] = ""
        os.environ.pop("GH_TOKEN", None)
        os.environ.pop("GITHUB_TOKEN", None)
        git_bin = shutil.which("git")
        git_dir = str(Path(git_bin).parent) if git_bin else "/usr/bin"
        os.environ["PATH"] = os.pathsep.join([str(self.bin_dir), git_dir, "/usr/bin", "/bin"])

    def tearDown(self) -> None:
        os.environ.clear()
        os.environ.update(self.orig_env)
        self._tmp.cleanup()

    def _init_gh(self, state: dict) -> None:
        self.state_file.write_text(json.dumps(state, indent=2), encoding="utf-8")
        _write_gh_stub(self.bin_dir, self.state_file)

    def _read_state(self) -> dict:
        return json.loads(self.state_file.read_text(encoding="utf-8"))

    def _run_cli(self, argv: list[str]) -> tuple[int, str, str]:
        out = io.StringIO()
        err = io.StringIO()
        with redirect_stdout(out), redirect_stderr(err):
            rc = review_pr.main(argv)
        return rc, out.getvalue(), err.getvalue()

    def test_ref_and_remote_validation(self) -> None:
        self.assertEqual(review_pr.validate_repo_slug("org/repo"), "org/repo")
        with self.assertRaises(review_pr.ReviewPrError):
            review_pr.validate_repo_slug("../repo")
        self.assertTrue(review_pr.validate_ref_name("feat/v1.2-ok"))
        for bad in ("", "-branch", "a..b", "refs/head.lock", "bad//ref", "a@{0}"):
            self.assertFalse(review_pr.validate_ref_name(bad), bad)
        self.assertTrue(review_pr.validate_remote_url("git@github.com:Org/Repo.git", "org/repo"))
        self.assertTrue(review_pr.validate_remote_url("https://github.com/org/repo/", "org/repo"))
        self.assertFalse(review_pr.validate_remote_url("https://github.com/other/repo.git", "org/repo"))

    def test_gh_as_account_isolation_auth_status_and_timeout(self) -> None:
        tok_r = "tok_" + "reviewer_123"
        tok_o = "tok_" + "other_456"
        self._init_gh(
            {
                "auth_entries": [
                    {"login": "reviewer", "state": "success"},
                    {"login": "expired", "state": "error"},
                    {"login": "other", "state": "success"},
                ],
                "tokens": {"reviewer": tok_r, "other": tok_o},
                "default_token": tok_o,
                "user_by_token": {tok_r: "reviewer", tok_o: "other"},
            }
        )
        self.assertEqual(review_pr.gh_auth_logins(), ["other", "reviewer"])

        os.environ["GITHUB_TOKEN"] = "stale_env_token"
        res = review_pr.gh_as("reviewer", ["api", "user"])
        self.assertEqual(res.returncode, 0)
        self.assertEqual(res.stdout.strip(), "reviewer")
        last_inv = self._read_state()["invocations"][-1]
        self.assertEqual(last_inv["gh_token"], tok_r)
        self.assertFalse(last_inv["github_token_present"])

        os.environ["GH_TOKEN"] = tok_o
        with self.assertRaises(review_pr.ReviewPrError) as ctx:
            review_pr.gh_as("thirdacct", ["api", "user"])
        self.assertEqual(ctx.exception.code, "gh_token_missing")

        # Headless fallback with no keyring slots succeeds when ambient GH_TOKEN authenticates cleanly.
        self._init_gh(
            {
                "auth_entries": [],
                "auth_status_rc": 1,
                "tokens": {},
                "user_by_token": {tok_o: "other"},
            }
        )
        self.assertEqual(review_pr.gh_auth_logins(), ["other"])
        self.assertEqual(review_pr.verify_write_identity("other"), ("other", tok_o))

        with mock.patch("subprocess.run", side_effect=subprocess.TimeoutExpired(["gh"], 60)):
            with self.assertRaises(review_pr.ReviewPrError) as t_ctx:
                review_pr.gh_as("other", ["api", "user"], token=tok_o)
            self.assertEqual(t_ctx.exception.code, "subprocess_timeout")

    def test_parse_patch_right_lines_and_malformed_hunks(self) -> None:
        files = [
            {"filename": "single.py", "status": "modified", "patch": "@@ -1 +1 @@\n-old\n+new\n"},
            {"filename": "zero_right.py", "status": "modified", "patch": "@@ -10,2 +10,0 @@\n-a\n-b\n"},
            {"filename": "deleted.py", "status": "removed", "patch": "@@ -1,2 +0,0 @@\n-x\n-y\n"},
            {"filename": "binary.png", "status": "added"},
            {
                "filename": "two_hunks.py",
                "status": "modified",
                "patch": (
                    "@@ -1,1 +1,2 @@\n"
                    " def a():\n"
                    "+    return 1\n"
                    "@@ -20,1 +21,2 @@\n"
                    " def b():\n"
                    "+    return 2\n"
                ),
            },
            {
                "filename": "empty_ctx_and_ff.py",
                "status": "modified",
                "patch": "@@ -1,3 +1,4 @@\n line1\fkept\n\n+added\n line3\n",
            },
            {
                "filename": "malformed.py",
                "status": "modified",
                "patch": "@@ -1,3 +1,4 @@\n only_one_line\n",
            },
        ]
        hunks = review_pr.parse_patch_right_lines(files)
        self.assertTrue(hunks["single.py"]["can_inline"])
        self.assertEqual(hunks["single.py"]["right_hunks"], [{"start": 1, "end": 1}])
        self.assertFalse(hunks["zero_right.py"]["can_inline"])
        self.assertFalse(hunks["deleted.py"]["can_inline"])
        self.assertEqual(hunks["deleted.py"]["reason"], "deleted_file")
        self.assertFalse(hunks["binary.png"]["can_inline"])
        self.assertEqual(hunks["binary.png"]["reason"], "missing_patch")
        self.assertTrue(hunks["empty_ctx_and_ff.py"]["can_inline"])
        self.assertEqual(hunks["empty_ctx_and_ff.py"]["right_hunks"], [{"start": 1, "end": 4}])
        self.assertFalse(hunks["malformed.py"]["can_inline"])
        self.assertEqual(hunks["malformed.py"]["reason"], "malformed_patch")

        ok_same, _ = review_pr.is_valid_right_anchor(hunks, "two_hunks.py", 2, start_line=1)
        self.assertTrue(ok_same)
        ok_cross, reason_cross = review_pr.is_valid_right_anchor(hunks, "two_hunks.py", 22, start_line=2)
        self.assertFalse(ok_cross)
        self.assertEqual(reason_cross, "outside_single_hunk")

    def test_review_history_same_head_rereview_and_dismissed_variants(self) -> None:
        head_old = "1111111111111111111111111111111111111111"
        head_new = "2222222222222222222222222222222222222222"
        reviews = [
            {
                "id": 10,
                "user": {"login": "reviewer"},
                "state": "APPROVED",
                "commit_id": head_old,
                "submitted_at": "2026-12-01T10:00:00Z",
                "body": f"{_banner()}\n\n**Approved.** Ready.",
            },
            {
                "id": 11,
                "user": {"login": "reviewer"},
                "state": "DISMISSED",
                "commit_id": head_new,
                "submitted_at": "2026-12-01T11:00:00+00:00",
                "body": f"{_banner()}\n\n**Changes requested.** This review found 1 issue at `2222222`.\n\n- **Bug** (`b.py:9`): Null lookup fails. Return error.",
            },
            {
                "id": 12,
                "user": {"login": "reviewer"},
                "state": "PENDING",
                "commit_id": head_new,
                "submitted_at": None,
                "body": f"{_banner()}\n\n**Changes requested.** Draft pending.",
            },
        ]
        timeline = [
            {"id": 100, "event": "review_requested", "requested_team": {"slug": "core"}, "created_at": "2026-12-01T12:00:00Z"},
            {"id": 101, "event": "review_requested", "requested_reviewer": {"login": "Reviewer"}, "created_at": "2026-12-01T12:05:00Z"},
        ]
        review_comments = [
            {
                "id": 77,
                "pull_request_review_id": 11,
                "user": {"login": "reviewer"},
                "path": "a.py",
                "line": 5,
                "commit_id": head_new,
                "original_commit_id": head_old,
                "body": f"{_banner()}\n\n**Security.** Unescaped query fails? No. Parameterize query.",
            },
            {
                "id": 78,
                "pull_request_review_id": 12,
                "user": {"login": "reviewer"},
                "path": "a.py",
                "line": 6,
                "commit_id": head_new,
                "original_commit_id": head_new,
                "body": f"{_banner()}\n\n**Bug.** Pending draft comment.",
            },
        ]
        state = review_pr.evaluate_review_history(
            reviews, timeline, [{"login": "reviewer"}], "reviewer", head_new
        )
        self.assertTrue(state["has_pending_review"])
        self.assertTrue(state["already_reviewed_on_head"])
        self.assertTrue(state["fresh_direct_rerequest"])
        self.assertEqual(state["rerequest_event_id"], "101")
        self.assertEqual(state["latest_non_commented_review"]["state"], "DISMISSED")
        self.assertTrue(state["has_undismissed_approval"])
        self.assertFalse(state["has_active_agent_changes_requested"])
        self.assertTrue(state["had_prior_agent_issues"])
        self.assertEqual(state["last_reviewed_sha"], head_old)

        # Both head_old inline comment and same-head head_new summary bullet are kept; PENDING is ignored.
        prior_issues, _ = review_pr.extract_comment_context(
            reviews, review_comments, [], "reviewer"
        )
        ids = {p["id"] for p in prior_issues}
        self.assertIn("comment-77", ids)
        self.assertTrue(any(i.startswith("review-11-bullet-") for i in ids))
        self.assertNotIn("comment-78", ids)

    def test_section0_matrix_prior_accounting_and_caps(self) -> None:
        self.assertEqual(
            review_pr.decide_review_action(
                n_issues=0, m_suggestions=0, p_open_prior=0, has_undismissed_approval=False
            ),
            ("APPROVE", "clean_approve"),
        )
        # Undismissed earlier approval behind a later dismissed review must still suppress double approval.
        self.assertEqual(
            review_pr.decide_review_action(
                n_issues=0,
                m_suggestions=0,
                p_open_prior=0,
                latest_non_commented={"state": "DISMISSED", "is_agent_authored": True},
                has_undismissed_approval=True,
                has_active_human_changes_requested=False,
                has_active_agent_changes_requested=False,
            ),
            (None, "already_approved"),
        )
        # Same-head or older open prior issues stay noop when active agent CHANGES_REQUESTED remains in place.
        self.assertEqual(
            review_pr.decide_review_action(
                n_issues=0,
                m_suggestions=0,
                p_open_prior=1,
                has_undismissed_approval=False,
                has_active_human_changes_requested=False,
                has_active_agent_changes_requested=True,
            ),
            (None, "prior_agent_issues_still_open"),
        )
        # Dismissed agent CHANGES_REQUESTED with unresolved prior issues restores CHANGES_REQUESTED.
        self.assertEqual(
            review_pr.decide_review_action(
                n_issues=0,
                m_suggestions=0,
                p_open_prior=1,
                has_undismissed_approval=False,
                has_active_human_changes_requested=False,
                has_active_agent_changes_requested=False,
                has_dismissed_agent_changes_requested=True,
            ),
            ("REQUEST_CHANGES", "restore_dismissed_agent_block"),
        )
        # Never overwrite an undismissed approval even when prior_agent_issues appear open.
        self.assertEqual(
            review_pr.decide_review_action(
                n_issues=0,
                m_suggestions=0,
                p_open_prior=1,
                has_undismissed_approval=True,
                has_dismissed_agent_changes_requested=True,
            ),
            (None, "already_approved"),
        )
        self.assertEqual(
            review_pr.decide_review_action(
                n_issues=0,
                m_suggestions=1,
                p_open_prior=1,
                has_undismissed_approval=True,
            ),
            ("COMMENT", "already_approved_with_suggestions"),
        )
        self.assertEqual(
            review_pr.decide_review_action(
                n_issues=0,
                m_suggestions=1,
                p_open_prior=0,
                has_active_human_changes_requested=True,
            ),
            ("COMMENT", "human_block_with_suggestions"),
        )
        self.assertEqual(
            review_pr.decide_review_action(
                n_issues=0,
                m_suggestions=1,
                p_open_prior=1,
                has_active_agent_changes_requested=True,
            ),
            ("COMMENT", "prior_issues_open_with_suggestions"),
        )
        # No dismissed agent block -> stay silent rather than issuing spurious REQUEST_CHANGES.
        self.assertEqual(
            review_pr.decide_review_action(
                n_issues=0,
                m_suggestions=0,
                p_open_prior=1,
                has_undismissed_approval=False,
                has_active_human_changes_requested=False,
                has_active_agent_changes_requested=False,
                has_dismissed_agent_changes_requested=False,
            ),
            (None, "prior_agent_issues_still_open"),
        )
        self.assertEqual(
            review_pr.decide_review_action(
                n_issues=0,
                m_suggestions=0,
                p_open_prior=0,
                has_undismissed_approval=False,
                has_active_human_changes_requested=True,
                has_active_agent_changes_requested=False,
            ),
            (None, "blocked_by_human_changes_requested"),
        )

        # Prior-issue accounting enforces complete disjoint partition when preflight lists prior issues.
        preflight = {
            "pr": {"viewer_login": "reviewer", "head_sha": "abcdef1234567890", "mergeable": True, "mergeable_state": "clean"},
            "ci": {"all_passed": True},
            "prior_agent_issues": [{"id": "comment-77", "kind": "inline"}],
            "review_state": {
                "had_prior_agent_issues": True,
                "has_undismissed_approval": False,
                "has_active_human_changes_requested": False,
                "has_active_agent_changes_requested": True,
            },
            "diff_hunks": {"a.py": {"status": "modified", "can_inline": True, "right_hunks": [{"start": 1, "end": 10}]}},
        }
        omitted_prior = {
            "model": "claude-opus-5-5",
            "viewer_login": "reviewer",
            "head_sha": "abcdef1234567890",
            "findings": [],
        }
        res_omitted = review_pr.validate_and_render_draft(omitted_prior, preflight=preflight)
        self.assertFalse(res_omitted["valid"])
        self.assertIsNone(res_omitted["payload"])

        unknown_prior = {
            **omitted_prior,
            "still_open_prior_issue_ids": [],
            "resolved_prior_issue_ids": ["comment-77", "fake-id"],
        }
        self.assertFalse(review_pr.validate_and_render_draft(unknown_prior, preflight=preflight)["valid"])

        # Keeping prior issue open prevents APPROVE on re-review without duplicate posting.
        still_open = {
            **omitted_prior,
            "still_open_prior_issue_ids": ["comment-77"],
            "resolved_prior_issue_ids": [],
        }
        res_open = review_pr.validate_and_render_draft(still_open, preflight=preflight)
        self.assertTrue(res_open["valid"], res_open["errors"])
        self.assertEqual(res_open["action"], "noop")

        # Invalid severity fails validation even when decision matrix returns noop (--comment-only).
        bad_sev = {
            **omitted_prior,
            "still_open_prior_issue_ids": [],
            "resolved_prior_issue_ids": ["comment-77"],
            "findings": [{"severity": "bug", "path": "a.py", "line": 1, "cause": "Bad check.", "fix": "Fix check."}],
        }
        res_sev = review_pr.validate_and_render_draft(bad_sev, preflight=preflight, comment_only=True)
        self.assertFalse(res_sev["valid"])
        self.assertIsNone(res_sev["payload"])

        # Top 5 inline cap sorts Security/Bug ahead of Suggestion and folds excess.
        findings = [
            {
                "severity": "Suggestion",
                "path": "a.py",
                "line": i,
                "cause": f"Helper `{i}` allocates an extra list on each call.",
                "fix": "Iterate over the generator directly.",
            }
            for i in range(1, 6)
        ] + [
            {
                "severity": "Security",
                "path": "a.py",
                "line": 6,
                "cause": "Handler accepts unverified webhook signature.",
                "fix": "Validate the HMAC digest before decoding payload bytes.",
            },
            {
                "severity": "Bug",
                "path": "a.py",
                "line": 7,
                "cause": "Loop exits before flushing the trailing batch.",
                "fix": "Flush remaining records after the loop ends.",
            },
        ]
        rendered = review_pr.validate_and_render_draft(
            {
                "model": "claude-opus-5-5",
                "viewer_login": "reviewer",
                "head_sha": "abcdef1234567890",
                "still_open_prior_issue_ids": [],
                "resolved_prior_issue_ids": ["comment-77"],
                "findings": findings,
            },
            preflight=preflight,
        )
        self.assertTrue(rendered["valid"], rendered["errors"])
        self.assertEqual([c["line"] for c in rendered["payload"]["comments"]], [6, 7, 1, 2, 3])
        self.assertIn("- **Suggestion** (`a.py:4`): Helper `4`", rendered["payload"]["body"])

        clean_res = review_pr.validate_and_render_draft(
            {**omitted_prior, "still_open_prior_issue_ids": [], "resolved_prior_issue_ids": ["comment-77"]},
            preflight=preflight,
        )
        self.assertTrue(clean_res["valid"], clean_res["errors"])
        self.assertEqual(clean_res["event"], "APPROVE")
        self.assertIn("**Approved.** The new commit resolves prior issues.", clean_res["payload"]["body"])

    def test_validate_draft_prose_ste_rebase_secrets_and_redaction(self) -> None:
        base_draft = {
            "model": "claude-opus-5-5",
            "viewer_login": "reviewer",
            "head_sha": "abcdef1234567890",
            "findings": [
                {
                    "severity": "Bug",
                    "path": "web/" + "home/widgets/card.tsx",
                    "line": 10,
                    "cause": "Filter rejects ``!isDraft; ready`` tokens.",
                    "fix": "Accept the literal token prefix.",
                }
            ],
        }
        ok = review_pr.validate_and_render_draft(base_draft)
        self.assertTrue(ok["valid"], ok["errors"])
        self.assertEqual(ok["humanize_status"], "skipped_absent")

        secret_tok = "gh" + "p_" + ("A" * 16)
        secret_email = "dev@" + "company.io"
        secret_home = "/" + "Users" + "/alice/proj/app.toml"
        bad_cases = [
            ("custom_body", {"custom_body": f"{_banner()}\n\n**Approved.** Ok."}),
            ("em dash", {"cause": "Queue stalls \u2014 workers leak.", "fix": "Cancel tasks on exit."}),
            ("semicolon", {"cause": "Queue stalls; workers leak.", "fix": "Cancel tasks on exit."}),
            ("hedge", {"cause": "Queue might stall on reload.", "fix": "Cancel tasks on exit."}),
            ("filler", {"cause": "Lock ensures strict order.", "fix": "Acquire mutex first."}),
            ("non-imperative", {"cause": "Lock times out.", "fix": "You should release the mutex early."}),
            ("inline rebase", {"cause": "Migration index collides on main.", "fix": "Run `git rebase main` and renumber."}),
            ("cause rebase", {"cause": "This branch needs a rebase before merge.", "fix": "Sync branch with main."}),
            ("workstation path", {"cause": f"Config reads {secret_home} directly.", "fix": "Load path from env."}),
            ("email", {"cause": f"Config embeds {secret_email} directly.", "fix": "Remove email."}),
            ("token", {"cause": f"Test embeds {secret_tok} literal.", "fix": "Replace token with stub."}),
        ]
        for label, override in bad_cases:
            if "custom_body" in override:
                bad = {**base_draft, **override}
            else:
                bad = {**base_draft, "findings": [{**base_draft["findings"][0], **override}]}
            res = review_pr.validate_and_render_draft(bad)
            self.assertFalse(res["valid"], f"Expected failure for {label}")
            self.assertIsNone(res["payload"], f"Payload must be None on error for {label}")
            joined = "\n".join(res["errors"])
            self.assertNotIn(secret_tok, joined)
            self.assertNotIn(secret_email, joined)
            self.assertNotIn(secret_home, joined)
            if label in {"workstation path", "email", "token"}:
                self.assertEqual(res["humanize_status"], "skipped_secrets")

        rebase_ok = {
            **base_draft,
            "findings": [{**base_draft["findings"][0], "cause": "Branch drifted.", "fix": "Run `git rebase main` now."}],
        }
        self.assertTrue(review_pr.validate_and_render_draft(rebase_ok, allow_rebase_advice=True)["valid"])

    def test_humanize_version_sort_and_warning_reporting(self) -> None:
        cache_dir = Path(os.environ["HOME"]) / ".claude" / "plugins" / "cache" / "local" / "human-writing"
        v_old = cache_dir / "0.9.0" / "scripts" / "humanize.py"
        v_new = cache_dir / "0.10.0" / "scripts" / "humanize.py"
        v_old.parent.mkdir(parents=True)
        v_new.parent.mkdir(parents=True)
        v_old.write_text("raise SystemExit(9)\n", encoding="utf-8")
        v_new.write_text(
            f"#!{sys.executable}\nimport json\n"
            "print(json.dumps({'prose': [{'path': 'summary.md', 'hard': 0, 'warnings': 1, 'filler': 0, 'findings': ['warn']}]}))\n",
            encoding="utf-8",
        )
        os.environ.pop("REVIEW_PRS_HUMANIZE_SCRIPT", None)
        self.assertEqual(review_pr._find_humanize_script(), v_new)

        res = review_pr.validate_and_render_draft(
            {"model": "claude-opus-5-5", "viewer_login": "reviewer", "head_sha": "abcdef1234567890", "findings": []}
        )
        self.assertFalse(res["valid"])
        self.assertEqual(res["humanize_status"], "failed")
        self.assertIsNone(res["payload"])

    def test_git_preflight_ancestor_head_forkpoint_skew_and_closed_pr(self) -> None:
        bare = self.tmp_path / "origin.git"
        work = self.tmp_path / "work"
        seed = self.tmp_path / "seed"
        subprocess.run(["git", "init", "--bare", "-q", "-b", "main", str(bare)], check=True)
        subprocess.run(["git", "clone", "-q", str(bare), str(seed)], check=True)
        subprocess.run(["git", "-C", str(seed), "config", "user.name", "Test"], check=True)
        subprocess.run(["git", "-C", str(seed), "config", "user.email", "test@example.com"], check=True)
        (seed / "db" / "migrations").mkdir(parents=True)
        (seed / "db" / "migrations" / "0639_init.sql").write_text("CREATE TABLE t(id INT);\n", encoding="utf-8")
        subprocess.run(["git", "-C", str(seed), "add", "."], check=True)
        subprocess.run(["git", "-C", str(seed), "commit", "-q", "-m", "init"], check=True)
        subprocess.run(["git", "-C", str(seed), "push", "-q", "origin", "HEAD:refs/heads/main"], check=True)

        # Clone worker BEFORE main advances so worker HEAD sits behind origin/main (reused thread case).
        subprocess.run(["git", "clone", "-q", str(bare), str(work)], check=True)

        # PR branches off fork point 0639.
        subprocess.run(["git", "-C", str(seed), "checkout", "-q", "-b", "feat/pr"], check=True)
        (seed / "db" / "migrations" / "0640_pr.sql").write_text("ALTER TABLE t ADD COLUMN x INT;\n", encoding="utf-8")
        subprocess.run(["git", "-C", str(seed), "add", "."], check=True)
        subprocess.run(["git", "-C", str(seed), "commit", "-q", "-m", "pr migration"], check=True)
        head_sha = subprocess.check_output(["git", "-C", str(seed), "rev-parse", "HEAD"], text=True).strip()
        subprocess.run(["git", "-C", str(seed), "push", "-q", "origin", "HEAD:refs/pull/42/head"], check=True)

        # Advance main on bare remote with 0640_main.sql AND pass main_sha as GitHub base.sha!
        subprocess.run(["git", "-C", str(seed), "checkout", "-q", "main"], check=True)
        (seed / "db" / "migrations" / "0640_main.sql").write_text("ALTER TABLE t ADD COLUMN y INT;\n", encoding="utf-8")
        subprocess.run(["git", "-C", str(seed), "add", "."], check=True)
        subprocess.run(["git", "-C", str(seed), "commit", "-q", "-m", "main migration"], check=True)
        main_sha = subprocess.check_output(["git", "-C", str(seed), "rev-parse", "HEAD"], text=True).strip()
        subprocess.run(["git", "-C", str(seed), "push", "-q", "origin", "HEAD:refs/heads/main"], check=True)

        with mock.patch.object(review_pr, "validate_remote_url", return_value=True):
            skew = review_pr.run_git_preflight(
                work,
                "org/repo",
                42,
                "main",
                "main",
                main_sha,
                head_sha,
                {"db/migrations/0640_pr.sql"},
                upstream_remote="origin",
                verify_clean_head=True,
            )
            self.assertEqual(skew["commits_since_fork_point"], 1)
            self.assertEqual(skew["migration_or_schema_files_on_default"], ["db/migrations/0640_main.sql"])

            with self.assertRaises(review_pr.ReviewPrError) as mm_ctx:
                review_pr.run_git_preflight(
                    work, "org/repo", 42, "main", "main", main_sha, "0" * 40, set()
                )
            self.assertEqual(mm_ctx.exception.code, "head_sha_mismatch")
            self.assertEqual(mm_ctx.exception.exit_code, 3)

        # Closed PR skips git preflight cleanly even when git fetch would fail.
        closed_pr = {
            "number": 42,
            "html_url": "https://github.com/org/repo/pull/42",
            "title": "Closed PR",
            "state": "closed",
            "draft": False,
            "user": {"login": "colleague", "type": "User"},
            "base": {"ref": "deleted-base", "sha": main_sha, "repo": {"full_name": "org/repo"}},
            "head": {"sha": head_sha, "repo": {"full_name": "org/repo"}},
            "requested_reviewers": [],
        }
        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "api": {
                    "GET repos/org/repo": {"rc": 0, "stdout": json.dumps({"default_branch": "main"})},
                    "GET repos/org/repo/pulls/42": {"rc": 0, "stdout": json.dumps(closed_pr)},
                    "GET repos/org/repo/pulls/42/reviews": {"rc": 0, "stdout": "[[]]"},
                    "GET repos/org/repo/pulls/42/comments": {"rc": 0, "stdout": "[[]]"},
                    "GET repos/org/repo/issues/42/comments": {"rc": 0, "stdout": "[[]]"},
                    "GET repos/org/repo/issues/42/timeline": {"rc": 0, "stdout": "[[]]"},
                    "GET repos/org/repo/pulls/42/files": {"rc": 0, "stdout": "[[]]"},
                    f"GET repos/org/repo/commits/{head_sha}/check-runs": {"rc": 0, "stdout": json.dumps([{"check_runs": []}])},
                    f"GET repos/org/repo/commits/{head_sha}/status": {"rc": 0, "stdout": json.dumps({"total_count": 0, "state": "pending"})},
                },
            }
        )
        rc, stdout_text, _ = self._run_cli(
            ["preflight", "--repo", "org/repo", "--pr", "42", "--viewer", "reviewer", "--git-repo", str(work)]
        )
        self.assertEqual(rc, 0)
        snap_closed = json.loads(stdout_text)
        self.assertEqual(snap_closed["skip_reason"], "state_closed")
        self.assertIsNone(snap_closed["merge_skew"])

    def test_submit_required_flags_stale_drift_and_422_fallback(self) -> None:
        head_sha = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        base_sha = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        claims_dir = self.tmp_path / "claims"
        draft_path = self.tmp_path / "draft.json"
        draft_path.write_text(
            json.dumps(
                {
                    "model": "claude-opus-5-5",
                    "viewer_login": "reviewer",
                    "head_sha": head_sha,
                    "findings": [
                        {
                            "severity": "Bug",
                            "path": "src/lib.py",
                            "line": 2,
                            "cause": "Function returns None when flag is False.",
                            "fix": "Return empty list instead of None.",
                        }
                    ],
                }
            ),
            encoding="utf-8",
        )

        # CLI requires --inspected-* flags.
        with self.assertRaises(SystemExit) as parse_exc, redirect_stderr(io.StringIO()):
            review_pr.build_parser().parse_args(["submit", "--repo", "org/repo", "--pr", "42", "--viewer", "reviewer", "--input", str(draft_path)])
        self.assertEqual(parse_exc.exception.code, 2)

        pr_obj = {
            "number": 42,
            "html_url": "https://github.com/org/repo/pull/42",
            "title": "Fix parser",
            "state": "open",
            "draft": False,
            "user": {"login": "colleague", "type": "User"},
            "base": {"ref": "main", "sha": base_sha, "repo": {"full_name": "org/repo"}},
            "head": {"sha": head_sha, "repo": {"full_name": "org/repo"}},
            "requested_reviewers": [{"login": "reviewer"}],
            "auto_merge": None,
            "mergeable": True,
            "mergeable_state": "clean",
        }
        files_page = [[{"filename": "src/lib.py", "status": "modified", "patch": "@@ -1,1 +1,2 @@\n def f():\n+    return None\n"}]]
        empty_digest = self._digest_for()
        def_sha = "d" * 40
        base_api = {
            "GET repos/org/repo": {"rc": 0, "stdout": json.dumps({"default_branch": "main"})},
            "GET repos/org/repo/commits/main": {"rc": 0, "stdout": json.dumps({"sha": def_sha})},
            "GET repos/org/repo/pulls/42": {"rc": 0, "stdout": json.dumps(pr_obj)},
            "GET repos/org/repo/pulls/42/comments": {"rc": 0, "stdout": "[[]]"},
            "GET repos/org/repo/issues/42/comments": {"rc": 0, "stdout": "[[]]"},
            "GET repos/org/repo/issues/42/timeline": {"rc": 0, "stdout": "[[]]"},
            "GET repos/org/repo/pulls/42/files": {"rc": 0, "stdout": json.dumps(files_page)},
            f"GET repos/org/repo/commits/{head_sha}/check-runs": {"rc": 0, "stdout": json.dumps([{"check_runs": []}])},
            f"GET repos/org/repo/commits/{head_sha}/status": {"rc": 0, "stdout": json.dumps({"total_count": 0, "state": "pending"})},
        }
        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "api": {**base_api, "GET repos/org/repo/pulls/42/reviews": {"rc": 0, "stdout": "[[]]"}},
            }
        )

        # Draft head mismatch exits 3 immediately without posting.
        rc_mismatch, _, err_mismatch = self._run_cli(
            [
                "submit",
                "--repo", "org/repo",
                "--pr", "42",
                "--viewer", "reviewer",
                "--input", str(draft_path),
                "--inspected-base-ref", "main",
                "--inspected-base-sha", base_sha,
                "--inspected-head-sha", "9" * 40,
                "--inspected-default-sha", def_sha,
                "--inspected-comments-digest", empty_digest,
                "--claims-dir", str(claims_dir),
            ]
        )
        self.assertEqual(rc_mismatch, 3)
        self.assertEqual(json.loads(err_mismatch)["error"], "draft_head_mismatch")

        # Retargeted base_ref exits 3 cleanly.
        rc_ref, _, err_ref = self._run_cli(
            [
                "submit",
                "--repo", "org/repo",
                "--pr", "42",
                "--viewer", "reviewer",
                "--input", str(draft_path),
                "--inspected-base-ref", "release",
                "--inspected-base-sha", base_sha,
                "--inspected-head-sha", head_sha,
                "--inspected-default-sha", def_sha,
                "--inspected-comments-digest", empty_digest,
                "--claims-dir", str(claims_dir),
            ]
        )
        self.assertEqual(rc_ref, 3)
        self.assertEqual(json.loads(err_ref)["error"], "stale_base_ref")

        # HTTP 422 message mentioning "503" still runs anchor fold retry and clears comments key.
        anchor_422_err = json.dumps(
            {
                "status": "422",
                "message": "Unprocessable Entity",
                "errors": [{"field": "line", "message": "line 503 out of bounds"}],
            }
        )
        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "api": base_api,
                "api_queues": {
                    "GET repos/org/repo/pulls/42/reviews": [{"rc": 0, "stdout": "[[]]"} for _ in range(6)],
                    "POST repos/org/repo/pulls/42/reviews": [
                        {"rc": 1, "stdout": anchor_422_err, "stderr": "gh: Unprocessable Entity (HTTP 422)"},
                        {"rc": 0, "stdout": json.dumps({"id": 999, "html_url": "https://github.com/org/repo/pull/42#pullrequestreview-999"})},
                    ],
                },
            }
        )
        rc_fold, out_fold, _ = self._run_cli(
            [
                "submit",
                "--repo", "org/repo",
                "--pr", "42",
                "--viewer", "reviewer",
                "--input", str(draft_path),
                "--inspected-base-ref", "main",
                "--inspected-base-sha", base_sha,
                "--inspected-head-sha", head_sha,
                "--inspected-default-sha", def_sha,
                "--inspected-comments-digest", empty_digest,
                "--claims-dir", str(claims_dir),
            ]
        )
        self.assertEqual(rc_fold, 0)
        self.assertEqual(json.loads(out_fold)["action"], "submitted_folded_fallback")
        posts = self._read_state()["post_payloads"]
        self.assertEqual(len(posts), 2)
        self.assertNotIn("comments", posts[1]["payload"])
        self.assertIn("- **Bug** (`src/lib.py:2`):", posts[1]["payload"]["body"])

        # Non-anchor 422 releases in-flight claim cleanly.
        head_sha_3 = "cccccccccccccccccccccccccccccccccccccccc"
        draft_path3 = self.tmp_path / "draft3.json"
        draft_path3.write_text(
            json.dumps({"model": "claude-opus-5-5", "viewer_login": "reviewer", "head_sha": head_sha_3, "findings": []}),
            encoding="utf-8",
        )
        pr_obj_3 = {**pr_obj, "head": {"sha": head_sha_3, "repo": {"full_name": "org/repo"}}}
        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "api": {
                    **base_api,
                    "GET repos/org/repo/pulls/42": {"rc": 0, "stdout": json.dumps(pr_obj_3)},
                    "GET repos/org/repo/pulls/42/reviews": {"rc": 0, "stdout": "[[]]"},
                    f"GET repos/org/repo/commits/{head_sha_3}/check-runs": {"rc": 0, "stdout": json.dumps([{"check_runs": []}])},
                    f"GET repos/org/repo/commits/{head_sha_3}/status": {"rc": 0, "stdout": json.dumps({"total_count": 0, "state": "pending"})},
                    "POST repos/org/repo/pulls/42/reviews": {
                        "rc": 1,
                        "stdout": json.dumps({"status": "422", "message": "User already has a pending review"}),
                        "stderr": "gh: Unprocessable Entity (HTTP 422)",
                    },
                },
            }
        )
        rc3, _, _ = self._run_cli(
            [
                "submit",
                "--repo", "org/repo",
                "--pr", "42",
                "--viewer", "reviewer",
                "--input", str(draft_path3),
                "--inspected-base-ref", "main",
                "--inspected-base-sha", base_sha,
                "--inspected-head-sha", head_sha_3,
                "--inspected-default-sha", def_sha,
                "--inspected-comments-digest", empty_digest,
                "--claims-dir", str(claims_dir),
            ]
        )
        self.assertEqual(rc3, 1)
        claim_path_3 = review_pr._claim_dir_path(claims_dir, "org/repo", 42, "reviewer", head_sha_3)
        self.assertFalse(claim_path_3.exists())

    def test_canonical_claim_fencing_noop_ledger_and_reconcile(self) -> None:
        head_sha = "1212121212121212121212121212121212121212"
        base_sha = "3434343434343434343434343434343434343434"
        claims_dir = self.tmp_path / "claims"
        draft_path = self.tmp_path / "draft_clean.json"
        draft_path.write_text(
            json.dumps({"model": "claude-opus-5-5", "viewer_login": "reviewer", "head_sha": head_sha, "findings": []}),
            encoding="utf-8",
        )
        pr_obj = {
            "number": 55,
            "html_url": "https://github.com/org/repo/pull/55",
            "title": "Clean PR",
            "state": "open",
            "draft": False,
            "user": {"login": "colleague", "type": "User"},
            "base": {"ref": "main", "sha": base_sha, "repo": {"full_name": "org/repo"}},
            "head": {"sha": head_sha, "repo": {"full_name": "org/repo"}},
            "requested_reviewers": [{"login": "reviewer"}],
            "auto_merge": None,
            "mergeable": True,
            "mergeable_state": "clean",
        }
        def_sha = "d" * 40
        shared_api = {
            "GET repos/org/repo": {"rc": 0, "stdout": json.dumps({"default_branch": "main"})},
            "GET repos/org/repo/commits/main": {"rc": 0, "stdout": json.dumps({"sha": def_sha})},
            "GET repos/org/repo/pulls/55": {"rc": 0, "stdout": json.dumps(pr_obj)},
            "GET repos/org/repo/pulls/55/comments": {"rc": 0, "stdout": "[[]]"},
            "GET repos/org/repo/issues/55/comments": {"rc": 0, "stdout": "[[]]"},
            "GET repos/org/repo/issues/55/timeline": {"rc": 0, "stdout": "[[]]"},
            "GET repos/org/repo/pulls/55/files": {"rc": 0, "stdout": "[[]]"},
            f"GET repos/org/repo/commits/{head_sha}/check-runs": {"rc": 0, "stdout": json.dumps([{"check_runs": []}])},
            f"GET repos/org/repo/commits/{head_sha}/status": {"rc": 0, "stdout": json.dumps({"total_count": 0, "state": "pending"})},
        }

        # Two workers running --rereview without nonce serialize onto one canonical claim directory.
        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "api": {**shared_api, "GET repos/org/repo/pulls/55/reviews": {"rc": 0, "stdout": "[[]]"}},
            }
        )
        a1, c1, tok1, r1 = review_pr.acquire_claim(
            claims_dir, "org/repo", 55, "reviewer", head_sha, "rereview:manual", thread_id="t1"
        )
        a2, _, _, r2 = review_pr.acquire_claim(
            claims_dir, "org/repo", 55, "reviewer", head_sha, "rereview:manual", thread_id="t2"
        )
        self.assertTrue(a1, r1)
        self.assertFalse(a2)
        self.assertEqual(r2, "active_claim_exists")

        # Stale takeover revokes first worker ownership via verify_claim_ownership.
        review_pr._write_owner_data(
            c1,
            {
                "attempt_token": tok1,
                "attempt_id": "rereview:manual",
                "created_at": time.time() - 4000,
                "state": "in_flight",
                "completed_attempts": [],
            },
        )
        a3, c3, tok3, _ = review_pr.acquire_claim(
            claims_dir, "org/repo", 55, "reviewer", head_sha, "rereview:manual", thread_id="t3"
        )
        self.assertTrue(a3)
        with self.assertRaises(review_pr.ReviewPrError) as lost_ctx:
            review_pr.verify_claim_ownership(c1, tok1)
        self.assertEqual(lost_ctx.exception.code, "claim_lost")
        review_pr.release_claim_if_owned(c3, tok3)

        # Prior DISMISSED review on head_sha allows --rereview to attempt APPROVE.
        old_rev = {
            "id": 100,
            "user": {"login": "reviewer"},
            "commit_id": head_sha,
            "state": "DISMISSED",
            "submitted_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - 7200)),
            "body": f"{_banner()}\n\n**Approved.** Ready.",
        }
        digest_old = self._digest_for(reviews=[old_rev])
        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "api": {
                    **shared_api,
                    "GET repos/org/repo/pulls/55/reviews": {"rc": 0, "stdout": json.dumps([[old_rev]])},
                    "POST repos/org/repo/pulls/55/reviews": {"rc": 1, "stderr": "gh: Bad Gateway (HTTP 502)"},
                },
            }
        )
        rc_unc, _, _ = self._run_cli(
            [
                "submit",
                "--repo", "org/repo",
                "--pr", "55",
                "--viewer", "reviewer",
                "--input", str(draft_path),
                "--inspected-base-ref", "main",
                "--inspected-base-sha", base_sha,
                "--inspected-head-sha", head_sha,
                "--inspected-default-sha", def_sha,
                "--inspected-comments-digest", digest_old,
                "--rereview",
                "--batch-nonce", "b1",
                "--claims-dir", str(claims_dir),
            ]
        )
        self.assertEqual(rc_unc, 1)
        self.assertEqual(review_pr._read_owner_data(c1)["state"], "uncertain")

        # 502 with matching new review ID + fresh submitted_at reconciles cleanly to submitted_reconciled.
        now_iso = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        new_rev = {
            "id": 200,
            "user": {"login": "reviewer"},
            "commit_id": head_sha,
            "state": "APPROVED",
            "submitted_at": now_iso,
            "body": f"{_banner()}\n\n**Approved.** This review found zero code issues at `{head_sha[:7]}`.",
        }
        shutil.rmtree(c1)
        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "api": {
                    **shared_api,
                    "POST repos/org/repo/pulls/55/reviews": {"rc": 1, "stderr": "gh: Bad Gateway (HTTP 502)"},
                },
                "api_queues": {
                    "GET repos/org/repo/pulls/55/reviews": [
                        {"rc": 0, "stdout": json.dumps([[old_rev]])},
                        {"rc": 0, "stdout": json.dumps([[old_rev]])},
                        {"rc": 0, "stdout": json.dumps([[old_rev]])},
                        {"rc": 0, "stdout": json.dumps([[old_rev, new_rev]])},
                    ]
                },
            }
        )
        rc_rec, out_rec, _ = self._run_cli(
            [
                "submit",
                "--repo", "org/repo",
                "--pr", "55",
                "--viewer", "reviewer",
                "--input", str(draft_path),
                "--inspected-base-ref", "main",
                "--inspected-base-sha", base_sha,
                "--inspected-head-sha", head_sha,
                "--inspected-default-sha", def_sha,
                "--inspected-comments-digest", digest_old,
                "--rereview",
                "--batch-nonce", "b2",
                "--claims-dir", str(claims_dir),
            ]
        )
        self.assertEqual(rc_rec, 0)
        self.assertEqual(json.loads(out_rec)["action"], "submitted_reconciled")
        owner_done = review_pr._read_owner_data(c1)
        self.assertEqual(owner_done["state"], "landed")
        self.assertIn("rereview:b2", owner_done["completed_attempts"])

        # Completed noop recorded in claim suppresses repeated discover eligibility for same attempt.
        review_pr.mark_claim_completed(c1, owner_done["attempt_token"], "rereview:b3", state="noop")
        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "api": {**shared_api, "GET repos/org/repo/pulls/55/reviews": {"rc": 0, "stdout": json.dumps([[old_rev]])}},
            }
        )
        snap_done = review_pr.fetch_pr_snapshot(
            "org/repo", 55, "reviewer", ["reviewer"], rereview=True, batch_nonce="b3", claims_root=claims_dir
        )
        self.assertFalse(snap_done["eligible"])
        self.assertEqual(snap_done["skip_reason"], "already_completed_rereview:b3")

    def test_discover_cli_validate_cli_and_ci_summary(self) -> None:
        self.assertTrue(
            review_pr.summarize_ci(
                [{"status": "completed", "conclusion": "success"}, {"status": "completed", "conclusion": "skipped"}],
                {"total_count": 0, "state": "pending"},
            )["all_passed"]
        )
        self.assertFalse(
            review_pr.summarize_ci(
                [{"status": "completed", "conclusion": "failure"}],
                {"total_count": 0, "state": "pending"},
            )["all_passed"]
        )
        self.assertFalse(
            review_pr.summarize_ci([], {"total_count": 1, "state": "pending"})["all_passed"]
        )

        head_sha = "dddddddddddddddddddddddddddddddddddddddd"
        base_sha = "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
        pr_base = {
            "html_url": "https://github.com/org/repo/pull/7",
            "title": "Human change",
            "state": "open",
            "draft": False,
            "user": {"login": "colleague", "type": "User"},
            "base": {"ref": "main", "sha": base_sha, "repo": {"full_name": "org/repo"}},
            "head": {"sha": head_sha, "repo": {"full_name": "org/repo"}},
            "requested_reviewers": [],
            "auto_merge": None,
            "mergeable": True,
            "mergeable_state": "clean",
        }
        pr_own = {**pr_base, "number": 8, "user": {"login": "acct1", "type": "User"}}
        pr_draft = {**pr_base, "number": 9, "draft": True}
        pr_pending = {**pr_base, "number": 10}
        pr_ok = {**pr_base, "number": 7, "requested_reviewers": [{"login": "acct2"}]}

        # Multi-account search_by_token + skips + snapshot_error resilience.
        self._init_gh(
            {
                "auth_logins": ["acct1", "acct2"],
                "tokens": {"acct1": "t1", "acct2": "t2"},
                "user_by_token": {"t1": "acct1", "t2": "acct2"},
                "search_by_token": {
                    "t1": {"rc": 0, "stdout": json.dumps([
                        {"repository": {"nameWithOwner": "org/repo"}, "number": 7},
                        {"repository": {"nameWithOwner": "org/repo"}, "number": 8},
                    ])},
                    "t2": {"rc": 0, "stdout": json.dumps([
                        {"repository": {"nameWithOwner": "org/repo"}, "number": 7},
                        {"repository": {"nameWithOwner": "org/repo"}, "number": 9},
                        {"repository": {"nameWithOwner": "org/repo"}, "number": 10},
                        {"repository": {"nameWithOwner": "org/repo"}, "number": 11},
                    ])},
                },
                "api": {
                    "GET repos/org/repo": {"rc": 0, "stdout": json.dumps({"default_branch": "main", "permissions": {"pull": True, "triage": True}})},
                    "GET repos/org/repo/pulls/7": {"rc": 0, "stdout": json.dumps(pr_ok)},
                    "GET repos/org/repo/pulls/8": {"rc": 0, "stdout": json.dumps(pr_own)},
                    "GET repos/org/repo/pulls/9": {"rc": 0, "stdout": json.dumps(pr_draft)},
                    "GET repos/org/repo/pulls/10": {"rc": 0, "stdout": json.dumps(pr_pending)},
                    "GET repos/org/repo/pulls/11": {"rc": 1, "stderr": "gh: Internal Error (HTTP 500)"},
                    "GET repos/org/repo/pulls/7/reviews": {"rc": 0, "stdout": "[[]]"},
                    "GET repos/org/repo/pulls/8/reviews": {"rc": 0, "stdout": "[[]]"},
                    "GET repos/org/repo/pulls/9/reviews": {"rc": 0, "stdout": "[[]]"},
                    "GET repos/org/repo/pulls/10/reviews": {"rc": 0, "stdout": json.dumps([[{"id": 1, "user": {"login": "acct2"}, "state": "PENDING"}]])},
                    **{
                        f"GET repos/org/repo/{ep}": {"rc": 0, "stdout": "[[]]"}
                        for n in (7, 8, 9, 10)
                        for ep in (f"pulls/{n}/comments", f"issues/{n}/comments", f"issues/{n}/timeline", f"pulls/{n}/files")
                    },
                    f"GET repos/org/repo/commits/{head_sha}/check-runs": {"rc": 0, "stdout": json.dumps([{"check_runs": []}])},
                    f"GET repos/org/repo/commits/{head_sha}/status": {"rc": 0, "stdout": json.dumps({"total_count": 0, "state": "pending"})},
                },
            }
        )
        rc_disc, out_disc, _ = self._run_cli(["discover", "--repo", "org/repo"])
        self.assertEqual(rc_disc, 0)
        parsed = json.loads(out_disc)
        self.assertEqual([e["number"] for e in parsed["eligible"]], [7])
        self.assertEqual(parsed["eligible"][0]["viewer_login"], "acct2")
        skip_map = {s["number"]: s["reason"] for s in parsed["skipped"]}
        self.assertEqual(skip_map, {8: "own_pr", 9: "draft", 10: "pending_draft_review", 11: "snapshot_error:gh_api_error"})

        # Failed permission probe defers cleanly instead of crowning another account.
        self._init_gh(
            {
                "auth_logins": ["acct1", "acct2"],
                "tokens": {"acct1": "t1", "acct2": "t2"},
                "user_by_token": {"t1": "acct1", "t2": "acct2"},
                "api_by_token": {
                    "t1:GET repos/org/repo": {"rc": 1, "stderr": "HTTP 502"},
                    "t2:GET repos/org/repo": {"rc": 0, "stdout": json.dumps({"permissions": {"triage": True}})},
                },
                "api": {
                    "GET repos/org/repo/pulls/7": {"rc": 0, "stdout": json.dumps({**pr_base, "number": 7})},
                },
            }
        )
        rc_p, out_p, _ = self._run_cli(["discover", "--repo", "org/repo", "--explicit", "7"])
        self.assertEqual(rc_p, 0)
        self.assertEqual(json.loads(out_p)["skipped"][0]["reason"], "permission_probe_failed")

        # Single read-only login binds explicitly without push/triage permission.
        self._init_gh(
            {
                "auth_logins": ["solo"],
                "tokens": {"solo": "t_solo"},
                "user_by_token": {"t_solo": "solo"},
                "api": {
                    "GET repos/org/repo": {"rc": 0, "stdout": json.dumps({"default_branch": "main", "permissions": {"pull": True}})},
                    "GET repos/org/repo/pulls/7": {"rc": 0, "stdout": json.dumps({**pr_base, "number": 7})},
                    "GET repos/org/repo/pulls/7/reviews": {"rc": 0, "stdout": "[[]]"},
                    "GET repos/org/repo/pulls/7/comments": {"rc": 0, "stdout": "[[]]"},
                    "GET repos/org/repo/issues/7/comments": {"rc": 0, "stdout": "[[]]"},
                    "GET repos/org/repo/issues/7/timeline": {"rc": 0, "stdout": "[[]]"},
                    "GET repos/org/repo/pulls/7/files": {"rc": 0, "stdout": "[[]]"},
                    f"GET repos/org/repo/commits/{head_sha}/check-runs": {"rc": 0, "stdout": json.dumps([{"check_runs": []}])},
                    f"GET repos/org/repo/commits/{head_sha}/status": {"rc": 0, "stdout": json.dumps({"total_count": 0, "state": "pending"})},
                },
            }
        )
        rc_solo, out_solo, _ = self._run_cli(["discover", "--repo", "org/repo", "--explicit", "7"])
        self.assertEqual(rc_solo, 0)
        self.assertEqual(json.loads(out_solo)["eligible"][0]["viewer_login"], "solo")

        # validate-draft CLI subcommand exits 0 on valid draft and 2 on invalid draft.
        draft_file = self.tmp_path / "cli_draft.json"
        draft_file.write_text(
            json.dumps({"model": "claude-opus-5-5", "viewer_login": "solo", "head_sha": head_sha, "findings": []}),
            encoding="utf-8",
        )
        rc_val, out_val, _ = self._run_cli(["validate-draft", "--input", str(draft_file)])
        self.assertEqual(rc_val, 0)
        self.assertTrue(json.loads(out_val)["valid"])
        draft_file.write_text(json.dumps({"model": "<model>", "viewer_login": "solo", "head_sha": head_sha, "findings": []}), encoding="utf-8")
        rc_bad, out_bad, _ = self._run_cli(["validate-draft", "--input", str(draft_file)])
        self.assertEqual(rc_bad, 2)
        self.assertIsNone(json.loads(out_bad)["payload"])

    @staticmethod
    def _digest_for(
        *,
        reviews: list[dict] | None = None,
        review_comments: list[dict] | None = None,
        issue_comments: list[dict] | None = None,
        viewer: str = "reviewer",
    ) -> str:
        _, existing = review_pr.extract_comment_context(
            reviews or [], review_comments or [], issue_comments or [], viewer
        )
        return review_pr._compute_comments_digest(existing, reviews)

    def _pr_shared_api(
        self,
        repo: str,
        pr_num: int,
        head_sha: str,
        base_sha: str,
        *,
        default_branch: str = "main",
        default_sha: str | None = "d" * 40,
        reviews: list[dict] | None = None,
        review_comments: list[dict] | None = None,
        issue_comments: list[dict] | None = None,
        timeline: list[dict] | None = None,
        files: list[dict] | None = None,
        requested_reviewers: list[dict] | None = None,
    ) -> dict[str, dict]:
        pr_obj = {
            "number": pr_num,
            "html_url": f"https://github.com/{repo}/pull/{pr_num}",
            "title": "Regression fixture",
            "state": "open",
            "draft": False,
            "user": {"login": "colleague", "type": "User"},
            "base": {"ref": default_branch, "sha": base_sha, "repo": {"full_name": repo}},
            "head": {"sha": head_sha, "repo": {"full_name": repo}},
            "requested_reviewers": requested_reviewers if requested_reviewers is not None else [{"login": "reviewer"}],
            "auto_merge": None,
            "mergeable": True,
            "mergeable_state": "clean",
        }
        api: dict[str, dict] = {
            f"GET repos/{repo}": {"rc": 0, "stdout": json.dumps({"default_branch": default_branch})},
            f"GET repos/{repo}/pulls/{pr_num}": {"rc": 0, "stdout": json.dumps(pr_obj)},
            f"GET repos/{repo}/pulls/{pr_num}/reviews": {"rc": 0, "stdout": json.dumps([reviews or []])},
            f"GET repos/{repo}/pulls/{pr_num}/comments": {"rc": 0, "stdout": json.dumps([review_comments or []])},
            f"GET repos/{repo}/issues/{pr_num}/comments": {"rc": 0, "stdout": json.dumps([issue_comments or []])},
            f"GET repos/{repo}/issues/{pr_num}/timeline": {"rc": 0, "stdout": json.dumps([timeline or []])},
            f"GET repos/{repo}/pulls/{pr_num}/files": {"rc": 0, "stdout": json.dumps([files or []])},
            f"GET repos/{repo}/commits/{head_sha}/check-runs": {"rc": 0, "stdout": json.dumps([{"check_runs": []}])},
            f"GET repos/{repo}/commits/{head_sha}/status": {"rc": 0, "stdout": json.dumps({"total_count": 0, "state": "pending"})},
        }
        if default_sha is not None:
            api[f"GET repos/{repo}/commits/{default_branch}"] = {"rc": 0, "stdout": json.dumps({"sha": default_sha})}
        return api

    def test_rereview_after_landed_initial_and_discover_dedup(self) -> None:
        head_sha = "1111222233334444555566667777888899990000"
        base_sha = "aaaa222233334444555566667777888899990000"
        claims_dir = self.tmp_path / "claims"
        draft_path = self.tmp_path / "draft.json"
        draft_path.write_text(
            json.dumps({"model": "claude-opus-5-5", "viewer_login": "reviewer", "head_sha": head_sha, "findings": []}),
            encoding="utf-8",
        )
        old_rev = {
            "id": 101,
            "user": {"login": "reviewer"},
            "commit_id": head_sha,
            "state": "APPROVED",
            "submitted_at": "2026-12-01T09:00:00Z",
            "body": f"{_banner()}\n\n**Approved.** Ready.",
        }
        dismissed_rev = {**old_rev, "state": "DISMISSED"}
        shared = self._pr_shared_api("org/repo", 60, head_sha, base_sha, reviews=[old_rev])
        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "api": {
                    **shared,
                    "GET repos/org/repo/pulls/60/reviews": {"rc": 0, "stdout": "[[]]"},
                    "POST repos/org/repo/pulls/60/reviews": {"rc": 0, "stdout": json.dumps({"id": 101})},
                },
            }
        )
        def_sha = "d" * 40
        empty_digest = self._digest_for()
        rc_init, _, _ = self._run_cli(
            [
                "submit",
                "--repo", "org/repo",
                "--pr", "60",
                "--viewer", "reviewer",
                "--input", str(draft_path),
                "--inspected-base-ref", "main",
                "--inspected-base-sha", base_sha,
                "--inspected-head-sha", head_sha,
                "--inspected-default-sha", def_sha,
                "--inspected-comments-digest", empty_digest,
                "--claims-dir", str(claims_dir),
            ]
        )
        self.assertEqual(rc_init, 0)

        # After initial approval was dismissed and --rereview --batch-nonce b1 runs, initial's review must NOT suppress b1.
        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "api": {
                    **shared,
                    "GET repos/org/repo/pulls/60/reviews": {"rc": 0, "stdout": json.dumps([[dismissed_rev]])},
                    "POST repos/org/repo/pulls/60/reviews": {"rc": 0, "stdout": json.dumps({"id": 102})},
                },
            }
        )
        rc_re, out_re, err_re = self._run_cli(
            [
                "submit",
                "--repo", "org/repo",
                "--pr", "60",
                "--viewer", "reviewer",
                "--input", str(draft_path),
                "--inspected-base-ref", "main",
                "--inspected-base-sha", base_sha,
                "--inspected-head-sha", head_sha,
                "--inspected-default-sha", def_sha,
                "--inspected-comments-digest", self._digest_for(reviews=[dismissed_rev]),
                "--rereview",
                "--batch-nonce", "b1",
                "--claims-dir", str(claims_dir),
            ]
        )
        self.assertEqual(rc_re, 0, err_re)
        self.assertEqual(json.loads(out_re)["action"], "submitted")
        self.assertEqual(json.loads(out_re)["review_id"], 102)

        # discover --rereview --batch-nonce b1 now sees completed_attempts contains rereview:b1 and skips it.
        rc_d, out_d, _ = self._run_cli(
            [
                "discover",
                "--repo", "org/repo",
                "--explicit", "60",
                "--rereview",
                "--batch-nonce", "b1",
                "--claims-dir", str(claims_dir),
            ]
        )
        self.assertEqual(rc_d, 0)
        parsed_d = json.loads(out_d)
        self.assertEqual(parsed_d["eligible"], [])
        self.assertEqual(parsed_d["skipped"][0]["reason"], "already_completed_rereview:b1")

    def test_dismissed_approval_dual_reviews_code_fence_excerpt_and_comment_only_noop(self) -> None:
        head_old = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        head_new = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        base_sha = "cccccccccccccccccccccccccccccccccccccccc"
        dismissed_clean_approval = {
            "id": 10,
            "user": {"login": "reviewer"},
            "commit_id": head_old,
            "state": "DISMISSED",
            "submitted_at": "2026-12-01T08:00:00Z",
            "body": f"{_banner()}\n\n**Approved.** The pull request is ready to merge at `aaaaaaa`.",
        }
        hist = review_pr.evaluate_review_history([dismissed_clean_approval], [], [], "reviewer", head_new)
        self.assertFalse(hist["had_prior_agent_issues"])
        clean_after_push = review_pr.validate_and_render_draft(
            {"model": "claude-opus-5-5", "viewer_login": "reviewer", "head_sha": head_new, "findings": []},
            preflight={
                "pr": {"viewer_login": "reviewer", "head_sha": head_new, "mergeable": True, "mergeable_state": "clean"},
                "ci": {"all_passed": True},
                "review_state": hist,
                "prior_agent_issues": [],
                "existing_comments": [],
                "diff_hunks": {},
            },
        )
        self.assertTrue(clean_after_push["valid"])
        self.assertIn("ready to merge at `bbbbbbb`", clean_after_push["payload"]["body"])
        self.assertNotIn("resolves prior issues", clean_after_push["payload"]["body"])

        # Same-head inline review plus second body-only CHANGES_REQUESTED review retain both issues, stripping trailing fences.
        rev_inline = {
            "id": 21,
            "user": {"login": "reviewer"},
            "commit_id": head_old,
            "state": "CHANGES_REQUESTED",
            "submitted_at": "2026-12-01T09:00:00Z",
            "body": f"{_banner()}\n\n**Changes requested.** This review found 1 issue at `aaaaaaa`.",
        }
        rev_body_only = {
            "id": 22,
            "user": {"login": "reviewer"},
            "commit_id": head_old,
            "state": "CHANGES_REQUESTED",
            "submitted_at": "2026-12-01T09:05:00Z",
            "body": f"{_banner()}\n\n**Changes requested.** Handle nil config safely.\n\n```go\nif cfg == nil {{ return }}\n```",
        }
        inline_c = {
            "id": 301,
            "pull_request_review_id": 21,
            "user": {"login": "reviewer"},
            "original_commit_id": head_old,
            "path": "a.go",
            "line": 12,
            "body": f"{_banner()}\n\n**Bug.** Nil panic occurs.\n\n```go\nreturn err\n```",
        }
        prior_issues, existing = review_pr.extract_comment_context(
            [rev_inline, rev_body_only], [inline_c], [], "reviewer"
        )
        self.assertEqual(len(existing), 3)
        self.assertEqual([p["id"] for p in prior_issues], ["comment-301", "review-22-general"])
        self.assertEqual(prior_issues[0]["excerpt"], "**Bug.** Nil panic occurs.")
        self.assertNotIn("```", prior_issues[0]["excerpt"])
        self.assertEqual(review_pr._prose_excerpt("**Note.** Summary only.\n\n```py\nx = 1\n```"), "**Note.** Summary only.")

        # Non-string cause or path fails cleanly with valid=False instead of AttributeError/TypeError.
        bad_types = review_pr.validate_and_render_draft(
            {
                "model": "claude-opus-5-5",
                "viewer_login": "reviewer",
                "head_sha": head_new,
                "findings": [{"severity": "Bug", "path": 456, "line": 1, "cause": 123, "fix": "Fix it."}],
            }
        )
        self.assertFalse(bad_types["valid"])
        self.assertTrue(any("path" in e.lower() for e in bad_types["errors"]))

        # --comment-only noop does not block a later normal APPROVE on the same head.
        claims_dir = self.tmp_path / "claims"
        draft_path = self.tmp_path / "draft_co.json"
        draft_path.write_text(
            json.dumps({"model": "claude-opus-5-5", "viewer_login": "reviewer", "head_sha": head_new, "findings": []}),
            encoding="utf-8",
        )
        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "api": {
                    **self._pr_shared_api("org/repo", 70, head_new, base_sha),
                    "POST repos/org/repo/pulls/70/reviews": {"rc": 0, "stdout": json.dumps({"id": 700})},
                },
            }
        )
        empty_digest = self._digest_for()
        def_sha = "d" * 40
        rc_co, out_co, _ = self._run_cli(
            [
                "submit",
                "--repo", "org/repo",
                "--pr", "70",
                "--viewer", "reviewer",
                "--input", str(draft_path),
                "--inspected-base-ref", "main",
                "--inspected-base-sha", base_sha,
                "--inspected-head-sha", head_new,
                "--inspected-default-sha", def_sha,
                "--inspected-comments-digest", empty_digest,
                "--comment-only",
                "--claims-dir", str(claims_dir),
            ]
        )
        self.assertEqual(rc_co, 0)
        self.assertEqual(json.loads(out_co)["reason"], "comment_only_zero_findings")
        snap_co = review_pr.fetch_pr_snapshot(
            "org/repo", 70, "reviewer", ["reviewer"], comment_only=True, claims_root=claims_dir
        )
        self.assertFalse(snap_co["eligible"])
        self.assertEqual(snap_co["skip_reason"], "already_completed_initial:comment-only")

        rc_norm, out_norm, err_norm = self._run_cli(
            [
                "submit",
                "--repo", "org/repo",
                "--pr", "70",
                "--viewer", "reviewer",
                "--input", str(draft_path),
                "--inspected-base-ref", "main",
                "--inspected-base-sha", base_sha,
                "--inspected-head-sha", head_new,
                "--inspected-default-sha", def_sha,
                "--inspected-comments-digest", empty_digest,
                "--claims-dir", str(claims_dir),
            ]
        )
        self.assertEqual(rc_norm, 0, err_norm)
        self.assertEqual(json.loads(out_norm)["event"], "APPROVE")

    def test_human_block_dismissal_restore_agent_block_and_req_strict_timestamp(self) -> None:
        head_sha = "1234567890abcdef1234567890abcdef12345678"
        base_sha = "abcdef1234567890abcdef1234567890abcdef12"
        claims_dir = self.tmp_path / "claims"
        human_rev = {
            "id": 77,
            "user": {"login": "reviewer"},
            "commit_id": head_sha,
            "state": "CHANGES_REQUESTED",
            "submitted_at": "2026-12-01T08:00:00Z",
            "body": "Please fix error handling.",
        }
        # Human block causes noop, and dismissing it reopens eligibility automatically.
        draft_path = self.tmp_path / "draft_hb.json"
        draft_path.write_text(
            json.dumps({"model": "claude-opus-5-5", "viewer_login": "reviewer", "head_sha": head_sha, "findings": []}),
            encoding="utf-8",
        )
        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "api": {
                    **self._pr_shared_api("org/repo", 71, head_sha, base_sha, reviews=[human_rev]),
                    "POST repos/org/repo/pulls/71/reviews": {"rc": 0, "stdout": json.dumps({"id": 710})},
                },
            }
        )
        def_sha = "d" * 40
        human_digest = self._digest_for(reviews=[human_rev])
        rc_noop, out_noop, _ = self._run_cli(
            [
                "submit",
                "--repo", "org/repo",
                "--pr", "71",
                "--viewer", "reviewer",
                "--input", str(draft_path),
                "--inspected-base-ref", "main",
                "--inspected-base-sha", base_sha,
                "--inspected-head-sha", head_sha,
                "--inspected-default-sha", def_sha,
                "--inspected-comments-digest", human_digest,
                "--rereview",
                "--batch-nonce", "hb1",
                "--claims-dir", str(claims_dir),
            ]
        )
        self.assertEqual(rc_noop, 0)
        self.assertEqual(json.loads(out_noop)["reason"], "blocked_by_human_changes_requested")
        snap_still = review_pr.fetch_pr_snapshot(
            "org/repo", 71, "reviewer", ["reviewer"], rereview=True, batch_nonce="hb1", claims_root=claims_dir
        )
        self.assertFalse(snap_still["eligible"])

        dismissed_human = {**human_rev, "state": "DISMISSED"}
        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "api": {
                    **self._pr_shared_api("org/repo", 71, head_sha, base_sha, reviews=[dismissed_human]),
                    "POST repos/org/repo/pulls/71/reviews": {"rc": 0, "stdout": json.dumps({"id": 711})},
                },
            }
        )
        snap_reopened = review_pr.fetch_pr_snapshot(
            "org/repo", 71, "reviewer", ["reviewer"], rereview=True, batch_nonce="hb1", claims_root=claims_dir
        )
        self.assertTrue(snap_reopened["eligible"])
        rc_open, out_open, _ = self._run_cli(
            [
                "submit",
                "--repo", "org/repo",
                "--pr", "71",
                "--viewer", "reviewer",
                "--input", str(draft_path),
                "--inspected-base-ref", "main",
                "--inspected-base-sha", base_sha,
                "--inspected-head-sha", head_sha,
                "--inspected-default-sha", def_sha,
                "--inspected-comments-digest", self._digest_for(reviews=[dismissed_human]),
                "--rereview",
                "--batch-nonce", "hb1",
                "--claims-dir", str(claims_dir),
            ]
        )
        self.assertEqual(rc_open, 0)
        self.assertEqual(json.loads(out_open)["event"], "APPROVE")

        # Dismissed agent CHANGES_REQUESTED + unresolved prior issue restores REQUEST_CHANGES without duplicating inline comments.
        old_agent = {
            "id": 88,
            "user": {"login": "reviewer"},
            "commit_id": base_sha,
            "state": "DISMISSED",
            "submitted_at": "2026-12-01T08:00:00Z",
            "body": f"{_banner()}\n\n**Changes requested.** This review found 1 issue at `abcdef1`.",
        }
        old_c = {
            "id": 901,
            "pull_request_review_id": 88,
            "user": {"login": "reviewer"},
            "original_commit_id": base_sha,
            "path": "x.py",
            "line": 4,
            "body": f"{_banner()}\n\n**Bug.** Null dereference fails. Return error.",
        }
        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "api": {
                    **self._pr_shared_api("org/repo", 72, head_sha, base_sha, reviews=[old_agent], review_comments=[old_c]),
                    "POST repos/org/repo/pulls/72/reviews": {"rc": 0, "stdout": json.dumps({"id": 720})},
                },
            }
        )
        draft_restore = self.tmp_path / "draft_restore.json"
        draft_restore.write_text(
            json.dumps(
                {
                    "model": "claude-opus-5-5",
                    "viewer_login": "reviewer",
                    "head_sha": head_sha,
                    "still_open_prior_issue_ids": ["comment-901"],
                    "resolved_prior_issue_ids": [],
                    "findings": [],
                }
            ),
            encoding="utf-8",
        )
        rc_rest, out_rest, err_rest = self._run_cli(
            [
                "submit",
                "--repo", "org/repo",
                "--pr", "72",
                "--viewer", "reviewer",
                "--input", str(draft_restore),
                "--inspected-base-ref", "main",
                "--inspected-base-sha", base_sha,
                "--inspected-head-sha", head_sha,
                "--inspected-default-sha", def_sha,
                "--inspected-comments-digest", self._digest_for(reviews=[old_agent], review_comments=[old_c]),
                "--claims-dir", str(claims_dir),
            ]
        )
        self.assertEqual(rc_rest, 0, err_rest)
        self.assertEqual(json.loads(out_rest)["event"], "REQUEST_CHANGES")
        posted_rest = self._read_state()["post_payloads"][0]["payload"]
        self.assertEqual(posted_rest["event"], "REQUEST_CHANGES")
        self.assertNotIn("comments", posted_rest)
        self.assertIn("1 prior issue remains unresolved", posted_rest["body"])

        # Strict req: sub_dt > req_dt check does not match an earlier review within 30s.
        req_claims = self.tmp_path / "req_claims"
        c_req = review_pr._claim_dir_path(req_claims, "org/repo", 73, "reviewer", head_sha)
        c_req.mkdir(parents=True)
        review_pr._write_owner_data(
            c_req,
            {"attempt_token": "", "state": "idle", "completed_attempts": ["initial"], "noop_attempts": {}},
        )
        rev_before_req = {
            "id": 500,
            "user": {"login": "reviewer"},
            "commit_id": head_sha,
            "state": "APPROVED",
            "submitted_at": "2026-12-01T10:00:00Z",
            "body": f"{_banner()}\n\n**Approved.** Ready.",
        }
        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "api": {"GET repos/org/repo/pulls/73/reviews": {"rc": 0, "stdout": json.dumps([[rev_before_req]])}},
            }
        )
        acq_req, _, tok_req, reason_req = review_pr.acquire_claim(
            req_claims,
            "org/repo",
            73,
            "reviewer",
            head_sha,
            "req:99",
            rerequest_created_at="2026-12-01T10:00:05Z",
        )
        self.assertTrue(acq_req, reason_req)
        review_pr.release_claim_if_owned(c_req, tok_req)

    def test_uncertain_eof_json_error_gc_lock_malformed_secret_hunks_and_per_page(self) -> None:
        head_sha = "fedcba9876543210fedcba9876543210fedcba98"
        base_sha = "0123456789abcdef0123456789abcdef01234567"
        claims_dir = self.tmp_path / "claims"
        draft_path = self.tmp_path / "draft_u.json"
        draft_path.write_text(
            json.dumps({"model": "claude-opus-5-5", "viewer_login": "reviewer", "head_sha": head_sha, "findings": []}),
            encoding="utf-8",
        )

        # EOF during POST followed by invalid JSON during reconcile leaves claim state as uncertain.
        shared = self._pr_shared_api("org/repo", 80, head_sha, base_sha, default_sha="d" * 40)
        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "api": {
                    **shared,
                    "POST repos/org/repo/pulls/80/reviews": {"rc": 1, "stderr": "EOF"},
                },
                "api_queues": {
                    "GET repos/org/repo/pulls/80/reviews": [
                        {"rc": 0, "stdout": "[[]]"},
                        {"rc": 0, "stdout": "[[]]"},
                        {"rc": 0, "stdout": "[[]]"},
                        {"rc": 0, "stdout": "not json"},
                    ]
                },
            }
        )
        rc_eof, _, err_eof = self._run_cli(
            [
                "submit",
                "--repo", "org/repo",
                "--pr", "80",
                "--viewer", "reviewer",
                "--input", str(draft_path),
                "--inspected-base-ref", "main",
                "--inspected-base-sha", base_sha,
                "--inspected-head-sha", head_sha,
                "--inspected-default-sha", "d" * 40,
                "--inspected-comments-digest", self._digest_for(),
                "--claims-dir", str(claims_dir),
            ]
        )
        self.assertEqual(rc_eof, 1, err_eof)
        c_u = review_pr._claim_dir_path(claims_dir, "org/repo", 80, "reviewer", head_sha)
        owner_u = review_pr._read_owner_data(c_u)
        self.assertEqual(owner_u["state"], "uncertain")
        review_pr.release_claim_if_owned(c_u, owner_u["attempt_token"])
        self.assertEqual(review_pr._read_owner_data(c_u)["state"], "uncertain")

        # Verify paginated REST endpoints requested per_page=100.
        inv_endpoints = [
            inv["args"][1]
            for inv in self._read_state()["invocations"]
            if inv["args"][:1] == ["api"] and "--paginate" in inv["args"]
        ]
        self.assertTrue(inv_endpoints)
        self.assertTrue(all("per_page=100" in ep for ep in inv_endpoints), inv_endpoints)

        # Verify stale_default_sha, stale_comments, and non_canonical_owner guardrails.
        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "api": shared,
            }
        )
        snap_d = review_pr.fetch_pr_snapshot("org/repo", 80, "reviewer", ["reviewer"])
        draft_pinned = self.tmp_path / "draft_pinned.json"
        draft_pinned.write_text(
            json.dumps(
                {
                    "model": "claude-opus-5-5",
                    "viewer_login": "reviewer",
                    "head_sha": head_sha,
                    "inspected_comments_digest": snap_d["comments_digest"],
                    "findings": [],
                }
            ),
            encoding="utf-8",
        )
        claims_dir2 = self.tmp_path / "claims2"
        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "api": shared,
                "api_queues": {
                    "GET repos/org/repo/commits/main": [
                        {"rc": 0, "stdout": json.dumps({"sha": "d" * 40})},
                        {"rc": 0, "stdout": json.dumps({"sha": "d" * 40})},
                        {"rc": 0, "stdout": json.dumps({"sha": "e" * 40})},
                    ]
                },
            }
        )
        rc_nc, out_nc, _ = self._run_cli(
            [
                "submit",
                "--repo", "org/repo",
                "--pr", "80",
                "--viewer", "reviewer",
                "--input", str(draft_pinned),
                "--inspected-base-ref", "main",
                "--inspected-base-sha", base_sha,
                "--inspected-head-sha", head_sha,
                "--thread-id", "worker-b",
                "--canonical-thread-id", "worker-a",
                "--claims-dir", str(claims_dir2),
            ]
        )
        self.assertEqual(rc_nc, 0)
        self.assertEqual(json.loads(out_nc)["reason"], "non_canonical_owner")
        self.assertEqual(self._read_state().get("post_payloads", []), [])

        rc_ds, _, err_ds = self._run_cli(
            [
                "submit",
                "--repo", "org/repo",
                "--pr", "80",
                "--viewer", "reviewer",
                "--input", str(draft_pinned),
                "--inspected-base-ref", "main",
                "--inspected-base-sha", base_sha,
                "--inspected-head-sha", head_sha,
                "--inspected-default-sha", "d" * 40,
                "--inspected-comments-digest", snap_d["comments_digest"],
                "--claims-dir", str(claims_dir2),
            ]
        )
        self.assertEqual(rc_ds, 3)
        self.assertEqual(json.loads(err_ds)["error"], "stale_default_sha")

        # Also test live new comment changing comments_digest after draft inspection.
        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "api": self._pr_shared_api(
                    "org/repo",
                    80,
                    head_sha,
                    base_sha,
                    issue_comments=[{"id": 999, "user": {"login": "other"}, "body": "New comment."}],
                ),
            }
        )
        rc_cs, _, err_cs = self._run_cli(
            [
                "submit",
                "--repo", "org/repo",
                "--pr", "80",
                "--viewer", "reviewer",
                "--input", str(draft_pinned),
                "--inspected-base-ref", "main",
                "--inspected-base-sha", base_sha,
                "--inspected-head-sha", head_sha,
                "--inspected-default-sha", "d" * 40,
                "--inspected-comments-digest", snap_d["comments_digest"],
                "--claims-dir", str(claims_dir2),
            ]
        )
        self.assertEqual(rc_cs, 3)
        self.assertEqual(json.loads(err_cs)["error"], "stale_comments")

        # GC preserves .lock files and skips flock-held old claim directories.
        import fcntl

        gc_root = self.tmp_path / "gc_claims"
        gc_root.mkdir()
        free_key = f"org-repo-1-reviewer-{'a' * 40}"
        locked_key = f"org-repo-2-reviewer-{'b' * 40}"
        orphan_key = f"org-repo-3-reviewer-{'c' * 40}"
        old_free = gc_root / free_key
        old_free.mkdir()
        (old_free / "owner.json").write_text(json.dumps({"state": "idle"}), encoding="utf-8")
        old_locked = gc_root / locked_key
        old_locked.mkdir()
        (old_locked / "owner.json").write_text(json.dumps({"state": "idle"}), encoding="utf-8")
        free_lock = gc_root / f".{free_key}.lock"
        free_lock.write_text("", encoding="utf-8")
        locked_lock = gc_root / f".{locked_key}.lock"
        locked_lock.write_text("", encoding="utf-8")
        orphan_lock = gc_root / f".{orphan_key}.lock"
        orphan_lock.write_text("", encoding="utf-8")
        ancient = time.time() - review_pr.CLAIM_GC_AGE_SECONDS - 100
        for p in (old_free, old_locked, free_lock, locked_lock, orphan_lock):
            os.utime(p, (ancient, ancient))
        fd = os.open(locked_lock, os.O_RDWR)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX)
            review_pr._prune_old_claims(gc_root, "active-name", time.time())
        finally:
            fcntl.flock(fd, fcntl.LOCK_UN)
            os.close(fd)
        self.assertFalse(old_free.exists())
        self.assertFalse(free_lock.exists())
        self.assertFalse(orphan_lock.exists())
        self.assertTrue(old_locked.exists())
        self.assertTrue(locked_lock.exists())

        # Malformed empty finding {} exits 2 without raising unhandled KeyError; secret path skips git cat-file cleanly.
        malformed_draft = self.tmp_path / "malformed.json"
        malformed_draft.write_text(
            json.dumps({"model": "claude-opus-5-5", "viewer_login": "reviewer", "head_sha": head_sha, "findings": [{}]}),
            encoding="utf-8",
        )
        rc_mal, out_mal, _ = self._run_cli(["validate-draft", "--input", str(malformed_draft)])
        self.assertEqual(rc_mal, 2)
        self.assertFalse(json.loads(out_mal)["valid"])

        secret_tok = "ghp_" + "A" * 36
        fake_git = self.tmp_path / "fake_git"
        fake_git.mkdir()
        with mock.patch.object(review_pr, "_run_git") as mock_git:
            sec_res = review_pr.validate_and_render_draft(
                {
                    "model": "claude-opus-5-5",
                    "viewer_login": "reviewer",
                    "head_sha": head_sha,
                    "findings": [
                        {
                            "severity": "Bug",
                            "path": f"keys/{secret_tok}/cfg.py",
                            "line": 1,
                            "cause": "Leak.",
                            "fix": "Remove path.",
                        }
                    ],
                },
                preflight={
                    "pr": {"viewer_login": "reviewer", "head_sha": head_sha, "mergeable": True, "mergeable_state": "clean"},
                    "ci": {"all_passed": True},
                    "review_state": {},
                    "prior_agent_issues": [],
                    "existing_comments": [],
                    "diff_hunks": {f"keys/{secret_tok}/cfg.py": {"inline_eligible": False}},
                },
                git_repo=fake_git,
            )
        self.assertFalse(sec_res["valid"])
        self.assertEqual(sec_res["humanize_status"], "skipped_secrets")
        mock_git.assert_not_called()
        self.assertNotIn(secret_tok, json.dumps(sec_res))
        self.assertNotIn(secret_tok, review_pr._redact_sensitive_text(f"keys/{secret_tok}/cfg.py"))

        # Empty diff_hunks: {} (or non-patch file) folds inline findings cleanly into summary bullets.
        fold_res = review_pr.validate_and_render_draft(
            {
                "model": "claude-opus-5-5",
                "viewer_login": "reviewer",
                "head_sha": head_sha,
                "findings": [{"severity": "Bug", "path": "bin.dat", "line": 1, "cause": "Broken header.", "fix": "Fix header."}],
            },
            preflight={
                "pr": {"viewer_login": "reviewer", "head_sha": head_sha, "mergeable": True, "mergeable_state": "clean"},
                "ci": {"all_passed": True},
                "review_state": {},
                "prior_agent_issues": [],
                "existing_comments": [],
                "diff_hunks": {},
            },
        )
        self.assertTrue(fold_res["valid"], fold_res["errors"])
        self.assertEqual(fold_res["counts"]["inline"], 0)
        self.assertEqual(fold_res["counts"]["folded"], 1)
        self.assertIn("- **Bug** (`bin.dat:1`): Broken header. Fix header.", fold_res["payload"]["body"])

    def test_discover_modes_and_git_preflight_errors(self) -> None:
        head_sha = "5555555555555555555555555555555555555555"
        base_sha = "4444444444444444444444444444444444444444"
        shared = self._pr_shared_api("org/repo", 91, head_sha, base_sha, requested_reviewers=[])
        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "search_default": {"rc": 0, "stdout": json.dumps([{"repository": {"nameWithOwner": "org/repo"}, "number": 91}])},
                "pr_list": {"rc": 0, "stdout": json.dumps([{"number": 91}])},
                "api": shared,
            }
        )
        rc_do, out_do, _ = self._run_cli(["discover", "--repo", "org/repo", "--mode", "direct-only"])
        self.assertEqual(rc_do, 0)
        self.assertEqual(json.loads(out_do)["eligible"][0]["number"], 91)
        all_args = [a for inv in self._read_state()["invocations"] for a in inv["args"]]
        self.assertIn("user-review-requested:@me", " ".join(all_args))

        rc_ao, out_ao, _ = self._run_cli(["discover", "--repo", "org/repo", "--mode", "all-open"])
        self.assertEqual(rc_ao, 0)
        self.assertEqual(json.loads(out_ao)["eligible"][0]["number"], 91)

        # Read-only preflight CLI without --git-repo supports status mode cleanly.
        rc_pre, out_pre, _ = self._run_cli(
            ["preflight", "--repo", "org/repo", "--pr", "91", "--viewer", "reviewer"]
        )
        self.assertEqual(rc_pre, 0)
        pre_json = json.loads(out_pre)
        self.assertIsNone(pre_json["merge_skew"])
        self.assertTrue(pre_json["eligible"])

        # Verify remote_mismatch, dirty_worktree, unexpected_head, and base_not_ancestor errors.
        bare = self.tmp_path / "origin2.git"
        work = self.tmp_path / "work2"
        seed = self.tmp_path / "seed2"
        subprocess.run(["git", "init", "--bare", "-q", str(bare)], check=True)
        subprocess.run(["git", "init", "-q", str(seed)], check=True)
        subprocess.run(["git", "-C", str(seed), "config", "user.name", "Test User"], check=True)
        subprocess.run(["git", "-C", str(seed), "config", "user.email", "test@example.com"], check=True)
        (seed / "f.txt").write_text("base\n", encoding="utf-8")
        subprocess.run(["git", "-C", str(seed), "add", "."], check=True)
        subprocess.run(["git", "-C", str(seed), "commit", "-q", "-m", "init"], check=True)
        subprocess.run(["git", "-C", str(seed), "branch", "-M", "main"], check=True)
        subprocess.run(["git", "-C", str(seed), "remote", "add", "origin", str(bare)], check=True)
        subprocess.run(["git", "-C", str(seed), "push", "-q", "origin", "main"], check=True)
        subprocess.run(["git", "-C", str(bare), "symbolic-ref", "HEAD", "refs/heads/main"], check=True)
        main_sha = subprocess.check_output(["git", "-C", str(seed), "rev-parse", "HEAD"], text=True).strip()

        subprocess.run(["git", "-C", str(seed), "checkout", "-q", "-b", "feat"], check=True)
        (seed / "f.txt").write_text("feat\n", encoding="utf-8")
        subprocess.run(["git", "-C", str(seed), "commit", "-aq", "-m", "feat"], check=True)
        feat_sha = subprocess.check_output(["git", "-C", str(seed), "rev-parse", "HEAD"], text=True).strip()
        subprocess.run(["git", "-C", str(seed), "push", "-q", "origin", f"{feat_sha}:refs/pull/91/head"], check=True)

        # Create a side commit not reachable from refs/heads/main to trigger base_not_ancestor.
        subprocess.run(["git", "-C", str(seed), "checkout", "-q", "--orphan", "other"], check=True)
        (seed / "o.txt").write_text("other\n", encoding="utf-8")
        subprocess.run(["git", "-C", str(seed), "add", "."], check=True)
        subprocess.run(["git", "-C", str(seed), "commit", "-q", "-m", "other"], check=True)
        orphan_sha = subprocess.check_output(["git", "-C", str(seed), "rev-parse", "HEAD"], text=True).strip()
        subprocess.run(["git", "-C", str(seed), "push", "-q", "origin", orphan_sha + ":refs/heads/side"], check=True)

        subprocess.run(["git", "clone", "-q", str(bare), str(work)], check=True)
        with self.assertRaises(review_pr.ReviewPrError) as rm_ctx:
            review_pr.run_git_preflight(work, "org/repo", 91, "main", "main", main_sha, feat_sha, {"f.txt"})
        self.assertEqual(rm_ctx.exception.code, "remote_mismatch")

        with mock.patch.object(review_pr, "validate_remote_url", return_value=True):
            # Dirty worktree requires verify_clean_head=True
            (work / "dirty.txt").write_text("x\n", encoding="utf-8")
            with self.assertRaises(review_pr.ReviewPrError) as d_ctx:
                review_pr.run_git_preflight(
                    work, "org/repo", 91, "main", "main", main_sha, feat_sha, {"f.txt"}, verify_clean_head=True
                )
            self.assertEqual(d_ctx.exception.code, "dirty_worktree")
            (work / "dirty.txt").unlink()

        subprocess.run(["git", "-C", str(work), "config", "user.name", "Test User"], check=True)
        subprocess.run(["git", "-C", str(work), "config", "user.email", "test@example.com"], check=True)
        subprocess.run(["git", "-C", str(work), "commit", "--allow-empty", "-q", "-m", "local-only"], check=True)
        with mock.patch.object(review_pr, "validate_remote_url", return_value=True):
            with self.assertRaises(review_pr.ReviewPrError) as uh_ctx:
                review_pr.run_git_preflight(
                    work, "org/repo", 91, "main", "main", main_sha, feat_sha, {"f.txt"}, verify_clean_head=True
                )
            self.assertEqual(uh_ctx.exception.code, "unexpected_head")

            subprocess.run(["git", "-C", str(work), "reset", "--hard", "-q", "origin/main"], check=True)
            with self.assertRaises(review_pr.ReviewPrError) as bna_ctx:
                review_pr.run_git_preflight(work, "org/repo", 91, "main", "main", orphan_sha, feat_sha, {"f.txt"})
            self.assertEqual(bna_ctx.exception.code, "base_not_ancestor")

    def test_discover_updated_since_prefilter_priority_and_probe_cache(self) -> None:
        from datetime import datetime, timedelta, timezone

        now = datetime(2026, 12, 1, 12, 0, 0, tzinfo=timezone.utc)
        self.assertEqual(review_pr.parse_since_spec("48h", now=now), now - timedelta(hours=48))
        self.assertEqual(review_pr.parse_since_spec("7d", now=now), now - timedelta(days=7))
        self.assertEqual(review_pr.parse_since_spec("30m", now=now), now - timedelta(minutes=30))
        self.assertEqual(
            review_pr.parse_since_spec("2026-11-30", now=now),
            datetime(2026, 11, 30, 0, 0, 0, tzinfo=timezone.utc),
        )
        self.assertEqual(
            review_pr.parse_since_spec("2026-11-30T06:15:00Z", now=now),
            datetime(2026, 11, 30, 6, 15, 0, tzinfo=timezone.utc),
        )
        with self.assertRaises(review_pr.ReviewPrError) as bad_since:
            review_pr.parse_since_spec("not-a-window", now=now)
        self.assertEqual(bad_since.exception.code, "invalid_updated_since")
        self.assertEqual(bad_since.exception.exit_code, 2)

        fresh_iso = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - 3600))
        stale_iso = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - 5 * 86400))
        head_sha = "6666666666666666666666666666666666666666"
        base_sha = "7777777777777777777777777777777777777777"

        pr_list_rows = [
            {
                "number": 104,
                "isDraft": True,
                "updatedAt": fresh_iso,
                "author": {"login": "colleague", "is_bot": False},
                "reviewRequests": [],
            },
            {
                "number": 103,
                "isDraft": False,
                "updatedAt": fresh_iso,
                "author": {"login": "acct1", "is_bot": False},
                "reviewRequests": [],
            },
            {
                "number": 102,
                "isDraft": False,
                "updatedAt": fresh_iso,
                "author": {"login": "dep-bot[bot]", "is_bot": True},
                "reviewRequests": [],
            },
            {
                "number": 95,
                "isDraft": False,
                "updatedAt": stale_iso,
                "author": {"login": "colleague", "is_bot": False},
                "reviewRequests": [],
            },
            {
                "number": 96,
                "isDraft": False,
                "updatedAt": stale_iso,
                "author": {"login": "colleague", "is_bot": False},
                "reviewRequests": [{"__typename": "User", "login": "acct2"}],
            },
            {
                "number": 101,
                "isDraft": False,
                "updatedAt": fresh_iso,
                "author": {"login": "colleague", "is_bot": False},
                "reviewRequests": [],
            },
            {
                "number": 105,
                "isDraft": False,
                "updatedAt": fresh_iso,
                "author": {"login": "colleague", "is_bot": False},
                "reviewRequests": [],
            },
        ]

        api: dict[str, dict] = {}
        for n, req in ((96, [{"login": "acct2"}]), (101, []), (105, [])):
            api.update(
                self._pr_shared_api("org/repo", n, head_sha, base_sha, requested_reviewers=req)
            )
        self._init_gh(
            {
                "auth_logins": ["acct1", "acct2"],
                "tokens": {"acct1": "t1", "acct2": "t2"},
                "user_by_token": {"t1": "acct1", "t2": "acct2"},
                "pr_list": {"rc": 0, "stdout": json.dumps(pr_list_rows)},
                "api_by_token": {
                    "t1:GET repos/org/repo": {
                        "rc": 0,
                        "stdout": json.dumps({"default_branch": "main", "permissions": {"triage": True}}),
                    },
                    "t2:GET repos/org/repo": {
                        "rc": 0,
                        "stdout": json.dumps({"default_branch": "main", "permissions": {"pull": True}}),
                    },
                },
                "api": api,
            }
        )

        rc, out, err = self._run_cli(
            ["discover", "--repo", "org/repo", "--mode", "all-open", "--humans-only", "--updated-since", "48h"]
        )
        self.assertEqual(rc, 0, err)
        parsed = json.loads(out)
        self.assertEqual([e["number"] for e in parsed["eligible"]], [96, 105, 101])
        self.assertTrue(parsed["eligible"][0]["viewer_requested"])
        self.assertEqual(parsed["eligible"][0]["viewer_login"], "acct2")
        self.assertFalse(parsed["eligible"][1]["viewer_requested"])
        self.assertEqual(parsed["eligible"][1]["viewer_login"], "acct1")

        skip_map = {s["number"]: s["reason"] for s in parsed["skipped"]}
        self.assertEqual(
            skip_map,
            {104: "draft", 103: "own_pr", 102: "bot_author", 95: "older_than_updated_since"},
        )

        invs = self._read_state()["invocations"]
        called_endpoints = [inv["args"][1].split("?", 1)[0] for inv in invs if inv["args"][:1] == ["api"]]
        for skipped_num in (104, 103, 102, 95):
            self.assertNotIn(f"repos/org/repo/pulls/{skipped_num}", called_endpoints)
        t2_repo_probes = [
            inv
            for inv in invs
            if inv["gh_token"] == "t2" and inv["args"][:2] == ["api", "repos/org/repo"]
        ]
        # One repos/org/repo call comes from fetch_pr_snapshot on #96 and one cached probe serves both #105 and #101.
        self.assertEqual(len(t2_repo_probes), 2)

    def test_round3_mutex_boundary_timeout_redaction_and_search_since(self) -> None:
        import threading

        head_sha = "7777888899990000111122223333444455556666"
        base_sha = "1111000099998888777766665555444433332222"
        claims_dir = self.tmp_path / "mutex_claims"
        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "api": {
                    **self._pr_shared_api("org/repo", 95, head_sha, base_sha),
                    "GET repos/org/repo/pulls/95/reviews": {"rc": 0, "stdout": "[[]]"},
                },
            }
        )

        # Hold claim mutex across ownership check + POST even when created_at ages past CLAIM_STALE_SECONDS.
        acq1, claim_dir, tok1, _ = review_pr.acquire_claim(
            claims_dir, "org/repo", 95, "reviewer", head_sha, "rereview:m1"
        )
        self.assertTrue(acq1)
        owner = review_pr._read_owner_data(claim_dir)
        owner["created_at"] = time.time() - review_pr.CLAIM_STALE_SECONDS - 10
        review_pr._write_owner_data(claim_dir, owner)

        entered_post = threading.Event()
        release_post = threading.Event()
        post_count = 0
        w1_result: list[tuple] = []
        w2_result: list[tuple] = []

        def fake_post(*args, **kwargs):
            nonlocal post_count
            post_count += 1
            entered_post.set()
            self.assertTrue(release_post.wait(timeout=5))
            return subprocess.CompletedProcess(
                ["gh"], 0, stdout=json.dumps({"id": 9501, "html_url": "https://github.com/org/repo/pull/95#r1"}), stderr=""
            )

        with mock.patch.object(review_pr, "_post_review_json", side_effect=fake_post):
            t1 = threading.Thread(
                target=lambda: w1_result.append(
                    review_pr._post_and_reconcile(
                        "reviewer",
                        "org/repo",
                        95,
                        {"commit_id": head_sha, "event": "APPROVE", "body": "ok"},
                        head_sha,
                        time.time() - 5,
                        set(),
                        claim_dir,
                        tok1,
                        "rereview:m1",
                        "submitted",
                        {"issues": 0},
                        "APPROVE",
                        token="tok_r",
                    )
                )
            )
            t1.start()
            self.assertTrue(entered_post.wait(timeout=5))

            t2 = threading.Thread(
                target=lambda: w2_result.append(
                    review_pr.acquire_claim(claims_dir, "org/repo", 95, "reviewer", head_sha, "rereview:m1")
                )
            )
            t2.start()
            time.sleep(0.15)
            # Thread 2 must still be blocked on _claim_mutex until Thread 1 releases after POST + landed update.
            self.assertTrue(t2.is_alive())
            release_post.set()
            t1.join(timeout=5)
            t2.join(timeout=5)

        self.assertEqual(post_count, 1)
        self.assertEqual(len(w1_result), 1)
        self.assertIsNotNone(w1_result[0][1])
        self.assertEqual(w2_result[0][0], False)
        self.assertEqual(w2_result[0][3], "already_completed_attempt")

        # Stale-takeover reconcile marks already_landed when live reviews contain a new review.
        c_stale = review_pr._claim_dir_path(claims_dir, "org/repo", 96, "reviewer", head_sha)
        c_stale.mkdir(parents=True)
        review_pr._write_owner_data(
            c_stale,
            {
                "attempt_token": "old-tok",
                "attempt_id": "rereview:s1",
                "created_at": time.time() - review_pr.CLAIM_STALE_SECONDS - 10,
                "state": "uncertain",
                "known_review_ids": [10],
                "completed_attempts": [],
                "noop_attempts": {},
            },
        )
        new_rev = {
            "id": 99,
            "user": {"login": "reviewer"},
            "commit_id": head_sha,
            "state": "APPROVED",
            "submitted_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            "body": f"{_banner()}\n\n**Approved.** Ready.",
        }
        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "api": {"GET repos/org/repo/pulls/96/reviews": {"rc": 0, "stdout": json.dumps([[new_rev]])}},
            }
        )
        acq_s, _, _, reason_s = review_pr.acquire_claim(
            claims_dir, "org/repo", 96, "reviewer", head_sha, "rereview:s1"
        )
        self.assertFalse(acq_s)
        self.assertEqual(reason_s, "already_landed")

        # Local subprocess_timeout routes through immediate reconciliation (both landed and unresolved uncertain).
        now_iso = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        reconciled_rev = {
            "id": 9701,
            "user": {"login": "reviewer"},
            "commit_id": head_sha,
            "state": "APPROVED",
            "submitted_at": now_iso,
            "body": f"{_banner()}\n\n**Approved.** This review found zero code issues at `{head_sha[:7]}`.",
        }
        draft_t = self.tmp_path / "draft_t.json"
        draft_t.write_text(
            json.dumps({"model": "claude-opus-5-5", "viewer_login": "reviewer", "head_sha": head_sha, "findings": []}),
            encoding="utf-8",
        )
        api_97 = self._pr_shared_api("org/repo", 97, head_sha, base_sha)
        del api_97["GET repos/org/repo/pulls/97/reviews"]
        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "api": api_97,
                "api_queues": {
                    "GET repos/org/repo/pulls/97/reviews": [
                        {"rc": 0, "stdout": "[[]]"},
                        {"rc": 0, "stdout": "[[]]"},
                        {"rc": 0, "stdout": "[[]]"},
                        {"rc": 0, "stdout": json.dumps([[reconciled_rev]])},
                    ]
                },
            }
        )
        empty_digest = self._digest_for()
        def_sha = "d" * 40
        with mock.patch.object(
            review_pr,
            "_post_review_json",
            side_effect=review_pr.ReviewPrError("subprocess_timeout", "Command timed out after 60s: gh"),
        ):
            rc_t_ok, out_t_ok, err_t_ok = self._run_cli(
                [
                    "submit",
                    "--repo", "org/repo",
                    "--pr", "97",
                    "--viewer", "reviewer",
                    "--input", str(draft_t),
                    "--inspected-base-ref", "main",
                    "--inspected-base-sha", base_sha,
                    "--inspected-head-sha", head_sha,
                    "--inspected-default-sha", def_sha,
                    "--inspected-comments-digest", empty_digest,
                    "--rereview",
                    "--batch-nonce", "to1",
                    "--claims-dir", str(claims_dir),
                ]
            )
            self.assertEqual(rc_t_ok, 0, err_t_ok)
            self.assertEqual(json.loads(out_t_ok)["action"], "submitted_reconciled")

            self._init_gh(
                {
                    "auth_logins": ["reviewer"],
                    "tokens": {"reviewer": "tok_r"},
                    "user_by_token": {"tok_r": "reviewer"},
                    "api": {
                        **self._pr_shared_api("org/repo", 98, head_sha, base_sha),
                        "GET repos/org/repo/pulls/98/reviews": {"rc": 0, "stdout": "[[]]"},
                    },
                }
            )
            rc_t_unc, _, err_t_unc = self._run_cli(
                [
                    "submit",
                    "--repo", "org/repo",
                    "--pr", "98",
                    "--viewer", "reviewer",
                    "--input", str(draft_t),
                    "--inspected-base-ref", "main",
                    "--inspected-base-sha", base_sha,
                    "--inspected-head-sha", head_sha,
                    "--inspected-default-sha", def_sha,
                    "--inspected-comments-digest", empty_digest,
                    "--claims-dir", str(claims_dir),
                ]
            )
            self.assertEqual(rc_t_unc, 1)
            self.assertEqual(json.loads(err_t_unc)["error"], "submit_uncertain_timeout")
            self.assertEqual(
                review_pr._read_owner_data(review_pr._claim_dir_path(claims_dir, "org/repo", 98, "reviewer", head_sha))["state"],
                "uncertain",
            )

        # HTTP 200 {} (missing id) reconciles or keeps uncertain without releasing claim.
        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "api": {
                    **self._pr_shared_api("org/repo", 99, head_sha, base_sha),
                    "POST repos/org/repo/pulls/99/reviews": {"rc": 0, "stdout": "{}"},
                },
            }
        )
        rc_200, _, err_200 = self._run_cli(
            [
                "submit",
                "--repo", "org/repo",
                "--pr", "99",
                "--viewer", "reviewer",
                "--input", str(draft_t),
                "--inspected-base-ref", "main",
                "--inspected-base-sha", base_sha,
                "--inspected-head-sha", head_sha,
                "--inspected-default-sha", def_sha,
                "--inspected-comments-digest", empty_digest,
                "--claims-dir", str(claims_dir),
            ]
        )
        self.assertEqual(rc_200, 1)
        self.assertEqual(json.loads(err_200)["error"], "submit_ambiguous_response")

        # Validation & CLI errors redact secret-like tokens in draft headers and gh stderr, and handle missing files cleanly.
        tok_c = "ghp_" + "C" * 36
        tok_d = "ghp_" + "D" * 36
        sec_hdr_draft = self.tmp_path / "sec_hdr.json"
        sec_hdr_draft.write_text(
            json.dumps(
                {
                    "model": "claude-opus-5-5",
                    "viewer_login": tok_c,
                    "head_sha": head_sha,
                    "inspected_comments_digest": tok_c,
                    "findings": [],
                }
            ),
            encoding="utf-8",
        )
        rc_sec, out_sec, _ = self._run_cli(["validate-draft", "--input", str(sec_hdr_draft)])
        self.assertEqual(rc_sec, 2)
        self.assertNotIn(tok_c, out_sec)
        self.assertEqual(json.loads(out_sec)["humanize_status"], "skipped_secrets")

        rc_miss, _, err_miss = self._run_cli(["validate-draft", "--input", str(self.tmp_path / "missing.json")])
        self.assertEqual(rc_miss, 2)
        self.assertEqual(json.loads(err_miss)["error"], "input_read_error")

        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "api": {
                    **self._pr_shared_api("org/repo", 100, head_sha, base_sha),
                    "POST repos/org/repo/pulls/100/reviews": {"rc": 1, "stderr": f"bad token {tok_d}"},
                },
            }
        )
        rc_red, _, err_red = self._run_cli(
            [
                "submit",
                "--repo", "org/repo",
                "--pr", "100",
                "--viewer", "reviewer",
                "--input", str(draft_t),
                "--inspected-base-ref", "main",
                "--inspected-base-sha", base_sha,
                "--inspected-head-sha", head_sha,
                "--inspected-default-sha", def_sha,
                "--inspected-comments-digest", empty_digest,
                "--claims-dir", str(claims_dir),
            ]
        )
        self.assertEqual(rc_red, 1)
        self.assertNotIn(tok_d, err_red)
        self.assertIn("[REDACTED]", err_red)

        # Pre-POST PR closure exits 3 (stale_pr_state) with zero POSTs.
        closed_pr = {
            "number": 110,
            "html_url": "https://github.com/org/repo/pull/110",
            "title": "Closed late",
            "state": "closed",
            "draft": False,
            "user": {"login": "colleague", "type": "User"},
            "base": {"ref": "main", "sha": base_sha, "repo": {"full_name": "org/repo"}},
            "head": {"sha": head_sha, "repo": {"full_name": "org/repo"}},
            "requested_reviewers": [],
            "auto_merge": None,
            "mergeable": True,
            "mergeable_state": "clean",
        }
        api_110 = self._pr_shared_api("org/repo", 110, head_sha, base_sha)
        open_110 = json.loads(api_110["GET repos/org/repo/pulls/110"]["stdout"])
        del api_110["GET repos/org/repo/pulls/110"]
        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "api": api_110,
                "api_queues": {
                    "GET repos/org/repo/pulls/110": [
                        {"rc": 0, "stdout": json.dumps(open_110)},
                        {"rc": 0, "stdout": json.dumps(open_110)},
                        {"rc": 0, "stdout": json.dumps(closed_pr)},
                    ]
                },
            }
        )
        rc_cl, _, err_cl = self._run_cli(
            [
                "submit",
                "--repo", "org/repo",
                "--pr", "110",
                "--viewer", "reviewer",
                "--input", str(draft_t),
                "--inspected-base-ref", "main",
                "--inspected-base-sha", base_sha,
                "--inspected-head-sha", head_sha,
                "--inspected-default-sha", def_sha,
                "--inspected-comments-digest", empty_digest,
                "--claims-dir", str(claims_dir),
            ]
        )
        self.assertEqual(rc_cl, 3)
        self.assertEqual(json.loads(err_cl)["error"], "stale_pr_state")
        self.assertEqual(self._read_state().get("post_payloads", []), [])

        # Missing binary and invalid gh pr list JSON raise structured ReviewPrError instead of tracebacks.
        with mock.patch("subprocess.run", side_effect=FileNotFoundError("No such file")):
            with self.assertRaises(review_pr.ReviewPrError) as exec_ctx:
                review_pr._run_subprocess(["missing-gh-bin"], env=os.environ.copy())
            self.assertEqual(exec_ctx.exception.code, "subprocess_exec_error")

        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "pr_list": {"rc": 0, "stdout": "not json"},
            }
        )
        rc_mj, _, err_mj = self._run_cli(["discover", "--repo", "org/repo", "--mode", "all-open"])
        self.assertEqual(rc_mj, 1)
        self.assertEqual(json.loads(err_mj)["error"], "gh_api_json_error")

        # Valid noop record still present blocks concurrent/repeated acquire_claim with already_completed_noop.
        c_noop = review_pr._claim_dir_path(claims_dir, "org/repo", 111, "reviewer", head_sha)
        c_noop.mkdir(parents=True)
        review_pr._write_owner_data(
            c_noop,
            {
                "attempt_token": "",
                "state": "noop",
                "completed_attempts": [],
                "noop_attempts": {"initial:comment-only": {"reason": "comment_only_zero_findings", "active_review_id": None}},
            },
        )
        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "api": {"GET repos/org/repo/pulls/111/reviews": {"rc": 0, "stdout": "[[]]"}},
            }
        )
        acq_n, _, _, reason_n = review_pr.acquire_claim(
            claims_dir, "org/repo", 111, "reviewer", head_sha, "initial:comment-only"
        )
        self.assertFalse(acq_n)
        self.assertEqual(reason_n, "already_completed_noop")

        # --updated-since in direct-only and review-requested keeps direct requests while filtering stale team requests.
        stale_iso = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - 5 * 86400))
        api_dir = self._pr_shared_api("org/repo", 201, head_sha, base_sha, requested_reviewers=[{"login": "reviewer"}])
        pr_201 = json.loads(api_dir["GET repos/org/repo/pulls/201"]["stdout"])
        pr_201["updated_at"] = stale_iso
        api_dir["GET repos/org/repo/pulls/201"]["stdout"] = json.dumps(pr_201)

        api_team = self._pr_shared_api("org/repo", 202, head_sha, base_sha, requested_reviewers=[])
        pr_202 = json.loads(api_team["GET repos/org/repo/pulls/202"]["stdout"])
        pr_202["updated_at"] = stale_iso
        api_team["GET repos/org/repo/pulls/202"]["stdout"] = json.dumps(pr_202)

        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "search_default": {
                    "rc": 0,
                    "stdout": json.dumps(
                        [
                            {"repository": {"nameWithOwner": "org/repo"}, "number": 201, "updatedAt": stale_iso},
                            {"repository": {"nameWithOwner": "org/repo"}, "number": 202, "updatedAt": stale_iso},
                        ]
                    ),
                },
                "api": {**api_dir, **api_team},
            }
        )
        rc_rr, out_rr, err_rr = self._run_cli(
            ["discover", "--repo", "org/repo", "--mode", "review-requested", "--updated-since", "48h"]
        )
        self.assertEqual(rc_rr, 0, err_rr)
        parsed_rr = json.loads(out_rr)
        self.assertEqual([e["number"] for e in parsed_rr["eligible"]], [201])
        self.assertEqual(parsed_rr["skipped"][0]["number"], 202)
        self.assertEqual(parsed_rr["skipped"][0]["reason"], "older_than_updated_since")

        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "search_default": {
                    "rc": 0,
                    "stdout": json.dumps([{"repository": {"nameWithOwner": "org/repo"}, "number": 201, "updatedAt": stale_iso}]),
                },
                "api": api_dir,
            }
        )
        rc_do, out_do, err_do = self._run_cli(
            ["discover", "--repo", "org/repo", "--mode", "direct-only", "--updated-since", "48h"]
        )
        self.assertEqual(rc_do, 0, err_do)
        self.assertEqual([e["number"] for e in json.loads(out_do)["eligible"]], [201])

    def test_round4_schema_types_required_pins_overflow_and_abandoned_gc(self) -> None:
        head_sha = "5555666677778888999900001111222233334444"
        base_sha = "aaaa666677778888999900001111222233334444"
        def_sha = "d" * 40
        claims_dir = self.tmp_path / "claims_r4"

        # submit rejects omitted inspected_default_sha or inspected_comments_digest with exit 2 and zero POSTs.
        clean_draft = self.tmp_path / "draft_clean_r4.json"
        clean_draft.write_text(
            json.dumps({"model": "claude-opus-5-5", "viewer_login": "reviewer", "head_sha": head_sha, "findings": []}),
            encoding="utf-8",
        )
        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "api": {
                    **self._pr_shared_api("org/repo", 220, head_sha, base_sha, default_sha=def_sha),
                    "POST repos/org/repo/pulls/220/reviews": {"rc": 0, "stdout": json.dumps({"id": 2201})},
                },
            }
        )
        rc_no_pins, _, err_no_pins = self._run_cli(
            [
                "submit",
                "--repo", "org/repo",
                "--pr", "220",
                "--viewer", "reviewer",
                "--input", str(clean_draft),
                "--inspected-base-ref", "main",
                "--inspected-base-sha", base_sha,
                "--inspected-head-sha", head_sha,
                "--claims-dir", str(claims_dir),
            ]
        )
        self.assertEqual(rc_no_pins, 2)
        self.assertEqual(json.loads(err_no_pins)["error"], "missing_inspection_pin")
        self.assertEqual(self._read_state().get("invocations", []), [])
        self.assertEqual(self._read_state().get("post_payloads", []), [])

        rc_only_def, _, err_only_def = self._run_cli(
            [
                "submit",
                "--repo", "org/repo",
                "--pr", "220",
                "--viewer", "reviewer",
                "--input", str(clean_draft),
                "--inspected-base-ref", "main",
                "--inspected-base-sha", base_sha,
                "--inspected-head-sha", head_sha,
                "--inspected-default-sha", def_sha,
                "--claims-dir", str(claims_dir),
            ]
        )
        self.assertEqual(rc_only_def, 2)
        self.assertEqual(json.loads(err_only_def)["error"], "missing_inspection_pin")
        self.assertEqual(self._read_state().get("post_payloads", []), [])

        # Malformed finding and draft types fail validate-draft cleanly with exit 2 and valid JSON.
        bad_cases = [
            {"severity": [], "path": "a.py", "line": 1, "cause": "Null fails.", "fix": "Return error."},
            {"severity": {}, "path": "a.py", "line": 1, "cause": "Null fails.", "fix": "Return error."},
            {"severity": "Bug", "path": "a.py", "line": 1, "cause": "Null fails.", "fix": "Return error.", "code_block": {"code": 5}},
            {"severity": "Bug", "path": "a.py", "line": 1, "cause": "Null fails.", "fix": "Return error.", "code_block": {"lang": 5, "code": "x = 1"}},
            {"severity": "Bug", "path": "a.py", "line": 1, "cause": "Null fails.", "fix": "Return error.", "code_block": 42},
            {"severity": "Bug", "path": "a.py", "line": 3.5, "cause": "Null fails.", "fix": "Return error."},
            {"severity": "Bug", "path": "a.py", "line": True, "cause": "Null fails.", "fix": "Return error."},
            {"severity": "Bug", "path": "a.py", "line": 1, "inline_eligible": "false", "cause": "Null fails.", "fix": "Return error."},
        ]
        bad_draft = self.tmp_path / "bad_r4.json"
        for idx, bad_finding in enumerate(bad_cases):
            bad_draft.write_text(
                json.dumps(
                    {
                        "model": "claude-opus-5-5",
                        "viewer_login": "reviewer",
                        "head_sha": head_sha,
                        "findings": [bad_finding],
                    }
                ),
                encoding="utf-8",
            )
            rc_b, out_b, err_b = self._run_cli(["validate-draft", "--input", str(bad_draft)])
            self.assertEqual(rc_b, 2, f"case {idx}: stderr={err_b}")
            parsed_b = json.loads(out_b)
            self.assertFalse(parsed_b["valid"], f"case {idx}")

        bad_draft.write_text(
            json.dumps({"model": "claude-opus-5-5", "viewer_login": "reviewer", "head_sha": head_sha, "findings": "not-list"}),
            encoding="utf-8",
        )
        rc_nf, _, err_nf = self._run_cli(["validate-draft", "--input", str(bad_draft)])
        self.assertEqual(rc_nf, 2)
        self.assertEqual(json.loads(err_nf)["error"], "invalid_draft_shape")

        # code_block renders suggestion inline, downgrades when folded, and rejects >10 lines.
        cb_draft = self.tmp_path / "cb_r4.json"
        cb_draft.write_text(
            json.dumps(
                {
                    "model": "claude-opus-5-5",
                    "viewer_login": "reviewer",
                    "head_sha": head_sha,
                    "findings": [
                        {
                            "severity": "Bug",
                            "path": "a.py",
                            "line": 2,
                            "cause": "Function returns None when flag is False.",
                            "fix": "Return empty list.",
                            "code_block": {"lang": "suggestion", "code": "return []"},
                        },
                        {
                            "severity": "Suggestion",
                            "path": "a.py",
                            "line": 3,
                            "inline_eligible": False,
                            "cause": "Loop allocates per row.",
                            "fix": "Preallocate result buffer.",
                            "code_block": {"lang": "suggestion", "code": "rows = [None] * n"},
                        },
                    ],
                }
            ),
            encoding="utf-8",
        )
        rc_cb, out_cb, err_cb = self._run_cli(["validate-draft", "--input", str(cb_draft)])
        self.assertEqual(rc_cb, 0, err_cb)
        res_cb = json.loads(out_cb)
        self.assertIn("```suggestion\nreturn []\n```", res_cb["payload"]["comments"][0]["body"])
        self.assertNotIn("```suggestion", res_cb["payload"]["body"])
        self.assertIn("  ```\n  rows = [None] * n\n  ```", res_cb["payload"]["body"])

        cb_long = self.tmp_path / "cb_long.json"
        cb_long.write_text(
            json.dumps(
                {
                    "model": "claude-opus-5-5",
                    "viewer_login": "reviewer",
                    "head_sha": head_sha,
                    "findings": [
                        {
                            "severity": "Suggestion",
                            "path": "a.py",
                            "line": 2,
                            "cause": "Function returns None when flag is False.",
                            "fix": "Return empty list.",
                            "code_block": "\n".join(f"x_{i} = {i}" for i in range(11)),
                        }
                    ],
                }
            ),
            encoding="utf-8",
        )
        rc_long, out_long, _ = self._run_cli(["validate-draft", "--input", str(cb_long)])
        self.assertEqual(rc_long, 2)
        self.assertTrue(any("11 lines" in e for e in json.loads(out_long)["errors"]))

        # Overflow --updated-since rejects with exit 2 before invoking gh.
        for huge in ("999999999999d", "300000w"):
            self._init_gh({"auth_logins": ["reviewer"], "tokens": {"reviewer": "tok_r"}})
            rc_ov, _, err_ov = self._run_cli(
                ["discover", "--repo", "org/repo", "--updated-since", huge]
            )
            self.assertEqual(rc_ov, 2)
            self.assertEqual(json.loads(err_ov)["error"], "invalid_updated_since")
            self.assertEqual(self._read_state().get("invocations", []), [])

        # Corrupt known_review_ids in owner.json does not crash _matching_live_review_for_attempt.
        matched = review_pr._matching_live_review_for_attempt(
            [
                {
                    "id": 102,
                    "user": {"login": "reviewer"},
                    "commit_id": head_sha,
                    "state": "APPROVED",
                    "submitted_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                    "body": f"{_banner()}\n\n**Approved.** Ready.",
                }
            ],
            "reviewer",
            head_sha,
            "rereview:manual",
            owner_data={"state": "uncertain", "attempt_id": "rereview:manual", "known_review_ids": ["bad", None, True, 101]},
            owner_created_at=time.time() - 4000,
        )
        self.assertTrue(matched)

        # GC removes >7-day abandoned in_flight and uncertain claim dirs while keeping recent uncertain dirs.
        gc_abandoned = self.tmp_path / "gc_abandoned"
        gc_abandoned.mkdir()
        ancient = time.time() - review_pr.CLAIM_GC_AGE_SECONDS - 100
        old_unc = gc_abandoned / f"org-repo-4-reviewer-{'d' * 40}"
        old_unc.mkdir()
        (old_unc / "owner.json").write_text(json.dumps({"state": "uncertain", "created_at": ancient}), encoding="utf-8")
        os.utime(old_unc, (ancient, ancient))
        old_inf = gc_abandoned / f"org-repo-5-reviewer-{'e' * 40}"
        old_inf.mkdir()
        (old_inf / "owner.json").write_text(json.dumps({"state": "in_flight", "created_at": ancient}), encoding="utf-8")
        os.utime(old_inf, (ancient, ancient))
        fresh_unc = gc_abandoned / f"org-repo-6-reviewer-{'f' * 40}"
        fresh_unc.mkdir()
        (fresh_unc / "owner.json").write_text(json.dumps({"state": "uncertain", "created_at": time.time() - 60}), encoding="utf-8")
        review_pr._prune_old_claims(gc_abandoned, "active-key", time.time())
        self.assertFalse(old_unc.exists())
        self.assertFalse(old_inf.exists())
        self.assertTrue(fresh_unc.exists())

    def test_round5_reconcile_human_isolation_corrupt_owner_fences_preflight_and_stale_shas(self) -> None:
        head_sha = "7777888899990000111122223333444455556666"
        base_sha = "bbbb888899990000111122223333444455556666"
        def_sha = "d" * 40
        claims_dir = self.tmp_path / "claims_r5"
        empty_digest = self._digest_for()
        clean_draft = self.tmp_path / "draft_clean_r5.json"
        clean_draft.write_text(
            json.dumps({"model": "claude-opus-5-5", "viewer_login": "reviewer", "head_sha": head_sha, "findings": []}),
            encoding="utf-8",
        )

        # Concurrent human approval (and unrelated bannered approval) do not reconcile as our ambiguous POST.
        now_iso = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        human_rev = {
            "id": 9901,
            "user": {"login": "reviewer"},
            "commit_id": head_sha,
            "state": "APPROVED",
            "submitted_at": now_iso,
            "body": "LGTM",
        }
        other_banner_rev = {
            "id": 9902,
            "user": {"login": "reviewer"},
            "commit_id": head_sha,
            "state": "APPROVED",
            "submitted_at": now_iso,
            "body": f"{_banner()}\n\n**Approved.** Different text.",
        }
        api_301 = self._pr_shared_api("org/repo", 301, head_sha, base_sha, default_sha=def_sha)
        del api_301["GET repos/org/repo/pulls/301/reviews"]
        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "api": {
                    **api_301,
                    "POST repos/org/repo/pulls/301/reviews": {"rc": 1, "stderr": "gh: Bad Gateway (HTTP 502)"},
                },
                "api_queues": {
                    "GET repos/org/repo/pulls/301/reviews": [
                        {"rc": 0, "stdout": "[[]]"},
                        {"rc": 0, "stdout": "[[]]"},
                        {"rc": 0, "stdout": "[[]]"},
                        {"rc": 0, "stdout": json.dumps([[human_rev, other_banner_rev]])},
                    ]
                },
            }
        )
        rc_hr, _, err_hr = self._run_cli(
            [
                "submit",
                "--repo", "org/repo",
                "--pr", "301",
                "--viewer", "reviewer",
                "--input", str(clean_draft),
                "--inspected-base-ref", "main",
                "--inspected-base-sha", base_sha,
                "--inspected-head-sha", head_sha,
                "--inspected-default-sha", def_sha,
                "--inspected-comments-digest", empty_digest,
                "--claims-dir", str(claims_dir),
            ]
        )
        self.assertEqual(rc_hr, 1)
        self.assertEqual(json.loads(err_hr)["error"], "submit_uncertain_server_error")
        owner_301 = review_pr._read_owner_data(
            review_pr._claim_dir_path(claims_dir, "org/repo", 301, "reviewer", head_sha)
        )
        self.assertEqual(owner_301["state"], "uncertain")
        self.assertEqual(owner_301["completed_attempts"], [])
        self.assertIn("zero code issues", owner_301["expected_body"])

        # Corrupt owner.json (invalid UTF-8 bytes, completed_attempts: 5, state: ["bad"], created_at: Infinity/"abc")
        # never crashes _read_owner_data, discover, acquire_claim, or GC.
        corrupt_claims = self.tmp_path / "corrupt_claims"
        c_bytes = review_pr._claim_dir_path(corrupt_claims, "org/repo", 302, "reviewer", head_sha)
        c_bytes.mkdir(parents=True)
        (c_bytes / "owner.json").write_bytes(b"\xff\xfe\x00bad")
        self.assertEqual(review_pr._read_owner_data(c_bytes), {})

        c_types = review_pr._claim_dir_path(corrupt_claims, "org/repo", 303, "reviewer", head_sha)
        c_types.mkdir(parents=True)
        (c_types / "owner.json").write_text(
            '{"completed_attempts": 5, "state": ["bad"], "created_at": Infinity, "noop_attempts": 9}',
            encoding="utf-8",
        )
        ancient_gc = time.time() - review_pr.CLAIM_GC_AGE_SECONDS - 100
        os.utime(c_types, (ancient_gc, ancient_gc))

        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "api": {
                    **self._pr_shared_api("org/repo", 302, head_sha, base_sha, default_sha=def_sha),
                    **self._pr_shared_api("org/repo", 303, head_sha, base_sha, default_sha=def_sha),
                },
            }
        )
        rc_disc_c, out_disc_c, err_disc_c = self._run_cli(
            ["discover", "--repo", "org/repo", "--explicit", "302", "--explicit", "303", "--claims-dir", str(corrupt_claims)]
        )
        self.assertEqual(rc_disc_c, 0, err_disc_c)
        self.assertEqual([e["number"] for e in json.loads(out_disc_c)["eligible"]], [303, 302])

        acq_b, c_b, tok_b, reason_b = review_pr.acquire_claim(
            corrupt_claims, "org/repo", 302, "reviewer", head_sha, "initial"
        )
        self.assertTrue(acq_b, reason_b)
        self.assertFalse(c_types.exists())
        review_pr.release_claim_if_owned(c_b, tok_b)

        # Extreme --updated-since values (5000-digit integer and year-0001 offset overflow) return exit 2 cleanly.
        for bad_since in ("9" * 5000 + "d", "0001-01-01T00:00:00+23:59"):
            self._init_gh({"auth_logins": ["reviewer"], "tokens": {"reviewer": "tok_r"}})
            rc_bs, _, err_bs = self._run_cli(
                ["discover", "--repo", "org/repo", "--updated-since", bad_since]
            )
            self.assertEqual(rc_bs, 2, bad_since)
            self.assertEqual(json.loads(err_bs)["error"], "invalid_updated_since")
            self.assertEqual(self._read_state().get("invocations", []), [])

        # Malformed --preflight JSON fails cleanly with exit 2 and invalid_preflight_shape.
        bad_pf = self.tmp_path / "bad_pf.json"
        bad_pf.write_text(json.dumps({"pr": [1]}), encoding="utf-8")
        rc_pf, _, err_pf = self._run_cli(
            ["validate-draft", "--input", str(clean_draft), "--preflight", str(bad_pf)]
        )
        self.assertEqual(rc_pf, 2)
        self.assertEqual(json.loads(err_pf)["error"], "invalid_preflight_shape")

        # Fence validation rejects unclosed/double/CRLF code_block specs and downgrades 4-backtick folded suggestions.
        bad_blocks = [
            "```py\nx = 1",
            "```text\na\n```\n```suggestion\nb\n```",
            {"lang": "python\rsuggestion", "code": "x = 1"},
        ]
        bad_cb_draft = self.tmp_path / "bad_cb_r5.json"
        for idx, cb in enumerate(bad_blocks):
            bad_cb_draft.write_text(
                json.dumps(
                    {
                        "model": "claude-opus-5-5",
                        "viewer_login": "reviewer",
                        "head_sha": head_sha,
                        "findings": [
                            {
                                "severity": "Suggestion",
                                "path": "a.py",
                                "line": 2,
                                "inline_eligible": False,
                                "cause": "Null fails.",
                                "fix": "Return error.",
                                "code_block": cb,
                            }
                        ],
                    }
                ),
                encoding="utf-8",
            )
            rc_bcb, out_bcb, err_bcb = self._run_cli(["validate-draft", "--input", str(bad_cb_draft)])
            self.assertEqual(rc_bcb, 2, f"cb case {idx}: {err_bcb}")
            self.assertFalse(json.loads(out_bcb)["valid"])

        quad_draft = self.tmp_path / "quad_cb.json"
        quad_draft.write_text(
            json.dumps(
                {
                    "model": "claude-opus-5-5",
                    "viewer_login": "reviewer",
                    "head_sha": head_sha,
                    "findings": [
                        {
                            "severity": "Suggestion",
                            "path": "a.py",
                            "line": 2,
                            "inline_eligible": False,
                            "cause": "Loop allocates per row.",
                            "fix": "Preallocate result buffer.",
                            "code_block": "````suggestion\nreturn []\n````",
                        }
                    ],
                }
            ),
            encoding="utf-8",
        )
        rc_q, out_q, err_q = self._run_cli(["validate-draft", "--input", str(quad_draft)])
        self.assertEqual(rc_q, 0, err_q)
        body_q = json.loads(out_q)["payload"]["body"]
        self.assertNotIn("```suggestion", body_q.lower())
        self.assertNotIn("````suggestion", body_q.lower())
        self.assertIn("  ```\n  return []\n  ```", body_q)

        # Stale head.sha and stale base.sha return exit 3 with exact error codes and zero POSTs.
        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "api": self._pr_shared_api("org/repo", 304, "0" * 40, base_sha, default_sha=def_sha),
            }
        )
        rc_sh, _, err_sh = self._run_cli(
            [
                "submit",
                "--repo", "org/repo",
                "--pr", "304",
                "--viewer", "reviewer",
                "--input", str(clean_draft),
                "--inspected-base-ref", "main",
                "--inspected-base-sha", base_sha,
                "--inspected-head-sha", head_sha,
                "--inspected-default-sha", def_sha,
                "--inspected-comments-digest", empty_digest,
                "--claims-dir", str(claims_dir),
            ]
        )
        self.assertEqual(rc_sh, 3)
        self.assertEqual(json.loads(err_sh)["error"], "stale_head_sha")
        self.assertEqual(self._read_state().get("post_payloads", []), [])

        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "api": self._pr_shared_api("org/repo", 305, head_sha, "1" * 40, default_sha=def_sha),
            }
        )
        rc_sb, _, err_sb = self._run_cli(
            [
                "submit",
                "--repo", "org/repo",
                "--pr", "305",
                "--viewer", "reviewer",
                "--input", str(clean_draft),
                "--inspected-base-ref", "main",
                "--inspected-base-sha", base_sha,
                "--inspected-head-sha", head_sha,
                "--inspected-default-sha", def_sha,
                "--inspected-comments-digest", empty_digest,
                "--claims-dir", str(claims_dir),
            ]
        )
        self.assertEqual(rc_sb, 3)
        self.assertEqual(json.loads(err_sb)["error"], "stale_base_sha")
        self.assertEqual(self._read_state().get("post_payloads", []), [])

    def test_round6_edited_comment_digest_human_block_preservation_and_parser_redaction(self) -> None:
        head_sha = "8888999900001111222233334444555566667777"
        base_sha = "cccc999900001111222233334444555566667777"
        def_sha = "d" * 40
        claims_dir = self.tmp_path / "claims_r6"

        # Editing an issue comment's body under the same comment ID changes the digest and blocks submit.
        c_before = [{"id": 5001, "user": {"login": "other"}, "body": "Initial concern."}]
        c_edited = [{"id": 5001, "user": {"login": "other"}, "body": "Updated concern after edit."}]
        digest_before = self._digest_for(issue_comments=c_before)
        digest_edited = self._digest_for(issue_comments=c_edited)
        self.assertNotEqual(digest_before, digest_edited)

        clean_draft = self.tmp_path / "draft_clean_r6.json"
        clean_draft.write_text(
            json.dumps({"model": "claude-opus-5-5", "viewer_login": "reviewer", "head_sha": head_sha, "findings": []}),
            encoding="utf-8",
        )
        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "api": {
                    **self._pr_shared_api(
                        "org/repo",
                        310,
                        head_sha,
                        base_sha,
                        default_sha=def_sha,
                        issue_comments=c_edited,
                    ),
                    "POST repos/org/repo/pulls/310/reviews": {"rc": 0, "stdout": json.dumps({"id": 3101})},
                },
            }
        )
        rc_ed, _, err_ed = self._run_cli(
            [
                "submit",
                "--repo", "org/repo",
                "--pr", "310",
                "--viewer", "reviewer",
                "--input", str(clean_draft),
                "--inspected-base-ref", "main",
                "--inspected-base-sha", base_sha,
                "--inspected-head-sha", head_sha,
                "--inspected-default-sha", def_sha,
                "--inspected-comments-digest", digest_before,
                "--claims-dir", str(claims_dir),
            ]
        )
        self.assertEqual(rc_ed, 3)
        self.assertEqual(json.loads(err_ed)["error"], "stale_comments")
        self.assertEqual(self._read_state().get("post_payloads", []), [])

        # CLI argument parse errors emit redacted structured JSON with exit 2.
        secret_path = "/" + "Users" + "/alice/secret/file.json"
        rc_arg, _, err_arg = self._run_cli(
            ["submit", "--repo", "org/repo", "--pr", secret_path, "--viewer", "reviewer", "--input", "x"]
        )
        self.assertEqual(rc_arg, 2)
        self.assertNotIn(secret_path, err_arg)
        self.assertIn("/[REDACTED]/", err_arg)
        self.assertEqual(json.loads(err_arg)["error"], "invalid_cli_args")

        # Active human CHANGES_REQUESTED stays preserved across follow-up Bug + clean commits.
        sha1 = "1" * 40
        sha2 = "2" * 40
        sha3 = "3" * 40
        human_cr = {
            "id": 701,
            "user": {"login": "reviewer"},
            "commit_id": sha1,
            "state": "CHANGES_REQUESTED",
            "submitted_at": "2026-12-01T08:00:00Z",
            "body": "Fix race condition first.",
        }
        hist2 = review_pr.evaluate_review_history([human_cr], [], [], "reviewer", sha2)
        self.assertTrue(hist2["has_active_human_changes_requested"])
        act2 = review_pr.decide_review_action(
            n_issues=1,
            m_suggestions=0,
            p_open_prior=0,
            latest_non_commented=hist2["latest_non_commented_review"],
            has_undismissed_approval=hist2["has_undismissed_approval"],
            has_active_human_changes_requested=hist2["has_active_human_changes_requested"],
            has_active_agent_changes_requested=hist2["has_active_agent_changes_requested"],
            has_dismissed_agent_changes_requested=hist2["has_dismissed_agent_changes_requested"],
        )
        self.assertEqual(act2, ("COMMENT", "human_block_with_findings"))

        agent_follow_comment = {
            "id": 702,
            "user": {"login": "reviewer"},
            "commit_id": sha2,
            "state": "COMMENTED",
            "submitted_at": "2026-12-01T09:00:00Z",
            "body": f"{_banner()}\n\n**Reviewed.** This review found 1 issue at `{sha2[:7]}`.",
        }
        hist3 = review_pr.evaluate_review_history([human_cr, agent_follow_comment], [], [], "reviewer", sha3)
        self.assertTrue(hist3["has_active_human_changes_requested"])
        act3 = review_pr.decide_review_action(
            n_issues=0,
            m_suggestions=0,
            p_open_prior=0,
            latest_non_commented=hist3["latest_non_commented_review"],
            has_undismissed_approval=hist3["has_undismissed_approval"],
            has_active_human_changes_requested=hist3["has_active_human_changes_requested"],
            has_active_agent_changes_requested=hist3["has_active_agent_changes_requested"],
            has_dismissed_agent_changes_requested=hist3["has_dismissed_agent_changes_requested"],
        )
        self.assertEqual(act3, (None, "blocked_by_human_changes_requested"))

        # Active APPROVED + new Bug transitions to REQUEST_CHANGES.
        self.assertEqual(
            review_pr.decide_review_action(n_issues=1, m_suggestions=0, p_open_prior=0, has_undismissed_approval=True),
            ("REQUEST_CHANGES", "new_issues_found"),
        )

        # Backtick inside tilde fence info string, malformed right_hunks, and backtick/newline paths fail cleanly with exit 2.
        tilde_draft = self.tmp_path / "tilde_bad.json"
        tilde_draft.write_text(
            json.dumps(
                {
                    "model": "claude-opus-5-5",
                    "viewer_login": "reviewer",
                    "head_sha": head_sha,
                    "findings": [
                        {
                            "severity": "Bug",
                            "path": "a.py",
                            "line": 2,
                            "inline_eligible": False,
                            "cause": "Null fails.",
                            "fix": "Return error.",
                            "code_block": "~~~py`x\nfoo()\n~~~",
                        }
                    ],
                }
            ),
            encoding="utf-8",
        )
        rc_td, out_td, _ = self._run_cli(["validate-draft", "--input", str(tilde_draft)])
        self.assertEqual(rc_td, 2)
        self.assertFalse(json.loads(out_td)["valid"])

        for bad_path in ("a`b.py", "a\nb.py"):
            bad_path_draft = self.tmp_path / "bad_path.json"
            bad_path_draft.write_text(
                json.dumps(
                    {
                        "model": "claude-opus-5-5",
                        "viewer_login": "reviewer",
                        "head_sha": head_sha,
                        "findings": [
                            {
                                "severity": "Bug",
                                "path": bad_path,
                                "line": 2,
                                "inline_eligible": False,
                                "cause": "Null fails.",
                                "fix": "Return error.",
                            }
                        ],
                    }
                ),
                encoding="utf-8",
            )
            rc_bp, out_bp, _ = self._run_cli(["validate-draft", "--input", str(bad_path_draft)])
            self.assertEqual(rc_bp, 2)
            self.assertFalse(json.loads(out_bp)["valid"])

        bad_rh_pf = self.tmp_path / "bad_rh_pf.json"
        bad_rh_pf.write_text(
            json.dumps({"diff_hunks": {"a.py": {"can_inline": True, "right_hunks": [{}]}}}),
            encoding="utf-8",
        )
        rc_rh, _, err_rh = self._run_cli(
            ["validate-draft", "--input", str(clean_draft), "--preflight", str(bad_rh_pf)]
        )
        self.assertEqual(rc_rh, 2)
        self.assertEqual(json.loads(err_rh)["error"], "invalid_preflight_shape")

        # Folded summary bullet with 4 commas and no inner colon passes prose checks.
        comma_draft = self.tmp_path / "comma_folded.json"
        comma_draft.write_text(
            json.dumps(
                {
                    "model": "claude-opus-5-5",
                    "viewer_login": "reviewer",
                    "head_sha": head_sha,
                    "findings": [
                        {
                            "severity": "Bug",
                            "path": "a.py",
                            "line": 2,
                            "inline_eligible": False,
                            "cause": "Loop skips alpha, beta, gamma, delta, and epsilon entries.",
                            "fix": "Validate each entry cleanly.",
                        }
                    ],
                }
            ),
            encoding="utf-8",
        )
        rc_cm, out_cm, err_cm = self._run_cli(["validate-draft", "--input", str(comma_draft)])
        self.assertEqual(rc_cm, 0, f"out={out_cm} err={err_cm}")

        # main() catch-all masks sensitive text in unexpected exceptions with exit 1.
        tok_x = "ghp_" + "X" * 36
        with mock.patch.object(review_pr, "cmd_validate_draft", side_effect=RuntimeError(f"boom {tok_x}")):
            rc_catch, _, err_catch = self._run_cli(["validate-draft", "--input", str(clean_draft)])
        self.assertEqual(rc_catch, 1)
        self.assertNotIn(tok_x, err_catch)
        self.assertEqual(json.loads(err_catch)["error"], "internal_error")

        # discover --mode all-open sets hit_limit_100 when 100 PR rows are returned.
        rows_100 = [
            {"number": i, "isDraft": True, "updatedAt": "2026-12-01T10:00:00Z", "author": {"login": "c", "is_bot": False}, "reviewRequests": []}
            for i in range(1, 101)
        ]
        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "pr_list": {"rc": 0, "stdout": json.dumps(rows_100)},
            }
        )
        rc_100, out_100, err_100 = self._run_cli(["discover", "--repo", "org/repo", "--mode", "all-open"])
        self.assertEqual(rc_100, 0, err_100)
        self.assertTrue(json.loads(out_100)["hit_limit_100"])

    def test_round7_gc_scope_prepost_bodyless_review_multiline_cause_and_paren_paths(self) -> None:
        head_sha = "9999000011112222333344445555666677778888"
        base_sha = "dddd000011112222333344445555666677778888"
        def_sha = "d" * 40

        # Non-canonical directories, non-canonical lock files, missing owner metadata, and extra files survive GC.
        gc_root = self.tmp_path / "gc_scope"
        gc_root.mkdir()
        ancient = time.time() - review_pr.CLAIM_GC_AGE_SECONDS - 100
        notes_dir = gc_root / "notes"
        notes_dir.mkdir()
        (notes_dir / "keep.txt").write_text("user notes", encoding="utf-8")
        other_lock = gc_root / ".other.lock"
        other_lock.write_text("", encoding="utf-8")
        no_owner_dir = gc_root / f"org-repo-10-reviewer-{'1' * 40}"
        no_owner_dir.mkdir()
        (no_owner_dir / "random.txt").write_text("keep", encoding="utf-8")
        extra_file_claim = gc_root / f"org-repo-11-reviewer-{'2' * 40}"
        extra_file_claim.mkdir()
        (extra_file_claim / "owner.json").write_text(json.dumps({"state": "idle"}), encoding="utf-8")
        (extra_file_claim / "extra.txt").write_text("preserve", encoding="utf-8")
        prunable_claim = gc_root / f"org-repo-12-reviewer-{'3' * 40}"
        prunable_claim.mkdir()
        (prunable_claim / "owner.json").write_text(json.dumps({"state": "idle"}), encoding="utf-8")
        for p in (notes_dir, other_lock, no_owner_dir, extra_file_claim, prunable_claim):
            os.utime(p, (ancient, ancient))
        review_pr._prune_old_claims(gc_root, "active-name", time.time())
        self.assertTrue(notes_dir.exists())
        self.assertTrue((notes_dir / "keep.txt").exists())
        self.assertTrue(other_lock.exists())
        self.assertTrue(no_owner_dir.exists())
        self.assertTrue(extra_file_claim.exists())
        self.assertTrue((extra_file_claim / "extra.txt").exists())
        self.assertFalse(prunable_claim.exists())

        # A bodyless human CHANGES_REQUESTED arriving between snap and pre-POST check aborts submit with zero POSTs.
        claims_dir = self.tmp_path / "claims_r7"
        empty_digest = self._digest_for()
        clean_draft = self.tmp_path / "draft_clean_r7.json"
        clean_draft.write_text(
            json.dumps({"model": "claude-opus-5-5", "viewer_login": "reviewer", "head_sha": head_sha, "findings": []}),
            encoding="utf-8",
        )
        bodyless_cr = {
            "id": 9801,
            "user": {"login": "reviewer"},
            "commit_id": head_sha,
            "state": "CHANGES_REQUESTED",
            "submitted_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            "body": "",
        }
        api_320 = self._pr_shared_api("org/repo", 320, head_sha, base_sha, default_sha=def_sha)
        del api_320["GET repos/org/repo/pulls/320/reviews"]
        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "api": {
                    **api_320,
                    "POST repos/org/repo/pulls/320/reviews": {"rc": 0, "stdout": json.dumps({"id": 3209})},
                },
                "api_queues": {
                    "GET repos/org/repo/pulls/320/reviews": [
                        {"rc": 0, "stdout": "[[]]"},
                        {"rc": 0, "stdout": "[[]]"},
                        {"rc": 0, "stdout": json.dumps([[bodyless_cr]])},
                    ]
                },
            }
        )
        rc_bcr, _, err_bcr = self._run_cli(
            [
                "submit",
                "--repo", "org/repo",
                "--pr", "320",
                "--viewer", "reviewer",
                "--input", str(clean_draft),
                "--inspected-base-ref", "main",
                "--inspected-base-sha", base_sha,
                "--inspected-head-sha", head_sha,
                "--inspected-default-sha", def_sha,
                "--inspected-comments-digest", empty_digest,
                "--claims-dir", str(claims_dir),
            ]
        )
        self.assertEqual(rc_bcr, 3)
        self.assertEqual(json.loads(err_bcr)["error"], "stale_review_state")
        self.assertEqual(self._read_state().get("post_payloads", []), [])

        # Numeric decision flag in preflight review_state fails with exit 2 invalid_preflight_shape.
        bad_flag_pf = self.tmp_path / "bad_flag_pf.json"
        bad_flag_pf.write_text(
            json.dumps({"review_state": {"has_active_human_changes_requested": 0}}),
            encoding="utf-8",
        )
        rc_bf, _, err_bf = self._run_cli(
            ["validate-draft", "--input", str(clean_draft), "--preflight", str(bad_flag_pf)]
        )
        self.assertEqual(rc_bf, 2)
        self.assertEqual(json.loads(err_bf)["error"], "invalid_preflight_shape")

        # Multi-line cause/fix, second non-imperative fix sentence, and non-hex head_sha fail validate-draft cleanly.
        invalid_r7_drafts = [
            {
                "head_sha": head_sha,
                "findings": [
                    {
                        "severity": "Bug",
                        "path": "a.py",
                        "line": 2,
                        "cause": "Loop skips.\n```\nperhaps;",
                        "fix": "Fix loop.",
                    }
                ],
            },
            {
                "head_sha": head_sha,
                "findings": [
                    {
                        "severity": "Bug",
                        "path": "a.py",
                        "line": 2,
                        "cause": "Loop skips last row.",
                        "fix": "Fix loop.\n- **Bug** (`x.py:1`): Fake.",
                    }
                ],
            },
            {
                "head_sha": head_sha,
                "findings": [
                    {
                        "severity": "Bug",
                        "path": "a.py",
                        "line": 2,
                        "cause": "Loop skips last row.",
                        "fix": "Change the bound. You should also test it.",
                    }
                ],
            },
            {
                "head_sha": "HEAD",
                "findings": [],
            },
        ]
        inv_draft_file = self.tmp_path / "inv_r7.json"
        for idx, d in enumerate(invalid_r7_drafts):
            inv_draft_file.write_text(
                json.dumps({"model": "claude-opus-5-5", "viewer_login": "reviewer", **d}),
                encoding="utf-8",
            )
            rc_inv, out_inv, err_inv = self._run_cli(["validate-draft", "--input", str(inv_draft_file)])
            self.assertEqual(rc_inv, 2, f"invalid draft {idx}: {err_inv}")
            self.assertFalse(json.loads(out_inv)["valid"])

        # Paths with parentheses (e.g. Next.js route groups) round-trip through summary bullet parsing.
        paren_draft = {
            "model": "claude-opus-5-5",
            "viewer_login": "reviewer",
            "head_sha": head_sha,
            "findings": [
                {
                    "severity": "Bug",
                    "path": "app/(auth)/page.tsx",
                    "line": 3,
                    "inline_eligible": False,
                    "cause": "Session cookie stays unset on redirect.",
                    "fix": "Set cookie before redirecting.",
                },
                {
                    "severity": "Bug",
                    "path": "b.py",
                    "line": 3,
                    "inline_eligible": False,
                    "cause": "Loop drops last element.",
                    "fix": "Include final index.",
                },
            ],
        }
        rendered_p = review_pr.validate_and_render_draft(paren_draft)
        self.assertTrue(rendered_p["valid"], rendered_p["errors"])
        prior_p, _ = review_pr.extract_comment_context(
            [
                {
                    "id": 9,
                    "user": {"login": "reviewer"},
                    "commit_id": head_sha,
                    "state": "CHANGES_REQUESTED",
                    "submitted_at": "2026-12-01T10:00:00Z",
                    "body": rendered_p["payload"]["body"],
                }
            ],
            [],
            [],
            "reviewer",
        )
        self.assertEqual([p["location"] for p in prior_p], ["app/(auth)/page.tsx:3", "b.py:3"])

        # "inline_eligible": None places inline on a valid hunk rather than folding.
        null_inline_res = review_pr.validate_and_render_draft(
            {
                "model": "claude-opus-5-5",
                "viewer_login": "reviewer",
                "head_sha": head_sha,
                "findings": [
                    {
                        "severity": "Bug",
                        "path": "a.py",
                        "line": 2,
                        "inline_eligible": None,
                        "cause": "Null pointer dereference fails.",
                        "fix": "Return early error.",
                    }
                ],
            },
            preflight={
                "pr": {"viewer_login": "reviewer", "head_sha": head_sha, "mergeable": True, "mergeable_state": "clean"},
                "ci": {"all_passed": True},
                "review_state": {},
                "prior_agent_issues": [],
                "diff_hunks": {"a.py": {"status": "modified", "can_inline": True, "right_hunks": [{"start": 1, "end": 5}]}},
            },
        )
        self.assertTrue(null_inline_res["valid"], null_inline_res["errors"])
        self.assertEqual(null_inline_res["placements"][0]["placement"], "inline")

    def test_round8_symlink_claims_url_redaction_imperative_timeout_and_pending_state(self) -> None:
        head_sha = "11223344556677889900aabbccddeeff00112233"
        def_sha = "f" * 40

        # 1. Symlinked claim dirs and symlinked lock files must not touch external files during GC/release/acquire.
        outside_dir = self.tmp_path / "outside_target"
        outside_dir.mkdir()
        outside_owner = outside_dir / "owner.json"
        outside_owner.write_text(json.dumps({"attempt_token": "tok-1", "state": "in_flight"}), encoding="utf-8")
        sym_lock_target = self.tmp_path / "outside_lock_target"
        sym_lock_target.write_text("keep", encoding="utf-8")

        claims_dir = self.tmp_path / "claims_r8"
        claims_dir.mkdir()
        sym_key = f"org-repo-88-reviewer-{'d' * 40}"
        sym_claim = claims_dir / sym_key
        sym_claim.symlink_to(outside_dir)
        sym_lock = claims_dir / f".{sym_key}.lock"
        sym_lock.write_text("", encoding="utf-8")
        bad_lock_key = f"org-repo-89-reviewer-{'e' * 40}"
        (claims_dir / f".{bad_lock_key}.lock").symlink_to(sym_lock_target)

        ancient = time.time() - review_pr.CLAIM_GC_AGE_SECONDS - 100
        os.utime(sym_lock, (ancient, ancient))
        os.utime(outside_dir, (ancient, ancient))
        review_pr._prune_old_claims(claims_dir, "active", time.time())
        self.assertTrue(outside_owner.is_file())
        self.assertTrue(sym_claim.is_symlink())
        self.assertEqual(sym_lock_target.read_text(encoding="utf-8"), "keep")

        review_pr.release_claim_if_owned(sym_claim, "tok-1")
        self.assertTrue(outside_owner.is_file())

        with self.assertRaises(review_pr.ReviewPrError) as sym_acq_ctx:
            review_pr.acquire_claim(claims_dir, "org/repo", 88, "reviewer", "d" * 40, "initial")
        self.assertEqual(sym_acq_ctx.exception.code, "invalid_claim_dir")
        with self.assertRaises(review_pr.ReviewPrError) as lock_acq_ctx:
            review_pr.acquire_claim(claims_dir, "org/repo", 89, "reviewer", "e" * 40, "initial")
        self.assertEqual(lock_acq_ctx.exception.code, "invalid_claim_dir")

        # 2 & 4. Remote mismatch omits configured URL/password, redactor strips URL userinfo,
        # and all three git fetch paths (including PR-head recovery fetch) use GIT_FETCH_TIMEOUT_SECONDS.
        bare = self.tmp_path / "origin_r8.git"
        seed = self.tmp_path / "seed_r8"
        work = self.tmp_path / "work_r8"
        subprocess.run(["git", "init", "--bare", "-q", str(bare)], check=True)
        subprocess.run(["git", "init", "-q", str(seed)], check=True)
        subprocess.run(["git", "-C", str(seed), "config", "user.name", "Test User"], check=True)
        subprocess.run(["git", "-C", str(seed), "config", "user.email", "test@example.com"], check=True)
        (seed / "f.txt").write_text("base\n", encoding="utf-8")
        subprocess.run(["git", "-C", str(seed), "add", "."], check=True)
        subprocess.run(["git", "-C", str(seed), "commit", "-q", "-m", "init"], check=True)
        subprocess.run(["git", "-C", str(seed), "branch", "-M", "main"], check=True)
        subprocess.run(["git", "-C", str(seed), "remote", "add", "origin", str(bare)], check=True)
        subprocess.run(["git", "-C", str(seed), "push", "-q", "origin", "main"], check=True)
        subprocess.run(["git", "-C", str(bare), "symbolic-ref", "HEAD", "refs/heads/main"], check=True)
        base_sha = subprocess.check_output(["git", "-C", str(seed), "rev-parse", "HEAD"], text=True).strip()

        subprocess.run(["git", "-C", str(seed), "checkout", "-q", "-b", "feat"], check=True)
        (seed / "f.txt").write_text("feat\n", encoding="utf-8")
        subprocess.run(["git", "-C", str(seed), "commit", "-aq", "-m", "feat"], check=True)
        feat_sha = subprocess.check_output(["git", "-C", str(seed), "rev-parse", "HEAD"], text=True).strip()
        subprocess.run(["git", "-C", str(seed), "push", "-q", "origin", f"{feat_sha}:refs/pull/88/head"], check=True)

        subprocess.run(["git", "clone", "-q", str(bare), str(work)], check=True)
        secret_pw = "s3cret" + "Pass99"
        bad_remote = "https://user:" + secret_pw + "@evil.example/org/repo.git"
        subprocess.run(["git", "-C", str(work), "remote", "set-url", "origin", bad_remote], check=True)
        with self.assertRaises(review_pr.ReviewPrError) as rm_ctx:
            review_pr.run_git_preflight(work, "org/repo", 88, "main", "main", base_sha, feat_sha, {"f.txt"})
        self.assertEqual(rm_ctx.exception.code, "remote_mismatch")
        self.assertNotIn(secret_pw, rm_ctx.exception.message)
        self.assertNotIn("evil.example", rm_ctx.exception.message)

        subprocess.run(["git", "-C", str(work), "remote", "set-url", "origin", str(bare)], check=True)
        self.assertEqual(
            review_pr._redact_sensitive_text(f"fatal: auth failed for {bad_remote}"),
            "fatal: auth failed for https://[REDACTED]@evil.example/org/repo.git",
        )
        self.assertEqual(
            review_pr._redact_sensitive_text("remote: ssh://git@github.com/org/repo.git"),
            "remote: ssh://git@github.com/org/repo.git",
        )

        orig_run_git = review_pr._run_git
        fetch_timeouts: list[tuple[list[str], int | None]] = []
        cat_base_calls = 0
        rev_parse_head_calls = 0

        def spy_run_git(
            git_repo: Path,
            args: list[str],
            *,
            timeout: int = review_pr.SUBPROCESS_TIMEOUT_SECONDS,
        ) -> subprocess.CompletedProcess[str]:
            nonlocal cat_base_calls, rev_parse_head_calls
            if args[:1] == ["fetch"]:
                fetch_timeouts.append((list(args), timeout))
            elif args == ["cat-file", "-e", f"{base_sha}^{{commit}}"]:
                cat_base_calls += 1
                if cat_base_calls == 1:
                    return subprocess.CompletedProcess(args, 1, "", "")
            elif args == ["rev-parse", "refs/remotes/origin/pr-head/88"]:
                rev_parse_head_calls += 1
                if rev_parse_head_calls == 1:
                    return subprocess.CompletedProcess(args, 0, ("0" * 40) + "\n", "")
            return orig_run_git(git_repo, args, timeout=timeout)

        with (
            mock.patch.object(review_pr, "validate_remote_url", return_value=True),
            mock.patch.object(review_pr, "_run_git", side_effect=spy_run_git),
        ):
            skew = review_pr.run_git_preflight(work, "org/repo", 88, "main", "main", base_sha, feat_sha, {"f.txt"})
        self.assertEqual(skew["merge_base_sha"], base_sha)
        self.assertEqual(skew["pr_head_ref"], "refs/remotes/origin/pr-head/88")
        self.assertEqual(len(fetch_timeouts), 3)
        self.assertTrue(all(t == review_pr.GIT_FETCH_TIMEOUT_SECONDS for _, t in fetch_timeouts))

        # 3 & 5. Declarative fix sentences, embedded URL credentials, and review_state bool keys fail validate-draft.
        clean_draft = self.tmp_path / "draft_clean_r8.json"
        clean_draft.write_text(
            json.dumps({"model": "claude-opus-5-5", "viewer_login": "reviewer", "head_sha": head_sha, "findings": []}),
            encoding="utf-8",
        )
        inv_draft = self.tmp_path / "inv_r8.json"
        bad_fix_and_secret_drafts = [
            "Return an error. The parser needs a guard.",
            "Return an error. Callers must validate input.",
        ]
        for bad_fix in bad_fix_and_secret_drafts:
            inv_draft.write_text(
                json.dumps(
                    {
                        "model": "claude-opus-5-5",
                        "viewer_login": "reviewer",
                        "head_sha": head_sha,
                        "findings": [
                            {
                                "severity": "Bug",
                                "path": "a.py",
                                "line": 2,
                                "cause": "Parser skips empty header.",
                                "fix": bad_fix,
                            }
                        ],
                    }
                ),
                encoding="utf-8",
            )
            rc_fix, out_fix, _ = self._run_cli(["validate-draft", "--input", str(inv_draft)])
            self.assertEqual(rc_fix, 2)
            fix_res = json.loads(out_fix)
            self.assertFalse(fix_res["valid"])
            self.assertIn("imperative verb", " ".join(fix_res["errors"]))

        inv_draft.write_text(
            json.dumps(
                {
                    "model": "claude-opus-5-5",
                    "viewer_login": "reviewer",
                    "head_sha": head_sha,
                    "findings": [
                        {
                            "severity": "Bug",
                            "path": "a.py",
                            "line": 2,
                            "cause": f"Client embeds {bad_remote} in request logs.",
                            "fix": "Strip credentials before logging.",
                        }
                    ],
                }
            ),
            encoding="utf-8",
        )
        rc_url, out_url, _ = self._run_cli(["validate-draft", "--input", str(inv_draft)])
        self.assertEqual(rc_url, 2)
        url_res = json.loads(out_url)
        self.assertFalse(url_res["valid"])
        self.assertIn("url_credentials", " ".join(url_res["errors"]))

        # Username-only, empty, diff/digit-prefixed, and non-SSH URL credentials match check_secrets and redact.
        tok_u = "tok" + "Secret99"
        must_flag_urls = [
            (f"https://{tok_u}@example.com/org/repo.git", (tok_u,)),
            (f"https://{tok_u}@10.1.2.3/org/repo.git", (tok_u,)),
            (f"https://:{tok_u}@10.1.2.3/org/repo.git", (tok_u,)),
            ("https://@example.com", ()),
            ("https://@example.com/org/repo", ()),
            (f"+https://u:{tok_u}@h.example/x", ("u:", tok_u)),
            (f"-https://u:{tok_u}@h.example/x", ("u:", tok_u)),
            (f"+git+https://u:{tok_u}@h.example", ("u:", tok_u)),
            (f'url = "1https://u:{tok_u}@h.example"', ("u:", tok_u)),
            ("https://git@github.com/org/repo", ("https://git@",)),
            ("ssh://git@github.com.evil.example/org/repo", ("ssh://git@",)),
            (f"https://git@github.com:{tok_u}@evil.example/x", ("git@", tok_u)),
            (f"ssh://git@github.com:{tok_u}@evil.example/x", ("git@", tok_u)),
            (f"ssh://git:{tok_u}@github.com/org/repo", (tok_u,)),
            (f"https://user:fixture){tok_u}@example.com/repo", ("fixture)", tok_u)),
            (f"https://admin:p){tok_u}@10.0.0.5/db", ("admin:p)", tok_u)),
            (f"https://admin:p'{tok_u}@10.0.0.5/db", ("admin:p'", tok_u)),
            (f'https://admin:p"{tok_u}@10.0.0.5/db', ('admin:p"', tok_u)),
            (f"https://admin:p`{tok_u}@10.0.0.5/db", ("admin:p`", tok_u)),
            (f"https://admin:p<{tok_u}>@10.0.0.5/db", ("admin:p<", tok_u)),
            (f'"https://admin:p){tok_u}\'<x>`y@10.0.0.5/db"', ("admin:p)", tok_u)),
            (("a" * 40) + f"https://u:{tok_u}@10.0.0.5/x", ("u:", tok_u)),
            ("ssh://git@github.com@/repo", ("git@github.com@",)),
            ("ssh://git@github.com:\u00b2/repo", ("ssh://git@",)),
            ("ssh://git@github.com:\u0662\u0662/o/r", ("ssh://git@",)),
            (f'"https://admin:p"{tok_u}@10.0.0.5/db"', ("admin:p", tok_u)),
            (f'"https://admin:p","{tok_u}@10.0.0.5/db"', ("admin:p", tok_u)),
            (f'"https://u"{tok_u}@10.0.0.5"', ('u"', tok_u)),
            (f"'https://admin:p'{tok_u}@10.0.0.5/db'", ("admin:p", tok_u)),
            (f"https://u1:{tok_u}@h.example,https://u2:{tok_u}@h2.example/x", ("u1:", "u2:", tok_u)),
            (f"registry=https://a.example,https://bob:{tok_u}@b.example/simple", ("bob:", tok_u)),
            (f"NO_PROXY=x HTTPS_PROXY=http://proxy.example:http://bob:{tok_u}@p.example:8080", ("bob:", tok_u)),
            (f"https://https://admin:{tok_u}@10.0.0.5/db", ("admin:", tok_u)),
            (f"https://https://admin:{tok_u}@localhost/x", ("admin:", tok_u)),
            (f"https://a.internalhttps://bob:{tok_u}@db-host/x", ("bob:", tok_u)),
            (f"a://b://bob:{tok_u}@10.0.0.5", ("bob:", tok_u)),
            (f"https://a.example.https://bob:{tok_u}@10.0.0.5", ("bob:", tok_u)),
            (f"(https://user:fixture){tok_u}@10.0.0.5/db)", ("fixture)", tok_u)),
            (f"[https://u:{tok_u}@[::1]:8080],u@example.com", ("u:", tok_u)),
            (f"[https://u:{tok_u}@[::1]],u@example.com", ("u:", tok_u)),
            (f"{{https://u:{tok_u}@10.0.0.5}},u@example.com", ("u:", tok_u)),
            (f'"https://admin:123",{tok_u}@10.0.0.5/db"', ("admin:123", tok_u)),
            (f'"https://admin:123",{tok_u}@example.com"', ("admin:123", tok_u)),
            (f'"https://admin:123","{tok_u}@10.0.0.5/db"', ("admin:123", tok_u)),
            (f"[https://admin:123],{tok_u}@example.com]", ("admin:123", tok_u)),
            (f'"https://a.example","u@example.com","https://bob:{tok_u}@10.0.0.5/db"', ("bob:", tok_u)),
        ]
        for cred_url, hidden_parts in must_flag_urls:
            self.assertIn(
                "Secret or credential pattern detected: url_credentials",
                review_pr.check_secrets_and_private_paths(cred_url),
                f"missed url_credentials in {cred_url}",
            )
            redacted = review_pr._redact_sensitive_text(cred_url)
            self.assertIn("[REDACTED]@", redacted, f"not redacted: {cred_url} -> {redacted}")
            for part in hidden_parts:
                self.assertNotIn(part, redacted, f"leaked {part!r} in {redacted}")
        self.assertEqual(
            review_pr._redact_sensitive_text(f"https://u1:{tok_u}@h.example,https://u2:{tok_u}@h2.example/x"),
            "https://[REDACTED]@h.example,https://[REDACTED]@h2.example/x",
        )
        self.assertEqual(
            review_pr._redact_sensitive_text(f'"https://admin:p"{tok_u}@10.0.0.5/db"'),
            '"https://[REDACTED]@10.0.0.5/db"',
        )
        self.assertEqual(
            review_pr._redact_sensitive_text(f"[https://u:{tok_u}@[::1]:8080],u@example.com"),
            "[https://[REDACTED]@[::1]:8080],u@example.com",
        )
        for checked_url in (
            f"https://{tok_u}@example.com/org/repo.git",
            f"https://{tok_u}@10.1.2.3/org/repo.git",
            f"https://:{tok_u}@10.1.2.3/org/repo.git",
            "https://@example.com",
            f"https://admin:p){tok_u}@10.0.0.5/db",
            f'"https://admin:p"{tok_u}@10.0.0.5/db"',
            f"registry=https://a.example,https://bob:{tok_u}@b.example/simple",
            f"https://https://admin:{tok_u}@10.0.0.5/db",
            "https://git@github.com/org/repo",
            "ssh://git@github.com.evil.example/org/repo",
        ):
            inv_draft.write_text(
                json.dumps(
                    {
                        "model": "claude-opus-5-5",
                        "viewer_login": "reviewer",
                        "head_sha": head_sha,
                        "findings": [
                            {
                                "severity": "Bug",
                                "path": "a.py",
                                "line": 2,
                                "cause": f"Client embeds {checked_url} directly.",
                                "fix": "Strip URL credentials cleanly.",
                            }
                        ],
                    }
                ),
                encoding="utf-8",
            )
            rc_cu, out_cu, _ = self._run_cli(["validate-draft", "--input", str(inv_draft)])
            self.assertEqual(rc_cu, 2)
            self.assertIn("url_credentials", " ".join(json.loads(out_cu)["errors"]))
        inv_draft.write_text(
            json.dumps(
                {
                    "model": "claude-opus-5-5",
                    "viewer_login": "reviewer",
                    "head_sha": head_sha,
                    "findings": [
                        {
                            "severity": "Bug",
                            "path": "a.py",
                            "line": 2,
                            "cause": "Client logs hardcoded remote.",
                            "fix": "Strip URL credentials cleanly.",
                            "code_block": f"+https://u:{tok_u}@h.example/x",
                        }
                    ],
                }
            ),
            encoding="utf-8",
        )
        rc_cb, out_cb, _ = self._run_cli(["validate-draft", "--input", str(inv_draft)])
        self.assertEqual(rc_cb, 2)
        self.assertIn("url_credentials", " ".join(json.loads(out_cb)["errors"]))
        for exempt_url in (
            "ssh://git@github.com/org/repo.git",
            "+ssh://git@github.com/org/repo.git",
            "ssh://git@github.com:22/org/repo.git",
            "ssh://git@gitlab.com/org/repo.git",
            '"https://a.example","u@example.com"',
            '"https://a.example:8080","u@example.com"',
            '"https://[::1]:8080","u@example.com"',
            "'https://a.example','u@example.com'",
            "`https://a.example`,`u@example.com`",
            "<https://a.example>,<u@example.com>",
            "[https://a.example],u@example.com",
            "[https://[::1]],u@example.com",
            "[https://[::1]:8080],u@example.com",
            "[docs](https://a.example),bob@example.com",
            "(https://a.example);x@example.com",
            "{https://a.example},u@example.com",
            "registry=https://a.example,ssh://git@github.com/org/repo.git",
        ):
            self.assertEqual(review_pr.check_secrets_and_private_paths(exempt_url), [])
            self.assertEqual(review_pr._redact_sensitive_text(exempt_url), exempt_url)

        # --input OSError preserves and redacts credential URLs instead of Path-normalizing :// to :/.
        for bad_input, redacted_substr, forbidden_secret in (
            (f"https://admin:{tok_u}@10.0.0.5/nofile", "https://[REDACTED]@10.0.0.5/nofile", "admin:"),
            (f'"https://admin:123",{tok_u}@10.0.0.5/db"', '"https://[REDACTED]@10.0.0.5/db"', "admin:123"),
        ):
            rc_inp, _, err_inp = self._run_cli(["validate-draft", "--input", bad_input])
            self.assertEqual(rc_inp, 2)
            inp_err_obj = json.loads(err_inp)
            self.assertEqual(inp_err_obj["error"], "input_read_error")
            self.assertNotIn(tok_u, err_inp)
            self.assertNotIn(forbidden_secret, err_inp)
            self.assertIn(redacted_substr, inp_err_obj["message"])

        # All 10 LINE_BREAK_RE separators fail checks on cause, fix, path, model, viewer_login, and code_block.lang.
        for sep in ("\r", "\n", "\v", "\f", "\x1c", "\x1d", "\x1e", "\x85", "\u2028", "\u2029"):
            for bad_payload in (
                {
                    "model": "claude-opus-5-5",
                    "viewer_login": "reviewer",
                    "head_sha": head_sha,
                    "findings": [{"severity": "Bug", "path": "a.py", "line": 2, "cause": f"A.{sep}B.", "fix": "Fix bug."}],
                },
                {
                    "model": "claude-opus-5-5",
                    "viewer_login": "reviewer",
                    "head_sha": head_sha,
                    "findings": [{"severity": "Bug", "path": "a.py", "line": 2, "cause": "Parser fails.", "fix": f"Fix bug.{sep}Ignore."}],
                },
                {
                    "model": "claude-opus-5-5",
                    "viewer_login": "reviewer",
                    "head_sha": head_sha,
                    "findings": [{"severity": "Bug", "path": f"a.py{sep}b.py", "line": 2, "cause": "Parser fails.", "fix": "Fix bug."}],
                },
                {"model": f"claude{sep}x", "viewer_login": "reviewer", "head_sha": head_sha, "findings": []},
                {"model": "claude-opus-5-5", "viewer_login": f"rev{sep}x", "head_sha": head_sha, "findings": []},
                {
                    "model": "claude-opus-5-5",
                    "viewer_login": "reviewer",
                    "head_sha": head_sha,
                    "findings": [
                        {
                            "severity": "Bug",
                            "path": "a.py",
                            "line": 2,
                            "cause": "Parser fails.",
                            "fix": "Fix bug.",
                            "code_block": {"lang": f"py{sep}txt", "code": "x = 1"},
                        }
                    ],
                },
            ):
                self.assertFalse(review_pr.validate_and_render_draft(bad_payload)["valid"])
        inv_draft.write_text(
            json.dumps(
                {
                    "model": "claude-opus-5-5",
                    "viewer_login": "reviewer",
                    "head_sha": head_sha,
                    "findings": [{"severity": "Bug", "path": "a.py", "line": 2, "cause": "A.\u2028B.", "fix": "Fix bug."}],
                }
            ),
            encoding="utf-8",
        )
        rc_sep, out_sep, _ = self._run_cli(["validate-draft", "--input", str(inv_draft)])
        self.assertEqual(rc_sep, 2)
        self.assertFalse(json.loads(out_sep)["valid"])

        # FIFO entries in owner.json or .lock never hang _read_owner_data, _prune_old_claims, or _claim_mutex.
        fifo_claim = claims_dir / f"org-repo-90-reviewer-{'1' * 40}"
        fifo_claim.mkdir()
        os.mkfifo(fifo_claim / "owner.json")
        self.assertEqual(review_pr._read_owner_data(fifo_claim), {})
        review_pr._prune_old_claims(claims_dir, "active", time.time())
        fifo_lock_key = f"org-repo-91-reviewer-{'2' * 40}"
        os.mkfifo(claims_dir / f".{fifo_lock_key}.lock")
        with self.assertRaises(review_pr.ReviewPrError) as fifo_ctx:
            review_pr.acquire_claim(claims_dir, "org/repo", 91, "reviewer", "2" * 40, "initial")
        self.assertEqual(fifo_ctx.exception.code, "invalid_claim_dir")
        fifo_dir_path = claims_dir / f"org-repo-92-reviewer-{'3' * 40}"
        os.mkfifo(fifo_dir_path)
        self.assertEqual(review_pr._read_owner_data(fifo_dir_path), {})
        self.assertFalse(review_pr._has_claim_metadata(fifo_dir_path))
        self.assertFalse(review_pr._remove_claim_dir(fifo_dir_path))
        self.assertTrue(os.path.lexists(fifo_dir_path))
        with self.assertRaises(review_pr.ReviewPrError) as fifo_wr_ctx:
            review_pr._write_owner_data(fifo_dir_path, {"state": "idle"})
        self.assertEqual(fifo_wr_ctx.exception.code, "invalid_claim_dir")
        with self.assertRaises(review_pr.ReviewPrError) as fifo_own_ctx:
            review_pr.verify_claim_ownership(fifo_dir_path, "tok")
        self.assertEqual(fifo_own_ctx.exception.code, "claim_lost")

        # Multi-shape secret scans and redaction remain linear-time on large adversarial strings.
        t0 = time.monotonic()
        for adv_blob in (
            "a." * 30000,
            "+a" * 30000,
            "https://" * 10000,
            "https://@" * 10000,
            "https://u@" + ("]" * 100000),
            '"https://user:p' + ('",' * 50000),
        ):
            if "https://@" in adv_blob or "https://u@" in adv_blob:
                self.assertIn(
                    "Secret or credential pattern detected: url_credentials",
                    review_pr.check_secrets_and_private_paths(adv_blob),
                )
                self.assertIn("[REDACTED]@", review_pr._redact_sensitive_text(adv_blob))
            else:
                self.assertEqual(review_pr.check_secrets_and_private_paths(adv_blob), [])
                self.assertEqual(review_pr._redact_sensitive_text(adv_blob), adv_blob)
        self.assertLess(time.monotonic() - t0, 1.0)

        bad_pf = self.tmp_path / "bad_pf_r8.json"
        for key in ("fresh_direct_rerequest", "direct_requested"):
            bad_pf.write_text(json.dumps({"review_state": {key: "true"}}), encoding="utf-8")
            rc_pf, _, err_pf = self._run_cli(
                ["validate-draft", "--input", str(clean_draft), "--preflight", str(bad_pf)]
            )
            self.assertEqual(rc_pf, 2)
            self.assertEqual(json.loads(err_pf)["error"], "invalid_preflight_shape")

        # 6. Pre-POST PENDING review arriving before POST aborts submit with exit 3 stale_review_state and zero POSTs.
        empty_digest = self._digest_for()
        pending_rev = {
            "id": 8801,
            "user": {"login": "reviewer"},
            "commit_id": head_sha,
            "state": "PENDING",
            "body": "",
        }
        api_302 = self._pr_shared_api("org/repo", 302, head_sha, base_sha, default_sha=def_sha)
        del api_302["GET repos/org/repo/pulls/302/reviews"]
        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "api": {
                    **api_302,
                    "POST repos/org/repo/pulls/302/reviews": {"rc": 0, "stdout": json.dumps({"id": 3029})},
                },
                "api_queues": {
                    "GET repos/org/repo/pulls/302/reviews": [
                        {"rc": 0, "stdout": "[[]]"},
                        {"rc": 0, "stdout": "[[]]"},
                        {"rc": 0, "stdout": json.dumps([[pending_rev]])},
                    ]
                },
            }
        )
        rc_pend, _, err_pend = self._run_cli(
            [
                "submit",
                "--repo", "org/repo",
                "--pr", "302",
                "--viewer", "reviewer",
                "--input", str(clean_draft),
                "--inspected-base-ref", "main",
                "--inspected-base-sha", base_sha,
                "--inspected-head-sha", head_sha,
                "--inspected-default-sha", def_sha,
                "--inspected-comments-digest", empty_digest,
                "--claims-dir", str(claims_dir),
            ]
        )
        self.assertEqual(rc_pend, 3)
        self.assertEqual(json.loads(err_pend)["error"], "stale_review_state")
        self.assertEqual(self._read_state().get("post_payloads", []), [])

        # Bodyless third-party review arriving before POST does not change viewer verdict and triggers stale_comments.
        other_rev = {
            "id": 8802,
            "user": {"login": "other_dev"},
            "commit_id": head_sha,
            "state": "APPROVED",
            "body": "",
        }
        api_303 = self._pr_shared_api("org/repo", 303, head_sha, base_sha, default_sha=def_sha)
        del api_303["GET repos/org/repo/pulls/303/reviews"]
        self._init_gh(
            {
                "auth_logins": ["reviewer"],
                "tokens": {"reviewer": "tok_r"},
                "user_by_token": {"tok_r": "reviewer"},
                "api": {
                    **api_303,
                    "POST repos/org/repo/pulls/303/reviews": {"rc": 0, "stdout": json.dumps({"id": 3039})},
                },
                "api_queues": {
                    "GET repos/org/repo/pulls/303/reviews": [
                        {"rc": 0, "stdout": "[[]]"},
                        {"rc": 0, "stdout": "[[]]"},
                        {"rc": 0, "stdout": json.dumps([[other_rev]])},
                    ]
                },
            }
        )
        rc_other, _, err_other = self._run_cli(
            [
                "submit",
                "--repo", "org/repo",
                "--pr", "303",
                "--viewer", "reviewer",
                "--input", str(clean_draft),
                "--inspected-base-ref", "main",
                "--inspected-base-sha", base_sha,
                "--inspected-head-sha", head_sha,
                "--inspected-default-sha", def_sha,
                "--inspected-comments-digest", empty_digest,
                "--claims-dir", str(claims_dir),
            ]
        )
        self.assertEqual(rc_other, 3)
        self.assertEqual(json.loads(err_other)["error"], "stale_comments")
        self.assertEqual(self._read_state().get("post_payloads", []), [])


if __name__ == "__main__":
    unittest.main()
