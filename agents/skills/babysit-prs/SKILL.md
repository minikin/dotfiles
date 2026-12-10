---
name: babysit-prs
description: Fan out isolated-worktree T3 threads to babysit open GitHub pull requests across linked environments, keep branches synced with their bases via recurring schedules, and report without waiting.
disable-model-invocation: true
---

# babysit-prs

Launch one top-level isolated-worktree T3 thread per eligible open GitHub PR, deduplicated across all connected hosts, configure automatic per-project branch syncing, and report without waiting.

## 1. Parse Arguments

Accept PR targets and modifiers in any order. Prefer T3's native `pull_request_list` and `pull_request_read` tools when available, falling back to `gh` when absent.

- **PR targets**:
  - **No targets supplied**: inside a GitHub repository, default to `mine` (all open authored non-draft PRs). Only ask the user which PRs to babysit if outside a GitHub repository or if `mine` returns zero eligible open PRs.
  - Explicit PR numbers (for example `2601 2602 2603`), resolved in the current working repository.
  - Full GitHub PR URLs (`https://github.com/<owner>/<repo>/pull/<num>`), which may span different repositories.
  - `mine`: resolve open authored PRs in the current repository (`pull_request_list(involvement: "authored", state: "open")` or `gh pr list --author @me --state open --json number,url,title,headRefName,headRefOid,baseRefName,isDraft,isCrossRepository,headRepositoryOwner,headRepository,maintainerCanModify`).
- **Modifiers**:
  - `on <host>`: pin all launches to one environment (`local`, `vm`, `linuxvm`, `macbook2`, or any substring matching a linked environment name or id after lowercasing and removing spaces, hyphens, and underscores).
    1. Call `t3_environment_links()` (and `t3_environment_read()` when matching the local host).
    2. Normalize both the requested `<host>` token and each candidate host's name, label, and id by lowercasing and stripping spaces, hyphens, and underscores.
    3. If `<host>` matches `local` or the normalized local host identity, target local. Otherwise match against `links` from `t3_environment_links()` and verify the matched environment is currently answering.
    4. If `<host>` is not found, matches multiple answering hosts ambiguously, or is not answering, stop and report the error. Never fall back silently to another host.
  - `spread` or `auto` (default when `on <host>` is omitted): place each PR on an answering linked environment that has its repository registered, preferring remote worker hosts (such as Linux VM or MacBook 2) over the local laptop and distributing PRs round-robin across eligible online remote hosts. Fall back to local only when no answering remote host has the project registered.
  - `--include-drafts`: include `isDraft: true` PRs when using `mine`. Without this flag, skip drafts from `mine` and note the skipped count. Explicitly named PR numbers or URLs are always included even when draft, tagged `[draft]` after `Babysit PR #<num>:`.
  - `--sync-interval <mins>`: interval in minutes for each project's recurring branch-sync schedule (default `60`, integer `>= 1`, mapped to `everyMs: mins * 60000`).
  - `--no-sync`: skip creating or updating recurring `schedule_task` branch-sync jobs. Workers still sync with their base branch on initial startup and on wake turns.
  - `--dry-run`: resolve PRs, discover projects, check cross-host duplicates, and print the planned launch table with tentative `babysit/pr-<num>` worker branches and planned recurring sync actions without prompting, calling `t3_thread_launch`, or calling `schedule_task`.
  - Optional model hint (`with codex`, `with claude`, `--model <name>`): call `orchestrator_capabilities(environmentId, search?)` on each target host, confirm the provider and model have `canRunChildTask: true` and no disabling constraints, and map `driverKind` to `modelSelection.provider`, `providerInstanceId` to `modelSelection.instanceId`, and chosen model `id` to `modelSelection.model`. If omitted, leave `modelSelection` unset so threads use defaults.

## 2. Discover Projects, Metadata, and Intra-Batch Deduplication

Perform all resolution before assigning hosts:

