#!/usr/bin/env python3

import os


def cd_to_repo_root():
    abspath = os.path.abspath(__file__)
    dname = os.path.join(os.path.dirname(abspath), "..", "..")
    os.chdir(dname)


# Space based indentation levels are not tracked in .gitattributes, so
# we hardcode them here for the relevant filetypes.
space_based_indent_sizes = {
    "*.py": 4,
    "*.sgml": 1,
    "*.xsl": 1,
    "*.xml": 2,
}


def split_pattern_and_attrs(line):
    """Split a .gitattributes line into its pattern and attributes.

    A pattern beginning with a double quote is quoted in C style
    (see gitattributes(5)), so it may contain spaces and escapes;
    unquote it before scanning the remaining attributes.  Anything
    else (including a malformed quoted pattern, which git likewise
    falls back on) is split on whitespace as before.
    """
    if not line.startswith('"'):
        name, *attrs = line.split()
        return name, attrs

    escapes = {
        "a": b"\a",
        "b": b"\b",
        "f": b"\f",
        "n": b"\n",
        "r": b"\r",
        "t": b"\t",
        "v": b"\v",
        "\\": b"\\",
        '"': b'"',
    }
    pattern = bytearray()
    i = 1
    while i < len(line):
        char = line[i]
        if char == '"':
            name = pattern.decode("utf-8", "surrogateescape")
            return name, line[i + 1 :].split()
        if char != "\\":
            pattern += char.encode("utf-8", "surrogateescape")
            i += 1
            continue
        # C-style escape sequence.
        i += 1
        if i >= len(line):
            break
        char = line[i]
        if char in escapes:
            pattern += escapes[char]
            i += 1
        elif char in "01234567":
            octal = line[i : i + 3]
            if len(octal) != 3 or not all(c in "01234567" for c in octal):
                break
            pattern.append(int(octal, 8) & 0xFF)
            i += 3
        else:
            break

    # Malformed quoted pattern: fall back to plain splitting.
    name, *attrs = line.split()
    return name, attrs


def main():
    cd_to_repo_root()

    with open(".gitattributes", "r") as f:
        lines = f.read().splitlines()

    new_contents = """root = true

[*]
indent_size = tab
"""

    for line in lines:
        line = line.strip()
        if line.startswith("#") or len(line) == 0:
            continue
        # A .gitattributes line is a pattern followed by one or more
        # attributes (e.g. "*.py text whitespace=tab-in-indent"), so
        # pick the whitespace attribute out of the list instead of
        # assuming it is the only one.
        name, attrs = split_pattern_and_attrs(line)
        # If a line assigns the whitespace attribute more than once,
        # git uses the final assignment, so scan from the end.
        git_rules = next(
            (
                attr
                for attr in reversed(attrs)
                if attr == "-whitespace" or attr.startswith("whitespace=")
            ),
            None,
        )
        if git_rules is None:
            continue
        if git_rules == "-whitespace":
            rules = [
                "indent_style = unset",
                "indent_size = unset",
                "trim_trailing_whitespace = unset",
                "insert_final_newline = unset",
            ]
        elif git_rules.startswith("whitespace="):
            git_whitespace_rules = git_rules.replace("whitespace=", "").split(",")
            rules = []
            if "-blank-at-eol" in git_whitespace_rules:
                rules += ["trim_trailing_whitespace = unset"]
            else:
                rules += ["trim_trailing_whitespace = true"]

            if "-blank-at-eof" in git_whitespace_rules:
                rules += ["insert_final_newline = unset"]
            else:
                rules += ["insert_final_newline = true"]

            if "tab-in-indent" in git_whitespace_rules:
                rules += ["indent_style = space"]
            elif "indent-with-non-tab" in git_whitespace_rules:
                rules += ["indent_style = tab"]
            elif name in ["*.pl", "*.pm"]:
                # We want editors to use tabs for indenting Perl
                # files, but we cannot add it such a rule to
                # .gitattributes, because certain lines are still
                # indented with spaces (e.g. SYNOPSIS blocks).  So we
                # hardcode the rule here.

                rules += ["indent_style = tab"]
            else:
                rules += ["indent_style = unset"]

            tab_width = "unset"
            for rule in git_whitespace_rules:
                if rule.startswith("tabwidth="):
                    tab_width = rule.replace("tabwidth=", "")
            rules += [f"tab_width = {tab_width}"]

            if name in space_based_indent_sizes:
                indent_size = space_based_indent_sizes[name]
                rules += [f"indent_size = {indent_size}"]

        else:
            continue

        rules = "\n".join(rules)
        new_contents += f"\n[{name}]\n{rules}\n"

    with open(".editorconfig", "w") as f:
        f.write(new_contents)


if __name__ == "__main__":
    main()
