"""Node.js のバージョンの照合を、手元の一覧と偽の node で試す。ネットワークには接続しない。"""
import json
import tempfile
import unittest
import urllib.request
from pathlib import Path
from unittest import mock

from embedded import extract, read_status, run

SOURCE = extract("install-runtime-collector.sh", "/usr/local/sbin/homelab-runtime-status")
INDEX = [
    {"version": "v26.1.0", "date": "2026-12-15", "security": False},
    {"version": "v24.10.1", "date": "2026-12-10", "security": True},
    {"version": "v24.9.0", "date": "2026-11-10", "security": True},
    {"version": "v18.20.8", "date": "2025-03-27", "security": True},
]


class RuntimeStatus(unittest.TestCase):
    def collect(self, *versions):
        with tempfile.TemporaryDirectory() as tmp:
            state = Path(tmp)
            (state / "node-index.json").write_text(json.dumps(INDEX))
            for version in versions:
                node = state / version / "bin" / "node"
                node.parent.mkdir(parents=True)
                node.write_text(f"#!/bin/sh\necho {version}\n")
                node.chmod(0o755)
            source = SOURCE.replace('GLOBS = ["/usr/bin/node", ', f'GLOBS = ["{state}/*/bin/node"] or [')
            source = source.replace("/proc/[0-9]*/exe", f"{state}/no-such-process")
            with mock.patch.object(urllib.request, "urlopen", side_effect=OSError("offline")):
                run(source, state)
            return read_status(state / "runtime-status")

    def test_latest_security_release_is_ok(self):
        self.assertEqual(self.collect("v24.10.1")["node_installed_outdated"], "0")

    def test_older_than_security_release_is_outdated(self):
        status = self.collect("v24.9.0")
        self.assertEqual(status["node_installed_outdated"], "1")
        self.assertIn("OUTDATED (fix v24.10.1)", status["node_detail"])

    def test_line_without_recent_release_is_end_of_life(self):
        self.assertIn("v18.20.8 EOL", self.collect("v18.20.8")["node_detail"])


if __name__ == "__main__":
    unittest.main()
