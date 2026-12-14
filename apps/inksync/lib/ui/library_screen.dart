import 'package:flutter/material.dart';
import 'package:ink_store/ink_store.dart';
import '../state/app_state.dart';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import '../pdf/pdf_service.dart';
import 'notebook_screen.dart';

const Map<String, Color> kCovers = {
  'navy': Color(0xFF1F2F5C),
  'green': Color(0xFF1F7A5A),
  'grey': Color(0xFF64707D),
  'maroon': Color(0xFF7A2036),
  'orange': Color(0xFFE08A2E),
  'teal': Color(0xFF17808A),
  'red': Color(0xFFD9534F),
  'yellow': Color(0xFFE8B931),
};

const Map<String, (String, IconData)> kTemplates = {
  'blank': ('Blank Page', Icons.insert_drive_file_outlined),
  'grid': ('Grid Math', Icons.grid_on),
  'dotted': ('Dotted Journal', Icons.more_horiz),
  'cornell': ('Cornell Notes', Icons.view_agenda_outlined),
  'planner': ('Weekly Planner', Icons.calendar_month_outlined),
};

class LibraryScreen extends StatelessWidget {
  final AppState app;
  const LibraryScreen(this.app, {super.key});

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: app,
      builder: (context, _) {
        return LayoutBuilder(builder: (context, box) {
          final wide = box.maxWidth >= 900;
          final main = _Main(app, showMenu: !wide);
          return Scaffold(
            drawer: wide ? null : Drawer(child: _Sidebar(app, inDrawer: true)),
            body: wide
                ? Row(children: [
                    SizedBox(width: 280, child: _Sidebar(app)),
                    const VerticalDivider(width: 1),
                    Expanded(child: main),
                  ])
                : main,
          );
        });
      },
    );
  }
}

// ---------------- sidebar ----------------
class _Sidebar extends StatelessWidget {
  final AppState app;
  final bool inDrawer;
  const _Sidebar(this.app, {this.inDrawer = false});

  @override
  Widget build(BuildContext context) {
    final lib = app.library;
    Widget nav(IconData i, String t, LibraryView v, {int? count}) => ListTile(
          dense: true,
          leading: Icon(i),
          title: Text(count == null ? t : '$t ($count)'),
          selected: app.view == v && app.folder == null && app.tag == null,
          onTap: () {
            app.setView(v);
            if (inDrawer) Navigator.pop(context);
          },
        );
    final tags = lib.allTags();
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerLowest,
      child: SafeArea(
        child: ListView(padding: const EdgeInsets.all(12), children: [
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Row(children: [
              Icon(Icons.edit_note, size: 28),
              SizedBox(width: 8),
              Text('InkSync Notes', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
            ]),
          ),
          FilledButton.icon(
            icon: const Icon(Icons.add),
            label: const Text('New Notebook'),
            onPressed: () => showNewNotebookDialog(context, app),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            icon: const Icon(Icons.picture_as_pdf_outlined),
            label: const Text('Import PDF'),
            onPressed: () => importPdfFlow(context, app),
          ),
          const Divider(height: 24),
          nav(Icons.home_outlined, 'Home / Dashboard', LibraryView.home),
          nav(Icons.menu_book_outlined, 'All Notebooks', LibraryView.all, count: lib.notebooks().length),
          nav(Icons.star_outline, 'Starred / Favorites', LibraryView.starred,
              count: lib.notebooks().where((n) => n.starred).length),
          if (tags.isNotEmpty) ...[
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Text('Tags', style: TextStyle(fontWeight: FontWeight.w600)),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Wrap(spacing: 6, runSpacing: 0, children: [
                for (final t in tags)
                  ChoiceChip(
                    label: Text('#$t'),
                    selected: app.tag == t,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) {
                      app.setTag(app.tag == t ? null : t);
                      if (inDrawer) Navigator.pop(context);
                    },
                  ),
              ]),
            ),
          ],
          const Divider(height: 24),
          Row(children: [
            const Padding(
              padding: EdgeInsets.only(left: 16),
              child: Text('Folders', style: TextStyle(fontWeight: FontWeight.w600)),
            ),
            const Spacer(),
            IconButton(
              tooltip: 'New folder',
              icon: const Icon(Icons.create_new_folder_outlined),
              onPressed: () async {
                final n = await promptText(context, 'New folder', '');
                if (n != null && n.trim().isNotEmpty) app.createFolder(n.trim());
              },
            ),
          ]),
          for (final f in lib.childFolders(null)) _FolderTile(app, f, 0, inDrawer),
          const Divider(height: 24),
          nav(Icons.delete_outline, 'Trash', LibraryView.trash, count: lib.notebooks(trashed: true).length),
          _SyncCard(app),
        ]),
      ),
    );
  }
}