1. **Resolve canonical PR metadata**:
   - For each explicit PR number or URL, read `number`, `url`, `title`, `state`, `isDraft`, `headRefName`, `headRefOid`, `baseRefName`, `isCrossRepository`, `headRepositoryOwner`, `headRepository`, `maintainerCanModify`, plus `behindBy` and `mergeability` when available.
   - Derive the canonical PR key strictly from the lowercased `url` returned by `gh` or `pull_request_read` (`github.com/<owner>/<repo>#<number>`) and deduplicate repeated inputs within the batch (such as `#2601` and its URL) so each PR appears at most once.
   - Fetch each referenced upstream repository's default branch once via `gh repo view <owner>/<repo> --json defaultBranchRef`.
   - For fork PRs (`isCrossRepository: true`), also fetch the fork repository's default branch once via `gh repo view <headRepositoryOwner.login>/<headRepository.name> --json defaultBranchRef`.
   - Skip and record with reason:
     - `CLOSED` or `MERGED` PRs.
     - Same-repo PRs whose `headRefName` equals the upstream repo's `defaultBranchRef.name`, `main`, `master`, or `trunk`.
     - Fork PRs whose `headRefName` equals the fork repo's `defaultBranchRef.name`, `main`, `master`, or `trunk`, or where `maintainerCanModify` is `false`.
2. **Discover registered T3 projects across all answering hosts**:
   - Call `t3_environment_links()` and set `dedupComplete = true`. If `t3_environment_links()` fails or any linked environment is not currently answering, set `dedupComplete = false`.
   - On local and every answering linked environment, page `t3_project_list(environmentId, cursor?)` until `nextCursor` is null (omit `environmentId` on local). If any `t3_project_list` call fails, set `dedupComplete = false`.
   - Match each PR's `owner/repo` strictly against non-null `repositoryIdentity.canonicalKey` (`github.com/<owner>/<repo>`) or `repositoryIdentity.displayName` (`<owner>/<repo>`). Skip projects where `repositoryIdentity` is null rather than guessing by `title`.
   - Mark PRs whose repository is not registered on any eligible host (or on the pinned `on <host>`) as `skipped` (missing project) rather than using `scratch` or the wrong checkout.

## 3. Global Cross-Host Watcher Deduplication

Deduplicate across ALL answering hosts and ALL projects BEFORE assigning hosts so an active watcher in any host or `scratch` project prevents launching a competing thread:

1. On local AND every answering linked environment from `t3_environment_links()`, page `t3_thread_list(environmentId, allProjects: true, settled: false, includeSubagents: false)` until `nextCursor` is null (omit `environmentId` on local). Ignore subagent threads (`parentThreadId != null`).
2. If any `t3_thread_list`, `t3_thread_read`, or `list_thread_pull_requests` call fails on local or on an answering host (even if that host answered earlier), set `dedupComplete = false`.
3. On each unsettled top-level thread, match against the canonical PR:
   - Check `pullRequests[]` by exact lowercased `url` (stripped of any trailing `/`) and match ONLY when `watching == true` (never treat `watching: false` as already watched).
   - If `pullRequests` is absent while `pullRequestCount > 0`, page `list_thread_pull_requests(environmentId, threadId)` and check for a matching `watching == true` PR.
   - If the thread's `projectId` equals the PR repository's `projectId` on that host and its `title` starts with `Babysit PR #<num>:` (followed by space or end of string), inspect its `status` and `pullRequests[]` (using `t3_thread_read(environmentId, threadId, limit: 1)` if needed) and treat it as `already watched` whenever `status` is `starting`, `running`, `waiting`, or `queued`, or any PR entry has `watching == true`.
4. Record matched PRs as `already watched` with the existing thread's verbatim `link`, and exclude them from launching.
5. If `dedupComplete` is `false`, any remaining unlaunched PR cannot be proven unwatched on the failed or offline host: mark those PRs `unverified` in `--dry-run`, or handle them in step 4's single pre-launch prompt.

## 4. Safety Caps and Host Assignment

1. Assign remaining launchable PRs to eligible hosts according to `on <host>` or `spread` / `auto` round-robin across online remote worker hosts before local fallback.
2. Evaluate limits:
   - **Hard cap**: strictly at most 20 launches per invocation. This cap is absolute and cannot be confirmed past. If more than 20 eligible PRs remain, stop before launching and ask the user to narrow the batch to 20 or fewer PRs.
   - **Contention warning**: warn if more than 6 launches target local or more than 10 target any single remote host.
