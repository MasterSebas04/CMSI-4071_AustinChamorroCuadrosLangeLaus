#!/usr/bin/env python3
"""Build flag-hints.tsv: which flags people actually use with each command.

Counts flags per command across NL2Bash's ~12,600 real shell commands
(Lin et al. 2018, github.com/TellinaTool/nl2bash, GPL-3.0; the same dataset
the explain model was trained on). async-ghost uses the result to suggest the
most useful flags a user hasn't typed yet ("flag hints"), instead of the man
page's alphabetical order. Only the counts are kept, not the commands.

    python3 -I "AWA code/data/build_flag_hints.py" [--nl2bash all.cm] [--tldr pages.zip]

Also counts flags in the tldr pages' examples (github.com/tldr-pages/tldr,
CC BY 4.0), which cover what NL2Bash lacks: git, docker, npm, subcommands.
Pass local copies to work offline; otherwise both are downloaded (~4 MB).

Output: flag-hints.tsv, one row per (command, flag), most used first:
    command <TAB> flag <TAB> uses <TAB> commands_seen
and flag-pairs.tsv, which flags are used together (tar -c -> -z, -f):
    command <TAB> flag <TAB> also_used <TAB> both <TAB> flag_uses
Only the Python standard library is needed.
"""
import argparse
import io
import re
import shlex
import zipfile
import sys
import urllib.request
from collections import Counter, defaultdict
from pathlib import Path

SOURCE = "https://raw.githubusercontent.com/TellinaTool/nl2bash/master/data/bash/all.cm"
OUT = Path(__file__).with_name("flag-hints.tsv")
PAIRS_OUT = Path(__file__).with_name("flag-pairs.tsv")
TLDR_SOURCE = "https://github.com/tldr-pages/tldr/releases/latest/download/tldr-pages.en.zip"
TLDR_PLATFORMS = {"common", "linux", "osx"}
HEADER = ("# {}\n# Counts from NL2Bash (github.com/TellinaTool/nl2bash, GPL-3.0) and tldr-pages\n"
          "# (github.com/tldr-pages/tldr, CC BY 4.0). Built by build_flag_hints.py.\n")

# Commands whose options are whole words after one dash (find -name), so
# "-name" must not be split into -n -a -m -e like a bundle of short flags.
SINGLE_DASH_WORDS = {"find", "java", "gcc", "g++", "clang", "ffmpeg", "convert", "xdotool"}
# Words that run the command after them (and their own flags are skipped).
WRAPPERS = {"sudo", "time", "nohup", "nice", "env", "command", "builtin", "exec", "noglob", "xargs", "watch"}
# Wrapper options that take a separate value (xargs -n 1, sudo -u root), so
# the value isn't mistaken for the command.
WRAPPER_VALUES = {"-n", "-P", "-I", "-L", "-s", "-d", "-E", "-a", "-u", "-g", "-C"}
SEPARATORS = {"|", "||", "&&", ";", "&", "|&", "(", ")", "$(", "`"}
MIN_USES = 3          # a flag must appear in at least this many commands
TOP_PER_COMMAND = 8
MIN_TOGETHER = 3      # a pair must appear together in at least this many commands
TOP_PER_FLAG = 6      # partners kept per (command, flag)


def fetch_commands(path=None):
    """NL2Bash's commands, one per line: from a local file, or downloaded."""
    if path:
        return Path(path).read_text().splitlines()
    with urllib.request.urlopen(SOURCE, timeout=60) as r:
        return r.read().decode().splitlines()


def segments(command):
    """Split a command line into simple commands: lists of words."""
    try:
        lexer = shlex.shlex(command, posix=True, punctuation_chars="|&;()")
        lexer.whitespace_split = True
        tokens = list(lexer)
    except ValueError:                      # unbalanced quotes etc.
        return []
    seg, skip = [], 0
    for i, tok in enumerate(tokens):
        if skip:                                # a redirection's target
            skip -= 1
            continue
        if tok.endswith((">", "<")) and tok.strip("0123456789&<>") == "":
            # 2> file, > file, < file, and 2>&1 (split as "2>", "&", "1")
            skip = 2 if tokens[i + 1:i + 2] == ["&"] else 1
            continue
        if tok in SEPARATORS or set(tok) <= set("|&;()"):
            if seg:
                yield seg
            seg = []
        else:
            seg.append(tok)
    if seg:
        yield seg


def program_and_flags(words):
    """('ls', ['-l', '-a']) from ['sudo', 'ls', '-la', 'dir'], or None."""
    i = 0
    while i < len(words):
        w = words[i]
        if "=" in w and w.split("=")[0].isidentifier():   # FOO=bar before a command
            i += 1
        elif w in WRAPPERS:
            i += 1
            while i < len(words) and words[i].startswith("-"):   # the wrapper's own flags
                i += 2 if words[i] in WRAPPER_VALUES else 1      # ... and their values
        else:
            break
    if i >= len(words):
        return None
    prog = words[i].rsplit("/", 1)[-1]
    if not prog or not (prog[0].isalnum()) or not all(c.isalnum() or c in "._+-" for c in prog):
        return None
    flags = []
    for w in words[i + 1:]:
        w = w.rstrip("`'\")")                            # leftovers of `...` and quotes
        if not w.startswith("-") or w in ("-", "--") or w[1:2].isdigit() and prog != "ls":
            continue
        if prog not in SINGLE_DASH_WORDS and len(w) > 2 and w[1].isalpha() and not w[2:].isalpha():
            w = w[:2]                                       # -k2 -> -k, -F: -> -F
        if w.startswith("--"):
            flags.append(w.split("=")[0])                   # --max-depth=1 -> --max-depth
        elif prog in SINGLE_DASH_WORDS or not w[1:].isalpha():
            flags.append(w)                                 # find -name, head -n5 -> kept whole
        else:
            flags += [f"-{c}" for c in w[1:]]               # -la -> -l -a
    return prog, flags


