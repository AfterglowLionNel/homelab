"""ops/guest/ のシェルスクリプトに埋め込んだ Python を取り出し、保存先を一時フォルダーに変えて実行する。"""
import re
from pathlib import Path

GUEST = Path(__file__).resolve().parents[2] / "ops" / "guest"


def extract(script: str, target: str) -> str:
    """`cat > <target> <<'PY'` から `PY` までの中身を返す。"""
    text = (GUEST / script).read_text(encoding="utf-8")
    match = re.search(rf"^cat > {re.escape(target)} <<'PY'\n(.*?)^PY$", text, re.S | re.M)
    if not match:
        raise LookupError(f"{script} に {target} がありません")
    return match.group(1)


def run(source: str, state_dir: Path) -> None:
    exec(compile(source.replace("/var/lib/homelab", str(state_dir)), "embedded", "exec"), {"__name__": "__main__"})


def read_status(path: Path) -> dict:
    return dict(line.split("=", 1) for line in path.read_text(encoding="utf-8").splitlines())