3. Under `--dry-run`: never prompt for approvals. Report any hard-cap (> 20), contention, or `unverified` (`dedupComplete == false`) warnings below the table and jump to step 7.
4. For a real launch, enforce the absolute hard cap of 20 first. Then, if either contention or `dedupComplete == false` (`unverified`) applies, present ONE consolidated confirmation prompt before launching any threads.

## 5. Prepare Worker Branches and Launch in Parallel

Always use `t3_thread_launch`. Never use `create_threads` (shares current checkout) and never use `delegate_task` (delegated children must not call `watch_pull_request`).

### Determine Unique Worker Branch

Avoid checking out `headRefName` directly (it collides with checked-out worktrees or stale local branches with `worktreePath: null`). Always use a dedicated `babysit/pr-<num>` worker branch:

1. Query existing local branches matching `babysit/pr-<num>` on the target host:
   - If step 3 saw an existing `threadId` in that project on the target host (or call `t3_thread_list(environmentId, projectId, limit: 1)`), call `t3_worktree_list(environmentId, threadId, refKind: "local", query: "babysit/pr-<num>")` (paging via `cursor` if needed). Pick the first unused branch name: `babysit/pr-<num>`, `babysit/pr-<num>-2`, `babysit/pr-<num>-3`, and so on.
   - On local when no thread exists yet, check `git -C <workspaceRoot> branch --list "babysit/pr-<num>*"` to pick the first unused suffix.
   - On a remote host with no existing thread in that project yet, `t3_worktree_list` has no `threadId` to query, so append a short unique suffix (`babysit/pr-<num>-<batchNonce>`).

### Choose `workspaceStrategy` and Launch

For each PR, determine `upstreamRemote` (default `origin`, or verify locally with `git -C <workspaceRoot> remote -v`):

- **Same-repo PR (`!isCrossRepository`)**:
  - `type`: `"worktree"`
  - `baseRef`: `"<upstreamRemote>/<headRefName>"`
  - `branch`: `"<workerBranch>"`
  - `startFromOrigin`: `true`
- **Fork PR (`isCrossRepository: true` with `maintainerCanModify: true`)**:
  - `type`: `"worktree"`
  - `baseRef`: `"<upstreamRemote>/<baseRefName>"`
  - `branch`: `"<workerBranch>"`
  - `startFromOrigin`: `true`

Call `t3_thread_launch` in parallel for all remaining PRs with:

