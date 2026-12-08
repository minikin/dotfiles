# Cheatsheet

One-page reference for this setup. `<x>` = required, `[x]` = optional. The full detail is in [shell commands](shell-commands.md), [keybindings](keybindings.md), [jj configuration](jj-config.md) and [install.sh](install-sh.md).

## Ghostty

| Key | Action |
|---|---|
| `` Cmd+` `` (global) | Toggle quick terminal (drops from top, works from any app) |
| `Cmd+D` / `Cmd+Shift+D` | New split right / down |
| `Cmd+Alt+H/J/K/L` | Go to split left / down / up / right |
| `Cmd+Shift+Enter` | Zoom current split (toggle) |
| `Cmd+Shift+E` | Equalize splits |
| `Cmd+Shift+S` | Write screen to a file and paste its path, to hand output to an agent |
| Left `Option` | Acts as `Alt`/Meta (needed for `Alt-C` and agent TUIs) |

A command that runs longer than 30s in an unfocused split sends a desktop notification and rings the bell.

## Shell

| Command / key | Action |
|---|---|
| `Ctrl-R` | fzf history search |
| `Ctrl-T` | fzf file picker, inserts path |
| `Alt-C` | fzf directory picker, `cd` into it |
| `cmd **<Tab>` | fzf completion, e.g. `vim **<Tab>`, `cd **<Tab>`, `kill -9 **<Tab>` |
| `z <dir>` / `z foo bar` | Jump to best-matching frecent dir |
| `z -` | Back to previous dir |
| `zi [query]` | Interactive dir picker (fzf) |
| `reload` | Check every config, then restart zsh. Press `cmd+shift+,` for Ghostty |

## Workflows (`zsh/navi.zsh`)

Guide: [Saved workflows](../guides/workflows.md).

| Command / key | Action |
|---|---|
| `Ctrl-G` | Open the navi palette, fill the arguments, insert the command at the prompt (never runs it) |
| `navi-trust` | Load this repo's `.navi/` workflows (repos under `$DOTFILES_PERSONAL_DIR`, the second identity's folder, are trusted already) |
| `navi-untrust` | Stop loading this repo's `.navi/` workflows |

Groups in the palette's first column: `start` (start a feature, fix, ADR or spike agent, continue one, drop a spike), `agents` (review a workspace diff, push and open a pull request), `review` (check out a pull request, watch its CI), `jj` (change pickers, revsets, signature check), `kafka`, `redis`, `infra` (kafka-ui, Jaeger), `k8s`, `go`, `dotfiles`. Type the verb and object, e.g. `tail kafka`, `review agent`, `debug pod`.

## Agent workspaces (`zsh/jj.zsh`)

Workspaces live next to the repo at `<parent>/<repo>-ws/<name>`. Each is also a git worktree. Workflow: [Run parallel agents](../guides/parallel-agents.md).

| Command | Action |
|---|---|
| `jw <name> [rev]` | Create (or reuse) workspace and `cd` in. `rev` defaults to `trunk()`, or `@-` if no remote trunk. `/` in name becomes `-` |
| `jwc <name> [rev] [claude args...]` | `jw`, then start `claude -n <repo>/<name>` in it with the remaining arguments and `JW_NAME=<name>`, e.g. `jwc feat/x --permission-mode plan`, `jwc feat-x --continue`, `jwc fix/x "fix the retry storm"`. A second argument with a space is the task, not a rev |
| `jwx <name> [rev] [codex args...]` | `jwc` for Codex: with `~/.codex/<repo>.config.toml` in place, `jw`, then `env -u OPENAI_API_KEY -u CODEX_API_KEY -u CODEX_HOME codex -p <repo> --add-dir <workspace git dir>`. Without the profile it stops |
| `jreview [--codex] [--model <m>] [name] [focus...]` | A second Claude reviews the workspace's `trunk()..@` read-only (`claude -p`, only reads and `jj diff`/`log`/`show`) and prints problems by severity. fzf pick if no name |
| `jnext` | What to do next: one row per agent workspace that needs you (conflicts, behind trunk, not pushed, no work), then `jwst`. Read-only |
| `jwst` | One row per workspace: latest change, commits behind trunk, pushed, conflicts. Read-only |
| `jsync [name...]` | Fetch, then rebase each workspace onto trunk, snapshotting and updating it around the rebase (fzf multi-pick if no args) |
| `jws` | fzf-switch to a workspace (preview: `trunk()::@` log) |
| `jwl` | List workspaces (`jj workspace list`) |
| `jwrm [name...]` | Remove workspaces (fzf multi-pick if no args). Changes stay in the repo, only ignored files are lost |
| `jland [rev]` | Move the trunk bookmark (`main`) to `rev` (default `work()`) and push it, for repos without pull requests. Refuses an undescribed change |
| `jpush [bookmark]` | Push `work()` as a bookmark (default: workspace name). Creates it on first push, moves it forward after that. Refuses trunk and immutable names, and a change that is `@` in several workspaces when no name is given |
| `JW_NO_SETUP=1 jw <name>` | Skip auto-setup |

Auto-setup of a new workspace copies untracked `.env*` / `mise.local.toml` from the main checkout, then runs `just setup`, else `mise run setup`, else `mise install` + lockfile install (pnpm/bun/yarn/npm, `uv sync`, `poetry install`, `go mod download`, `bundle install`). A failed step warns and never blocks.

## jj daily

| Command | Action |
|---|---|
| `jj` / `jj log` | Log (bare `jj` = `log`) |
| `jj st` | Status of working copy `@` |
| `jj diff --git` | Diff of `@` in git format |
| `jj show [rev]` | Show a change |
| `jj describe -m "msg"` | Set description of `@` |
| `jj commit -m "msg"` | Finish `@`, start a new empty change on top |
| `jj new [rev]` | Start a new change (on `@` or `rev`) |
| `jj squash [paths]` | Move `@` (or paths) into its parent |
| `jj split -m "msg" <paths>` | Split `paths` out of `@` into a first change |
| `jj abandon [rev]` | Drop a change, rebase descendants onto its parent |
| `jj rebase -b @ -o <dest>` | Rebase current branch onto `dest` (`-d` is an alias of `-o`, also `-s`, `-r`) |
| `jj undo` | Revert the last jj operation |
| `jj op log` | Operation history (restore with `jj op restore <id>`) |
| `jj git fetch` | Fetch from remote |
| `jj bookmark set <name> -r <rev>` | Create or move a bookmark |
| `jj git push -b <name>` | Push a bookmark |
| `jj git push --named <name>=<rev>` | Create bookmark and push in one step |

Repo aliases (`jj/config.toml`):

| Alias / revset | Expands to | Use |
|---|---|---|
| `jj stack` | `log -r 'trunk()::@ \| @::'` | Your stack on top of trunk |
| `jj tug` | `bookmark move --from 'closest_bookmark(@)' --to 'work()'` | Move nearest bookmark up to latest work, then `jj git push` |
| `jj dft [args]` | `diff --tool difft` | Structural diff |
| `jj dshow [rev]` | `show --tool difft` | Structural show |
| `jj ks [args]` | `diff --tool ks` | Kaleidoscope GUI diff |
| `work()` | `heads(::@ & mutable() & ~empty())` | Latest non-empty change in your stack |
| `closest_bookmark(to)` | `heads(::to & bookmarks() & mutable())` | Nearest mutable bookmark (never trunk) |

## Review

| Command | Action |
|---|---|
| `jjui` | jj TUI (`?` for keys) |
| `jj dft` / `jj dshow [rev]` | difftastic diff / show |
| `jj ks [args]` | Kaleidoscope GUI diff |
| `git dft [args]` | difftastic for git (`-c diff.external=difft diff`) |

difftastic is opt-in. Agents use plain `jj diff --git`. See [Review and land agent work](../guides/review-and-land.md) and [why difftastic is opt-in](../explanation/design.md#why-difftastic-is-opt-in).

## Signing and identity

| Command | Action |
|---|---|
| `sign-as` / `sign-as status` | Show current jj + git email and key suffix |
| `sign-as personal` | Switch this repo (jj + git) to the second identity from `~/.config/git/personal.gitconfig`, also updates the author of `@`. Refuses when there is no second identity |
| `sign-as work` | Remove the per-repo override, back to the main identity |

The main identity applies everywhere. An optional second identity applies to every repo inside one folder you pick during install (`$DOTFILES_PERSONAL_DIR`, for example `~/src/personal`). On first run, `install.sh` prompts for full name, the email used in every repo and a signing key (SSH public key line or `.pub` path), then asks whether to use a second identity and, on yes, for its folder, email and key. It writes `~/.config/jj/conf.d/identity.toml`. Non-interactive: set `DOTFILES_NAME`, `DOTFILES_EMAIL`, `DOTFILES_SIGNING_KEY`, and for a second identity `DOTFILES_PERSONAL_DIR` and `DOTFILES_PERSONAL_EMAIL` (together, or it exits 2) plus optionally `DOTFILES_PERSONAL_KEY`. With neither a terminal nor those variables, it copies `jj/identity.example.toml` for hand editing (`--dry-run` writes no identity). git gets the same identity and SSH signing if it has none of its own. With a signing key, every commit you author is SSH-signed. See [Identity and signing](../guides/identity-and-signing.md).

## Local infra (`zsh/infra.zsh`)

Guide: [Local infrastructure](../guides/local-infra.md).

| Command | Action |
|---|---|
| `infra up [svc...]` | Start (detached), wait until healthy |
| `infra` / `infra ps` | Status |
| `infra logs -f [svc]` | Follow logs (any other `docker compose` subcommand passes through) |
| `infra down` | Stop, keep data |
| `infra reset` | Stop and DELETE data volumes |
| `infra kafka <script> [args]` | Run a Kafka CLI script inside the broker (`/opt/kafka/bin/`) |

| Service | Endpoint (loopback only) |
|---|---|
| Redis 8 | `redis://localhost:6379` |
| Kafka 4.1 (KRaft) | `localhost:9092` |
| kafka-ui | http://localhost:8088 |
| Jaeger UI | http://localhost:16686 |
| OTLP | `localhost:4317` (gRPC), `localhost:4318` (HTTP) |

