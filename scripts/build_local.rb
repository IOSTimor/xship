#!/usr/bin/env ruby
# frozen_string_literal: true

require 'json'
require 'open3'
require 'optparse'
require 'shellwords'
require 'tmpdir'

class LocalIpaBuilder
  class Error < StandardError; end

  EXCLUDED_DIRECTORIES = %w[.git .build .swiftpm Pods Carthage node_modules build DerivedData vendor].freeze
  EXPORT_METHODS = %w[development ad-hoc enterprise app-store].freeze

  def initialize(argv)
    @options = {
      configuration: 'Release',
      export_method: 'development',
      interactive: true,
      provisioning_updates: true,
      inspect: true,
      pgyer: false,
      pgyer_wait: true,
      notify: [],
      bark: [],
      feishu_secret: nil,
      notify_enabled: true
    }
    @parser = OptionParser.new do |parser|
      parser.banner = "Usage: #{ENV.fetch('SCRIPT_NAME_OVERRIDE', 'xship')} build [PROJECT_DIRECTORY] [options]"
      parser.separator 'Automatically find an iOS app and export a local IPA. Directory defaults to the current directory.'
      parser.on('--project PATH', 'Use a specific .xcodeproj') { |value| @options[:project] = value }
      parser.on('--workspace PATH', 'Use a specific .xcworkspace') { |value| @options[:workspace] = value }
      parser.on('--scheme NAME', 'Use a specific application scheme') { |value| @options[:scheme] = value }
      parser.on('--configuration NAME', 'Build configuration (default: Release)') { |value| @options[:configuration] = value }
      parser.on('--xcode VERSION_OR_PATH', 'Select Xcode by version (e.g. 26, 27.2) or .app path via DEVELOPER_DIR') { |value| @options[:xcode] = value }
      parser.on('--export-method METHOD', EXPORT_METHODS, 'development, ad-hoc, enterprise or app-store (always exports locally)') { |value| @options[:export_method] = value }
      parser.on('--output-dir PATH', 'Output directory (default: PROJECT_DIRECTORY/build)') { |value| @options[:output_dir] = value }
      parser.on('--non-interactive', 'Fail on ambiguity instead of prompting') { @options[:interactive] = false }
      parser.on('--no-provisioning-updates', 'Do not let Xcode refresh automatic signing assets') { @options[:provisioning_updates] = false }
      parser.on('--no-inspect', 'Skip automatic IPA version/domain check after export') { @options[:inspect] = false }
      parser.on('--pgyer', '--upload-pgyer', 'Upload the exported IPA to Pgyer (蒲公英) after build') { @options[:pgyer] = true }
      parser.on('--pgyer-api-key KEY', 'Pgyer API key (overrides PGYER_API_KEY and fastlane/.env)') { |value| @options[:pgyer_api_key] = value }
      parser.on('--pgyer-desc TEXT', 'Pgyer update description (or "auto" / "auto:5" / "auto:<tag>" from git log)') { |value| @options[:pgyer_desc] = value }
      parser.on('--pgyer-install-type TYPE', 'Pgyer install type: 1/public, 2/password, or 3/invite') { |value| @options[:pgyer_install_type] = value }
      parser.on('--pgyer-password PASSWORD', 'Pgyer install password (when install-type is 2/password)') { |value| @options[:pgyer_password] = value }
      parser.on('--pgyer-channel SHORTCUT', 'Pgyer channel shortcut') { |value| @options[:pgyer_channel] = value }
      parser.on('--no-pgyer-wait', 'Do not wait for Pgyer to finish processing after upload') { @options[:pgyer_wait] = false }
      parser.on('--notify URL', 'Send Feishu or Bark notification after upload (repeatable)') { |value| @options[:notify] << value }
      parser.on('--bark URL_OR_KEY', 'Send Bark iOS push notification after upload (repeatable)') { |value| @options[:bark] << value }
      parser.on('--feishu-secret SECRET', 'Feishu custom bot signing secret') { |value| @options[:feishu_secret] = value }
      parser.on('--no-notify', 'Disable automatic notifications after upload') { @options[:notify_enabled] = false }
      parser.on('--dry-run', 'Inspect Xcode and print the plan without installing tools or building') { @options[:dry_run] = true }
      parser.on('-h', '--help', 'Show help') { puts parser; return }
      name = ENV.fetch('SCRIPT_NAME_OVERRIDE', 'xship')
      parser.separator ''
      parser.separator 'Examples:'
      parser.separator "    #{name} build /path/to/app"
      parser.separator "    #{name} build /path/to/app --export-method ad-hoc --output-dir artifacts/ipa"
      parser.separator "    #{name} build /path/to/app --export-method ad-hoc --pgyer --pgyer-desc \"QA build\""
    end
    arguments = @parser.parse(argv)
    raise Error, 'Specify only one project directory' if arguments.length > 1
    raise Error, 'Choose either --project or --workspace' if @options[:project] && @options[:workspace]

    @root = File.expand_path(arguments.first || '.')
    raise Error, "Project directory does not exist: #{@root}" unless File.directory?(@root)
    if %w[.xcodeproj .xcworkspace].include?(File.extname(@root))
      @options[File.extname(@root) == '.xcworkspace' ? :workspace : :project] = @root
      @root = File.dirname(@root)
    end
    @developer_dir = resolve_or_prompt_developer_dir
    if !@options[:pgyer] && (!@options[:pgyer_wait] || %i[pgyer_api_key pgyer_desc pgyer_install_type pgyer_password pgyer_channel].any? { |k| @options[k] })
      raise Error, '--pgyer-* options require --pgyer'
    end
    @pgyer_config = validate_pgyer_options! if @options[:pgyer]
    run
  end

  private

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
    ENV.fetch('PATH', '').split(File::PATH_SEPARATOR).map { |directory| File.join(directory, name) }
       .find { |path| File.file?(path) && File.executable?(path) }
  end

  def capture_json(command)
    env = @developer_dir ? { 'DEVELOPER_DIR' => @developer_dir } : {}
    stdout, stderr, status = Open3.capture3(env, *command, chdir: @root)
    unless status.success?
      detail = stderr.lines.last(8).join.strip
      raise Error, "Xcode inspection failed: #{command.shelljoin}\n#{detail}"
    end
    data = JSON.parse(stdout)
    if data.is_a?(Array)
      errors = data.map { |entry| entry['error'] if entry.is_a?(Hash) }.compact
      raise Error, "Xcode could not load build settings: #{errors.join('; ')}" unless errors.empty?
    end
    data
  rescue JSON::ParserError
    raise Error, "Xcode did not return valid JSON: #{command.shelljoin}"
  end

  def discover(directory = @root, depth = 0)
    return [] if depth > 2

    Dir.children(directory).sort.flat_map do |name|
      path = File.join(directory, name)
      next [] if EXCLUDED_DIRECTORIES.include?(name) || File.symlink?(path) || !File.directory?(path)
      next [path] if %w[.xcodeproj .xcworkspace].include?(File.extname(path))

      discover(path, depth + 1)
    end
  end

  def choose(label, entries, flag)
    return entries.first if entries.length == 1

    choices = entries.each_with_index.map { |entry, index| "  #{index + 1}. #{entry}" }.join("\n")
    unless @options[:interactive]
      raise Error, "Multiple #{label}s found:\n#{choices}\nChoose one with #{flag}."
    end
    begin
      File.open('/dev/tty', 'r+') do |terminal|
        unless terminal.tty?
          raise Error, "Multiple #{label}s found:\n#{choices}\nChoose one with #{flag}."
        end
        terminal.puts "Multiple #{label}s found:\n#{choices}"
        loop do
          terminal.print "Select #{label} [1-#{entries.length}]: "
          terminal.flush
          input = terminal.gets
          raise Error, "No selection received. Use #{flag}." unless input
          index = Integer(input.strip, 10) rescue nil
          return entries[index - 1] if index && index.between?(1, entries.length)
          terminal.puts 'Enter a number from the list.'
        end
      end
    rescue Errno::ENXIO, Errno::ENODEV, Errno::ENOENT, Errno::EACCES
      raise Error, "Multiple #{label}s found:\n#{choices}\nChoose one with #{flag}."
    end
  end

  def find_container
    explicit = @options[:workspace] || @options[:project]
    if explicit
      path = File.expand_path(explicit, @root)
      expected = @options[:workspace] ? '.xcworkspace' : '.xcodeproj'
      raise Error, "Expected an existing #{expected}: #{path}" unless File.directory?(path) && File.extname(path) == expected
      return path
    end
    containers = discover
    workspaces = containers.select { |path| File.extname(path) == '.xcworkspace' }
    candidates = workspaces.empty? ? containers : workspaces
    raise Error, "No Xcode project/workspace found under #{@root}" if candidates.empty?

    choose('project/workspace', candidates, '--workspace PATH or --project PATH')
  end

  def build_settings(scheme)
    capture_json([@xcodebuild, *@container_arguments, '-scheme', scheme, '-configuration', @options[:configuration],
                  '-sdk', 'iphoneos', '-destination', 'generic/platform=iOS', '-derivedDataPath', @inspection_directory, '-showBuildSettings', '-json'])
  end

  def ios_app_settings(entries)
    entries.map do |entry|
      settings = entry['buildSettings'] || {}
      application = settings['PRODUCT_TYPE'] == 'com.apple.product-type.application' || settings['WRAPPER_EXTENSION'] == 'app'
      platforms = settings.fetch('SUPPORTED_PLATFORMS', '').split
      ios = platforms.empty? ? settings.fetch('SDKROOT', '').match?(/iphoneos|iPhoneOS/) : platforms.include?('iphoneos')
      settings if application && ios
    end.compact
  end

  def find_scheme
    listing = capture_json([@xcodebuild, *@container_arguments, '-list', '-json'])
    schemes = (listing.dig('workspace', 'schemes') || listing.dig('project', 'schemes') || []).uniq.sort
    raise Error, 'No schemes found. Create/share an application scheme in Xcode.' if schemes.empty?
    if @options[:scheme]
      raise Error, "Unknown scheme #{@options[:scheme]}. Available: #{schemes.join(', ')}" unless schemes.include?(@options[:scheme])
      schemes = [@options[:scheme]]
    end
    @settings = {}
    candidates = schemes.select do |scheme|
      begin
        @settings[scheme] = build_settings(scheme)
        apps = ios_app_settings(@settings[scheme])
        apps.length == 1
      rescue Error => error
        raise if @options[:scheme] || schemes.length == 1
        warn "Skipping scheme #{scheme}: #{error.message}"
        false
      end
    end
    raise Error, 'No unambiguous iOS application scheme found. Select an iOS app scheme with --scheme NAME.' if candidates.empty?

    choose('application scheme', candidates, '--scheme NAME')
  end

  def export_options
    app = ios_app_settings(@settings.fetch(@scheme)).first
    raise Error, 'Code signing is disabled for this application. Configure iOS device signing in Xcode.' if app['CODE_SIGNING_ALLOWED'] == 'NO'
    options = { 'method' => @options[:export_method], 'destination' => 'export' }
    team = app['DEVELOPMENT_TEAM'].to_s.strip
    options['teamID'] = team unless team.empty?
    style = app['CODE_SIGN_STYLE'].to_s.downcase
    options['signingStyle'] = style if %w[automatic manual].include?(style)
    profiles = {}
    @settings.fetch(@scheme).each do |entry|
      settings = entry['buildSettings'] || {}
      identifier = settings['PRODUCT_BUNDLE_IDENTIFIER'].to_s
      profile = settings['PROVISIONING_PROFILE_SPECIFIER'].to_s.strip
      profile = settings['PROVISIONING_PROFILE'].to_s.strip if profile.empty?
      profiles[identifier] = profile unless identifier.empty? || profile.empty?
    end
    options['provisioningProfiles'] = profiles unless profiles.empty?
    options
  end

  def escape_xml(value)
    value.gsub('&', '&amp;').gsub('<', '&lt;').gsub('>', '&gt;')
  end

  def write_plist(path, values)
    serialize = lambda do |value|
      if value.is_a?(Hash)
        '<dict>' + value.map { |key, item| "<key>#{escape_xml(key)}</key>#{serialize.call(item)}" }.join + '</dict>'
      else
        "<string>#{escape_xml(value)}</string>"
      end
    end
    File.write(path, '<?xml version="1.0" encoding="UTF-8"?>' +
                     '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">' +
                     '<plist version="1.0">' + serialize.call(values) + '</plist>')
  end

  def fastlane
    command = executable('fastlane')
    return command if command

    brew = executable('brew')
    raise Error, 'fastlane was not found. Install it with Homebrew: brew install fastlane' unless brew
    puts 'fastlane not found; installing it with Homebrew...'
    raise Error, 'Homebrew could not install fastlane' unless system(brew, 'install', 'fastlane')

    executable('fastlane') || raise(Error, 'fastlane was installed but is not on PATH')
  end

  def run
    @xcodebuild = executable('xcodebuild') || raise(Error, 'Xcode is required. Install Xcode and select its developer directory.')
    @container = find_container
    @container_arguments = [File.extname(@container) == '.xcworkspace' ? '-workspace' : '-project', @container]
    Dir.mktmpdir('ios-ipa-inspect-') do |directory|
      @inspection_directory = directory
      @scheme = find_scheme
    end
    options = export_options
    output = File.expand_path(@options[:output_dir] || 'build', @root)
    name = @scheme.gsub(%r{[/\\]}, '-') + '-' + Time.now.strftime('%Y%m%d-%H%M%S') + '.ipa'
    puts "Project: #{@container}\nScheme: #{@scheme}\nConfiguration: #{@options[:configuration]}"
    puts "Xcode: #{@developer_dir}" if @developer_dir
    puts "Signing: #{options['signingStyle'] || 'from Xcode'}; team: #{options['teamID'] || 'from signing profile'}"
    puts "Export: #{options['method']} (local file)\nIPA: #{File.join(output, name)}"
    if @pgyer_config
      key_info = @pgyer_config[:api_key_label] ? "#{@pgyer_config[:api_key_label]}, via #{@pgyer_config[:api_key_source]}" : "via #{@pgyer_config[:api_key_source]}"
      puts "Pgyer: enabled (API key #{key_info}, install type: #{@pgyer_config[:install_type]})"
      if @pgyer_config[:notify_targets] && !@pgyer_config[:notify_targets].empty?
        summary = @pgyer_config[:notify_targets].map { |t| XshipNotifier.format_target_display(t) }.join(', ')
        puts "Notify: #{summary}#{@pgyer_config[:feishu_secret] ? ' [feishu-signed]' : ''}"
      end
    end
    if @options[:dry_run]
      puts 'Dry run complete. No tools installed and no archive/export performed.'
      return
    end

    command = fastlane
    # Isolate gym from the app's Fastfile, Gymfile, plugins, dotenv and Bundler config.
    Dir.mktmpdir('ios-local-ipa-') do |temporary|
      plist = File.join(temporary, 'ExportOptions.plist')
      write_plist(plist, options)
      arguments = [command, 'run', 'build_app', "#{@container_arguments.first.delete_prefix('-')}:#{@container}",
                   "scheme:#{@scheme}", "configuration:#{@options[:configuration]}", 'sdk:iphoneos',
                   'destination:generic/platform=iOS', "export_method:#{@options[:export_method]}",
                   "export_options:#{plist}", "output_directory:#{output}", "output_name:#{name}", 'clean:true']
      if options['signingStyle'] == 'automatic' && @options[:provisioning_updates]
        arguments.concat(['xcargs:-allowProvisioningUpdates', 'export_xcargs:-allowProvisioningUpdates'])
      end
      environment = ENV.keys.select { |key| key.start_with?('GYM_', 'BUNDLE_') }.each_with_object({}) { |key, clean| clean[key] = nil }
      environment.merge!('RUBYOPT' => nil, 'FASTLANE_SKIP_UPDATE_CHECK' => '1', 'FASTLANE_OPT_OUT_USAGE' => '1')
      environment['DEVELOPER_DIR'] = @developer_dir if @developer_dir
      success = system(environment, *arguments, chdir: temporary)
      raise Error, 'IPA export failed. Review the Xcode/fastlane error above; check signing and project dependencies.' unless success
    end
    ipa = File.join(output, name)
    raise Error, "fastlane completed but did not produce #{ipa}" unless File.file?(ipa)

    puts "IPA generated: #{ipa}"
    dsym = Dir.glob(File.join(output, '*.dSYM.zip')).max_by { |p| File.mtime(p) }
    puts "dSYM archived: #{dsym}" if dsym
    run_ipa_inspect(ipa) if @options[:inspect]
    if @options[:pgyer]
      upload_to_pgyer!(ipa)
    else
      record_local_history(ipa, 'ios', symbols_path: dsym)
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
      app_name: @scheme || File.basename(pkg_path, File.extname(pkg_path)),
      branch: git_ctx ? git_ctx[:branch] : nil,
      commit: git_ctx ? git_ctx[:commit] : nil
    )
  rescue StandardError
    nil
  end

  def validate_pgyer_options!
    if @options[:export_method] == 'app-store'
      raise Error, 'Cannot upload an app-store IPA to Pgyer. Use --export-method ad-hoc, enterprise, or development.'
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
      platform: 'ios',
      interactive: @options[:interactive]
    )
    config.merge(notify_targets: targets, feishu_secret: secret, desc: resolved_desc)
  rescue PgyerUploader::Error => e
    raise Error, e.message
  end

  def load_pgyer_uploader!
    uploader_path = File.join(__dir__, 'upload_pgyer.rb')
    raise Error, 'Pgyer uploader script (upload_pgyer.rb) was not found beside build_local.rb.' unless File.file?(uploader_path)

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

  def run_ipa_inspect(ipa_path)
    inspector = File.join(__dir__, 'inspect_ipa.rb')
    return unless File.file?(inspector)
    return unless File.binread(ipa_path, 2) == 'PK'

    system('ruby', inspector, ipa_path)
  rescue StandardError => e
    warn "Warning: IPA inspect skipped: #{e.message}"
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    LocalIpaBuilder.new(ARGV)
  rescue LocalIpaBuilder::Error, OptionParser::ParseError => error
    warn "Error: #{error.message}"
    exit 1
  rescue Interrupt
    warn 'Build cancelled.'
    exit 130
  end
end