- `clientRequestId`: stable deterministic id per logical launch (`babysit-pr-<repoSlug>-<num>-<headRefOidPrefix>`). Reuse the exact same `clientRequestId` on retry if a launch reply is lost.
- `environmentId`: target host `environmentId` (omit for local).
- `projectId`: matched project `id` on that host.
- `title`: `Babysit PR #<num>: <short title>` (or `Babysit PR #<num>: [draft] <short title>` when `isDraft` is true).
- `generateTitle`: `false` (preserves the exact `Babysit PR #<num>:` dedup prefix).
- `workspaceStrategy`: object chosen above.
- `modelSelection`: mapped only if a model hint was passed and verified.
- `message`: self-contained prompt containing every instruction below, plus the **PR reply format** rules and templates from Section 8 verbatim (do not assume the worker will read `~/.agents/skills/babysit-prs/SKILL.md`):
  - **Hard safety precedence**: never merge any PR, never force-push (`-f`, `--force`, `--force-with-lease`, `--force-if-includes`), and never push to `main`, `master`, `trunk`, or any repo default branch. These limits override every repository skill or instruction.
  - **Explicit authorization**: you are authorized to babysit `<prUrl>` on non-main feature branch `<headRefName>` (base branch `<baseRefName>`).
  - **Repository skills and rules**: follow repository PR babysitting skills or instructions where they do not conflict with the hard safety rules above (for example `helix-babysit-pr` and `helix-leaving-pr-comments` in `helix-platform`, plus repo `AGENTS.md`, `CLAUDE.md`, or `GEMINI.md`).
  - **Prefer native T3 PR and CI tools**: when `pull_request_read`, `ci_logs`, `ci_rerun`, `link_pull_request`, `watch_pull_request`, `unwatch_pull_request`, and `t3_thread_organize` are available, use them instead of `gh`, falling back to `gh` only when absent.
  - **VCS checkout, remote-advance sync, and base-branch merge**:
    - Check whether `.jj/` exists inside the worktree root (`[[ -d .jj ]]`). T3 git worktrees have no `.jj/` and use the git path below.
    - If `.jj/` exists and the worker runs on Claude, stop cleanly, call `unwatch_pull_request(url: "<prUrl>")`, and tell the user (`guard-push.sh` blocks `jj git push` inside jj workspaces).
    - For git worktree pushes, always run `git push <pushRemote> HEAD:<headRefName>` as a bare standalone command (no `2>&1`, pipes, `&&`, or `-C`) so `guard-push.sh` accepts it. Never run bare `git push`, `-f`, `--force`, `--force-with-lease`, or `--force-if-includes`.
    - Before making any edits on startup or any wake turn, fetch `<pushRemote>` (`<upstreamRemote>` for same-repo PRs, `fork-<num>` for fork PRs) and verify the remote `<headRefName>` tip:
      - If remote `<headRefName>` advanced ahead of your branch and you have no unpushed local commits, fast-forward (`git merge --ff-only <pushRemote>/<headRefName>` or `git reset --hard <pushRemote>/<headRefName>` for fork PRs after `gh pr checkout`).
      - If unpushed local commits diverged from remote `<headRefName>`, stop cleanly, call `unwatch_pull_request(url: "<prUrl>")`, and notify the user instead of force-pushing or dropping work.
    - **Same-repo PR**:
      - Verify `<upstreamRemote>` matches `<owner>/<repo>` (`origin` by default).
      - Git worktree (no `.jj/`): fetch and verify `HEAD` matches or descends from `<headRefOid>`. Check `behindBy` and `mergeability` against `<baseRefName>`. If `behindBy > 0` or `mergeability == "conflicting"`: defer clean merges while CI checks are still pending unless explicitly asked to sync now, otherwise merge `<upstreamRemote>/<baseRefName>` (`git merge <upstreamRemote>/<baseRefName> --no-edit`) with commit signing enabled (never `--no-gpg-sign` or `-c commit.gpgsign=false`), resolve any conflicts cleanly without overwriting others' work, run affected repository gates, and push fast-forward with bare `git push <upstreamRemote> HEAD:<headRefName>`.
      - `.jj/` workspace: run `jj git fetch --remote <upstreamRemote>`, run `jj bookmark track <headRefName>@<upstreamRemote>`, run `jj new <headRefOid>` if behind, sync `<baseRefName>@<upstreamRemote>` with a signed merge if `behindBy > 0`, commit with `jj commit -m "<msg>"`, re-fetch (`jj git fetch --remote <upstreamRemote>`), verify `jj log -r '<headRefName>@<upstreamRemote> & ::@-' --no-graph -T 'commit_id'` is non-empty (if empty, stop, unwatch, and notify the user that the PR advanced remotely), then run `jj bookmark set <headRefName> -r @-` and `jj git push --remote <upstreamRemote> --bookmark <headRefName>`.
    - **Fork PR**:
      - Never push to upstream `<upstreamRemote>` or to fork default branch `<forkDefaultBranch>` / `main` / `master` / `trunk`.
      - Git worktree (no `.jj/`): run `gh pr checkout <num> --branch <workerBranch> --force`, configure named fork remote `fork-<num>` pointing to `<headRepositoryOwner.login>/<headRepository.name>` (`git remote add fork-<num> <forkUrl>` or `git remote set-url fork-<num> <forkUrl>` matching upstream URL protocol), run `git fetch fork-<num> <headRefName>`, verify `git rev-parse HEAD` matches `<headRefOid>` or descends from `fork-<num>/<headRefName>`, merge `<upstreamRemote>/<baseRefName>` if behind/conflicting and checks are not pending cleanly, and push ONLY fast-forward updates with bare `git push fork-<num> HEAD:<headRefName>`.
      - `.jj/` workspace: ensure `<forkRemote>` points to `<headRepositoryOwner.login>/<headRepository.name>`, run `jj git fetch --remote <forkRemote>`, run `jj bookmark track <headRefName>@<forkRemote>`, run `jj new <headRefOid>`, merge `<baseRefName>@<upstreamRemote>` if behind, commit with `jj commit -m "<msg>"`, re-fetch (`jj git fetch --remote <forkRemote>`), verify `jj log -r '<headRefName>@<forkRemote> & ::@-' --no-graph -T 'commit_id'` is non-empty (if empty, stop, unwatch, and notify the user), then run `jj bookmark set <headRefName> -r @-` and `jj git push --remote <forkRemote> --bookmark <headRefName>` (never push Git `HEAD`).
    - **GitHub `workflow` OAuth scope fallback**:
      - If `git push` is rejected specifically because the HTTPS OAuth token lacks `workflow` scope:
        - When `mergeability == "mergeable"` (zero conflicts), there are no unpushed local code-fix commits (a clean base-branch update only), and the PR is same-repo (or fork with `maintainerCanModify: true`), run `gh pr update-branch <num>`, then `git fetch <pushRemote> && git reset --hard <pushRemote>/<headRefName>` in the worker checkout.
        - Otherwise (conflicts exist, or a local fix touched `.github/workflows/*`), keep the signed local commit, stop cleanly, call `unwatch_pull_request(url: "<prUrl>")`, and tell the user the exact `git -C <worktreePath> push <pushRemote> <localSha>:<headRefName>` command and `gh auth refresh -s workflow`.
  - **Call `link_pull_request(url: "<prUrl>")`**.
  - **Inspect CI, reviews, and top-level comments before waiting**:
    - Check all failing/pending checks (`pull_request_read` + `ci_logs`, or `gh run view --log-failed`), all unresolved inline review threads, AND all recent top-level PR comments and review summaries (both human and bot).
    - Distinguish clear infrastructure or test-harness teardown flakes from real regressions. For clear flakes unrelated to the PR diff, rerun via `ci_rerun` (or `gh run rerun --failed`), capped at **at most 2 reruns per failing job on the same head SHA**. After 2 reruns on the same SHA, investigate as a real defect or escalate to the user.
    - Validate review findings against source code, fix real defects within scope, run repository gates, create signed commits (never `--no-gpg-sign` or `-c commit.gpgsign=false`), and push non-force fast-forward updates to `<headRefName>`.
    - **Protect human approvals**: if a PR already has a human `APPROVED` review and a new non-blocking or optional suggestion arrives (without requesting changes, failing CI, or uncovering a real bug), do NOT push commits that could dismiss that approval. Stop, call `unwatch_pull_request(url: "<prUrl>")`, and ask the user whether to implement the suggestion now or leave the PR ready to merge.
    - Follow Section 8's **PR reply format** for all PR replies, verify the reply URL posted before calling `resolveReviewThread`, resolve fixes and evidence-based rejections, and leave `Needs a decision.` threads open while notifying the user in the T3 thread.
  - **Watch lifecycle and merge/close cleanup**:
    - Once existing items are clean or waiting on CI/reviewers, call `watch_pull_request(url: "<prUrl>", until: "merged")` and end the turn. Never poll, sleep-loop, or run `gh --watch`.
    - When woken because the PR merged or closed, verify the final state (`MERGED` SHA or `CLOSED`), post a concise final summary (landed fixes and final check state), and call `t3_thread_organize(action: "settle")` if the thread is not yet settled.
    - Stop cleanly, call `unwatch_pull_request(url: "<prUrl>")`, and notify the user if commit signing requires interactive approval, if remote `<headRefName>` diverged, if a hook blocks pushing, if `workflow` scope blocks a conflicting or local workflow commit, if an approved PR gets optional feedback, or if a scope or product decision is needed.

