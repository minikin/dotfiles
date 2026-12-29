# Claude Code

`install.sh` sets up Claude Code in three places: the global rules in
`~/.claude/CLAUDE.md`, five scripts in `~/.claude/` (`statusline.sh`,
`notify.sh`, `guard-push.sh`, `session-context.sh` and `where.sh`), and a merge of
`claude/settings.fragment.json` into `~/.claude/settings.json`. The rules and
the scripts are links into the repo. The settings are merged, so your own
settings and hooks stay. Why the shell matters for tool versions is explained in
[Agents and PATH](../explanation/agents-and-path.md).

## Global rules

`~/.claude/CLAUDE.md` links to `claude/CLAUDE.md`. It tells every agent to:

- answer, code and write commit messages in English, even when you write or
  dictate in Russian or Ukrainian
- in repos with `.jj/`, use jj for every write and git only for read-only
  commands (`git status`, `git diff`, `git log`, `git blame`)
- always pass `-m`, and never run anything that opens an editor or an
  interactive UI (`jj describe` without `-m`, `jj split` without paths,
  `-i`, `jj resolve`)
- run `jj undo` after a mistake
- never push, move or delete bookmarks unless asked, and stay inside its
  `<repo>-ws/<name>` workspace
- prefer `just` recipes and `mise run` tasks, and not install global toolchains
- use `infra`, `redis-cli`, `kcat`, `grpcurl`, `xh` and `hurl` only against
  local or dev endpoints, with no `FLUSHALL`, `FLUSHDB`, topic deletion or
  `infra reset` unless asked
- keep you as the author, add no `Co-Authored-By:` or other attribution
  trailer, never bypass signing, and stop and report when signing fails
- switch identity only with `sign-as`, and only when asked

Project rules go in the project's own `CLAUDE.md`. Claude Code reads both.

The rules Claude Code shares with Codex and agy are in `agents/AGENTS.md`,
which `claude/CLAUDE.md` imports. See [Agent rules](agent-rules.md).

## Status line

`~/.claude/statusline.sh` prints where the agent works, the jj change, the
model, how full the context window is, and the session cost, separated by
`·`:

```text
my-service/fix-retry · yxnm Add retry to the order consumer · Opus · 42% ctx · $1.23
my-service · kqzv (empty) · Opus · 3% ctx · $0.05
```

The first part comes from `~/.claude/where.sh`. In a jj workspace or a git
worktree it is `<repo>/<workspace>`, bold and in the workspace's colour, the
same colour as the pane's [background tint](../reference/shell-commands.md#tab-title-and-tint).
In the main checkout it is the bare repo name, without colour. Below the
workspace root, the subdirectory follows a colon, as in
`my-service/fix-retry:src/consumer`. Outside a repo it is the directory, such
as `~/notes`.

The change part is the shortest change ID of at least 4 characters, any
bookmarks, `CONFLICT` when the change has conflicts, and the first line of
the description cut to 30 characters. An empty change shows `(empty)`, a
change with no description `(no desc)`. Outside jj it shows `git:<branch>`
instead. Every jj call uses `--ignore-working-copy`, so the refresh never
snapshots the working copy or adds to the op log.

The context part comes from `context_window.used_percentage`. Early in a
session that field is `null`, and the script falls back to
`context_window.total_input_tokens` divided by
`context_window.context_window_size`. Before the first response both are
missing or 0 and the part is left out. The cost is
`cost.total_cost_usd` rounded to cents, Claude Code's estimate at list
price, and is left out while it rounds to `$0.00`. All four values come from
one `jq` call.

Test it from a shell:

```sh
echo '{"workspace":{"current_dir":"'$PWD'"},"model":{"display_name":"test"}}' | ~/.claude/statusline.sh
```

## Permissions

The settings fragment allows the read-only jj commands, so agents do not
prompt for them. Each one is allowed bare and with arguments, for example
`Bash(jj log)` and `Bash(jj log *)`:

```text
jj st, jj status, jj log, jj diff, jj show, jj op log, jj evolog,
jj workspace list, jj bookmark list, jj dft
```

It denies any jj command containing `--tool` or `--config`, with
`Bash(jj *--tool*)` and `Bash(jj *--config*)`, because both can run arbitrary
programs. The patterns match the command text, so `jj dft` passes even
though the alias expands to `--tool difft`.
Everything else, such as `jj commit` or `jj git push`, still asks.