```sh
infra kafka kafka-topics.sh --bootstrap-server localhost:9092 --list
infra kafka kafka-topics.sh --bootstrap-server localhost:9092 --create --topic demo
kcat -b localhost:9092 -L                               # metadata: brokers, topics, partitions
kcat -b localhost:9092 -C -t demo -o beginning -e       # consume all, exit at end
kcat -b localhost:9092 -C -t demo -o -10 -e -f '%k %s\n' # last 10 per partition, key + value
echo 'k1:hello' | kcat -b localhost:9092 -P -t demo -K:  # produce with key
redis-cli ping                                          # default host localhost:6379
redis-cli --scan --pattern 'session:*'                  # iterate keys (never KEYS * on big sets)
redis-cli monitor                                       # live command stream
```

## Global tools (via `mise/config.toml`)

| Tool | Typical use |
|---|---|
| `gopls` | Go language server for editors and agents, `gopls check <file.go>` |
| `dlv` | `dlv test ./pkg/x`, `dlv debug ./cmd/app -- <args>` |
| `gotestsum` | `gotestsum --format testname -- ./...`, `gotestsum --watch` |
| `govulncheck` | `govulncheck ./...` |
| `gremlins` | Go mutation testing, `gremlins unleash` |
| `staticcheck` | Go static analysis, `staticcheck ./...` |
| `cargo-*`, `abtop` | Rust inspection, coverage and mutation checks (`cargo audit`, `cargo deny`, `cargo insta`, `cargo llvm-cov`, `cargo mutants`, `cargo semver-checks`, `cargo crap`, `abtop`) |
| `node` (26), `pnpm`, `npm:prettier` | `pnpm install --frozen-lockfile`, `pnpm run <script>`, `prettier --check .` |
| `yq`, `helm`, `gcloud`, `pypi:harbor` | YAML querying, Helm charts, Google Cloud CLI and Harbor benchmarks |
| `mise` | `mise ls`, `mise install`, `mise tasks`, `mise run <task>` |
| `just` | `just --list`, `just <recipe>` |