After `t3_thread_launch` returns for each launched thread, call `t3_thread_read(environmentId, threadId, limit: 1)` once per launched thread to confirm initialization and obtain its canonical `link` without blocking on `t3_thread_wait`.

## 6. Configure Recurring Per-Project Branch Sync (`schedule_task`)

Unless `--no-sync` or `--dry-run` is set, ensure an automatic recurring branch-sync job is active for each distinct `(environmentId, projectId)` that has launched or already-watched open PRs:

1. Compute interval settings from `--sync-interval <mins>` (default `60` minutes):
   - `everyMs = mins * 60000`
   - `title`: `"Hourly PR branch sync"` when `mins == 60`, otherwise `"PR branch sync (every <mins>m)"`
2. Call `list_scheduled_tasks(environmentId, projectId)` on the target host and check for an existing task titled `Hourly PR branch sync` or starting with `PR branch sync`.
3. Call `schedule_task` (passing `scheduledTaskId` if updating an existing task and **omitting** `bindToCurrentThread` on updates so an existing bound coordinator thread stays intact, or creating a new one with `clientRequestId: "babysit-sync-<repoSlug>"`, `projectId`, `bindToCurrentThread: true` only when running on local host inside that same project else `false`, `freshSession: true`, `enabled: true`, `schedule: { type: "interval", everyMs }`).
   - If creating an unbound schedule on a remote host targets a project whose `defaultModelSelection` is `null` (or `schedule_task` fails with `has no default model, so this caller cannot pick one for it`), do not fail silently. Reuse an existing top-level `Babysit GitHub Pull Requests` thread in that project (unsettling it if settled) via `t3_thread_send(freshContext: true)`, or if none exists launch one coordinator thread via `t3_thread_launch(environmentId, projectId, title: "Babysit GitHub Pull Requests", generateTitle: false)` without worktree isolation (inheriting host defaults or passing `modelSelection`), instructing it solely to check `list_scheduled_tasks` and call `schedule_task(bindToCurrentThread: true, freshSession: true, enabled: true, ...)` without running the task immediately.
   - Do NOT call `run_scheduled_task_now` here (workers just launched or are already syncing).
