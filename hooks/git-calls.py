#!/usr/bin/env python3
"""List the calls to one git subcommand inside a shell command.

Usage: git-calls.py <subcommand> < PreToolUse-payload.json

Prints one JSON object per call:
  dir      directory git runs in, or null if it depends on something only the
           shell knows (a loop variable, a command substitution)
  branch   branch checked out earlier in the same command, or null; "?" if its
           name is not known
  subject  first line of the first -m/--message, or null if absent or unknown

This reads shell well enough to find git calls; it does not run anything. It
follows chains, subshells, cd, variables set in the command, `git -C`, wrappers
such as rtk, $(...), and scripts given to bash by -c or a heredoc.
"""
import json
import os
import re
import sys

SHELLS = {"bash", "sh", "zsh"}
KEYWORDS = {"export", "if", "then", "elif", "else", "while", "until", "do", "!", "{"}
WRAPPERS = {"rtk", "proxy", "command", "env", "exec", "nohup", "time", "sudo"}
GIT_OPTIONS_WITH_VALUE = {"-c", "--git-dir", "--work-tree", "--namespace"}
ASSIGNMENT = re.compile(r"([A-Za-z_]\w*)=(.*)", re.DOTALL)
VARIABLE = re.compile(r"\$(?:\{([A-Za-z_]\w*)\}|([A-Za-z_]\w*))")
UNKNOWN = "\0"  # stands for text only the shell can work out


class Scanner:
    def __init__(self, text, variables):
        self.text, self.pos, self.variables = text, 0, variables
        self.substitutions = []  # contents of each $(...) read so far

    def commands(self):
        """Yield (words, heredoc bodies, operator that ended the command)."""
        words, heredocs = [], []
        while self.pos < len(self.text):
            char = self.text[self.pos]
            if char in " \t\r":
                self.pos += 1
            elif self.text.startswith("\\\n", self.pos):
                self.pos += 2
            elif char == "#":
                self._skip_to_newline()
            elif char in "<>" or self.text.startswith("&>", self.pos):
                self._redirect(heredocs)
            elif char in ";&|()\n":
                self.pos += 1
                yield words, heredocs, char
                words, heredocs = [], []
            else:
                words.append(self._word())
        if words:
            yield words, heredocs, ""

    def _skip_to_newline(self):
        end = self.text.find("\n", self.pos)
        self.pos = len(self.text) if end < 0 else end

    def _redirect(self, heredocs):
        operator = re.compile(r"&>>?|<<<|<<-?|[<>]+[&|]?").match(self.text, self.pos).group()
        self.pos += len(operator)
        while self.text[self.pos:self.pos + 1] in (" ", "\t"):
            self.pos += 1
        target = self._word()
        if operator in ("<<", "<<-"):
            heredocs.append(self._cut_heredoc_body(target, operator == "<<-"))

    def _cut_heredoc_body(self, delimiter, strip_tabs):
        """Remove the body, which starts on the next line, so that scanning
        carries on with the rest of this line and then with what follows it."""
        line_end = self.text.find("\n", self.pos)
        if line_end < 0:
            return ""
        lines = self.text[line_end + 1:].split("\n")
        plain = [line.lstrip("\t") if strip_tabs else line for line in lines]
        size = plain.index(delimiter) if delimiter in plain else len(lines)
        self.text = self.text[:line_end + 1] + "\n".join(lines[size + 1:])
        return "\n".join(lines[:size])

    def _word(self):
        out = []
        while self.pos < len(self.text) and self.text[self.pos] not in " \t\r\n;&|()<>":
            char = self.text[self.pos]
            if char == "'":
                end = self.text.find("'", self.pos + 1)
                end = len(self.text) if end < 0 else end
                out.append(self.text[self.pos + 1:end])
                self.pos = end + 1
            elif char == '"':
                self.pos += 1
                while self.pos < len(self.text) and self.text[self.pos] != '"':
                    out.append(self._character(quoted=True))
                self.pos += 1
            else:
                out.append(self._character(quoted=False))
        return "".join(out)

    def _character(self, quoted):
        char, following = self.text[self.pos], self.text[self.pos + 1:self.pos + 2]
        if char == "\\" and (not quoted or following in ("$", "`", '"', "\\", "\n")):
            self.pos += 2
            return "" if following == "\n" else following
        if char == "`":
            end = self.text.find("`", self.pos + 1)
            self.pos = len(self.text) if end < 0 else end + 1
            return UNKNOWN
        if self.text.startswith("$(", self.pos):
            self._skip_substitution()
            return UNKNOWN
        if char == "$":
            match = VARIABLE.match(self.text, self.pos)
            if match:
                self.pos = match.end()
                return self.variables.get(match.group(1) or match.group(2), UNKNOWN)
            if following and following not in "'\"":
                self.pos += 1
                return UNKNOWN
        self.pos += 1
        return char

    def _skip_substitution(self):
        self.pos += 2
        start, depth = self.pos, 1
        while self.pos < len(self.text) and depth:
            char = self.text[self.pos]
            if char in "'\"":
                self._skip_quoted(char)
                continue
            depth += {"(": 1, ")": -1}.get(char, 0)
            self.pos += 1
        self.substitutions.append(self.text[start:self.pos - 1])

    def _skip_quoted(self, quote):
        self.pos += 1
        while self.pos < len(self.text) and self.text[self.pos] != quote:
            self.pos += 2 if quote == '"' and self.text[self.pos] == "\\" else 1
        self.pos += 1


