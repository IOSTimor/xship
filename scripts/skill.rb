#!/usr/bin/env ruby
# frozen_string_literal: true

require 'fileutils'
require 'json'
require 'optparse'
require 'pathname'

# Install, inspect, or remove the bundled xship Agent Skill for Gemini/Antigravity, Codex, and Agents.
class SkillManager
  class Error < StandardError; end

  TARGETS = {
    'gemini' => %w[.gemini config skills xship],
    'codex' => %w[.codex skills xship],
    'agents' => %w[.agents skills xship]
  }.freeze

  TARGET_ROOT_MARKERS = {
    'gemini' => %w[.gemini config],
    'codex' => %w[.codex],
    'agents' => %w[.agents]
  }.freeze

  def initialize(argv)
    @argv = argv.dup
    @options = {
      target: 'auto',
      copy: false,
      force: false,
      dry_run: false,
      json: false
    }
  end

  def run
    parse_options!
    case @action
    when 'install'
      run_install
    when 'status'
      run_status
    when 'uninstall'
      run_uninstall
    else
      raise Error, "Unknown skill action '#{@action}'. Use: install, status, or uninstall."
    end
  end

  private

  def script_name
    ENV['SCRIPT_NAME_OVERRIDE'] || 'xship'
  end

  def home_dir
    File.expand_path(ENV.fetch('HOME', Dir.home))
  end

  def parse_options!
    name = script_name
    parser = OptionParser.new do |opts|
      opts.banner = "Usage: #{name} skill <install|status|uninstall> [options]"
      opts.separator 'Install, check, or uninstall the bundled xship Agent Skill across AI coding tools.'
      opts.on('--target TARGET', 'Target directory: auto (default), gemini, codex, agents, or all') do |value|
        normalized = value.strip.downcase
        unless %w[auto gemini codex agents all].include?(normalized)
          raise Error, "Invalid --target '#{value}'. Choose auto, gemini, codex, agents, or all."
        end
        @options[:target] = normalized
      end
      opts.on('--copy', 'Copy skill files instead of creating a symlink') { @options[:copy] = true }
      opts.on('--force', 'Overwrite existing skill directory or symlink') { @options[:force] = true }
      opts.on('--dry-run', 'Preview planned changes without modifying files') { @options[:dry_run] = true }
      opts.on('--json', 'Output result as JSON') { @options[:json] = true }
      opts.on('-h', '--help', 'Show help') do
        puts opts
        exit 0
      end
      opts.separator ''
      opts.separator 'Examples:'
      opts.separator "    #{name} skill install"
      opts.separator "    #{name} skill install --target all --force"
      opts.separator "    #{name} skill install --target codex --copy"
      opts.separator "    #{name} skill status --json"
      opts.separator "    #{name} skill uninstall --target all"
    end

    remaining = parser.parse(@argv)
    if remaining.empty?
      puts parser
      exit 0
    end
    raise Error, "Unexpected extra arguments: #{remaining[1..].join(' ')}" if remaining.length > 1

    @action = remaining.first.strip.downcase
  rescue OptionParser::ParseError => e
    raise Error, e.message
  end

  def resolve_source_dir
    candidates = []
    if ENV['XSHIP_SKILL_SOURCE'] && !ENV['XSHIP_SKILL_SOURCE'].strip.empty?
      candidates << File.expand_path(ENV['XSHIP_SKILL_SOURCE'])
    end

    script_dir = File.expand_path(__dir__)
    # Homebrew libexec layout: <prefix>/libexec/skills/xship
    candidates << File.join(script_dir, 'skills', 'xship')
    # Source repository layout: <repo>/scripts/skill.rb -> <repo>/skills/xship
    candidates << File.expand_path(File.join(script_dir, '..', 'skills', 'xship'))

    found = candidates.find { |dir| File.file?(File.join(dir, 'SKILL.md')) }
    raise Error, "Bundled xship skill not found (checked: #{candidates.join(', ')})." unless found

    prefer_stable_homebrew_opt_path(found)
  end

  # When running from a Homebrew Cellar path (/opt/homebrew/Cellar/xship/<ver>/libexec/skills/xship),
  # prefer the stable opt symlink (/opt/homebrew/opt/xship/libexec/skills/xship) so symlinks stay valid across `brew upgrade`.
  def prefer_stable_homebrew_opt_path(path)
    if path =~ %r{\A(.+)/Cellar/([^/]+)/[^/]+/(.+)\z}
      opt_candidate = File.join(Regexp.last_match(1), 'opt', Regexp.last_match(2), Regexp.last_match(3))
      return opt_candidate if File.file?(File.join(opt_candidate, 'SKILL.md'))
    end
    path
  end

  def target_path(key)
    File.join(home_dir, *TARGETS.fetch(key))
  end

  def select_targets
    case @options[:target]
    when 'all'
      TARGETS.keys
    when 'gemini', 'codex', 'agents'
      [@options[:target]]
    else
      detected = TARGET_ROOT_MARKERS.select do |_k, parts|
        File.directory?(File.join(home_dir, *parts))
      end.keys
      detected.empty? ? ['agents'] : detected
    end
  end

  def inspect_target(key)
    dest = target_path(key)
    if File.symlink?(dest)
      link_target = File.readlink(dest)
      if File.file?(File.join(dest, 'SKILL.md'))
        { target: key, path: dest, status: 'linked', link_target: link_target }
      else
        { target: key, path: dest, status: 'broken_symlink', link_target: link_target }
      end
    elsif File.directory?(dest) && File.file?(File.join(dest, 'SKILL.md'))
      { target: key, path: dest, status: 'copied' }
    elsif File.exist?(dest)
      { target: key, path: dest, status: 'conflict' }
    else
      { target: key, path: dest, status: 'missing' }
    end
  end

  def run_install
    source = resolve_source_dir
    targets = select_targets
    mode = @options[:copy] ? 'copy' : 'symlink'
    results = []

    targets.each do |key|
      dest = target_path(key)
      existing = inspect_target(key)

      if existing[:status] == 'linked' && existing[:link_target] == source && mode == 'symlink'
        results << { target: key, path: dest, action: 'unchanged', mode: mode, source: source }
        next
      end

      if existing[:status] != 'missing' && !@options[:force]
        results << {
          target: key,
          path: dest,
          action: 'skipped',
          reason: "already exists (#{existing[:status]}); pass --force to overwrite"
        }
        next
      end

      if @options[:dry_run]
        results << { target: key, path: dest, action: "would_#{mode}", mode: mode, source: source }
        next
      end

      FileUtils.mkdir_p(File.dirname(dest))
      FileUtils.rm_rf(dest) if File.exist?(dest) || File.symlink?(dest)

      if mode == 'copy'
        FileUtils.cp_r(source, dest)
      else
        File.symlink(source, dest)
      end

      results << { target: key, path: dest, action: 'installed', mode: mode, source: source }
    end

    payload = {
      action: 'install',
      source: source,
      mode: mode,
      dry_run: @options[:dry_run],
      results: results
    }

    if @options[:json]
      puts JSON.pretty_generate(payload)
    else
      puts ''
      puts '================ xship Skill Install ================'
      puts "Source: #{source}"
      puts "Mode:   #{mode}#{@options[:dry_run] ? ' (dry-run)' : ''}"
      results.each do |r|
        detail = r[:reason] ? " (#{r[:reason]})" : ''
        puts format('  [%-13s] %-7s -> %s%s', r[:action], r[:target], r[:path], detail)
      end
      puts '====================================================='
    end
  end

  def run_status
    source = begin
      resolve_source_dir
    rescue Error
      nil
    end
    items = TARGETS.keys.map { |k| inspect_target(k) }
    payload = {
      action: 'status',
      source: source,
      targets: items
    }

    if @options[:json]
      puts JSON.pretty_generate(payload)
    else
      puts ''
      puts '================ xship Skill Status ================='
      puts "Source: #{source || '(not found)'}"
      items.each do |item|
        extra = item[:link_target] ? " -> #{item[:link_target]}" : ''
        puts format('  [%-14s] %-7s %s%s', item[:status], item[:target], item[:path], extra)
      end
      puts '====================================================='
    end
  end

  def run_uninstall
    targets = select_targets
    results = []

    targets.each do |key|
      dest = target_path(key)
      unless File.exist?(dest) || File.symlink?(dest)
        results << { target: key, path: dest, action: 'not_installed' }
        next
      end

      if @options[:dry_run]
        results << { target: key, path: dest, action: 'would_remove' }
        next
      end

      FileUtils.rm_rf(dest)
      results << { target: key, path: dest, action: 'removed' }
    end

    payload = {
      action: 'uninstall',
      dry_run: @options[:dry_run],
      results: results
    }

    if @options[:json]
      puts JSON.pretty_generate(payload)
    else
      puts ''
      puts '=============== xship Skill Uninstall ==============='
      results.each do |r|
        puts format('  [%-13s] %-7s %s', r[:action], r[:target], r[:path])
      end
      puts '====================================================='
    end
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    SkillManager.new(ARGV).run
  rescue SkillManager::Error => e
    warn "Error: #{e.message}"
    exit 1
  end
end