4. Give the scheduled task this self-contained prompt:
   - Specify `<owner>/<repo>` and instruct the scheduled run to keep open authored PRs in sync with their live `baseRefName` (`main`, `dev`, or stacked parent PR branch) and actively watched.
   - **Hard safety rules** (override everything else): never merge any PR, never force-push (`-f`, `--force`, `--force-with-lease`, `--force-if-includes`), and never push to `main`, `master`, `trunk`, or any repo default branch.
   - **Step 1 (Discover PRs and threads)**: list open authored PRs (`pull_request_list(involvement: "authored", state: "open")` or `gh pr list --author @me --state open ...`) and unsettled top-level threads (`t3_thread_list(allProjects: true, settled: false, includeSubagents: false)`). Skip draft PRs unless already watched. Omit merged and closed PRs from reports.
   - **Step 2 (Auto-pause when empty)**: if zero open non-draft (or watched draft) authored PRs remain, look up this scheduled task via `list_scheduled_tasks` and pause it with `schedule_task(scheduledTaskId, enabled: false)`, report `"No open authored PRs remain. Paused recurring PR branch sync."`, and stop.
   - **Step 3 (Read readiness per PR)**: call `pull_request_read(number, include: ["threads"])` (or `gh pr view`) for each open PR to inspect `baseRefName`, `headRefName`, `behindBy`, `mergeability`, `checks`, and `unresolvedThreads`.
   - **Step 4 (Order stacks and throttle concurrency)**: identify stacked PRs whose `baseRefName` matches another open PR's `headRefName`. Process base PRs before stacked children (skip dispatching a stacked child on this tick while its parent PR has `behindBy > 0`, `mergeability == "conflicting"`, or a `running` babysit thread). Dispatch at most **3 concurrent sync runs per tick per host**.
   - **Step 5 (Sync behind or conflicting PRs)**: for each eligible PR with `behindBy > 0` or `mergeability == "conflicting"`:
     - If `mergeability == "mergeable"` and CI checks are currently pending, wait for the next tick so in-flight CI is not cancelled unnecessarily.
     - If no `Babysit PR #<num>:` thread exists for an open PR, **report it as unwatched without auto-launching** (the user runs `$babysit-prs` to start babysitting).
     - If the PR's babysit thread is `running`, has `pendingRequestCount > 0`, or reported an unresolved user blocker in its latest message (signing needed, `workflow` scope needed for conflicts/workflow edits, scope decision, or approved-PR suggestion), leave it alone and report the blocker.
     - Otherwise send `t3_thread_send(mode: "auto")` to that babysit thread instructing it to: `git fetch <upstreamRemote>`, fast-forward to `<pushRemote>/<headRefName>` if needed, merge `<upstreamRemote>/<baseRefName> --no-edit` with commit signing enabled, resolve conflicts cleanly and run affected gates, push fast-forward with bare `git push <pushRemote> HEAD:<headRefName>` (falling back to `gh pr update-branch <num>` + reset only on conflict-free missing-`workflow`-scope rejections for pure base merges), and keep `watch_pull_request(url, until: "merged")` active before ending its turn.
   - **Step 6 (Self-heal dropped watches)**: for any open PR whose babysit thread is idle/waiting with `watching == false`, `pendingRequestCount == 0`, and no unresolved user blocker, call `watch_pull_request(threadId, url, until: "merged")`.
   - **Step 7 (Report open PRs only)**: omit merged and closed PRs completely, report any newly noticed unwatched PRs or blocked threads clearly, and use verbatim thread `link`s in a concise status table.

