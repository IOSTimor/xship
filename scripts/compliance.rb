#!/usr/bin/env ruby
# frozen_string_literal: true

require 'json'
require 'open3'
require 'optparse'
require 'rexml/document'
require 'time'
require 'tmpdir'

# Pre-submission compliance and risk guard for Apple App Store (iOS) and Google Play (Android).
class ComplianceChecker
  class Error < StandardError; end

  DEFAULT_MIN_TARGET_SDK = 35
  MAX_SCAN_FILE_BYTES = 2 * 1024 * 1024
  MAX_SOURCE_FILES = 600

  SKIP_DIRS = %w[
    .git node_modules Pods build .dart_tool .gradle DerivedData
    .idea .vscode vendor __pycache__ .build xcuserdata
  ].freeze

  SOURCE_EXTENSIONS = %w[
    .swift .m .mm .h .kt .java .dart .ts .tsx .js .jsx
    .plist .xml .gradle .kts .json .yaml .yml .env .xcconfig .properties
  ].freeze

  CONFIG_EXTENSIONS = %w[
    .plist .xml .json .yaml .yml .env .xcconfig .properties .gradle .kts
  ].freeze

  PLACEHOLDER_USAGE_PATTERN = /\A(?:\s*|todo|tbd|placeholder|test|xxx|description|need\s+permission|\.+)\z/i

  HIGH_RISK_ANDROID_PERMS = {
    'android.permission.MANAGE_EXTERNAL_STORAGE' => 'All Files Access requires Google Play core-functionality declaration',
    'android.permission.QUERY_ALL_PACKAGES' => 'Package visibility requires Google Play justification',
    'android.permission.READ_SMS' => 'SMS permission is restricted to default SMS/handler apps',
    'android.permission.RECEIVE_SMS' => 'SMS permission is restricted to default SMS/handler apps',
    'android.permission.READ_CALL_LOG' => 'Call log permission is restricted by Google Play',
    'android.permission.REQUEST_INSTALL_PACKAGES' => 'Installing unknown apps is heavily restricted on Google Play',
    'android.permission.ACCESS_BACKGROUND_LOCATION' => 'Background location requires prominent disclosure and Play Console review'
  }.freeze

  EXTERNAL_PAYMENT_PATTERNS = {
    'Stripe' => /\b(?:stripe|checkout\.stripe\.com|stripe_sdk|flutter_stripe)\b/i,
    'PayPal' => /\b(?:paypal|braintree|flutter_braintree)\b/i,
    'Alipay' => /\b(?:alipay|tobias|alipay_kit)\b/i,
    'WeChatPay' => /\b(?:wxpay|wechatpay|wechat_pay|wechat_kit)\b/i,
    'Paddle' => /\b(?:paddle\.com|paddle_sdk)\b/i
  }.freeze

  OFFICIAL_IAP_PATTERN = /\b(?:StoreKit|SKPaymentQueue|in_app_purchase|purchases_flutter|RevenueCat|com\.android\.billingclient|BillingClient)\b/i

  ACCOUNT_CREATION_PATTERN = /\b(?:signUp|sign_up|createAccount|create_account|registerUser|register_user|ASAuthorizationAppleIDProvider|SignInWithApple|GIDSignIn|GoogleSignIn|FirebaseAuth|createUserWithEmailAndPassword)\b/

  ACCOUNT_DELETION_PATTERN = /(?:deleteAccount|delete_account|deleteUser|delete_user|removeAccount|remove_account|closeAccount|close_account|deactivateAccount|deactivate_account|注销账号|删除账号|账号注销|注销账户)/i

  THIRD_PARTY_SDKS = [
    { name: 'FirebaseAnalytics', pattern: /\b(?:FirebaseAnalytics|firebase_analytics|firebase-analytics)\b/i, tracking: false },
    { name: 'FirebaseCrashlytics', pattern: /\b(?:FirebaseCrashlytics|firebase_crashlytics|firebase-crashlytics)\b/i, tracking: false },
    { name: 'AppsFlyer', pattern: /\b(?:AppsFlyerLib|appsflyer_sdk|com\.appsflyer)\b/i, tracking: true },
    { name: 'Adjust', pattern: /\b(?:AdjustSdk|adjust_sdk|com\.adjust\.sdk)\b/i, tracking: true },
    { name: 'FacebookSDK', pattern: /\b(?:FBSDKCoreKit|facebook-android-sdk|flutter_facebook_auth)\b/i, tracking: true },
    { name: 'GoogleMobileAds/AdMob', pattern: /\b(?:GoogleMobileAds|google_mobile_ads|play-services-ads)\b/i, tracking: true },
    { name: 'UMeng', pattern: /\b(?:UMCommon|UMAnalytics|umeng_common_sdk)\b/i, tracking: true },
    { name: 'Bugly', pattern: /\b(?:Bugly|com\.tencent\.bugly)\b/i, tracking: false },
    { name: 'JPush', pattern: /\b(?:JPush|jpush_flutter|cn\.jiguang)\b/i, tracking: false },
    { name: 'WechatOpenSDK', pattern: /\b(?:WechatOpenSDK|fluwx|wechat-sdk-android)\b/i, tracking: false },
    { name: 'Sentry', pattern: /\b(?:Sentry|sentry_flutter|io\.sentry)\b/i, tracking: false },
    { name: 'Amplitude', pattern: /\b(?:Amplitude|amplitude_flutter)\b/i, tracking: true },
    { name: 'Mixpanel', pattern: /\b(?:Mixpanel|mixpanel_flutter)\b/i, tracking: true }
  ].freeze

  LOCAL_ENDPOINT_PATTERN = %r{(?:https?|wss?)://(?:localhost|127\.0\.0\.1|0\.0\.0\.0|10\.\d{1,3}\.\d{1,3}\.\d{1,3}|192\.168\.\d{1,3}\.\d{1,3})(?::\d+)?}i

  SECRET_PATTERNS = [
    { label: 'Private Key Block', pattern: /-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----/ },
    { label: 'Stripe Live Secret Key', pattern: /\bsk_live_[0-9a-zA-Z]{16,}\b/ },
    { label: 'AWS Access Key ID', pattern: /\bAKIA[0-9A-Z]{16}\b/ }
  ].freeze

  def initialize(argv)
    @argv = argv.dup
    @options = {
      platform: 'auto',
      min_target_sdk: DEFAULT_MIN_TARGET_SDK,
      strict: false,
      json: false
    }
    @findings = []
    @detected_sdks = []
  end

  def run
    parse_options!
    target_arg = @argv.first || '.'
    @target = File.expand_path(target_arg)
    raise Error, "Target path not found: #{@target}" unless File.exist?(@target)

    if File.file?(@target)
      ext = File.extname(@target).downcase
      case ext
      when '.ipa'
        @target_type = 'ipa'
        @platforms_checked = ['ios']
        scan_ipa_package(@target)
      when '.apk'
        @target_type = 'apk'
        @platforms_checked = ['android']
        scan_apk_package(@target)
      else
        raise Error, "Unsupported package file '#{@target}'. Pass a project directory, .ipa, or .apk."
      end
    elsif File.directory?(@target)
      @target_type = 'project'
      scan_project_directory(@target)
    else
      raise Error, "Unsupported target path: #{@target}"
    end

    report = build_report
    if @options[:json]
      puts JSON.pretty_generate(report)
    else
      print_report(report)
    end

    exit(1) if report[:verdict] == 'BLOCKED' || (@options[:strict] && report[:verdict] == 'WARN')
  end

  private

  def script_name
    ENV['SCRIPT_NAME_OVERRIDE'] || 'xship'
  end

  def parse_options!
    name = script_name
    parser = OptionParser.new do |opts|
      opts.banner = "Usage: #{name} compliance [PROJECT_DIR_OR_PKG] [options]"
      opts.separator 'Run Apple App Store (iOS) and Google Play (Android) pre-submission compliance checks.'
      opts.on('--platform PLATFORM', 'Target platform: auto (default), ios, android, or all') do |value|
        normalized = value.strip.downcase
        unless %w[auto ios android all].include?(normalized)
          raise Error, "Invalid --platform '#{value}'. Choose auto, ios, android, or all."
        end
        @options[:platform] = normalized
      end
      opts.on('--min-target-sdk N', Integer, "Minimum Google Play targetSdkVersion (default: #{DEFAULT_MIN_TARGET_SDK})") do |value|
        raise Error, '--min-target-sdk must be a positive integer' if value <= 0
        @options[:min_target_sdk] = value
      end
      opts.on('--strict', 'Exit non-zero when warnings are present (not only blockers)') { @options[:strict] = true }
      opts.on('--json', 'Output compliance report as JSON') { @options[:json] = true }
      opts.on('-h', '--help', 'Show help') do
        puts opts
        exit 0
      end
      opts.separator ''
      opts.separator 'Examples:'
      opts.separator "    #{name} compliance"
      opts.separator "    #{name} compliance /path/to/flutter-app --platform all --json"
      opts.separator "    #{name} compliance ./build/MyApp.ipa --strict"
      opts.separator "    #{name} compliance ./build/app-release.apk --min-target-sdk 35"
    end

    remaining = parser.parse(@argv)
    raise Error, 'Specify at most one project directory or package path.' if remaining.length > 1

    @argv = remaining
  rescue OptionParser::ParseError => e
    raise Error, e.message
  end

  def add_finding(id:, platform:, severity:, guideline:, message:, fix:, file: nil)
    return if @findings.any? { |f| f[:id] == id && f[:file] == file && f[:message] == message }

    item = {
      id: id,
      platform: platform,
      severity: severity,
      guideline: guideline,
      message: message,
      fix: fix
    }
    item[:file] = file if file
    @findings << item
  end

  # ---------------- Project Directory Scan ----------------

  def scan_project_directory(dir)
    has_ios = ios_project_present?(dir)
    has_android = android_project_present?(dir)

    @platforms_checked = case @options[:platform]
                         when 'ios' then ['ios']
                         when 'android' then ['android']
                         when 'all' then %w[ios android]
                         else
                           list = []
                           list << 'ios' if has_ios
                           list << 'android' if has_android
                           list
                         end

    if @platforms_checked.empty?
      raise Error, "Could not detect an iOS or Android project under #{dir}. Pass --platform ios|android|all explicitly."
    end

    source_files = collect_project_files(dir)
    dep_text = read_dependency_manifests(dir)
    source_corpus = build_source_corpus(source_files)

    detect_third_party_sdks("#{dep_text}\n#{source_corpus}")

    scan_ios_project(dir) if @platforms_checked.include?('ios')
    scan_android_project(dir) if @platforms_checked.include?('android')
    scan_common_project_rules(dir, source_files, dep_text, source_corpus)
  end

  def ios_project_present?(dir)
    !Dir.glob(File.join(dir, '*.xcodeproj')).empty? ||
      !Dir.glob(File.join(dir, '*.xcworkspace')).empty? ||
      File.directory?(File.join(dir, 'ios')) ||
      !find_ios_info_plists(dir).empty?
  end

  def android_project_present?(dir)
    File.file?(File.join(dir, 'build.gradle')) ||
      File.file?(File.join(dir, 'build.gradle.kts')) ||
      File.file?(File.join(dir, 'android', 'build.gradle')) ||
      File.file?(File.join(dir, 'android', 'build.gradle.kts')) ||
      !find_android_manifests(dir).empty?
  end

  def find_ios_info_plists(dir)
    candidates = []
    search_roots = [dir]
    search_roots << File.join(dir, 'ios') if File.directory?(File.join(dir, 'ios'))
    search_roots.uniq.each do |root|
      Dir.glob(File.join(root, '**', 'Info.plist')).each do |path|
        rel = relative_path(dir, path)
        next if skipped_path?(rel)
        next if rel.match?(%r{(?:Tests|UITests|UnitTests)/}i)

        candidates << path
      end
    end
    candidates.uniq.sort
  end

  def find_privacy_manifests(dir)
    Dir.glob(File.join(dir, '**', 'PrivacyInfo.xcprivacy')).reject do |path|
      skipped_path?(relative_path(dir, path))
    end
  end

  def find_android_manifests(dir)
    Dir.glob(File.join(dir, '**', 'src', 'main', 'AndroidManifest.xml')).reject do |path|
      skipped_path?(relative_path(dir, path))
    end
  end

  def find_android_gradles(dir)
    (Dir.glob(File.join(dir, '**', 'build.gradle')) +
     Dir.glob(File.join(dir, '**', 'build.gradle.kts'))).reject do |path|
      skipped_path?(relative_path(dir, path))
    end
  end

  def scan_ios_project(dir)
    privacy_files = find_privacy_manifests(dir)
    if privacy_files.empty?
      severity = @detected_sdks.empty? ? 'warning' : 'blocker'
      add_finding(
        id: 'IOS-PRIVACY-MANIFEST',
        platform: 'ios',
        severity: severity,
        guideline: 'Apple 5.1.1 / Privacy Manifest',
        message: 'Missing PrivacyInfo.xcprivacy in iOS project',
        fix: 'Add PrivacyInfo.xcprivacy declaring NSPrivacyAccessedAPITypes and data collection disclosures.'
      )
    else
      privacy_files.each do |pf|
        parsed = parse_plist_file(pf)
        next if parsed.is_a?(Hash)

        add_finding(
          id: 'IOS-PRIVACY-MANIFEST',
          platform: 'ios',
          severity: 'blocker',
          guideline: 'Apple 5.1.1 / Privacy Manifest',
          message: 'PrivacyInfo.xcprivacy is not a valid plist dictionary',
          fix: 'Validate PrivacyInfo.xcprivacy XML/plist syntax with `plutil -lint`.',
          file: relative_path(dir, pf)
        )
      end
    end

    info_plists = find_ios_info_plists(dir)
    info_plists.each do |plist_path|
      rel = relative_path(dir, plist_path)
      info = parse_plist_file(plist_path)
      next unless info.is_a?(Hash)

      check_ios_info_plist(info, rel)
    end
  end

  def check_ios_info_plist(info, file_label)
    # 1. Empty or placeholder usage descriptions
    info.each do |key, val|
      next unless key.start_with?('NS') && key.end_with?('UsageDescription')

      text = val.to_s.strip
      if text.empty? || text.length < 6 || text.match?(PLACEHOLDER_USAGE_PATTERN)
        add_finding(
          id: 'IOS-USAGE-DESC-EMPTY',
          platform: 'ios',
          severity: 'blocker',
          guideline: 'Apple 5.1.1 (Data Collection & Purpose Strings)',
          message: "#{key} is empty or contains placeholder text ('#{text}')",
          fix: "Provide a clear, user-facing reason explaining why the app needs #{key}.",
          file: file_label
        )
      end
    end

    # 2. ATS arbitrary loads
    ats = info['NSAppTransportSecurity']
    if ats.is_a?(Hash) && ats['NSAllowsArbitraryLoads'] == true
      add_finding(
        id: 'IOS-ATS-ARBITRARY-LOADS',
        platform: 'ios',
        severity: 'warning',
        guideline: 'Apple 2.5 / App Transport Security',
        message: 'NSAllowsArbitraryLoads is enabled (allows arbitrary unencrypted HTTP traffic)',
        fix: 'Disable NSAllowsArbitraryLoads and migrate endpoints to HTTPS, or scope exceptions via NSExceptionDomains.',
        file: file_label
      )
    end

    # 3. ATT usage description when tracking/ads configured
    has_tracking_plist = info.key?('SKAdNetworkItems') || info.key?('NSAdvertisingAttributionReportEndpoint')
    has_tracking_sdk = @detected_sdks.any? { |s| s[:tracking] }
    if (has_tracking_plist || has_tracking_sdk) && info['NSUserTrackingUsageDescription'].to_s.strip.empty?
      add_finding(
        id: 'IOS-ATT-MISSING-DESC',
        platform: 'ios',
        severity: 'warning',
        guideline: 'Apple 5.1.2 (App Tracking Transparency)',
        message: 'Ad/tracking configuration or tracking SDK detected without NSUserTrackingUsageDescription',
        fix: 'Add NSUserTrackingUsageDescription to Info.plist and request ATT permission before tracking.',
        file: file_label
      )
    end

    # 4. Export compliance key
    unless info.key?('ITSAppUsesNonExemptEncryption')
      add_finding(
        id: 'IOS-ENCRYPTION-EXEMPT',
        platform: 'ios',
        severity: 'info',
        guideline: 'App Store Connect Export Compliance',
        message: 'ITSAppUsesNonExemptEncryption is not set in Info.plist',
        fix: 'Set ITSAppUsesNonExemptEncryption to false (if only using standard HTTPS/Apple encryption) to avoid manual prompts on every build.',
        file: file_label
      )
    end

    # 5. Placeholder bundle ID / display name
    bundle_id = info['CFBundleIdentifier'].to_s
    if !bundle_id.include?('$(') && bundle_id.match?(/\Acom\.example\.|\.example\b/i)
      add_finding(
        id: 'IOS-PLACEHOLDER-ID',
        platform: 'ios',
        severity: 'blocker',
        guideline: 'Apple 2.1 (App Completeness)',
        message: "CFBundleIdentifier appears to be a placeholder ('#{bundle_id}')",
        fix: 'Replace CFBundleIdentifier with your real reverse-DNS bundle identifier.',
        file: file_label
      )
    end
  end

  def scan_android_project(dir)
    manifests = find_android_manifests(dir)
    manifests.each do |manifest_path|
      rel = relative_path(dir, manifest_path)
      content = File.binread(manifest_path).force_encoding('UTF-8').scrub
      check_android_manifest_xml(content, rel)
    end

    gradles = find_android_gradles(dir)
    target_sdk = nil
    app_id = nil
    gradle_file_for_sdk = nil
    gradle_file_for_id = nil

    gradles.each do |gradle_path|
      rel = relative_path(dir, gradle_path)
      content = File.binread(gradle_path).force_encoding('UTF-8').scrub

      if content =~ /\btargetSdk(?:Version)?\s*(?:=|\s)\s*(\d+)/
        val = Regexp.last_match(1).to_i
        target_sdk = val
        gradle_file_for_sdk = rel
      end

      if content =~ /\bapplicationId\s*(?:=|\s)\s*["']([^"']+)["']/
        app_id = Regexp.last_match(1)
        gradle_file_for_id = rel
      end
    end

    if target_sdk && target_sdk < @options[:min_target_sdk]
      add_finding(
        id: 'AND-TARGET-SDK',
        platform: 'android',
        severity: 'blocker',
        guideline: 'Google Play Target API Level Policy',
        message: "targetSdkVersion is #{target_sdk}, below required minimum #{@options[:min_target_sdk]}",
        fix: "Upgrade targetSdk to #{@options[:min_target_sdk]} or higher and test runtime behavior.",
        file: gradle_file_for_sdk
      )
    end

    if app_id && app_id.match?(/\Acom\.example\.|\.example\b/i)
      add_finding(
        id: 'AND-PACKAGE-PLACEHOLDER',
        platform: 'android',
        severity: 'blocker',
        guideline: 'Google Play App Package Policy',
        message: "applicationId appears to be a placeholder ('#{app_id}')",
        fix: 'Set a unique production applicationId before publishing to Google Play.',
        file: gradle_file_for_id
      )
    end
  end

  def check_android_manifest_xml(content, file_label)
    if content.match?(/android:debuggable\s*=\s*["']true["']/i)
      add_finding(
        id: 'AND-DEBUGGABLE',
        platform: 'android',
        severity: 'blocker',
        guideline: 'Google Play Release Signing & Security',
        message: 'android:debuggable="true" is set in AndroidManifest.xml',
        fix: 'Remove android:debuggable="true" so release builds are not debuggable.',
        file: file_label
      )
    end

    if content.match?(/android:usesCleartextTraffic\s*=\s*["']true["']/i)
      add_finding(
        id: 'AND-CLEARTEXT-TRAFFIC',
        platform: 'android',
        severity: 'warning',
        guideline: 'Google Play Network Security',
        message: 'android:usesCleartextTraffic="true" allows unencrypted HTTP traffic',
        fix: 'Disable usesCleartextTraffic or scope exceptions via network_security_config.xml.',
        file: file_label
      )
    end

    if content.match?(/android:allowBackup\s*=\s*["']true["']/i) &&
       !content.include?('android:dataExtractionRules') &&
       !content.include?('android:fullBackupContent')
      add_finding(
        id: 'AND-ALLOW-BACKUP',
        platform: 'android',
        severity: 'info',
        guideline: 'Android Data Security Best Practice',
        message: 'android:allowBackup="true" without dataExtractionRules or fullBackupContent',
        fix: 'Set android:allowBackup="false" or configure explicit backup exclusion rules for sensitive tokens.',
        file: file_label
      )
    end

    HIGH_RISK_ANDROID_PERMS.each do |perm, reason|
      next unless content.include?(perm)

      add_finding(
        id: 'AND-HIGH-RISK-PERMS',
        platform: 'android',
        severity: 'warning',
        guideline: 'Google Play Restricted Permissions',
        message: "High-risk permission declared: #{perm} (#{reason})",
        fix: "Remove #{perm} if unused, or prepare the required Play Console permission declaration and in-app prominent disclosure.",
        file: file_label
      )
    end
  end

  def scan_common_project_rules(dir, source_files, dep_text, source_corpus)
    # 1. Localhost / private IP endpoints in config files
    source_files.each do |path|
      ext = File.extname(path).downcase
      next unless CONFIG_EXTENSIONS.include?(ext)
      next if File.size(path) > MAX_SCAN_FILE_BYTES

      rel = relative_path(dir, path)
      next if rel.match?(/(?:example|sample|test|mock)/i)

      content = File.binread(path).force_encoding('UTF-8').scrub
      if (m = content.match(LOCAL_ENDPOINT_PATTERN))
        add_finding(
          id: 'COMMON-LOCAL-ENDPOINT',
          platform: 'common',
          severity: 'warning',
          guideline: 'Apple 2.1 / Google Play Functionality',
          message: "Local or private network endpoint detected ('#{m[0]}')",
          fix: 'Ensure production/store builds point to publicly reachable HTTPS endpoints.',
          file: rel
        )
      end

      SECRET_PATTERNS.each do |sp|
        next unless content.match?(sp[:pattern])

        add_finding(
          id: 'COMMON-HARDCODED-SECRET',
          platform: 'common',
          severity: 'blocker',
          guideline: 'App Store & Google Play Security',
          message: "Potential hardcoded secret detected (#{sp[:label]})",
          fix: 'Remove hardcoded credentials from app configs and load them securely from backend/CI secrets.',
          file: rel
        )
      end
    end

    # 2. External payment SDKs without official IAP
    combined = "#{dep_text}\n#{source_corpus}"
    check_external_payments(combined)

    # 3. Account creation without account deletion
    check_account_deletion(source_corpus)

    # 4. Third-party SDK disclosure reminder
    report_third_party_sdks
  end

  def check_external_payments(text)
    matched_providers = EXTERNAL_PAYMENT_PATTERNS.select { |_name, rx| text.match?(rx) }.keys
    return if matched_providers.empty?
    return if text.match?(OFFICIAL_IAP_PATTERN)

    add_finding(
      id: 'COMMON-EXTERNAL-PAYMENT',
      platform: 'common',
      severity: 'warning',
      guideline: 'Apple 3.1.1 (In-App Purchase) / Google Play Payments',
      message: "External payment integration detected (#{matched_providers.join(', ')}) without official IAP/Billing SDK",
      fix: 'Verify you only sell physical goods or real-world services; digital goods/subscriptions must use Apple IAP and Google Play Billing.'
    )
  end

  def check_account_deletion(text)
    return if text.empty?
    return unless text.match?(ACCOUNT_CREATION_PATTERN)
    return if text.match?(ACCOUNT_DELETION_PATTERN)

    add_finding(
      id: 'COMMON-ACCOUNT-DELETION',
      platform: 'common',
      severity: 'warning',
      guideline: 'Apple 5.1.1(v) / Google Play Account Deletion Policy',
      message: 'Account creation/sign-in flow detected, but no in-app account deletion keyword was found',
      fix: 'Apps supporting account creation must offer an accessible in-app account deletion flow (and web deletion URL for Google Play).'
    )
  end

  def detect_third_party_sdks(text)
    found = []
    THIRD_PARTY_SDKS.each do |sdk|
      found << sdk if text.match?(sdk[:pattern])
    end
    @detected_sdks = found
  end

  def report_third_party_sdks
    return if @detected_sdks.empty?

    names = @detected_sdks.map { |s| s[:name] }.join(', ')
    add_finding(
      id: 'COMMON-THIRD-PARTY-SDK',
      platform: 'common',
      severity: 'info',
      guideline: 'Apple Privacy Manifest / Google Play Data Safety',
      message: "Third-party analytics/tracking/ad SDKs detected: #{names}",
      fix: 'Verify each SDK is updated to a Privacy Manifest-compliant version (iOS) and declared accurately in App Privacy / Google Play Data Safety.'
    )
  end

  # ---------------- Package Scan (.ipa / .apk) ----------------

  def scan_ipa_package(ipa_path)
    Dir.mktmpdir('xship-compliance-ipa-') do |tmpdir|
      extract_zip!(ipa_path, tmpdir)
      app_dir = Dir.glob(File.join(tmpdir, 'Payload', '*.app')).first
      raise Error, "Invalid IPA: no Payload/*.app found in #{ipa_path}" unless app_dir

      info_path = File.join(app_dir, 'Info.plist')
      info = File.file?(info_path) ? (parse_plist_file(info_path) || {}) : {}

      # Scan frameworks & configs for SDKs/endpoints
      framework_names = Dir.glob(File.join(app_dir, 'Frameworks', '*.framework')).map { |p| File.basename(p, '.framework') }.join("\n")
      detect_third_party_sdks(framework_names)

      unless File.file?(File.join(app_dir, 'PrivacyInfo.xcprivacy'))
        add_finding(
          id: 'IOS-PRIVACY-MANIFEST',
          platform: 'ios',
          severity: @detected_sdks.empty? ? 'warning' : 'blocker',
          guideline: 'Apple 5.1.1 / Privacy Manifest',
          message: 'Missing PrivacyInfo.xcprivacy inside exported .app bundle',
          fix: 'Include PrivacyInfo.xcprivacy in your app target Copy Bundle Resources build phase.'
        )
      end

      check_ios_info_plist(info, 'Info.plist')

      # Provisioning profile & entitlements
      provision_path = File.join(app_dir, 'embedded.mobileprovision')
      if File.file?(provision_path)
        provision = parse_mobileprovision(provision_path)
        entitlements = provision['Entitlements'].is_a?(Hash) ? provision['Entitlements'] : {}
        if entitlements['get-task-allow'] == true
          add_finding(
            id: 'IOS-DEBUG-ENTITLEMENT',
            platform: 'ios',
            severity: 'blocker',
            guideline: 'App Store Distribution Signing',
            message: 'get-task-allow is true (debug signing; not eligible for App Store)',
            fix: 'Export with app-store distribution signing profile.'
          )
        end
        if provision['ExpirationDate']
          begin
            exp = Time.iso8601(provision['ExpirationDate'].to_s)
            days_left = ((exp - Time.now) / 86_400).ceil
            if days_left <= 0
              add_finding(
                id: 'IOS-PROFILE-EXPIRY',
                platform: 'ios',
                severity: 'blocker',
                guideline: 'App Store Signing Validity',
                message: "Provisioning profile is expired (#{provision['ExpirationDate']})",
                fix: 'Regenerate and refresh your provisioning profile before submission.'
              )
            elsif days_left <= 30
              add_finding(
                id: 'IOS-PROFILE-EXPIRY',
                platform: 'ios',
                severity: 'warning',
                guideline: 'App Store Signing Validity',
                message: "Provisioning profile expires in #{days_left} day(s) (#{provision['ExpirationDate']})",
                fix: 'Renew your provisioning profile soon to avoid build/release interruptions.'
              )
            end
          rescue StandardError
            # ignore unparseable date
          end
        end
      end

      report_third_party_sdks
      scan_extracted_configs_for_endpoints_and_secrets(app_dir)
    end
  end

  def scan_apk_package(apk_path)
    Dir.mktmpdir('xship-compliance-apk-') do |tmpdir|
      extract_zip!(apk_path, tmpdir)

      badging = run_aapt_badging(apk_path)
      if badging
        target_sdk = badging[/targetSdkVersion:'(\d+)'/, 1]&.to_i
        pkg_name = badging[/package: name='([^']+)'/, 1]
        if target_sdk && target_sdk < @options[:min_target_sdk]
          add_finding(
            id: 'AND-TARGET-SDK',
            platform: 'android',
            severity: 'blocker',
            guideline: 'Google Play Target API Level Policy',
            message: "APK targetSdkVersion is #{target_sdk}, below required minimum #{@options[:min_target_sdk]}",
            fix: "Upgrade targetSdk to #{@options[:min_target_sdk]} or higher."
          )
        end
        if pkg_name && pkg_name.match?(/\Acom\.example\.|\.example\b/i)
          add_finding(
            id: 'AND-PACKAGE-PLACEHOLDER',
            platform: 'android',
            severity: 'blocker',
            guideline: 'Google Play App Package Policy',
            message: "APK package name appears to be a placeholder ('#{pkg_name}')",
            fix: 'Use a production applicationId before uploading to Google Play.'
          )
        end
        HIGH_RISK_ANDROID_PERMS.each do |perm, reason|
          next unless badging.include?(perm)

          add_finding(
            id: 'AND-HIGH-RISK-PERMS',
            platform: 'android',
            severity: 'warning',
            guideline: 'Google Play Restricted Permissions',
            message: "High-risk permission declared in APK: #{perm} (#{reason})",
            fix: "Remove #{perm} if unused, or submit the required Google Play Console declaration."
          )
        end
        if badging.include?('application-debuggable')
          add_finding(
            id: 'AND-DEBUGGABLE',
            platform: 'android',
            severity: 'blocker',
            guideline: 'Google Play Release Signing & Security',
            message: 'APK is marked application-debuggable',
            fix: 'Build a release variant with debuggable disabled.'
          )
        end
      end

      manifest_path = File.join(tmpdir, 'AndroidManifest.xml')
      if File.file?(manifest_path)
        raw = File.binread(manifest_path).force_encoding('UTF-8').scrub
        check_android_manifest_xml(raw, 'AndroidManifest.xml')
      end

      scan_extracted_configs_for_endpoints_and_secrets(tmpdir)
    end
  end

  def scan_extracted_configs_for_endpoints_and_secrets(root)
    Dir.glob(File.join(root, '**', '*')).each do |path|
      next unless File.file?(path)
      next unless CONFIG_EXTENSIONS.include?(File.extname(path).downcase)
      next if File.size(path) > MAX_SCAN_FILE_BYTES

      content = File.binread(path).force_encoding('UTF-8').scrub
      rel = relative_path(root, path)
      if (m = content.match(LOCAL_ENDPOINT_PATTERN))
        add_finding(
          id: 'COMMON-LOCAL-ENDPOINT',
          platform: 'common',
          severity: 'warning',
          guideline: 'Apple 2.1 / Google Play Functionality',
          message: "Local or private network endpoint detected in bundle ('#{m[0]}')",
          fix: 'Replace local/private URLs with production HTTPS endpoints.',
          file: rel
        )
      end

      SECRET_PATTERNS.each do |sp|
        next unless content.match?(sp[:pattern])

        add_finding(
          id: 'COMMON-HARDCODED-SECRET',
          platform: 'common',
          severity: 'blocker',
          guideline: 'App Store & Google Play Security',
          message: "Potential hardcoded secret detected in bundle (#{sp[:label]})",
          fix: 'Remove hardcoded secrets from bundled resources.',
          file: rel
        )
      end
    end
  end

  # ---------------- Helpers ----------------

  def collect_project_files(dir)
    config_files = []
    other_files = []
    Dir.glob(File.join(dir, '**', '*')).sort.each do |path|
      next unless File.file?(path)

      rel = relative_path(dir, path)
      next if skipped_path?(rel)

      ext = File.extname(path).downcase
      next unless SOURCE_EXTENSIONS.include?(ext)

      if CONFIG_EXTENSIONS.include?(ext)
        config_files << path
      else
        other_files << path
      end
    end
    (config_files + other_files).first(MAX_SOURCE_FILES)
  end

  def read_dependency_manifests(dir)
    names = %w[Podfile Podfile.lock pubspec.yaml pubspec.lock Package.resolved package.json]
    chunks = []
    names.each do |n|
      Dir.glob(File.join(dir, '**', n)).each do |p|
        next if skipped_path?(relative_path(dir, p))
        next if File.size(p) > MAX_SCAN_FILE_BYTES

        chunks << File.binread(p).force_encoding('UTF-8').scrub
      end
    end
    find_android_gradles(dir).each do |g|
      next if File.size(g) > MAX_SCAN_FILE_BYTES

      chunks << File.binread(g).force_encoding('UTF-8').scrub
    end
    chunks.join("\n")
  end

  def build_source_corpus(files)
    chunks = []
    files.each do |path|
      next if File.size(path) > MAX_SCAN_FILE_BYTES

      chunks << File.binread(path).force_encoding('UTF-8').scrub
    end
    chunks.join("\n")
  end

  def skipped_path?(rel)
    rel.split(File::SEPARATOR).any? { |part| SKIP_DIRS.include?(part) }
  end

  def relative_path(base, path)
    path.sub(%r{\A#{Regexp.escape(base)}/?}, '')
  end

  def extract_zip!(zip_path, dest_dir)
    _stdout, stderr, status = Open3.capture3('unzip', '-qq', zip_path, '-d', dest_dir)
    raise Error, "Failed to unzip #{zip_path}: #{stderr.strip}" unless status.success?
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

  def run_aapt_badging(apk_path)
    tool = find_aapt_tool
    return nil unless tool

    stdout, _stderr, status = Open3.capture3(tool, 'dump', 'badging', apk_path)
    status.success? ? stdout : nil
  rescue Errno::ENOENT
    nil
  end

  def parse_mobileprovision(path)
    raw = File.binread(path)
    start_idx = raw.index('<?xml')
    end_idx = raw.index('</plist>')
    return {} unless start_idx && end_idx

    xml = raw[start_idx..(end_idx + '</plist>'.length - 1)]
    parse_xml_plist_string(xml) || {}
  rescue StandardError
    {}
  end

  def parse_plist_file(path)
    raw = File.binread(path)
    if raw.start_with?('bplist')
      stdout, _stderr, status = Open3.capture3('plutil', '-convert', 'json', '-o', '-', path)
      return JSON.parse(stdout) if status.success?
      return nil
    end

    parse_xml_plist_string(raw.force_encoding('UTF-8').scrub)
  rescue StandardError
    nil
  end

  def parse_xml_plist_string(xml)
    doc = REXML::Document.new(xml)
    plist = doc.root
    return nil unless plist && plist.name == 'plist'

    first_elem = plist.elements.first
    return nil unless first_elem

    parse_plist_node(first_elem)
  rescue StandardError
    nil
  end

  def parse_plist_node(node)
    case node.name
    when 'dict'
      hash = {}
      elems = node.elements.to_a
      i = 0
      while i < elems.length
        if elems[i].name == 'key' && elems[i + 1]
          hash[elems[i].text.to_s] = parse_plist_node(elems[i + 1])
          i += 2
        else
          i += 1
        end
      end
      hash
    when 'array'
      node.elements.map { |child| parse_plist_node(child) }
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

  def build_report
    blockers = @findings.select { |f| f[:severity] == 'blocker' }
    warnings = @findings.select { |f| f[:severity] == 'warning' }
    infos = @findings.select { |f| f[:severity] == 'info' }

    verdict = if !blockers.empty?
                'BLOCKED'
              elsif !warnings.empty?
                'WARN'
              else
                'CLEAR'
              end

    {
      target: @target,
      target_type: @target_type,
      platforms: @platforms_checked,
      verdict: verdict,
      summary: {
        blockers: blockers.length,
        warnings: warnings.length,
        info: infos.length
      },
      detected_sdks: @detected_sdks.map { |s| s[:name] },
      findings: @findings
    }
  end

  def print_report(report)
    puts ''
    puts '================ xship Store Compliance ================'
    puts "Target:     #{report[:target]} (#{report[:target_type]})"
    puts "Platforms:  #{report[:platforms].join(', ')}"
    puts "Verdict:    #{report[:verdict]} (blockers: #{report[:summary][:blockers]}, warnings: #{report[:summary][:warnings]}, info: #{report[:summary][:info]})"
    unless report[:detected_sdks].empty?
      puts "SDKs:       #{report[:detected_sdks].join(', ')}"
    end

    if report[:findings].empty?
      puts 'All automated compliance checks passed.'
    else
      %w[blocker warning info].each do |sev|
        group = report[:findings].select { |f| f[:severity] == sev }
        next if group.empty?

        label = sev.upcase
        puts ''
        puts "#{label} (#{group.length}):"
        group.each do |f|
          loc = f[:file] ? " @ #{f[:file]}" : ''
          puts "  [#{f[:id]}] (#{f[:guideline]})#{loc}"
          puts "    Issue: #{f[:message]}"
          puts "    Fix:   #{f[:fix]}"
        end
      end
    end
    puts '========================================================'
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    ComplianceChecker.new(ARGV).run
  rescue ComplianceChecker::Error => e
    warn "Error: #{e.message}"
    exit 1
  end
end
