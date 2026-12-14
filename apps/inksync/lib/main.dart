import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'state/app_state.dart';
import 'ui/library_screen.dart';

/// Where notebooks live.
///
/// Desktop platforms default to the application support folder (%APPDATA% on
/// Windows). Documents is only a fallback there, because Windows often
/// redirects it into OneDrive, and OneDrive's on-demand files can refuse the
/// first write with errno 2 even after the folder exists. Mobile keeps
/// Documents first, which is where a user expects their notebooks.
List<Future<Directory?> Function()> _candidates() {
  final desktop = Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  Future<Directory?> documents() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      return Directory('${dir.path}/InkSync');
    } catch (_) {
      return null;
    }
  }

  Future<Directory?> support() async {
    try {
      final dir = await getApplicationSupportDirectory();
      return Directory('${dir.path}/InkSync');
    } catch (_) {
      return null;
    }
  }

  Future<Directory?> home() async {
    final h = Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'];
    if (h == null || h.isEmpty) return null;
    return Directory('$h/InkSync');
  }

  return desktop ? [support, home, documents] : [documents, support];
}

/// Opens the app on the first candidate folder that can actually be created and
/// written to, so a hostile folder (a OneDrive placeholder, a read-only share)
/// falls through to the next one instead of stopping startup.
Future<AppState> _openApp() async {
  final failures = <String>[];
  for (final candidate in _candidates()) {
    Directory? dir;
    try {
      dir = await candidate();
      if (dir == null) continue;
      await dir.create(recursive: true);
      final probe = File('${dir.path}/.write-test');
      await probe.writeAsString('ok', flush: true);
      await probe.delete();
      return await AppState.create(dir).timeout(const Duration(seconds: 45));
    } catch (e) {
      failures.add('${dir?.path ?? "unknown path"}: $e');
    }
  }
  throw StateError('No writable folder for InkSync data.\n${failures.join("\n")}');
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // The Windows runner only shows its window once the first frame is drawn, so
  // put something on screen before any slow or fragile startup work.
  runApp(const _Starting());
  try {
    final app = await _openApp();
    runApp(InkSyncApp(app));
  } catch (e, st) {
    runApp(_StartupFailed(e, st));
  }
}

class _Starting extends StatelessWidget {
  const _Starting();

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'InkSync Notes',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: const Color(0xFF2F5BEA), useMaterial3: true),
      home: const Scaffold(
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              CircularProgressIndicator(),
              SizedBox(height: 16),
              Text('Opening InkSync Notes...'),
            ],
          ),
        ),
      ),
    );
  }
}

class _StartupFailed extends StatelessWidget {
  final Object error;
  final StackTrace stack;
  const _StartupFailed(this.error, this.stack);

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'InkSync Notes',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: const Color(0xFF2F5BEA), useMaterial3: true),
      home: Scaffold(
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('InkSync could not start',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                const SizedBox(height: 12),
                Expanded(
                  child: SingleChildScrollView(
                    child: SelectableText('$error\n\n$stack'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class InkSyncApp extends StatefulWidget {
  final AppState app;
  const InkSyncApp(this.app, {super.key});
  @override
  State<InkSyncApp> createState() => _InkSyncAppState();
}

class _InkSyncAppState extends State<InkSyncApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) {
      widget.app.flush();
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'InkSync Notes',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: const Color(0xFF2F5BEA), useMaterial3: true),
      home: LibraryScreen(widget.app),
    );
  }
}