The fragment configures the Bash sandbox but leaves it off. Turn it on with
`/sandbox` in Claude Code, or `"enabled": true` under `sandbox` in
`~/.claude/settings.json`, and `install.sh` keeps that choice. A sandboxed command cannot reach the Tailscale socket, so `remote-check`
reports it as down inside it.
With the sandbox on, `autoAllowBashIfSandboxed` means a command that stays inside it (writes only to the project and the temp
dir, reaches only the listed hosts) runs without a prompt. That is what keeps
parallel agents from stopping on every `just test`. `allowedDomains` lists
GitHub, the npm, JSR, Go, crates, PyPI and Docker registries, `docs.rs`,
`static.rust-lang.org` for rustup's downloads and `*.anthropic.com`.
`*.go.dev` covers `pkg.go.dev`. `allowLocalBinding` lets dev servers listen on localhost.
Nothing is excluded from the sandbox: when `go` or `cargo` needs to write its
cache in `$HOME`, the agent asks to run that one command unsandboxed. Add your own hosts, such as a company Jira, to
`sandbox.network.allowedDomains` in `~/.claude/settings.json`: the repo is
public and lists only generic ones.

When `install.sh` merges the fragment, keys from the fragment win, the
`permissions.allow` and `permissions.deny` lists, each event's list under
`hooks` and `sandbox.network.allowedDomains` are unioned with yours, and every other key is kept. The previous file is saved as
`settings.json.bak-<timestamp>`. After editing the fragment, run
`./install.sh` again.

## Notifications

With several agents in panes, a plain bell does not say which agent wants
you. The fragment runs `~/.claude/notify.sh` on two hook events, and the
notification's title says where the agent works: `<repo>/<workspace>`,
such as `my-service/fix-retry`, the repo name in the main checkout, or the
directory name outside a repo.

| Event          | When it fires                                                                    | Body                                     |
| -------------- | -------------------------------------------------------------------------------- | ---------------------------------------- |
| `Stop`         | Claude finished its turn.                                                        | `done`                                   |
| `Notification` | Matcher `permission_prompt\|elicitation_dialog\|elicitation_url_dialog\|agent_needs_input`: Claude waits for a permission or an answer, after about six seconds with no typing. | The hook's `message`, such as `Claude needs your permission to use Bash`, or `waiting for input` when it has none. |

`idle_prompt` is left out, because the `Stop` notification already said the
agent was done a minute earlier.

Hooks run without a controlling terminal and cannot write to `/dev/tty`. So
`notify.sh` prints `{"terminalSequence": "..."}` and Claude Code writes the
sequence to the terminal itself: an OSC 777 desktop notification, which the
terminal shows, followed by a bell. Claude Code writes the sequence only in
an interactive session that is on screen, never with `-p`.

The fragment also sets `preferredNotifChannel` to `notifications_disabled`,
which turns off Claude Code's built-in notification, titled "Claude Code".
The hooks still fire. Without that you would get two notifications for each
prompt.

Try it from a shell. `JW_NOTIFY=print` prints `title|body` instead of the JSON:

```sh
echo '{"hook_event_name":"Stop","cwd":"'$PWD'"}' | JW_NOTIFY=print ~/.claude/notify.sh
```

## Session context

The fragment runs `~/.claude/session-context.sh` on `SessionStart`, which
fires on startup, resume, `/clear` and after a compaction. It gives the agent
one sentence of context, so it can say where it works and keeps knowing after
a compaction:

```text
This session runs in the jj workspace "fix-retry" of the repo "my-service", rooted at
~/repos/my-service-ws/fix-retry. Other agents can work in sibling workspaces of the same
repo, so keep reads and edits inside this root. Call this location my-service/fix-retry
when you refer to it.
```

The path is absolute in the real output. In a git worktree it says
`git worktree`, in the main checkout `main checkout of the repo`. Outside a
repo it prints nothing.

In a workspace or worktree it also returns `sessionTitle`, `<repo>/<workspace>`,
which names the session like `/rename`. So the tab and `/resume` show
`my-service/fix-retry` even when you start plain `claude` there instead of
`jwc`. Claude Code applies a `sessionTitle` on startup, resume and fork, so
the hook sends it only then. A session that already has a title, from
`claude -n` (which `jwc` uses) or `/rename`, arrives with `session_title`
set, and the hook leaves it alone. Needs Claude Code 2.1.152 or later.

Try it from a shell:

```sh
echo '{"cwd":"'$PWD'"}' | ~/.claude/session-context.sh
```

## Where an agent works

`~/.claude/where.sh [dir]` is the one place that decides where a directory
belongs. It prints five lines: the repo name, the workspace name, the
workspace root, a colour from 1 to 6, and `jj` or `git`. In the main checkout
the workspace name and colour are empty. The repo name is the main
checkout's, also from a workspace. For a jj workspace, the name comes from
`jj workspace list`, not from the directory. For a git worktree, it is the
worktree's directory name. When a git worktree sits inside a jj repo, as
Claude Code's `.claude/worktrees/<name>` does, the deeper root wins and it is
reported as a git worktree. It runs jj with `--ignore-working-copy`. The
status line, both hooks above and the zsh tab title and tint call it, and the
starship prompt reads the `JW_WHERE` that zsh sets from it, so they always
agree. The colour is a hash of `<repo>/<workspace>`, so a workspace keeps its
colour, but two workspaces can share one. `where.sh --colour <repo>/<workspace>...`
prints only the colour of each label, which is how `jwst` and `jws` colour
their names.

