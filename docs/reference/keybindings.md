# Keybindings

## Shell

`zshrc` loads fzf's zsh integration, the cached output of `fzf --zsh`, and sets
`FZF_DEFAULT_OPTS="--height 40% --layout reverse --border"`.

| Key            | Action                                                                 |
| -------------- | ---------------------------------------------------------------------- |
| `Ctrl-R`       | Search shell history with fzf and put the pick on the command line.    |
| `Ctrl-T`       | Pick files or directories with fzf and insert their paths at the cursor. |
| `Alt-C`        | Pick a directory with fzf and `cd` into it. Needs a terminal that sends Alt on Option. |
| `**<Tab>`      | fzf completion for the word before it: `vim **<Tab>` picks files, `cd **<Tab>` directories, `kill -9 **<Tab>` processes, `ssh **<Tab>` hosts. |
| `Ctrl-G`       | Open the navi palette of saved workflows, fill the arguments and insert the command at the prompt without running it. Loaded by `zsh/navi.zsh`. See [saved workflows](../guides/workflows.md). |

`Ctrl-G` reaches zsh only at the prompt: in a pane where Claude Code runs,
keys go to Claude Code, not zsh.

`zsh-autosuggestions` shows a grey suggestion from history as you type. The
`→` key (or `End`) accepts it.

## T3 Code

`install.sh` merges `t3/keybindings.fragment.json` into
`~/.t3/userdata/keybindings.json`, replacing existing entries for the same
commands. On desktop hosts it creates the file if needed. T3 loads its built-in
bindings alongside the custom entries (`mod` is `Cmd` on macOS and `Ctrl` on
Linux and Windows).

| Key | Command | When | Action |
| --- | --- | --- | --- |
| `ctrl+shift+h` | `composer.cycleHost` | `!terminalFocus && isMac` | Cycle through linked hosts in an unsent draft on macOS. |
| `ctrl+alt+h` | `composer.cycleHost` | `!terminalFocus && !isMac` | Cycle through linked hosts in an unsent draft on Linux and Windows. |
| `mod+.` | `thread.stop` | `!terminalFocus` | Stop the running turn on the active thread. |
| `ctrl+shift+b` | `rightPanel.toggleMaximized` | `!terminalFocus && isMac` | Maximize or restore the right-hand panel on macOS. |
| `ctrl+alt+shift+b` | `rightPanel.toggleMaximized` | `!terminalFocus && !isMac` | Maximize or restore the right-hand panel on Linux and Windows. |
| `mod+alt+arrowup` | `composer.increaseEffort` | `!terminalFocus` | Increase reasoning effort in the composer. |
| `mod+alt+arrowdown` | `composer.decreaseEffort` | `!terminalFocus` | Decrease reasoning effort in the composer. |
| `ctrl+shift+r` | `script.check.run` | `!terminalFocus && isMac` | Run the active project's `check` toolbar script on macOS. |
| `ctrl+alt+r` | `script.check.run` | `!terminalFocus && !isMac` | Run the active project's `check` toolbar script on Linux and Windows. |
| `mod+alt+r` | `thread.regenerateTitle` | `!terminalFocus && isMac` | Regenerate the current thread's title on macOS. |
| `ctrl+alt+g` | `thread.regenerateTitle` | `!terminalFocus && !isMac` | Regenerate the current thread's title on Linux and Windows. |

Companion built-in T3 Code bindings used alongside the custom set:

| Key | Command | Action |
| --- | --- | --- |
| `mod+shift+h` | `composer.host` | Open the composer host picker. |
| `mod+shift+m`, then `mod+1..9` | `modelPicker.toggle`, `modelPicker.jump.1..9` | Open the model picker and jump to the numbered rows in the open section. |
| `mod+shift+s` | `thread.settle` | Settle the current thread. |
| `mod+alt+a` | `theme.select` | Switch theme in the app. |
| `mod+shift+d` | `composer.dictation` | Toggle voice dictation in the composer. |
| `mod+enter` | `composer.sendBackground`, `composer.sendAlternate` | Start draft thread in background or send alternate follow-up. |

## Inside tools

| Tool    | Key  | Action                       |
| ------- | ---- | ---------------------------- |
| `jjui`  | `?`  | List every key.              |
| `k9s`   | `?`  | List every key.              |
| fzf     | `Tab` | Mark an entry in a multi-pick such as `jwrm`. |

See the [cheatsheet](cheatsheet.md) for the commands these keys sit next to.
