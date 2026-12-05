#!/usr/bin/env ruby
# frozen_string_literal: true

require 'json'
require 'open3'
require 'optparse'
require 'rexml/document'
require 'shellwords'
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
  ].freeze

  CONFIG_EXTENSIONS = %w[.json .plist .env .xcconfig .yaml .yml .txt .cfg .conf].freeze
  MAX_CONFIG_BYTES = 2 * 1024 * 1024
  URL_REGEX = %r{(?:https?|wss?)://[a-zA-Z0-9][a-zA-Z0-9.-]*[a-zA-Z0-9](?::\d{1,5})?(?:/[a-zA-Z0-9._~:/?#\[\]@!$&'()*+,;=%-]*)?}.freeze

  def initialize(argv)
    @options = {
      all_domains: false,
      verbose: false,
      json: false,
      forbid_hosts: [],
      expect_hosts: []
    }
    name = ENV.fetch('SCRIPT_NAME_OVERRIDE', 'xship')
    parser = OptionParser.new do |options|
      options.banner = "Usage: #{name} inspect <IPA_PATH> [options]"
      options.separator 'Inspect an exported .ipa for version, signing, environment, and embedded domains/URLs.'
      options.on('--forbid-host HOST', 'Fail if this domain (or subdomain) is found in the IPA (repeatable)') { |v| @options[:forbid_hosts] << v.downcase.strip }
      options.on('--expect-host HOST', 'Fail if this domain (or subdomain) is NOT found in the IPA (repeatable)') { |v| @options[:expect_hosts] << v.downcase.strip }
      options.on('--verbose', 'Also print extracted full URLs') { @options[:verbose] = true }
      options.on('--all-domains', 'Include system and third-party SDK domains without noise filtering') { @options[:all_domains] = true }
      options.on('--json', 'Output inspection result as JSON') { @options[:json] = true }
      options.on('-h', '--help', 'Show help') { puts options; return }
    end

    arguments = parser.parse(argv)
    raise Error, 'Provide a path to an .ipa file (or directory containing one)' if arguments.empty?
    raise Error, 'Specify only one .ipa path' if arguments.length > 1

    @ipa_path = resolve_ipa_path(arguments.first)
    run
  end

  private

  def resolve_ipa_path(input)
    expanded = File.expand_path(input)
    if File.directory?(expanded)
      candidates = Dir.glob(File.join(expanded, '*.ipa')).sort_by { |path| File.mtime(path) }
      raise Error, "No .ipa file found in directory: #{expanded}" if candidates.empty?

      return candidates.last
    end
    raise Error, "IPA file not found: #{expanded}" unless File.file?(expanded)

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

      size_mb = (File.size(@ipa_path).to_f / (1024 * 1024)).round(2)
      team_ids = provision['TeamIdentifier']
      team_id = team_ids.is_a?(Array) ? team_ids.first : team_ids

      report = {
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

    unless report[:configured_urls].empty?
      puts 'Info.plist URLs:'
      report[:configured_urls].each { |key, value| puts "  - #{key}: #{value}" }
    end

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
    puts '================================================='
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
