#!/usr/bin/env python3
"""Run a repository's own gates and path rules on the commits of this branch.

Usage: check.py [--base REV] [--design FILE] [--json FILE]   the whole check, on a clean tree
       check.py --only GATE [--base REV]                     one gate while you work, never a pass

Exit: 0 passed, 1 failed, 2 no answer, 3 passed but a guarded file changed and the owner must look.
Rules come from .agents/shipwright.json at the base commit, so a change cannot loosen its own rules.
"""
import argparse
import hashlib
import json
import os
import re
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path

CONFIG = ".agents/shipwright.json"
LISTS = ("append_only", "never_edit", "guarded")
KEYS = {"version", "target", "gates", "forbidden", "messages", *LISTS}


class NoAnswer(Exception):
    pass


def git(*args, ok=(0,)):
    done = subprocess.run(["git", "--no-pager", *args], capture_output=True)
    if done.returncode not in ok:
        raise NoAnswer(f"git {args[0]}: {done.stderr.decode(errors='replace').strip()}")
    return done.stdout.decode(errors="replace")


def resolve(rev):
    name = git("rev-parse", "--verify", "--quiet", "--end-of-options", f"{rev}^{{commit}}", ok=(0, 1, 128)).strip()
    if not name:
        raise NoAnswer(f"cannot resolve {rev}")
    return name


def strings(value):
    return isinstance(value, list) and all(isinstance(v, str) and v for v in value)


def parse(text, where):
    try:
        config = json.loads(text)
    except ValueError as error:
        raise NoAnswer(f"{where}: {error}") from None
    if isinstance(config, dict) and config.get("version") == 1:
        return None  # The old workflow. The branch that replaces it needs the owner anyway.
    if not isinstance(config, dict) or config.get("version") != 2:
        raise NoAnswer(f"{where}: expected version 2")
    wrong = sorted(set(config) - KEYS)
    wrong += [key for key in LISTS if not strings(config.get(key, []))]
    if not isinstance(config.get("target", ""), str):
        wrong.append("target")
    tables = {key: config.get(key, []) for key in ("gates", "forbidden", "messages")}
    for key in [key for key, value in tables.items() if not isinstance(value, list)]:
        wrong.append(key)
        tables[key] = []
    names = set()
    for gate in tables["gates"]:
        good = isinstance(gate, dict) and set(gate) <= {"name", "paths", "run", "seconds"}
        good = good and re.fullmatch(r"[a-z0-9][a-z0-9-]*", str(gate.get("name"))) and gate["name"] not in names
        good = good and strings(gate.get("paths")) and gate["paths"] and strings([gate.get("run")])
        if not good or type(gate.get("seconds", 1)) is not int or gate.get("seconds", 1) < 1:
            wrong.append(f"gate {gate}")
        else:
            names.add(gate["name"])
    for kind, keys in (("forbidden", {"paths", "regex", "reason"}), ("messages", {"regex", "reason"})):
        for rule in tables[kind]:
            try:
                good = set(rule) == keys and strings(rule.get("paths", [])) and strings([rule["reason"]])
                re.compile(rule["regex"])
            except (re.error, TypeError, KeyError, AttributeError):
                good = False
            if not good:
                wrong.append(f"{kind} {rule}")
    if wrong:
        raise NoAnswer(f"{where}: wrong or unknown: {', '.join(wrong)}")
    return config


def config_at(rev):
    """The rules in that commit, or None when it has no file or one of version 1."""
    if not git("ls-tree", "--name-only", rev, "--", CONFIG):
        return None
    return parse(git("show", f"{rev}:{CONFIG}"), f"{CONFIG} at {rev[:12]}")