Go and Rust (`rustup`) come from the Brewfile, and each project's `go.mod` `toolchain` or `rust-toolchain.toml` picks the version. CI-pinned tools belong in the project, not globally. See [Per-project tools](../guides/project-tools.md).

## Kubernetes

| Command | Action |
|---|---|
| `k9s [-n ns] [--context ctx]` | Cluster TUI (`?` for keys, `:pods`, `:deploy`) |
| `kubectx` / `kubectx <ctx>` / `kubectx -` | List / switch / previous context |
| `kubens` / `kubens <ns>` | List / switch namespace |
| `stern <pod-regex> -n <ns> --since 10m` | Tail logs across pods (`-c <container>`, `-o json`) |

## APIs and diagrams

| Command | Action |
|---|---|
| `grpcurl -plaintext localhost:<port> list` | List services (needs reflection) |
| `grpcurl -plaintext -d '{"id":1}' localhost:<port> pkg.Svc/Method` | Call a method |
| `xh :8080/health` | GET `localhost:8080/health` |
| `xh post :8080/items name=x n:=1` | POST JSON (`:=` for non-string) |
| `hurl --test *.hurl` | Run HTTP test files (`--variable k=v`) |
| `d2 --watch in.d2 out.svg` | Render diagram with live preview |

## Remote servers and dev VMs

