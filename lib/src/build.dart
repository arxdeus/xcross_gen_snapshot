import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'config.dart';
import 'io.dart';
import 'resolve.dart';
import 'runner.dart';
import 'source.dart';

/// Result of [buildGenSnapshot].
class BuildResult {
  BuildResult({
    required this.executable,
    required this.executableSha256,
    required this.release,
    required this.mode,
    required this.host,
  });

  final File executable;
  final String executableSha256;
  final FlutterRelease release;
  final BuildMode mode;
  final Host host;

  Map<String, Object?> toJson() => {
    'flutter': release.flutter,
    'engine': release.engine,
    'dart': release.dart,
    'mode': mode.name,
    'host': host.id,
    'executable': p.basename(executable.path),
    'executable_sha256': executableSha256,
  };
}

/// Builds the iOS arm64 gen_snapshot for [release] in [mode] on this host and
/// copies it plus its licenses into [outDir].
Future<BuildResult> buildGenSnapshot({
  required FlutterRelease release,
  required BuildMode mode,
  required Directory outDir,
  required Directory workDir,
  Directory? cacheDir,
  int? jobs,
  String? python,
  bool trustCachedGitDeps = true,
}) async {
  final host = Host.current();
  python ??= Platform.isWindows ? 'python' : 'python3';
  cacheDir ??= Directory(p.join(workDir.path, 'cache'));
  final client = http.Client();
  final net = Net(client: client);
  try {
    log(
      'building gen_snapshot ${mode.name} for ${host.id}: '
      'Flutter ${release.flutter ?? '?'} engine ${release.engine} '
      'Dart ${release.dart}',
    );
    final tree = await prepareSource(
      net: net,
      client: client,
      workDir: workDir,
      cacheDir: cacheDir,
      dartRevision: release.dart,
      host: host,
      python: python,
      trustCachedGitDeps: trustCachedGitDeps,
    );

    final outName = 'out/xgs_${mode.name}';
    final outPath = tree.path(outName);
    Directory(outPath).createSync(recursive: true);
    File(p.join(outPath, 'args.gn')).writeAsStringSync(
      renderArgsGn(host: host, mode: mode, dartRevision: release.dart),
    );

    final environment = <String, String>{
      if (host.isWindows) ...await _windowsToolchainEnvironment(),
    };
    final gn = tree.path(
      p.join('buildtools', 'xgs-gn', host.isWindows ? 'gn.exe' : 'gn'),
    );
    final ninja = tree.path(
      p.join('buildtools', 'ninja', host.isWindows ? 'ninja.exe' : 'ninja'),
    );
    await run(
      gn,
      ['gen', outName, '--root-target=//runtime/bin:gen_snapshot'],
      workingDirectory: tree.root.path,
      environment: environment,
    );
    await run(
      ninja,
      ['-C', outName, if (jobs != null) '-j$jobs', 'gen_snapshot'],
      workingDirectory: tree.root.path,
      environment: environment,
    );

    final built = File(
      host.isWindows
          ? p.join(outPath, 'gen_snapshot.exe')
          // The linux toolchain writes a stripped copy next to the unstripped
          // binary; ship the stripped one (same code, no debug info).
          : p.join(outPath, 'exe.stripped', 'gen_snapshot'),
    );
    if (!built.existsSync()) {
      throw StateError('ninja succeeded but ${built.path} is missing');
    }

    outDir.createSync(recursive: true);
    final executable = File(p.join(outDir.path, host.executableName));
    built.copySync(executable.path);
    if (!host.isWindows) await run('chmod', ['755', executable.path]);
    await _copyLicenses(tree, mode, Directory(p.join(outDir.path, 'licenses')));

    final result = BuildResult(
      executable: executable,
      executableSha256: await sha256File(executable),
      release: release,
      mode: mode,
      host: host,
    );
    final buildJson = {
      ...result.toJson(),
      'pins': tree.pins.describe(),
      'runner': await runnerIdentity(),
      if (host.isWindows)
        'windows_toolchain': await windowsToolchainIdentity(
          visualStudio: environment['GYP_MSVS_OVERRIDE_PATH']!,
          outDir: outPath,
        ),
    };
    File(p.join(outDir.path, 'build.json')).writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(buildJson)}\n',
    );
    log('built ${executable.path} (sha256 ${result.executableSha256})');
    return result;
  } finally {
    client.close();
  }
}