## 7. Report Without Blocking

Never call `t3_thread_wait`. Print a concise Markdown summary table using each verbatim thread `link` (or tentative `babysit/pr-<num>` under `--dry-run`), noting any skipped, `already watched`, or `unverified` PRs, followed by the configured or planned recurring sync schedule per project (title, interval, and next run time, or `--no-sync`).

| PR | Title | Target Host | Worker Branch | Status | Thread |
|---|---|---|---|---|---|
| [#2601](https://github.com/org/repo/pull/2601) | Fix bug | vm | babysit/pr-2601 | launched | [Babysit PR #2601: Fix bug](t3-thread://...) |

On later `status` follow-up checks in a coordinator thread, omit merged and closed PRs from the summary table unless the user explicitly asks about them.

## 8. PR reply format

A repository comment skill (for example `helix-leaving-pr-comments`) wins wherever it specifies something. These rules fill the gaps.

- Banner first, then a blank line:
  `> [!NOTE]`
  `> 🤖 **<model> responding on behalf of <login>**`
  Take `<model>` from the harness's own statement of the running model and `<login>` from `gh api user --jq .login`. If the model cannot be verified, name the harness instead. Never guess either one.
- Line 1 is the verdict, with the first words bold: `**Fixed** in <sha>.`, `**Not changing.**` or `**Needs a decision.**`
- Write commit SHAs bare (12 characters, no backticks) so GitHub links them. Push before replying. On fork PRs link explicitly: `[<sha7>](<prUrl>/commits/<fullSha>)`.
- Then one to three sentences: what changed and why, or why not. Do not restate the reviewer's finding. No greeting, thanks, apology, or closing offer.
- Inline code only for single identifiers, flags, and filenames. Anything with spaces or operators goes in a fenced block with a language tag, copied from the diff. One block at most.
- Use the basename for the file under review. Give a full path only when the basename is ambiguous.
- Last line of a fix: `Verified: <commands or checks actually run, with counts>.` List only what ran in this session. If nothing ran, say `Not verified locally: <reason>.`
- A rejection needs evidence the reviewer can check without trusting you: a permalink on its own line (`blob/<fullSha>/<path>#L<a>-L<b>`), a command with its output, or a spec reference.
- A deferral needs a link to an existing issue or PR. Never promise follow-up work without one.
- Stay under about 80 words outside the code block. No headings, no tables, bullets only for three or more separate changes.
- One reply per thread. Edit it instead of posting a second one. When one commit closes several threads, each reply gets the verdict line plus one sentence specific to that thread.
- Resolve after a fix or an evidence-based rejection, once the reply URL is confirmed. Leave `Needs a decision.` threads open and notify the user in the T3 thread. An `@`-mention of the user's own account notifies nobody.

Fixed:

````markdown
**Fixed** in <sha>.

<What changed and why, 1 to 3 sentences.>

Verified: <checks run, with counts>.
````

Rejected with evidence:

````markdown
**Not changing.** <Reason in one sentence.>

<Permalink on its own line, or command and output in a fenced block.>

<Optional: the condition that would make this a real defect.>
````

Blocked:

````markdown
**Needs a decision.** <What is undecided, in one sentence.>

- A: <option and its consequence>
- B: <option and its consequence>

Leaning <A or B> because <reason>. Leaving this thread open until <login> decides.
````
