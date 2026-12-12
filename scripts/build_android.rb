#!/usr/bin/env ruby
# frozen_string_literal: true

require 'fileutils'
require 'optparse'
require 'shellwords'
require_relative 'lib/xship_common'

# Standalone native Android Gradle APK/AAB builder with optional inspect, Pgyer upload, and notify.
class AndroidGradleBuilder
  class Error < StandardError; end

  FORMATS = %w[apk appbundle].freeze

  def initialize(argv)
    @options = {
      format: 'apk',
      variant: 'Release',
      module_name: 'app',
      task: nil,
      clean: false,
      gradle_args: [],
      output_dir: nil,
      interactive: true,
      inspect: true,
      pgyer: false,
      pgyer_wait: true,
      notify: [],
      bark: [],
      feishu_secret: nil,
      notify_enabled: true,
      result_json: nil,
      dry_run: false
    }

    name = ENV.fetch('SCRIPT_NAME_OVERRIDE', 'xship')
    parser = OptionParser.new do |options|
      options.banner = "Usage: #{name} android [PROJECT_DIRECTORY] [options]"
      options.separator 'Build a native Android APK or AAB via Gradle (./gradlew). Directory defaults to the current directory.'
      options.on('--format FORMAT', FORMATS, 'Output format: apk (default) or appbundle') { |v| @options[:format] = v }
      options.on('--variant NAME', 'Build variant, e.g. Release (default), ProdRelease, Debug') { |v| @options[:variant] = v }
      options.on('--module NAME', 'Android application Gradle module (default: app)') { |v| @options[:module_name] = v }
      options.on('--task TASK', 'Override Gradle task explicitly (e.g. :app:assembleProdRelease)') { |v| @options[:task] = v }
      options.on('--clean', 'Run Gradle clean before building') { @options[:clean] = true }
      options.on('--gradle-arg ARG', 'Pass an extra argument to Gradle (repeatable)') { |v| @options[:gradle_args] << v }
      options.on('--output-dir PATH', 'Copy exported APK/AAB into this directory (default: build/apk or build/appbundle)') { |v| @options[:output_dir] = v }
      options.on('--non-interactive', 'Do not prompt when multiple Pgyer API keys are configured') { @options[:interactive] = false }
      options.on('--no-inspect', 'Skip automatic APK inspection after export') { @options[:inspect] = false }
      options.on('--pgyer', '--upload-pgyer', 'Upload exported APK to Pgyer (蒲公英) after build') { @options[:pgyer] = true }
      options.on('--pgyer-api-key KEY', 'Pgyer API key (overrides PGYER_API_KEY and fastlane/.env)') { |v| @options[:pgyer_api_key] = v }
      options.on('--pgyer-desc TEXT', 'Pgyer update description (or "auto" / "auto:5" / "auto:<tag>" from git log)') { |v| @options[:pgyer_desc] = v }
      options.on('--pgyer-install-type TYPE', 'Pgyer install type: 1/public, 2/password, or 3/invite') { |v| @options[:pgyer_install_type] = v }
      options.on('--pgyer-password PASSWORD', 'Pgyer install password (when install-type is 2/password)') { |v| @options[:pgyer_password] = v }
      options.on('--pgyer-channel SHORTCUT', 'Pgyer channel shortcut') { |v| @options[:pgyer_channel] = v }
      options.on('--no-pgyer-wait', 'Do not wait for Pgyer to finish processing after upload') { @options[:pgyer_wait] = false }
      options.on('--notify URL', 'Send Feishu or Bark notification after upload (repeatable)') { |v| @options[:notify] << v }
      options.on('--bark URL_OR_KEY', 'Send Bark iOS push notification after upload (repeatable)') { |v| @options[:bark] << v }
      options.on('--feishu-secret SECRET', 'Feishu custom bot signing secret') { |v| @options[:feishu_secret] = v }
      options.on('--no-notify', 'Disable automatic notifications after upload') { @options[:notify_enabled] = false }
      options.on('--result-json PATH', 'Write exported artifact metadata as JSON') { |v| @options[:result_json] = v }
      options.on('--dry-run', 'Validate project and print Gradle command without building') { @options[:dry_run] = true }
      options.on('-h', '--help', 'Show help') { puts options; return }
      options.separator ''
      options.separator 'Examples:'
      options.separator "    #{name} android /path/to/android-app"
      options.separator "    #{name} android /path/to/android-app --variant ProdRelease --pgyer --pgyer-desc \"Android QA\""
      options.separator "    #{name} android /path/to/android-app --format appbundle --output-dir ./dist"
    end

    arguments = parser.parse(argv)
    raise Error, 'Specify only one project directory' if arguments.length > 1

    @root = File.expand_path(arguments.first || '.')
    validate_project!
    validate_options!
    if !@options[:pgyer] && (!@options[:pgyer_wait] || %i[pgyer_api_key pgyer_desc pgyer_install_type pgyer_password pgyer_channel].any? { |k| @options[k] })
      raise Error, '--pgyer-* options require --pgyer'
    end
    @pgyer_config = validate_pgyer_options! if @options[:pgyer]
    run
  end

  private

  def validate_project!
    raise Error, "Project directory does not exist: #{@root}" unless File.directory?(@root)

    gradle_markers = %w[gradlew settings.gradle settings.gradle.kts build.gradle build.gradle.kts]
    unless gradle_markers.any? { |f| File.file?(File.join(@root, f)) }
      raise Error, "Not an Android Gradle project (missing gradlew or build.gradle): #{@root}"
    end
  end

  def validate_options!
    %i[variant module_name task output_dir].each do |key|
      value = @options[key]
      raise Error, "Empty value for --#{key.to_s.tr('_', '-')}" if value.is_a?(String) && value.strip.empty?
    end
    @output_dir = File.expand_path(
      @options[:output_dir] || File.join(@root, 'build', @options[:format] == 'appbundle' ? 'appbundle' : 'apk')
    )
  end

  def gradle_binary
    wrapper = File.join(@root, 'gradlew')
    if File.file?(wrapper)
      return File.executable?(wrapper) ? ['./gradlew'] : ['sh', './gradlew']
    end

    system_gradle = executable('gradle')
    return [system_gradle] if system_gradle || @options[:dry_run]

    raise Error, 'Neither ./gradlew nor `gradle` was found. Add Gradle wrapper or install Gradle.'
  end

  def executable(name)
    ENV.fetch('PATH', '').split(File::PATH_SEPARATOR).map { |dir| File.join(dir, name) }
       .find { |path| File.file?(path) && File.executable?(path) }
  end

  def gradle_task
    return @options[:task] if @options[:task]

    variant = @options[:variant].strip
    capitalized = variant[0].upcase + variant[1..]
    action = @options[:format] == 'appbundle' ? 'bundle' : 'assemble'
    mod = @options[:module_name].strip.delete_prefix(':')
    ":#{mod}:#{action}#{capitalized}"
  end

  def run
    bin = gradle_binary
    command = bin.dup
    command << 'clean' if @options[:clean]
    command << gradle_task
    command.concat(@options[:gradle_args])

    puts "Project: #{@root}"
    puts "Format: #{@options[:format]}"
    puts "Task: #{gradle_task}"
    puts "Output: #{@output_dir}"
    if @pgyer_config
      key_info = @pgyer_config[:api_key_label] ? "#{@pgyer_config[:api_key_label]}, via #{@pgyer_config[:api_key_source]}" : "via #{@pgyer_config[:api_key_source]}"
      puts "Pgyer: enabled (API key #{key_info}, install type: #{@pgyer_config[:install_type]})"
      if @pgyer_config[:notify_targets] && !@pgyer_config[:notify_targets].empty?
        summary = @pgyer_config[:notify_targets].map { |t| XshipNotifier.format_target_display(t) }.join(', ')
        puts "Notify: #{summary}#{@pgyer_config[:feishu_secret] ? ' [feishu-signed]' : ''}"
      end
    end
    puts "Command: #{command.shelljoin}"

    if @options[:dry_run]
      puts 'Dry run complete. No Gradle commands were executed.'
      return
    end

    started_at = XshipCommon::Timing.now
    @diagnostics = XshipCommon::BuildDiagnostics::Collector.new
    begin
      ok, code = @diagnostics.run_and_stream({}, *command, chdir: @root, platform: 'android')
      unless ok
        raise Error, "Gradle build failed (exit #{code}): #{command.shelljoin}"
      end

      export_artifact!
      puts "Build completed in #{XshipCommon::Timing.format_duration(XshipCommon::Timing.now - started_at)}"
    ensure
      XshipCommon::Artifacts.write_diagnostics_if_missing(@options[:result_json], @diagnostics&.items)
      @diagnostics&.render_summary
    end
  end

  def export_artifact!
    mod_dir = File.join(@root, @options[:module_name].strip.delete_prefix(':'))
    FileUtils.mkdir_p(@output_dir)

    if @options[:format] == 'appbundle'
      bundle_dir = File.join(mod_dir, 'build', 'outputs', 'bundle')
      candidates = Dir.glob(File.join(bundle_dir, '**', '*.aab')).select { |p| File.file?(p) }.sort_by { |p| File.mtime(p) }
      source = candidates.last
      raise Error, "Gradle build completed, but no .aab file was found in #{bundle_dir}" unless source

      destination = File.join(@output_dir, File.basename(source))
      FileUtils.cp(source, destination) unless File.expand_path(source) == File.expand_path(destination)
      puts "AAB exported: #{destination}"
      XshipCommon::Artifacts.write_result_json(@options[:result_json], [{ platform: 'android', path: destination }], diagnostics: @diagnostics&.items)
      XshipCommon::PostBuildPrompt.run(
        scripts_dir: __dir__,
        project_dir: @root,
        artifacts: [destination],
        interactive: @options[:interactive],
        already_uploaded: false,
        allow_pgyer: false
      )
      return
    end

    apk_dir = File.join(mod_dir, 'build', 'outputs', 'apk')
    all_apks = Dir.glob(File.join(apk_dir, '**', '*.apk')).select { |p| File.file?(p) }
    signed_apks = all_apks.reject { |p| File.basename(p).downcase.include?('unsigned') }
    pool = signed_apks.empty? ? all_apks : signed_apks
    source = pool.max_by { |p| File.mtime(p) }
    raise Error, "Gradle build completed, but no .apk file was found in #{apk_dir}" unless source

    destination = File.join(@output_dir, File.basename(source))
    FileUtils.cp(source, destination) unless File.expand_path(source) == File.expand_path(destination)
    puts "APK exported: #{destination}"
    mapping_path = archive_android_mapping(mod_dir)
    puts "Mapping archived: #{mapping_path}" if mapping_path
    XshipCommon::Artifacts.write_result_json(@options[:result_json], [{ platform: 'android', path: destination, symbols_path: mapping_path }.compact], diagnostics: @diagnostics&.items)
    run_apk_inspect(destination) if @options[:inspect]
    if @options[:pgyer]
      upload_to_pgyer!(destination)
    else
      XshipCommon::HistoryBridge.record_local(
        scripts_dir: __dir__,
        project: @root,
        platform: 'android',
        package_path: destination,
        symbols_path: mapping_path
      )
      XshipCommon::PostBuildPrompt.run(
        scripts_dir: __dir__,
        project_dir: @root,
        artifacts: [destination],
        interactive: @options[:interactive],
        already_uploaded: false,
        allow_pgyer: true
      )
    end
  end

  def archive_android_mapping(mod_dir)
    mapping_dir = File.join(mod_dir, 'build', 'outputs', 'mapping')
    source = Dir.glob(File.join(mapping_dir, '**', 'mapping.txt')).select { |p| File.file?(p) }.max_by { |p| File.mtime(p) }
    return nil unless source

    symbols_dir = File.join(@output_dir, 'symbols')
    FileUtils.mkdir_p(symbols_dir)
    target = File.join(symbols_dir, 'mapping.txt')
    FileUtils.cp(source, target)
    target
  rescue StandardError
    nil
  end

  def run_apk_inspect(apk_path)
    inspector = File.join(__dir__, 'inspect_ipa.rb')
    return unless File.file?(inspector)
    return unless File.binread(apk_path, 2) == 'PK'

    system('ruby', inspector, apk_path)
  rescue StandardError => e
    warn "Warning: APK inspect skipped: #{e.message}"
  end

  def validate_pgyer_options!
    if @options[:format] == 'appbundle'
      raise Error, 'Cannot upload an Android App Bundle (.aab) to Pgyer. Use --format apk.'
    end

    uploader = load_pgyer_uploader!
    config = uploader.validate_options!(
      api_key: @options[:pgyer_api_key],
      project_dir: @root,
      install_type: @options[:pgyer_install_type],
      password: @options[:pgyer_password],
      interactive: @options[:interactive]
    )
    targets, secret = uploader.resolve_notification_options(
      cli_notify: @options[:notify],
      cli_bark: @options[:bark],
      cli_feishu_secret: @options[:feishu_secret],
      notify_enabled: @options[:notify_enabled],
      project_dir: @root,
      interactive: @options[:interactive]
    )
    resolved_desc = uploader.resolve_description(
      @options[:pgyer_desc],
      project_dir: @root,
      platform: 'android',
      interactive: @options[:interactive]
    )
    config.merge(notify_targets: targets, feishu_secret: secret, desc: resolved_desc)
  rescue PgyerUploader::Error => e
    raise Error, e.message
  end

  def load_pgyer_uploader!
    uploader_path = File.join(__dir__, 'upload_pgyer.rb')
    raise Error, 'Pgyer uploader script (upload_pgyer.rb) was not found beside build_android.rb.' unless File.file?(uploader_path)

    require uploader_path
    PgyerUploader
  end

  def upload_to_pgyer!(apk_path)
    uploader = load_pgyer_uploader!
    args = [apk_path, '--project-dir', @root]
    resolved_key = @pgyer_config ? @pgyer_config[:api_key] : @options[:pgyer_api_key]
    args += ['--api-key', resolved_key] if resolved_key
    resolved_desc = @pgyer_config ? @pgyer_config[:desc] : @options[:pgyer_desc]
    args += ['--desc', resolved_desc] if resolved_desc && !resolved_desc.to_s.empty?
    args += ['--install-type', @options[:pgyer_install_type]] if @options[:pgyer_install_type]
    args += ['--password', @options[:pgyer_password]] if @options[:pgyer_password]
    args += ['--channel', @options[:pgyer_channel]] if @options[:pgyer_channel]
    args << '--no-wait' unless @options[:pgyer_wait]
    args << '--non-interactive'
    selected_targets = @pgyer_config ? @pgyer_config[:notify_targets] : nil
    if selected_targets && !selected_targets.empty?
      selected_targets.each do |t|
        flag = t[:channel] == :bark ? '--bark' : '--notify'
        value = t[:label] ? "#{t[:label]}:#{t[:url]}" : t[:url]
        args += [flag, value]
      end
      secret = @pgyer_config[:feishu_secret]
      args += ['--feishu-secret', secret] if secret
    else
      args << '--no-notify'
    end
    uploader.new(args)
  rescue PgyerUploader::Error => e
    raise Error, e.message
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    AndroidGradleBuilder.new(ARGV)
  rescue AndroidGradleBuilder::Error, OptionParser::ParseError => e
    warn "Error: #{e.message}"
    exit 1
  rescue Interrupt
    warn 'Build cancelled.'
    exit 130
  end
end
