#!/usr/bin/env python3
"""Check the built website: addresses, links, foreign files, headings.

Reads the folder GitHub's Jekyll writes, not `docs/` itself. Prints one line
per fault and exits 1 if there is one.

    python3 Scripts/check-site.py _site
    python3 Scripts/check-site.py --self-test
"""
from __future__ import annotations

import posixpath
import re
import sys
import tempfile
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import unquote, urljoin, urlsplit

HOST = "reolens.io"
REPO = Path(__file__).resolve().parent.parent
SOURCE = "https://github.com/jestatsio/reolens/blob/main/"

# Addresses other places link to. They must never disappear.
ADDRESSES = [
    "/", "/cli", "/cli-mcp", "/remote-connectivity", "/docs/", "/docs/troubleshooting", "/FEATURES", "/ROADMAP",
    "/perf-baselines/", "/privacy", "/support", "/api/openapi.yaml", "/appcast.xml", "/assets/og.png",
]
HOME_ANCHORS = [
    "whats-new", "features", "cli", "screenshots", "download", "testflight",
    "install", "requirements",
]
# <link> kinds the browser doesn't load.
PASSIVE_LINKS = {"canonical", "alternate", "author", "license", "me", "next", "prev"}


class Page(HTMLParser):
    def __init__(self, text: str) -> None:
        super().__init__()
        self.ids: set[str] = {"", "top"}
        self.links: list[str] = []
        self.loads: list[str] = []
        self.css = ""
        self.headings: list[str] = []
        self.images_without_alt: list[str] = []
        self.script = ""
        self.inside = ""
        self.feed(text)
        self.close()

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        a = {name: value or "" for name, value in attrs}
        self.inside = tag
        self.css += a.get("style", "") + "\n"
        self.ids.add(a.get("id", ""))
        self.loads += [a[name] for name in ("src", "poster") if name in a]
        self.loads += [part.split()[0] for part in a.get("srcset", "").split(",") if part.strip()]
        if tag == "object":
            self.loads.append(a.get("data", ""))
        if tag == "a":
            self.ids.add(a.get("name", ""))
        if tag in ("a", "area"):
            self.links += [a["href"]] if "href" in a else []
        elif tag == "link" and set(a.get("rel", "").lower().split()) <= PASSIVE_LINKS:
            self.links.append(a.get("href", ""))
        else:  # stylesheets, icons, and pictures inside an svg
            self.loads += [a[name] for name in ("href", "xlink:href") if name in a]
        if tag == "img" and "alt" not in a:
            self.images_without_alt.append(a.get("src", ""))
        if tag in ("h1", "h2", "h3"):
            self.headings.append(tag)

    def handle_endtag(self, tag: str) -> None:
        self.inside = ""

    def handle_data(self, data: str) -> None:
        if self.inside == "style":
            self.css += data
        elif self.inside == "script":
            self.script += data


def css_loads(css: str) -> list[str]:
    css = re.sub(r"/\*.*?\*/", "", css, flags=re.S)
    return re.findall(r"""url\(\s*["']?([^"')]+)""", css, re.I) + re.findall(
        r"""@import\s*["']([^"']+)""", css, re.I)


def check(folder: Path) -> list[str]:
    # Compared as text: a Mac's disk ignores upper and lower case, the web doesn't.
    files = {"/" + p.relative_to(folder).as_posix(): p for p in folder.rglob("*") if p.is_file()}
    pages = {name: Page(p.read_text("utf-8")) for name, p in files.items() if name.endswith(".html")}
    faults: list[str] = []

    def find(path: str) -> str | None:
        """The file GitHub Pages serves for an address."""
        path = posixpath.normpath(path) + ("/" if path.endswith("/") and path != "/" else "")
        tries = [path + "index.html"] if path.endswith("/") else [path, path + ".html", path + "/index.html"]
        return next((name for name in tries if name in files), None)

    def follow(source: str, target: str, load: bool) -> None:
        url = urlsplit(urljoin(f"https://{HOST}{source}", target.strip()))
        if url.scheme not in ("http", "https"):
            return
        if url.hostname != HOST:
            if load:
                faults.append(f"{source}: loads from another host: {target}")
            elif target.startswith(SOURCE) and not source.startswith("/archive/"):
                file = unquote(urlsplit(target).path).split("/blob/main/", 1)[1]
                if not (REPO / file).exists():
                    faults.append(f"{source}: not in the repository: {target}")
            return
        found = find(unquote(url.path) or "/")
        if found is None:
            faults.append(f"{source}: leads nowhere: {target}")
        elif found.endswith(".md"):
            faults.append(f"{source}: leads to a raw file: {target}")
        elif found in pages and unquote(url.fragment) not in pages[found].ids:
            faults.append(f"{source}: no such anchor: {target}")

    def read_script(source: str, script: str) -> None:
        for address in re.findall(r"""https://[^\s"'`<>()\\]+""", script, re.I):
            if urlsplit(address).hostname != HOST:
                faults.append(f"{source}: address in a script: {address}")

    for address in ADDRESSES:
        if find(address) is None:
            faults.append(f"address is missing: {address}")
    if "/index.html" in pages:
        faults += [f"/index.html: anchor is missing: #{name}" for name in HOME_ANCHORS
                   if name not in pages["/index.html"].ids]

    for name, page in sorted(pages.items()):
        for target in page.loads + css_loads(page.css):
            follow(name, target, load=True)
        for target in page.links:
            follow(name, target, load=False)
        read_script(name, page.script)
        faults += [f"{name}: picture without alt: {src}" for src in page.images_without_alt]
        if page.headings.count("h1") > 1:
            faults.append(f"{name}: more than one h1")
        if "h3" in page.headings and "h2" not in page.headings[:page.headings.index("h3")]:
            faults.append(f"{name}: h3 before the first h2")
    for name in sorted(files):
        if name.endswith(".css"):
            for target in css_loads(files[name].read_text("utf-8")):
                follow(name, target, load=True)
        elif name.endswith(".js"):
            read_script(name, files[name].read_text("utf-8"))
    return faults


