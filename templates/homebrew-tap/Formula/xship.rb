class Xship < Formula
  desc "iOS & Flutter local IPA builder and App Store release CLI"
  homepage "https://github.com/IOSTimor/xship"
  url "https://raw.githubusercontent.com/IOSTimor/xship/v2.5.0/scripts/install.sh"
  version "2.5.0"
  sha256 "2261781aba67a695491d70617c944f807a45b7924510749b2233120e6f8c410e"
  license "MIT"

  depends_on "bash"
  depends_on "fastlane"
  depends_on "ruby"

  resource "local-ipa-builder" do
    url "https://raw.githubusercontent.com/IOSTimor/xship/v2.5.0/scripts/build_local.rb"
    sha256 "be5ed36e577c5eb67181de778ba3410c0458cfb2f3ff78a3eda6778e63371df2"
  end

  resource "android-gradle-builder" do
    url "https://raw.githubusercontent.com/IOSTimor/xship/v2.5.0/scripts/build_android.rb"
    sha256 "c1c41ab347e72876b7d8678e69f63458364a2ed116fd2e0ea355f623330da904"
  end

  resource "flutter-ipa-builder" do
    url "https://raw.githubusercontent.com/IOSTimor/xship/v2.5.0/scripts/build_flutter.rb"
    sha256 "e1eea62e945cd44057d428633afcdfb517724b8d805961aaaf475b623492a3f3"
  end

  resource "ipa-inspector" do
    url "https://raw.githubusercontent.com/IOSTimor/xship/v2.5.0/scripts/inspect_ipa.rb"
    sha256 "15e0ed8771692cda178e53f8bea2a46940a96a0acf34229ef00bcccffcc2edf0"
  end

  resource "pgyer-uploader" do
    url "https://raw.githubusercontent.com/IOSTimor/xship/v2.5.0/scripts/upload_pgyer.rb"
    sha256 "70069005691aed0cc06c365bdcd2d770bb8e55190aaf47ccabe6e268e3ac222c"
  end

  resource "xship-notifier" do
    url "https://raw.githubusercontent.com/IOSTimor/xship/v2.5.0/scripts/notify.rb"
    sha256 "caa69204af51bea4eccea54863aa8cff53be1fd4e09a798c387d5e2fa119fdf9"
  end

  resource "xship-doctor" do
    url "https://raw.githubusercontent.com/IOSTimor/xship/v2.5.0/scripts/doctor.rb"
    sha256 "d80e072ab0132f32045202e600213e35346057639b83c927c03b564abf60291f"
  end

  resource "xship-history" do
    url "https://raw.githubusercontent.com/IOSTimor/xship/v2.5.0/scripts/history.rb"
    sha256 "1f694793abbbf322c1c4ffea06a26558bf60c4d7b282cff6f0f45ed6d33e74ae"
  end

  resource "xship-changelog" do
    url "https://raw.githubusercontent.com/IOSTimor/xship/v2.5.0/scripts/changelog.rb"
    sha256 "f7b3cdf8a91e6abafc3ad4afff97991c38b5121375376845185eafd5049a50d1"
  end

  resource "xship-bump" do
    url "https://raw.githubusercontent.com/IOSTimor/xship/v2.5.0/scripts/bump.rb"
    sha256 "8e0c352b9aa8e08d5a3fc99fa2a3987472997e9df628bca2cd12f0916c4610e0"
  end

  resource "xship-ship" do
    url "https://raw.githubusercontent.com/IOSTimor/xship/v2.5.0/scripts/ship.rb"
    sha256 "069390ab0b2ab57c1380fac6c5234aab48c2d2ba4dbd103a0d71f47fe181ab8f"
  end

  resource "xship-init-ci" do
    url "https://raw.githubusercontent.com/IOSTimor/xship/v2.5.0/scripts/init_ci.rb"
    sha256 "e12cf9a3f1c991470fe87a205493fabe145dae4e811b82c986aa642b6bbc9337"
  end

  resource "release-commands" do
    url "https://raw.githubusercontent.com/IOSTimor/xship/v2.5.0/scripts/release.rb"
    sha256 "9341d0864bbf2da559f026f6bbc0661e6dbbb26b77fbe5fb7bbfa525056885b2"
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

    resource("xship-history").stage do
      libexec.install "history.rb"
    end

    resource("xship-changelog").stage do
      libexec.install "changelog.rb"
    end

    resource("xship-bump").stage do
      libexec.install "bump.rb"
    end

    resource("xship-ship").stage do
      libexec.install "ship.rb"
    end

    resource("xship-init-ci").stage do
      libexec.install "init_ci.rb"
    end

    resource("release-commands").stage do
      libexec.install "release.rb"
    end

    (bin/"xship").write <<~EOS
      #!#{Formula["bash"].opt_bin}/bash
      export PATH="#{Formula["ruby"].opt_bin}:$PATH"
      export REPO_OWNER="IOSTimor"
      export REPO_NAME="xship"
      export REPO_REF="v2.5.0"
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
    assert_match "Usage: xship history", shell_output("#{bin}/xship history --help")
    assert_match "Usage: xship ship", shell_output("#{bin}/xship ship --help")
    assert_match "Usage: xship bump", shell_output("#{bin}/xship bump --help")
    assert_match "Usage: xship init-ci", shell_output("#{bin}/xship init-ci --help")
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