class _FolderTile extends StatelessWidget {
  final AppState app;
  final FolderMeta f;
  final int depth;
  final bool inDrawer;
  const _FolderTile(this.app, this.f, this.depth, this.inDrawer);

  @override
  Widget build(BuildContext context) {
    final kids = app.library.childFolders(f.id);
    final tile = ListTile(
      dense: true,
      contentPadding: EdgeInsets.only(left: 16.0 + depth * 16, right: 4),
      leading: const Icon(Icons.folder_outlined),
      title: Text('${f.name} (${app.library.countRecursive(f.id)})', overflow: TextOverflow.ellipsis),
      selected: app.folder == f.id,
      onTap: () {
        app.setFolder(f.id);
        if (inDrawer) Navigator.pop(context);
      },
      trailing: PopupMenuButton<String>(
        icon: const Icon(Icons.more_vert, size: 18),
        onSelected: (v) async {
          if (v == 'sub') {
            final n = await promptText(context, 'New subfolder', '');
            if (n != null && n.trim().isNotEmpty) app.createFolder(n.trim(), parent: f.id);
          } else if (v == 'rename') {
            final n = await promptText(context, 'Rename folder', f.name);
            if (n != null && n.trim().isNotEmpty) app.renameFolder(f.id, n.trim());
          } else if (v == 'delete') {
            app.deleteFolder(f.id);
          }
        },
        itemBuilder: (_) => const [
          PopupMenuItem(value: 'sub', child: Text('New subfolder')),
          PopupMenuItem(value: 'rename', child: Text('Rename')),
          PopupMenuItem(value: 'delete', child: Text('Delete (keeps notebooks)')),
        ],
      ),
    );
    if (kids.isEmpty) return tile;
    return Column(children: [tile, for (final k in kids) _FolderTile(app, k, depth + 1, inDrawer)]);
  }
}

class _SyncCard extends StatelessWidget {
  final AppState app;
  const _SyncCard(this.app);

  @override
  Widget build(BuildContext context) {
    final connected = app.syncConnected;
    return Card(
      margin: const EdgeInsets.only(top: 12),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(connected ? Icons.cloud_done : Icons.cloud_off_outlined,
                color: connected ? Colors.green : null),
            const SizedBox(width: 8),
            const Text('Sync & PC Pairing', style: TextStyle(fontWeight: FontWeight.w600)),
          ]),
          const SizedBox(height: 6),
          Text(connected
              ? 'Connected${app.connectedPeerName != null ? ' • ${app.connectedPeerName}' : ''}'
              : app.syncRunning
                  ? 'Searching for your other device...'
                  : 'Not syncing'),
          Text('Pairing code: ${app.pairingCode}', style: Theme.of(context).textTheme.bodySmall),
          if (app.serverPort != null)
            Text('Listening on port ${app.serverPort}', style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 8),
          if (!app.syncRunning)
            Wrap(spacing: 8, children: [
              OutlinedButton(
                  onPressed: () => app.startSync(host: true, deviceName: 'DESKTOP'),
                  child: const Text('Host (PC)')),
              OutlinedButton(
                  onPressed: () => app.startSync(host: false), child: const Text('Find PC')),
            ])
          else
            TextButton(onPressed: app.stopSync, child: const Text('Stop sync')),
        ]),
      ),
    );
  }
}