def find_base(given, head):
    """The merge base with the target. Only a remote branch can be named in the config: an agent
    does not push, so its own commits are never part of it."""
    target = given
    if not target:
        target = (config_at(head) or {}).get("target")
        target = f"refs/remotes/{target}" if target else "refs/remotes/origin/HEAD"
    base = git("merge-base", head, resolve(target), ok=(0, 1)).strip()
    if not base:
        raise NoAnswer(f"HEAD and {target} have no common commit")
    if base == head:
        raise NoAnswer(f"no commit to check since {target}")
    return base


def changed(base, head, globs, status=""):
    """Changed paths that match git globs: `*` stays in one folder, `**/` also matches none."""
    if not globs:
        return []
    found = git("diff", "--name-only", "-z", "--no-renames", *([f"--diff-filter={status}"] if status else []),
                base, head, "--", *(f":(top,glob){g}" for g in globs))
    return [path for path in found.split("\0") if path]


def broken_rules(config, base, head):
    for path in changed(base, head, config.get("never_edit")):
        yield f"{path}: must not change (never_edit)"
    for path in changed(base, head, config.get("append_only"), "MDT"):
        yield f"{path}: existing file changed or deleted, add a new one (append_only)"
    for rule in config.get("forbidden", []):
        for path in changed(base, head, rule["paths"], "AMT"):
            diff = git("diff", "-U0", "--no-renames", "--no-ext-diff", "--no-textconv", "--no-color",
                       base, head, "--", f":(top,literal){path}")
            hunks = diff.partition("\n@@ ")[2].split("\n")
            if any(line.startswith("+") and re.search(rule["regex"], line[1:]) for line in hunks):
                yield f"{path}: {rule['reason']} (forbidden)"
    for commit in git("rev-list", "--no-merges", f"{base}..{head}").split():
        text = git("log", "-1", "--format=%B", commit)
        for rule in config.get("messages", []):
            if re.search(rule["regex"], text, re.M):
                yield f"commit {commit[:12]}: {rule['reason']} (messages)"


def missing_properties(design, head):
    """Each bullet under `## Properties` ends with the test that proves it, in backticks."""
    text = Path(design).read_text(encoding="utf-8")
    section = re.search(r"^## Properties[ \t]*\n(.*?)(?=^## |\Z)", text, re.M | re.S)
    bullets = re.findall(r"^- (.+(?:\n[ \t]+.+)*)", section[1], re.M) if section else []
    if not bullets:
        yield f"{design}: no `## Properties` section with a bullet"
    for bullet in bullets:
        test = re.search(r"`([^`\n]+)`\s*$", bullet)
        if bullet.startswith("None:"):
            continue
        if not test:
            yield f"{design}: names no test: {bullet.splitlines()[0]}"
        elif not git("grep", "-l", "-F", "-e", test[1], head, "--", ":(top,exclude)*.md", ok=(0, 1)):
            yield f"{design}: test not found: {test[1]}"


def output_folder(root):
    """Logs and a mutation plan live here between runs, outside the repository, one folder per worktree."""
    mine = Path(tempfile.gettempdir()) / f"shipwright-{os.getuid()}"
    mine.mkdir(mode=0o700, exist_ok=True)
    if mine.is_symlink() or mine.stat().st_uid != os.getuid():
        raise NoAnswer(f"{mine} belongs to somebody else")
    out = mine / hashlib.sha256(root.encode()).hexdigest()[:12]
    out.mkdir(exist_ok=True)
    return out


def run_gate(gate, root, base, out):
    log, start = out / f"{gate['name']}.log", time.monotonic()
    env = {**os.environ, "SHIPWRIGHT_BASE": base, "SHIPWRIGHT_OUT": str(out)}
    with log.open("wb") as sink:
        child = subprocess.Popen(["/bin/bash", "-c", gate["run"]], cwd=root, env=env, stdin=subprocess.DEVNULL,
                                 stdout=sink, stderr=subprocess.STDOUT, start_new_session=True)
        try:
            code = child.wait(gate.get("seconds", 1800))
            word = "passed" if code == 0 else "failed" if code > 0 else "noAnswer"
            detail = "" if code == 0 else f"exit {code}"
        except subprocess.TimeoutExpired:
            word, detail = "noAnswer", f"longer than {gate.get('seconds', 1800)} s"
        finally:
            if child.poll() is None:
                os.killpg(child.pid, signal.SIGKILL)
                child.wait()
    seconds = round(time.monotonic() - start)
    print(f"{gate['name']}: {word} in {seconds} s {detail}".rstrip(), flush=True)
    if word != "passed":
        print("\n".join(log.read_text(errors="replace").splitlines()[-60:]), f"\nfull log: {log}", sep="")
    return {"name": gate["name"], "outcome": word, "detail": detail, "seconds": seconds}


