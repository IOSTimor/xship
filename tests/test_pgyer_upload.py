"""Pgyer (蒲公英) uploader and build/flutter integration tests."""
import json
import os
from pathlib import Path
import stat
import subprocess
import tempfile
import textwrap
import unittest

REPO = Path(__file__).resolve().parents[1]
INSTALLER = REPO / 'scripts/install.sh'
UPLOADER = REPO / 'scripts/upload_pgyer.rb'


class PgyerUploadTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='xship-pgyer-')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.ipa = self.root / 'DemoApp.ipa'
        self.ipa.write_bytes(b'PK\x03\x04' + (b'A' * 4096))

        self.env = {
            k: v for k, v in os.environ.items()
            if not k.startswith(('PGYER_', 'XSHIP_NOTIFY', 'XSHIP_FEISHU', 'XSHIP_BARK'))
        }
        self.env['SCRIPT_NAME_OVERRIDE'] = 'xship'
        self.env['XSHIP_HISTORY_FILE'] = str(self.root / 'history.jsonl')

    def run_cli(self, *args, env=None, cwd=None):
        run_env = dict(self.env)
        if env:
            run_env.update(env)
        return subprocess.run(
            ['bash', str(INSTALLER), *map(str, args)],
            cwd=cwd or self.root,
            env=run_env,
            text=True,
            capture_output=True,
            check=False,
        )

    def test_help_and_top_level_usage(self):
        top = self.run_cli('--help')
        self.assertEqual(top.returncode, 0, top.stderr)
        self.assertIn('xship pgyer <IPA_OR_APK_PATH> [options]', top.stdout)

        sub = self.run_cli('pgyer', '--help')
        self.assertEqual(sub.returncode, 0, sub.stderr)
        self.assertIn('Usage: xship pgyer <IPA_OR_APK_PATH> [options]', sub.stdout)
        self.assertIn('--api-key', sub.stdout)

    def test_validation_errors(self):
        missing_ipa = self.run_cli('pgyer', str(self.root / 'missing.ipa'), '--api-key', 'secret-key', '--dry-run')
        self.assertNotEqual(missing_ipa.returncode, 0)
        self.assertIn('Package file not found', missing_ipa.stderr)

        missing_key = self.run_cli('pgyer', str(self.ipa), '--dry-run')
        self.assertNotEqual(missing_key.returncode, 0)
        self.assertIn('Pgyer API key not found', missing_key.stderr)

        missing_pw = self.run_cli('pgyer', str(self.ipa), '--api-key', 'secret-key', '--install-type', 'password', '--dry-run')
        self.assertNotEqual(missing_pw.returncode, 0)
        self.assertIn('requires --password', missing_pw.stderr)

        bad_type = self.run_cli('pgyer', str(self.ipa), '--api-key', 'secret-key', '--install-type', '9', '--dry-run')
        self.assertNotEqual(bad_type.returncode, 0)
        self.assertIn('Invalid install type', bad_type.stderr)

        empty_ipa = self.root / 'Empty.ipa'
        empty_ipa.write_bytes(b'')
        empty_res = self.run_cli('pgyer', str(empty_ipa), '--api-key', 'secret-key', '--dry-run')
        self.assertNotEqual(empty_res.returncode, 0)
        self.assertIn('Package file is empty', empty_res.stderr)

        bad_ext = self.root / 'app.aab'
        bad_ext.write_bytes(b'PK\x03\x04dummy')
        ext_res = self.run_cli('pgyer', str(bad_ext), '--api-key', 'secret-key', '--dry-run')
        self.assertNotEqual(ext_res.returncode, 0)
        self.assertIn('Unsupported package file', ext_res.stderr)

        bad_url = self.run_cli('pgyer', str(self.ipa), '--api-key', 'secret-key', '--api-base', 'ftp://invalid.example')
        self.assertNotEqual(bad_url.returncode, 0)
        self.assertIn('Invalid URL for --api-base', bad_url.stderr)

    def test_api_key_precedence_and_redaction(self):
        fastlane_dir = self.root / 'fastlane'
        fastlane_dir.mkdir()
        (fastlane_dir / '.env').write_text('export PGYER_API_KEY="dotenv-secret-123"\n', encoding='utf-8')

        # 1. Reads from fastlane/.env when no env var or CLI flag
        res_dotenv = self.run_cli('pgyer', str(self.ipa), '--dry-run')
        self.assertEqual(res_dotenv.returncode, 0, res_dotenv.stderr)
        self.assertIn(f'API Key: (set via {fastlane_dir / ".env"})', res_dotenv.stdout)
        self.assertNotIn('dotenv-secret-123', res_dotenv.stdout + res_dotenv.stderr)

        # 2. ENV overrides fastlane/.env
        res_env = self.run_cli('pgyer', str(self.ipa), '--dry-run', env={'PGYER_API_KEY': 'env-secret-456'})
        self.assertEqual(res_env.returncode, 0, res_env.stderr)
        self.assertIn('API Key: (set via env)', res_env.stdout)
        self.assertNotIn('env-secret-456', res_env.stdout + res_env.stderr)

        # 3. CLI flag overrides ENV
        res_cli = self.run_cli(
            'pgyer', str(self.ipa), '--api-key', 'cli-secret-789', '--dry-run',
            env={'PGYER_API_KEY': 'env-secret-456'},
        )
        self.assertEqual(res_cli.returncode, 0, res_cli.stderr)
        self.assertIn('API Key: (set via cli)', res_cli.stdout)
        self.assertNotIn('cli-secret-789', res_cli.stdout + res_cli.stderr)

    def test_streaming_upload_polling_and_progress_output(self):
        record_file = self.root / 'requests.json'
        harness = self.root / 'run_mocked_upload.rb'
        harness.write_text(textwrap.dedent(f'''\
            require 'json'
            require 'net/http'
            require {str(UPLOADER)!r}

            $recorded = []
            $poll_count = 0

            FakeResponse = Struct.new(:code, :body)

            class Net::HTTP
              def request(req, body = nil, &block)
                payload = if req.body_stream
                            chunks = +''.b
                            while (chunk = req.body_stream.read(512))
                              chunks << chunk
                            end
                            chunks
                          else
                            req.body.to_s
                          end

                entry = {{
                  'method' => req.method,
                  'host' => @address,
                  'path' => req.path,
                  'content_type' => req['Content-Type'],
                  'content_length' => req['Content-Length'],
                  'actual_length' => payload.bytesize,
                  'body_preview' => payload.byteslice(0, 600).force_encoding('UTF-8').scrub,
                  'has_ipa_magic' => payload.include?("PK\\x03\\x04".b)
                }}
                $recorded << entry
                File.write({str(record_file)!r}, JSON.pretty_generate($recorded))

                if req.path.start_with?('/apiv2/app/getCOSToken')
                  FakeResponse.new('200', JSON.generate({{
                    code: 0,
                    message: '',
                    data: {{
                      endpoint: 'https://cos.mock.pgyer.com/upload',
                      key: 'buildkey999',
                      params: {{
                        'signature' => 'sig-abc',
                        'x-cos-security-token' => 'tok-xyz',
                        'key' => 'buildkey999'
                      }}
                    }}
                  }}))
                elsif @address == 'cos.mock.pgyer.com'
                  FakeResponse.new('204', '')
                elsif req.path.start_with?('/apiv2/app/buildInfo')
                  $poll_count += 1
                  if $poll_count == 1
                    FakeResponse.new('200', JSON.generate({{ code: 1247, message: 'App is being published' }}))
                  else
                    FakeResponse.new('200', JSON.generate({{
                      code: 0,
                      message: '',
                      data: {{
                        buildName: 'DemoApp',
                        buildVersion: '1.2.3',
                        buildBuildVersion: '45',
                        buildShortcutUrl: 'demoapp',
                        buildQRCodeURL: 'https://www.pgyer.com/app/qrcodeHistory/demoapp'
                      }}
                    }}))
                  end
                else
                  FakeResponse.new('404', 'Not found')
                end
              end
            end

            PgyerUploader.new(ARGV)
        '''), encoding='utf-8')

        result = subprocess.run(
            [
                'ruby', str(harness),
                str(self.ipa),
                '--api-key', 'real-secret-key',
                '--desc', 'QA release notes',
                '--install-type', '2',
                '--password', '1234',
                '--channel', 'qa-team',
                '--poll-interval', '0.01',
            ],
            cwd=self.root,
            env=self.env,
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn('[1/3] Requesting Pgyer upload token...', result.stdout)
        self.assertIn('[2/3] Uploading DemoApp.ipa:', result.stdout)
        self.assertIn('100%', result.stdout)
        self.assertIn('[3/3] Waiting for Pgyer to process build...', result.stdout)
        self.assertIn('Pgyer upload succeeded!', result.stdout)
        self.assertIn('App: DemoApp', result.stdout)
        self.assertIn('Version: 1.2.3 (45)', result.stdout)
        self.assertIn('Download URL: https://www.pgyer.com/demoapp', result.stdout)
        self.assertIn('QR Code: https://www.pgyer.com/app/qrcodeHistory/demoapp', result.stdout)
        self.assertNotIn('real-secret-key', result.stdout + result.stderr)

        recorded = json.loads(record_file.read_text(encoding='utf-8'))
        self.assertEqual(len(recorded), 4)
        # 1. getCOSToken
        self.assertEqual(recorded[0]['path'], '/apiv2/app/getCOSToken')
        self.assertIn('_api_key=real-secret-key', recorded[0]['body_preview'])
        self.assertIn('buildType=ios', recorded[0]['body_preview'])
        self.assertIn('buildInstallType=2', recorded[0]['body_preview'])
        self.assertIn('buildPassword=1234', recorded[0]['body_preview'])
        self.assertIn('buildChannelShortcut=qa-team', recorded[0]['body_preview'])
        # 2. COS multipart upload with exact Content-Length
        self.assertEqual(recorded[1]['host'], 'cos.mock.pgyer.com')
        self.assertEqual(int(recorded[1]['content_length']), recorded[1]['actual_length'])
        self.assertTrue(recorded[1]['has_ipa_magic'])
        self.assertIn('name="signature"', recorded[1]['body_preview'])
        self.assertIn('name="x-cos-security-token"', recorded[1]['body_preview'])
        self.assertIn('filename="DemoApp.ipa"', recorded[1]['body_preview'])
        # 3 & 4. buildInfo polling (1247 -> 0)
        self.assertIn('/apiv2/app/buildInfo', recorded[2]['path'])
        self.assertIn('/apiv2/app/buildInfo', recorded[3]['path'])

    def test_build_and_flutter_pgyer_precheck_guards(self):
        # Create minimal Flutter project fixture
        flutter_dir = self.root / 'flutter_app'
        (flutter_dir / 'ios').mkdir(parents=True)
        (flutter_dir / 'pubspec.yaml').write_text('name: demo_flutter\n', encoding='utf-8')

        # --pgyer-desc without --pgyer fails fast
        orphan = self.run_cli('flutter', str(flutter_dir), '--pgyer-desc', 'hello', '--dry-run')
        self.assertNotEqual(orphan.returncode, 0)
        self.assertIn('--pgyer-* options require --pgyer', orphan.stderr)

        # --no-pgyer-wait without --pgyer fails fast
        orphan_wait = self.run_cli('flutter', str(flutter_dir), '--no-pgyer-wait', '--dry-run')
        self.assertNotEqual(orphan_wait.returncode, 0)
        self.assertIn('--pgyer-* options require --pgyer', orphan_wait.stderr)

        # --export-method app-store with --pgyer fails fast
        app_store = self.run_cli(
            'flutter', str(flutter_dir), '--export-method', 'app-store', '--pgyer', '--dry-run',
            env={'PGYER_API_KEY': 'test-key'},
        )
        self.assertNotEqual(app_store.returncode, 0)
        self.assertIn('Cannot upload an app-store IPA to Pgyer', app_store.stderr)

        # Missing API key fails fast before running Flutter
        no_key = self.run_cli('flutter', str(flutter_dir), '--export-method', 'ad-hoc', '--pgyer', '--dry-run')
        self.assertNotEqual(no_key.returncode, 0)
        self.assertIn('Pgyer API key not found', no_key.stderr)

        # Valid dry-run with PGYER_API_KEY succeeds and redacts key
        ok_flutter = self.run_cli(
            'flutter', str(flutter_dir), '--export-method', 'ad-hoc', '--pgyer', '--dry-run',
            env={'PGYER_API_KEY': 'flutter-secret-key'},
        )
        self.assertEqual(ok_flutter.returncode, 0, ok_flutter.stderr)
        self.assertIn('Pgyer: enabled (API key via env, install type: 1)', ok_flutter.stdout)
        self.assertNotIn('flutter-secret-key', ok_flutter.stdout + ok_flutter.stderr)

        # Create minimal native iOS project fixture + mock xcodebuild
        ios_dir = self.root / 'ios_app'
        (ios_dir / 'DemoApp.xcodeproj').mkdir(parents=True)
        (ios_dir / 'fastlane').mkdir(parents=True)
        (ios_dir / 'fastlane' / '.env').write_text('PGYER_API_KEY=ios-dotenv-key\n', encoding='utf-8')

        mock_bin = self.root / 'mock-bin'
        mock_bin.mkdir()
        xcodebuild = mock_bin / 'xcodebuild'
        xcodebuild.write_text(textwrap.dedent('''\
            #!/usr/bin/env ruby
            require 'json'
            if ARGV.include?('-list')
              puts JSON.generate(project: { schemes: ['DemoApp'] })
            else
              puts JSON.generate([{ buildSettings: {
                'PRODUCT_TYPE' => 'com.apple.product-type.application',
                'SUPPORTED_PLATFORMS' => 'iphoneos iphonesimulator',
                'CODE_SIGN_STYLE' => 'Automatic',
                'DEVELOPMENT_TEAM' => 'TEAM123456'
              } }])
            end
        '''), encoding='utf-8')
        xcodebuild.chmod(xcodebuild.stat().st_mode | stat.S_IEXEC)

        ios_env = {'PATH': f'{mock_bin}:{self.env.get("PATH", "")}'}
        ok_ios = self.run_cli(
            'build', str(ios_dir), '--export-method', 'ad-hoc', '--pgyer', '--dry-run',
            env=ios_env,
        )
        self.assertEqual(ok_ios.returncode, 0, ok_ios.stderr)
        self.assertIn(f'Pgyer: enabled (API key via {ios_dir / "fastlane" / ".env"}, install type: 1)', ok_ios.stdout)
        self.assertNotIn('ios-dotenv-key', ok_ios.stdout + ok_ios.stderr)

    def test_no_wait_and_api_error_handling(self):
        harness = self.root / 'run_error_and_nowait.rb'
        harness.write_text(textwrap.dedent(f'''\
            require 'json'
            require 'net/http'
            require {str(UPLOADER)!r}

            FakeResponse = Struct.new(:code, :body)

            class Net::HTTP
              def request(req, body = nil, &block)
                if req.body_stream
                  while req.body_stream.read(512); end
                end
                if ENV['MOCK_MODE'] == 'token_error'
                  FakeResponse.new('200', JSON.generate({{ code: 1001, message: 'Invalid api key' }}))
                elsif req.path.start_with?('/apiv2/app/getCOSToken')
                  FakeResponse.new('200', JSON.generate({{
                    code: 0,
                    data: {{
                      endpoint: 'https://cos.mock.pgyer.com/upload',
                      key: 'nowaitkey',
                      params: {{ 'key' => 'nowaitkey' }}
                    }}
                  }}))
                elsif @address == 'cos.mock.pgyer.com'
                  FakeResponse.new('204', '')
                else
                  raise 'buildInfo should not be called when --no-wait is set'
                end
              end
            end

            begin
              PgyerUploader.new(ARGV)
            rescue PgyerUploader::Error => e
              warn "Error: #{{e.message}}"
              exit 1
            end
        '''), encoding='utf-8')

        no_wait = subprocess.run(
            ['ruby', str(harness), str(self.ipa), '--api-key', 'k', '--no-wait'],
            cwd=self.root,
            env=self.env,
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(no_wait.returncode, 0, no_wait.stdout + no_wait.stderr)
        self.assertIn('Skipped waiting for Pgyer build processing', no_wait.stdout)
        self.assertIn('Build Key: nowaitkey', no_wait.stdout)

        err_env = dict(self.env, MOCK_MODE='token_error')
        api_err = subprocess.run(
            ['ruby', str(harness), str(self.ipa), '--api-key', 'bad-key'],
            cwd=self.root,
            env=err_env,
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertNotEqual(api_err.returncode, 0)
        self.assertIn('Pgyer getCOSToken failed (code 1001): Invalid api key', api_err.stderr)

    def test_multiple_comma_separated_api_keys_prompt_and_redact(self):
        multi_env = dict(
            self.env,
            PGYER_API_KEY='work:abcd111122223333wxyz,personal:efgh444455556666mnop',
            XSHIP_FORCE_PGYER_PROMPT='1',
        )
        multi_env.pop('CI', None)

        # Interactive selection picks #2 (personal) and never leaks raw keys
        res = subprocess.run(
            ['bash', str(INSTALLER), 'pgyer', str(self.ipa), '--dry-run'],
            cwd=self.root,
            env=multi_env,
            input='2\n',
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        self.assertIn('Multiple Pgyer API keys found (via env):', res.stdout)
        self.assertIn('1. work (abcd...wxyz) [default]', res.stdout)
        self.assertIn('2. personal (efgh...mnop)', res.stdout)
        self.assertIn('API Key: (set personal, via env)', res.stdout)
        self.assertNotIn('abcd111122223333wxyz', res.stdout + res.stderr)
        self.assertNotIn('efgh444455556666mnop', res.stdout + res.stderr)

        # Non-interactive mode rejects ambiguous multiple keys
        non_int = subprocess.run(
            ['bash', str(INSTALLER), 'pgyer', str(self.ipa), '--non-interactive', '--dry-run'],
            cwd=self.root,
            env=multi_env,
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertNotEqual(non_int.returncode, 0)
        self.assertIn('Multiple Pgyer API keys found', non_int.stderr)

    def test_apk_upload_auto_detects_android_build_type(self):
        apk = self.root / 'app-release.apk'
        apk.write_bytes(b'PK\x03\x04' + (b'B' * 2048))
        record_file = self.root / 'apk_requests.json'
        harness = self.root / 'run_mocked_apk_upload.rb'
        harness.write_text(textwrap.dedent(f'''\
            require 'json'
            require 'net/http'
            require {str(UPLOADER)!r}

            $recorded = []
            FakeResponse = Struct.new(:code, :body)

            class Net::HTTP
              def request(req, body = nil, &block)
                payload = req.body_stream ? req.body_stream.read : req.body.to_s
                $recorded << {{ 'path' => req.path, 'body' => payload.byteslice(0, 400).force_encoding('UTF-8').scrub }}
                File.write({str(record_file)!r}, JSON.pretty_generate($recorded))
                if req.path.start_with?('/apiv2/app/getCOSToken')
                  FakeResponse.new('200', JSON.generate({{
                    code: 0,
                    data: {{
                      endpoint: 'https://cos.mock.pgyer.com/upload',
                      key: 'apkkey123',
                      params: {{ 'key' => 'apkkey123' }}
                    }}
                  }}))
                elsif @address == 'cos.mock.pgyer.com'
                  FakeResponse.new('204', '')
                else
                  FakeResponse.new('200', JSON.generate({{
                    code: 0,
                    data: {{
                      buildName: 'DemoAndroid',
                      buildVersion: '1.0.0',
                      buildBuildVersion: '10',
                      buildShortcutUrl: 'demoandroid'
                    }}
                  }}))
                end
              end
            end

            PgyerUploader.new(ARGV)
        '''), encoding='utf-8')

        res = subprocess.run(
            ['ruby', str(harness), str(apk), '--api-key', 'android-key', '--desc', 'Android QA'],
            cwd=self.root,
            env=self.env,
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        self.assertIn('(0.00 MB, android)', res.stdout)
        self.assertIn('Download URL: https://www.pgyer.com/demoandroid', res.stdout)
        recorded = json.loads(record_file.read_text(encoding='utf-8'))
        self.assertIn('buildType=android', recorded[0]['body'])
        self.assertIn('filename="app-release.apk"', recorded[1]['body'])


if __name__ == '__main__':
    unittest.main()