// ---------------- main area ----------------
class _Main extends StatelessWidget {
  final AppState app;
  final bool showMenu;
  const _Main(this.app, {required this.showMenu});

  @override
  Widget build(BuildContext context) {
    final searching = app.query.trim().isNotEmpty;
    final list = app.visibleNotebooks();
    final title = searching
        ? 'Search results'
        : switch (app.view) {
            LibraryView.trash => 'Trash',
            LibraryView.starred => 'Starred',
            _ => app.folder != null
                ? app.library.folders().firstWhere((f) => f.id == app.folder, orElse: () => const FolderMeta('', 'Folder', null)).name
                : app.tag != null
                    ? '#${app.tag}'
                    : 'All Notebooks & Folders',
          };
    final home = app.view == LibraryView.home && !searching && app.folder == null && app.tag == null;
    return SafeArea(
      child: CustomScrollView(slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Row(children: [
              if (showMenu)
                Builder(
                    builder: (c) => IconButton(icon: const Icon(Icons.menu), onPressed: () => Scaffold.of(c).openDrawer())),
              Expanded(
                child: _SearchField(app),
              ),
              const SizedBox(width: 12),
              Icon(app.syncConnected ? Icons.cloud_done : Icons.cloud_off_outlined,
                  color: app.syncConnected ? Colors.green : null),
            ]),
          ),
        ),
        if (home) ...[
          _header('Quick Start & Templates'),
          SliverToBoxAdapter(
            child: SizedBox(
              height: 104,
              child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 16), children: [
                for (final e in kTemplates.entries)
                  Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: SizedBox(
                      width: 128,
                      child: Card(
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          onTap: () {
                            final id = app.createNotebook(e.value.$1, template: e.key);
                            openNotebook(context, app, id);
                          },
                          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                            Icon(e.value.$2, size: 30),
                            const SizedBox(height: 8),
                            Text(e.value.$1, textAlign: TextAlign.center),
                          ]),
                        ),
                      ),
                    ),
                  ),
              ]),
            ),
          ),
          _header('Recent Notes'),
          SliverToBoxAdapter(
            child: SizedBox(
              height: 84,
              child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 16), children: [
                for (final n in app.library.notebooks().take(6))
                  Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: SizedBox(
                      width: 260,
                      child: Card(
                        child: ListTile(
                          leading: CircleAvatar(backgroundColor: kCovers[n.cover] ?? kCovers['navy'], radius: 10),
                          title: Text(n.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text('Edited ${timeAgo(n.modifiedMs)}'),
                          onTap: () => openNotebook(context, app, n.id),
                        ),
                      ),
                    ),
                  ),
              ]),
            ),
          ),
        ],
        _header(title, trailing: app.view == LibraryView.trash && list.isNotEmpty
            ? TextButton(onPressed: app.emptyTrash, child: const Text('Empty trash'))
            : null),
        if (list.isEmpty)
          const SliverToBoxAdapter(
            child: Padding(padding: EdgeInsets.all(32), child: Center(child: Text('Nothing here yet'))),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            sliver: SliverGrid.builder(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 220, mainAxisSpacing: 12, crossAxisSpacing: 12, childAspectRatio: 0.78),
              itemCount: list.length,
              itemBuilder: (_, i) => _NotebookCard(app, list[i]),
            ),
          ),
      ]),
    );
  }

  SliverToBoxAdapter _header(String t, {Widget? trailing}) => SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Row(children: [
            Text(t, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
            const Spacer(),
            if (trailing != null) trailing,
          ]),
        ),
      );
}

class _NotebookCard extends StatelessWidget {
  final AppState app;
  final NotebookMeta n;
  const _NotebookCard(this.app, this.n);

