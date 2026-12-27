"""脆弱性の集計を、Trivy の結果を模した JSON で試す。"""
import json
import os
import re
import tempfile
import unittest
from pathlib import Path

from embedded import extract, read_status, run

SOURCE = extract("install-trivy-client.sh", "/usr/local/sbin/homelab-trivy-summarize")
RUNNING = re.match(r"\d+\.\d+\.\d+(-\d+)?", os.uname().release).group(0)


def vuln(cve, pkg, severity="HIGH", fixed="", **extra):
    return {"VulnerabilityID": cve, "PkgName": pkg, "InstalledVersion": "1.0", "FixedVersion": fixed, "Severity": severity, **extra}


class TrivySummarize(unittest.TestCase):
    def summarize(self, os_result, exit_lines=("os=0",), **others):
        with tempfile.TemporaryDirectory() as tmp:
            state = Path(tmp)
            (state / "trivy").mkdir()
            (state / "trivy" / "exit.txt").write_text("\n".join(exit_lines) + "\n")
            for name, result in {"os": os_result, **others}.items():
                text = result if isinstance(result, str) else json.dumps(result)
                (state / "trivy" / f"{name.replace('_', '-')}.json").write_text(text)
            run(SOURCE, state)
            return read_status(state / "trivy-status")

    @staticmethod
    def ubuntu(*vulns):
        return {"Metadata": {"OS": {"Family": "ubuntu"}}, "Results": [{"Target": "ubuntu", "Vulnerabilities": list(vulns)}]}

    def test_unknown_os_is_an_error_not_zero(self):
        status = self.summarize({"Metadata": {}, "Results": []})
        self.assertEqual(status["total"], "0")
        self.assertEqual(status["scan_errors"], "1")

    def test_known_os_without_findings_is_not_an_error(self):
        self.assertEqual(self.summarize(self.ubuntu())["scan_errors"], "0")

    def test_broken_result_and_failed_scan_are_errors(self):
        status = self.summarize(self.ubuntu(), exit_lines=("os=0", "app-1=1 /opt/app"), app_1="{")
        self.assertEqual(status["scan_errors"], "2")

    def test_counts_fixable_separately_and_ignores_duplicates(self):
        openssl = vuln("CVE-1", "openssl", fixed="1.1")
        status = self.summarize(self.ubuntu(openssl, openssl, vuln("CVE-2", "zlib", "CRITICAL")))
        self.assertEqual((status["total"], status["high"], status["fixable_high"]), ("2", "1", "1"))
        self.assertEqual((status["critical"], status["fixable_critical"], status["unfixed"]), ("1", "0", "1"))

    def test_kernel_is_counted_apart_and_old_kernel_is_skipped(self):
        status = self.summarize(self.ubuntu(
            vuln("CVE-1", "linux-libc-dev"),
            vuln("CVE-1", "linux-image-1.2.3-4-generic"),
            vuln("CVE-2", "openssl")))
        self.assertEqual((status["total"], status["kernel_total"], status["kernel_old_pkgs"]), ("1", "1", "1"))

    def test_cvss_prefers_nvd_v3(self):
        cvss = {"ghsa": {"V3Score": 5.0}, "nvd": {"V2Score": 4.0, "V3Score": 9.8}}
        status = self.summarize(self.ubuntu(vuln("CVE-1", "openssl", fixed="1.1", CVSS=cvss)))
        self.assertEqual((status["max_cvss"], status["cvss9"]), ("9.8", "1"))


if __name__ == "__main__":
    unittest.main()