## Push guard

The global rules tell agents never to push, and a `PreToolUse` hook on the
`Bash` tool enforces it for agents in workspaces and worktrees. `~/.claude/guard-push.sh`
reads the command and the hook's `cwd`, and by default exits 2 when both hold:

- the command matches `git push` or `jj git push` at its start or after
  whitespace, `;`, `&` or `|`, also with global options between the words,
  as in `git -C dir push`, `git -c key=value push` or `jj -R . git push`
- [`where.sh`](#where-an-agent-works) reports a workspace name for `cwd`:
  a jj workspace, a git worktree, or Claude Code's own
  `.claude/worktrees/<name>`

Exit 2 blocks the call, and Claude sees the message:

```text
blocked: agents in jj workspaces and git worktrees do not push; the user pushes from the main checkout with jpush/jland
```

The main checkout and directories outside a repo may still push, after the usual permission prompt. One narrow exemption also lets a T3 Code thread (`T3CODE_THREAD_ID` set) in a plain git worktree push a single explicit `<src>:<dst>` branch update (`HEAD` or a local branch source) to a configured remote's non-default feature branch. `--force`, `--force-with-lease`, `--force-if-includes`, implicit refspecs, shell expansion syntax, tag/note creation or updates, mirror remotes, configured `push.followTags`, command chaining, redirects, pipes, push options, and jj workspaces stay blocked, and the guard fails closed unless `refs/remotes/<remote>/HEAD` is resolved locally alongside `main`, `master` and `trunk`. When blocked in a T3 worktree, stderr prints a `hint:` line showing the accepted syntax. The guard reads the command text and local refs and config. `echo git push` is blocked too, and a push hidden in a script gets through.

For that case `jw` adds a git `pre-push` hook to the repo (see
[agent pre-push hook](../reference/shell-commands.md#agent-pre-push-hook)). It
rejects a `git push` from a workspace or worktree whenever any agent variable
(`CLAUDECODE`, `CODEX_SANDBOX`, `CODEX_THREAD_ID`, `CODEX_CI`, `OPENCODE`,
`DOTFILES_AGENT_WORKSPACE` or `T3CODE_THREAD_ID`) is set, with the matching
`T3CODE_THREAD_ID` plain-git worktree single fast-forward feature-branch
exemption requiring a configured named remote (not a URL or path), non-mirror
config, and a resolved live (`git ls-remote --symref`) or local
(`refs/remotes/<remote>/HEAD`) default branch. jj 0.46 does not run git hooks,
so a `jj git push` inside a script still gets through. Together they are a
backstop for the global rule, not a sandbox.

### Allow signed task pushes temporarily

On the machine that needs the exception, create
`~/.config/dotfiles/push-exception` by hand. Keep it outside the repo.
Use a regular file you own and set its mode to `600`. The installer and
updates leave it alone. Remove it to revoke access early.

Replace all four example values. Use Unix seconds for an expiry in the
next 31 days. Copy the single URL from `git remote get-url --push --all origin`
and the SHA256 fingerprint from `ssh-keygen -lf` on your public key.

```text
until=1800000000
url=https://example.invalid/demo.git
branch=feat/item-
key=SHA256:REPLACE_WITH_YOUR_SSH_FINGERPRINT
```

In a Git worktree with `feat/item-42` checked out, the example permits
only this command for that branch.

```sh
git push origin refs/heads/feat/item-42:refs/heads/feat/item-42
```

The pre-push hook that `jw` installs is separate and can still block such a push.
Check that your local `origin` tracking refs are current. The guard uses
them to identify new commits without contacting the server. It requires
at least one new commit. Git must report a good signature from the specified
key on every new commit. [File and push rules](../reference/files.md#local-push-exception)
apply only to this Claude hook. A jj workspace stays blocked.

## `JJ_EDITOR=false`

The fragment sets `JJ_EDITOR` to `false` in Claude Code's `env`. A jj
command that would open an editor, such as `jj describe` without `-m`, runs
`false` as the editor and fails at once instead of leaving the agent waiting
on an editor it cannot see.

```text
$ jj describe
Error: Failed to edit description
```

## Start Claude Code from the project directory

Claude Code inherits `PATH` from the shell that starts it, and mise sets
`PATH` per directory. Start it from the project or workspace directory, and
the agent gets that project's tool versions for the whole session:

```sh
cd ~/repos/my-service-ws/fix-retry
claude
```

`jwc` does both steps. When an agent uses the wrong version, quit, `cd` into
the project, check with `mise current` and start `claude` again. A
`mise.toml` that changes mid-session needs a restart too.