  @override
  Widget build(BuildContext context) {
    final trashed = n.trashedAtMs != null;
    final cover = kCovers[n.cover] ?? kCovers['navy']!;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: trashed ? null : () => openNotebook(context, app, n.id),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Expanded(
            child: Container(
              color: cover.withValues(alpha: 0.14),
              child: Stack(children: [
                Center(
                  child: Container(
                    width: 84,
                    height: 108,
                    decoration: BoxDecoration(
                      color: cover,
                      borderRadius: BorderRadius.circular(6),
                      boxShadow: const [BoxShadow(color: Color(0x44000000), blurRadius: 6, offset: Offset(2, 3))],
                    ),
                    child: const Icon(Icons.edit, color: Colors.white54),
                  ),
                ),
                if (n.starred) const Positioned(top: 6, left: 6, child: Icon(Icons.star, color: Color(0xFFE8B931))),
              ]),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(n.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                  Text('${n.pages} pages • ${timeAgo(n.modifiedMs)}', style: Theme.of(context).textTheme.bodySmall),
                  if (n.tags.isNotEmpty)
                    Text(n.tags.map((t) => '#$t').join(' '), maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodySmall),
                ]),
              ),
              _CardMenu(app, n),
            ]),
          ),
        ]),
      ),
    );
  }
}

class _CardMenu extends StatelessWidget {
  final AppState app;
  final NotebookMeta n;
  const _CardMenu(this.app, this.n);

  @override
  Widget build(BuildContext context) {
    final trashed = n.trashedAtMs != null;
    return PopupMenuButton<String>(
      icon: const Icon(Icons.more_vert, size: 20),
      onSelected: (v) async {
        switch (v) {
          case 'rename':
            final t = await promptText(context, 'Rename notebook', n.title);
            if (t != null && t.trim().isNotEmpty) app.rename(n.id, t.trim());
          case 'star':
            app.star(n.id, !n.starred);
          case 'tags':
            final t = await promptText(context, 'Tags (comma separated)', n.tags.join(', '));
            if (t != null) {
              app.setTags(n.id, [
                for (final x in t.split(RegExp(r'[,،]')))
                  if (x.trim().isNotEmpty) x.trim().replaceFirst('#', '')
              ]);
            }
          case 'move':
            final f = await pickFolder(context, app, n.folder);
            if (f != null) app.moveNotebook(n.id, f.isEmpty ? null : f);
          case 'trash':
            app.trash(n.id);
          case 'restore':
            app.restore(n.id);
          case 'delete':
            if (await confirm(context, 'Delete "${n.title}" forever?')) await app.deleteForever(n.id);
        }
      },
      itemBuilder: (_) => trashed
          ? const [
              PopupMenuItem(value: 'restore', child: Text('Restore')),
              PopupMenuItem(value: 'delete', child: Text('Delete forever')),
            ]
          : [
              const PopupMenuItem(value: 'rename', child: Text('Rename')),
              PopupMenuItem(value: 'star', child: Text(n.starred ? 'Remove star' : 'Add star')),
              const PopupMenuItem(value: 'tags', child: Text('Edit tags')),
              const PopupMenuItem(value: 'move', child: Text('Move to folder')),
              const PopupMenuItem(value: 'trash', child: Text('Move to Trash')),
            ],
    );
  }
}

// ---------------- helpers ----------------
String timeAgo(int ms) {
  final d = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(ms));
  if (d.inMinutes < 1) return 'just now';
  if (d.inMinutes < 60) return '${d.inMinutes} min ago';
  if (d.inHours < 24) return '${d.inHours} h ago';
  if (d.inDays < 30) return '${d.inDays} d ago';
  return '${(d.inDays / 30).floor()} mo ago';
}

Future<String?> promptText(BuildContext context, String title, String initial) {
  final c = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(controller: c, autofocus: true, onSubmitted: (v) => Navigator.pop(ctx, v)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('OK')),
      ],
    ),
  );
}

Future<bool> confirm(BuildContext context, String msg) async =>
    await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        content: Text(msg),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
        ],
      ),
    ) ??
    false;

