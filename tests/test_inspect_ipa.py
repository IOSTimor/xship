"""IPA inspector tests using synthetic valid .ipa zip fixtures."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
import zipfile

REPO = Path(__file__).resolve().parents[1]
INSTALLER = REPO / 'scripts/install.sh'

INFO_PLIST = '''<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDisplayName</key>
  <string>DemoShip</string>
  <key>CFBundleIdentifier</key>
  <string>com.example.demoship</string>
  <key>CFBundleShortVersionString</key>
  <string>2.2.0</string>
  <key>CFBundleVersion</key>
  <string>108</string>
  <key>MinimumOSVersion</key>
  <string>15.0</string>
  <key>CFBundleExecutable</key>
  <string>DemoShip</string>
  <key>APIBaseURL</key>
  <string>https://api.prod.mycorp.com/v2</string>
  <key>NSAppTransportSecurity</key>
  <dict>
    <key>NSExceptionDomains</key>
    <dict>
      <key>legacy.mycorp.com</key>
      <dict/>
      <key>https://api.prod.mycorp.com/api/v2/</key>
      <dict/>
      <key>wss://ws-uat.mycorp.com</key>
      <dict/>
    </dict>
  </dict>
</dict>
</plist>
'''

PROVISION_XML = '''\x30\x82fake-cms-header<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Name</key>
  <string>DemoShip AppStore Profile</string>
  <key>TeamName</key>
  <string>MyCorp Inc.</string>
  <key>TeamIdentifier</key>
  <array>
    <string>TEAM998877</string>
  </array>
  <key>ExpirationDate</key>
  <date>2027-06-01T00:00:00Z</date>
  <key>Entitlements</key>
  <dict>
    <key>aps-environment</key>
    <string>production</string>
    <key>get-task-allow</key>
    <false/>
  </dict>
</dict>
</plist>trailer-bytes'''


class InspectIpaTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='xship-inspect-')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.ipa = self.root / 'DemoShip.ipa'
        with zipfile.ZipFile(self.ipa, 'w') as zf:
            zf.writestr('Payload/DemoShip.app/Info.plist', INFO_PLIST)
            zf.writestr('Payload/DemoShip.app/embedded.mobileprovision', PROVISION_XML.encode('utf-8'))
            zf.writestr(
                'Payload/DemoShip.app/flutter_assets/config.json',
                json.dumps({
                    'api': 'https://gateway.mycorp.com/api',
                    'dev': 'https://dev-api.mycorp.com/debug',
                    'noise': 'https://www.apple.com/DTDs/PropertyList-1.0.dtd',
                }),
            )
            zf.writestr(
                'Payload/DemoShip.app/DemoShip',
                b'\x00\x01binary\x00https://cdn.mycorp.com/static\x00https://www.w3.org/2000/svg\x00',
            )
        self.env = dict(os.environ, SCRIPT_NAME_OVERRIDE='xship')

    def run_inspect(self, *args):
        return subprocess.run(
            ['bash', str(INSTALLER), 'inspect', *map(str, args)],
            cwd=self.root,
            env=self.env,
            text=True,
            capture_output=True,
            timeout=30,
        )

    def test_inspect_prints_version_signing_and_filtered_domains(self):
        result = self.run_inspect(self.ipa)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('App Name:     DemoShip', result.stdout)
        self.assertIn('Bundle ID:    com.example.demoship', result.stdout)
        self.assertIn('Version:      2.2.0 (108)', result.stdout)
        self.assertIn('APS Env:      production', result.stdout)
        self.assertIn('Info.plist URLs:', result.stdout)
        self.assertIn('APIBaseURL: https://api.prod.mycorp.com/v2', result.stdout)
        self.assertIn('[DEV/TEST]', result.stdout)
        self.assertIn('[UAT/STAGING]', result.stdout)
        self.assertIn('[PROD/OTHER]', result.stdout)
        for domain in ['api.prod.mycorp.com', 'gateway.mycorp.com', 'dev-api.mycorp.com', 'ws-uat.mycorp.com', 'cdn.mycorp.com', 'legacy.mycorp.com']:
            self.assertIn(domain, result.stdout)
        # Full URLs should not leak into Domains section or default non-verbose output
        self.assertNotIn('    - https://', result.stdout)
        self.assertNotIn('    - wss://', result.stdout)
        self.assertNotIn('URLs (', result.stdout)
        self.assertIn('--verbose', result.stdout)
        self.assertNotIn('www.apple.com', result.stdout)
        self.assertNotIn('www.w3.org', result.stdout)

        verbose = self.run_inspect(self.ipa, '--verbose')
        self.assertEqual(verbose.returncode, 0, verbose.stderr)
        self.assertIn('URLs (', verbose.stdout)
        self.assertIn('https://gateway.mycorp.com/api', verbose.stdout)

    def test_json_output_and_all_domains(self):
        result = self.run_inspect(self.ipa, '--json', '--all-domains')
        self.assertEqual(result.returncode, 0, result.stderr)
        data = json.loads(result.stdout)
        self.assertEqual(data['version'], '2.2.0')
        self.assertEqual(data['build_number'], '108')
        self.assertEqual(data['signing']['team_id'], 'TEAM998877')
        self.assertIn('www.apple.com', data['domains'])

    def test_forbid_and_expect_host_guards(self):
        result = self.run_inspect(self.ipa, '--forbid-host', 'dev-api.mycorp.com')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('Forbidden host detected', result.stderr)

        result = self.run_inspect(self.ipa, '--expect-host', 'api.prod.mycorp.com')
        self.assertEqual(result.returncode, 0, result.stderr)

        result = self.run_inspect(self.ipa, '--expect-host', 'missing.mycorp.com')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('Expected host NOT found', result.stderr)

    def test_help_works_without_ipa(self):
        result = self.run_inspect('--help')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('Usage: xship inspect', result.stdout)

    def test_apk_inspect_diff_and_ios_store_warnings(self):
        ios_json = self.run_inspect(self.ipa, '--json')
        self.assertEqual(ios_json.returncode, 0, ios_json.stderr)
        ios_data = json.loads(ios_json.stdout)
        self.assertTrue(any('PrivacyInfo.xcprivacy' in w for w in ios_data['warnings']))

        apk = self.root / 'DemoAndroid.apk'
        with zipfile.ZipFile(apk, 'w') as zf:
            zf.writestr(
                'AndroidManifest.xml',
                '<manifest package="com.example.android" versionName="1.3.0" versionCode="22" usesCleartextTraffic="true"/>',
            )
            zf.writestr('assets/config.json', '{"api":"https://api.prod.mycorp.com/v1","dev":"https://dev-api.mycorp.com"}')
        apk_res = self.run_inspect(apk, '--json')
        self.assertEqual(apk_res.returncode, 0, apk_res.stderr)
        apk_data = json.loads(apk_res.stdout)
        self.assertEqual(apk_data['type'], 'apk')
        self.assertEqual(apk_data['package_name'], 'com.example.android')
        self.assertIn('api.prod.mycorp.com', apk_data['domains'])
        self.assertTrue(any('usesCleartextTraffic' in w for w in apk_data['warnings']))

        ipa_v2 = self.root / 'DemoShipV2.ipa'
        with zipfile.ZipFile(ipa_v2, 'w') as zf:
            zf.writestr('Payload/DemoShip.app/Info.plist', INFO_PLIST)
            zf.writestr('Payload/DemoShip.app/new_asset.bin', b'Z' * 8192)
        diff_res = self.run_inspect('--diff', self.ipa, ipa_v2, '--json')
        self.assertEqual(diff_res.returncode, 0, diff_res.stderr)
        diff_data = json.loads(diff_res.stdout)
        self.assertTrue(any(item['path'].endswith('new_asset.bin') for item in diff_data['top_growth']))


if __name__ == '__main__':
    unittest.main(verbosity=2)
