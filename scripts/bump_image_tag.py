#!/usr/bin/env python3
"""Change the image tag in one environment values file, and nothing else (the release PR of the GitOps flow, ADR 0013).

Usage: bump_image_tag.py <gitops/env/<cluster>/<namespace>/<app>/values.yaml> <tag>
Rules: the path must be exactly a values.yaml of that layout (no `..`, no other file); the tag must be explicit (never `latest`,
no `:`/`@`/spaces/newlines); the file must contain exactly one `tag:` line inside the top-level `image:` block. The edit is
line-based so comments and formatting are untouched and the diff is one line. Exit 2 on any refusal.
"""
import re
import sys
from pathlib import Path

PATH_RE = re.compile(r"^gitops/env/[a-z0-9-]+/[a-z][a-z0-9-]*/[a-z][a-z0-9-]*/values\.yaml$")
TAG_RE = re.compile(r"^[A-Za-z0-9_][A-Za-z0-9._-]{0,127}$")


def bump(text, tag):
    if not TAG_RE.fullmatch(tag) or tag.lower() == "latest":
        raise ValueError(f"tag {tag!r} must be explicit (letters, digits, . _ -; never 'latest')")
    lines, out, in_image, hits = text.split("\n"), [], False, 0
    for line in lines:
        if re.match(r"^image:\s*(#.*)?$", line):
            in_image = True
        elif line and not line[0].isspace() and not line.startswith("#"):
            in_image = False
        m = re.match(r"^(\s+tag:\s*)(\"[^\"]*\"|'[^']*'|[^\s#]*)(\s*#.*)?$", line)
        if in_image and m:
            hits += 1
            line = f'{m.group(1)}"{tag}"{m.group(3) or ""}'
        out.append(line)
    if hits != 1:
        raise ValueError(f"expected exactly one tag line in the top-level image block, found {hits}")
    return "\n".join(out)


def main(argv):
    if len(argv) != 3:
        print(__doc__, file=sys.stderr)
        return 2
    path, tag = argv[1], argv[2]
    try:
        if not PATH_RE.fullmatch(path):
            raise ValueError(f"{path!r} is not gitops/env/<cluster>/<namespace>/<app>/values.yaml")
        p = Path(path)
        if p.is_symlink() or not p.is_file():
            raise ValueError(f"{path} is not a regular file")
        new = bump(p.read_text(), tag)
    except ValueError as e:
        print(f"bump_image_tag: {e}", file=sys.stderr)
        return 2
    p.write_text(new)
    print(f"{path}: image.tag -> {tag}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