Future<void> _copyLicenses(
  SourceTree tree,
  BuildMode mode,
  Directory dest,
) async {
  dest.createSync(recursive: true);
  licenseSources(mode).forEach((name, relative) {
    final source = File(tree.path(relative));
    if (!source.existsSync()) {
      throw StateError('license file $relative is missing');
    }
    source.copySync(p.join(dest.path, 'LICENSE.$name'));
  });
  final pkg = await packageRoot();
  File(
    p.join(pkg.path, 'licenses', 'LICENSE.apple-libc-qsort'),
  ).copySync(p.join(dest.path, 'LICENSE.apple-libc-qsort'));
}

/// Environment for Dart's build/toolchain/win scripts: use the Visual Studio
/// installed on the machine (not depot_tools' packaged toolchain).
Future<Map<String, String>> _windowsToolchainEnvironment() async {
  var vs = Platform.environment['GYP_MSVS_OVERRIDE_PATH'];
  if (vs == null || vs.isEmpty) {
    vs = await capture(vswherePath(), [
      '-latest',
      '-products',
      '*',
      '-property',
      'installationPath',
    ]);
    if (vs.isEmpty) throw StateError('no Visual Studio with VC tools found');
  }
  log('using Visual Studio at $vs');
  return {
    'DEPOT_TOOLS_WIN_TOOLCHAIN': '0',
    'GYP_MSVS_OVERRIDE_PATH': vs,
    // build/vs_toolchain.py only knows VS 2017-2022 by year. Newer installs
    // (e.g. VS 2026 at "...\Microsoft Visual Studio\18\...") are found
    // through this override and treated as 2022, which they are compatible
    // with for building.
    'vs2022_install': vs,
    // Consumed by our patch to build/toolchain/win/setup_toolchain.py: newer
    // Dart revisions pin a Windows SDK (e.g. 10.0.28000.0) that CI runners
    // do not have, so build with the newest one installed instead.
    'XGS_WINDOWS_SDK_VERSION': _windowsSdkVersion(),
  };
}

String _windowsSdkVersion() {
  final pinned = Platform.environment['XGS_WINDOWS_SDK_VERSION'];
  if (pinned != null && pinned.isNotEmpty) return pinned;
  final kits =
      Platform.environment['WINDOWSSDKDIR'] ??
      r'C:\Program Files (x86)\Windows Kits\10';
  final version = newestWindowsSdkVersion(kits);
  if (version == null) throw StateError('no Windows 10+ SDK found in $kits');
  log('using Windows SDK $version');
  return version;
}

/// The newest SDK version under [kitsDir] (a "Windows Kits\10" directory)
/// that has both the um headers and libraries, or null if there is none.
String? newestWindowsSdkVersion(String kitsDir) {
  final include = Directory(p.join(kitsDir, 'Include'));
  if (!include.existsSync()) return null;
  final versions =
      [
        for (final entry in include.listSync().whereType<Directory>())
          if (RegExp(r'^10\.\d+\.\d+\.\d+$').hasMatch(p.basename(entry.path)))
            p.basename(entry.path),
      ].where((v) {
        return Directory(p.join(kitsDir, 'Include', v, 'um')).existsSync() &&
            Directory(p.join(kitsDir, 'Lib', v, 'um')).existsSync();
      }).toList();
  if (versions.isEmpty) return null;
  List<int> parts(String v) => v.split('.').map(int.parse).toList();
  versions.sort((a, b) {
    final x = parts(a), y = parts(b);
    for (var i = 0; i < 4; i++) {
      if (x[i] != y[i]) return x[i].compareTo(y[i]);
    }
    return 0;
  });
  return versions.last;
}
