"""Feishu custom bot (with HMAC signing) and Bark iOS push notification tests."""
import base64
import hashlib
import hmac
import json
import os
from pathlib import Path
import subprocess
import tempfile
import textwrap
import unittest

REPO = Path(__file__).resolve().parents[1]
INSTALLER = REPO / 'scripts/install.sh'
NOTIFIER = REPO / 'scripts/notify.rb'
UPLOADER = REPO / 'scripts/upload_pgyer.rb'


class NotifyTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='xship-notify-')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.ipa = self.root / 'DemoApp.ipa'
        self.ipa.write_bytes(b'PK\x03\x04' + (b'X' * 1024))
        self.env = {
            k: v for k, v in os.environ.items()
            if not k.startswith(('PGYER_', 'XSHIP_NOTIFY', 'XSHIP_FEISHU', 'XSHIP_BARK'))
        }
        self.env['SCRIPT_NAME_OVERRIDE'] = 'xship'

    def test_feishu_signature_and_bark_payload_generation(self):
        out_file = self.root / 'notify_sent.json'
        harness = self.root / 'run_notify.rb'
        harness.write_text(textwrap.dedent(f'''\
            require 'json'
            require 'net/http'
            require {str(NOTIFIER)!r}

            $sent = []
            FakeResponse = Struct.new(:code, :body)

            class Net::HTTP
              def request(req, body = nil, &block)
                $sent << {{
                  'host' => @address,
                  'path' => req.path,
                  'payload' => JSON.parse(req.body.to_s)
                }}
                File.write({str(out_file)!r}, JSON.pretty_generate($sent))
                FakeResponse.new('200', '{{"code":0,"msg":"ok"}}')
              end
            end

            targets = XshipNotifier.resolve_targets(
              cli_notify: ['https://open.feishu.cn/open-apis/bot/v2/hook/secret-hook-123456'],
              cli_bark: ['myDeviceKey987654']
            )
            info = {{
              app_name: 'DemoApp',
              platform: 'ios',
              version: '2.4.0',
              build_version: '88',
              desc: 'QA build',
              password: '6789',
              download_url: 'https://www.pgyer.com/demoapp',
              qr_url: 'https://www.pgyer.com/qr/demoapp'
            }}
            XshipNotifier.send_all(targets: targets, info: info, feishu_secret: 'feishu-sec-abc')
        '''), encoding='utf-8')

        res = subprocess.run(['ruby', str(harness)], cwd=self.root, env=self.env, text=True, capture_output=True, check=False)
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        self.assertNotIn('secret-hook-123456', res.stdout + res.stderr)
        self.assertNotIn('myDeviceKey987654', res.stdout + res.stderr)

        sent = json.loads(out_file.read_text(encoding='utf-8'))
        self.assertEqual(len(sent), 2)

        feishu = sent[0]
        self.assertEqual(feishu['host'], 'open.feishu.cn')
        ts = feishu['payload']['timestamp']
        expected_sign = base64.b64encode(
            hmac.new(f'{ts}\nfeishu-sec-abc'.encode('utf-8'), b'', hashlib.sha256).digest()
        ).decode('utf-8')
        self.assertEqual(feishu['payload']['sign'], expected_sign)
        self.assertEqual(feishu['payload']['msg_type'], 'interactive')

        bark = sent[1]
        self.assertEqual(bark['host'], 'api.day.app')
        self.assertEqual(bark['path'], '/myDeviceKey987654')
        self.assertEqual(bark['payload']['url'], 'https://www.pgyer.com/demoapp')
        self.assertEqual(bark['payload']['copy'], '6789')
        self.assertEqual(bark['payload']['group'], 'xship')

    def test_pgyer_dry_run_shows_masked_notify_targets(self):
        res = subprocess.run(
            [
                'bash', str(INSTALLER), 'pgyer', str(self.ipa),
                '--api-key', 'pgy-key',
                '--notify', 'https://open.feishu.cn/open-apis/bot/v2/hook/hooktoken9999',
                '--bark', 'https://api.day.app/barktoken8888',
                '--feishu-secret', 'sec-super-secret',
                '--dry-run',
            ],
            cwd=self.root,
            env=self.env,
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        self.assertIn('Notify: feishu (', res.stdout)
        self.assertIn('bark (', res.stdout)
        self.assertIn('[feishu-signed]', res.stdout)
        self.assertNotIn('hooktoken9999', res.stdout + res.stderr)
        self.assertNotIn('barktoken8888', res.stdout + res.stderr)
        self.assertNotIn('sec-super-secret', res.stdout + res.stderr)

    def test_interactive_selection_among_multiple_notify_targets(self):
        prompt_env = dict(
            self.env,
            PGYER_API_KEY='pgy-key',
            XSHIP_FEISHU_WEBHOOK='测试群:https://open.feishu.cn/open-apis/bot/v2/hook/feishuhook1111',
            XSHIP_BARK_URL='我的手机:https://api.day.app/barkdevice2222',
            XSHIP_FORCE_NOTIFY_PROMPT='1',
        )
        prompt_env.pop('CI', None)

        # Pick only #2 (Bark)
        pick_two = subprocess.run(
            ['bash', str(INSTALLER), 'pgyer', str(self.ipa), '--dry-run'],
            cwd=self.root, env=prompt_env, input='2\n', text=True, capture_output=True, check=False,
        )
        self.assertEqual(pick_two.returncode, 0, pick_two.stdout + pick_two.stderr)
        self.assertIn('Multiple notification targets found:', pick_two.stdout)
        self.assertIn('1. 测试群 [feishu]', pick_two.stdout)
        self.assertIn('2. 我的手机 [bark]', pick_two.stdout)
        self.assertIn('Notify: 我的手机 [bark]', pick_two.stdout)
        self.assertNotIn('Notify: 测试群', pick_two.stdout)
        self.assertNotIn('feishuhook1111', pick_two.stdout + pick_two.stderr)
        self.assertNotIn('barkdevice2222', pick_two.stdout + pick_two.stderr)

        # Pick 0 (none)
        pick_none = subprocess.run(
            ['bash', str(INSTALLER), 'pgyer', str(self.ipa), '--dry-run'],
            cwd=self.root, env=prompt_env, input='0\n', text=True, capture_output=True, check=False,
        )
        self.assertEqual(pick_none.returncode, 0, pick_none.stdout + pick_none.stderr)
        self.assertNotIn('Notify:', pick_none.stdout)

    def test_combined_dual_platform_notification(self):
        out_file = self.root / 'combined_sent.json'
        harness = self.root / 'run_combined.rb'
        harness.write_text(textwrap.dedent(f'''\
            require 'json'
            require 'net/http'
            require {str(NOTIFIER)!r}

            $sent = []
            FakeResponse = Struct.new(:code, :body)

            class Net::HTTP
              def request(req, body = nil, &block)
                $sent << {{ 'host' => @address, 'payload' => JSON.parse(req.body.to_s) }}
                File.write({str(out_file)!r}, JSON.pretty_generate($sent))
                FakeResponse.new('200', '{{"code":0,"msg":"ok"}}')
              end
            end

            targets = XshipNotifier.resolve_targets(
              cli_notify: ['https://open.feishu.cn/open-apis/bot/v2/hook/dualhook1234'],
              cli_bark: ['dualBarkKey1234']
            )
            items = [
              {{ app_name: 'DemoApp', platform: 'ios', version: '2.5.0', build_version: '10', desc: 'Dual release', download_url: 'https://www.pgyer.com/iosapp' }},
              {{ app_name: 'DemoApp', platform: 'android', version: '2.5.0', build_version: '10', desc: 'Dual release', download_url: 'https://www.pgyer.com/andapp' }}
            ]
            XshipNotifier.send_combined(targets: targets, items: items)
        '''), encoding='utf-8')

        res = subprocess.run(['ruby', str(harness)], cwd=self.root, env=self.env, text=True, capture_output=True, check=False)
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        sent = json.loads(out_file.read_text(encoding='utf-8'))
        self.assertEqual(len(sent), 2)
        # Single Feishu card with 2 action buttons (iOS + Android)
        feishu_card = sent[0]['payload']['card']
        self.assertIn('iOS + Android', feishu_card['header']['title']['content'])
        self.assertEqual(len(feishu_card['elements'][1]['actions']), 2)
        # Single Bark push pointing to iOS URL and listing both URLs in body
        bark_payload = sent[1]['payload']
        self.assertEqual(bark_payload['url'], 'https://www.pgyer.com/iosapp')
        self.assertIn('https://www.pgyer.com/andapp', bark_payload['body'])

    def test_wecom_and_dingtalk_with_signature(self):
        out_file = self.root / 'wecom_dt_sent.json'
        harness = self.root / 'run_wecom_dt.rb'
        harness.write_text(textwrap.dedent(f'''\
            require 'json'
            require 'net/http'
            require {str(NOTIFIER)!r}

            $sent = []
            FakeResponse = Struct.new(:code, :body)

            class Net::HTTP
              def request(req, body = nil, &block)
                $sent << {{ 'host' => @address, 'path' => req.path, 'payload' => JSON.parse(req.body.to_s) }}
                File.write({str(out_file)!r}, JSON.pretty_generate($sent))
                FakeResponse.new('200', '{{"errcode":0}}')
              end
            end

            ENV['XSHIP_DINGTALK_SECRET'] = 'SEC_dt_secret_123'
            targets = XshipNotifier.resolve_targets(
              cli_notify: [
                'https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=wecom-key-1234',
                'https://oapi.dingtalk.com/robot/send?access_token=dt-token-5678'
              ]
            )
            XshipNotifier.send_all(
              targets: targets,
              info: {{ app_name: 'DemoApp', platform: 'android', version: '2.5.0', download_url: 'https://www.pgyer.com/demo' }}
            )
        '''), encoding='utf-8')

        res = subprocess.run(['ruby', str(harness)], cwd=self.root, env=self.env, text=True, capture_output=True, check=False)
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        sent = json.loads(out_file.read_text(encoding='utf-8'))
        self.assertEqual(len(sent), 2)
        self.assertEqual(sent[0]['host'], 'qyapi.weixin.qq.com')
        self.assertEqual(sent[0]['payload']['msgtype'], 'markdown')
        self.assertEqual(sent[1]['host'], 'oapi.dingtalk.com')
        self.assertIn('timestamp=', sent[1]['path'])
        self.assertIn('sign=', sent[1]['path'])
        self.assertEqual(sent[1]['payload']['msgtype'], 'markdown')


if __name__ == '__main__':
    unittest.main()
