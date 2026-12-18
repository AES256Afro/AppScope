#!/usr/bin/env python3
"""Turn a Markdown file into rich text you can paste into Teams, Outlook, or Word.

    scripts/md-to-teams.py handoff/WINDOWS-HANDOFF.md            # writes WINDOWS-HANDOFF.html
    scripts/md-to-teams.py handoff/WINDOWS-HANDOFF.md --copy     # ...and puts it on the clipboard

Teams doesn't render Markdown: pasting a .md file pastes its source (**, |, #). Pasting
rich text (HTML) keeps headings, bold, lists, tables, and code. Without --copy, open the
.html in a browser, press Cmd+A, Cmd+C, and paste.

Handles: # headings, paragraphs, **bold**, *italic*, `code`, [links](url), - and 1. lists
(nested by indentation), | tables |, ``` code blocks, > quotes, and --- rules.
No dependencies (standard library only).
"""
import html
import re
import subprocess
import sys
from pathlib import Path


def inline(text: str) -> str:
    """Escapes text and applies inline Markdown; code spans are protected from the rest."""
    codes: list[str] = []

    def stash(m):
        codes.append(m.group(1))
        return f"\x00{len(codes) - 1}\x00"

    text = re.sub(r"`([^`]+)`", stash, text)
    text = html.escape(text, quote=False)
    text = re.sub(r"\[([^\]]+)\]\(([^)\s]+)\)", lambda m: f'<a href="{html.escape(m.group(2))}">{m.group(1)}</a>', text)
    text = re.sub(r"\*\*(.+?)\*\*", r"<strong>\1</strong>", text)
    text = re.sub(r"(?<![\w*])\*(?!\s)(.+?)(?<!\s)\*(?![\w*])", r"<em>\1</em>", text)
    code_style = "font-family:Consolas,Menlo,monospace;background:#f2f2f2;padding:1px 4px;border-radius:3px"
    return re.sub(r"\x00(\d+)\x00", lambda m: f'<code style="{code_style}">{html.escape(codes[int(m.group(1))], quote=False)}</code>', text)


def is_table_row(line: str) -> bool:
    s = line.strip()
    return s.startswith("|") and s.endswith("|") and len(s) > 1


def split_row(line: str) -> list[str]:
    cells, cur, in_code = [], "", False
    s = line.strip()[1:-1]
    i = 0
    while i < len(s):
        c = s[i]
        if c == "`":
            in_code = not in_code
        if c == "\\" and i + 1 < len(s) and s[i + 1] == "|":
            cur += "|"; i += 2; continue
        if c == "|" and not in_code:
            cells.append(cur.strip()); cur = ""
        else:
            cur += c
        i += 1
    cells.append(cur.strip())
    return cells