/// Returns folder id, '' for "no folder", or null if cancelled.
Future<String?> pickFolder(BuildContext context, AppState app, String? current) {
  final out = <Widget>[];
  void walk(String? parent, int depth, BuildContext ctx) {
    for (final f in app.library.childFolders(parent)) {
      out.add(ListTile(
        dense: true,
        contentPadding: EdgeInsets.only(left: 16.0 + depth * 16),
        leading: const Icon(Icons.folder_outlined),
        title: Text(f.name),
        selected: f.id == current,
        onTap: () => Navigator.pop(ctx, f.id),
      ));
      walk(f.id, depth + 1, ctx);
    }
  }

  return showDialog<String>(
    context: context,
    builder: (ctx) {
      out
        ..clear()
        ..add(ListTile(dense: true, leading: const Icon(Icons.home_outlined), title: const Text('No folder'), onTap: () => Navigator.pop(ctx, '')));
      walk(null, 0, ctx);
      return AlertDialog(
        title: const Text('Move to folder'),
        content: SizedBox(width: 320, child: ListView(shrinkWrap: true, children: out)),
      );
    },
  );
}

Future<void> showNewNotebookDialog(BuildContext context, AppState app) async {
  final title = TextEditingController(text: 'Untitled notebook');
  var template = 'blank';
  var cover = 'navy';
  final go = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) => AlertDialog(
        title: const Text('New Notebook'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            TextField(controller: title, autofocus: true, decoration: const InputDecoration(labelText: 'Title')),
            const SizedBox(height: 16),
            const Text('Paper'),
            Wrap(spacing: 8, children: [
              for (final e in kTemplates.entries)
                ChoiceChip(label: Text(e.value.$1), selected: template == e.key, onSelected: (_) => set(() => template = e.key)),
            ]),
            const SizedBox(height: 16),
            const Text('Cover'),
            Wrap(spacing: 8, children: [
              for (final e in kCovers.entries)
                GestureDetector(
                  onTap: () => set(() => cover = e.key),
                  child: CircleAvatar(
                    backgroundColor: e.value,
                    radius: 16,
                    child: cover == e.key ? const Icon(Icons.check, color: Colors.white, size: 18) : null,
                  ),
                ),
            ]),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Create')),
        ],
      ),
    ),
  );
  if (go == true && context.mounted) {
    final id = app.createNotebook(title.text, template: template, cover: cover);
    openNotebook(context, app, id);
  }
}

class _SearchField extends StatefulWidget {
  final AppState app;
  const _SearchField(this.app);
  @override
  State<_SearchField> createState() => _SearchFieldState();
}

class _SearchFieldState extends State<_SearchField> {
  final c = TextEditingController();

  @override
  void dispose() {
    c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // keep the field in sync when the app clears the query (view change)
    if (widget.app.query.isEmpty && c.text.isNotEmpty) c.clear();
    return TextField(
      controller: c,
      decoration: InputDecoration(
        prefixIcon: const Icon(Icons.search),
        hintText: 'Search notebooks, tags...',
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(24)),
        isDense: true,
        suffixIcon: c.text.isNotEmpty
            ? IconButton(icon: const Icon(Icons.close), onPressed: () => widget.app.setQuery(''))
            : null,
      ),
      onChanged: widget.app.setQuery,
    );
  }
}

Future<void> importPdfFlow(BuildContext context, AppState app) async {
  final res = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['pdf']);
  final path = res?.files.single.path;
  if (path == null || !context.mounted) return;
  final messenger = ScaffoldMessenger.of(context);
  messenger.showSnackBar(const SnackBar(content: Text('Importing PDF...')));
  try {
    final f = File(path);
    final dims = await PdfService.inspect(f);
    final id = await app.importPdf(f, dims);
    messenger.hideCurrentSnackBar();
    if (context.mounted) openNotebook(context, app, id);
  } catch (e) {
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(content: Text('Could not import this PDF: $e')));
  }
}
