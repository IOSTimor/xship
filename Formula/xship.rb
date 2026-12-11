class Xship < Formula
  desc "iOS & Flutter local IPA builder and App Store release CLI"
  homepage "https://github.com/IOSTimor/xship"
  url "https://raw.githubusercontent.com/IOSTimor/xship/v2.3.0/scripts/install.sh"
  version "2.3.0"
  sha256 "98839e032a81f157e2bce853c8ce2b0be9bd0842ad636c665c9ec63caa87144a"
  license "MIT"

  depends_on "bash"
  depends_on "fastlane"
  depends_on "ruby"

  resource "local-ipa-builder" do
    url "https://raw.githubusercontent.com/IOSTimor/xship/v2.3.0/scripts/build_local.rb"
    sha256 "105888355340bb3d8af769ddabfc21b08b95d3f3bea34d95f1bb5fce5d849ba4"
  end

  resource "flutter-ipa-builder" do
    url "https://raw.githubusercontent.com/IOSTimor/xship/v2.3.0/scripts/build_flutter.rb"
    sha256 "2a745c84c0a7c0c7b598ec6e57c25c286d72cc0607caeb8b5e2544cddcdb327b"
  end

  resource "ipa-inspector" do
    url "https://raw.githubusercontent.com/IOSTimor/xship/v2.3.0/scripts/inspect_ipa.rb"
    sha256 "b38164725958e7b53cc6823da22f61facc77938884356183bc78a7644d47c787"
  end

  resource "pgyer-uploader" do
    url "https://raw.githubusercontent.com/IOSTimor/xship/v2.3.0/scripts/upload_pgyer.rb"
    sha256 "6233eae8df60fc7cafd5d790431443e2fa7176ea611b950161ca85257ad10ad6"
  end

  resource "release-commands" do
    url "https://raw.githubusercontent.com/IOSTimor/xship/v2.3.0/scripts/release.rb"
    sha256 "3cc7fc32a81d1ea538c00b0b4dbdbf4ee72515515bae8d923a3c991842591057"
  end

  def install
    libexec.install "install.sh"
    resource("local-ipa-builder").stage do
      libexec.install "build_local.rb"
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

    resource("release-commands").stage do
      libexec.install "release.rb"
    end

    (bin/"xship").write <<~EOS
      #!#{Formula["bash"].opt_bin}/bash
      export PATH="#{Formula["ruby"].opt_bin}:$PATH"
      export REPO_OWNER="IOSTimor"
      export REPO_NAME="xship"
      export REPO_REF="v2.3.0"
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
    assert_match "Usage: xship flutter", shell_output("#{bin}/xship flutter --help")
    assert_match "Usage: xship inspect", shell_output("#{bin}/xship inspect --help")
    assert_match "Usage: xship pgyer", shell_output("#{bin}/xship pgyer --help")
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
