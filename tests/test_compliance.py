import json
import os
import stat
import subprocess
import tempfile
import unittest
import zipfile
from pathlib import Path


REPO = Path(__file__).resolve().parents[1]
INSTALLER = REPO / 'scripts' / 'install.sh'


class ComplianceTests(unittest.TestCase):
    def run_compliance(self, *args, env=None):
        return subprocess.run(
            ['bash', str(INSTALLER), 'compliance', *args],
            cwd=str(REPO),
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )

    def test_ios_project_detects_store_blockers_and_warnings(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            (root / 'DemoApp.xcodeproj').mkdir()
            app_dir = root / 'DemoApp'
            app_dir.mkdir()
            (app_dir / 'Info.plist').write_text(
                '''<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key>
  <string>com.example.demo</string>
  <key>NSCameraUsageDescription</key>
  <string>TODO</string>
  <key>NSAppTransportSecurity</key>
  <dict>
    <key>NSAllowsArbitraryLoads</key>
    <true/>
  </dict>
  <key>SKAdNetworkItems</key>
  <array/>
</dict>
</plist>
''',
                encoding='utf-8',
            )

            res = self.run_compliance(str(root), '--json')
            self.assertEqual(res.returncode, 1)
            report = json.loads(res.stdout)
            self.assertEqual(report['verdict'], 'BLOCKED')
            ids = {f['id'] for f in report['findings']}
            self.assertIn('IOS-PRIVACY-MANIFEST', ids)
            self.assertIn('IOS-USAGE-DESC-EMPTY', ids)
            self.assertIn('IOS-ATS-ARBITRARY-LOADS', ids)
            self.assertIn('IOS-ATT-MISSING-DESC', ids)
            self.assertIn('IOS-ENCRYPTION-EXEMPT', ids)
            self.assertIn('IOS-PLACEHOLDER-ID', ids)

    def test_android_project_detects_target_sdk_debuggable_and_high_risk_perms(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            manifest_dir = root / 'app' / 'src' / 'main'
            manifest_dir.mkdir(parents=True)
            (manifest_dir / 'AndroidManifest.xml').write_text(
                '''<manifest xmlns:android="http://schemas.android.com/apk/res/android">
  <uses-permission android:name="android.permission.MANAGE_EXTERNAL_STORAGE" />
  <application
    android:debuggable="true"
    android:usesCleartextTraffic="true"
    android:allowBackup="true" />
</manifest>
''',
                encoding='utf-8',
            )
            (root / 'app' / 'build.gradle').write_text(
                '''android {
  defaultConfig {
    applicationId "com.example.testapp"
    targetSdkVersion 33
  }
}
''',
                encoding='utf-8',
            )

            res = self.run_compliance(str(root), '--platform', 'android', '--json')
            self.assertEqual(res.returncode, 1)
            report = json.loads(res.stdout)
            self.assertEqual(report['verdict'], 'BLOCKED')
            ids = {f['id'] for f in report['findings']}
            self.assertIn('AND-TARGET-SDK', ids)
            self.assertIn('AND-DEBUGGABLE', ids)
            self.assertIn('AND-CLEARTEXT-TRAFFIC', ids)
            self.assertIn('AND-HIGH-RISK-PERMS', ids)
            self.assertIn('AND-ALLOW-BACKUP', ids)
            self.assertIn('AND-PACKAGE-PLACEHOLDER', ids)

    def test_cross_platform_payment_account_deletion_sdk_and_secret_rules(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            (root / 'ios' / 'Runner').mkdir(parents=True)
            (root / 'lib').mkdir()
            (root / 'pubspec.yaml').write_text(
                '''name: my_app
dependencies:
  flutter_stripe: ^10.0.0
  appsflyer_sdk: ^6.14.0
  firebase_analytics: ^11.0.0
''',
                encoding='utf-8',
            )
            (root / 'ios' / 'Runner' / 'Info.plist').write_text(
                '''<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>com.acme.shop</string>
  <key>ITSAppUsesNonExemptEncryption</key><false/>
</dict></plist>
''',
                encoding='utf-8',
            )
            (root / 'ios' / 'Runner' / 'PrivacyInfo.xcprivacy').write_text(
                '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict/></plist>',
                encoding='utf-8',
            )
            (root / 'lib' / 'auth.dart').write_text(
                'Future<void> signUp() async { FirebaseAuth.instance.createUserWithEmailAndPassword(); }\n',
                encoding='utf-8',
            )
            (root / 'env.json').write_text(
                '{"api": "http://192.168.1.55:3000", "key": "sk_live_1234567890abcdef1234"}\n',
                encoding='utf-8',
            )

            res = self.run_compliance(str(root), '--platform', 'ios', '--json')
            self.assertEqual(res.returncode, 1)
            report = json.loads(res.stdout)
            ids = {f['id'] for f in report['findings']}
            self.assertIn('COMMON-EXTERNAL-PAYMENT', ids)
            self.assertIn('COMMON-ACCOUNT-DELETION', ids)
            self.assertIn('COMMON-THIRD-PARTY-SDK', ids)
            self.assertIn('COMMON-LOCAL-ENDPOINT', ids)
            self.assertIn('COMMON-HARDCODED-SECRET', ids)
            self.assertIn('IOS-ATT-MISSING-DESC', ids)
            self.assertIn('AppsFlyer', report['detected_sdks'])

    def test_clean_dual_platform_project_returns_clear(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            (root / 'ios' / 'Runner').mkdir(parents=True)
            (root / 'android' / 'app' / 'src' / 'main').mkdir(parents=True)
            (root / 'lib').mkdir()

            (root / 'ios' / 'Runner' / 'PrivacyInfo.xcprivacy').write_text(
                '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict/></plist>',
                encoding='utf-8',
            )
            (root / 'ios' / 'Runner' / 'Info.plist').write_text(
                '''<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>com.acme.cleanapp</string>
  <key>NSCameraUsageDescription</key><string>Used to scan QR codes for office check-in.</string>
  <key>ITSAppUsesNonExemptEncryption</key><false/>
</dict></plist>
''',
                encoding='utf-8',
            )
            (root / 'android' / 'app' / 'src' / 'main' / 'AndroidManifest.xml').write_text(
                '<manifest xmlns:android="http://schemas.android.com/apk/res/android">'
                '<application android:allowBackup="false" /></manifest>',
                encoding='utf-8',
            )
            (root / 'android' / 'app' / 'build.gradle').write_text(
                'android { defaultConfig { applicationId "com.acme.cleanapp"\n targetSdk 35 } }\n',
                encoding='utf-8',
            )
            (root / 'lib' / 'account.dart').write_text(
                'void signUp() {} void deleteAccount() {}\n',
                encoding='utf-8',
            )

            res = self.run_compliance(str(root), '--strict', '--json')
            self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
            report = json.loads(res.stdout)
            self.assertEqual(report['verdict'], 'CLEAR')
            self.assertEqual(report['findings'], [])

    def test_ipa_and_apk_package_compliance_and_strict_mode(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            ipa_path = root / 'Demo.ipa'
            with zipfile.ZipFile(ipa_path, 'w') as zf:
                zf.writestr(
                    'Payload/Demo.app/Info.plist',
                    '''<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>com.acme.demo</string>
  <key>ITSAppUsesNonExemptEncryption</key><false/>
</dict></plist>''',
                )
                zf.writestr(
                    'Payload/Demo.app/embedded.mobileprovision',
                    '''prefix<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>Entitlements</key>
  <dict><key>get-task-allow</key><true/></dict>
</dict></plist>suffix''',
                )
                zf.writestr('Payload/Demo.app/config.json', '{"base":"http://localhost:3000"}')

            res = self.run_compliance(str(ipa_path), '--json')
            self.assertEqual(res.returncode, 1)
            report = json.loads(res.stdout)
            ids = {f['id'] for f in report['findings']}
            self.assertIn('IOS-DEBUG-ENTITLEMENT', ids)
            self.assertIn('IOS-PRIVACY-MANIFEST', ids)
            self.assertIn('COMMON-LOCAL-ENDPOINT', ids)

            apk_path = root / 'Demo.apk'
            with zipfile.ZipFile(apk_path, 'w') as zf:
                zf.writestr(
                    'AndroidManifest.xml',
                    '<manifest><uses-permission android:name="android.permission.READ_SMS"/>'
                    '<application android:usesCleartextTraffic="true"/></manifest>',
                )

            warn_ok = self.run_compliance(str(apk_path), '--json')
            self.assertEqual(warn_ok.returncode, 0, warn_ok.stdout + warn_ok.stderr)
            self.assertEqual(json.loads(warn_ok.stdout)['verdict'], 'WARN')

            warn_strict = self.run_compliance(str(apk_path), '--strict', '--json')
            self.assertEqual(warn_strict.returncode, 1)

    def test_fluwx_not_flagged_as_alipay_and_aapt2_found_via_android_home(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            (root / 'ios' / 'Runner').mkdir(parents=True)
            (root / 'pubspec.yaml').write_text(
                'name: social_app\ndependencies:\n  fluwx: ^4.5.0\n',
                encoding='utf-8',
            )
            (root / 'ios' / 'Runner' / 'PrivacyInfo.xcprivacy').write_text(
                '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict/></plist>',
                encoding='utf-8',
            )
            (root / 'ios' / 'Runner' / 'Info.plist').write_text(
                '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>'
                '<key>CFBundleIdentifier</key><string>com.acme.social</string>'
                '<key>ITSAppUsesNonExemptEncryption</key><false/>'
                '</dict></plist>',
                encoding='utf-8',
            )

            res = self.run_compliance(str(root), '--platform', 'ios', '--json')
            self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
            report = json.loads(res.stdout)
            ids = {f['id'] for f in report['findings']}
            self.assertNotIn('COMMON-EXTERNAL-PAYMENT', ids)
            self.assertIn('WechatOpenSDK', report['detected_sdks'])

            # Mock ANDROID_HOME/build-tools/35.0.0/aapt2 not in PATH
            android_home = root / 'android-sdk'
            bt_dir = android_home / 'build-tools' / '35.0.0'
            bt_dir.mkdir(parents=True)
            aapt2 = bt_dir / 'aapt2'
            aapt2.write_text(
                "#!/bin/bash\n"
                "echo \"package: name='com.example.mock' versionCode='1' versionName='1.0'\"\n"
                "echo \"targetSdkVersion:'33'\"\n"
                "echo \"application-debuggable\"\n",
                encoding='utf-8',
            )
            aapt2.chmod(aapt2.stat().st_mode | stat.S_IEXEC)

            apk_path = root / 'BinaryManifest.apk'
            with zipfile.ZipFile(apk_path, 'w') as zf:
                zf.writestr('AndroidManifest.xml', b'\x03\x00\x08\x00binary-axml')

            env = os.environ.copy()
            env['ANDROID_HOME'] = str(android_home)
            apk_res = self.run_compliance(str(apk_path), '--json', env=env)
            self.assertEqual(apk_res.returncode, 1)
            apk_report = json.loads(apk_res.stdout)
            apk_ids = {f['id'] for f in apk_report['findings']}
            self.assertIn('AND-TARGET-SDK', apk_ids)
            self.assertIn('AND-DEBUGGABLE', apk_ids)
            self.assertIn('AND-PACKAGE-PLACEHOLDER', apk_ids)


if __name__ == '__main__':
    unittest.main()
