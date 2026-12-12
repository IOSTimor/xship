#!/usr/bin/env ruby
# frozen_string_literal: true

require 'fileutils'
require 'open3'
require 'optparse'
require 'shellwords'

# Standalone Flutter iOS/Android builder for local and CI workflows.
class FlutterIpaBuilder
  class Error < StandardError; end

  EXPORT_METHODS = %w[development ad-hoc enterprise app-store].freeze
  PLATFORMS = %w[ios android all both].freeze
  ANDROID_FORMATS = %w[apk appbundle].freeze

  def initialize(argv)
    @options = {
      platform: 'ios',
      android_format: 'apk',
      split_per_abi: false,
      export_method: 'development',
      export_method_explicit: false,
      dart_defines: [],
      dart_define_files: [],
      clean: false,
      skip_pub_get: false,
      fvm: false,
      interactive: true,
      inspect: true,
      pgyer: false,
      pgyer_wait: true,
      notify: [],
      bark: [],
      feishu_secret: nil,
      notify_enabled: true,
      dry_run: false
    }
    name = ENV.fetch('SCRIPT_NAME_OVERRIDE', 'xship')
    parser = OptionParser.new do |options|
      options.banner = "Usage: #{name} flutter [PROJECT_DIRECTORY] [options]"
      options.separator 'Build Flutter iOS (.ipa) and/or Android (.apk/.aab) packages. Directory defaults to the current directory.'
      options.on('--platform PLATFORM', PLATFORMS, 'Target platform: ios (default), android, or all/both') do |value|
        @options[:platform] = (value == 'both' ? 'all' : value)
      end
      options.on('--android-format FORMAT', ANDROID_FORMATS, 'Android output format: apk (default) or appbundle') do |value|
        @options[:android_format] = value
      end
      options.on('--split-per-abi', 'Build separate Android APKs per ABI (only with --android-format apk)') do
        @options[:split_per_abi] = true
      end
      options.on('--export-method METHOD', EXPORT_METHODS, 'iOS export method: development, ad-hoc, enterprise or app-store (default: development)') do |value|
        @options[:export_method] = value
        @options[:export_method_explicit] = true
      end
      options.on('--export-options-plist PATH', 'Use a custom iOS ExportOptions.plist instead of --export-method') do |value|
        @options[:export_options_plist] = value
      end
      options.on('--flavor NAME', 'Build a specific Flutter flavor') { |value| @options[:flavor] = value }
      options.on('--target PATH', 'Main entry-point file (e.g. lib/main_prod.dart)') { |value| @options[:target] = value }
      options.on('--build-name VERSION', 'Override version name (e.g. 1.2.0)') { |value| @options[:build_name] = value }
      options.on('--build-number NUMBER', 'Override build number (e.g. 42)') { |value| @options[:build_number] = value }
      options.on('--dart-define KEY=VALUE', 'Pass a --dart-define entry (repeatable)') { |value| @options[:dart_defines] << value }
      options.on('--dart-define-from-file PATH', 'Pass a --dart-define-from-file path (repeatable)') { |value| @options[:dart_define_files] << value }
      options.on('--output-dir PATH', 'Copy exported artifacts into this directory (default: build/ipa, build/apk, or build/artifacts)') do |value|
        @options[:output_dir] = value
      end
      options.on('--flutter-bin PATH', 'Path to a specific flutter executable') { |value| @options[:flutter_bin] = value }
      options.on('--fvm', 'Run Flutter through `fvm flutter`') { @options[:fvm] = true }
      options.on('--xcode VERSION_OR_PATH', 'Select Xcode by version (e.g. 26, 27.2) or .app path via DEVELOPER_DIR') { |value| @options[:xcode] = value }
      options.on('--non-interactive', 'Do not prompt when multiple Xcode versions or Pgyer keys are present') { @options[:interactive] = false }
      options.on('--clean', 'Run `flutter clean` before building') { @options[:clean] = true }
      options.on('--skip-pub-get', 'Skip `flutter pub get` before building') { @options[:skip_pub_get] = true }
      options.on('--no-inspect', 'Skip automatic IPA version/domain check after iOS export') { @options[:inspect] = false }
      options.on('--pgyer', '--upload-pgyer', 'Upload exported IPA/APK package(s) to Pgyer (蒲公英) after build') { @options[:pgyer] = true }
      options.on('--pgyer-api-key KEY', 'Pgyer API key (overrides PGYER_API_KEY and fastlane/.env)') { |value| @options[:pgyer_api_key] = value }
      options.on('--pgyer-desc TEXT', 'Pgyer update description (or "auto" / "auto:5" / "auto:<tag>" from git log)') { |value| @options[:pgyer_desc] = value }
      options.on('--pgyer-install-type TYPE', 'Pgyer install type: 1/public, 2/password, or 3/invite') { |value| @options[:pgyer_install_type] = value }
      options.on('--pgyer-password PASSWORD', 'Pgyer install password (when install-type is 2/password)') { |value| @options[:pgyer_password] = value }
      options.on('--pgyer-channel SHORTCUT', 'Pgyer channel shortcut') { |value| @options[:pgyer_channel] = value }
      options.on('--no-pgyer-wait', 'Do not wait for Pgyer to finish processing after upload') { @options[:pgyer_wait] = false }
      options.on('--notify URL', 'Send Feishu or Bark notification after upload (repeatable)') { |value| @options[:notify] << value }
      options.on('--bark URL_OR_KEY', 'Send Bark iOS push notification after upload (repeatable)') { |value| @options[:bark] << value }
      options.on('--feishu-secret SECRET', 'Feishu custom bot signing secret') { |value| @options[:feishu_secret] = value }
      options.on('--no-notify', 'Disable automatic notifications after upload') { @options[:notify_enabled] = false }
      options.on('--dry-run', 'Validate project and print the build commands without running Flutter') { @options[:dry_run] = true }
      options.on('-h', '--help', 'Show help') { puts options; return }
      options.separator ''
      options.separator 'Examples:'
      options.separator "    #{name} flutter /path/to/flutter-app --export-method ad-hoc"
      options.separator "    #{name} flutter /path/to/flutter-app --platform android --pgyer --pgyer-desc \"Android QA\""
      options.separator "    #{name} flutter /path/to/flutter-app --platform all --export-method ad-hoc --pgyer --pgyer-desc \"QA build\""
    end

    arguments = parser.parse(argv)
    raise Error, 'Specify only one project directory' if arguments.length > 1
    raise Error, 'Choose either --fvm or --flutter-bin' if @options[:fvm] && @options[:flutter_bin]
    if @options[:export_options_plist] && @options[:export_method_explicit]
      raise Error, 'Choose either --export-method or --export-options-plist'
    end
    if !build_ios? && @options[:export_options_plist]
      raise Error, '--export-options-plist is only supported when building iOS (--platform ios or all)'
    end
    if @options[:split_per_abi] && (!build_android? || @options[:android_format] != 'apk')
      raise Error, '--split-per-abi is only supported with Android APK builds (--platform android/all --android-format apk)'
    end

    @root = File.expand_path(arguments.first || '.')
    validate_project!
    validate_options!
    @developer_dir = build_ios? ? resolve_or_prompt_developer_dir : nil
    if !@options[:pgyer] && (!@options[:pgyer_wait] || %i[pgyer_api_key pgyer_desc pgyer_install_type pgyer_password pgyer_channel].any? { |k| @options[k] })
      raise Error, '--pgyer-* options require --pgyer'
    end
    @pgyer_config = validate_pgyer_options! if @options[:pgyer]
    run
  end

  private

  def build_ios?
    %w[ios all].include?(@options[:platform])
  end

  def build_android?
    %w[android all].include?(@options[:platform])
  end

  def installed_xcode_apps
    apps_dir = ENV.fetch('XSHIP_XCODE_APPS_DIR', '/Applications')
    Dir.glob(File.join(apps_dir, 'Xcode*.app'))
       .select { |app| File.directory?(File.join(app, 'Contents', 'Developer')) }
       .sort
  end

  def xcode_short_version(app_path)
    plist = File.join(app_path, 'Contents', 'Info.plist')
    return nil unless File.file?(plist)

    stdout, status = Open3.capture2('/usr/libexec/PlistBuddy', '-c', 'Print :CFBundleShortVersionString', plist)
    return nil unless status.success?

    ver = stdout.strip
    ver.empty? ? nil : ver
  rescue StandardError
    nil
  end

  def active_developer_dir
    stdout, status = Open3.capture2('xcode-select', '-p')
    status.success? ? stdout.strip : nil
  rescue StandardError
    nil
  end

  def resolve_or_prompt_developer_dir
    return resolve_developer_dir(@options[:xcode]) if @options[:xcode]
    return nil if ENV['DEVELOPER_DIR'] && !ENV['DEVELOPER_DIR'].strip.empty?

    apps = installed_xcode_apps
    return nil if apps.length <= 1
    return nil unless @options[:interactive] && !ENV['CI']

    interactive_io = ($stdin.tty? && $stdout.tty?) || ENV['XSHIP_FORCE_XCODE_PROMPT'] == '1'
    return nil unless interactive_io

    current = active_developer_dir
    default_index = apps.index { |app| File.join(app, 'Contents', 'Developer') == current } || 0

    lines = apps.each_with_index.map do |app, index|
      version = xcode_short_version(app)
      label = version ? "#{File.basename(app)} (#{version})" : File.basename(app)
      tag = (index == default_index) ? ' [default]' : ''
      "  #{index + 1}. #{label}#{tag}"
    end

    $stdout.puts "Multiple Xcode versions found:\n#{lines.join("\n")}"
    loop do
      $stdout.print "Select Xcode [1-#{apps.length}, Enter for #{default_index + 1}]: "
      $stdout.flush
      input = $stdin.gets
      return File.join(apps[default_index], 'Contents', 'Developer') if input.nil? || input.strip.empty?

      index = Integer(input.strip, 10) rescue nil
      return File.join(apps[index - 1], 'Contents', 'Developer') if index && index.between?(1, apps.length)

      $stdout.puts "Enter a number from 1 to #{apps.length}, or press Enter for default."
    end
  end

  def resolve_developer_dir(selector)
    raise Error, 'Empty value for --xcode' if selector.to_s.strip.empty?

    if selector.include?(File::SEPARATOR) || selector.end_with?('.app')
      expanded = File.expand_path(selector)
      candidate = File.directory?(File.join(expanded, 'Contents', 'Developer')) ? File.join(expanded, 'Contents', 'Developer') : expanded
      raise Error, "Xcode developer directory not found: #{selector}" unless File.directory?(candidate) && File.basename(candidate) == 'Developer'
      return candidate
    end

    apps_dir = ENV.fetch('XSHIP_XCODE_APPS_DIR', '/Applications')
    apps = Dir.glob(File.join(apps_dir, 'Xcode*.app')).select { |app| File.directory?(File.join(app, 'Contents', 'Developer')) }.sort
    token = selector.strip.downcase
    exact = apps.select do |app|
      base = File.basename(app, '.app').downcase
      base == token || %W[xcode-#{token} xcode_#{token} xcode\ #{token} xcode#{token}].include?(base)
    end
    matches = exact.empty? ? apps.select { |app| File.basename(app, '.app').downcase.match?(/\Axcode[-_ ]?#{Regexp.escape(token)}(?:\.|\z)/) } : exact
    if matches.empty?
      available = apps.empty? ? 'none' : apps.map { |app| File.basename(app) }.join(', ')
      raise Error, "No Xcode matching '#{selector}' found in #{apps_dir} (available: #{available})"
    end
    if matches.length > 1
      raise Error, "Multiple Xcode versions match '#{selector}': #{matches.map { |app| File.basename(app) }.join(', ')}. Specify a more exact version."
    end

    File.join(matches.first, 'Contents', 'Developer')
  end

  def executable(name)
    if name.include?(File::SEPARATOR)
      return File.expand_path(name) if File.file?(name) && File.executable?(name)

      return nil
    end

    ENV.fetch('PATH', '').split(File::PATH_SEPARATOR).map { |directory| File.join(directory, name) }
       .find { |path| File.file?(path) && File.executable?(path) }
  end

  def validate_project!
    raise Error, "Project directory does not exist: #{@root}" unless File.directory?(@root)
    raise Error, "Not a Flutter project (missing pubspec.yaml): #{@root}" unless File.file?(File.join(@root, 'pubspec.yaml'))
    if build_ios? && !File.directory?(File.join(@root, 'ios'))
      raise Error, "Flutter iOS directory not found: #{File.join(@root, 'ios')}"
    end
    if build_android? && !File.directory?(File.join(@root, 'android'))
      raise Error, "Flutter Android directory not found: #{File.join(@root, 'android')}"
    end
  end

  def default_output_dir
    case @options[:platform]
    when 'ios'
      File.join(@root, 'build', 'ipa')
    when 'android'
      File.join(@root, 'build', @options[:android_format] == 'appbundle' ? 'appbundle' : 'apk')
    else
      File.join(@root, 'build', 'artifacts')
    end
  end

  def validate_options!
    %i[flavor target build_name build_number flutter_bin output_dir export_options_plist].each do |key|
      value = @options[key]
      raise Error, "Empty value for --#{key.to_s.tr('_', '-')}" if value.is_a?(String) && value.strip.empty?
    end
    @options[:dart_defines].each do |entry|
      raise Error, 'Empty value for --dart-define' if entry.strip.empty?
    end
    @options[:dart_define_files].each do |path|
      resolved = File.expand_path(path, @root)
      raise Error, "Dart define file does not exist: #{resolved}" unless File.file?(resolved)
    end
    if @options[:export_options_plist]
      @plist_path = File.expand_path(@options[:export_options_plist], @root)
      raise Error, "Export options plist does not exist: #{@plist_path}" unless File.file?(@plist_path)
    end
    @output_dir = File.expand_path(@options[:output_dir] || default_output_dir)
  end

  def flutter_command_prefix
    if @options[:fvm]
      unless @options[:dry_run] || executable('fvm')
        raise Error, 'fvm is required when --fvm is set, but was not found on PATH.'
      end
      return %w[fvm flutter]
    end

    binary = @options[:flutter_bin] || 'flutter'
    unless @options[:dry_run] || executable(binary)
      raise Error, "Flutter executable not found: #{binary}. Install Flutter or pass --flutter-bin PATH."
    end
    [binary]
  end

  def common_build_flags
    flags = []
    flags += ['--flavor', @options[:flavor]] if @options[:flavor]
    flags += ['--target', @options[:target]] if @options[:target]
    flags += ["--build-name=#{@options[:build_name]}"] if @options[:build_name]
    flags += ["--build-number=#{@options[:build_number]}"] if @options[:build_number]
    @options[:dart_defines].each { |entry| flags += ["--dart-define=#{entry}"] }
    @options[:dart_define_files].each do |path|
      flags += ["--dart-define-from-file=#{File.expand_path(path, @root)}"]
    end
    flags
  end

  def build_ipa_command(prefix)
    command = prefix + %w[build ipa --release]
    if @plist_path
      command += ["--export-options-plist=#{@plist_path}"]
    else
      command += ["--export-method=#{@options[:export_method]}"]
    end
    command + common_build_flags
  end

  def build_android_command(prefix)
    subcommand = @options[:android_format] == 'appbundle' ? 'appbundle' : 'apk'
    command = prefix + ['build', subcommand, '--release']
    command << '--split-per-abi' if @options[:split_per_abi] && subcommand == 'apk'
    command + common_build_flags
  end

  def run
    prefix = flutter_command_prefix
    commands = []
    commands << (prefix + ['clean']) if @options[:clean]
    commands << (prefix + %w[pub get]) unless @options[:skip_pub_get]
    commands << build_ipa_command(prefix) if build_ios?
    commands << build_android_command(prefix) if build_android?

    puts "Project: #{@root}"
    puts "Platform: #{@options[:platform]}"
    puts "Flutter: #{prefix.shelljoin}"
    puts "Xcode: #{@developer_dir}" if @developer_dir
    puts "Output: #{@output_dir}"
    if @pgyer_config
      key_info = @pgyer_config[:api_key_label] ? "#{@pgyer_config[:api_key_label]}, via #{@pgyer_config[:api_key_source]}" : "via #{@pgyer_config[:api_key_source]}"
      puts "Pgyer: enabled (API key #{key_info}, install type: #{@pgyer_config[:install_type]})"
      if @pgyer_config[:notify_targets] && !@pgyer_config[:notify_targets].empty?
        summary = @pgyer_config[:notify_targets].map { |t| XshipNotifier.format_target_display(t) }.join(', ')
        puts "Notify: #{summary}#{@pgyer_config[:feishu_secret] ? ' [feishu-signed]' : ''}"
      end
    end
    commands.each_with_index do |command, index|
      puts "Step #{index + 1}: #{command.shelljoin}"
    end

    if @options[:dry_run]
      puts 'Dry run complete. No Flutter commands were executed.'
      return
    end

    child_env = @developer_dir ? { 'DEVELOPER_DIR' => @developer_dir } : {}
    commands.each do |command|
      ok = system(child_env, *command, chdir: @root)
      next if ok

      code = $? ? $?.exitstatus : 1
      raise Error, "Command failed (exit #{code}): #{command.shelljoin}"
    end

    @uploaded_results = []
    export_ipa! if build_ios?
    export_android! if build_android?
    send_combined_notifications_if_needed!
  end

  def dual_pgyer_upload?
    @options[:pgyer] && build_ios? && build_android? && @options[:android_format] == 'apk'
  end

  def send_combined_notifications_if_needed!
    return unless dual_pgyer_upload? && @uploaded_results.any?

    targets = @pgyer_config ? @pgyer_config[:notify_targets] : nil
    return if targets.nil? || targets.empty?

    notifier_path = File.join(__dir__, 'notify.rb')
    return unless File.file?(notifier_path)

    require notifier_path
    XshipNotifier.send_combined(
      targets: targets,
      items: @uploaded_results,
      feishu_secret: @pgyer_config[:feishu_secret]
    )
  end

  def export_ipa!
    ipa_dir = File.join(@root, 'build', 'ios', 'ipa')
    candidates = Dir.glob(File.join(ipa_dir, '*.ipa')).sort_by { |path| File.mtime(path) }
    source = candidates.last
    raise Error, "Flutter build completed, but no .ipa file was found in #{ipa_dir}" unless source && File.file?(source)

    FileUtils.mkdir_p(@output_dir)
    destination = File.join(@output_dir, File.basename(source))
    FileUtils.cp(source, destination) unless File.expand_path(source) == File.expand_path(destination)
    puts "IPA exported: #{destination}"
    dsym_path = archive_ios_dsyms(File.basename(destination, '.ipa'))
    puts "dSYM archived: #{dsym_path}" if dsym_path
    run_ipa_inspect(destination) if @options[:inspect]
    if @options[:pgyer]
      upload_to_pgyer!(destination)
    else
      record_local_history(destination, 'ios', symbols_path: dsym_path)
    end
  end

  def archive_ios_dsyms(base_name)
    dsyms_dir = File.join(@root, 'build', 'ios', 'archive', 'Runner.xcarchive', 'dSYMs')
    return nil unless File.directory?(dsyms_dir) && !Dir.glob(File.join(dsyms_dir, '*.dSYM')).empty?

    symbols_dir = File.join(@output_dir, 'symbols')
    FileUtils.mkdir_p(symbols_dir)
    zip_target = File.join(symbols_dir, "#{base_name}.dSYMs.zip")
    ok = system('zip', '-qr', zip_target, '.', chdir: dsyms_dir, out: File::NULL, err: File::NULL)
    ok && File.file?(zip_target) ? zip_target : nil
  rescue StandardError
    nil
  end

  def archive_android_mapping
    mapping_dir = File.join(@root, 'build', 'app', 'outputs', 'mapping')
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

  def export_android!
    FileUtils.mkdir_p(@output_dir)
    if @options[:android_format] == 'appbundle'
      bundle_dir = File.join(@root, 'build', 'app', 'outputs', 'bundle')
      candidates = Dir.glob(File.join(bundle_dir, '**', '*.aab')).sort_by { |path| File.mtime(path) }
      source = candidates.last
      raise Error, "Flutter build completed, but no .aab file was found in #{bundle_dir}" unless source && File.file?(source)

      destination = File.join(@output_dir, File.basename(source))
      FileUtils.cp(source, destination) unless File.expand_path(source) == File.expand_path(destination)
      puts "AAB exported: #{destination}"
      return
    end

    apk_dir = File.join(@root, 'build', 'app', 'outputs', 'flutter-apk')
    all_apks = Dir.glob(File.join(apk_dir, '*.apk')).select { |path| File.file?(path) }
    release_apks = all_apks.reject { |path| File.basename(path).downcase.include?('debug') }
    pool = release_apks.empty? ? all_apks : release_apks

    selected =
      if @options[:split_per_abi]
        pool.sort
      else
        latest = pool.max_by { |path| File.mtime(path) }
        latest ? [latest] : []
      end

    raise Error, "Flutter build completed, but no .apk file was found in #{apk_dir}" if selected.empty?

    mapping_path = archive_android_mapping
    puts "Mapping archived: #{mapping_path}" if mapping_path

    selected.each do |source|
      destination = File.join(@output_dir, File.basename(source))
      FileUtils.cp(source, destination) unless File.expand_path(source) == File.expand_path(destination)
      puts "APK exported: #{destination}"
      if @options[:pgyer]
        upload_to_pgyer!(destination)
      else
        record_local_history(destination, 'android', symbols_path: mapping_path)
      end
    end
  end

  def record_local_history(pkg_path, platform, symbols_path: nil)
    history_path = File.join(__dir__, 'history.rb')
    return unless File.file?(history_path)

    require history_path
    git_ctx = nil
    changelog_path = File.join(__dir__, 'changelog.rb')
    if File.file?(changelog_path)
      require changelog_path
      git_ctx = XshipChangelog.git_context(@root)
    end
    XshipHistory.record(
      project: @root,
      platform: platform,
      package_path: pkg_path,
      symbols_path: symbols_path,
      size_mb: (File.size(pkg_path).to_f / (1024 * 1024)).round(2),
      app_name: File.basename(pkg_path, File.extname(pkg_path)),
      version: @options[:build_name],
      build_version: @options[:build_number],
      branch: git_ctx ? git_ctx[:branch] : nil,
      commit: git_ctx ? git_ctx[:commit] : nil
    )
  rescue StandardError
    nil
  end

  def validate_pgyer_options!
    if build_ios? && !@plist_path && @options[:export_method] == 'app-store'
      raise Error, 'Cannot upload an app-store IPA to Pgyer. Use --export-method ad-hoc, enterprise, or development.'
    end
    if build_android? && @options[:android_format] == 'appbundle'
      raise Error, 'Cannot upload an Android App Bundle (.aab) to Pgyer. Use --android-format apk.'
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
      platform: @options[:platform] == 'all' ? nil : @options[:platform],
      interactive: @options[:interactive]
    )
    config.merge(notify_targets: targets, feishu_secret: secret, desc: resolved_desc)
  rescue PgyerUploader::Error => e
    raise Error, e.message
  end

  def load_pgyer_uploader!
    uploader_path = File.join(__dir__, 'upload_pgyer.rb')
    raise Error, 'Pgyer uploader script (upload_pgyer.rb) was not found beside build_flutter.rb.' unless File.file?(uploader_path)

    require uploader_path
    PgyerUploader
  end

  def upload_to_pgyer!(ipa_path)
    uploader = load_pgyer_uploader!
    args = [ipa_path, '--project-dir', @root]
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
    if !dual_pgyer_upload? && selected_targets && !selected_targets.empty?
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
    instance = uploader.new(args)
    @uploaded_results << instance.last_result if instance.last_result
  rescue PgyerUploader::Error => e
    raise Error, e.message
  end

  def run_ipa_inspect(ipa_path)
    inspector = File.join(__dir__, 'inspect_ipa.rb')
    return unless File.file?(inspector)
    return unless File.binread(ipa_path, 2) == 'PK'

    system('ruby', inspector, ipa_path)
  rescue StandardError => e
    warn "Warning: IPA inspect skipped: #{e.message}"
  end
end

begin
  FlutterIpaBuilder.new(ARGV)
rescue FlutterIpaBuilder::Error, OptionParser::ParseError => e
  warn "Error: #{e.message}"
  exit 1
end
