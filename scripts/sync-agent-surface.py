#!/usr/bin/env python3
"""Apply agents/surface.json under $HOME.

File edits are the sync. --rollout also uninstalls rollout_uninstall_plugins,
the plugins whose skills agents/skills now vendors. Run it only after the
per-provider loader check sees the vendored copies (just surface-rollout).
--cli also runs claude plugin uninstall and
claude mcp logout for the account-level connectors. Those connectors are
shared by the Claude account, so the list is only servers unused on every
machine. Google Drive and Claude Docs stay. Account-synced plugins are
forced off in enabledPlugins because the CLI cannot uninstall them.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

SKILL_ROOTS = (
    ".claude/skills",
    ".agents/skills",
    ".codex/skills",
)
SKILL_LOCKS = (
    ".agents/.skill-lock.json",
    ".agents/skills/.aws-cli-skills.lock",
)
JSON_MCP_FILES = (
    ".claude.json",
    ".claude/settings.json",
    ".cursor/mcp.json",
    ".gemini/config/mcp_config.json",
    "Library/Application Support/Claude/claude_desktop_config.json",
)


def repo_root() -> Path:
    return Path(__file__).resolve().parent.parent


def load_surface(path: Path) -> dict:
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise SystemExit(f"{path} is not a JSON object")
    return data


HOST_CLASSES = ("op", "older", "dev")


def saved_conf(home: Path, name: str) -> str | None:
    """The value install.sh saved in ~/.config/dotfiles/config, read as text, never sourced."""
    conf = home / ".config" / "dotfiles" / "config"
    if not conf.is_file():
        return None
    value = None
    for line in conf.read_text(encoding="utf-8").splitlines():
        if line.startswith(f"{name}="):
            value = line.split("=", 1)[1]
    return value


def host_class(home: Path) -> str | None:
    # The environment wins, so install.sh can pass a value it has not saved yet. zshrc does not
    # export the saved one, so `just surface-rollout` reads the config file itself.
    value = os.environ.get("DOTFILES_SURFACE_HOST")
    if value is None:
        value = saved_conf(home, "DOTFILES_SURFACE_HOST")
    # Unset is not op: an existing older Mac or dev VM has no saved class yet, and syncing it as
    # op would delete skills it keeps.
    if not value:
        return None
    # A typo must not fall back to op: op deletes skills the other hosts keep.
    if value not in HOST_CLASSES:
        raise SystemExit(f"DOTFILES_SURFACE_HOST must be one of {', '.join(HOST_CLASSES)}, got: {value}")
    return value


def rl_checkout(home: Path) -> bool:
    if (home / "src" / "m1-game-rl").is_dir() or (home / "m1-game-rl").is_dir():
        return True
    src = home / "src"
    if not src.is_dir():
        return False
    return any(p.is_dir() and p.name == "m1-game-rl" for p in src.iterdir())


def skill_names(surface: dict, host: str, home: Path) -> set[str]:
    spec = surface["delete_skills"]
    names = set(spec["all"])
    names.update(spec.get(host, []))
    if host == "dev" and not rl_checkout(home):
        names.update(spec.get("dev_without_rl", []))
    keep = set(surface["aws_keep_on_op"])
    prefix = surface["aws_prefix"]
    prefixes = tuple(surface["delete_skill_prefixes"])
    for rel in SKILL_ROOTS:
        root = home / rel
        if not root.is_dir():
            continue
        for child in root.iterdir():
            if child.name.startswith(prefix) and (host != "op" or child.name not in keep):
                names.add(child.name)
            if child.name.startswith(prefixes):
                names.add(child.name)
    if host == "op":
        names -= keep
    else:
        names |= keep
    return names


def vendored_skills(repo: Path) -> set[str]:
    root = repo / "agents" / "skills"
    if not root.is_dir():
        return set()
    return {p.name for p in root.iterdir() if p.is_dir()}


def prune_lock(path: Path, names: set[str], dry: bool) -> None:
    # Updaters such as `npx skills update` and the AWS CLI skills installer write into the
    # folder they track. A vendored folder is a link into the repo, so an update would rewrite
    # the vendored copy in place. Dropping the entry stops that: vendored skills change only by
    # re-vendoring.
    if path.is_symlink() or not path.is_file():
        return
    text = path.read_text(encoding="utf-8")
    if not text.strip():
        return
    try:
        data = json.loads(text)
    except json.JSONDecodeError as exc:
        print(f"skip {path}: {exc}", file=sys.stderr)
        return
    if not isinstance(data, dict):
        return
    table = data.get("skills") if isinstance(data.get("skills"), dict) else data
    dropped = sorted(names.intersection(table))
    if not dropped:
        return
    for name in dropped:
        log(dry, "unlock-skill", f"{path} {name}")
        del table[name]
    write_json(path, data, dry)


def prune_skill_locks(home: Path, names: set[str], dry: bool) -> None:
    for rel in SKILL_LOCKS:
        prune_lock(home / rel, names, dry)


def expand(home: Path, raw: str) -> Path:
    if raw == "~" or raw.startswith("~/"):
        return home / raw[2:]
    return Path(raw)


def log(dry: bool, action: str, detail: str) -> None:
    mark = "would" if dry else "did"
    print(f"{mark} {action} {detail}")


def remove_tree(path: Path, dry: bool) -> None:
    if path.is_symlink() or not path.exists():
        return
    log(dry, "delete", str(path))
    if dry:
        return
    if path.is_dir():
        shutil.rmtree(path)
    else:
        path.unlink()


def delete_skills(home: Path, names: set[str], dry: bool) -> None:
    for rel in SKILL_ROOTS:
        root = home / rel
        if not root.is_dir():
            continue
        for name in sorted(names):
            path = root / name
            if path.is_symlink():
                print(f"keep-link {path}")
                continue
            if path.is_dir():
                remove_tree(path, dry)


def plugin_parts(plugin_id: str) -> tuple[str, str] | None:
    name, sep, market = plugin_id.rpartition("@")
    if not sep or not name or not market:
        return None
    return name, market


def delete_plugin_caches(home: Path, plugin_ids: list[str], dry: bool) -> None:
    for plugin_id in plugin_ids:
        parts = plugin_parts(plugin_id)
        if parts is None:
            continue
        name, market = parts
        for base in (
            home / ".claude" / "plugins" / "cache" / market / name,
            home / ".codex" / "plugins" / "cache" / market / name,
        ):
            if base.exists() and not base.is_symlink():
                remove_tree(base, dry)


def load_json(path: Path):
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        print(f"skip {path}: {exc}", file=sys.stderr)
        return None


def write_json(path: Path, data, dry: bool) -> None:
    if dry:
        return
    path.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")


def edit_settings(home: Path, surface: dict, dry: bool) -> None:
    path = home / ".claude" / "settings.json"
    data = load_json(path)
    if not isinstance(data, dict):
        return
    enabled = data.get("enabledPlugins")
    changed = False
    if not isinstance(enabled, dict):
        enabled = {}
    for plugin_id in surface["uninstall_plugins"]:
        if plugin_id.endswith("@synced"):
            # Account-synced plugins cannot be uninstalled locally. A missing
            # key lets the next sync turn them back on, so keep an explicit false.
            if enabled.get(plugin_id) is not False:
                log(dry, "disable-plugin", plugin_id)
                enabled[plugin_id] = False
                changed = True
        elif plugin_id in enabled:
            log(dry, "disable-plugin", plugin_id)
            del enabled[plugin_id]
            changed = True
    for plugin_id in surface["leave_disabled"]:
        if enabled.get(plugin_id) is True:
            log(dry, "leave-disabled", plugin_id)
            enabled[plugin_id] = False
            changed = True
    servers = data.get("mcpServers")
    if isinstance(servers, dict):
        for name in surface["remove_mcp"]:
            if name in servers:
                log(dry, "remove-mcp", f"claude-settings {name}")
                del servers[name]
                changed = True
    if changed:
        data["enabledPlugins"] = enabled
        write_json(path, data, dry)


def edit_installed(home: Path, plugin_ids: list[str], dry: bool) -> None:
    path = home / ".claude" / "plugins" / "installed_plugins.json"
    data = load_json(path)
    if not isinstance(data, dict):
        return
    plugins = data.get("plugins")
    if not isinstance(plugins, dict):
        return
    changed = False
    for plugin_id in plugin_ids:
        if plugin_id in plugins:
            log(dry, "uninstall-record", plugin_id)
            del plugins[plugin_id]
            changed = True
    if changed:
        write_json(path, data, dry)


def edit_mcp_json(home: Path, names: list[str], dry: bool) -> None:
    for rel in JSON_MCP_FILES:
        path = home / rel
        if not path.is_file():
            continue
        data = load_json(path)
        if not isinstance(data, dict):
            continue
        servers = data.get("mcpServers")
        if not isinstance(servers, dict):
            continue
        changed = False
        for name in names:
            if name in servers:
                log(dry, "remove-mcp", f"{rel} {name}")
                del servers[name]
                changed = True
        if changed:
            write_json(path, data, dry)


def rewrite_codex(text: str, plugin_ids: set[str], mcp_names: set[str]) -> str:
    lines = text.splitlines(keepends=True)
    out: list[str] = []
    i = 0
    while i < len(lines):
        stripped = lines[i].strip()
        plugin = re.fullmatch(r'\[plugins\."([^"]+)"\]', stripped)
        if plugin and plugin.group(1) in plugin_ids:
            plugin_id = plugin.group(1)
            i += 1
            while i < len(lines):
                nxt = lines[i].strip()
                if nxt.startswith("[") and not nxt.startswith(f'[plugins."{plugin_id}"'):
                    break
                i += 1
            continue
        mcp = re.match(r"\[mcp_servers\.([^\]\.]+)", stripped)
        if mcp and mcp.group(1) in mcp_names:
            name = mcp.group(1)
            i += 1
            while i < len(lines):
                nxt = lines[i].strip()
                if nxt.startswith("[") and not nxt.startswith(f"[mcp_servers.{name}"):
                    break
                i += 1
            continue
        out.append(lines[i])
        i += 1
    return "".join(out)


def edit_codex(home: Path, surface: dict, dry: bool) -> None:
    path = home / ".codex" / "config.toml"
    if not path.is_file():
        return
    original = path.read_text(encoding="utf-8")
    plugin_ids = set(surface["uninstall_plugins"])
    mcp_names = set(surface["remove_mcp"])
    updated = rewrite_codex(original, plugin_ids, mcp_names)
    if updated == original:
        return
    for plugin_id in sorted(plugin_ids):
        if f'[plugins."{plugin_id}"]' in original:
            log(dry, "remove-codex-plugin", plugin_id)
    for name in sorted(mcp_names):
        if f"[mcp_servers.{name}]" in original or f"[mcp_servers.{name}." in original:
            log(dry, "remove-mcp", f"codex {name}")
    if not dry:
        path.write_text(updated, encoding="utf-8")


def plugin_removals(surface: dict, rollout: bool) -> list[str]:
    ids = list(surface["uninstall_plugins"])
    if rollout:
        ids += surface.get("rollout_uninstall_plugins", [])
    return ids


def run_cli(surface: dict, dry: bool) -> None:
    claude = shutil.which("claude")
    if claude is None:
        print("skip claude CLI: not on PATH", file=sys.stderr)
        return
    if dry:
        for plugin_id in surface["uninstall_plugins"]:
            log(True, "cli-uninstall", plugin_id)
        for name in surface["disconnect_connectors"]:
            log(True, "cli-disconnect", name)
        return
    for plugin_id in surface["uninstall_plugins"]:
        proc = subprocess.run(
            [claude, "plugin", "uninstall", "-y", plugin_id],
            check=False,
            capture_output=True,
            text=True,
            timeout=90,
            stdin=subprocess.DEVNULL,
        )
        detail = (proc.stdout or proc.stderr or "").strip().splitlines()
        tail = detail[-1][:180] if detail else ""
        print(f"cli plugin {plugin_id} exit={proc.returncode} {tail}")
    for name in surface["disconnect_connectors"]:
        proc = subprocess.run(
            [claude, "mcp", "logout", name],
            check=False,
            capture_output=True,
            text=True,
            timeout=60,
            stdin=subprocess.DEVNULL,
        )
        detail = (proc.stdout or proc.stderr or "").strip().splitlines()
        tail = detail[-1][:180] if detail else ""
        print(f"cli connector {name} exit={proc.returncode} {tail}")


def main() -> int:
    parser = argparse.ArgumentParser(description="Sync the agent skill, plugin, and MCP surface.")
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--cli", action="store_true", help="also call claude plugin uninstall and mcp remove")
    parser.add_argument(
        "--rollout",
        action="store_true",
        help="also uninstall rollout_uninstall_plugins; run only after the loader check passes",
    )
    parser.add_argument("--surface", type=Path, default=repo_root() / "agents" / "surface.json")
    args = parser.parse_args()
    home = Path.home()
    surface = load_surface(args.surface)
    surface["uninstall_plugins"] = plugin_removals(surface, args.rollout)
    host = host_class(home)
    print(f"host {host or 'unset'} rl={rl_checkout(home)}")
    if args.cli:
        run_cli(surface, args.dry_run)
    if host is None:
        print("skip skill deletes: set DOTFILES_SURFACE_HOST to op, older or dev (see docs/reference/install-sh.md)")
    else:
        delete_skills(home, skill_names(surface, host, home), args.dry_run)
    edit_settings(home, surface, args.dry_run)
    edit_installed(home, surface["uninstall_plugins"], args.dry_run)
    delete_plugin_caches(home, surface["uninstall_plugins"], args.dry_run)
    edit_mcp_json(home, surface["remove_mcp"], args.dry_run)
    edit_codex(home, surface, args.dry_run)
    prune_skill_locks(home, vendored_skills(repo_root()), args.dry_run)
    for raw in surface["remove_paths"]:
        path = expand(home, raw)
        if path.exists() or path.is_symlink():
            remove_tree(path, args.dry_run)
    kept = ", ".join(surface["keep_enabled"])
    print(f"kept-enabled {kept}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
