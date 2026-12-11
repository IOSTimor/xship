class Xship < Formula
  desc "iOS & Flutter local IPA builder and App Store release CLI"
  homepage "https://github.com/IOSTimor/xship"
  url "https://raw.githubusercontent.com/IOSTimor/xship/v2.4.0/scripts/install.sh"
  version "2.4.0"
  sha256 "0804718d9147f9d8aab75526c5eb5a28b1b52ed5b5e4105c4990db62f36e4d7e"
  license "MIT"

  depends_on "bash"
  depends_on "fastlane"
  depends_on "ruby"

  resource "local-ipa-builder" do
    url "https://raw.githubusercontent.com/IOSTimor/xship/v2.4.0/scripts/build_local.rb"
    sha256 "8039bc978df2ca83feb769d2bf641f71cbdddc28cf9416bb1777ec04c543cea8"
  end

  resource "android-gradle-builder" do
    url "https://raw.githubusercontent.com/IOSTimor/xship/v2.4.0/scripts/build_android.rb"
    sha256 "20c371760cca365b6ac4b6e1db2bf24ffcaea668d9f014976b645fb39cb24a83"
  end

  resource "flutter-ipa-builder" do
    url "https://raw.githubusercontent.com/IOSTimor/xship/v2.4.0/scripts/build_flutter.rb"
    sha256 "3e210b15ad738a13f690d7d1c8ffa28918d7abd498bfc9557a31c1e6c997b643"
  end

  resource "ipa-inspector" do
    url "https://raw.githubusercontent.com/IOSTimor/xship/v2.4.0/scripts/inspect_ipa.rb"
    sha256 "7d0366b9b0eb4d6e61e857ed4c82df682832698552b2a90b0b6badba0af30b1d"
  end

  resource "pgyer-uploader" do
    url "https://raw.githubusercontent.com/IOSTimor/xship/v2.4.0/scripts/upload_pgyer.rb"
    sha256 "070e8edab63ff45693df798d3618455270d8260f7965b27c75d2a2db86f5def9"
  end

  resource "xship-notifier" do
    url "https://raw.githubusercontent.com/IOSTimor/xship/v2.4.0/scripts/notify.rb"
    sha256 "45158103aa93b9320042b2ad63e6627d9605f1ccaf6db7954c3447fe8999de63"
  end

  resource "xship-doctor" do
    url "https://raw.githubusercontent.com/IOSTimor/xship/v2.4.0/scripts/doctor.rb"
    sha256 "d80e072ab0132f32045202e600213e35346057639b83c927c03b564abf60291f"
  end

  resource "release-commands" do
    url "https://raw.githubusercontent.com/IOSTimor/xship/v2.4.0/scripts/release.rb"
    sha256 "3cc7fc32a81d1ea538c00b0b4dbdbf4ee72515515bae8d923a3c991842591057"
  end

  def install
    libexec.install "install.sh"
    resource("local-ipa-builder").stage do
      libexec.install "build_local.rb"
    end

    resource("android-gradle-builder").stage do
      libexec.install "build_android.rb"
    end

    resource("flutter-ipa-builder").stage do
      libexec.install "build_flutter.rb"
    end

    resource("ipa-inspector").stage do
      libexec.install "inspect_ipa.rb"
    end

    resource("pgyer-uploader").stage do
      libexec.install "upload_pgyer.rb"
    end

    resource("xship-notifier").stage do
      libexec.install "notify.rb"
    end

    resource("xship-doctor").stage do
      libexec.install "doctor.rb"
    end

    resource("release-commands").stage do
      libexec.install "release.rb"
    end

    (bin/"xship").write <<~EOS
      #!#{Formula["bash"].opt_bin}/bash
      export PATH="#{Formula["ruby"].opt_bin}:$PATH"
      export REPO_OWNER="IOSTimor"
      export REPO_NAME="xship"
      export REPO_REF="v2.4.0"
      export ARCHIVE_URL="https://codeload.github.com/${REPO_OWNER}/${REPO_NAME}/tar.gz/refs/tags/${REPO_REF}"
      export SCRIPT_NAME_OVERRIDE="$(basename "$0")"
      exec "#{Formula["bash"].opt_bin}/bash" "#{libexec}/install.sh" "$@"
    EOS
  end

  test do
    output = shell_output("#{bin}/xship 2>&1", 1)
    assert_match "Usage:", output
    assert_match "Usage: xship", shell_output("#{bin}/xship --help")
    assert_match "xship v", shell_output("#{bin}/xship --version")
    assert_match "Usage: xship build", shell_output("#{bin}/xship build --help")
    assert_match "Usage: xship android", shell_output("#{bin}/xship android --help")
    assert_match "Usage: xship flutter", shell_output("#{bin}/xship flutter --help")
    assert_match "Usage: xship inspect", shell_output("#{bin}/xship inspect --help")
    assert_match "Usage: xship pgyer", shell_output("#{bin}/xship pgyer --help")
    assert_match "Usage: xship doctor", shell_output("#{bin}/xship doctor --help")
    %w[testflight metadata submit].each do |command|
      assert_match "#{command} [PROJECT_DIRECTORY]", shell_output("#{bin}/xship #{command} --help")
    end
    guide_url = "https://github.com/IOSTimor/xship/blob/main/docs/user_guide.md"
    assert_equal guide_url, shell_output("#{bin}/xship docs --url").strip
    assert_match "docs", shell_output("#{bin}/xship docs --help")

    (testpath/"DemoApp/DemoApp.xcodeproj").mkpath
    system bin/"xship", "init", testpath/"DemoApp"
    assert_predicate testpath/"DemoApp/fastlane/Fastfile", :exist?
    system bin/"xship", "testflight", testpath/"DemoApp", "--dry-run"
    system bin/"xship", "metadata", testpath/"DemoApp", "--dry-run"
    system bin/"xship", "submit", testpath/"DemoApp", "--version", "1.0.0", "--build-number", "1", "--dry-run"

    mock_bin = testpath/"mock-bin"
    mock_bin.mkpath
    (mock_bin/"xcodebuild").write <<~RUBY
      #!#{Formula["ruby"].opt_bin}/ruby
      require "json"
      if ARGV.include?("-list")
        puts JSON.generate(project: { schemes: ["ActualApp"] })
      else
        puts JSON.generate([{ buildSettings: {
          "PRODUCT_TYPE" => "com.apple.product-type.application",
          "SUPPORTED_PLATFORMS" => "iphoneos iphonesimulator",
          "CODE_SIGN_STYLE" => "Automatic",
          "DEVELOPMENT_TEAM" => "TESTTEAM01"
        } }])
      end
    RUBY
    (mock_bin/"fastlane").write <<~RUBY
      #!#{Formula["ruby"].opt_bin}/ruby
      require "fileutils"
      abort "Unexpected action" unless ARGV.shift(2) == ["run", "build_app"]
      options = ARGV.to_h { |argument| argument.split(":", 2) }
      export = File.read(options.fetch("export_options"))
      abort "Must export locally" unless export.include?("<key>destination</key><string>export</string>")
      output = File.join(options.fetch("output_directory"), options.fetch("output_name"))
      FileUtils.mkdir_p(File.dirname(output))
      File.write(output, "test IPA")
    RUBY
    (mock_bin/"flutter").write <<~RUBY
      #!#{Formula["ruby"].opt_bin}/ruby
      require "fileutils"
      if ARGV[0..1] == ["build", "ipa"]
        ipa = File.join(Dir.pwd, "build", "ios", "ipa", "FlutterDemo.ipa")
        FileUtils.mkdir_p(File.dirname(ipa))
        File.write(ipa, "flutter IPA")
      end
    RUBY
    (mock_bin/"open").write <<~SH
      #!/bin/sh
      printf '%s' "$1" > "#{testpath}/opened-docs-url"
    SH
    chmod 0755, mock_bin/"xcodebuild"
    chmod 0755, mock_bin/"fastlane"
    chmod 0755, mock_bin/"flutter"
    chmod 0755, mock_bin/"open"
    ENV.prepend_path "PATH", mock_bin

    system bin/"xship", "docs"
    assert_equal guide_url, (testpath/"opened-docs-url").read

    output_dir = testpath/"DemoApp/build/xship"
    system bin/"xship", "build", testpath/"DemoApp", "--non-interactive", "--output-dir", output_dir
    assert_equal 1, output_dir.glob("ActualApp-*.ipa").length

    flutter_app = testpath/"FlutterDemo"
    (flutter_app/"ios").mkpath
    (flutter_app/"pubspec.yaml").write("name: flutter_demo\n")
    flutter_out = flutter_app/"dist"
    system bin/"xship", "flutter", flutter_app, "--export-method", "app-store", "--output-dir", flutter_out
    assert_predicate flutter_out/"FlutterDemo.ipa", :exist?
  end
end
