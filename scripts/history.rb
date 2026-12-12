#!/usr/bin/env ruby
# frozen_string_literal: true

require 'fileutils'
require 'json'
require 'optparse'
require 'time'

# Local build & release history ledger stored under ~/.cache/xship/history.jsonl.
class XshipHistory
  class Error < StandardError; end

  DEFAULT_LIMIT = 20

  def self.history_file
    explicit = ENV['XSHIP_HISTORY_FILE']
    return File.expand_path(explicit) if explicit && !explicit.strip.empty?

    cache_home = ENV['XDG_CACHE_HOME']
    base = (cache_home && !cache_home.strip.empty?) ? cache_home : File.join(Dir.home, '.cache')
    File.join(base, 'xship', 'history.jsonl')
  end

  def self.record(entry)
    path = history_file
    FileUtils.mkdir_p(File.dirname(path))
    data = {
      'timestamp' => Time.now.utc.iso8601,
      'project' => entry[:project] ? File.expand_path(entry[:project]) : nil,
      'platform' => entry[:platform]&.to_s,
      'package_path' => entry[:package_path] ? File.expand_path(entry[:package_path]) : nil,
      'symbols_path' => entry[:symbols_path] ? File.expand_path(entry[:symbols_path]) : nil,
      'size_mb' => entry[:size_mb],
      'app_name' => entry[:app_name],
      'version' => entry[:version],
      'build_version' => entry[:build_version],
      'branch' => entry[:branch],
      'commit' => entry[:commit],
      'download_url' => entry[:download_url],
      'desc' => entry[:desc]
    }.compact

    File.open(path, 'a', encoding: 'UTF-8') do |f|
      f.puts(JSON.generate(data))
    end
    data
  rescue StandardError
    nil
  end

  def self.all_entries
    path = history_file
    return [] unless File.file?(path)

    rows = []
    File.foreach(path, encoding: 'UTF-8') do |line|
      text = line.strip
      next if text.empty?

      parsed = JSON.parse(text) rescue nil
      rows << parsed if parsed.is_a?(Hash)
    end
    rows.reverse
  rescue StandardError
    []
  end

  def self.filter_entries(project: nil, platform: nil, limit: nil)
    rows = all_entries
    if project && !project.to_s.strip.empty?
      target = File.expand_path(project)
      rows = rows.select { |r| r['project'] == target }
    end
    if platform && !platform.to_s.strip.empty?
      plat = platform.to_s.downcase
      rows = rows.select { |r| r['platform'].to_s.downcase == plat }
    end
    limit ? rows.first(limit) : rows
  end

  def self.last_upload(project: nil, platform: nil)
    filter_entries(project: project, platform: platform).find do |r|
      r['download_url'] && !r['download_url'].to_s.empty? && r['commit'] && !r['commit'].to_s.empty?
    end
  end

  def self.last_package(project: nil, platform: nil, exclude_path: nil)
    excluded = exclude_path ? File.expand_path(exclude_path) : nil
    candidates = filter_entries(project: project, platform: platform)
    candidates = filter_entries(platform: platform) if candidates.empty? && project

    candidates.find do |r|
      pkg = r['package_path']
      next false unless pkg && File.file?(pkg)
      next false if excluded && File.expand_path(pkg) == excluded

      true
    end
  end

  def self.clear!
    path = history_file
    FileUtils.rm_f(path) if File.file?(path)
  end

  def initialize(argv)
    @options = {
      limit: DEFAULT_LIMIT,
      platform: nil,
      all: false,
      clear: false,
      json: false
    }
    name = ENV.fetch('SCRIPT_NAME_OVERRIDE', 'xship')
    parser = OptionParser.new do |options|
      options.banner = "Usage: #{name} history [PROJECT_DIRECTORY] [options]"
      options.separator 'Show local xship build and Pgyer upload history (stored in ~/.cache/xship/history.jsonl).'
      options.on('--limit N', Integer, "Maximum records to display (default: #{DEFAULT_LIMIT})") do |v|
        raise Error, '--limit must be positive' if v <= 0

        @options[:limit] = v
      end
      options.on('--platform PLATFORM', %w[ios android], 'Filter by platform: ios or android') { |v| @options[:platform] = v }
      options.on('--all', 'Show history across all projects') { @options[:all] = true }
      options.on('--clear', 'Clear local history ledger') { @options[:clear] = true }
      options.on('--json', 'Output history as JSON') { @options[:json] = true }
      options.on('-h', '--help', 'Show help') { puts options; return }
      options.separator ''
      options.separator 'Examples:'
      options.separator "    #{name} history"
      options.separator "    #{name} history --all --limit 10"
      options.separator "    #{name} history --platform ios --json"
    end

    arguments = parser.parse(argv)
    raise Error, 'Specify at most one project directory' if arguments.length > 1

    if @options[:clear]
      self.class.clear!
      puts "Cleared xship history (#{self.class.history_file})."
      return
    end

    project =
      if @options[:all]
        nil
      elsif arguments.first
        File.expand_path(arguments.first)
      else
        nil
      end

    rows = self.class.filter_entries(project: project, platform: @options[:platform], limit: @options[:limit])

    if @options[:json]
      puts JSON.pretty_generate(history_file: self.class.history_file, count: rows.length, entries: rows)
      return
    end

    if rows.empty?
      puts 'No xship history records found.'
      return
    end

    puts "xship history (#{rows.length} record#{rows.length == 1 ? '' : 's'}):"
    puts '------------------------------------------------------------------------'
    rows.each_with_index do |r, idx|
      ts = format_time(r['timestamp'])
      app = r['app_name'] || (r['package_path'] ? File.basename(r['package_path']) : '-')
      ver = r['version'] ? (r['build_version'] ? "#{r['version']} (#{r['build_version']})" : r['version']) : '-'
      plat = (r['platform'] || '-').upcase
      git_tag = r['branch'] ? "#{r['branch']}@#{r['commit'] || '?'}" : (r['commit'] || '-')
      size = r['size_mb'] ? "#{r['size_mb']} MB" : '-'
      puts format('%2d. [%s] %s (%s) v%s | %s | %s', idx + 1, ts, app, plat, ver, size, git_tag)
      puts "    URL:  #{r['download_url']}" if r['download_url']
      puts "    File: #{r['package_path']}" if r['package_path']
      puts "    Sym:  #{r['symbols_path']}" if r['symbols_path']
      puts "    Desc: #{r['desc'].to_s.lines.first&.strip}" if r['desc'] && !r['desc'].to_s.strip.empty?
    end
    puts '------------------------------------------------------------------------'
  end

  private

  def format_time(iso)
    Time.iso8601(iso.to_s).getlocal.strftime('%Y-%m-%d %H:%M')
  rescue StandardError
    iso.to_s
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    XshipHistory.new(ARGV)
  rescue XshipHistory::Error, OptionParser::ParseError => e
    warn "Error: #{e.message}"
    exit 1
  end
end
