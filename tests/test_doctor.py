"""xship doctor environment check tests."""
from datetime import datetime, timedelta, timezone
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

REPO = Path(__file__).resolve().parents[1]
INSTALLER = REPO / 'scripts/install.sh'


class DoctorTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='xship-doctor-')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.apps_dir = self.root / 'Applications'
        (self.apps_dir / 'Xcode-26.app' / 'Contents' / 'Developer').mkdir(parents=True)
        self.profiles_dir = self.root / 'Profiles'
        self.profiles_dir.mkdir()
        self.env = {
            k: v for k, v in os.environ.items()
            if not k.startswith(('PGYER_', 'XSHIP_NOTIFY', 'XSHIP_FEISHU', 'XSHIP_BARK'))
        }
        self.env.update({
            'SCRIPT_NAME_OVERRIDE': 'xship',
            'XSHIP_XCODE_APPS_DIR': str(self.apps_dir),
            'XSHIP_PROFILES_DIR': str(self.profiles_dir),
            'PGYER_API_KEY': 'work:abcd111122223333wxyz',
            'XSHIP_BARK_URL': 'https://api.day.app/barksecret9999',
        })

    def write_profile(self, filename, name, delta_days):
        exp = (datetime.now(timezone.utc) + timedelta(days=delta_days)).strftime('%Y-%m-%dT%H:%M:%SZ')
        xml = f'''<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>Name</key><string>{name}</string>
  <key>ExpirationDate</key><date>{exp}</date>
</dict></plist>'''
        (self.profiles_dir / filename).write_bytes(b'CMS' + xml.encode('utf-8') + b'END')

    def test_doctor_help_and_json_report_with_expiring_profile(self):
        hlp = subprocess.run(
            ['bash', str(INSTALLER), 'doctor', '--help'],
            cwd=self.root, env=self.env, text=True, capture_output=True, check=False,
        )
        self.assertEqual(hlp.returncode, 0, hlp.stderr)
        self.assertIn('Usage: xship doctor', hlp.stdout)

        self.write_profile('soon.mobileprovision', 'SoonExpiringProfile', 10)
        res = subprocess.run(
            ['bash', str(INSTALLER), 'doctor', str(self.root), '--json', '--warn-days', '30'],
            cwd=self.root, env=self.env, text=True, capture_output=True, check=False,
        )
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        data = json.loads(res.stdout)
        by_name = {c['name']: c for c in data['checks']}
        self.assertEqual(by_name['Xcode']['status'], 'ok')
        self.assertEqual(by_name['Profiles']['status'], 'warn')
        self.assertIn('SoonExpiringProfile', by_name['Profiles']['detail'])
        self.assertEqual(by_name['Pgyer API Key']['status'], 'ok')
        self.assertIn('abcd...wxyz', by_name['Pgyer API Key']['detail'])
        self.assertNotIn('abcd111122223333wxyz', res.stdout)
        self.assertNotIn('barksecret9999', res.stdout)

        strict = subprocess.run(
            ['bash', str(INSTALLER), 'doctor', str(self.root), '--strict'],
            cwd=self.root, env=self.env, text=True, capture_output=True, check=False,
        )
        self.assertNotEqual(strict.returncode, 0)

    def test_doctor_extracts_clean_version_lines_from_noisy_tool_output(self):
        script = (
            f"require {json.dumps(str(REPO / 'scripts/doctor.rb'))}; "
            "flutter_out = \"┌──────────────────────────┐\\n│ A new version of Flutter │\\n└──────────────────────────┘\\nFlutter 3.24.5 • channel stable\\n\"; "
            "fastlane_out = \"fastlane installation at path:\\n/opt/homebrew/bin/fastlane\\n-----------------------------\\nfastlane 2.225.0\\n\"; "
            "puts JSON.generate(flutter: XshipDoctor.extract_version_line(flutter_out), fastlane: XshipDoctor.extract_version_line(fastlane_out))"
        )
        res = subprocess.run(
            ['ruby', '-e', script],
            cwd=self.root, env=self.env, text=True, capture_output=True, check=False,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        parsed = json.loads(res.stdout)
        self.assertEqual(parsed['flutter'], 'Flutter 3.24.5 • channel stable')
        self.assertEqual(parsed['fastlane'], 'fastlane 2.225.0')


if __name__ == '__main__':
    unittest.main()
