#!/usr/bin/env ruby
# frozen_string_literal: true

require 'fileutils'
require 'optparse'

# Generate standardized GitHub Actions, GitLab CI, or Azure Pipelines templates using xship.
class XshipInitCi
  class Error < StandardError; end

  PROVIDERS = %w[github gitlab azure].freeze

  def initialize(argv)
    @options = {
      preset: nil,
      output: nil,
      force: false,
      dry_run: false
    }

    name = ENV.fetch('SCRIPT_NAME_OVERRIDE', 'xship')
    parser = OptionParser.new do |options|
      options.banner = "Usage: #{name} init-ci <github|gitlab|azure> [PROJECT_DIRECTORY] [options]"
      options.separator 'Generate a CI/CD pipeline template that runs xship in non-interactive mode.'
      options.on('--preset NAME', 'Use `xship ship <NAME>` from .xship.yml in the generated pipeline') { |v| @options[:preset] = v }
      options.on('--output PATH', 'Write generated workflow to a custom path') { |v| @options[:output] = v }
      options.on('--force', 'Overwrite existing CI file if present') { @options[:force] = true }
      options.on('--dry-run', 'Print the generated template without writing files') { @options[:dry_run] = true }
      options.on('-h', '--help', 'Show help') { puts options; return }
      options.separator ''
      options.separator 'Examples:'
      options.separator "    #{name} init-ci github"
      options.separator "    #{name} init-ci gitlab /path/to/app --preset uat"
      options.separator "    #{name} init-ci azure /path/to/app --dry-run"
    end

    arguments = parser.parse(argv)
    raise Error, "Specify provider: github, gitlab, or azure. Usage: #{name} init-ci <provider> [PROJECT_DIRECTORY]" if arguments.empty?
    raise Error, 'Specify at most one provider and one project directory' if arguments.length > 2

    @provider = arguments[0].downcase
    unless PROVIDERS.include?(@provider)
      raise Error, "Unsupported CI provider '#{arguments[0]}'. Choose github, gitlab, or azure."
    end

    @root = File.expand_path(arguments[1] || '.')
    raise Error, "Project directory does not exist: #{@root}" unless File.directory?(@root)

    run
  end

  private

  def detect_project_type
    return 'flutter' if File.file?(File.join(@root, 'pubspec.yaml'))
    return 'android' if %w[gradlew build.gradle build.gradle.kts settings.gradle settings.gradle.kts].any? { |f| File.file?(File.join(@root, f)) }

    'ios'
  end

  def default_output_path
    case @provider
    when 'github' then File.join(@root, '.github', 'workflows', 'xship-release.yml')
    when 'gitlab' then File.join(@root, '.gitlab-ci.xship.yml')
    when 'azure' then File.join(@root, 'azure-pipelines.xship.yml')
    end
  end

  def xship_command(project_type)
    if @options[:preset]
      return "xship ship #{@options[:preset]} . --non-interactive"
    end
    if %w[.xship.yml .xship.yaml xship.yml].any? { |f| File.file?(File.join(@root, f)) }
      return 'xship ship uat . --non-interactive'
    end

    case project_type
    when 'flutter'
      'xship flutter . --platform all --export-method ad-hoc --pgyer --pgyer-desc auto --non-interactive'
    when 'android'
      'xship android . --variant Release --pgyer --pgyer-desc auto --non-interactive'
    else
      'xship build . --export-method ad-hoc --pgyer --pgyer-desc auto --non-interactive'
    end
  end

  def render_template(project_type)
    cmd = xship_command(project_type)
    case @provider
    when 'github'
      <<~YAML
        name: xship Release

        on:
          workflow_dispatch:

        jobs:
          release:
            runs-on: #{project_type == 'android' ? 'ubuntu-latest' : 'macos-latest'}
            env:
              PGYER_API_KEY: ${{ secrets.PGYER_API_KEY }}
              XSHIP_FEISHU_WEBHOOK: ${{ secrets.XSHIP_FEISHU_WEBHOOK }}
              XSHIP_FEISHU_SECRET: ${{ secrets.XSHIP_FEISHU_SECRET }}
              XSHIP_BARK_URL: ${{ secrets.XSHIP_BARK_URL }}
              XSHIP_NO_UPDATE_CHECK: "1"
            steps:
              - uses: actions/checkout@v4
                with:
                  fetch-depth: 0

              - name: Install xship
                run: brew install IOSTimor/xship/xship

              - name: Build & distribute with xship
                run: #{cmd}
      YAML
    when 'gitlab'
      <<~YAML
        # Include this file in .gitlab-ci.yml or copy the job into your pipeline.
        xship_release:
          stage: deploy
          tags:
            - #{project_type == 'android' ? 'android' : 'macos'}
          variables:
            XSHIP_NO_UPDATE_CHECK: "1"
          script:
            - command -v xship >/dev/null 2>&1 || brew install IOSTimor/xship/xship
            - #{cmd}
          when: manual
      YAML
    when 'azure'
      <<~YAML
        trigger: none

        pool:
          vmImage: #{project_type == 'android' ? 'ubuntu-latest' : 'macos-latest'}

        variables:
          XSHIP_NO_UPDATE_CHECK: "1"

        steps:
          - checkout: self
            fetchDepth: 0

          - script: brew install IOSTimor/xship/xship
            displayName: Install xship

          - script: #{cmd}
            displayName: Build and distribute with xship
            env:
              PGYER_API_KEY: $(PGYER_API_KEY)
              XSHIP_FEISHU_WEBHOOK: $(XSHIP_FEISHU_WEBHOOK)
              XSHIP_FEISHU_SECRET: $(XSHIP_FEISHU_SECRET)
              XSHIP_BARK_URL: $(XSHIP_BARK_URL)
      YAML
    end
  end

  def run
    project_type = detect_project_type
    target = @options[:output] ? File.expand_path(@options[:output], @root) : default_output_path
    content = render_template(project_type)

    if @options[:dry_run]
      puts "Target: #{target} (#{@provider}, detected: #{project_type})"
      puts '----------------------------------------'
      puts content
      return
    end

    if File.file?(target) && !@options[:force]
      raise Error, "#{target} already exists. Pass --force to overwrite."
    end

    FileUtils.mkdir_p(File.dirname(target))
    File.write(target, content, encoding: 'UTF-8')
    puts "Created #{@provider} CI workflow: #{target}"
    puts 'Remember to configure secrets (e.g. PGYER_API_KEY, XSHIP_FEISHU_WEBHOOK) in your CI platform.'
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    XshipInitCi.new(ARGV)
  rescue XshipInitCi::Error, OptionParser::ParseError => e
    warn "Error: #{e.message}"
    exit 1
  end
end