| Command | Action |
|---|---|
| `rbtop [host...]` | Rex tab with slim `btop` (CPU, mem, disks, battery, GPU) here and on each host (default hosts: `REX_BTOP_HOSTS`). See [shell commands](shell-commands.md#rbtop) |
| `devvm [ssh args...]` / `devvm start\|stop\|status\|login` | Sign into AWS SSO, start the EC2 dev VM if stopped, wait for SSM `Online` and connect. See [Dev VM on AWS](../guides/dev-vm.md) |
| `t3-server-setup [--check] [--pair] [--protect]` | Set up or check Tailscale Serve and T3 Code server (`--port`, `--base-dir`, `--dry-run`, `--no-install`) |
| `t3 theme set <id\|file>` / `clear` / `show` | Switch local T3 Code theme (`ink-meridian-primary`, `env-local-primary`, or file path). See [T3 Code](../guides/t3-code.md) |
| T3 shortcuts (macOS): `Ctrl+Shift+H`, `Ctrl+Shift+R`, `Cmd+Shift+S`, `Cmd+.` | Cycle draft host, run project `check`, settle thread, stop turn in T3 Code. See [Keybindings](keybindings.md#t3-code) |

## Maintaining the dotfiles (from `$DOTFILES_DIR`)

Guide: [Updating the dotfiles](../guides/updating.md).

| Command | Does |
|---|---|
| `./install.sh --dry-run` | Show what would be linked and backed up, change nothing |
| `./install.sh` | Link, merge Claude settings, write identity on first run. Safe to re-run |
| `just check` | Lint, tests, secret scan and commit-message check, the same as CI |
| `just test` / `bats tests/<suite>.bats -f <regex>` | All tests, or the matching tests of one suite |
| `just drift` | `linked`, `elsewhere`, `same (copy)`, `DIFFERS` or `missing` per live file |
| `just doctor` | `just drift`, `agent-preflight` and `brew bundle check` in one run, exit 1 when preflight or brew fails |
| `dotfiles-update [--greedy]` / `just update` | Update Homebrew (Brewfile, then everything outdated), OpenInTerminal on macOS, agy, mise global tools, uv tools, rustup and mas, then print the Codex, Claude and agy versions. The agent casks always get the newest release, `--greedy` adds every other self-updating cask, `--dry-run` prints the commands |
| `just test-bash32` | The drift, statusline, install, hooks, t3-server-setup and gh suites under `/bin/bash` 3.2, as CI runs them |
| `just commits [range]` | Conventional Commits check, default `origin/main..HEAD` |
| `just infra-up` / `just infra-down` | Same as `infra up` / `infra down` |

## Claude Code integration (`claude/`)

Guide: [Claude Code](../guides/claude-code.md).

| Item | Detail |
|---|---|
| Status line | `dir · [workspace] change-id bookmarks CONFLICT description · model` (git branch outside jj). Read-only, never snapshots |
| Allowed without prompt | Read-only jj: `st`, `status`, `log`, `diff`, `show`, `op log`, `evolog`, `workspace list`, `bookmark list`, `dft` |
| Denied | `jj *--tool*`, `jj *--config*` |
| Env | `JJ_EDITOR=false`, so anything that opens an editor fails fast |

> **Agent etiquette**
> - Always pass `-m` (`jj describe -m`, `jj commit -m`, `jj split -m <paths>`). No editors, no `-i`, no `jj resolve`.
> - No git writes in jj repos (`commit`, `add`, `checkout`, `switch`, `rebase`, `stash`, `reset`, `branch`). Read-only git is fine.
> - Don't push or move bookmarks unless asked. Stay in your own workspace.
> - Point `redis-cli`, `kcat`, `grpcurl`, `xh`, `hurl` at local endpoints only, never staging or production.
> - Never run destructive infra commands unasked: `infra reset`, `FLUSHALL`/`FLUSHDB`, topic deletion.
