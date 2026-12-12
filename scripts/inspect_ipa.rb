#!/usr/bin/env ruby
# frozen_string_literal: true

require 'json'
require 'open3'
require 'optparse'
require 'rexml/document'
require 'shellwords'
require 'time'
require 'tmpdir'
require 'uri'

# Inspect an exported .ipa for version, signing, environment, and embedded domains/URLs.
class IpaInspector
  class Error < StandardError; end

  NOISE_HOST_SUFFIXES = %w[
    apple.com icloud.com mzstatic.com w3.org xmlsoap.org openxmlformats.org
    adobe.com digicert.com entrust.net verisign.com globalsign.com letsencrypt.org
    sectigo.com comodoca.com usertrust.com example.com example.org example.net
    schema.org opensource.org apache.org ietf.org unicode.org gnu.org
    creativecommons.org purl.org oasis-open.org localhost
    app-analytics-services.com app-analytics-services-att.com goo.gl
    firebaseio.com firebaseapp.com crashlytics.com googleapis.com gstatic.com
    google.com mtcaptcha.com linkedin.com facebook.com fbcdn.net twitter.com
    sentry.io bugly.qq.com umeng.com
    flutter.dev pub.dev dart.dev dartlang.org googlesource.com
    developer.mozilla.org github.com ibm.com
  ].freeze

  CONFIG_EXTENSIONS = %w[.json .plist .env .xcconfig .yaml .yml .txt .cfg .conf].freeze
  MAX_CONFIG_BYTES = 2 * 1024 * 1024
  URL_REGEX = %r{(?:https?|wss?)://[a-zA-Z0-9][a-zA-Z0-9.-]*[a-zA-Z0-9](?::\d{1,5})?(?:/[a-zA-Z0-9._~:/?#\[\]@!$&'()*+,;=%-]*)?}.freeze

  def initialize(argv)
    @options = {
      all_domains: false,
      verbose: false,
      json: false,
      diff: false,
      forbid_hosts: [],
      expect_hosts: []
    }
    name = ENV.fetch('SCRIPT_NAME_OVERRIDE', 'xship')
    parser = OptionParser.new do |options|
      options.banner = "Usage: #{name} inspect <IPA_OR_APK_PATH> [options]"
      options.separator 'Inspect an exported .ipa or .apk for version, signing, domains, store checks, or size diff.'
      options.on('--diff', 'Compare package size between <OLD_PKG> and <NEW_PKG> (or `last <NEW_PKG>` via history)') { @options[:diff] = true }
      options.on('--forbid-host HOST', 'Fail if this domain (or subdomain) is found in the package (repeatable)') { |v| @options[:forbid_hosts] << v.downcase.strip }
      options.on('--expect-host HOST', 'Fail if this domain (or subdomain) is NOT found in the package (repeatable)') { |v| @options[:expect_hosts] << v.downcase.strip }
      options.on('--verbose', 'Also print extracted full URLs') { @options[:verbose] = true }
      options.on('--all-domains', 'Include system and third-party SDK domains without noise filtering') { @options[:all_domains] = true }
      options.on('--json', 'Output inspection result as JSON') { @options[:json] = true }
      options.on('-h', '--help', 'Show help') { puts options; return }
      options.separator ''
      options.separator 'Examples:'
      options.separator "    #{name} inspect ./build/MyApp.ipa --forbid-host dev.example.com"
      options.separator "    #{name} inspect ./build/app-release.apk"
      options.separator "    #{name} inspect --diff ./old.ipa ./new.ipa"
      options.separator "    #{name} inspect --diff last ./new.ipa"
    end

    arguments = parser.parse(argv)
    if @options[:diff]
      if arguments.length == 2 && arguments[0].downcase == 'last'
        @new_pkg = resolve_ipa_path(arguments[1])
        @old_pkg = resolve_last_history_package(@new_pkg)
      elsif arguments.length == 1
        @new_pkg = resolve_ipa_path(arguments[0])
        @old_pkg = resolve_last_history_package(@new_pkg)
      elsif arguments.length == 2
        @old_pkg = resolve_ipa_path(arguments[0])
        @new_pkg = resolve_ipa_path(arguments[1])
      else
        raise Error, "Usage: #{name} inspect --diff <OLD_PKG|last> <NEW_PKG>"
      end
      run_diff
      return
    end

    raise Error, 'Provide a path to an .ipa or .apk file (or directory containing one)' if arguments.empty?
    raise Error, 'Specify only one package path (or use --diff <OLD> <NEW>)' if arguments.length > 1

    @ipa_path = resolve_ipa_path(arguments.first)
    @package_type = File.extname(@ipa_path).downcase == '.apk' ? 'apk' : 'ipa'
    run
  end

  private

  def resolve_last_history_package(new_pkg)
    history_path = File.join(__dir__, 'history.rb')
    raise Error, 'xship history module (history.rb) was not found beside inspect_ipa.rb.' unless File.file?(history_path)

    require history_path
    platform = File.extname(new_pkg).downcase == '.apk' ? 'android' : 'ios'
    record = XshipHistory.last_package(platform: platform, exclude_path: new_pkg)
    unless record && record['package_path']
      raise Error, "No previous #{platform} package found in xship history to diff against. Pass both <OLD_PKG> and <NEW_PKG>."
    end

    record['package_path']
  end

  def resolve_ipa_path(input)
    expanded = File.expand_path(input)
    if File.directory?(expanded)
      candidates = Dir.glob(File.join(expanded, '*.{ipa,apk}')).sort_by { |path| File.mtime(path) }
      raise Error, "No .ipa or .apk file found in directory: #{expanded}" if candidates.empty?

      return candidates.last
    end
    raise Error, "Package file not found: #{expanded}" unless File.file?(expanded)

    expanded
  end

  def extract_ipa(destination)
    stdout, stderr, status = Open3.capture3('unzip', '-qq', '-o', @ipa_path, '-d', destination)
    return if status.success?

    detail = (stderr.empty? ? stdout : stderr).lines.last(5).join.strip
    raise Error, "Failed to unzip IPA: #{detail}"
  end

  def find_app_bundle(extracted_dir)
    apps = Dir.glob(File.join(extracted_dir, 'Payload', '*.app')).select { |p| File.directory?(p) }.sort
    raise Error, 'Invalid IPA: Payload/*.app not found' if apps.empty?

    apps.first
  end

  def parse_plist_file(path)
    return {} unless File.file?(path)

    stdout, _stderr, status = Open3.capture3('plutil', '-convert', 'json', '-o', '-', path)
    return JSON.parse(stdout) if status.success? && !stdout.strip.empty?

    parse_xml_plist(File.read(path))
  rescue StandardError
    {}
  end

  def parse_xml_plist(xml_text)
    doc = REXML::Document.new(xml_text)
    root_dict = doc.elements['/plist/dict']
    return {} unless root_dict

    rexml_node_to_ruby(root_dict)
  rescue StandardError
    {}
  end

  def rexml_node_to_ruby(node)
    case node.name
    when 'dict'
      result = {}
      children = node.elements.to_a
      index = 0
      while index < children.length
        if children[index].name == 'key' && children[index + 1]
          result[children[index].text.to_s] = rexml_node_to_ruby(children[index + 1])
          index += 2
        else
          index += 1
        end
      end
      result
    when 'array'
      node.elements.map { |child| rexml_node_to_ruby(child) }
    when 'string', 'date'
      node.text.to_s
    when 'integer'
      node.text.to_i
    when 'real'
      node.text.to_f
    when 'true'
      true
    when 'false'
      false
    else
      node.text.to_s
    end
  end

  def parse_mobileprovision(path)
    return {} unless File.file?(path)

    raw = File.binread(path)
    start_idx = raw.index('<?xml') || raw.index('<plist')
    end_idx = raw.index('</plist>')
    return {} unless start_idx && end_idx

    xml = raw[start_idx...(end_idx + '</plist>'.bytesize)].force_encoding('UTF-8')
    xml = xml.encode('UTF-8', invalid: :replace, undef: :replace, replace: '')
    parse_xml_plist(xml)
  rescue StandardError
    {}
  end

  def extract_configured_urls(info)
    configured = {}
    info.each do |key, value|
      next if %w[NSAppTransportSecurity CFBundleURLTypes].include?(key)

      if value.is_a?(String) && value.match?(%r{\A(?:https?|wss?)://})
        configured[key] = value.strip
      end
    end
    configured
  end

  def normalize_host(raw_entry)
    text = raw_entry.to_s.strip
    return nil if text.empty?

    if text.include?('://')
      begin
        host = URI.parse(text).host
        return host ? host.downcase : nil
      rescue URI::InvalidURIError
        return nil
      end
    end

    host = text.split('/').first.to_s.split(':').first.to_s.downcase
    host.include?('.') ? host : nil
  end

  def collect_urls_from_object(value, urls)
    case value
    when String
      value.scan(URL_REGEX) { |match| urls << match }
    when Array
      value.each { |item| collect_urls_from_object(item, urls) }
    when Hash
      value.each_value { |item| collect_urls_from_object(item, urls) }
    end
  end

  def extract_urls_from_text(text, urls)
    clean = text.encode('UTF-8', 'binary', invalid: :replace, undef: :replace, replace: ' ')
    clean.scan(URL_REGEX) { |match| urls << match }
  end

  def scan_binary_urls(binary_path, urls)
    return unless File.file?(binary_path)

    stdout, _stderr, status = Open3.capture3('strings', '-', binary_path)
    if status.success?
      extract_urls_from_text(stdout, urls)
    else
      extract_urls_from_text(File.binread(binary_path), urls)
    end
  rescue StandardError
    extract_urls_from_text(File.binread(binary_path), urls)
  end

  def scan_domains_and_urls(app_dir, info)
    urls = []
    config_domains = []

    collect_urls_from_object(info, urls)

    ats = info['NSAppTransportSecurity']
    if ats.is_a?(Hash) && ats['NSExceptionDomains'].is_a?(Hash)
      ats['NSExceptionDomains'].each_key do |entry|
        entry_str = entry.to_s.strip
        urls << entry_str if entry_str.match?(URL_REGEX)
        host = normalize_host(entry_str)
        config_domains << host if host
      end
    end

    Dir.glob(File.join(app_dir, '**', '*')).each do |path|
      next unless File.file?(path)
      next if File.size(path) > MAX_CONFIG_BYTES
      next unless CONFIG_EXTENSIONS.include?(File.extname(path).downcase)
      next if path.include?('.lproj/') && File.extname(path).downcase == '.strings'

      extract_urls_from_text(File.binread(path), urls)
    end

    executable_name = info['CFBundleExecutable'].to_s
    scan_binary_urls(File.join(app_dir, executable_name), urls) unless executable_name.empty?
    scan_binary_urls(File.join(app_dir, 'Frameworks', 'App.framework', 'App'), urls)

    cleaned_urls = urls.map { |u| u.sub(/[.,;:)\]_]+\z/, '') }.uniq.sort
    all_hosts = config_domains.dup
    cleaned_urls.each do |u|
      host = normalize_host(u)
      all_hosts << host if host
    end
    all_hosts = all_hosts.compact.reject(&:empty?).uniq.sort

    unless @options[:all_domains]
      all_hosts = all_hosts.reject { |host| noise_host?(host) }
      cleaned_urls = cleaned_urls.select do |u|
        host = normalize_host(u)
        host && !noise_host?(host)
      end
    end

    [all_hosts, cleaned_urls]
  end

  def classify_domains(domains)
    groups = { dev: [], uat: [], prod: [] }
    domains.each do |host|
      tokens = host.split(/[.-]/)
      if tokens.any? { |t| %w[dev test sit qa debug].include?(t) }
        groups[:dev] << host
      elsif tokens.any? { |t| %w[uat staging stage pre acc].include?(t) } || host.include?('sguat')
        groups[:uat] << host
      else
        groups[:prod] << host
      end
    end
    groups
  end

  def noise_host?(host)
    return true if host == '127.0.0.1' || host == '0.0.0.0' || !host.include?('.')

    NOISE_HOST_SUFFIXES.any? { |suffix| host == suffix || host.end_with?(".#{suffix}") }
  end

  def host_matches?(found_hosts, target)
    found_hosts.any? { |host| host == target || host.end_with?(".#{target}") }
  end

  def run
    if @package_type == 'apk'
      run_apk
      return
    end

    report = nil
    Dir.mktmpdir('xship-inspect-') do |tmpdir|
      extract_ipa(tmpdir)
      app_dir = find_app_bundle(tmpdir)
      info = parse_plist_file(File.join(app_dir, 'Info.plist'))
      provision = parse_mobileprovision(File.join(app_dir, 'embedded.mobileprovision'))
      entitlements = provision['Entitlements'].is_a?(Hash) ? provision['Entitlements'] : {}
      configured_urls = extract_configured_urls(info)
      domains, urls = scan_domains_and_urls(app_dir, info)
      grouped_domains = classify_domains(domains)
      warnings = collect_ios_warnings(app_dir, info, provision, entitlements)

      size_mb = (File.size(@ipa_path).to_f / (1024 * 1024)).round(2)
      team_ids = provision['TeamIdentifier']
      team_id = team_ids.is_a?(Array) ? team_ids.first : team_ids

      report = {
        type: 'ipa',
        ipa: @ipa_path,
        size_mb: size_mb,
        app_name: info['CFBundleDisplayName'] || info['CFBundleName'] || File.basename(app_dir, '.app'),
        bundle_id: info['CFBundleIdentifier'],
        version: info['CFBundleShortVersionString'],
        build_number: info['CFBundleVersion'],
        min_ios: info['MinimumOSVersion'],
        signing: {
          team_name: provision['TeamName'],
          team_id: team_id,
          profile_name: provision['Name'],
          expiration: provision['ExpirationDate'],
          aps_environment: entitlements['aps-environment'],
          get_task_allow: entitlements['get-task-allow']
        },
        warnings: warnings,
        configured_urls: configured_urls,
        domain_groups: grouped_domains,
        domains: domains,
        urls: urls
      }
    end

    if @options[:json]
      puts JSON.pretty_generate(report)
    else
      print_report(report)
    end

    verify_host_rules!(report[:domains])
  end

  def collect_ios_warnings(app_dir, info, provision, entitlements)
    warnings = []
    unless File.file?(File.join(app_dir, 'PrivacyInfo.xcprivacy'))
      warnings << 'Missing PrivacyInfo.xcprivacy in app bundle'
    end

    ats = info['NSAppTransportSecurity']
    if ats.is_a?(Hash) && ats['NSAllowsArbitraryLoads'] == true
      warnings << 'NSAllowsArbitraryLoads is enabled (allows arbitrary HTTP traffic)'
    end

    if provision['ExpirationDate']
      begin
        exp = Time.iso8601(provision['ExpirationDate'].to_s)
        days_left = ((exp - Time.now) / 86_400).ceil
        if days_left <= 0
          warnings << "Provisioning profile is expired (#{provision['ExpirationDate']})"
        elsif days_left <= 30
          warnings << "Provisioning profile expires in #{days_left} day(s) (#{provision['ExpirationDate']})"
        end
      rescue StandardError
        # ignore unparseable date
      end
    end

    if entitlements['get-task-allow'] == true
      warnings << 'get-task-allow is true (debug signing; not eligible for App Store)'
    end

    warnings
  end

  def run_apk
    report = nil
    Dir.mktmpdir('xship-inspect-apk-') do |tmpdir|
      extract_ipa(tmpdir)
      meta = extract_apk_metadata(@ipa_path, tmpdir)
      domains, urls = scan_apk_domains_and_urls(tmpdir)
      grouped_domains = classify_domains(domains)
      size_mb = (File.size(@ipa_path).to_f / (1024 * 1024)).round(2)

      report = {
        type: 'apk',
        apk: @ipa_path,
        size_mb: size_mb,
        app_name: meta[:app_name] || File.basename(@ipa_path, '.apk'),
        package_name: meta[:package_name],
        version: meta[:version_name],
        version_code: meta[:version_code],
        min_sdk: meta[:min_sdk],
        target_sdk: meta[:target_sdk],
        warnings: meta[:warnings] || [],
        domain_groups: grouped_domains,
        domains: domains,
        urls: urls
      }
    end

    if @options[:json]
      puts JSON.pretty_generate(report)
    else
      print_apk_report(report)
    end

    verify_host_rules!(report[:domains])
  end

  def extract_apk_metadata(apk_path, extracted_dir)
    meta = { warnings: [] }
    aapt = find_aapt_tool
    if aapt
      args = File.basename(aapt) == 'aapt2' ? [aapt, 'dump', 'badging', apk_path] : [aapt, 'dump', 'badging', apk_path]
      stdout, _stderr, status = Open3.capture3(*args)
      if status.success?
        meta[:package_name] = stdout[/package: name='([^']+)'/, 1]
        meta[:version_code] = stdout[/versionCode='([^']+)'/, 1]
        meta[:version_name] = stdout[/versionName='([^']+)'/, 1]
        meta[:app_name] = stdout[/application-label(?:-[^:]+)?:'([^']+)'/, 1]
        meta[:min_sdk] = stdout[/sdkVersion:'([^']+)'/, 1]
        meta[:target_sdk] = stdout[/targetSdkVersion:'([^']+)'/, 1]
      end
    end

    manifest_path = File.join(extracted_dir, 'AndroidManifest.xml')
    if File.file?(manifest_path) && meta[:package_name].nil?
      raw = File.binread(manifest_path).force_encoding('UTF-8').scrub
      meta[:package_name] = raw[/package="([^"]+)"/, 1]
      meta[:version_name] ||= raw[/versionName="([^"]+)"/, 1]
      meta[:version_code] ||= raw[/versionCode="([^"]+)"/, 1]
      meta[:min_sdk] ||= raw[/minSdkVersion="([^"]+)"/, 1]
      meta[:target_sdk] ||= raw[/targetSdkVersion="([^"]+)"/, 1]
      meta[:warnings] << 'usesCleartextTraffic is enabled in AndroidManifest.xml' if raw.include?('usesCleartextTraffic="true"')
    end
    meta
  end

  def find_aapt_tool
    %w[aapt2 aapt].each do |tool|
      ENV.fetch('PATH', '').split(File::PATH_SEPARATOR).each do |dir|
        candidate = File.join(dir, tool)
        return candidate if File.file?(candidate) && File.executable?(candidate)
      end
    end
    android_home = ENV['ANDROID_HOME'] || ENV['ANDROID_SDK_ROOT']
    if android_home && File.directory?(android_home)
      found = Dir.glob(File.join(android_home, 'build-tools', '*', 'aapt2')).sort.last ||
              Dir.glob(File.join(android_home, 'build-tools', '*', 'aapt')).sort.last
      return found if found && File.executable?(found)
    end
    nil
  end

  def scan_apk_domains_and_urls(extracted_dir)
    urls = []
    Dir.glob(File.join(extracted_dir, '**', '*')).each do |path|
      next unless File.file?(path)

      ext = File.extname(path).downcase
      if CONFIG_EXTENSIONS.include?(ext) || ext == '.xml'
        next if File.size(path) > MAX_CONFIG_BYTES

        content = File.binread(path).force_encoding('UTF-8').scrub
        extract_urls_from_text(content, urls)
      elsif ext == '.dex' || File.basename(path) == 'libapp.so'
        content = File.binread(path).force_encoding('ASCII-8BIT')
        content.scan(%r{(?:https?|wss?)://[a-zA-Z0-9._~:/?#\[\]@!$&'()*+,;=%-]+}) do |match|
          urls << match.force_encoding('UTF-8').scrub
        end
      end
    end

    filtered_urls = []
    domains = []
    urls.uniq.sort.each do |raw_url|
      host = normalize_host(raw_url)
      next unless host
      next if !@options[:all_domains] && noise_host?(host)

      domains << host
      filtered_urls << raw_url
    end

    [domains.uniq.sort, filtered_urls.uniq.sort]
  end

  def print_apk_report(report)
    puts ''
    puts '================ xship APK Check ================'
    puts "APK:          #{report[:apk]} (#{report[:size_mb]} MB)"
    puts "App Name:     #{report[:app_name] || '-'}"
    puts "Package:      #{report[:package_name] || '-'}"
    puts "Version:      #{report[:version] || '-'} (#{report[:version_code] || '-'})"
    if report[:min_sdk] || report[:target_sdk]
      puts "SDK:          min=#{report[:min_sdk] || '-'} / target=#{report[:target_sdk] || '-'}"
    end

    unless report[:warnings].empty?
      puts "Warnings (#{report[:warnings].length}):"
      report[:warnings].each { |w| puts "  [!] #{w}" }
    end

    print_domains_section(report)
    puts '================================================='
  end

  def run_diff
    old_entries = zip_entries(@old_pkg)
    new_entries = zip_entries(@new_pkg)
    old_total = File.size(@old_pkg)
    new_total = File.size(@new_pkg)
    delta_bytes = new_total - old_total
    delta_pct = old_total.positive? ? ((delta_bytes.to_f / old_total) * 100.0).round(2) : 0.0

    all_keys = (old_entries.keys | new_entries.keys)
    changes = all_keys.filter_map do |name|
      before = old_entries[name] || 0
      after = new_entries[name] || 0
      diff = after - before
      next if diff.zero?

      status = before.zero? ? 'added' : (after.zero? ? 'removed' : 'changed')
      { path: name, status: status, before_bytes: before, after_bytes: after, delta_bytes: diff }
    end

    top_growth = changes.select { |c| c[:delta_bytes].positive? }.sort_by { |c| -c[:delta_bytes] }.first(10)
    top_shrink = changes.select { |c| c[:delta_bytes].negative? }.sort_by { |c| c[:delta_bytes] }.first(5)

    report = {
      old_package: @old_pkg,
      new_package: @new_pkg,
      old_size_mb: bytes_to_mb(old_total),
      new_size_mb: bytes_to_mb(new_total),
      delta_mb: bytes_to_mb(delta_bytes),
      delta_percent: delta_pct,
      top_growth: top_growth,
      top_shrink: top_shrink
    }

    if @options[:json]
      puts JSON.pretty_generate(report)
    else
      puts ''
      puts '================ xship Size Diff ================'
      puts "Old:          #{@old_pkg} (#{report[:old_size_mb]} MB)"
      puts "New:          #{@new_pkg} (#{report[:new_size_mb]} MB)"
      sign = delta_bytes >= 0 ? '+' : ''
      puts "Delta:        #{sign}#{report[:delta_mb]} MB (#{sign}#{delta_pct}%)"
      unless top_growth.empty?
        puts 'Top Growth:'
        top_growth.each do |item|
          puts format('  +%-9s [%s] %s', format_bytes(item[:delta_bytes]), item[:status], item[:path])
        end
      end
      unless top_shrink.empty?
        puts 'Top Shrink:'
        top_shrink.each do |item|
          puts format('  -%-9s [%s] %s', format_bytes(item[:delta_bytes].abs), item[:status], item[:path])
        end
      end
      puts '================================================='
    end
  end

  def zip_entries(zip_path)
    stdout, stderr, status = Open3.capture3('unzip', '-l', zip_path)
    unless status.success?
      raise Error, "Failed to list package entries (#{zip_path}): #{stderr.strip}"
    end

    entries = {}
    stdout.each_line do |line|
      if line =~ /^\s*(\d+)\s+\d{2,4}-\d{2}-\d{2,4}\s+\d{2}:\d{2}\s+(.+)$/
        size = Regexp.last_match(1).to_i
        name = Regexp.last_match(2).strip
        next if name.end_with?('/')

        entries[name] = size
      end
    end
    entries
  end

  def bytes_to_mb(bytes)
    (bytes.to_f / (1024 * 1024)).round(2)
  end

  def format_bytes(bytes)
    if bytes >= 1024 * 1024
      format('%.2f MB', bytes.to_f / (1024 * 1024))
    elsif bytes >= 1024
      format('%.1f KB', bytes.to_f / 1024)
    else
      "#{bytes} B"
    end
  end

  def print_report(report)
    puts ''
    puts '================ xship IPA Check ================'
    puts "IPA:          #{report[:ipa]} (#{report[:size_mb]} MB)"
    puts "App Name:     #{report[:app_name] || '-'}"
    puts "Bundle ID:    #{report[:bundle_id] || '-'}"
    puts "Version:      #{report[:version] || '-'} (#{report[:build_number] || '-'})"
    puts "Min iOS:      #{report[:min_ios] || '-'}"

    signing = report[:signing]
    if signing.values.any? { |v| !v.nil? && v.to_s != '' }
      team_label = [signing[:team_name], signing[:team_id]].compact.reject(&:empty?).join(' / ')
      puts "Team:         #{team_label.empty? ? '-' : team_label}"
      puts "Profile:      #{signing[:profile_name] || '-'}"
      puts "Expires:      #{signing[:expiration] || '-'}" if signing[:expiration]
      puts "APS Env:      #{signing[:aps_environment]}" if signing[:aps_environment]
    end

    unless report[:warnings].nil? || report[:warnings].empty?
      puts "Warnings (#{report[:warnings].length}):"
      report[:warnings].each { |w| puts "  [!] #{w}" }
    end

    unless report[:configured_urls].empty?
      puts 'Info.plist URLs:'
      report[:configured_urls].each { |key, value| puts "  - #{key}: #{value}" }
    end

    print_domains_section(report)
    puts '================================================='
  end

  def print_domains_section(report)
    domains = report[:domains]
    if domains.empty?
      puts 'Domains:      (none detected)'
    else
      groups = report[:domain_groups]
      puts "Domains (#{domains.length}):"
      unless groups[:dev].empty?
        puts "  [DEV/TEST] (#{groups[:dev].length})"
        groups[:dev].each { |domain| puts "    - #{domain}" }
      end
      unless groups[:uat].empty?
        puts "  [UAT/STAGING] (#{groups[:uat].length})"
        groups[:uat].each { |domain| puts "    - #{domain}" }
      end
      unless groups[:prod].empty?
        puts "  [PROD/OTHER] (#{groups[:prod].length})"
        groups[:prod].each { |domain| puts "    - #{domain}" }
      end
    end

    urls = report[:urls]
    if @options[:verbose] && !urls.empty?
      puts "URLs (#{urls.length}):"
      urls.each { |url| puts "  - #{url}" }
    elsif !urls.empty?
      puts "Tip:          #{urls.length} URLs found (pass --verbose to list all)"
    end
  end

  def verify_host_rules!(domains)
    violations = []
    @options[:forbid_hosts].each do |host|
      violations << "Forbidden host detected in IPA: #{host}" if host_matches?(domains, host)
    end
    @options[:expect_hosts].each do |host|
      violations << "Expected host NOT found in IPA: #{host}" unless host_matches?(domains, host)
    end
    return if violations.empty?

    raise Error, violations.join("\n")
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    IpaInspector.new(ARGV)
  rescue IpaInspector::Error, OptionParser::ParseError => e
    warn "Error: #{e.message}"
    exit 1
  end
end