def resolve(directory, path):
    """Path relative to directory; None when either is not known."""
    if directory is None or UNKNOWN in path:
        return path if path.startswith("/") and UNKNOWN not in path else None
    return os.path.normpath(os.path.join(directory, os.path.expanduser(path)))


def option_value(args, short, long):
    """First value given to an option, in any of git's spellings."""
    for index, arg in enumerate(args):
        if arg == "--":
            break
        if arg.startswith(long + "="):
            return arg[len(long) + 1:]
        if arg == long or re.fullmatch(rf"-[a-zA-Z]*{short}", arg):
            return args[index + 1] if index + 1 < len(args) else None
        if arg.startswith("-" + short):
            return arg[2:]
    return None


def checked_out_branch(args):
    """Branch that `git checkout`/`git switch` moves to, or None."""
    if "--" in args:
        return None
    for index, arg in enumerate(args[:-1]):
        if arg in ("-b", "-B", "-c", "-C", "--create", "--orphan"):
            return args[index + 1]
    names = [arg for arg in args if not arg.startswith("-")]
    return names[0] if len(names) == 1 else None


def known(name):
    return "?" if name and UNKNOWN in name else name


def find_calls(text, subcommand, directory, variables, branches):
    outer = []
    scanner = Scanner(text, variables)
    for words, heredocs, operator in scanner.commands():
        while scanner.substitutions:
            script = scanner.substitutions.pop(0)
            yield from find_calls(script, subcommand, directory, dict(variables), dict(branches))
        while words and words[0] in KEYWORDS:
            words = words[1:]
        if words and all(ASSIGNMENT.fullmatch(w) for w in words):
            variables.update(ASSIGNMENT.fullmatch(w).groups() for w in words)
            words = []
        elif len(words) > 1 and words[0] == "for":
            variables[words[1]] = UNKNOWN
        while words and (words[0] in WRAPPERS or ASSIGNMENT.fullmatch(words[0])):
            words = words[1:]
        if len(words) > 2 and words[0] == "timeout":
            words = words[2:]

        name = os.path.basename(words[0]) if words else ""
        if name == "cd":
            directory = resolve(directory, words[1] if len(words) > 1 else "~")
        elif name in SHELLS:
            scripts = heredocs
            if "-c" in words[:-1]:
                scripts = [words[words.index("-c") + 1]]
            for script in scripts:
                yield from find_calls(script, subcommand, directory, dict(variables), branches)
        elif name == "git":
            args, where = words[1:], directory
            while args and args[0].startswith("-"):
                if args[0] == "-C" and len(args) > 1:
                    where = resolve(where, args[1])
                args = args[2:] if args[0] == "-C" or args[0] in GIT_OPTIONS_WITH_VALUE else args[1:]
            if args and args[0] in ("checkout", "switch"):
                branches[where] = known(checked_out_branch(args[1:])) or branches.get(where)
            if args and args[0] == subcommand:
                subject = (option_value(args[1:], "m", "--message") or "").split("\n")[0]
                yield {
                    "dir": where,
                    "branch": branches.get(where),
                    "subject": None if UNKNOWN in subject else subject or None,
                }

        if operator == "(":
            outer.append(directory)
        elif operator == ")" and outer:
            directory = outer.pop()


def main():
    payload = json.load(sys.stdin)
    command = (payload.get("tool_input") or {}).get("command") or ""
    directory = payload.get("cwd") or os.getcwd()
    for call in find_calls(command, sys.argv[1], directory, dict(os.environ), {}):
        print(json.dumps(call))


if __name__ == "__main__":
    main()