def self_test() -> None:
    def build(root: str, home: str, drop: str = "", script: str = "", archived: str = "") -> list[str]:
        folder = Path(tempfile.mkdtemp(dir=root))
        for address in ADDRESSES:
            path = address.strip("/")
            if address.endswith("/"):
                path = posixpath.join(path, "index.html")
            elif "." not in path:
                path += ".html"
            if address != drop:
                (folder / path).parent.mkdir(parents=True, exist_ok=True)
                (folder / path).write_text("<h1 id='a b'>x</h1>")
        (folder / "site.css").write_text("/* url(https://cdn.example/no.png) */ p { color: red }")
        (folder / "app.js").write_text(script)
        (folder / "notes.md").write_text("# x")
        (folder / "archive").mkdir()
        (folder / "archive/old.html").write_text(archived)
        if drop != "/":
            (folder / "index.html").write_text(home)
        return check(folder)

    good = "<h1>x</h1><h2>x</h2><h3>x</h3>" + "".join(f"<p id='{name}'></p>" for name in HOME_ANCHORS)
    good += """<link rel=stylesheet href=site.css><link rel=canonical href=https://reolens.io/>
        <img src=assets/og.png alt=''><a href=#cli></a><a href=/cli-mcp#a%20b></a><a href=perf-baselines></a>
        <a href=https://reolens.io/FEATURES></a><a href=https://other.example/></a><a href=mailto:a@b.example></a>
        <pre>&lt;img src=https://cdn.example/x.png&gt;</pre>"""
    # What each piece of a page must bring up, and nothing else.
    cases = [
        ("", []),
        ("<script src=https://cdn.example/x.js></script>", ["loads from another host"]),
        ("<script src=//cdn.example/x.js></script>", ["loads from another host"]),
        ("<link rel=stylesheet href=https://cdn.example/x.css>", ["loads from another host"]),
        ("<link rel='preconnect' href=https://cdn.example>", ["loads from another host"]),
        ("<img alt='' src=assets/og.png srcset='assets/og.png 1x, https://cdn.example/x.png 2x'>",
         ["loads from another host"]),
        ("<style>p { background: url('https://cdn.example/x.png') }</style>", ["loads from another host"]),
        ("<style>@import 'https://cdn.example/x.css';</style>", ["loads from another host"]),
        ("<p style='background: url(https://cdn.example/x.png)'>", ["loads from another host"]),
        ("<img alt='' src=gone.png>", ["leads nowhere"]),
        ("<a href=/gone></a>", ["leads nowhere"]),
        ("<a href=/features></a>", ["leads nowhere"]),  # the page is /FEATURES
        ("<a href=../README.md></a>", ["leads nowhere"]),
        ("<a href=#gone></a>", ["no such anchor"]),
        ("<a href=/cli-mcp#gone></a>", ["no such anchor"]),
        ("<img src=assets/og.png>", ["picture without alt"]),
        ("<h1>y</h1>", ["more than one h1"]),
        (f"<a href={SOURCE}README.md></a><a href={SOURCE}docs/api/#x></a>", []),
        (f"<a href={SOURCE}gone.md></a>", ["not in the repository"]),
        (f"<a href={SOURCE}README.md:40></a>", ["not in the repository"]),
        ("<a href=/notes.md></a>", ["leads to a raw file"]),
        ("<script>fetch('https://reolens.io/x')</script>", []),
        ("<script>fetch('https://cdn.example/x')</script>", ["address in a script"]),
    ]
    with tempfile.TemporaryDirectory() as root:
        for extra, expected in cases:
            faults = build(root, good + extra)
            assert len(faults) == len(expected) and all(e in f for e, f in zip(expected, faults)), (extra, faults)
        assert build(root, good, script="'https://cdn.example/x'") == ["/app.js: address in a script: https://cdn.example/x"]
        gone = f"<a href={SOURCE}gone.md></a>"
        assert build(root, good, archived=gone) == []
        assert build(root, "<h3>x</h3>" + good) == ["/index.html: h3 before the first h2"]
        for address in ADDRESSES:
            assert f"address is missing: {address}" in build(root, good, drop=address), address
        for anchor in HOME_ANCHORS:
            faults = build(root, good.replace(f"id='{anchor}'", ""))
            assert f"/index.html: anchor is missing: #{anchor}" in faults, (anchor, faults)
    print("self-test passed")


if __name__ == "__main__":
    if sys.argv[1:] == ["--self-test"]:
        self_test()
    elif len(sys.argv) == 2 and Path(sys.argv[1]).is_dir():
        found = check(Path(sys.argv[1]))
        print("\n".join(found) or "no faults")
        sys.exit(1 if found else 0)
    else:
        sys.exit(__doc__)
