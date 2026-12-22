<!-- SPDX-License-Identifier: Apache-2.0 -->
# zsign

- Source: https://github.com/zhlynn/zsign
- Commit: `9299685bab7ef99827e06e5dfda93af747386590`
- License: MIT, in `LICENSE`

## What is here

These files come from upstream's `src/`, at the same paths:

- `archo`, `macho`, `openssl` and `signing`
- `common/`: `fs`, `json`, `log`, `sha` and `util`, plus the headers `common.h` and `mach-o.h`

Left out: the command line tool, app bundles, archives (minizip and zlib), metadata, certificate checks and the timer.

Two files are ours: `include/CZsign.h` and `CZsign.cpp`, the small interface `OuroborosSign` calls.

## Patches

- `patches/0001-sign-with-a-parsed-identity.patch` adds `ZSignAsset::InitWithIdentity`. It signs with a key, certificate,
  CA chain and team ID that are already parsed, where `Init` needs a provisioning profile and reads files.
- `patches/0002-no-entitlements-in-a-library.patch` stops `BuildCodeSignature` from putting an empty entitlements plist in
  libraries.
- `patches/0003-both-hashes-in-cdhashes2.patch` lists the SHA-1 code directory in the certificate signature's CDHashes2
  attribute too, beside the SHA-256 one.

The patches are already applied to the files here. `Scripts/check-zsign.sh` checks that the tree is the commit above plus
the patches, and nothing else.

## Updating

1. Clone upstream and check out the new commit.
2. Apply each patch there with `git apply`. Fix any that don't apply, and write them again with `git diff`.
3. Copy the files listed above over the ones here, and `LICENSE`.
4. Change the commit in this file, then run `Scripts/check-zsign.sh` and
   `OUROBOROS_LOCAL_BINARIES=1 swift test --filter OuroborosSignTests`.