def check(args):
    root = git("rev-parse", "--show-toplevel").rstrip("\n")
    os.chdir(root)
    head = resolve("HEAD")
    base = find_base(args.base, head)
    config = config_at(base)
    first = config is None
    config = config or config_at(head)
    if config is None:
        raise NoAnswer(f"no {CONFIG} with version 2 is committed. See references/gates.md")
    gates, out = config.get("gates", []), output_folder(root)
    print(f"base {base[:12]}, head {head[:12]}, rules from {'head: the base has none' if first else 'base'}")

    if args.only:
        gate = next((g for g in gates if g["name"] == args.only), None)
        if gate is None:
            raise NoAnswer(f"no gate {args.only}, there are: {', '.join(g['name'] for g in gates)}")
        word = run_gate(gate, root, base, out)["outcome"]
        print("One gate is not the check.")
        return {"passed": 0, "failed": 1}.get(word, 2)

    dirty = git("status", "--porcelain", "--untracked-files=normal")
    if dirty:
        raise NoAnswer(f"commit first, these are not in HEAD:\n{dirty}")
    faults = list(broken_rules(config, base, head))
    if args.design:
        faults += missing_properties(args.design, head)
    guarded = changed(base, head, [CONFIG, *config.get("guarded", [])])
    files, covered, results = changed(base, head, ["**"]), set(), []
    stopped = bool(faults)
    for gate in gates:
        hit = changed(base, head, gate["paths"])
        covered.update(hit)
        if not hit or stopped:
            results.append({"name": gate["name"], "outcome": "notRun", "seconds": 0,
                            "detail": "an earlier fault" if hit else "no file of it changed"})
            print(f"{gate['name']}: not run, {results[-1]['detail']}")
            continue
        results.append(run_gate(gate, root, base, out))
        stopped = results[-1]["outcome"] != "passed"
    uncovered = [path for path in files if path not in covered]
    notes = {"Broken rule": faults, "Guarded, the owner must look": guarded, "No gate covers": uncovered}
    for title, lines in notes.items():
        for line in lines:
            print(f"{title}: {line}")
    if resolve("HEAD") != head or git("status", "--porcelain", "--untracked-files=normal"):
        raise NoAnswer("HEAD or a file changed during the run. Ignore the outputs of the gates in .gitignore")

    words = {r["outcome"] for r in results}
    code = 1 if faults or "failed" in words else 2 if "noAnswer" in words else 3 if guarded else 0
    verdict = ("passed", "failed", "noAnswer", "needsOwner")[code]
    if args.json:
        report = {"version": 1, "verdict": verdict, "base": base, "head": head,
                  "tree": git("rev-parse", f"{head}^{{tree}}").strip(), "gates": results,
                  "faults": faults, "guarded": guarded, "uncovered": uncovered}
        Path(args.json).write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print(f"{verdict}: {head}")
    return code


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--base", metavar="REV")
    parser.add_argument("--only", metavar="GATE")
    parser.add_argument("--design", metavar="FILE", type=os.path.abspath)
    parser.add_argument("--json", metavar="FILE", type=os.path.abspath)
    try:
        return check(parser.parse_args())
    except (NoAnswer, OSError, UnicodeError) as error:
        print(f"noAnswer: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
