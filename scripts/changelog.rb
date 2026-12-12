#!/usr/bin/env ruby
# frozen_string_literal: true

require 'open3'

# Read-only Git changelog generator for `--desc auto` / `--pgyer-desc auto`.
class XshipChangelog
  DEFAULT_FALLBACK_COUNT = 5
  MAX_COMMITS = 15
  NOISE_PATTERNS = [
    /\Awip\b/i,
    /\Atmp\b/i,
    /\Atemp\b/i,
    /\Amerge\b/i,
    /\A\.+\z/
  ].freeze

  def self.auto_spec?(value)
    return false if value.nil?

    text = value.to_s.strip
    text.casecmp('auto').zero? || text.downcase.start_with?('auto:')
  end

  def self.git_context(project_dir)
    root = find_git_root(project_dir)
    return nil unless root

    branch = git_capture(root, 'rev-parse', '--abbrev-ref', 'HEAD')
    commit = git_capture(root, 'rev-parse', '--short', 'HEAD')
    full_commit = git_capture(root, 'rev-parse', 'HEAD')
    dirty = !git_capture(root, 'status', '--porcelain').to_s.empty?

    {
      root: root,
      branch: branch,
      commit: commit,
      full_commit: full_commit,
      dirty: dirty
    }
  end

  def self.find_git_root(path)
    return nil unless path && !path.to_s.strip.empty?

    dir = File.directory?(path) ? File.expand_path(path) : File.dirname(File.expand_path(path))
    return nil unless File.directory?(dir)

    root = git_capture(dir, 'rev-parse', '--show-toplevel')
    root && !root.empty? ? root : nil
  end

  def self.resolve(spec:, project_dir:, platform: nil, interactive: true)
    return spec unless auto_spec?(spec)

    ctx = git_context(project_dir)
    unless ctx
      warn 'Warning: --desc auto skipped because project is not a Git repository.'
      return nil
    end

    arg = spec.to_s.strip.sub(/\Aauto:?/i, '').strip
    commits, range_label = collect_commits(ctx, arg: arg, project_dir: project_dir, platform: platform)

    header = "[#{ctx[:branch] || 'HEAD'} @ #{ctx[:commit] || '?'}]"
    header += ' (uncommitted changes)' if ctx[:dirty]

    generated =
      if commits.empty?
        header
      else
        ([header] + commits.map { |msg| "- #{msg}" }).join("\n")
      end

    can_prompt = interactive && !ENV['CI'] &&
                 (($stdin.tty? && $stdout.tty?) || ENV['XSHIP_FORCE_CHANGELOG_PROMPT'] == '1')
    return generated unless can_prompt

    $stdout.puts "Generated changelog (#{range_label}):"
    generated.each_line { |line| $stdout.puts "  #{line.rstrip}" }
    $stdout.print "Use this description? [Enter=use, type new text to override, 'none'=empty]: "
    $stdout.flush
    input = $stdin.gets
    return generated if input.nil? || input.strip.empty?
    return nil if %w[none skip].include?(input.strip.downcase)

    input.strip
  end

  def self.collect_commits(ctx, arg:, project_dir:, platform:)
    root = ctx[:root]

    if !arg.empty?
      if arg =~ /\A\d+\z/
        n = [arg.to_i, 1].max
        return [read_log(root, "-n", n.to_s), "last #{n} commits"]
      else
        if valid_ref?(root, arg)
          return [read_log(root, "#{arg}..HEAD"), "since #{arg}"]
        end
        warn "Warning: Git ref '#{arg}' not found; falling back to recent commits."
      end
    end

    # 1. Prefer commits since last successful upload recorded in xship history
    history_path = File.join(__dir__, 'history.rb')
    if File.file?(history_path)
      require history_path
      last = XshipHistory.last_upload(project: project_dir, platform: platform)
      if last && last['commit'] && valid_ref?(root, last['commit'])
        if last['commit'] != ctx[:commit] && last['commit'] != ctx[:full_commit]
          msgs = read_log(root, "#{last['commit']}..HEAD")
          return [msgs, "since last upload #{last['commit']}"] unless msgs.empty?
        end
      end
    end

    # 2. Fallback to commits since latest tag
    latest_tag = git_capture(root, 'describe', '--tags', '--abbrev=0')
    if latest_tag && !latest_tag.empty?
      msgs = read_log(root, "#{latest_tag}..HEAD")
      return [msgs, "since tag #{latest_tag}"] unless msgs.empty?
    end

    # 3. Final fallback to last N commits
    [read_log(root, '-n', DEFAULT_FALLBACK_COUNT.to_s), "last #{DEFAULT_FALLBACK_COUNT} commits"]
  end

  def self.read_log(root, *range_args)
    stdout, _stderr, status = Open3.capture3(
      'git', '-C', root, 'log', *range_args,
      '--no-merges', "--max-count=#{MAX_COMMITS}", '--pretty=format:%s'
    )
    return [] unless status.success?

    stdout.lines.map(&:strip)
          .reject(&:empty?)
          .reject { |msg| NOISE_PATTERNS.any? { |pat| msg.match?(pat) } }
          .uniq
  rescue StandardError
    []
  end

  def self.valid_ref?(root, ref)
    _stdout, _stderr, status = Open3.capture3('git', '-C', root, 'rev-parse', '--verify', '--quiet', "#{ref}^{commit}")
    status.success?
  rescue StandardError
    false
  end

  def self.git_capture(dir, *args)
    stdout, _stderr, status = Open3.capture3('git', '-C', dir, *args)
    status.success? ? stdout.strip : nil
  rescue StandardError
    nil
  end
end
