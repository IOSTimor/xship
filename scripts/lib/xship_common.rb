#!/usr/bin/env ruby
# frozen_string_literal: true

require 'json'
require 'open3'
require 'socket'
require 'timeout'

# Shared core utilities for xship scripts (zero external gem dependencies).
module XshipCommon
  module Dotenv
    module_function

    def present?(value)
      !value.nil? && !value.to_s.strip.empty?
    end

    def candidate_env_files(project_dir: nil, package_path: nil)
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

    def read_value(path, key)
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

    def lookup(key, project_dir: nil, package_path: nil)
      return ENV[key].strip if present?(ENV[key])

      candidate_env_files(project_dir: project_dir, package_path: package_path).each do |env_file|
        next unless File.file?(env_file)

        val = read_value(env_file, key)
        return val if present?(val)
      end
      nil
    end
  end

  module Xcode
    module_function

    def installed_apps
      apps_dir = ENV.fetch('XSHIP_XCODE_APPS_DIR', '/Applications')
      Dir.glob(File.join(apps_dir, 'Xcode*.app'))
         .select { |app| File.directory?(File.join(app, 'Contents', 'Developer')) }
         .sort
    end

    def short_version(app_path)
      plist = File.join(app_path, 'Contents', 'Info.plist')
      return nil unless File.file?(plist)

      stdout, status = Open3.capture2('/usr/libexec/PlistBuddy', '-c', 'Print :CFBundleShortVersionString', plist)
      return nil unless status.success?

      ver = stdout.strip
      ver.empty? ? nil : ver
    rescue StandardError
      nil
    end

    def active_developer_dir
      stdout, status = Open3.capture2('xcode-select', '-p')
      status.success? ? stdout.strip : nil
    rescue StandardError
      nil
    end

    def resolve_developer_dir(selector, error_class:)
      raise error_class, 'Empty value for --xcode' if selector.to_s.strip.empty?

      if selector.include?(File::SEPARATOR) || selector.end_with?('.app')
        expanded = File.expand_path(selector)
        candidate = File.directory?(File.join(expanded, 'Contents', 'Developer')) ? File.join(expanded, 'Contents', 'Developer') : expanded
        raise error_class, "Xcode developer directory not found: #{selector}" unless File.directory?(candidate) && File.basename(candidate) == 'Developer'

        return candidate
      end

      apps_dir = ENV.fetch('XSHIP_XCODE_APPS_DIR', '/Applications')
      apps = installed_apps
      token = selector.strip.downcase
      exact = apps.select do |app|
        base = File.basename(app, '.app').downcase
        base == token || %W[xcode-#{token} xcode_#{token} xcode\ #{token} xcode#{token}].include?(base)
      end
      matches = exact.empty? ? apps.select { |app| File.basename(app, '.app').downcase.match?(/\Axcode[-_ ]?#{Regexp.escape(token)}(?:\.|\z)/) } : exact
      if matches.empty?
        available = apps.empty? ? 'none' : apps.map { |app| File.basename(app) }.join(', ')
        raise error_class, "No Xcode matching '#{selector}' found in #{apps_dir} (available: #{available})"
      end
      if matches.length > 1
        raise error_class, "Multiple Xcode versions match '#{selector}': #{matches.map { |app| File.basename(app) }.join(', ')}. Specify a more exact version."
      end

      File.join(matches.first, 'Contents', 'Developer')
    end

    def resolve_or_prompt(explicit_selector:, interactive:, error_class:)
      return resolve_developer_dir(explicit_selector, error_class: error_class) if explicit_selector
      return nil if ENV['DEVELOPER_DIR'] && !ENV['DEVELOPER_DIR'].strip.empty?

      apps = installed_apps
      return nil if apps.length <= 1
      return nil unless interactive && !ENV['CI']

      interactive_io = ($stdin.tty? && $stdout.tty?) || ENV['XSHIP_FORCE_XCODE_PROMPT'] == '1'
      return nil unless interactive_io

      current = active_developer_dir
      default_index = apps.index { |app| File.join(app, 'Contents', 'Developer') == current } || 0

      lines = apps.each_with_index.map do |app, index|
        version = short_version(app)
        label = version ? "#{File.basename(app)} (#{version})" : File.basename(app)
        tag = (index == default_index) ? ' [default]' : ''
        "  #{index + 1}. #{label}#{tag}"
      end

      $stdout.puts "Multiple Xcode versions found:\n#{lines.join("\n")}"
      loop do
        $stdout.print "Select Xcode [1-#{apps.length}, Enter for #{default_index + 1}]: "
        $stdout.flush
        input = $stdin.gets
        return File.join(apps[default_index], 'Contents', 'Developer') if input.nil? || input.strip.empty?

        index = Integer(input.strip, 10) rescue nil
        return File.join(apps[index - 1], 'Contents', 'Developer') if index && index.between?(1, apps.length)

        $stdout.puts "Enter a number from 1 to #{apps.length}, or press Enter for default."
      end
    end
  end

  module Timing
    module_function

    def now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def format_duration(seconds)
      secs = [seconds.to_f, 0.0].max
      return format('%.1fs', secs) if secs < 59.95

      total = secs.round
      mins = total / 60
      rem = total % 60
      "#{mins}m #{rem}s"
    end
  end

  module Retry
    module_function

    TRANSIENT_ERRORS = [
      SocketError,
      SystemCallError,
      Timeout::Error,
      EOFError
    ].freeze

    def with_retry(attempts: 3, base_delay: 1.0, label: nil)
      tries = 0
      begin
        tries += 1
        yield tries
      rescue StandardError => e
        ssl_error = defined?(OpenSSL::SSL::SSLError) && e.is_a?(OpenSSL::SSL::SSLError)
        transient = ssl_error || TRANSIENT_ERRORS.any? { |klass| e.is_a?(klass) }
        raise unless transient && tries < attempts

        delay = base_delay * tries
        warn "Warning: #{label || 'Network request'} failed (#{e.message}); retrying (#{tries}/#{attempts - 1})..."
        sleep(delay)
        retry
      end
    end
  end

  module Artifacts
    module_function

    def write_result_json(path, items, diagnostics: nil)
      return unless path && !path.to_s.strip.empty?

      payload = { artifacts: items }
      payload[:diagnostics] = diagnostics if diagnostics && !diagnostics.empty?
      File.write(File.expand_path(path), JSON.pretty_generate(payload), encoding: 'UTF-8')
    end

    def write_diagnostics_if_missing(path, diagnostics)
      return unless path && !path.to_s.strip.empty?
      return if File.file?(File.expand_path(path))
      return if diagnostics.nil? || diagnostics.empty?

      write_result_json(path, [], diagnostics: diagnostics)
    end
  end

  module BuildDiagnostics
    class Collector
      def initialize
        @items = []
        @seen = {}
        @spm_plugins = []
        @collecting_spm = false
      end

      def run_and_stream(env, *command, chdir:, platform:)
        if ENV['XSHIP_RAW_TTY'] == '1'
          ok = system(env, *command, chdir: chdir)
          code = $? ? $?.exitstatus : (ok ? 0 : 1)
          return [ok == true, code]
        end

        status = nil
        Open3.popen2e(env, *command, chdir: chdir) do |stdin, stdout_err, wait_thr|
          stdin.close
          buffer = +''
          begin
            loop do
              chunk = stdout_err.readpartial(4096)
              $stdout.write(chunk)
              $stdout.flush
              buffer << chunk.encode('UTF-8', invalid: :replace, undef: :replace, replace: '')
              while (idx = buffer.index(/[\r\n]/))
                line = buffer.slice!(0..idx)
                safe_feed(line, platform: platform)
              end
            end
          rescue EOFError
            safe_feed(buffer, platform: platform) unless buffer.empty?
          rescue Interrupt
            begin
              Process.kill('INT', wait_thr.pid)
              wait_thr.join(2)
            rescue Errno::ESRCH, Errno::EPERM
              nil
            end
            raise
          end
          status = wait_thr.value
        end
        code = status ? status.exitstatus : 1
        [status&.success? == true, code]
      end

      def feed_text(text, platform:)
        text.to_s.each_line { |line| safe_feed(line, platform: platform) }
      end

      def items
        result = @items.dup
        unless @spm_plugins.empty?
          plugins = @spm_plugins.uniq
          preview = plugins.length > 6 ? "#{plugins.first(6).join(', ')} 等 #{plugins.length} 个" : plugins.join(', ')
          result << {
            'platform' => 'ios',
            'code' => 'flutter_spm',
            'title' => "#{plugins.length} 个 Flutter 插件暂不支持 Swift Package Manager: #{preview}",
            'hint' => '建议后续升级相关插件或关注其 SPM 适配进展'
          }
        end
        result
      end

      def merge_external(list)
        Array(list).each do |entry|
          next unless entry.is_a?(Hash)

          key = "#{entry['platform']}:#{entry['code']}:#{entry['title']}"
          next if @seen[key]

          @seen[key] = true
          @items << entry
        end
      end

      def render_summary(io = $stdout)
        return if ENV['XSHIP_SUPPRESS_DIAGNOSTICS_SUMMARY'] == '1'

        all = items
        return if all.empty?

        io.puts ''
        io.puts "================ 待整改项汇总 (#{all.length}) ================"
        %w[ios android].each do |plat|
          group = all.select { |i| i['platform'] == plat }
          next if group.empty?

          label = plat == 'ios' ? 'iOS' : 'Android'
          io.puts "[#{label}]"
          group.each_with_index do |item, idx|
            io.puts "  #{idx + 1}. #{item['title']}"
            io.puts "     -> #{item['hint']}" if item['hint'] && !item['hint'].empty?
          end
        end
        io.puts '=================================================='
      end

      private

      def safe_feed(raw_line, platform:)
        line = raw_line.to_s.encode('UTF-8', invalid: :replace, undef: :replace, replace: '').strip
        return if line.empty?

        if @collecting_spm
          if line =~ /\A-\s+([a-zA-Z0-9_.-]+)\z/
            @spm_plugins << Regexp.last_match(1)
            return
          else
            @collecting_spm = false
          end
        end

        if line.include?('The following plugins do not support Swift Package Manager for ios')
          @collecting_spm = true
          return
        end

        # iOS rules
        if line.match?(/UIScene lifecycle support will soon be required/i)
          url = line[%r{https?://\S+}]
          add_item('ios', 'ios_uiscene', '缺少 UIScene 生命周期支持（后续 iOS 版本将强制要求）', url ? "参考迁移指南: #{url}" : '请迁移至 UIScene 生命周期')
        elsif line =~ /Run script build phase ['"]([^'"]+)['"] will be run during every build because it does not specify any outputs.*?\(in target ['"]([^'"]+)['"]/i
          phase_name = Regexp.last_match(1)
          target_name = Regexp.last_match(2)
          add_item('ios', "xcode_run_script:#{target_name}:#{phase_name}", "Xcode Run Script '#{phase_name}' (target '#{target_name}') 未声明 outputs，每次构建都会重复执行", '在 Build Phases 中补充 Output Files 或取消勾选 Based on dependency analysis')
        elsif line =~ /The iOS deployment target ['"]?IPHONEOS_DEPLOYMENT_TARGET['"]? is set to ([0-9.]+), but the range of supported deployment target versions is ([0-9.]+) to ([0-9.]+)/i
          cur = Regexp.last_match(1)
          min = Regexp.last_match(2)
          add_item('ios', "ios_deploy_target:#{cur}", "iOS Deployment Target (#{cur}) 低于当前 Xcode 支持范围 (#{min}+)", "建议将 Pod/Target 最低版本升级至 #{min} 及以上")
        elsif line.match?(/bitcode is no longer supported/i)
          add_item('ios', 'ios_bitcode', '项目或三方库仍包含已废弃的 Bitcode 配置', '请在 Build Settings 中关闭 ENABLE_BITCODE 或升级相关 SDK')
        end

        # Android rules
        if line =~ /Your project's Gradle version \(([^)]+)\) is lower than Flutter's minimum supported version of (\d+(?:\.\d+)+)/i
          cur = Regexp.last_match(1)
          min = Regexp.last_match(2)
          add_item('android', "android_gradle_min:#{cur}:#{min}", "项目 Gradle 版本 (#{cur}) 低于 Flutter 最低要求 (#{min})", "升级 android/gradle/wrapper/gradle-wrapper.properties 至 #{min}+，或临时加 --flutter-arg --android-skip-build-dependency-validation")
        elsif line.match?(/Starting AGP 9\+, only the new DSL interface will be read/i)
          add_item('android', 'android_agp9_dsl', 'AGP 9+ 仅支持新 DSL 接口，当前 build.gradle 存在兼容风险', '升级 Flutter/Gradle 插件或按官方提示配置 android.newDsl')
        elsif line.match?(/Deprecated Gradle features were used in this build/i)
          add_item('android', 'android_gradle_deprecated', '构建使用了已废弃的 Gradle 特性（未来大版本将不兼容）', '可运行 ./gradlew --warning-mode all 查看具体废弃项')
        elsif line =~ /source value (\d+) is obsolete and will be removed in a future release/i
          ver = Regexp.last_match(1)
          add_item('android', "android_java_obsolete:#{ver}", "Android/Java 编译源版本 (Java #{ver}) 已过时", '建议将 compileOptions / jvmTarget 升级至 Java 17')
        elsif line.match?(/16\s*KB page size/i)
          add_item('android', 'android_16kb_page', '检测到 Android 16 KB 页面大小兼容性提示', '请检查 NDK 与原生 .so 依赖是否已适配 16 KB page size（Google Play 要求）')
        end
      rescue StandardError
        nil
      end

      def add_item(platform, code, title, hint = nil)
        key = "#{platform}:#{code}"
        return if @seen[key]

        @seen[key] = true
        @items << { 'platform' => platform, 'code' => code, 'title' => title, 'hint' => hint }
      end
    end
  end

  module HistoryBridge
    module_function

    def record_local(scripts_dir:, project:, platform:, package_path:, symbols_path: nil, app_name: nil, version: nil, build_version: nil)
      history_path = File.join(scripts_dir, 'history.rb')
      return unless File.file?(history_path)

      require history_path
      git_ctx = nil
      changelog_path = File.join(scripts_dir, 'changelog.rb')
      if File.file?(changelog_path)
        require changelog_path
        git_ctx = XshipChangelog.git_context(project)
      end

      XshipHistory.record(
        project: project,
        platform: platform,
        package_path: package_path,
        symbols_path: symbols_path,
        size_mb: (File.size(package_path).to_f / (1024 * 1024)).round(2),
        app_name: app_name || File.basename(package_path, File.extname(package_path)),
        version: version,
        build_version: build_version,
        branch: git_ctx ? git_ctx[:branch] : nil,
        commit: git_ctx ? git_ctx[:commit] : nil
      )
    rescue StandardError
      nil
    end
  end

  module PostBuildPrompt
    module_function

    def run(scripts_dir:, project_dir:, artifacts:, interactive:, already_uploaded: false, allow_pgyer: true, uploadable_artifacts: nil)
      return if already_uploaded || !interactive || ENV['CI'] || ENV['XSHIP_NO_POST_BUILD_PROMPT'] == '1'

      interactive_io = ($stdin.tty? && $stdout.tty?) || ENV['XSHIP_FORCE_POST_BUILD_PROMPT'] == '1'
      return unless interactive_io

      files = Array(artifacts).compact.select { |p| File.file?(p.to_s) }
      return if files.empty?

      candidate_uploads = uploadable_artifacts ? Array(uploadable_artifacts).compact : files
      uploadable = allow_pgyer ? candidate_uploads.select { |p| File.file?(p.to_s) && %w[.ipa .apk].include?(File.extname(p).downcase) } : []
      is_mac = RUBY_PLATFORM.include?('darwin')

      actions = []
      actions << [:pgyer, 'Upload to Pgyer'] unless uploadable.empty?
      actions << [:reveal, 'Reveal in Finder'] if is_mac
      return if actions.empty?

      actions << [:done, 'Done [default]']
      default_num = actions.length

      $stdout.puts "\nNext step:"
      actions.each_with_index do |(_, label), idx|
        $stdout.puts "  #{idx + 1}. #{label}"
      end

      choice = loop do
        $stdout.print "Select [1-#{actions.length}, Enter for #{default_num}]: "
        $stdout.flush
        input = $stdin.gets
        break :done if input.nil? || input.strip.empty?

        index = Integer(input.strip, 10) rescue nil
        break actions[index - 1][0] if index && index.between?(1, actions.length)

        $stdout.puts "Enter a number from 1 to #{actions.length}, or press Enter to exit."
      end

      case choice
      when :reveal
        system('open', '-R', files.first)
      when :pgyer
        run_interactive_pgyer_upload(scripts_dir: scripts_dir, project_dir: project_dir, files: uploadable)
      end
    end

    def run_interactive_pgyer_upload(scripts_dir:, project_dir:, files:)
      uploader_path = File.join(scripts_dir, 'upload_pgyer.rb')
      unless File.file?(uploader_path)
        warn 'Error: upload_pgyer.rb not found.'
        return
      end

      require uploader_path
      validated = PgyerUploader.validate_options!(
        project_dir: project_dir,
        ipa_path: files.first,
        interactive: true
      )

      $stdout.print 'Update description (Enter for none, or "auto" for git log): '
      $stdout.flush
      raw_desc = $stdin.gets&.strip
      raw_desc = nil if raw_desc.nil? || raw_desc.empty?
      resolved_desc =
        if PgyerUploader.present?(raw_desc)
          PgyerUploader.resolve_description(
            raw_desc,
            project_dir: project_dir,
            platform: files.length > 1 ? nil : PgyerUploader.detect_build_type(files.first),
            interactive: true
          )
        end

      notify_targets, feishu_secret = PgyerUploader.resolve_notification_options(
        notify_enabled: true,
        project_dir: project_dir,
        package_path: files.first,
        interactive: true
      )

      results = []
      files.each do |pkg|
        args = [pkg, '--project-dir', project_dir, '--api-key', validated[:api_key], '--no-notify']
        args += ['--desc', resolved_desc] if PgyerUploader.present?(resolved_desc)
        uploader = PgyerUploader.new(args)
        results << uploader.last_result if uploader.last_result
      end

      return if notify_targets.empty? || results.empty?

      notifier_path = File.join(scripts_dir, 'notify.rb')
      return unless File.file?(notifier_path)

      require notifier_path
      XshipNotifier.send_combined(targets: notify_targets, items: results, feishu_secret: feishu_secret)
    rescue PgyerUploader::Error => e
      warn "Error: #{e.message}"
    end
  end
end
