#!/usr/bin/env ruby
# frozen_string_literal: true

require 'fileutils'
require 'optparse'
require 'shellwords'

# Standalone Flutter iOS IPA builder for local and CI workflows.
class FlutterIpaBuilder
  class Error < StandardError; end

  EXPORT_METHODS = %w[development ad-hoc enterprise app-store].freeze

  def initialize(argv)
    @options = {
      export_method: 'development',
      export_method_explicit: false,
      dart_defines: [],
      dart_define_files: [],
      clean: false,
      skip_pub_get: false,
      fvm: false,
      inspect: true,
      dry_run: false
    }
    name = ENV.fetch('SCRIPT_NAME_OVERRIDE', 'xship')
    parser = OptionParser.new do |options|
      options.banner = "Usage: #{name} flutter [PROJECT_DIRECTORY] [options]"
      options.separator 'Build a Flutter iOS IPA via `flutter build ipa`. Directory defaults to the current directory.'
      options.on('--export-method METHOD', EXPORT_METHODS, 'development, ad-hoc, enterprise or app-store (default: development)') do |value|
        @options[:export_method] = value
        @options[:export_method_explicit] = true
      end
      options.on('--export-options-plist PATH', 'Use a custom ExportOptions.plist instead of --export-method') do |value|
        @options[:export_options_plist] = value
      end
      options.on('--flavor NAME', 'Build a specific Flutter flavor') { |value| @options[:flavor] = value }
      options.on('--target PATH', 'Main entry-point file (e.g. lib/main_prod.dart)') { |value| @options[:target] = value }
      options.on('--build-name VERSION', 'Override CFBundleShortVersionString (e.g. 1.2.0)') { |value| @options[:build_name] = value }
      options.on('--build-number NUMBER', 'Override CFBundleVersion (e.g. 42)') { |value| @options[:build_number] = value }
      options.on('--dart-define KEY=VALUE', 'Pass a --dart-define entry (repeatable)') { |value| @options[:dart_defines] << value }
      options.on('--dart-define-from-file PATH', 'Pass a --dart-define-from-file path (repeatable)') { |value| @options[:dart_define_files] << value }
      options.on('--output-dir PATH', 'Copy exported IPA into this directory (default: PROJECT_DIRECTORY/build/ipa)') do |value|
        @options[:output_dir] = value
      end
      options.on('--flutter-bin PATH', 'Path to a specific flutter executable') { |value| @options[:flutter_bin] = value }
      options.on('--fvm', 'Run Flutter through `fvm flutter`') { @options[:fvm] = true }
      options.on('--xcode VERSION_OR_PATH', 'Select Xcode by version (e.g. 26, 27.2) or .app path via DEVELOPER_DIR') { |value| @options[:xcode] = value }
      options.on('--clean', 'Run `flutter clean` before building') { @options[:clean] = true }
      options.on('--skip-pub-get', 'Skip `flutter pub get` before building') { @options[:skip_pub_get] = true }
      options.on('--no-inspect', 'Skip automatic IPA version/domain check after export') { @options[:inspect] = false }
      options.on('--dry-run', 'Validate project and print the build commands without running Flutter') { @options[:dry_run] = true }
      options.on('-h', '--help', 'Show help') { puts options; return }
    end

    arguments = parser.parse(argv)
    raise Error, 'Specify only one project directory' if arguments.length > 1
    raise Error, 'Choose either --fvm or --flutter-bin' if @options[:fvm] && @options[:flutter_bin]
    if @options[:export_options_plist] && @options[:export_method_explicit]
      raise Error, 'Choose either --export-method or --export-options-plist'
    end

    @root = File.expand_path(arguments.first || '.')
    validate_project!
    validate_options!
    @developer_dir = resolve_developer_dir(@options[:xcode]) if @options[:xcode]
    run
  end

  private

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
    raise Error, "Flutter iOS directory not found: #{File.join(@root, 'ios')}" unless File.directory?(File.join(@root, 'ios'))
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
    @output_dir = File.expand_path(@options[:output_dir] || File.join(@root, 'build', 'ipa'))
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

  def build_ipa_command(prefix)
    command = prefix + %w[build ipa --release]
    if @plist_path
      command += ["--export-options-plist=#{@plist_path}"]
    else
      command += ["--export-method=#{@options[:export_method]}"]
    end
    command += ['--flavor', @options[:flavor]] if @options[:flavor]
    command += ['--target', @options[:target]] if @options[:target]
    command += ["--build-name=#{@options[:build_name]}"] if @options[:build_name]
    command += ["--build-number=#{@options[:build_number]}"] if @options[:build_number]
    @options[:dart_defines].each { |entry| command += ["--dart-define=#{entry}"] }
    @options[:dart_define_files].each do |path|
      command += ["--dart-define-from-file=#{File.expand_path(path, @root)}"]
    end
    command
  end

  def run
    prefix = flutter_command_prefix
    commands = []
    commands << (prefix + ['clean']) if @options[:clean]
    commands << (prefix + %w[pub get]) unless @options[:skip_pub_get]
    commands << build_ipa_command(prefix)

    puts "Project: #{@root}"
    puts "Flutter: #{prefix.shelljoin}"
    puts "Xcode: #{@developer_dir}" if @developer_dir
    puts "Output: #{@output_dir}"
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

    export_ipa!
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
    run_ipa_inspect(destination) if @options[:inspect]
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
