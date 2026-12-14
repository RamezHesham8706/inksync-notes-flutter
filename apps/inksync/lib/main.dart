import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'state/app_state.dart';
import 'ui/library_screen.dart';

/// Creates [dir] (and its parents) and proves it is writable, so a folder we
/// cannot actually use never becomes the app's data root.
Future<Directory> _usable(Directory dir) async {
  await dir.create(recursive: true);
  final probe = File('${dir.path}/.write-test');
  await probe.writeAsString('ok', flush: true);
  await probe.delete();
  return dir;
}

/// Where notebooks live.
///
/// Windows often redirects Documents into OneDrive, and that folder can be
/// missing or not yet materialised, which makes creating a subfolder fail. So
/// try each candidate in turn instead of trusting the first one:
///   1. Documents/InkSync, but only when Documents itself already exists
///   2. %USERPROFILE%\InkSync
///   3. the application support directory
Future<Directory> _dataRoot() async {
  final candidates = <Future<Directory?> Function()>[
    () async {
      final docs = await getApplicationDocumentsDirectory();
      if (!await Directory(docs.path).exists()) return null;
      return Directory('${docs.path}/InkSync');
    },
    () async {
      final home = Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'];
      if (home == null || home.isEmpty) return null;
      return Directory('$home/InkSync');
    },
    () async => Directory('${(await getApplicationSupportDirectory()).path}/InkSync'),
  ];

  final failures = <String>[];
  for (final candidate in candidates) {
    try {
      final dir = await candidate();
      if (dir == null) continue;
      return await _usable(dir);
    } catch (e) {
      failures.add('$e');
    }
  }
  throw StateError('No writable folder for InkSync data.\n${failures.join('\n')}');
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // The Windows runner only shows its window once the first frame is drawn, so
  // put something on screen before any slow or fragile startup work.
  runApp(const _Starting());
  try {
    final root = await _dataRoot();
    final app = await AppState.create(root).timeout(const Duration(seconds: 45));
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
