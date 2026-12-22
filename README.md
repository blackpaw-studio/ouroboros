# Ouroboros

An iOS app that edits itself, on the device.

Wrap your app's root view in `Ouroboros { … }`. A floating button opens a chat with a coding agent. The agent rewrites your app's Swift files, the iPhone compiles them with a Swift compiler built into the app, signs the result and loads it into the running app. The new screen replaces the old one, with no Mac and no relaunch. The edits can be shared as a diff or opened as a pull request.

## Sideload only

Ouroboros loads code that was compiled and signed on the phone. The App Store does not allow that, so apps that use it are for sideloading: [SideStore](https://sidestore.io), [AltStore Classic](https://altstore.io), Xcode, or your own signing. Do not submit an app that contains it for App Store review.

On an iPhone, each edit is signed with the certificate of the team that installed the app. You import that certificate into the app once, from SideStore or AltStore, or from a `.p12` file. The simulator signs edits on its own.

## Requirements

- A Mac with **Xcode 27.2**, selected with `xcode-select` or `DEVELOPER_DIR`. The compiler in the release is the matching Swift 6.4.2, and the macro plugins and compiler runtime come from your Xcode.
- iOS 17 or later. The simulator build is arm64 only.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) for the Demo and the IPA script.
- An API key for a model provider: Anthropic, OpenAI, DeepSeek, OpenRouter, or your own server. You enter it in the app, and it stays in the Keychain.

## Set up

```sh
git clone https://github.com/blackpaw-studio/ouroboros.git
cd ouroboros
Scripts/setup.sh
```

`setup.sh` prepares what the release cannot ship, under `work/dist/`:

- `resource-dir/`: Clang's builtin headers (downloaded from the release) and `libclang_rt` from your Xcode;
- `macro-plugins/`: your Xcode's macro plugins, retagged for iOS and the simulator. They are Apple's, so do not redistribute them;
- `slice/`: a small slice of your Xcode's simulator SDK.

It takes about 20–30 minutes; it builds the simulator SDK slice. Swift Package Manager downloads the compiler (`ToolchainKit.xcframework`) and OpenSSL from the release when it resolves the package.

## Run the Demo

```sh
cd Demo
xcodegen generate
open OuroborosDemo.xcodeproj
```

For a sideload-ready device IPA, run `Scripts/build-ipa.sh v0.1+1` from the repository root.

`Scripts/sim-demo-e2e.sh` drives the Demo on a new simulator with a scripted agent (no network, no key). Its header shows the build command it expects.

## Add Ouroboros to your app

Depend on the `Ouroboros` product from a local checkout, which is also where `setup.sh` puts its files.

```swift
import Ouroboros
import SwiftUI

@main
struct MyApp: App {
    var body: some Scene {
        WindowGroup {
            Ouroboros(urlScheme: "myapp") { ContentView() }
        }
    }
}
```

Then give the app these, as [`Demo/project.yml`](Demo/project.yml) does:

1. **A build phase** that bundles your sources and the compiler's files. It runs after compile:

   ```sh
   "${PROJECT_DIR}/path/to/ouroboros/Scripts/bundle-ouroboros.sh"
   ```

   Turn `ENABLE_USER_SCRIPT_SANDBOXING` off. Add `-lc++` to `OTHER_LDFLAGS`.

   The script refuses to write through a symlink, so the build fails if your DerivedData folder is one, or sits inside one. Point Xcode at the real folder instead.
2. **A URL scheme** (`CFBundleURLTypes`) matching `urlScheme`. SideStore and AltStore answer a certificate import on it.

   **Use a scheme no other app has**, such as your bundle ID. iOS doesn't reserve schemes: another app that registers the same one could receive your signing certificate instead.
3. **`LSApplicationQueriesSchemes`**: `sidestore`, `altstore-classic`, `altstore`.
4. For a model server on your network: `NSLocalNetworkUsageDescription` and `NSAllowsLocalNetworking`.

What the agent can edit:

- Every `.swift` file under `Sources/` except files with `@main`. Your entry point stays compiled into the app. The script's header describes how to choose another folder or exclude files.
- File names must be unique, because the working copy is flat.
- The root view must be a top-level type made with no arguments. An app whose root needs launch values or its own frameworks uses the longer initializer in [`Ouroboros.swift`](Sources/Ouroboros/Ouroboros.swift).

Each edit is a new view, so its `@State` starts over. Keep what must survive in storage or in objects the root is given.

