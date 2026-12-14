import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'state/app_state.dart';
import 'ui/library_screen.dart';

/// Where notebooks live. Falls back to the user's home folder when the
/// platform cannot report a Documents directory (Windows can fail here when
/// Documents is redirected to OneDrive or an unreachable network share).
Future<Directory> _dataRoot() async {
  try {
    final dir = await getApplicationDocumentsDirectory();
    return Directory('${dir.path}/InkSync');
  } catch (_) {
    final home = Platform.environment['USERPROFILE'] ??
        Platform.environment['HOME'] ??
        Directory.systemTemp.path;
    return Directory('$home/InkSync');
  }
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
