#!/usr/bin/env ruby
# frozen_string_literal: true

require 'base64'
require 'json'
require 'net/http'
require 'openssl'
require 'uri'

# Notification helper supporting Feishu (飞书) custom bot webhooks and Bark iOS push.
class XshipNotifier
  class Error < StandardError; end

  ENV_TARGET_KEYS = %w[XSHIP_NOTIFY_URL XSHIP_FEISHU_WEBHOOK XSHIP_WECOM_WEBHOOK XSHIP_DINGTALK_WEBHOOK XSHIP_BARK_URL].freeze

  def self.present?(value)
    !value.nil? && !value.to_s.strip.empty?
  end

  def self.mask_url(raw_url)
    uri = URI.parse(raw_url.to_s)
    segments = uri.path.to_s.split('/').reject(&:empty?)
    if segments.any?
      token = segments.last
      masked = token.length <= 6 ? '****' : "#{token[0, 4]}...#{token[-4, 4]}"
      prefix = segments.length > 1 ? "/#{segments[0..-2].join('/')}/" : '/'
      "#{uri.scheme}://#{uri.host}#{prefix}#{masked}"
    else
      "#{uri.scheme}://#{uri.host}"
    end
  rescue URI::InvalidURIError
    '****'
  end

  def self.detect_channel(url)
    text = url.to_s.downcase
    return :feishu if text.include?('open.feishu.cn/open-apis/bot/') || text.include?('open.larksuite.com/open-apis/bot/')
    return :wecom if text.include?('qyapi.weixin.qq.com/cgi-bin/webhook/')
    return :dingtalk if text.include?('oapi.dingtalk.com/robot/send')
    return :bark if text.include?('api.day.app/') || text.start_with?('bark://')

    :bark
  end

  def self.normalize_target(raw, forced_channel: nil)
    item = raw.to_s.strip
    return nil if item.empty?

    label = nil
    if item =~ /\A([^:\/\s]+):(https?:\/\/.+)\z/i
      label = Regexp.last_match(1).strip
      item = Regexp.last_match(2).strip
    elsif forced_channel == :bark && !item.include?('://') && item.include?(':')
      prefix, key = item.split(':', 2)
      label = prefix.strip unless prefix.strip.empty?
      item = key.strip
    end

    if forced_channel == :bark && !item.include?('://')
      url = "https://api.day.app/#{item}"
      return { channel: :bark, url: url, label: label }
    end

    url = item.sub(%r{\Abark://}i, 'https://')
    uri = URI.parse(url)
    unless uri.is_a?(URI::HTTP) && present?(uri.host)
      raise Error, "Invalid notification URL: #{raw}"
    end

    channel = forced_channel || detect_channel(url)
    { channel: channel, url: url.sub(%r{/+\z}, ''), label: label }
  rescue URI::InvalidURIError
    raise Error, "Invalid notification URL: #{raw}"
  end

  def self.format_target_display(target)
    masked = mask_url(target[:url])
    if present?(target[:label])
      "#{target[:label]} [#{target[:channel]}] (#{masked})"
    else
      "#{target[:channel]} (#{masked})"
    end
  end

  def self.select_targets(targets, interactive: true)
    return targets if targets.nil? || targets.length <= 1

    can_prompt = interactive && !ENV['CI'] &&
                 (($stdin.tty? && $stdout.tty?) || ENV['XSHIP_FORCE_NOTIFY_PROMPT'] == '1')
    return targets unless can_prompt

    lines = targets.each_with_index.map do |target, index|
      "  #{index + 1}. #{format_target_display(target)}"
    end
    $stdout.puts "Multiple notification targets found:\n#{lines.join("\n")}"

    loop do
      $stdout.print "Select notification target(s) [1-#{targets.length}, comma-separated, all, 0=none, Enter for all]: "
      $stdout.flush
      input = $stdin.gets
      return targets if input.nil? || input.strip.empty?

      text = input.strip.downcase
      return targets if %w[a all].include?(text)
      return [] if %w[0 n none].include?(text)

      indices = text.split(',').map { |s| Integer(s.strip, 10) rescue nil }
      if !indices.empty? && indices.all? { |i| i && i.between?(1, targets.length) }
        return indices.uniq.map { |i| targets[i - 1] }
      end

      $stdout.puts "Enter numbers from 1 to #{targets.length} (e.g. 1 or 1,2), 'all', or '0' for none."
    end
  end

  def self.candidate_env_files(project_dir: nil, package_path: nil)
    paths = []
    paths << File.join(File.expand_path(project_dir), 'fastlane', '.env') if present?(project_dir)
    paths << File.join(Dir.pwd, 'fastlane', '.env')
    if present?(package_path)
      dir = File.dirname(File.expand_path(package_path))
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

  def self.lookup_env_or_dotenv(key, project_dir: nil, package_path: nil)
    return ENV[key].strip if present?(ENV[key])

    candidate_env_files(project_dir: project_dir, package_path: package_path).each do |env_file|
      next unless File.file?(env_file)

      value = read_dotenv_value(env_file, key)
      return value if present?(value)
    end
    nil
  end

  def self.resolve_targets(cli_notify: [], cli_bark: [], project_dir: nil, package_path: nil)
    targets = []

    Array(cli_notify).each do |raw|
      raw.to_s.split(',').each do |part|
        t = normalize_target(part)
        targets << t if t
      end
    end

    Array(cli_bark).each do |raw|
      raw.to_s.split(',').each do |part|
        t = normalize_target(part, forced_channel: :bark)
        targets << t if t
      end
    end

    if targets.empty?
      notify_val = lookup_env_or_dotenv('XSHIP_NOTIFY_URL', project_dir: project_dir, package_path: package_path)
      notify_val.to_s.split(',').each do |part|
        t = normalize_target(part)
        targets << t if t
      end

      feishu_val = lookup_env_or_dotenv('XSHIP_FEISHU_WEBHOOK', project_dir: project_dir, package_path: package_path)
      feishu_val.to_s.split(',').each do |part|
        t = normalize_target(part, forced_channel: :feishu)
        targets << t if t
      end

      wecom_val = lookup_env_or_dotenv('XSHIP_WECOM_WEBHOOK', project_dir: project_dir, package_path: package_path)
      wecom_val.to_s.split(',').each do |part|
        t = normalize_target(part, forced_channel: :wecom)
        targets << t if t
      end

      dingtalk_val = lookup_env_or_dotenv('XSHIP_DINGTALK_WEBHOOK', project_dir: project_dir, package_path: package_path)
      dingtalk_val.to_s.split(',').each do |part|
        t = normalize_target(part, forced_channel: :dingtalk)
        targets << t if t
      end

      bark_val = lookup_env_or_dotenv('XSHIP_BARK_URL', project_dir: project_dir, package_path: package_path)
      bark_val.to_s.split(',').each do |part|
        t = normalize_target(part, forced_channel: :bark)
        targets << t if t
      end
    end

    targets.uniq { |t| t[:url] }
  end

  def self.resolve_feishu_secret(cli_secret: nil, project_dir: nil, package_path: nil)
    return cli_secret.strip if present?(cli_secret)

    lookup_env_or_dotenv('XSHIP_FEISHU_SECRET', project_dir: project_dir, package_path: package_path)
  end

  def self.resolve_dingtalk_secret(project_dir: nil, package_path: nil)
    lookup_env_or_dotenv('XSHIP_DINGTALK_SECRET', project_dir: project_dir, package_path: package_path)
  end

  # DingTalk robot signature: HMAC-SHA256(key: secret, data: "#{timestamp_ms}\n#{secret}")
  def self.dingtalk_signed_url(raw_url, secret, timestamp_ms: nil)
    return raw_url unless present?(secret)

    ts = (timestamp_ms || (Time.now.to_f * 1000).to_i).to_s
    digest = OpenSSL::HMAC.digest('SHA256', secret, "#{ts}\n#{secret}")
    sign = URI.encode_www_form_component(Base64.strict_encode64(digest))
    sep = raw_url.include?('?') ? '&' : '?'
    "#{raw_url}#{sep}timestamp=#{ts}&sign=#{sign}"
  end

  def self.build_wecom_payload(items)
    list = items.is_a?(Array) ? items : [items]
    title = list.length > 1 ? build_combined_title(list) : build_title(list.first)
    lines = ["### #{title}"]
    lines.concat(build_markdown_body_lines(list))
    { 'msgtype' => 'markdown', 'markdown' => { 'content' => lines.join("\n") } }
  end

  def self.build_dingtalk_payload(items)
    list = items.is_a?(Array) ? items : [items]
    title = list.length > 1 ? build_combined_title(list) : build_title(list.first)
    lines = ["### #{title}"]
    lines.concat(build_markdown_body_lines(list))
    { 'msgtype' => 'markdown', 'markdown' => { 'title' => title, 'text' => lines.join("\n\n") } }
  end

  def self.build_combined_title(items)
    app = items.map { |i| i[:app_name] }.find { |n| present?(n) } || 'App'
    platforms = items.map { |i| i[:platform].to_s.downcase == 'android' ? 'Android' : 'iOS' }.uniq.join(' + ')
    "#{app} (#{platforms}) 上传成功"
  end

  def self.build_markdown_body_lines(items)
    first = items.first
    lines = []
    if present?(first[:version])
      ver = present?(first[:build_version]) ? "#{first[:version]} (#{first[:build_version]})" : first[:version]
      lines << "- **版本**：#{ver}"
    end
    lines << "- **更新说明**：#{first[:desc]}" if present?(first[:desc])
    lines << "- **安装密码**：#{first[:password]}" if present?(first[:password])
    items.each do |item|
      next unless present?(item[:download_url])

      plat = item[:platform].to_s.downcase == 'android' ? 'Android' : 'iOS'
      label = items.length > 1 ? "#{plat} 下载" : '下载链接'
      lines << "- **#{label}**：[点击打开安装页](#{item[:download_url]})"
    end
    lines
  end

  # Feishu custom bot v2 signature: HMAC-SHA256(key: "#{timestamp}\n#{secret}", data: "")
  def self.feishu_sign(timestamp, secret)
    string_to_sign = "#{timestamp}\n#{secret}"
    Base64.strict_encode64(OpenSSL::HMAC.digest('SHA256', string_to_sign, ''))
  end

  def self.build_feishu_payload(info, secret: nil, timestamp: nil)
    title = build_title(info)
    lines = build_summary_lines(info)
    elements = [
      {
        'tag' => 'markdown',
        'content' => lines.join("\n")
      }
    ]

    if present?(info[:download_url])
      elements << {
        'tag' => 'action',
        'actions' => [
          {
            'tag' => 'button',
            'text' => { 'tag' => 'plain_text', 'content' => '打开安装页面' },
            'type' => 'primary',
            'url' => info[:download_url]
          }
        ]
      }
    end

    payload = {
      'msg_type' => 'interactive',
      'card' => {
        'header' => {
          'title' => { 'tag' => 'plain_text', 'content' => title },
          'template' => 'green'
        },
        'elements' => elements
      }
    }

    if present?(secret)
      ts = (timestamp || Time.now.to_i).to_s
      payload['timestamp'] = ts
      payload['sign'] = feishu_sign(ts, secret)
    end

    payload
  end

  def self.build_bark_payload(info)
    payload = {
      'title' => build_title(info),
      'body' => build_summary_lines(info, markdown: false).join("\n"),
      'group' => 'xship'
    }
    payload['url'] = info[:download_url] if present?(info[:download_url])
    payload['copy'] = info[:password] if present?(info[:password])
    payload
  end

  def self.build_title(info)
    app = present?(info[:app_name]) ? info[:app_name] : 'App'
    platform = present?(info[:platform]) ? info[:platform].to_s.upcase : ''
    platform = 'iOS' if platform == 'IOS'
    platform = 'Android' if platform == 'ANDROID'
    platform.empty? ? "#{app} 上传成功" : "#{app} (#{platform}) 上传成功"
  end

  def self.build_summary_lines(info, markdown: true)
    lines = []
    if present?(info[:version])
      ver = present?(info[:build_version]) ? "#{info[:version]} (#{info[:build_version]})" : info[:version]
      lines << (markdown ? "**版本**：#{ver}" : "版本: #{ver}")
    end
    if present?(info[:desc])
      lines << (markdown ? "**更新说明**：#{info[:desc]}" : "说明: #{info[:desc]}")
    end
    if present?(info[:password])
      lines << (markdown ? "**安装密码**：#{info[:password]}" : "安装密码: #{info[:password]}")
    end
    if present?(info[:download_url])
      lines << (markdown ? "**下载链接**：#{info[:download_url]}" : "链接: #{info[:download_url]}")
    end
    if present?(info[:qr_url]) && markdown
      lines << "**二维码**：[点击查看](#{info[:qr_url]})"
    end
    lines
  end

  def self.send_all(targets:, info:, feishu_secret: nil)
    return if targets.nil? || targets.empty?

    targets.each do |target|
      send_one(target: target, info: info, feishu_secret: feishu_secret)
    end
  end

  def self.send_combined(targets:, items:, feishu_secret: nil)
    return if targets.nil? || targets.empty? || items.nil? || items.empty?
    return send_all(targets: targets, info: items.first, feishu_secret: feishu_secret) if items.length == 1

    targets.each do |target|
      payload =
        case target[:channel]
        when :feishu then build_combined_feishu_payload(items, secret: feishu_secret)
        when :wecom then build_wecom_payload(items)
        when :dingtalk then build_dingtalk_payload(items)
        else build_combined_bark_payload(items)
        end
      post_payload(target: target, payload: payload)
    end
  end

  def self.build_combined_feishu_payload(items, secret: nil, timestamp: nil)
    app = items.map { |i| i[:app_name] }.find { |n| present?(n) } || 'App'
    platforms = items.map { |i| i[:platform].to_s.downcase == 'android' ? 'Android' : 'iOS' }.uniq.join(' + ')
    title = "#{app} (#{platforms}) 上传成功"

    lines = []
    first = items.first
    if present?(first[:version])
      ver = present?(first[:build_version]) ? "#{first[:version]} (#{first[:build_version]})" : first[:version]
      lines << "**版本**：#{ver}"
    end
    lines << "**更新说明**：#{first[:desc]}" if present?(first[:desc])
    lines << "**安装密码**：#{first[:password]}" if present?(first[:password])

    actions = []
    items.each do |item|
      plat = item[:platform].to_s.downcase == 'android' ? 'Android' : 'iOS'
      lines << "**#{plat} 下载**：#{item[:download_url]}" if present?(item[:download_url])
      next unless present?(item[:download_url])

      actions << {
        'tag' => 'button',
        'text' => { 'tag' => 'plain_text', 'content' => "打开 #{plat} 安装页" },
        'type' => plat == 'iOS' ? 'primary' : 'default',
        'url' => item[:download_url]
      }
    end

    elements = [{ 'tag' => 'markdown', 'content' => lines.join("\n") }]
    elements << { 'tag' => 'action', 'actions' => actions } unless actions.empty?

    payload = {
      'msg_type' => 'interactive',
      'card' => {
        'header' => {
          'title' => { 'tag' => 'plain_text', 'content' => title },
          'template' => 'green'
        },
        'elements' => elements
      }
    }

    if present?(secret)
      ts = (timestamp || Time.now.to_i).to_s
      payload['timestamp'] = ts
      payload['sign'] = feishu_sign(ts, secret)
    end
    payload
  end

  def self.build_combined_bark_payload(items)
    app = items.map { |i| i[:app_name] }.find { |n| present?(n) } || 'App'
    platforms = items.map { |i| i[:platform].to_s.downcase == 'android' ? 'Android' : 'iOS' }.uniq.join(' + ')
    first = items.first

    lines = []
    if present?(first[:version])
      ver = present?(first[:build_version]) ? "#{first[:version]} (#{first[:build_version]})" : first[:version]
      lines << "版本: #{ver}"
    end
    lines << "说明: #{first[:desc]}" if present?(first[:desc])
    lines << "安装密码: #{first[:password]}" if present?(first[:password])
    items.each do |item|
      plat = item[:platform].to_s.downcase == 'android' ? 'Android' : 'iOS'
      lines << "#{plat}: #{item[:download_url]}" if present?(item[:download_url])
    end

    ios_item = items.find { |i| i[:platform].to_s.downcase == 'ios' && present?(i[:download_url]) }
    primary_url = (ios_item || items.find { |i| present?(i[:download_url]) })&.dig(:download_url)

    payload = {
      'title' => "#{app} (#{platforms}) 上传成功",
      'body' => lines.join("\n"),
      'group' => 'xship'
    }
    payload['url'] = primary_url if present?(primary_url)
    payload['copy'] = first[:password] if present?(first[:password])
    payload
  end

  def self.send_one(target:, info:, feishu_secret: nil)
    payload =
      case target[:channel]
      when :feishu then build_feishu_payload(info, secret: feishu_secret)
      when :wecom then build_wecom_payload([info])
      when :dingtalk then build_dingtalk_payload([info])
      else build_bark_payload(info)
      end
    post_payload(target: target, payload: payload)
  end

  def self.post_payload(target:, payload:)
    final_url = target[:url]
    if target[:channel] == :dingtalk
      secret = resolve_dingtalk_secret
      final_url = dingtalk_signed_url(final_url, secret) if present?(secret)
    end
    uri = URI.parse(final_url)

    request = Net::HTTP::Post.new(uri)
    request['Content-Type'] = 'application/json; charset=utf-8'
    request.body = JSON.generate(payload)

    http = Net::HTTP.new(uri.host, uri.port)
    http.use_ssl = (uri.scheme == 'https')
    http.open_timeout = 5
    http.read_timeout = 8
    response = http.request(request)
    code = response.code.to_i

    unless code.between?(200, 299)
      warn "Warning: Notification failed for #{target[:channel]} (#{mask_url(target[:url])}): HTTP #{code}"
      return false
    end

    if target[:channel] == :feishu
      parsed = JSON.parse(response.body.to_s) rescue {}
      api_code = parsed['code'] || parsed['StatusCode']
      if api_code && api_code.to_i != 0
        warn "Warning: Feishu notification failed (#{mask_url(target[:url])}): #{parsed['msg'] || parsed['StatusMessage'] || api_code}"
        return false
      end
    end

    puts "Notification sent (#{target[:channel]}): #{mask_url(target[:url])}"
    true
  rescue StandardError => e
    warn "Warning: Notification failed for #{target[:channel]} (#{mask_url(target[:url])}): #{e.message}"
    false
  end
end
