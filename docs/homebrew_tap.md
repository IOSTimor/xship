# Homebrew Tap Publishing Notes

This repository already supports direct formula installation:

```bash
brew install --formula https://raw.githubusercontent.com/IOSTimor/xship/main/Formula/xship.rb
```

For a shorter and clearer Homebrew experience, publish a dedicated tap repository named `homebrew-xship`.

The recommended user-facing flow then becomes:

```bash
brew install IOSTimor/xship/xship
```

That corresponds to this tap repository:

- repository name: `homebrew-xship`
- formula path: `Formula/xship.rb`

## Suggested flow

1. Create or rename the tap repository to `IOSTimor/homebrew-xship`
2. Generate the tap scaffold locally:

```bash
bash scripts/prepare_homebrew_tap_repo.sh /path/to/homebrew-xship IOSTimor homebrew-xship
```

3. Commit the generated files into the tap repository
4. Update the formula `version` and `sha256` whenever `scripts/install.sh` changes
5. Test the tap locally

```bash
brew install IOSTimor/xship/xship
xship
```

## Versioning Note

The formula installs the CLI wrapper script from this repository. If the installer script changes, update:

- `version`
- `sha256`

before publishing the next tap release.

Use the helper script in this repository:

```bash
bash scripts/update_homebrew_formula.sh 1.4.1
```

That command updates the URL, version, wrapper reference and SHA-256 in both formula copies. Publish the matching tag with those exact installer bytes before distributing the formula. It updates:

- [`Formula/xship.rb`](../Formula/xship.rb)

based on the current hash of:

- [`scripts/install.sh`](../scripts/install.sh)

To generate the tap repository skeleton itself, use:

```bash
bash scripts/prepare_homebrew_tap_repo.sh /path/to/homebrew-xship IOSTimor homebrew-xship
```

The v1.4.1 formula pins `install.sh`, `build_local.rb` and `release.rb` by tag and checksum. It installs the builder beside the launcher, so `xship build` executes locally. Ruby and fastlane are explicit dependencies. The helper updates all checksums and URLs; publish the matching source tag before publishing the tap. It does not create or push tags.

Starting with v1.3.1, `xship` is installed as a symlink to the same launcher. The package name remains `xship`, and both commands remain supported.