def tldr_examples(path=None):
    """(page, example) pairs from the English tldr pages: page is the file
    name ("git-commit"), example the command with placeholders filled in.
    {{[-C|--directory]}} is an option (both spellings): it becomes -C. Any
    other {{...}} is a value and becomes X."""
    if path and Path(path).is_dir():
        files = {p.relative_to(path).as_posix(): p.read_text(errors="replace")
                 for p in Path(path).rglob("*.md")}
    else:
        data = Path(path).read_bytes() if path else urllib.request.urlopen(TLDR_SOURCE, timeout=120).read()
        with zipfile.ZipFile(io.BytesIO(data)) as z:
            files = {n: z.read(n).decode(errors="replace") for n in z.namelist() if n.endswith(".md")}
    out = []
    for name, text in sorted(files.items()):
        parts = name.split("/")
        if len(parts) < 2 or parts[-2] not in TLDR_PLATFORMS:
            continue
        page = parts[-1][:-3]
        for line in text.splitlines():
            if len(line) > 2 and line.startswith("`") and line.endswith("`"):
                ex = re.sub(r"\{\{\[(-[^|\]]+)[^\]]*\]\}\}", r"\1", line[1:-1])   # an option
                ex = re.sub(r"\{\{.*?\}\}", "X", ex)                             # a value
                out.append((page, ex))
    return out


def count(examples):
    """Count flags and flag pairs. examples: (key or None, command) pairs; a
    None key means "key by the program", otherwise only commands run by the
    page's program count, under the page's name (git-commit)."""
    seen, uses = Counter(), defaultdict(Counter)
    together = defaultdict(lambda: defaultdict(Counter))
    for key, command in examples:
        for words in segments(command):
            got = program_and_flags(words)
            if not got:
                continue
            prog, flags = got
            if key is not None and prog != key.split("-")[0] and prog != key:
                continue                      # another program in the example (| sort)
            k = key or prog
            seen[k] += 1
            flags = set(flags)                # once per command, not per repeat
            uses[k].update(flags)
            for a in flags:                   # which flags appear together
                together[k][a].update(flags - {a})
    return seen, uses, together


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--nl2bash", help="local copy of NL2Bash's all.cm (default: download)")
    ap.add_argument("--tldr", help="local tldr-pages.en.zip or unpacked folder (default: download)")
    args = ap.parse_args()

    commands = fetch_commands(args.nl2bash)
    print(f"  read {len(commands)} NL2Bash commands", file=sys.stderr)
    n_seen, n_uses, n_together = count((None, c) for c in commands)
    examples = tldr_examples(args.tldr)
    print(f"  read {len(examples)} tldr examples", file=sys.stderr)
    t_seen, t_uses, t_together = count(examples)

    # Flags per command: NL2Bash first (real usage counts, at least MIN_USES),
    # then tldr's flags that NL2Bash doesn't have (examples are few per page,
    # so any count). tldr alone covers git, docker, npm, ... and subcommands.
    lines = []
    for key in sorted(set(n_uses) | set(t_uses)):
        top = [(f, n, "nl2bash") for f, n in n_uses[key].most_common() if n >= MIN_USES]
        have = {f for f, _, _ in top}
        top += [(f, n, "tldr") for f, n in t_uses[key].most_common() if f not in have]
        for f, n, src in top[:TOP_PER_COMMAND]:
            seen = n_seen[key] if src == "nl2bash" else t_seen[key]
            lines.append(f"{key}\t{f}\t{n}\t{seen}\t{src}")
    OUT.write_text(HEADER.format("command\tflag\tuses\tcommands_seen\tsource") + "\n".join(lines) + "\n")
    print(f"  wrote {len(lines)} rows for {len({l.split(chr(9))[0] for l in lines})} commands to {OUT}",
          file=sys.stderr)

    # Pairs: "with flag A, people also use B in N of A's uses", so hints follow
    # what's typed (tar -c -> -f, -z). NL2Bash's where it has them, else tldr's.
    pairs = []
    for key in sorted(set(n_together) | set(t_together)):
        for a in sorted(set(n_together[key]) | set(t_together[key])):
            if n_uses[key][a] >= MIN_USES and n_together[key][a]:
                top = [(b, n) for b, n in n_together[key][a].most_common() if n >= MIN_TOGETHER]
                src, total = "nl2bash", n_uses[key][a]
            else:
                top, src, total = t_together[key][a].most_common(), "tldr", t_uses[key][a]
            pairs += [f"{key}\t{a}\t{b}\t{n}\t{total}\t{src}" for b, n in top[:TOP_PER_FLAG]]
    PAIRS_OUT.write_text(HEADER.format("command\tflag\talso_used\tboth\tflag_uses\tsource") + "\n".join(pairs) + "\n")
    print(f"  wrote {len(pairs)} pairs to {PAIRS_OUT}", file=sys.stderr)


if __name__ == "__main__":
    main()
