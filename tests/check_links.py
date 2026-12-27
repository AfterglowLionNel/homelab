"""Markdown の相対リンクと見出しへのリンクが切れていないかを調べる。"""
import re
import sys
import unicodedata
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
FENCE = re.compile(r"^```.*?^```", re.S | re.M)


def anchors(path: Path) -> set[str]:
    """GitHub が見出しに付ける id。小文字にし、記号を除き、空白をハイフンにする。"""
    ids = set()
    for heading in re.findall(r"^#{1,6} +(.+?)\s*$", FENCE.sub("", path.read_text(encoding="utf-8")), re.M):
        text = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", heading).lower()
        kept = "".join(c for c in text if c in " -_" or unicodedata.category(c)[0] in "LNM")
        ids.add(kept.replace(" ", "-"))
    return ids


def main() -> int:
    broken = 0
    for page in sorted(ROOT.rglob("*.md")):
        for link in re.findall(r"\]\(([^)\s]+)\)", FENCE.sub("", page.read_text(encoding="utf-8"))):
            if re.match(r"[a-z]+:", link):
                continue
            target, _, fragment = link.partition("#")
            path = (page.parent / target).resolve() if target else page
            if not path.exists() or (fragment and fragment not in anchors(path)):
                broken += 1
                print(f"{page.relative_to(ROOT)}: {link}")
    print(f"リンク切れ {broken} 件")
    return 1 if broken else 0


if __name__ == "__main__":
    sys.exit(main())
