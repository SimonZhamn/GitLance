# GitLance

GitLance is a native, read-only Git browser for macOS. Open a local repository to read its code, explore its history, and compare revisions without changing the working tree.

- Browse the commit graph and inspect files from a selected commit.
- Compare commits or compare a commit with the working tree.
- Use Code Lifetime to see which files and lines have changed more frequently.
- Review code abstraction findings and export them as a JSON report.

The interface is available in English and Simplified Chinese. Repository analysis runs locally using the Git executable provided by Xcode or the Xcode Command Line Tools.

## Build from source

GitLance targets macOS 26.0 or later. The build has been verified on Apple silicon with Xcode 27.2.

Open `GitLance.xcodeproj` in Xcode and select the `GitLance` scheme. If Xcode asks for a signing team when running the app, select your own team in Signing & Capabilities.

To verify the build without signing, run this from the repository root:

```sh
xcodebuild -project GitLance.xcodeproj -scheme GitLance -configuration Debug \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath /private/tmp/GitLance-full-build CODE_SIGNING_ALLOWED=NO build
```

## License

GitLance is available under the [MIT License](LICENSE).
