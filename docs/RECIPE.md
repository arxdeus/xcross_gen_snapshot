# xcross_gen_snapshot: build recipe (verified)

## Verified facts
- Flutter 3.44.* and 3.47.* tags -> engine, Dart revision (from flutter/flutter bin/internal/engine.version and DEPS `dart_revision`):
  - 3.44.0 engine 4c525dac5ebe5971c5708ef73558ed8edcf4a362 dart 98116461144f4429ab873f8497023a5ec3b08127 (Dart 3.12.0)
  - 3.44.1 engine c416acfeb8126e097f758c664aaa3da929e27da0 dart fc3da898ea1664b8a8633f6ec03d2c2290bb3d01
  - 3.44.2-3.44.9 dart d684a576a6aa954ae107a03b2b4e1d61c3bebe93 (Dart 3.12.2), engines 77e2e947 (3.44.2), a4ce257c (3.44.3), a10d8ac3 (3.44.4), 83675ed2 (3.44.5, 3.44.6), 69c8c617 (3.44.7), 0cd61071 (3.44.8), 5a2a6a42 (3.44.9)
  - 3.47.0 engine 5f77625673248ee5846fbcaf5d3e1a3878386fd7 dart da6595cd6bb5d4c0a185d759a025e879ff06e631
  - 3.47.1 engine 5d531788691ec3404cac0cee66ead4007b177363 dart 852b3e3608906afbe6102573cfd4407aeedd1b78
  - 3.47.2 engine a804b261645ef8c13eb3d5c44a5c2fb0340c5539 dart 60a57cd42d64dc03e9f07aa60a2e250755c1ef28
  - 3.47.3 and 3.47.4 engine 06a2e2a110089dff50fe635cffd2a61e1b24fbcd dart 1d1a730ef918d602aedafc939a4cf5940e7589ab
  - 3.47.5 engine af7e796e161ae0bb1ff0758c71a7105418bd9ded dart b530c21f7de367b94fb04787bfed9d8e989d75e8
  - 3.47.6 engine 692136cb6582dbfc5af3fb33c2515a069f2f66d0 dart 04bcd1036cdc799ac6564988f159ee454d42c822
- Unique key = engine hash (one compiler per engine; the engine pins exactly one Dart revision). In a user's Flutter SDK: `$FLUTTER_ROOT/bin/internal/engine.version` (engine) and `$FLUTTER_ROOT/bin/cache/dart-sdk/revision` (Dart).
- gen_snapshot rejects kernels from another Dart revision ("Invalid SDK hash", runtime/vm/kernel_binary.cc), the engine rejects snapshots with another md5 snapshot hash / features string. So: exactly one compiler per engine and mode.

## Byte-identity proof (Flutter 3.47.0)
- Official macOS `ios-release/gen_snapshot_arm64` and `ios-profile/gen_snapshot_arm64` were reproduced from source:
  - macOS arm64 host, release: App + app.o identical.
  - macOS arm64 host, profile: App + app.o identical (sha256 of App 267f585b...).
  - Linux arm64 host, release: App identical; app.o differs only in DWARF DW_AT_producer string naming the host.
  - Linux x64 host (cross-compiled, run under emulation), release: App identical.
- IMPORTANT for any comparison: gen_snapshot embeds the `--macho-object` path as an N_OSO stab string in the unstripped App. Always run reference and candidate with the SAME relative output names (`--macho=App --macho-object=app.o` in their own directories) or the string table length differs.
- Without the sort patch a glibc-hosted compiler produces a valid but different snapshot (3.3M bytes differ): libc qsort tie order. The reference is the libc `qsort` of the `macos-15` GitHub runner that runs Flutter's official compiler in CI (its image and macOS version are recorded in `official.json`). The patch ports Apple Libc stdlib/FreeBSD/qsort.c + heapsort.c (BSD-3, full notice in the header and in licenses/LICENSE.apple-libc-qsort) into runtime/platform/xcross_apple_sort.h and makes GrowableArray::Sort use it. The heapsort fallback is hit in 37,653 of 45,871 calls, so heapsort must be ported exactly. Element swaps go through `memcpy` into local `int64_t`/`int32_t`/`char` (no type-punned lvalues); the port matches the macOS libc `qsort` on randomized inputs (element sizes 1-40, misaligned bases, `-O0`/`-O2`).

