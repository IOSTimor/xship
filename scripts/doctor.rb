#!/usr/bin/env ruby
# frozen_string_literal: true

require 'json'
require 'open3'
require 'optparse'
require 'time'
require_relative 'lib/xship_common'

# Environment health checker for iOS, Android, Flutter, Pgyer, and notification tooling.
class XshipDoctor
  class Error < StandardError; end

  DEFAULT_WARN_DAYS = 30

  def initialize(argv)
    @options = {
      json: false,
      strict: false,
      warn_days: DEFAULT_WARN_DAYS
    }
    name = ENV.fetch('SCRIPT_NAME_OVERRIDE', 'xship')
    parser = OptionParser.new do |options|
      options.banner = "Usage: #{name} doctor [PROJECT_DIRECTORY] [options]"
      options.separator 'Check local Xcode, signing profiles, Flutter, Android, Pgyer, and notification readiness.'
      options.on('--warn-days DAYS', Integer, "Warn when profiles expire within N days (default: #{DEFAULT_WARN_DAYS})") do |value|
        raise Error, '--warn-days must be non-negative' if value < 0

        @options[:warn_days] = value
      end
      options.on('--strict', 'Exit non-zero if any warning is reported') { @options[:strict] = true }
      options.on('--json', 'Output health report as JSON') { @options[:json] = true }
      options.on('-h', '--help', 'Show help') { puts options; return }
      options.separator ''
      options.separator 'Examples:'
      options.separator "    #{name} doctor"
      options.separator "    #{name} doctor /path/to/app --warn-days 14"
      options.separator "    #{name} doctor --json"
    end

    arguments = parser.parse(argv)
    raise Error, 'Specify at most one project directory' if arguments.length > 1

    @root = File.expand_path(arguments.first || '.')
    raise Error, "Directory does not exist: #{@root}" unless File.directory?(@root)

    run
  end

  private

  def run
    checks = []
    checks.concat(check_xcode)
    checks.concat(check_signing_and_profiles)
    checks.concat(check_toolchains)
    checks.concat(check_pgyer_and_notifications)

    summary = {
      ok: checks.count { |c| c[:status] == 'ok' },
      warn: checks.count { |c| c[:status] == 'warn' },
      fail: checks.count { |c| c[:status] == 'fail' },
      info: checks.count { |c| c[:status] == 'info' }
    }

    if @options[:json]
      puts JSON.pretty_generate(project: @root, summary: summary, checks: checks)
    else
      render_human(checks, summary)
    end

    if summary[:fail].positive? || (@options[:strict] && summary[:warn].positive?)
      exit 1
    end
  end

  def check_xcode
    items = []
    apps_dir = ENV.fetch('XSHIP_XCODE_APPS_DIR', '/Applications')
    apps = XshipCommon::Xcode.installed_apps
    active = XshipCommon::Xcode.active_developer_dir
    if apps.empty?
      items << entry('Xcode', macos? ? 'fail' : 'info', macos? ? "No Xcode*.app found in #{apps_dir}" : 'Non-macOS environment (iOS builds require macOS)')
    else
      labels = apps.map do |app|
        ver = XshipCommon::Xcode.short_version(app)
        dev = File.join(app, 'Contents', 'Developer')
        tag = (dev == active) ? ' [default]' : ''
        ver ? "#{File.basename(app)} (#{ver})#{tag}" : "#{File.basename(app)}#{tag}"
      end
      items << entry('Xcode', 'ok', "#{apps.length} installed: #{labels.join(', ')}")
    end
    items
  end

  def check_signing_and_profiles
    items = []
    if macos? && executable('security')
      stdout, _stderr, status = Open3.capture3('security', 'find-identity', '-v', '-p', 'codesigning')
      if status.success?
        identities = stdout.lines.select { |line| line.match?(/^\s*\d+\)\s+[A-F0-9]{40}\s+"/) }
        if identities.empty?
          items << entry('Code Signing', 'warn', 'No valid code signing identities found in Keychain')
        else
          items << entry('Code Signing', 'ok', "#{identities.length} valid signing identity(ies) found")
        end
      else
        items << entry('Code Signing', 'info', 'Skipped Keychain identity check (unavailable in current session)')
      end
    else
      items << entry('Code Signing', 'info', 'Keychain check skipped (non-macOS)')
    end

    profiles_dir = ENV.fetch('XSHIP_PROFILES_DIR', File.expand_path('~/Library/MobileDevice/Provisioning Profiles'))
    if File.directory?(profiles_dir)
      profiles = Dir.glob(File.join(profiles_dir, '*.mobileprovision'))
      now = Time.now
      warn_cutoff = now + (@options[:warn_days] * 86_400)
      expired = []
      expiring = []

      profiles.each do |file|
        info = parse_profile_dates(file)
        next unless info && info[:expiration]

        if info[:expiration] < now
          expired << info[:name]
        elsif info[:expiration] <= warn_cutoff
          days = ((info[:expiration] - now) / 86_400).ceil
          expiring << "#{info[:name]} (#{days}d)"
        end
      end

      if profiles.empty?
        items << entry('Profiles', 'info', "No provisioning profiles found in #{profiles_dir}")
      elsif !expiring.empty?
        items << entry('Profiles', 'warn', "#{profiles.length} total, #{expired.length} expired, expiring within #{@options[:warn_days]}d: #{expiring.first(3).join(', ')}")
      elsif !expired.empty?
        items << entry('Profiles', 'warn', "#{profiles.length} total (#{expired.length} expired)")
      else
        items << entry('Profiles', 'ok', "#{profiles.length} provisioning profile(s), none expiring within #{@options[:warn_days]}d")
      end
    else
      items << entry('Profiles', 'info', 'Provisioning Profiles directory not found')
    end

    items
  end

  def check_toolchains
    items = []
    tools = [
      ['Ruby', 'ruby', ['-v']],
      ['Fastlane', 'fastlane', ['--version']],
      ['CocoaPods', 'pod', ['--version']],
      ['Flutter', 'flutter', ['--version']],
      ['Java', 'java', ['-version']],
      ['Android adb', 'adb', ['--version']]
    ]

    tools.each do |label, bin, args|
      path = executable(bin)
      if path
        ver = tool_version(bin, args)
        items << entry(label, 'ok', ver || path)
      else
        status = (label == 'Ruby') ? 'fail' : 'info'
        items << entry(label, status, 'not installed (optional unless building for this platform)')
      end
    end

    android_home = ENV['ANDROID_HOME'] || ENV['ANDROID_SDK_ROOT']
    if android_home && File.directory?(android_home)
      items << entry('Android SDK', 'ok', android_home)
    else
      items << entry('Android SDK', 'info', 'ANDROID_HOME / ANDROID_SDK_ROOT not set')
    end

    items
  end

  def check_pgyer_and_notifications
    items = []
    uploader_path = File.join(__dir__, 'upload_pgyer.rb')
    if File.file?(uploader_path)
      require uploader_path
      raw_source = nil
      raw_value = nil
      if PgyerUploader.present?(ENV['PGYER_API_KEY'])
        raw_value = ENV['PGYER_API_KEY']
        raw_source = 'env'
      else
        PgyerUploader.candidate_env_files(project_dir: @root).each do |env_file|
          next unless File.file?(env_file)

          val = PgyerUploader.read_dotenv_value(env_file, 'PGYER_API_KEY')
          if PgyerUploader.present?(val)
            raw_value = val
            raw_source = env_file
            break
          end
        end
      end

      if raw_value
        entries = PgyerUploader.parse_api_key_entries(raw_value)
        labels = entries.map { |e| e[:label] ? "#{e[:label]}(#{PgyerUploader.mask_api_key(e[:key])})" : PgyerUploader.mask_api_key(e[:key]) }
        items << entry('Pgyer API Key', 'ok', "#{entries.length} configured via #{raw_source}: #{labels.join(', ')}")
      else
        items << entry('Pgyer API Key', 'info', 'Not configured (set PGYER_API_KEY or fastlane/.env when uploading to Pgyer)')
      end
    end

    notifier_path = File.join(__dir__, 'notify.rb')
    if File.file?(notifier_path)
      require notifier_path
      targets = XshipNotifier.resolve_targets(project_dir: @root)
      secret = XshipNotifier.resolve_feishu_secret(project_dir: @root)
      if targets.any?
        desc = targets.map { |t| "#{t[:channel]}(#{XshipNotifier.mask_url(t[:url])})" }.join(', ')
        desc += ' [feishu-signed]' if XshipNotifier.present?(secret)
        items << entry('Notifications', 'ok', desc)
      else
        items << entry('Notifications', 'info', 'Not configured (set XSHIP_NOTIFY_URL / XSHIP_FEISHU_WEBHOOK / XSHIP_BARK_URL)')
      end
    end

    items
  end

  def render_human(checks, summary)
    puts "xship doctor (#{@root})"
    puts '----------------------------------------'
    checks.each do |c|
      badge = case c[:status]
              when 'ok' then '[OK]  '
              when 'warn' then '[WARN]'
              when 'fail' then '[FAIL]'
              else '[INFO]'
              end
      puts "#{badge} #{c[:name].ljust(15)} #{c[:detail]}"
    end
    puts '----------------------------------------'
    puts "Summary: #{summary[:ok]} ok, #{summary[:warn]} warn, #{summary[:fail]} fail, #{summary[:info]} info"
  end

  def entry(name, status, detail)
    { name: name, status: status, detail: detail }
  end

  def macos?
    RUBY_PLATFORM.include?('darwin')
  end

  def executable(name)
    ENV.fetch('PATH', '').split(File::PATH_SEPARATOR).map { |dir| File.join(dir, name) }
       .find { |path| File.file?(path) && File.executable?(path) }
  end

  def capture_line(*command)
    stdout, status = Open3.capture2(*command)
    status.success? ? stdout.strip : nil
  rescue StandardError
    nil
  end

  def tool_version(bin, args)
    stdout, stderr, status = Open3.capture3(bin, *args)
    return nil unless status.success?

    text = stdout.strip.empty? ? stderr : stdout
    self.class.extract_version_line(text)
  rescue StandardError
    nil
  end

  def self.extract_version_line(text)
    candidates = text.to_s.lines.map(&:strip).reject do |line|
      line.empty? ||
        line.match?(/[┌┐└┘│─═╔╗╚╝╭╮╰╯]/) ||
        line.match?(/\A[-=*_~+\s]+\z/) ||
        line.match?(/\Afastlane installation at path:/i) ||
        line.match?(/\AWelcome to\b/i)
    end
    return nil if candidates.empty?

    preferred = candidates.find { |line| line.match?(/\d+\.\d+/) } || candidates.first
    preferred[0, 80]
  end

  def parse_profile_dates(path)
    raw = File.binread(path)
    start_idx = raw.index('<?xml')
    end_idx = raw.index('</plist>')
    return nil unless start_idx && end_idx

    xml = raw[start_idx..(end_idx + 7)].force_encoding('UTF-8').scrub
    name = xml[%r{<key>Name</key>\s*<string>([^<]+)</string>}, 1] || File.basename(path)
    exp_str = xml[%r{<key>ExpirationDate</key>\s*<date>([^<]+)</date>}, 1]
    return nil unless exp_str

    { name: name, expiration: Time.iso8601(exp_str) }
  rescue StandardError
    nil
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    XshipDoctor.new(ARGV)
  rescue XshipDoctor::Error, OptionParser::ParseError => e
    warn "Error: #{e.message}"
    exit 1
  end
end
