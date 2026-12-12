#!/usr/bin/env ruby
# frozen_string_literal: true

require 'json'
require 'optparse'

# Cross-platform version & build number bumper for Flutter, Android, and iOS projects.
class XshipBumper
  class Error < StandardError; end

  PARTS = %w[build patch minor major].freeze
  TYPES = %w[auto flutter ios android].freeze

  def initialize(argv)
    @options = {
      type: 'auto',
      module_name: 'app',
      version: nil,
      build: nil,
      dry_run: false,
      json: false
    }

    name = ENV.fetch('SCRIPT_NAME_OVERRIDE', 'xship')
    parser = OptionParser.new do |options|
      options.banner = "Usage: #{name} bump [build|patch|minor|major] [PROJECT_DIRECTORY] [options]"
      options.separator 'Increment app version and/or build number for Flutter, Android, or iOS projects.'
      options.on('--type TYPE', TYPES, 'Project type: auto (default), flutter, ios, or android') { |v| @options[:type] = v }
      options.on('--module NAME', 'Android Gradle module name (default: app)') { |v| @options[:module_name] = v }
      options.on('--version X.Y.Z', 'Set explicit marketing/version name (e.g. 2.5.0)') { |v| @options[:version] = v }
      options.on('--build NUMBER', Integer, 'Set explicit build number / versionCode (e.g. 42)') do |v|
        raise Error, '--build must be positive' if v <= 0

        @options[:build] = v
      end
      options.on('--dry-run', 'Preview version change without modifying files') { @options[:dry_run] = true }
      options.on('--json', 'Output bump result as JSON') { @options[:json] = true }
      options.on('-h', '--help', 'Show help') { puts options; return }
      options.separator ''
      options.separator 'Examples:'
      options.separator "    #{name} bump build"
      options.separator "    #{name} bump patch /path/to/app"
      options.separator "    #{name} bump minor --dry-run"
      options.separator "    #{name} bump --version 2.0.0 --build 100 /path/to/app"
    end

    arguments = parser.parse(argv)
    @part = nil
    if arguments.first && PARTS.include?(arguments.first.downcase)
      @part = arguments.shift.downcase
    end
    raise Error, 'Specify at most one project directory' if arguments.length > 1

    if @part.nil? && @options[:version].nil? && @options[:build].nil?
      @part = 'build'
    end

    @root = File.expand_path(arguments.first || '.')
    raise Error, "Project directory does not exist: #{@root}" unless File.directory?(@root)

    run
  end

  private

  def run
    project_type = detect_project_type
    result =
      case project_type
      when 'flutter' then bump_flutter
      when 'android' then bump_android
      when 'ios' then bump_ios
      else
        raise Error, "Unsupported project type: #{project_type}"
      end

    result[:project] = @root
    result[:type] = project_type
    result[:dry_run] = @options[:dry_run]

    if @options[:json]
      puts JSON.pretty_generate(result)
    else
      action = @options[:dry_run] ? 'Would bump' : 'Bumped'
      puts "#{action} #{project_type} version in #{result[:file]}:"
      puts "  #{result[:before_version]} (#{result[:before_build]}) -> #{result[:after_version]} (#{result[:after_build]})"
    end
  end

  def detect_project_type
    return @options[:type] unless @options[:type] == 'auto'
    return 'flutter' if File.file?(File.join(@root, 'pubspec.yaml'))
    return 'android' if %w[gradlew build.gradle build.gradle.kts settings.gradle settings.gradle.kts].any? { |f| File.file?(File.join(@root, f)) }
    return 'ios' unless Dir.glob(File.join(@root, '*.xcodeproj')).empty?

    raise Error, "Could not detect Flutter, Android, or iOS project in #{@root}. Pass --type flutter|ios|android."
  end

  def compute_next(current_version, current_build)
    major, minor, patch = parse_semver(current_version)
    build_num = current_build.to_i

    case @part
    when 'major'
      major += 1
      minor = 0
      patch = 0
      build_num += 1
    when 'minor'
      minor += 1
      patch = 0
      build_num += 1
    when 'patch'
      patch += 1
      build_num += 1
    when 'build'
      build_num += 1
    end

    next_version = @options[:version] || "#{major}.#{minor}.#{patch}"
    next_build = @options[:build] || build_num
    [next_version, next_build]
  end

  def parse_semver(ver)
    parts = ver.to_s.strip.split('.').map { |p| Integer(p, 10) rescue 0 }
    [parts[0] || 1, parts[1] || 0, parts[2] || 0]
  end

  def bump_flutter
    pubspec = File.join(@root, 'pubspec.yaml')
    raise Error, "pubspec.yaml not found in #{@root}" unless File.file?(pubspec)

    content = File.read(pubspec, encoding: 'UTF-8')
    match = content.match(/^version:\s*([0-9]+(?:\.[0-9]+)*)(?:\+([0-9]+))?(.*)$/)
    raise Error, "Could not find a `version:` line in #{pubspec}" unless match

    before_ver = match[1]
    before_build = (match[2] || '0').to_i
    trailing = match[3] || ''
    after_ver, after_build = compute_next(before_ver, before_build)

    updated = content.sub(/^version:\s*[^\r\n]+/, "version: #{after_ver}+#{after_build}#{trailing}")
    File.write(pubspec, updated, encoding: 'UTF-8') unless @options[:dry_run]

    {
      file: pubspec,
      before_version: before_ver,
      before_build: before_build,
      after_version: after_ver,
      after_build: after_build
    }
  end

  def bump_android
    mod = @options[:module_name].strip.delete_prefix(':')
    candidates = [
      File.join(@root, mod, 'build.gradle.kts'),
      File.join(@root, mod, 'build.gradle'),
      File.join(@root, 'build.gradle.kts'),
      File.join(@root, 'build.gradle')
    ]
    gradle_file = candidates.find { |p| File.file?(p) }
    raise Error, "Android build.gradle(.kts) not found under #{@root}" unless gradle_file

    content = File.read(gradle_file, encoding: 'UTF-8')
    code_match = content.match(/\bversionCode\s*(?:=\s*)?(\d+)/)
    name_match = content.match(/\bversionName\s*(?:=\s*)?["']([^"']+)["']/)
    raise Error, "Could not find versionCode/versionName in #{gradle_file}" unless code_match && name_match

    before_build = code_match[1].to_i
    before_ver = name_match[1]
    after_ver, after_build = compute_next(before_ver, before_build)

    updated = content.sub(/(\bversionCode\s*(?:=\s*)?)\d+/, "\\1#{after_build}")
                     .sub(/(\bversionName\s*(?:=\s*)?["'])[^"']+(['"])/, "\\1#{after_ver}\\2")
    File.write(gradle_file, updated, encoding: 'UTF-8') unless @options[:dry_run]

    {
      file: gradle_file,
      before_version: before_ver,
      before_build: before_build,
      after_version: after_ver,
      after_build: after_build
    }
  end

  def bump_ios
    pbxproj = Dir.glob(File.join(@root, '*.xcodeproj', 'project.pbxproj')).sort.first
    if pbxproj && File.file?(pbxproj)
      content = File.read(pbxproj, encoding: 'UTF-8')
      ver_match = content.match(/MARKETING_VERSION\s*=\s*([0-9]+(?:\.[0-9]+)*);/)
      build_match = content.match(/CURRENT_PROJECT_VERSION\s*=\s*([0-9]+);/)
      if ver_match && build_match
        before_ver = ver_match[1]
        before_build = build_match[1].to_i
        after_ver, after_build = compute_next(before_ver, before_build)

        updated = content.gsub(/(MARKETING_VERSION\s*=\s*)[0-9]+(?:\.[0-9]+)*;/, "\\1#{after_ver};")
                         .gsub(/(CURRENT_PROJECT_VERSION\s*=\s*)[0-9]+;/, "\\1#{after_build};")
        File.write(pbxproj, updated, encoding: 'UTF-8') unless @options[:dry_run]

        return {
          file: pbxproj,
          before_version: before_ver,
          before_build: before_build,
          after_version: after_ver,
          after_build: after_build
        }
      end
    end

    plist = Dir.glob(File.join(@root, '**', 'Info.plist')).reject { |p| p.include?('/Pods/') || p.include?('/build/') }.sort.first
    raise Error, "Could not find MARKETING_VERSION/CURRENT_PROJECT_VERSION in project.pbxproj or Info.plist under #{@root}" unless plist

    content = File.read(plist, encoding: 'UTF-8')
    ver_match = content.match(%r{<key>CFBundleShortVersionString</key>\s*<string>([^<]+)</string>})
    build_match = content.match(%r{<key>CFBundleVersion</key>\s*<string>([^<]+)</string>})
    raise Error, "Could not find CFBundleShortVersionString/CFBundleVersion in #{plist}" unless ver_match && build_match

    before_ver = ver_match[1]
    before_build = build_match[1].to_i
    after_ver, after_build = compute_next(before_ver, before_build)

    updated = content.sub(%r{(<key>CFBundleShortVersionString</key>\s*<string>)[^<]+(</string>)}, "\\1#{after_ver}\\2")
                     .sub(%r{(<key>CFBundleVersion</key>\s*<string>)[^<]+(</string>)}, "\\1#{after_build}\\2")
    File.write(plist, updated, encoding: 'UTF-8') unless @options[:dry_run]

    {
      file: plist,
      before_version: before_ver,
      before_build: before_build,
      after_version: after_ver,
      after_build: after_build
    }
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    XshipBumper.new(ARGV)
  rescue XshipBumper::Error, OptionParser::ParseError => e
    warn "Error: #{e.message}"
    exit 1
  end
end