def convert(md: str) -> str:
    lines = md.splitlines()
    out: list[str] = []
    i = 0
    cell = "border:1px solid #d0d0d0;padding:6px 8px;vertical-align:top;text-align:left"

    def list_block(start: int) -> int:
        """Renders a (possibly nested) list starting at `start`; returns the next line index."""
        stack: list[tuple[int, str]] = []  # (indent, tag)
        j = start
        while j < len(lines):
            line = lines[j]
            m = re.match(r"^(\s*)([-*]|\d+\.)\s+(.*)$", line)
            if not m:
                # A continuation line of the previous item, indented under it.
                if line.strip() and stack and len(line) - len(line.lstrip()) > stack[-1][0]:
                    out[-1] = out[-1][: -len("</li>")] + " " + inline(line.strip()) + "</li>"
                    j += 1
                    continue
                break
            indent, marker, text = len(m.group(1)), m.group(2), m.group(3)
            tag = "ol" if marker[0].isdigit() else "ul"
            if not stack or indent > stack[-1][0]:
                out.append(f'<{tag} style="margin:4px 0 8px 0">')
                stack.append((indent, tag))
            else:
                while stack and indent < stack[-1][0]:
                    out.append(f"</{stack.pop()[1]}>")
            out.append(f'<li style="margin:2px 0">{inline(text)}</li>')
            j += 1
        while stack:
            out.append(f"</{stack.pop()[1]}>")
        return j

    while i < len(lines):
        line = lines[i]
        s = line.strip()
        if not s:
            i += 1
            continue
        if s.startswith("```"):
            j = i + 1
            body = []
            while j < len(lines) and not lines[j].strip().startswith("```"):
                body.append(lines[j]); j += 1
            out.append('<pre style="font-family:Consolas,Menlo,monospace;font-size:12px;background:#f5f5f5;'
                       'border:1px solid #e0e0e0;border-radius:4px;padding:8px 10px;white-space:pre-wrap">'
                       + html.escape("\n".join(body), quote=False) + "</pre>")
            i = j + 1
            continue
        m = re.match(r"^(#{1,6})\s+(.*)$", s)
        if m:
            level = len(m.group(1))
            sizes = {1: 22, 2: 18, 3: 16, 4: 14, 5: 13, 6: 13}
            out.append(f'<h{level} style="font-size:{sizes[level]}px;margin:16px 0 6px 0">{inline(m.group(2))}</h{level}>')
            i += 1
            continue
        if re.match(r"^(-{3,}|\*{3,}|_{3,})$", s):
            out.append('<hr style="border:none;border-top:1px solid #d0d0d0;margin:14px 0">')
            i += 1
            continue
        if is_table_row(s) and i + 1 < len(lines) and re.match(r"^\|?\s*:?-{2,}", lines[i + 1].strip()):
            head = split_row(s)
            rows = []
            j = i + 2
            while j < len(lines) and is_table_row(lines[j]):
                rows.append(split_row(lines[j])); j += 1
            t = ['<table style="border-collapse:collapse;margin:6px 0 10px 0">', "<tr>"]
            t += [f'<th style="{cell};background:#f0f0f0;font-weight:600">{inline(h)}</th>' for h in head]
            t.append("</tr>")
            for r in rows:
                t.append("<tr>" + "".join(f'<td style="{cell}">{inline(c)}</td>' for c in r) + "</tr>")
            t.append("</table>")
            out.append("".join(t))
            i = j
            continue
        if s.startswith(">"):
            body = []
            while i < len(lines) and lines[i].strip().startswith(">"):
                body.append(lines[i].strip()[1:].strip()); i += 1
            paras = "<br>".join(inline(b) if b else "<br>" for b in body)
            out.append(f'<blockquote style="border-left:3px solid #c8c8c8;margin:8px 0;padding:2px 12px;color:#444">{paras}</blockquote>')
            continue
        if re.match(r"^\s*([-*]|\d+\.)\s+", line):
            i = list_block(i)
            continue
        # Paragraph: until a blank line or another block starts.
        body = [s]
        i += 1
        while i < len(lines) and lines[i].strip() and not re.match(r"^(#{1,6}\s|```|>|\||\s*([-*]|\d+\.)\s+|-{3,}$)", lines[i].strip()):
            body.append(lines[i].strip()); i += 1
        out.append(f'<p style="margin:6px 0">{inline(" ".join(body))}</p>')

    return ('<div style="font-family:-apple-system,\'Segoe UI\',Helvetica,Arial,sans-serif;font-size:14px;line-height:1.45;color:#1d1d1f">'
            + "\n".join(out) + "</div>")


def copy_to_clipboard(html_text: str, plain: str) -> None:
    """Puts HTML (and a plain-text fallback) on the macOS clipboard, like copying from a browser."""
    script = """
    ObjC.import('AppKit')
    function run(argv) {
      var pb = $.NSPasteboard.generalPasteboard
      pb.clearContents
      pb.setStringForType($.NSString.stringWithContentsOfFileEncodingError(argv[0], 4, null), 'public.html')
      pb.setStringForType($.NSString.stringWithContentsOfFileEncodingError(argv[1], 4, null), 'public.utf8-plain-text')
    }
    """
    tmp = Path("/tmp") if Path("/tmp").exists() else Path(".")
    h, p = tmp / "md-to-teams.html", tmp / "md-to-teams.txt"
    h.write_text(html_text, encoding="utf-8")
    p.write_text(plain, encoding="utf-8")
    subprocess.run(["/usr/bin/osascript", "-l", "JavaScript", "-e", script, str(h), str(p)], check=True)


def main() -> None:
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    if not args:
        print(__doc__.strip()); sys.exit(64)
    src = Path(args[0])
    md = src.read_text(encoding="utf-8")
    body = convert(md)
    page = f'<!doctype html><html><head><meta charset="utf-8"><title>{html.escape(src.stem)}</title></head><body style="max-width:900px;margin:24px auto;padding:0 16px">{body}</body></html>'
    dest = src.with_suffix(".html")
    dest.write_text(page, encoding="utf-8")
    print(f"Wrote {dest}")
    if "--copy" in sys.argv:
        copy_to_clipboard(body, md)
        print("Copied as rich text. Paste into Teams (in a post, use the expanded Format box for long content).")


if __name__ == "__main__":
    main()
