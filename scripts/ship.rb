#!/usr/bin/env ruby
# frozen_string_literal: true

require 'fileutils'
require 'json'
require 'optparse'
require 'shellwords'
require 'tmpdir'
require 'yaml'
require_relative 'lib/xship_common'

# Preset-driven delivery runner using project-level `.xship.yml`.
class XshipShipper
  class Error < StandardError; end

  DEFAULT_CONFIG_FILES = %w[.xship.yml .xship.yaml xship.yml].freeze

  def initialize(argv)
    @options = {
      config: nil,
      init: false,
      list: false,
      force: false,
      bump: nil,
      xcode: nil,
      build_name: nil,
      build_number: nil,
      pgyer_desc: nil,
      no_notify: false,
      non_interactive: false,
      dry_run: false
    }

    name = ENV.fetch('SCRIPT_NAME_OVERRIDE', 'xship')
    parser = OptionParser.new do |options|
      options.banner = "Usage: #{name} ship <PRESET> [PROJECT_DIRECTORY] [options]"
      options.separator 'Run a named delivery preset from .xship.yml (bump -> pre_build -> build -> host guard -> upload -> post_build).'
      options.on('--init', 'Generate a starter .xship.yml template for this project') { @options[:init] = true }
      options.on('--list', 'List all presets defined in .xship.yml') { @options[:list] = true }
      options.on('--force', 'Overwrite existing .xship.yml when used with --init') { @options[:force] = true }
      options.on('--config PATH', 'Use a specific YAML config file instead of .xship.yml') { |v| @options[:config] = v }
      options.on('--bump PART', %w[build patch minor major], 'Override/enable version bump before building') { |v| @options[:bump] = v }
      options.on('--xcode VERSION_OR_PATH', 'Override Xcode version or .app path') { |v| @options[:xcode] = v }
      options.on('--build-name VERSION', 'Override version name for this run') { |v| @options[:build_name] = v }
      options.on('--build-number NUMBER', 'Override build number for this run') { |v| @options[:build_number] = v }
      options.on('--pgyer-desc TEXT', 'Override Pgyer description (supports "auto")') { |v| @options[:pgyer_desc] = v }
      options.on('--no-notify', 'Disable notifications for this run') { @options[:no_notify] = true }
      options.on('--non-interactive', 'Run in CI/non-interactive mode') { @options[:non_interactive] = true }
      options.on('--dry-run', 'Print the full preset execution plan without building or uploading') { @options[:dry_run] = true }
      options.on('-h', '--help', 'Show help') { puts options; return }
      options.separator ''
      options.separator 'Examples:'
      options.separator "    #{name} ship --init"
      options.separator "    #{name} ship --list"
      options.separator "    #{name} ship uat"
      options.separator "    #{name} ship uat /path/to/app --bump build --dry-run"
    end

    arguments = parser.parse(argv)

    if @options[:init]
      raise Error, 'Specify at most one project directory with --init' if arguments.length > 1

      @root = File.expand_path(arguments.first || '.')
      raise Error, "Project directory does not exist: #{@root}" unless File.directory?(@root)
      run_init
      return
    end

    if @options[:list]
      raise Error, 'Specify at most one project directory with --list' if arguments.length > 1

      @root = File.expand_path(arguments.first || '.')
      raise Error, "Project directory does not exist: #{@root}" unless File.directory?(@root)
      run_list
      return
    end

    raise Error, "Missing preset name. Run `#{name} ship --list` or `#{name} ship --init`." if arguments.empty?
    raise Error, 'Usage: xship ship <PRESET> [PROJECT_DIRECTORY] [options]' if arguments.length > 2

    @preset_name = arguments[0]
    @root = File.expand_path(arguments[1] || '.')
    raise Error, "Project directory does not exist: #{@root}" unless File.directory?(@root)

    run_preset
  end

  private

  def detect_project_type
    return 'flutter' if File.file?(File.join(@root, 'pubspec.yaml'))
    return 'android' if %w[gradlew build.gradle build.gradle.kts settings.gradle settings.gradle.kts].any? { |f| File.file?(File.join(@root, f)) }
    return 'ios' unless Dir.glob(File.join(@root, '*.xcodeproj')).empty? && Dir.glob(File.join(@root, '*.xcworkspace')).empty?

    'ios'
  end

  def resolve_config_path
    if @options[:config]
      path = File.expand_path(@options[:config], @root)
      raise Error, "Config file not found: #{path}" unless File.file?(path)
      return path
    end

    DEFAULT_CONFIG_FILES.each do |file|
      candidate = File.join(@root, file)
      return candidate if File.file?(candidate)
    end

    raise Error, "No .xship.yml found in #{@root}. Run `xship ship --init` to create one."
  end

  def load_config
    path = resolve_config_path
    raw = YAML.safe_load(File.read(path, encoding: 'UTF-8'), aliases: true)
    raise Error, "Invalid YAML in #{path}: expected a mapping with `presets:`" unless raw.is_a?(Hash) && raw['presets'].is_a?(Hash)

    [path, raw['presets']]
  rescue Psych::SyntaxError => e
    raise Error, "YAML syntax error in #{path}: #{e.message}"
  end

  def run_init
    target = @options[:config] ? File.expand_path(@options[:config], @root) : File.join(@root, '.xship.yml')
    if File.file?(target) && !@options[:force]
      raise Error, "#{target} already exists. Pass --force to overwrite."
    end

    type = detect_project_type
    template =
      case type
      when 'flutter'
        <<~YAML
          # xship delivery presets (commit to Git so the whole team uses the same commands)
          # Run: xship ship uat
          presets:
            uat:
              type: flutter
              platform: all           # ios | android | all
              export_method: ad-hoc
              # flavor: uat
              # target: lib/main_uat.dart
              # dart_define_from_file: env/uat.json
              # bump: build
              # pre_build: "bash scripts/switch_env.sh uat"
              forbid_hosts:
                - dev.example.com
              pgyer: true
              pgyer_desc: auto
              # pgyer_channel: uat

            prod:
              type: flutter
              platform: ios
              export_method: app-store
              # flavor: prod
              forbid_hosts:
                - dev.example.com
                - uat.example.com
              pgyer: false
        YAML
      when 'android'
        <<~YAML
          # xship delivery presets
          # Run: xship ship uat
          presets:
            uat:
              type: android
              format: apk             # apk | appbundle
              variant: Release
              module: app
              # bump: build
              forbid_hosts:
                - dev.example.com
              pgyer: true
              pgyer_desc: auto

            prod:
              type: android
              format: appbundle
              variant: Release
              module: app
              pgyer: false
        YAML
      else
        <<~YAML
          # xship delivery presets
          # Run: xship ship uat
          presets:
            uat:
              type: ios
              export_method: ad-hoc
              # scheme: MyApp
              # configuration: Release
              # xcode: "26"
              # bump: build
              # pre_build: "bash scripts/switch_env.sh uat"
              forbid_hosts:
                - dev.example.com
              pgyer: true
              pgyer_desc: auto

            prod:
              type: ios
              export_method: app-store
              forbid_hosts:
                - dev.example.com
                - uat.example.com
              pgyer: false
        YAML
      end

    File.write(target, template, encoding: 'UTF-8')
    puts "Created #{target} (detected project type: #{type})."
    puts 'Edit the preset values, then run `xship ship uat --dry-run` to preview.'
  end

  def run_list
    path, presets = load_config
    puts "Presets in #{path}:"
    presets.each do |name, cfg|
      next unless cfg.is_a?(Hash)

      type = cfg['type'] || detect_project_type
      plat = cfg['platform'] ? "/#{cfg['platform']}" : ''
      pgyer = cfg['pgyer'] ? ' +pgyer' : ''
      guards = Array(cfg['forbid_hosts']).any? || Array(cfg['expect_hosts']).any? ? ' +host-guard' : ''
      puts "  - #{name.ljust(14)} (#{type}#{plat}#{pgyer}#{guards})"
    end
  end

  def run_preset
    config_path, presets = load_config
    preset = presets[@preset_name]
    unless preset.is_a?(Hash)
      available = presets.keys.join(', ')
      raise Error, "Preset '#{@preset_name}' not found in #{config_path} (available: #{available.empty? ? 'none' : available})"
    end

    type = (preset['type'] || detect_project_type).to_s.downcase
    raise Error, "Unsupported preset type '#{type}'. Use ios, android, or flutter." unless %w[ios android flutter].include?(type)

    forbid_hosts = Array(preset['forbid_hosts']).map(&:to_s).reject(&:empty?)
    expect_hosts = Array(preset['expect_hosts']).map(&:to_s).reject(&:empty?)
    has_host_guards = !forbid_hosts.empty? || !expect_hosts.empty?
    wants_pgyer = preset['pgyer'] == true
    bump_part = @options[:bump] || preset['bump']

    puts "xship ship: #{@preset_name} (#{type})"
    puts "Config: #{config_path}"
    puts "Project: #{@root}"
    puts "Bump: #{bump_part}" if bump_part
    puts "Pre-build: #{preset['pre_build']}" if preset['pre_build']
    puts "Host guards: forbid=#{forbid_hosts.join(', ')} expect=#{expect_hosts.join(', ')}" if has_host_guards
    puts "Post-build: #{preset['post_build']}" if preset['post_build']

    # 1. Optional version bump
    if bump_part
      bump_args = ['ruby', File.join(__dir__, 'bump.rb'), bump_part.to_s, @root, '--type', type]
      bump_args << '--dry-run' if @options[:dry_run]
      run_step!('bump', bump_args)
    end

    # 2. Optional pre_build hook
    if preset['pre_build'] && !preset['pre_build'].to_s.strip.empty?
      if @options[:dry_run]
        puts "Dry run: would run pre_build hook: #{preset['pre_build']}"
      else
        run_shell_hook!('pre_build', preset['pre_build'].to_s)
      end
    end

    # 3. Build (defer Pgyer upload until after host guards pass when host guards are configured)
    ship_started = XshipCommon::Timing.now
    defer_upload = has_host_guards && wants_pgyer
    output_dir = preset['output_dir'] ? File.expand_path(preset['output_dir'].to_s, @root) : nil
    started_at = Time.now
    result_json_path = nil
    unless @options[:dry_run]
      result_json_path = File.join(Dir.tmpdir, "xship_ship_result_#{Process.pid}_#{Time.now.to_i}.json")
    end

    ship_diagnostics = XshipCommon::BuildDiagnostics::Collector.new
    begin
      builder_cmd = build_command(
        type,
        preset,
        include_pgyer: wants_pgyer && !defer_upload,
        result_json_path: result_json_path
      )
      run_step!("build (#{type})", builder_cmd, suppress_diagnostics: true)
      ship_diagnostics.merge_external(read_result_diagnostics(result_json_path))

      # 4. Host guards + deferred upload
      if has_host_guards
        if @options[:dry_run]
          puts "Dry run: would inspect built package(s) with forbid_hosts=#{forbid_hosts} expect_hosts=#{expect_hosts}"
          puts 'Dry run: would upload to Pgyer only after host guards pass' if defer_upload
        else
          artifacts = read_result_artifacts(result_json_path)
          artifacts = locate_recent_artifacts(type, preset, output_dir, started_at) if artifacts.empty?
          raise Error, 'Build succeeded, but no exported .ipa/.apk artifact was found for host guard inspection.' if artifacts.empty?

          artifacts.each do |pkg|
            inspect_cmd = ['ruby', File.join(__dir__, 'inspect_ipa.rb'), pkg]
            forbid_hosts.each { |h| inspect_cmd += ['--forbid-host', h] }
            expect_hosts.each { |h| inspect_cmd += ['--expect-host', h] }
            run_step!("inspect guard (#{File.basename(pkg)})", inspect_cmd)
          end

          run_deferred_pgyer_uploads(artifacts, preset) if defer_upload
        end
      end

      # 5. Optional post_build hook
      if preset['post_build'] && !preset['post_build'].to_s.strip.empty?
        if @options[:dry_run]
          puts "Dry run: would run post_build hook: #{preset['post_build']}"
        else
          run_shell_hook!('post_build', preset['post_build'].to_s)
        end
      end

      unless @options[:dry_run]
        puts "Ship '#{@preset_name}' completed in #{XshipCommon::Timing.format_duration(XshipCommon::Timing.now - ship_started)}."
      end
    ensure
      ship_diagnostics.merge_external(read_result_diagnostics(result_json_path)) if result_json_path
      ship_diagnostics.render_summary
      FileUtils.rm_f(result_json_path) if result_json_path
    end
  end

  def build_command(type, preset, include_pgyer:, result_json_path: nil)
    script =
      case type
      when 'ios' then File.join(__dir__, 'build_local.rb')
      when 'android' then File.join(__dir__, 'build_android.rb')
      else File.join(__dir__, 'build_flutter.rb')
      end

    cmd = ['ruby', script, @root]

    case type
    when 'ios'
      cmd += ['--project', preset['project'].to_s] if preset['project']
      cmd += ['--workspace', preset['workspace'].to_s] if preset['workspace']
      cmd += ['--scheme', preset['scheme'].to_s] if preset['scheme']
      cmd += ['--configuration', preset['configuration'].to_s] if preset['configuration']
      cmd += ['--export-method', preset['export_method'].to_s] if preset['export_method']
      xcode = @options[:xcode] || preset['xcode']
      cmd += ['--xcode', xcode.to_s] if xcode
      cmd += ['--output-dir', preset['output_dir'].to_s] if preset['output_dir']
      cmd << '--no-inspect' if preset['inspect'] == false
    when 'android'
      cmd += ['--format', preset['format'].to_s] if preset['format']
      cmd += ['--variant', preset['variant'].to_s] if preset['variant']
      cmd += ['--module', preset['module'].to_s] if preset['module']
      cmd += ['--task', preset['task'].to_s] if preset['task']
      cmd << '--clean' if preset['clean'] == true
      Array(preset['gradle_args']).each { |a| cmd += ['--gradle-arg', a.to_s] }
      cmd += ['--output-dir', preset['output_dir'].to_s] if preset['output_dir']
      cmd << '--no-inspect' if preset['inspect'] == false
    when 'flutter'
      cmd += ['--platform', preset['platform'].to_s] if preset['platform']
      cmd += ['--android-format', preset['android_format'].to_s] if preset['android_format']
      cmd << '--split-per-abi' if preset['split_per_abi'] == true
      cmd += ['--export-method', preset['export_method'].to_s] if preset['export_method']
      cmd += ['--export-options-plist', preset['export_options_plist'].to_s] if preset['export_options_plist']
      cmd += ['--flavor', preset['flavor'].to_s] if preset['flavor']
      cmd += ['--target', preset['target'].to_s] if preset['target']
      bname = @options[:build_name] || preset['build_name']
      bnum = @options[:build_number] || preset['build_number']
      cmd += ['--build-name', bname.to_s] if bname
      cmd += ['--build-number', bnum.to_s] if bnum
      Array(preset['dart_defines']).each { |d| cmd += ['--dart-define', d.to_s] }
      Array(preset['dart_define_files']).each { |f| cmd += ['--dart-define-from-file', f.to_s] }
      cmd += ['--dart-define-from-file', preset['dart_define_from_file'].to_s] if preset['dart_define_from_file']
      Array(preset['flutter_args']).each { |a| cmd += ['--flutter-arg', a.to_s] }
      cmd << '--fvm' if preset['fvm'] == true
      cmd += ['--flutter-bin', preset['flutter_bin'].to_s] if preset['flutter_bin']
      xcode = @options[:xcode] || preset['xcode']
      cmd += ['--xcode', xcode.to_s] if xcode
      cmd << '--clean' if preset['clean'] == true
      cmd << '--skip-pub-get' if preset['skip_pub_get'] == true
      cmd += ['--output-dir', preset['output_dir'].to_s] if preset['output_dir']
      cmd << '--no-inspect' if preset['inspect'] == false
    end

    if include_pgyer
      cmd << '--pgyer'
      desc = @options[:pgyer_desc] || preset['pgyer_desc']
      cmd += ['--pgyer-desc', desc.to_s] if desc
      cmd += ['--pgyer-install-type', preset['pgyer_install_type'].to_s] if preset['pgyer_install_type']
      cmd += ['--pgyer-password', preset['pgyer_password'].to_s] if preset['pgyer_password']
      cmd += ['--pgyer-channel', preset['pgyer_channel'].to_s] if preset['pgyer_channel']
      cmd << '--no-pgyer-wait' if preset['pgyer_wait'] == false
      Array(preset['notify']).each { |u| cmd += ['--notify', u.to_s] if u.is_a?(String) }
      Array(preset['bark']).each { |u| cmd += ['--bark', u.to_s] }
      cmd << '--no-notify' if @options[:no_notify] || preset['notify'] == false
    end

    cmd += ['--result-json', result_json_path] if result_json_path
    cmd << '--non-interactive' if @options[:non_interactive]
    cmd << '--dry-run' if @options[:dry_run]
    cmd
  end

  def read_result_artifacts(path)
    return [] unless path && File.file?(path)

    data = JSON.parse(File.read(path, encoding: 'UTF-8'))
    Array(data['artifacts'])
      .map { |item| item.is_a?(Hash) ? item['path'] : item }
      .compact
      .select { |p| File.file?(p.to_s) && %w[.ipa .apk].include?(File.extname(p.to_s).downcase) }
  rescue StandardError
    []
  end

  def run_deferred_pgyer_uploads(artifacts, preset)
    require File.join(__dir__, 'upload_pgyer.rb')
    interactive = !@options[:non_interactive]
    validated = PgyerUploader.validate_options!(
      project_dir: @root,
      install_type: preset['pgyer_install_type'],
      password: preset['pgyer_password'],
      interactive: interactive
    )

    notify_enabled = !(@options[:no_notify] || preset['notify'] == false)
    cli_notify = Array(preset['notify']).select { |u| u.is_a?(String) }
    cli_bark = Array(preset['bark']).map(&:to_s)
    notify_targets, feishu_secret = PgyerUploader.resolve_notification_options(
      cli_notify: cli_notify,
      cli_bark: cli_bark,
      notify_enabled: notify_enabled,
      project_dir: @root,
      package_path: artifacts.first,
      interactive: interactive
    )

    raw_desc = @options[:pgyer_desc] || preset['pgyer_desc']
    resolved_desc =
      if PgyerUploader.present?(raw_desc)
        PgyerUploader.resolve_description(
          raw_desc.to_s,
          project_dir: @root,
          platform: artifacts.length > 1 ? nil : PgyerUploader.detect_build_type(artifacts.first),
          interactive: interactive
        )
      end

    results = []
    artifacts.each do |pkg|
      args = [pkg, '--project-dir', @root, '--api-key', validated[:api_key], '--no-notify']
      args += ['--desc', resolved_desc.to_s] if PgyerUploader.present?(resolved_desc)
      args += ['--install-type', preset['pgyer_install_type'].to_s] if preset['pgyer_install_type']
      args += ['--password', preset['pgyer_password'].to_s] if preset['pgyer_password']
      args += ['--channel', preset['pgyer_channel'].to_s] if preset['pgyer_channel']
      args << '--no-wait' if preset['pgyer_wait'] == false
      args << '--non-interactive' if @options[:non_interactive]

      uploader = PgyerUploader.new(args)
      results << uploader.last_result if uploader.last_result
    end

    return if notify_targets.empty? || results.empty?

    require File.join(__dir__, 'notify.rb')
    XshipNotifier.send_combined(targets: notify_targets, items: results, feishu_secret: feishu_secret)
  rescue PgyerUploader::Error => e
    raise Error, e.message
  end

  def locate_recent_artifacts(type, preset, explicit_output_dir, started_at)
    dirs = []
    if explicit_output_dir
      dirs << explicit_output_dir
    else
      case type
      when 'ios' then dirs << File.join(@root, 'build')
      when 'android' then dirs << File.join(@root, 'build', 'apk')
      when 'flutter'
        plat = (preset['platform'] || 'ios').to_s
        dirs << File.join(@root, 'build', plat == 'all' || plat == 'both' ? 'artifacts' : (plat == 'android' ? 'apk' : 'ipa'))
      end
    end

    dirs.flat_map { |d| Dir.glob(File.join(d, '*.{ipa,apk}')) }
        .select { |p| File.file?(p) && File.mtime(p) >= started_at - 2 }
        .sort_by { |p| File.mtime(p) }
  end

  def read_result_diagnostics(path)
    return [] unless path && File.file?(path)

    data = JSON.parse(File.read(path, encoding: 'UTF-8'))
    Array(data['diagnostics'])
  rescue StandardError
    []
  end

  def run_step!(label, command, suppress_diagnostics: false)
    step_env = { 'XSHIP_NO_POST_BUILD_PROMPT' => '1' }
    step_env['XSHIP_SUPPRESS_DIAGNOSTICS_SUMMARY'] = '1' if suppress_diagnostics
    ok = system(step_env, *command, chdir: @root)
    return if ok

    code = $? ? $?.exitstatus : 1
    raise Error, "Step '#{label}' failed (exit #{code})"
  end

  def run_shell_hook!(label, shell_cmd)
    puts "Running #{label}: #{shell_cmd}"
    ok = system(shell_cmd, chdir: @root)
    return if ok

    code = $? ? $?.exitstatus : 1
    raise Error, "Hook '#{label}' failed (exit #{code}): #{shell_cmd}"
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    XshipShipper.new(ARGV)
  rescue XshipShipper::Error, OptionParser::ParseError => e
    warn "Error: #{e.message}"
    exit 1
  rescue Interrupt
    warn 'Ship cancelled.'
    exit 130
  end
end
