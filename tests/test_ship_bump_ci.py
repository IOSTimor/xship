"""Tests for xship bump, xship ship (.xship.yml presets), and xship init-ci."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

REPO = Path(__file__).resolve().parents[1]
INSTALLER = REPO / 'scripts/install.sh'


class ShipBumpCiTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='xship-v25-')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.env = {
            k: v for k, v in os.environ.items()
            if not k.startswith(('PGYER_', 'XSHIP_NOTIFY', 'XSHIP_FEISHU', 'XSHIP_BARK', 'CI'))
        }
        self.env['SCRIPT_NAME_OVERRIDE'] = 'xship'

    def run_xship(self, *args, cwd=None, env=None):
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

    def test_bump_flutter_android_and_ios(self):
        # 1. Flutter pubspec.yaml
        flutter_dir = self.root / 'flutter_app'
        flutter_dir.mkdir()
        pubspec = flutter_dir / 'pubspec.yaml'
        pubspec.write_text('name: demo\nversion: 1.2.3+45\n', encoding='utf-8')

        dry = self.run_xship('bump', 'patch', str(flutter_dir), '--dry-run', '--json')
        self.assertEqual(dry.returncode, 0, dry.stdout + dry.stderr)
        dry_data = json.loads(dry.stdout)
        self.assertEqual(dry_data['after_version'], '1.2.4')
        self.assertEqual(dry_data['after_build'], 46)
        self.assertIn('version: 1.2.3+45', pubspec.read_text(encoding='utf-8'))

        real = self.run_xship('bump', 'build', str(flutter_dir))
        self.assertEqual(real.returncode, 0, real.stdout + real.stderr)
        self.assertIn('version: 1.2.3+46', pubspec.read_text(encoding='utf-8'))

        # 2. Android build.gradle.kts
        android_dir = self.root / 'android_app'
        (android_dir / 'app').mkdir(parents=True)
        (android_dir / 'gradlew').write_text('#!/bin/sh\n', encoding='utf-8')
        gradle = android_dir / 'app' / 'build.gradle.kts'
        gradle.write_text('android {\n  defaultConfig {\n    versionCode = 10\n    versionName = "2.0.1"\n  }\n}\n', encoding='utf-8')

        res_and = self.run_xship('bump', 'minor', str(android_dir))
        self.assertEqual(res_and.returncode, 0, res_and.stdout + res_and.stderr)
        updated_gradle = gradle.read_text(encoding='utf-8')
        self.assertIn('versionCode = 11', updated_gradle)
        self.assertIn('versionName = "2.1.0"', updated_gradle)

        # 3. iOS project.pbxproj
        ios_dir = self.root / 'ios_app'
        (ios_dir / 'Demo.xcodeproj').mkdir(parents=True)
        pbx = ios_dir / 'Demo.xcodeproj' / 'project.pbxproj'
        pbx.write_text('MARKETING_VERSION = 3.1.0;\nCURRENT_PROJECT_VERSION = 7;\n', encoding='utf-8')

        res_ios = self.run_xship('bump', 'major', str(ios_dir))
        self.assertEqual(res_ios.returncode, 0, res_ios.stdout + res_ios.stderr)
        updated_pbx = pbx.read_text(encoding='utf-8')
        self.assertIn('MARKETING_VERSION = 4.0.0;', updated_pbx)
        self.assertIn('CURRENT_PROJECT_VERSION = 8;', updated_pbx)

    def test_ship_init_list_and_dry_run_preset(self):
        flutter_dir = self.root / 'ship_flutter'
        (flutter_dir / 'ios').mkdir(parents=True)
        (flutter_dir / 'android').mkdir(parents=True)
        (flutter_dir / 'pubspec.yaml').write_text('name: ship_demo\nversion: 1.0.0+1\n', encoding='utf-8')

        init_res = self.run_xship('ship', '--init', str(flutter_dir))
        self.assertEqual(init_res.returncode, 0, init_res.stdout + init_res.stderr)
        cfg = flutter_dir / '.xship.yml'
        self.assertTrue(cfg.is_file())

        # Second init without --force fails
        dup = self.run_xship('ship', '--init', str(flutter_dir))
        self.assertNotEqual(dup.returncode, 0)
        self.assertIn('already exists', dup.stderr)

        # --list shows uat and prod
        lst = self.run_xship('ship', '--list', str(flutter_dir))
        self.assertEqual(lst.returncode, 0, lst.stdout + lst.stderr)
        self.assertIn('uat', lst.stdout)
        self.assertIn('prod', lst.stdout)

        # ship uat --bump build --dry-run executes full plan without modifying files
        run_res = self.run_xship('ship', 'uat', str(flutter_dir), '--bump', 'build', '--non-interactive', '--dry-run')
        self.assertEqual(run_res.returncode, 0, run_res.stdout + run_res.stderr)
        self.assertIn('xship ship: uat (flutter)', run_res.stdout)
        self.assertIn('Would bump flutter version', run_res.stdout)
        self.assertIn('Host guards: forbid=dev.example.com', run_res.stdout)
        self.assertIn('Dry run: would upload to Pgyer only after host guards pass', run_res.stdout)

    def test_init_ci_generates_github_gitlab_and_azure_templates(self):
        proj = self.root / 'ci_project'
        proj.mkdir()
        (proj / '.xship.yml').write_text('presets:\n  uat:\n    type: ios\n', encoding='utf-8')

        gh = self.run_xship('init-ci', 'github', str(proj))
        self.assertEqual(gh.returncode, 0, gh.stdout + gh.stderr)
        gh_file = proj / '.github/workflows/xship-release.yml'
        self.assertTrue(gh_file.is_file())
        self.assertIn('xship ship uat . --non-interactive', gh_file.read_text(encoding='utf-8'))

        gl = self.run_xship('init-ci', 'gitlab', str(proj), '--preset', 'prod')
        self.assertEqual(gl.returncode, 0, gl.stdout + gl.stderr)
        gl_file = proj / '.gitlab-ci.xship.yml'
        self.assertIn('xship ship prod . --non-interactive', gl_file.read_text(encoding='utf-8'))

        az = self.run_xship('init-ci', 'azure', str(proj), '--dry-run')
        self.assertEqual(az.returncode, 0, az.stdout + az.stderr)
        self.assertIn('PGYER_API_KEY', az.stdout)
        self.assertFalse((proj / 'azure-pipelines.xship.yml').exists())

    def test_ship_uses_result_json_and_blocks_on_forbidden_host(self):
        import zipfile

        android_dir = self.root / 'ship_android_guard'
        (android_dir / 'app' / 'build' / 'outputs' / 'apk' / 'release').mkdir(parents=True)
        gradlew = android_dir / 'gradlew'
        apk_path = android_dir / 'app' / 'build' / 'outputs' / 'apk' / 'release' / 'app-release.apk'

        # Create a fake gradlew that writes a valid zip APK containing a forbidden host string
        gradlew.write_text(
            '#!/usr/bin/env python3\n'
            'import zipfile\n'
            f'with zipfile.ZipFile({str(apk_path)!r}, "w") as zf:\n'
            '    zf.writestr("AndroidManifest.xml", b"manifest")\n'
            '    zf.writestr("classes.dex", b"https://dev.acme-corp.io/api/v1")\n',
            encoding='utf-8',
        )
        gradlew.chmod(0o755)
        (android_dir / '.xship.yml').write_text(
            'presets:\n'
            '  uat:\n'
            '    type: android\n'
            '    format: apk\n'
            '    variant: Release\n'
            '    inspect: false\n'
            '    forbid_hosts:\n'
            '      - dev.acme-corp.io\n'
            '    pgyer: true\n',
            encoding='utf-8',
        )

        env = {'XSHIP_HISTORY_FILE': str(self.root / 'history.jsonl')}
        res = self.run_xship('ship', 'uat', str(android_dir), '--non-interactive', env=env)
        self.assertNotEqual(res.returncode, 0)
        combined = res.stdout + res.stderr
        self.assertIn('dev.acme-corp.io', combined)
        self.assertIn("Step 'inspect guard", combined)
        # Should abort before ever checking Pgyer API key
        self.assertNotIn('Pgyer API key not found', combined)

    def test_common_retry_recovers_from_transient_error(self):
        script = (
            f"require {json.dumps(str(REPO / 'scripts/lib/xship_common.rb'))}; "
            "calls = 0; "
            "val = XshipCommon::Retry.with_retry(attempts: 3, base_delay: 0.01, label: 'test') do |attempt| "
            "  calls = attempt; "
            "  raise Errno::ECONNRESET, 'reset' if attempt < 2; "
            "  'recovered' "
            "end; "
            "puts \"#{calls}:#{val}\""
        )
        res = subprocess.run(
            ['ruby', '-e', script],
            cwd=self.root, env=self.env, text=True, capture_output=True, check=False,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(res.stdout.strip(), '2:recovered')
        self.assertIn('retrying (1/2)', res.stderr)

    def test_common_timing_format_duration_boundaries(self):
        script = (
            f"require {json.dumps(str(REPO / 'scripts/lib/xship_common.rb'))}; "
            "puts JSON.generate(["
            "XshipCommon::Timing.format_duration(12.34), "
            "XshipCommon::Timing.format_duration(59.96), "
            "XshipCommon::Timing.format_duration(119.8)"
            "])"
        )
        res = subprocess.run(
            ['ruby', '-e', script],
            cwd=self.root, env=self.env, text=True, capture_output=True, check=False,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(json.loads(res.stdout), ['12.3s', '1m 0s', '2m 0s'])

    def test_ship_dual_platform_deferred_upload_sends_single_combined_notification(self):
        record_file = self.root / 'http_requests.jsonl'
        mock_http = self.root / 'mock_net_http.rb'
        mock_http.write_text(
            '''
require 'json'
require 'net/http'
require 'uri'

RECORD_FILE = __RECORD_FILE__
FakeResp = Struct.new(:code, :body)

class Net::HTTP
  def request(req, body = nil, &block)
    uri = req.uri
    path = uri.path
    req_body = req.body
    if req_body.nil? && req.body_stream
      chunks = []
      while (chunk = req.body_stream.read(16_384))
        chunks << chunk
      end
      req_body = chunks.join
    end

    if path == '/apiv2/app/getCOSToken'
      form = URI.decode_www_form(req_body.to_s).to_h
      btype = form['buildType']
      File.open(RECORD_FILE, 'a') { |f| f.puts(JSON.generate(kind: 'token', buildType: btype, desc: form['buildUpdateDescription'])) }
      key = "#{btype}-key-123"
      resp = {
        code: 0,
        data: {
          endpoint: 'https://cos.mock.local/cos-upload',
          key: key,
          params: { key: key }
        }
      }
      FakeResp.new('200', JSON.generate(resp))
    elsif path == '/cos-upload'
      File.open(RECORD_FILE, 'a') { |f| f.puts(JSON.generate(kind: 'upload', bytes: req_body.to_s.bytesize)) }
      FakeResp.new('204', '')
    elsif path == '/apiv2/app/buildInfo'
      qs = URI.decode_www_form(uri.query.to_s).to_h
      bkey = qs['buildKey']
      shortcut = bkey.to_s.start_with?('ios') ? 'ios-short' : 'and-short'
      resp = {
        code: 0,
        data: {
          buildName: 'DualDemo',
          buildVersion: '2.6.0',
          buildBuildVersion: '88',
          buildShortcutUrl: shortcut,
          buildKey: bkey
        }
      }
      FakeResp.new('200', JSON.generate(resp))
    elsif path.include?('/open-apis/bot/v2/hook/')
      File.open(RECORD_FILE, 'a') { |f| f.puts(JSON.generate(kind: 'feishu', payload: JSON.parse(req_body.to_s))) }
      FakeResp.new('200', JSON.generate(code: 0, msg: 'ok'))
    else
      FakeResp.new('404', 'not found')
    end
  end
end
'''.replace('__RECORD_FILE__', json.dumps(str(record_file))),
            encoding='utf-8',
        )

        flutter_dir = self.root / 'ship_dual_flutter'
        (flutter_dir / 'ios').mkdir(parents=True)
        (flutter_dir / 'android').mkdir(parents=True)
        (flutter_dir / 'pubspec.yaml').write_text('name: dual_demo\nversion: 2.6.0+88\n', encoding='utf-8')

        fake_bin = self.root / 'fake_bin'
        fake_bin.mkdir()
        fake_flutter = fake_bin / 'flutter'
        fake_flutter.write_text(
            '#!/usr/bin/env python3\n'
            'import os, sys, zipfile\n'
            'args = sys.argv[1:]\n'
            'if args[:2] == ["build", "ipa"]:\n'
            '    os.makedirs("build/ios/ipa", exist_ok=True)\n'
            '    with zipfile.ZipFile("build/ios/ipa/DualDemo.ipa", "w") as zf:\n'
            '        zf.writestr("Payload/DualDemo.app/Info.plist", b"<?xml version=\\"1.0\\"?><plist><dict><key>CFBundleName</key><string>DualDemo</string><key>ApiUrl</key><string>https://uat.acme-corp.io</string></dict></plist>")\n'
            'elif args[:2] == ["build", "apk"]:\n'
            '    os.makedirs("build/app/outputs/flutter-apk", exist_ok=True)\n'
            '    with zipfile.ZipFile("build/app/outputs/flutter-apk/app-release.apk", "w") as zf:\n'
            '        zf.writestr("AndroidManifest.xml", b"manifest")\n'
            '        zf.writestr("classes.dex", b"https://uat.acme-corp.io/api")\n',
            encoding='utf-8',
        )
        fake_flutter.chmod(0o755)

        (flutter_dir / '.xship.yml').write_text(
            'presets:\n'
            '  uat:\n'
            '    type: flutter\n'
            '    platform: all\n'
            '    export_method: ad-hoc\n'
            '    skip_pub_get: true\n'
            '    inspect: false\n'
            '    forbid_hosts:\n'
            '      - dev.acme-corp.io\n'
            '    expect_hosts:\n'
            '      - uat.acme-corp.io\n'
            '    pgyer: true\n'
            '    pgyer_desc: "UAT dual build"\n',
            encoding='utf-8',
        )

        env = {
            'PATH': f"{fake_bin}:{self.env.get('PATH', '')}",
            'RUBYOPT': f'-r{mock_http}',
            'PGYER_API_KEY': 'test_api_key_dual',
            'PGYER_API_BASE': 'https://api.pgyer.mock',
            'XSHIP_FEISHU_WEBHOOK': 'https://open.feishu.cn/open-apis/bot/v2/hook/test-hook',
            'XSHIP_HISTORY_FILE': str(self.root / 'dual_history.jsonl'),
        }
        res = self.run_xship('ship', 'uat', str(flutter_dir), '--non-interactive', env=env)
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)

        events = [json.loads(line) for line in record_file.read_text(encoding='utf-8').splitlines() if line.strip()]
        tokens = [e['buildType'] for e in events if e['kind'] == 'token']
        uploads = [e for e in events if e['kind'] == 'upload']
        feishu_calls = [e['payload'] for e in events if e['kind'] == 'feishu']

        self.assertEqual(tokens, ['ios', 'android'])
        self.assertEqual(len(uploads), 2)
        self.assertEqual(len(feishu_calls), 1, 'Dual-platform deferred upload must send exactly 1 combined notification')
        card = feishu_calls[0]['card']
        self.assertIn('iOS + Android', card['header']['title']['content'])
        action_urls = [btn['url'] for btn in card['elements'][-1]['actions']]
        self.assertEqual(action_urls, ['https://www.pgyer.com/ios-short', 'https://www.pgyer.com/and-short'])

    def test_simulated_homebrew_libexec_layout_runs_all_subcommands(self):
        import shutil

        libexec = self.root / 'brew-cellar' / 'libexec'
        (libexec / 'lib').mkdir(parents=True)
        shutil.copyfile(REPO / 'scripts/install.sh', libexec / 'install.sh')
        shutil.copyfile(REPO / 'scripts/lib/xship_common.rb', libexec / 'lib/xship_common.rb')
        for rb in (REPO / 'scripts').glob('*.rb'):
            shutil.copyfile(rb, libexec / rb.name)

        isolated_env = dict(self.env)
        isolated_env['XSHIP_XCODE_APPS_DIR'] = str(self.root / 'empty-apps')
        isolated_env['XSHIP_PROFILES_DIR'] = str(self.root / 'empty-profiles')

        for subcmd in ('build', 'android', 'flutter', 'inspect', 'pgyer', 'doctor', 'history', 'ship', 'bump', 'init-ci'):
            res = subprocess.run(
                ['bash', str(libexec / 'install.sh'), subcmd, '--help'],
                cwd=self.root,
                env=isolated_env,
                text=True,
                capture_output=True,
                check=False,
            )
            self.assertEqual(res.returncode, 0, f'{subcmd} --help failed in libexec layout: {res.stderr}')
            self.assertNotIn('LoadError', res.stderr)

        doc_res = subprocess.run(
            ['bash', str(libexec / 'install.sh'), 'doctor', str(self.root), '--json'],
            cwd=self.root,
            env=isolated_env,
            text=True,
            capture_output=True,
            check=False,
        )
        # Note: on macOS with empty-apps dir, doctor exits 1 due to missing Xcode, but must still emit valid JSON without LoadError
        self.assertNotIn('LoadError', doc_res.stderr)
        data = json.loads(doc_res.stdout)
        self.assertIn('checks', data)

    def test_post_build_prompt_uploads_on_choice_1_and_exits_on_enter(self):
        pkg = self.root / 'PromptDemo.ipa'
        pkg.write_bytes(b'PK\x03\x04' + (b'B' * 512))
        record_file = self.root / 'prompt_http.jsonl'
        mock_http = self.root / 'prompt_mock_http.rb'
        mock_http.write_text(
            '''
require 'json'
require 'net/http'
require 'uri'

RECORD_FILE = __RECORD_FILE__
FakeResp = Struct.new(:code, :body)

class Net::HTTP
  def request(req, body = nil, &block)
    path = req.uri.path
    req_body = req.body
    if req_body.nil? && req.body_stream
      chunks = []
      while (chunk = req.body_stream.read(16_384))
        chunks << chunk
      end
      req_body = chunks.join
    end

    if path == '/apiv2/app/getCOSToken'
      form = URI.decode_www_form(req_body.to_s).to_h
      File.open(RECORD_FILE, 'a') { |f| f.puts(JSON.generate(kind: 'token', desc: form['buildUpdateDescription'])) }
      FakeResp.new('200', JSON.generate(code: 0, data: { endpoint: 'https://cos.mock/up', key: 'k1', params: { key: 'k1' } }))
    elsif path == '/up'
      File.open(RECORD_FILE, 'a') { |f| f.puts(JSON.generate(kind: 'upload')) }
      FakeResp.new('204', '')
    elsif path == '/apiv2/app/buildInfo'
      FakeResp.new('200', JSON.generate(code: 0, data: { buildName: 'PromptDemo', buildVersion: '1.0', buildBuildVersion: '1', buildShortcutUrl: 'pd1', buildKey: 'k1' }))
    else
      FakeResp.new('404', '')
    end
  end
end
'''.replace('__RECORD_FILE__', json.dumps(str(record_file))),
            encoding='utf-8',
        )

        runner = (
            f"require {json.dumps(str(REPO / 'scripts/lib/xship_common.rb'))}; "
            f"XshipCommon::PostBuildPrompt.run(scripts_dir: {json.dumps(str(REPO / 'scripts'))}, "
            f"project_dir: {json.dumps(str(self.root))}, artifacts: [{json.dumps(str(pkg))}], "
            "interactive: true, already_uploaded: false, allow_pgyer: true)"
        )
        base_env = dict(self.env)
        base_env.update({
            'RUBYOPT': f'-r{mock_http}',
            'XSHIP_FORCE_POST_BUILD_PROMPT': '1',
            'PGYER_API_KEY': 'prompt_key_123',
            'PGYER_API_BASE': 'https://api.pgyer.mock',
            'XSHIP_HISTORY_FILE': str(self.root / 'prompt_history.jsonl'),
        })

        # 1. Press Enter -> exits without uploading
        res_exit = subprocess.run(
            ['ruby', '-e', runner],
            input='\n', cwd=self.root, env=base_env, text=True, capture_output=True, check=False,
        )
        self.assertEqual(res_exit.returncode, 0, res_exit.stderr)
        self.assertIn('Next step:', res_exit.stdout)
        self.assertIn('1. Upload to Pgyer', res_exit.stdout)
        self.assertFalse(record_file.exists())

        # 2. Choose 1 + enter description -> uploads to Pgyer with description
        res_up = subprocess.run(
            ['ruby', '-e', runner],
            input='1\nQA smoke build\n', cwd=self.root, env=base_env, text=True, capture_output=True, check=False,
        )
        self.assertEqual(res_up.returncode, 0, res_up.stdout + res_up.stderr)
        self.assertIn('Pgyer upload succeeded!', res_up.stdout)
        events = [json.loads(line) for line in record_file.read_text(encoding='utf-8').splitlines() if line.strip()]
        self.assertEqual([e['kind'] for e in events], ['token', 'upload'])
        self.assertEqual(events[0]['desc'], 'QA smoke build')

        # 3. XSHIP_NO_POST_BUILD_PROMPT=1 -> never prompts
        res_skip = subprocess.run(
            ['ruby', '-e', runner],
            input='1\n', cwd=self.root, env=dict(base_env, XSHIP_NO_POST_BUILD_PROMPT='1'),
            text=True, capture_output=True, check=False,
        )
        self.assertEqual(res_skip.returncode, 0, res_skip.stderr)
        self.assertNotIn('Next step:', res_skip.stdout)

    def test_build_diagnostics_captures_ios_and_android_action_items(self):
        script = (
            f"require {json.dumps(str(REPO / 'scripts/lib/xship_common.rb'))}; "
            "c = XshipCommon::BuildDiagnostics::Collector.new; "
            "ios_log = <<~LOG\n"
            "  To ensure your app continues to launch on upcoming iOS versions, UIScene lifecycle support will soon be required. Please see https://flutter.dev/to/uiscene-migration for\n"
            "  The following plugins do not support Swift Package Manager for ios:\n"
            "    - flutter_keyboard_visibility\n"
            "    - flutter_secure_storage\n"
            "  This will become an error in a future version of Flutter.\n"
            "  Run script build phase 'Run Script' will be run during every build because it does not specify any outputs. (in target 'KubanClientDev' from project 'KubanClient')\n"
            "LOG\n"
            "android_log = <<~LOG\n"
            "  > Error: Your project's Gradle version (8.11.1) is lower than Flutter's minimum supported version of 8.14.0. Please upgrade your Gradle version.\n"
            "  │ [!] Starting AGP 9+, only the new DSL interface will be read. │\n"
            "LOG\n"
            "c.feed_text(ios_log, platform: 'ios'); "
            "c.feed_text(android_log, platform: 'android'); "
            "c.render_summary($stdout)"
        )
        res = subprocess.run(
            ['ruby', '-e', script],
            cwd=self.root, env=self.env, text=True, capture_output=True, check=False,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        out = res.stdout
        self.assertIn('待整改项汇总 (5)', out)
        self.assertIn('[iOS]', out)
        self.assertIn('UIScene', out)
        self.assertIn('https://flutter.dev/to/uiscene-migration', out)
        self.assertIn('2 个 Flutter 插件暂不支持 Swift Package Manager', out)
        self.assertIn("Xcode Run Script 'Run Script' (target 'KubanClientDev')", out)
        self.assertIn('[Android]', out)
        self.assertIn('Gradle 版本 (8.11.1) 低于 Flutter 最低要求 (8.14.0)', out)
        self.assertIn('AGP 9+', out)

        # Clean logs produce no output at all
        clean_res = subprocess.run(
            ['ruby', '-e', f"require {json.dumps(str(REPO / 'scripts/lib/xship_common.rb'))}; c = XshipCommon::BuildDiagnostics::Collector.new; c.feed_text('Archive Succeeded\\n', platform: 'ios'); c.render_summary($stdout)"],
            cwd=self.root, env=self.env, text=True, capture_output=True, check=False,
        )
        self.assertEqual(clean_res.returncode, 0, clean_res.stderr)
        self.assertEqual(clean_res.stdout.strip(), '')

    def test_flutter_passes_no_pub_and_custom_flutter_args(self):
        flutter_dir = self.root / 'flutter_args_app'
        (flutter_dir / 'android').mkdir(parents=True)
        (flutter_dir / 'pubspec.yaml').write_text('name: args_demo\n', encoding='utf-8')
        res = self.run_xship(
            'flutter', str(flutter_dir),
            '--platform', 'android',
            '--skip-pub-get',
            '--flutter-arg', '--android-skip-build-dependency-validation',
            '--dry-run',
        )
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        self.assertIn('--no-pub', res.stdout)
        self.assertIn('--android-skip-build-dependency-validation', res.stdout)

    def test_ship_renders_diagnostics_even_when_build_fails(self):
        android_dir = self.root / 'ship_fail_diag'
        (android_dir / 'app').mkdir(parents=True)
        gradlew = android_dir / 'gradlew'
        gradlew.write_text(
            '#!/bin/sh\n'
            'echo "Error: Your project\'s Gradle version (8.11.1) is lower than Flutter\'s minimum supported version of 8.14.0."\n'
            'echo "Starting AGP 9+, only the new DSL interface will be read."\n'
            'exit 1\n',
            encoding='utf-8',
        )
        gradlew.chmod(0o755)
        (android_dir / '.xship.yml').write_text(
            'presets:\n'
            '  uat:\n'
            '    type: android\n'
            '    format: apk\n'
            '    variant: Release\n',
            encoding='utf-8',
        )
        res = self.run_xship('ship', 'uat', str(android_dir), '--non-interactive')
        self.assertNotEqual(res.returncode, 0)
        self.assertIn('待整改项汇总 (2)', res.stdout)
        self.assertIn('Gradle 版本 (8.11.1) 低于 Flutter 最低要求 (8.14.0)', res.stdout)
        self.assertIn('AGP 9+', res.stdout)


if __name__ == '__main__':
    unittest.main()