## Patch
`dart_sdk.patch` (7 files, applies with `git apply` to a sparse checkout at the Dart revision of every Flutter 3.44.0-3.44.9 and 3.47.0-3.47.6). The `dart_product_config` hunk only anchors on its condition and the lines after it: Dart 3.12 (Flutter 3.44) still has an `if (is_posix) { cflags = [ "-fvisibility=hidden" ] }` block above it that Dart 3.13 dropped. Check new versions with `git apply --check`:
- runtime/runtime_args.gni: `dart_xcross_target_os_ios = false` declared arg.
- runtime/BUILD.gn: `dart_os_config` emits DART_TARGET_OS_MACOS + DART_TARGET_OS_MACOS_IOS when the arg is true, while target_os stays the host OS (host toolchain builds gen_snapshot, no Xcode/iOS SDK lookup). With the arg set, `dart_maybe_product_config` and `dart_product_config` no longer add DART_DISABLE_TIMELINE for `target_os == "linux"` release builds: Dart drops timeline support from Linux product VMs, and in the compiler that folds `Timeline.isDartStreamEnabled` to `false` (the `kTimeline_isDartStreamEnabled` intrinsic in kernel_to_il.cc), so a Linux-hosted release compiler strips `Timeline.startSync` and its helpers from apps that call them, while the official macOS compiler keeps them for the device.
- runtime/platform/xcross_apple_sort.h (new) + runtime/platform/growable_array.h (Sort uses it).
- runtime/vm/compiler/frontend/kernel_to_il.cc, flow_graph_builder.cc, kernel_binary_flowgraph.cc: argument evaluation order made explicit (see "Windows: argument evaluation order" below).

## GN args
Common (target_os = host OS: "linux" | "win"; target_cpu = host cpu: "x64" | "arm64"; host_cpu = same):
```
dart_target_arch = "arm64"
dart_use_compressed_pointers = false
dart_debug = false
is_debug = false
dart_default_optimization_level = "2"
dart_component_kind = "static_library"
dart_lib_export_symbols = false
dart_version_git_info = true
verify_sdk_hash = true
dart_sdk_verification_hash = "<first 10 chars of dart revision>"
exclude_kernel_service = false
is_clang = true
dart_vm_code_coverage = false
dart_dynamic_modules = false
dart_xcross_target_os_ios = true
```
- release: `is_product = true`, `is_release = false`, `dart_runtime_mode = "release"`
- profile: `is_product = false`, `is_release = true`, `dart_runtime_mode = "profile"`
- Linux: `dart_sysroot = "debian"`. build/config/sysroot.gni maps it per target CPU: up to Dart 3.13 `linux` (glibc 2.17 floor) except riscv64 `focal`; since Dart 3.14 x64 stays on `linux` but arm64 uses `jammy` (glibc 2.34 floor on the linux-arm64 binary). build/config/compiler/BUILD.gn reads `//buildtools/sysroot/<name>/.versions/sysroot.cipd_version` (JSON, `instance_id`) for the chosen one.
- Build target: `gen_snapshot` (ninja -C out/<dir> gen_snapshot). On a mac host the host-toolchain target is `clang_arm64/gen_snapshot` (not needed for this repo).
- `dart_version_git_info = true` needs a git checkout with HEAD at the Dart revision (tools/make_version.py calls git for the short hash/timestamp; they land in the version string). A sparse shallow git fetch satisfies it.

