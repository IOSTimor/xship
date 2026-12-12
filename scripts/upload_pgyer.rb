#!/usr/bin/env ruby
# frozen_string_literal: true

require 'json'
require 'net/http'
require 'optparse'
require 'securerandom'
require 'uri'

# Standalone Pgyer (蒲公英) API v2 IPA uploader with streaming progress.
class PgyerUploader
  class Error < StandardError; end

  attr_reader :last_result

  DEFAULT_API_BASE = 'https://api.pgyer.com'
  DEFAULT_POLL_TIMEOUT = 180
  DEFAULT_POLL_INTERVAL = 3
  PROCESSING_CODES = [1246, 1247].freeze
  BUILD_TYPES = %w[ios android].freeze
  EXTENSION_BUILD_TYPES = {
    '.ipa' => 'ios',
    '.apk' => 'android'
  }.freeze
  INSTALL_TYPES = {
    '1' => '1',
    'public' => '1',
    '2' => '2',
    'password' => '2',
    '3' => '3',
    'invite' => '3'
  }.freeze

  # Streams multipart/form-data without buffering the IPA file in memory.
  class MultipartStream
    attr_reader :size

    def initialize(boundary:, fields:, file_field:, file_path:, file_name:, on_progress: nil)
      @file_path = file_path
      @file_size = File.size(file_path)
      @on_progress = on_progress
      @file_bytes_read = 0

      prefix = +''
      fields.each do |name, value|
        next if value.nil?

        prefix << "--#{boundary}\r\n"
        prefix << "Content-Disposition: form-data; name=\"#{escape_header(name)}\"\r\n\r\n"
        prefix << "#{value}\r\n"
      end
      prefix << "--#{boundary}\r\n"
      prefix << "Content-Disposition: form-data; name=\"#{escape_header(file_field)}\"; " \
                "filename=\"#{escape_header(file_name)}\"\r\n"
      prefix << "Content-Type: application/octet-stream\r\n\r\n"

      @prefix = prefix.b
      @suffix = "\r\n--#{boundary}--\r\n".b
      @size = @prefix.bytesize + @file_size + @suffix.bytesize

      @stage = :prefix
      @offset = 0
      @file = File.open(@file_path, 'rb')
    end

    def read(length = nil, outbuf = nil)
      chunk = read_internal(length)
      return nil if chunk.nil?

      if outbuf
        outbuf.replace(chunk)
      else
        chunk
      end
    end

    def close
      @file&.close unless @file&.closed?
    end

    private

    def escape_header(value)
      value.to_s.gsub(/["\r\n]/, '')
    end

    def read_internal(length)
      remaining = length
      buffer = +''.b

      while remaining.nil? || remaining.positive?
        case @stage
        when :prefix
          available = @prefix.bytesize - @offset
          if available <= 0
            @stage = :file
            @offset = 0
            next
          end
          take = remaining ? [remaining, available].min : available
          buffer << @prefix.byteslice(@offset, take)
          @offset += take
          remaining -= take if remaining
        when :file
          data = @file.read(remaining || 65_536)
          if data.nil?
            @stage = :suffix
            @offset = 0
            next
          end
          @file_bytes_read += data.bytesize
          @on_progress&.call(@file_bytes_read, @file_size)
          buffer << data
          remaining -= data.bytesize if remaining
        when :suffix
          available = @suffix.bytesize - @offset
          if available <= 0
            @stage = :done
            break
          end
          take = remaining ? [remaining, available].min : available
          buffer << @suffix.byteslice(@offset, take)
          @offset += take
          remaining -= take if remaining
        when :done
          break
        end
      end

      return nil if buffer.empty? && @stage == :done

      buffer
    end
  end

  # Renders upload progress for both interactive TTY terminals and CI logs.
  class ProgressReporter
    BAR_WIDTH = 20

    def initialize(file_name:, total_bytes:, io: $stdout)
      @file_name = file_name
      @total_bytes = [total_bytes.to_i, 1].max
      @io = io
      @tty = io.respond_to?(:tty?) && io.tty?
      @started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      @last_render_at = 0.0
      @last_milestone = -1
      @finished = false
    end

    def update(uploaded_bytes, total_bytes = @total_bytes)
      total = [total_bytes.to_i, 1].max
      uploaded = [[uploaded_bytes.to_i, 0].max, total].min
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      percent = (uploaded.to_f / total) * 100.0
      done = uploaded >= total

      if @tty
        return if !done && (now - @last_render_at) < 0.1

        @last_render_at = now
        line = format_tty_line(uploaded, total, percent, now)
        @io.print("\r#{line}")
        @io.print("\n") if done
        @io.flush
        @finished = true if done
      else
        milestone = (percent / 20).floor * 20
        milestone = 100 if done
        return if milestone <= @last_milestone

        @last_milestone = milestone
        @io.puts(format_plain_line(uploaded, total, percent, now))
        @io.flush
        @finished = true if done
      end
    end

    def finish_if_needed
      return if @finished

      if @tty
        @io.print("\n")
        @io.flush
      end
      @finished = true
    end

    private

    def format_tty_line(uploaded, total, percent, now)
      filled = ((percent / 100.0) * BAR_WIDTH).round
      bar = ('#' * filled) + ('-' * (BAR_WIDTH - filled))
      speed = speed_mb_per_sec(uploaded, now)
      format(
        '[2/3] Uploading %s [%s] %5.1f%% (%.2f / %.2f MB) %.2f MB/s',
        @file_name, bar, percent, to_mb(uploaded), to_mb(total), speed
      )
    end

    def format_plain_line(uploaded, total, percent, now)
      speed = speed_mb_per_sec(uploaded, now)
      format(
        '[2/3] Uploading %s: %d%% (%.2f / %.2f MB, %.2f MB/s)',
        @file_name, percent.round, to_mb(uploaded), to_mb(total), speed
      )
    end

    def to_mb(bytes)
      bytes.to_f / (1024 * 1024)
    end

    def speed_mb_per_sec(uploaded, now)
      elapsed = [now - @started_at, 0.001].max
      to_mb(uploaded) / elapsed
    end
  end

  def self.parse_api_key_entries(raw)
    raw.to_s.split(',').filter_map do |segment|
      item = segment.strip
      next if item.empty?

      if item.include?(':')
        label, value = item.split(':', 2)
        label = label.strip
        value = value.strip
        next if value.empty?

        { label: label.empty? ? nil : label, key: value }
      else
        { label: nil, key: item }
      end
    end
  end

  def self.mask_api_key(key)
    text = key.to_s
    return '****' if text.length <= 6

    "#{text[0, 4]}...#{text[-4, 4]}"
  end

  def self.resolve_api_key(cli_key: nil, project_dir: nil, ipa_path: nil, interactive: true)
    raw = nil
    source = nil

    if present?(cli_key)
      raw = cli_key.strip
      source = 'cli'
    elsif present?(ENV['PGYER_API_KEY'])
      raw = ENV['PGYER_API_KEY'].strip
      source = 'env'
    else
      candidate_env_files(project_dir: project_dir, ipa_path: ipa_path).each do |env_file|
        next unless File.file?(env_file)

        value = read_dotenv_value(env_file, 'PGYER_API_KEY')
        if present?(value)
          raw = value
          source = env_file
          break
        end
      end
    end

    return nil unless present?(raw)

    entries = parse_api_key_entries(raw)
    return nil if entries.empty?

    selected =
      if entries.length == 1
        entries.first
      else
        select_api_key_entry(entries, source: source, interactive: interactive)
      end

    { key: selected[:key], label: selected[:label], source: source }
  end

  def self.select_api_key_entry(entries, source:, interactive:)
    can_prompt = interactive && !ENV['CI'] &&
                 (($stdin.tty? && $stdout.tty?) || ENV['XSHIP_FORCE_PGYER_PROMPT'] == '1')
    unless can_prompt
      raise Error, "Multiple Pgyer API keys found (#{entries.length} via #{source}). Specify a single key with --pgyer-api-key in non-interactive mode."
    end

    lines = entries.each_with_index.map do |entry, index|
      masked = mask_api_key(entry[:key])
      display = entry[:label] ? "#{entry[:label]} (#{masked})" : masked
      tag = index.zero? ? ' [default]' : ''
      "  #{index + 1}. #{display}#{tag}"
    end

    $stdout.puts "Multiple Pgyer API keys found (via #{source}):\n#{lines.join("\n")}"
    loop do
      $stdout.print "Select Pgyer API key [1-#{entries.length}, Enter for 1]: "
      $stdout.flush
      input = $stdin.gets
      return entries.first if input.nil? || input.strip.empty?

      index = Integer(input.strip, 10) rescue nil
      return entries[index - 1] if index && index.between?(1, entries.length)

      $stdout.puts "Enter a number from 1 to #{entries.length}, or press Enter for default."
    end
  end

  def self.candidate_env_files(project_dir: nil, ipa_path: nil)
    paths = []
    if present?(project_dir)
      paths << File.join(File.expand_path(project_dir), 'fastlane', '.env')
    end
    paths << File.join(Dir.pwd, 'fastlane', '.env')

    if present?(ipa_path)
      dir = File.dirname(File.expand_path(ipa_path))
      4.times do
        paths << File.join(dir, 'fastlane', '.env')
        parent = File.dirname(dir)
        break if parent == dir

        dir = parent
      end
    end

    paths.uniq
  end

  def self.read_dotenv_value(path, key)
    File.foreach(path, encoding: 'UTF-8') do |raw_line|
      line = raw_line.strip
      next if line.empty? || line.start_with?('#')

      line = line.sub(/\Aexport\s+/, '')
      name, value = line.split('=', 2)
      next unless name && name.strip == key

      cleaned = value.to_s.strip
      if (cleaned.start_with?('"') && cleaned.end_with?('"')) ||
         (cleaned.start_with?("'") && cleaned.end_with?("'"))
        cleaned = cleaned[1..-2]
      else
        cleaned = cleaned.sub(/\s+#.*\z/, '').strip
      end
      return cleaned unless cleaned.empty?
    end
    nil
  rescue StandardError
    nil
  end

  def self.normalize_install_type(value)
    return '1' unless present?(value)

    normalized = INSTALL_TYPES[value.to_s.strip.downcase]
    unless normalized
      raise Error, "Invalid install type '#{value}'. Use 1 (public), 2 (password), or 3 (invite)."
    end

    normalized
  end

  def self.detect_build_type(file_path, explicit_type: nil)
    if present?(explicit_type)
      normalized = explicit_type.to_s.strip.downcase
      unless BUILD_TYPES.include?(normalized)
        raise Error, "Invalid build type '#{explicit_type}'. Use ios or android."
      end
      return normalized
    end

    ext = File.extname(file_path.to_s).downcase
    detected = EXTENSION_BUILD_TYPES[ext]
    unless detected
      raise Error, "Unsupported package file '#{File.basename(file_path.to_s)}'. Pgyer supports .ipa (iOS) and .apk (Android) files."
    end

    detected
  end

  def self.present?(value)
    !value.nil? && !value.to_s.strip.empty?
  end

  def self.validate_options!(api_key: nil, project_dir: nil, ipa_path: nil, install_type: nil, password: nil, interactive: true)
    resolved = resolve_api_key(
      cli_key: api_key,
      project_dir: project_dir,
      ipa_path: ipa_path,
      interactive: interactive
    )
    unless resolved
      raise Error, 'Pgyer API key not found. Set PGYER_API_KEY, add it to fastlane/.env, or pass --pgyer-api-key.'
    end

    normalized_type = normalize_install_type(install_type || ENV['PGYER_INSTALL_TYPE'])
    resolved_password = present?(password) ? password.to_s : ENV['PGYER_PASSWORD']
    if normalized_type == '2' && !present?(resolved_password)
      raise Error, 'Pgyer install type 2 (password) requires --password (or PGYER_PASSWORD).'
    end

    {
      api_key: resolved[:key],
      api_key_label: resolved[:label],
      api_key_source: resolved[:source],
      install_type: normalized_type,
      password: present?(resolved_password) ? resolved_password : nil
    }
  end

  def initialize(argv)
    @options = {
      api_key: nil,
      project_dir: nil,
      build_type: nil,
      desc: nil,
      install_type: nil,
      password: nil,
      channel: nil,
      api_base: ENV.fetch('PGYER_API_BASE', DEFAULT_API_BASE),
      poll_timeout: DEFAULT_POLL_TIMEOUT,
      poll_interval: DEFAULT_POLL_INTERVAL,
      wait: true,
      interactive: true,
      notify: [],
      bark: [],
      feishu_secret: nil,
      notify_enabled: true,
      dry_run: false
    }

    name = ENV.fetch('SCRIPT_NAME_OVERRIDE', 'xship')
    parser = OptionParser.new do |options|
      options.banner = "Usage: #{name} pgyer <IPA_OR_APK_PATH> [options]"
      options.separator 'Upload an iOS (.ipa) or Android (.apk) package to Pgyer (蒲公英) via API v2 with streaming progress.'
      options.on('--api-key KEY', '--pgyer-api-key KEY', 'Pgyer API key (overrides PGYER_API_KEY and fastlane/.env)') do |value|
        @options[:api_key] = value
      end
      options.on('--build-type TYPE', BUILD_TYPES, 'Override Pgyer buildType: ios or android (auto-detected from .ipa/.apk)') do |value|
        @options[:build_type] = value
      end
      options.on('--project-dir PATH', 'Project directory used to locate fastlane/.env') do |value|
        @options[:project_dir] = value
      end
      options.on('--desc TEXT', '--pgyer-desc TEXT', 'Build update description (or "auto" / "auto:5" / "auto:<tag>" from git log, or PGYER_DESC)') do |value|
        @options[:desc] = value
      end
      options.on('--install-type TYPE', '--pgyer-install-type TYPE', '1/public (default), 2/password, or 3/invite') do |value|
        @options[:install_type] = value
      end
      options.on('--password PASSWORD', '--pgyer-password PASSWORD', 'Install password when install-type is 2/password') do |value|
        @options[:password] = value
      end
      options.on('--channel SHORTCUT', '--pgyer-channel SHORTCUT', 'Pgyer channel shortcut (or PGYER_CHANNEL)') do |value|
        @options[:channel] = value
      end
      options.on('--poll-timeout SECONDS', Integer, "Max seconds to wait for Pgyer build processing (default: #{DEFAULT_POLL_TIMEOUT})") do |value|
        raise Error, '--poll-timeout must be positive' if value <= 0

        @options[:poll_timeout] = value
      end
      options.on('--poll-interval SECONDS', Float, "Seconds between buildInfo polls (default: #{DEFAULT_POLL_INTERVAL})") do |value|
        raise Error, '--poll-interval must be positive' if value <= 0

        @options[:poll_interval] = value
      end
      options.on('--[no-]wait', 'Wait for Pgyer to finish processing the uploaded build (default: true)') do |value|
        @options[:wait] = value
      end
      options.on('--api-base URL', 'Override Pgyer API base URL (default: https://api.pgyer.com)') do |value|
        @options[:api_base] = value
      end
      options.on('--non-interactive', 'Fail instead of prompting when multiple API keys are configured') do
        @options[:interactive] = false
      end
      options.on('--notify URL', 'Send Feishu or Bark notification after upload (repeatable or comma-separated)') do |value|
        @options[:notify] << value
      end
      options.on('--bark URL_OR_KEY', 'Send Bark iOS push notification after upload (repeatable or comma-separated)') do |value|
        @options[:bark] << value
      end
      options.on('--feishu-secret SECRET', 'Feishu custom bot signing secret (or XSHIP_FEISHU_SECRET)') do |value|
        @options[:feishu_secret] = value
      end
      options.on('--no-notify', 'Disable automatic notifications even if XSHIP_NOTIFY_URL/XSHIP_BARK_URL is set') do
        @options[:notify_enabled] = false
      end
      options.on('--dry-run', 'Validate package (.ipa/.apk), options, and API key without uploading') do
        @options[:dry_run] = true
      end
      options.on('-h', '--help', 'Show help') do
        puts options
        return
      end
      options.separator ''
      options.separator 'Environment:'
      options.separator '    PGYER_API_KEY       API v2 key (comma-separated for multiple, e.g. "work:key1,personal:key2"; fallback: fastlane/.env)'
      options.separator '    PGYER_DESC          Default update description'
      options.separator '    PGYER_INSTALL_TYPE  Default install type (1/2/3 or public/password/invite)'
      options.separator '    PGYER_PASSWORD      Default install password when install-type is 2/password'
      options.separator '    PGYER_CHANNEL       Default channel shortcut'
      options.separator '    XSHIP_NOTIFY_URL    Feishu/Bark URL(s) (comma-separated, optional "label:url"; prompts when multiple)'
      options.separator '    XSHIP_FEISHU_SECRET Feishu custom bot signing secret (optional)'
      options.separator '    XSHIP_BARK_URL      Bark push URL/DeviceKey (comma-separated, optional "label:url")'
      options.separator ''
      options.separator 'Examples:'
      options.separator "    #{name} pgyer ./build/MyApp.ipa --desc \"QA build\""
      options.separator "    #{name} pgyer ./build/MyApp.ipa --desc auto"
      options.separator "    #{name} pgyer ./build/app-release.apk --desc \"Android QA build\""
      options.separator "    #{name} pgyer ./build/MyApp.ipa --desc \"QA\" --bark \"https://api.day.app/your_key\""
      options.separator "    #{name} pgyer ./build/MyApp.ipa --desc \"QA\" --notify \"https://open.feishu.cn/open-apis/bot/v2/hook/xxx\""
      options.separator "    #{name} pgyer ./build/MyApp.ipa --install-type password --password 1234"
      options.separator "    #{name} pgyer ./build/MyApp.ipa --dry-run"
    end

    arguments = parser.parse(argv)
    raise Error, "Missing package path. Usage: #{name} pgyer <IPA_OR_APK_PATH> [options]" if arguments.empty?
    raise Error, 'Specify only one package path' if arguments.length > 1

    @ipa_path = File.expand_path(arguments.first)
    raise Error, "Package file not found: #{@ipa_path}" unless File.file?(@ipa_path)
    raise Error, "Package file is empty: #{@ipa_path}" if File.size(@ipa_path).zero?
    @build_type = self.class.detect_build_type(@ipa_path, explicit_type: @options[:build_type])

    run
  end

  private

  def run
    validated = self.class.validate_options!(
      api_key: @options[:api_key],
      project_dir: @options[:project_dir],
      ipa_path: @ipa_path,
      install_type: @options[:install_type],
      password: @options[:password],
      interactive: @options[:interactive]
    )

    api_key = validated[:api_key]
    install_type = validated[:install_type]
    password = validated[:password]
    raw_desc = self.class.present?(@options[:desc]) ? @options[:desc] : (ENV['PGYER_DESC'] || ENV['PGYER_UPDATE_DESCRIPTION'])
    desc = self.class.resolve_description(
      raw_desc,
      project_dir: @options[:project_dir] || File.dirname(@ipa_path),
      platform: @build_type,
      interactive: @options[:interactive]
    )
    channel = self.class.present?(@options[:channel]) ? @options[:channel] : ENV['PGYER_CHANNEL']
    file_name = File.basename(@ipa_path)
    file_size = File.size(@ipa_path)
    key_info = validated[:api_key_label] ? "#{validated[:api_key_label]}, via #{validated[:api_key_source]}" : "via #{validated[:api_key_source]}"
    notify_targets, feishu_secret = resolve_notifications

    puts "Pgyer Upload"
    puts "File: #{@ipa_path} (#{format('%.2f', file_size.to_f / (1024 * 1024))} MB, #{@build_type})"
    puts "API Key: (set #{key_info})"
    puts "Install Type: #{install_type}"
    puts "Channel: #{channel}" if self.class.present?(channel)
    puts "Description: #{desc}" if self.class.present?(desc)
    if notify_targets.any?
      summary = notify_targets.map { |t| XshipNotifier.format_target_display(t) }.join(', ')
      puts "Notify: #{summary}#{self.class.present?(feishu_secret) ? ' [feishu-signed]' : ''}"
    end

    if @options[:dry_run]
      puts 'Dry run complete. No network requests or upload performed.'
      return
    end

    puts '[1/3] Requesting Pgyer upload token...'
    token_data = request_cos_token(
      api_key: api_key,
      install_type: install_type,
      password: password,
      desc: desc,
      channel: channel
    )

    endpoint = token_data['endpoint']
    params = token_data['params'].is_a?(Hash) ? token_data['params'].dup : {}
    build_key = token_data['key'] || params['key']
    raise Error, 'Pgyer getCOSToken response missing endpoint or upload params' unless self.class.present?(endpoint)

    params['key'] = build_key if self.class.present?(build_key) && !self.class.present?(params['key'])
    params['x-cos-meta-file-name'] = file_name unless self.class.present?(params['x-cos-meta-file-name'])

    upload_to_cos(endpoint: endpoint, params: params, file_name: file_name, file_size: file_size)

    unless @options[:wait] && self.class.present?(build_key)
      puts 'Upload finished. Skipped waiting for Pgyer build processing.'
      puts "Build Key: #{build_key}" if self.class.present?(build_key)
      fallback_url = self.class.present?(build_key) ? "https://www.pgyer.com/#{build_key}" : nil
      fallback_name = File.basename(@ipa_path, File.extname(@ipa_path))
      record_history(
        app_name: fallback_name,
        download_url: fallback_url,
        desc: desc
      )
      @last_result = {
        app_name: fallback_name,
        platform: @build_type,
        desc: desc,
        password: password,
        download_url: fallback_url
      }
      send_notifications(
        targets: notify_targets,
        feishu_secret: feishu_secret,
        info: @last_result
      )
      return
    end

    info = poll_build_info(api_key: api_key, build_key: build_key)
    result = print_result(info, build_key)
    record_history(
      app_name: result[:app_name],
      version: result[:version],
      build_version: result[:build_version],
      download_url: result[:download_url],
      desc: desc
    )
    @last_result = result.merge(platform: @build_type, desc: desc, password: password)
    send_notifications(
      targets: notify_targets,
      feishu_secret: feishu_secret,
      info: @last_result
    )
  end

  def self.resolve_description(raw_desc, project_dir:, platform: nil, interactive: true)
    return raw_desc unless present?(raw_desc)

    changelog_path = File.join(__dir__, 'changelog.rb')
    return raw_desc unless File.file?(changelog_path)

    require changelog_path
    return raw_desc unless XshipChangelog.auto_spec?(raw_desc)

    XshipChangelog.resolve(
      spec: raw_desc,
      project_dir: project_dir,
      platform: platform,
      interactive: interactive
    )
  end

  def record_history(app_name: nil, version: nil, build_version: nil, download_url: nil, desc: nil)
    history_path = File.join(__dir__, 'history.rb')
    return unless File.file?(history_path)

    require history_path
    git_ctx = nil
    changelog_path = File.join(__dir__, 'changelog.rb')
    if File.file?(changelog_path)
      require changelog_path
      git_ctx = XshipChangelog.git_context(@options[:project_dir] || File.dirname(@ipa_path))
    end

    XshipHistory.record(
      project: @options[:project_dir] || (git_ctx ? git_ctx[:root] : nil),
      platform: @build_type,
      package_path: @ipa_path,
      size_mb: (File.size(@ipa_path).to_f / (1024 * 1024)).round(2),
      app_name: app_name || File.basename(@ipa_path, File.extname(@ipa_path)),
      version: version,
      build_version: build_version,
      branch: git_ctx ? git_ctx[:branch] : nil,
      commit: git_ctx ? git_ctx[:commit] : nil,
      download_url: download_url,
      desc: desc
    )
  rescue StandardError
    nil
  end

  def self.resolve_notification_options(cli_notify: [], cli_bark: [], cli_feishu_secret: nil, notify_enabled: true, project_dir: nil, package_path: nil, interactive: true)
    return [[], nil] unless notify_enabled

    notifier_path = File.join(__dir__, 'notify.rb')
    return [[], nil] unless File.file?(notifier_path)

    require notifier_path
    targets = XshipNotifier.resolve_targets(
      cli_notify: cli_notify,
      cli_bark: cli_bark,
      project_dir: project_dir,
      package_path: package_path
    )
    selected = XshipNotifier.select_targets(targets, interactive: interactive)
    secret = XshipNotifier.resolve_feishu_secret(
      cli_secret: cli_feishu_secret,
      project_dir: project_dir,
      package_path: package_path
    )
    [selected, secret]
  rescue XshipNotifier::Error => e
    raise Error, e.message
  end

  def resolve_notifications
    self.class.resolve_notification_options(
      cli_notify: @options[:notify],
      cli_bark: @options[:bark],
      cli_feishu_secret: @options[:feishu_secret],
      notify_enabled: @options[:notify_enabled],
      project_dir: @options[:project_dir],
      package_path: @ipa_path,
      interactive: @options[:interactive]
    )
  end

  def send_notifications(targets:, feishu_secret:, info:)
    return if targets.nil? || targets.empty?

    XshipNotifier.send_all(targets: targets, info: info, feishu_secret: feishu_secret)
  end

  def request_cos_token(api_key:, install_type:, password:, desc:, channel:)
    uri = build_uri('/apiv2/app/getCOSToken')
    form = {
      '_api_key' => api_key,
      'buildType' => @build_type,
      'buildInstallType' => install_type
    }
    form['buildPassword'] = password if self.class.present?(password)
    form['buildUpdateDescription'] = desc if self.class.present?(desc)
    form['buildChannelShortcut'] = channel if self.class.present?(channel)

    request = Net::HTTP::Post.new(uri)
    request.set_form_data(form)
    response = perform_http(uri, request, open_timeout: 30, read_timeout: 60)
    payload = parse_json_response(response, 'getCOSToken')
    ensure_pgyer_success!(payload, 'getCOSToken')
    payload['data'] || {}
  end

  def upload_to_cos(endpoint:, params:, file_name:, file_size:)
    uri = parse_http_uri(endpoint, 'Pgyer upload endpoint')
    boundary = "----XshipPgyerBoundary#{SecureRandom.hex(12)}"
    reporter = ProgressReporter.new(file_name: file_name, total_bytes: file_size)
    stream = nil

    begin
      stream = MultipartStream.new(
        boundary: boundary,
        fields: params,
        file_field: 'file',
        file_path: @ipa_path,
        file_name: file_name,
        on_progress: ->(sent, total) { reporter.update(sent, total) }
      )
      request = Net::HTTP::Post.new(uri)
      request['Content-Type'] = "multipart/form-data; boundary=#{boundary}"
      request['Content-Length'] = stream.size.to_s
      request.body_stream = stream

      response = perform_http(uri, request, open_timeout: 30, read_timeout: 600)
      reporter.finish_if_needed

      code = response.code.to_i
      unless code.between?(200, 299)
        body_snippet = response.body.to_s.strip[0, 300]
        raise Error, "Upload to Pgyer storage failed (HTTP #{code})#{body_snippet.empty? ? '' : ": #{body_snippet}"}"
      end
    ensure
      stream&.close
    end
  end

  def poll_build_info(api_key:, build_key:)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    puts '[3/3] Waiting for Pgyer to process build...'

    loop do
      uri = build_uri('/apiv2/app/buildInfo')
      uri.query = URI.encode_www_form('_api_key' => api_key, 'buildKey' => build_key)
      request = Net::HTTP::Get.new(uri)
      response = perform_http(uri, request, open_timeout: 30, read_timeout: 60)
      payload = parse_json_response(response, 'buildInfo')
      code = payload['code'].to_i

      return payload['data'] || {} if code == 0

      if PROCESSING_CODES.include?(code)
        elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
        if elapsed >= @options[:poll_timeout]
          raise Error, "Timed out waiting for Pgyer to process build (#{@options[:poll_timeout]}s). Build key: #{build_key}"
        end

        sleep(@options[:poll_interval])
        next
      end

      ensure_pgyer_success!(payload, 'buildInfo')
    end
  end

  def print_result(info, fallback_build_key)
    name = info['buildName']
    version = info['buildVersion']
    build_version = info['buildBuildVersion'] || info['buildVersionNo']
    shortcut = info['buildShortcutUrl']
    qr_url = info['buildQRCodeURL']
    build_key = info['buildKey'] || fallback_build_key

    download_url =
      if self.class.present?(shortcut)
        "https://www.pgyer.com/#{shortcut}"
      elsif self.class.present?(build_key)
        "https://www.pgyer.com/#{build_key}"
      end

    puts 'Pgyer upload succeeded!'
    puts "App: #{name}" if self.class.present?(name)
    if self.class.present?(version)
      version_line = self.class.present?(build_version) ? "#{version} (#{build_version})" : version
      puts "Version: #{version_line}"
    end
    puts "Download URL: #{download_url}" if self.class.present?(download_url)
    puts "QR Code: #{qr_url}" if self.class.present?(qr_url)

    {
      app_name: name,
      version: version,
      build_version: build_version,
      download_url: download_url,
      qr_url: qr_url
    }
  end

  def build_uri(path)
    base = @options[:api_base].to_s.sub(%r{/+\z}, '')
    parse_http_uri("#{base}#{path}", '--api-base')
  end

  def parse_http_uri(raw, label)
    uri = URI.parse(raw.to_s)
    unless uri.is_a?(URI::HTTP) && self.class.present?(uri.host)
      raise Error, "Invalid URL for #{label}: #{raw}"
    end

    uri
  rescue URI::InvalidURIError
    raise Error, "Invalid URL for #{label}: #{raw}"
  end

  def perform_http(uri, request, open_timeout:, read_timeout:)
    http = Net::HTTP.new(uri.host, uri.port)
    http.use_ssl = (uri.scheme == 'https')
    http.open_timeout = open_timeout
    http.read_timeout = read_timeout
    http.request(request)
  rescue SocketError, SystemCallError, Timeout::Error, OpenSSL::SSL::SSLError => e
    raise Error, "Network error while contacting #{uri.host}: #{e.message}"
  end

  def parse_json_response(response, action)
    code = response.code.to_i
    unless code.between?(200, 299)
      raise Error, "Pgyer #{action} failed with HTTP #{code}"
    end

    JSON.parse(response.body.to_s)
  rescue JSON::ParserError
    raise Error, "Pgyer #{action} returned invalid JSON (HTTP #{response.code})"
  end

  def ensure_pgyer_success!(payload, action)
    code = payload['code'].to_i
    return if code == 0

    message = payload['message'] || 'Unknown Pgyer error'
    raise Error, "Pgyer #{action} failed (code #{code}): #{message}"
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    PgyerUploader.new(ARGV)
  rescue PgyerUploader::Error, OptionParser::ParseError => error
    warn "Error: #{error.message}"
    exit 1
  rescue Interrupt
    warn 'Upload cancelled.'
    exit 130
  end
end