### The iOS SDK on a phone

A device build carries no SDK. On first use the app downloads a pinned part of the iOS SDK from Apple with your Apple ID, or imports a zip you make on your Mac:

```sh
python3 -I Scripts/make-sdk-slice.py --zip ios-sdk.zip \
  --index Toolchain/sdk-index/iphoneos-27.2.json "$(xcrun --sdk iphoneos --show-sdk-path)"
```

## Edits to pull request

The app can open a pull request with the edits, against the commit it was built from.

Set these in the build phase's environment:

- `OUROBOROS_REPO`: your app's GitHub repository, `<owner>/<name>`;
- `OUROBOROS_BASE_BRANCH`: the branch the pull request targets.

The build then records the base commit, and it fails if the tree has uncommitted changes.

In the app, open Settings, then **Open pull request**, and paste a [fine-grained personal access token](https://github.com/settings/personal-access-tokens/new). Limit it to that repository, with **Contents** and **Pull requests** set to **Read and write**. The token stays in the Keychain.

## Local binaries

To use a toolchain you built, or one that is not released, fill `Binaries/` and set `OUROBOROS_LOCAL_BINARIES=1`:

```sh
Scripts/fetch-openssl.sh                     # OpenSSL.xcframework into work/dist
Scripts/link-local-binaries.sh work/dist     # symlinks in Binaries/
OUROBOROS_LOCAL_BINARIES=1 swift test
```

Set the variable for `xcodebuild` too. It is an environment variable because SwiftPM caches the result of reading `Package.swift`.

## Rebuild the toolchain

These are the scripts and patches behind the release's `ToolchainKit.xcframework`. **A rebuild from a fresh clone of this repository has not been verified.**

You need Xcode 27.2, [CMake](https://cmake.org) 4.0 or later, [Ninja](https://ninja-build.org), Python 3, and about 60 GB of free disk. The builds take hours.

```sh
mkdir -p work/src && cd work/src
git clone --branch swift-6.4.2-RELEASE https://github.com/swiftlang/swift.git
swift/utils/update-checkout --clone --tag swift-6.4.2-RELEASE
cd ../..

git -C work/src/swift apply "$PWD/Toolchain/patches/swift-0001-compiler-swiftsyntax-static-option.patch"
git -C work/src/llvm-project apply "$PWD/Toolchain/patches/llvm-0001-lld-macho-remove-platform-killswitch.patch"

Scripts/build-host.sh                      # macOS tools the cross builds use
Scripts/build-ios.sh ios                   # LLVM, lld, cmark and swift-frontend for iPhone
Scripts/build-ios.sh iossim                # the same for the simulator
Scripts/package-toolchain.sh ios iossim    # work/dist/ToolchainKit.xcframework
Scripts/make-resource-dir.sh               # work/dist/resource-dir, from the headers just built
```

`update-checkout` clones many repositories. The build uses `swift`, `llvm-project`, `cmark`, `swift-syntax`, `swift-corelibs-libdispatch` and `swift-experimental-string-processing`. The released build used these commits:

| Repository | Commit |
| --- | --- |
| `swift` | `83eb12448e4` |
| `llvm-project` | `fb5f84d903a3` |
| `swift-corelibs-libdispatch` | `2017c8a` |
| `cmark` | `924936d0` |
| `swift-syntax` | `050f1a346` |
| `swift-experimental-string-processing` | `7581e7b` |

The iOS SDK pins and the tool that builds them are in `Toolchain/sdk-index/`.

## Layout

| Path | What it is |
| --- | --- |
| `Sources/Ouroboros` | The SwiftUI wrapper, the editor sheet, settings and pull request UI |
| `Sources/OuroborosCore` | The agent's working copy, edit history, diffs and pull requests |
| `Sources/OuroborosToolchain` | The in-process compiler, signer, loader and certificate import |
| `Sources/EditRunKit` | SDK install, certificates, the build pipeline and the runtime (also a product) |
| `Sources/OuroborosSign`, `Sources/CZsign` | Code signing, over a vendored [zsign](https://github.com/zhlynn/zsign) |
| `Scripts/`, `Toolchain/` | Setup, packaging and toolchain builds |

`swift test` runs the tests on macOS.

## License

Apache-2.0: see [LICENSE](LICENSE). Third-party components and their licenses are listed in [NOTICE](NOTICE). The iOS SDK, macro plugins and compiler runtime are Apple's and are not part of this project or its releases.