## Minimal source tree (verified with gn gen --root-target=//runtime/bin:gen_snapshot)
- Dart SDK sparse checkout (GitHub dart-lang/sdk, `git fetch --depth 1 --filter=blob:none <rev>`; ~10 s, 80 MB): `/*` (top-level files incl .gn, BUILD.gn, DEPS, sdk_args.gni) minus dirs, plus `/build/ /runtime/ /sdk/lib/ /tools/*.py /tools/VERSION /utils/ /third_party/double-conversion/ /third_party/boringssl/ /third_party/perfetto/`.
- Write `build/config/gclient_args.gni` = `build_devtools_from_sources = false\n` (normally generated by gclient).
- Run `python3 tools/generate_sdk_version_file.py` (creates sdk/version).
- DEPS-pinned deps (read revisions from that Dart revision's DEPS; fetch with gitiles `<url>/+archive/<rev>.tar.gz`, plain HTTPS):
  - third_party/zlib  <- chromium.googlesource.com/chromium/src/third_party/zlib.git @ zlib_rev
  - third_party/boringssl/src <- boringssl.googlesource.com/boringssl.git @ boringssl_rev
  - third_party/icu <- chromium.googlesource.com/chromium/deps/icu.git @ icu_rev
  - third_party/perfetto/src <- chromium.googlesource.com/external/github.com/google/perfetto @ perfetto_rev (needed for profile; harmless for release)
- Tools from CIPD over plain HTTPS: `https://chrome-infra-packages.appspot.com/dl/<package>/+/<version>` redirects to a content-addressed zip (store/SHA256/<sha>):
  - clang: fuchsia/third_party/clang/{linux-amd64,linux-arm64,windows-amd64} @ clang_version from DEPS -> buildtools/<host>-<cpu>/clang (Dart's GN reads buildtools/<host>/clang/.versions/clang.cipd_version JSON {"package_name","instance_id"}; write it).
  - gn: gn/gn/{linux-amd64,linux-arm64,windows-amd64} @ gn_version (no windows-arm64 package: use windows-amd64 under emulation).
  - ninja: infra/3pp/tools/ninja/<platform> @ ninja_tag.
  - sysroots (Linux): every `buildtools/sysroot/<name>` CIPD dep DEPS syncs on a Linux host (linux+focal, or linux+jammy) -> buildtools/sysroot/<name> (+ .versions/sysroot.cipd_version JSON each).
- Windows (implemented in lib/src/build.dart, verified in CI on windows-2022 and windows-11-arm):
  - Toolchain: clang-cl/lld-link from CIPD `fuchsia/third_party/clang/windows-amd64` at `buildtools/win-x64/clang` (GN's default `clang_base_path`, also on arm64 hosts where it runs under x64 emulation; there is no windows-arm64 clang package). gn: `gn/gn/windows-amd64` (no arm64 package; emulated). ninja: `infra/3pp/tools/ninja/windows-<amd64|arm64>` (native).
  - Headers/libs from the installed Visual Studio + the newest installed Windows SDK (runners: 10.0.26100.0) via `build/toolchain/win/setup_toolchain.py` (vcvarsall). Env: `DEPOT_TOOLS_WIN_TOOLCHAIN=0`, `GYP_MSVS_OVERRIDE_PATH=<vswhere -latest installationPath>`, `vs2022_install=<same>` (vs_toolchain.py only knows VS 2017-2022 by year; windows-11-arm ships VS 2026 at `...\Microsoft Visual Studio\18\Enterprise`). Dart 3.14+ pins SDK 10.0.28000.0 in setup_toolchain.py, which runners lack: `patches/windows_host.patch` makes it pass `XGS_WINDOWS_SDK_VERSION` (set by `lib/src/build.dart` to the newest `Windows Kits\10` version with `Include\<v>\um` and `Lib\<v>\um`, overridable from the environment) to vcvarsall instead. The output is checked byte-identical against Flutter's gen_snapshot, so SDK headers cannot silently change it.
  - `target_cpu == host_cpu` on both hosts, so setup_toolchain.py runs vcvarsall with `amd64` (x64) or `amd64_arm64` (arm64: x64-hosted MSVC tools targeting arm64). Both exist on the runners and only INCLUDE/LIB/PATH are used (the compiler is clang-cl), so no change to setup_toolchain.py was needed.
  - `patches/windows_host.patch` (1 hunk, build/vs_toolchain.py): `copy_dlls` (run by GN for the default toolchain) copies the VC++ runtime DLLs and on arm64 looks for `Microsoft.VC143.CRT`, which VS 2026 only ships as `VC145`. gen_snapshot links the CRT statically (`/MT`), so missing runtime DLLs are skipped instead of failing `gn gen`.
  - The Dart checkout is done with `core.autocrlf=false` (Windows runners default to true): sources hashed into the snapshot version (tools/make_version.py) must keep LF bytes.
  - Short work dir (`C:/xgs`) to stay under MAX_PATH.

## Reference outputs for CI byte checks
- Build a reference Flutter app with stock `flutter build ios --release` / `--profile` on macOS for the same Flutter version (macOS runner), take its `.dart_tool/flutter_build/*/app.dill` and run the OFFICIAL engine gen_snapshot (from that engine's ios-release/ios-profile artifacts) with the flags below, then run each host's built compiler on the same app.dill and compare App byte-for-byte:
  `--deterministic --snapshot_kind=app-aot-macho-dylib --macho=App --macho-object=app.o --macho-min-os-version=<floor> --macho-rpath=@executable_path/Frameworks,@loader_path/Frameworks --macho-install-name=@rpath/App.framework/App app.dill`
  `<floor>` is the iOS deployment floor flutter_tools passes for that Flutter version (15.0 in 3.47, 13.0 in 3.44). `verify --flutter-log` takes it from the build log and records it as `min_os_version` in official.json; `verify --expect-json` compiles with the one recorded there.

## Windows: argument evaluation order (verified)
- MSVC-ABI compilers (clang-cl included) evaluate function arguments right to left; clang on macOS/Linux evaluates them left to right. Where the Dart IL builder hands two counter-advancing calls to one function, a Windows-hosted compiler numbers deopt ids differently. The suspend point's yield index is its deopt id, so `PcDescriptors` of async functions differed (found by mapping the differing `__const` bytes to objects with `--write-v8-snapshot-profile-to`).
- The sites were found exhaustively, not by reading: a clang with a per-call-site switch for right-to-left argument evaluation (MSVC's order) reproduced the Windows App byte-for-byte on macOS, then bisection over object files and over the 446 multi-argument call sites of the one guilty object isolated them. `patches/dart_sdk.patch` sequences them explicitly: `FlowGraphBuilder::Suspend` (kernel_to_il.cc), the inliner's artificial branch (flow_graph_builder.cc) and the function body `ClearRawParameters(...) + InitSuspendableFunction(...) + BuildFunctionBody(...)` (kernel_binary_flowgraph.cc, the one that changes this app). With the patch, the forced right-to-left build and the normal left-to-right build both produce the official App.
