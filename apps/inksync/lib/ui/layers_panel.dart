import 'package:flutter/material.dart';
import 'package:ink_core/ink_core.dart';
import '../state/ink_controller.dart';

/// Floating layers drawer: visibility, lock and opacity per layer.
/// Changes are CRDT ops, so they sync to your other devices immediately.
class LayersPanel extends StatelessWidget {
  final InkController c;
  final VoidCallback onClose;
  const LayersPanel(this.c, {required this.onClose, super.key});

  @override
  Widget build(BuildContext context) {
    return Material(
      elevation: 6,
      borderRadius: BorderRadius.circular(14),
      child: SizedBox(
        width: 280,
        child: AnimatedBuilder(
          animation: c,
          builder: (context, _) => Column(mainAxisSize: MainAxisSize.min, children: [
            ListTile(
              dense: true,
              title: const Text('Layers (2)', style: TextStyle(fontWeight: FontWeight.w700)),
              trailing: IconButton(icon: const Icon(Icons.close), onPressed: onClose),
            ),
            const Divider(height: 1),
            _row(context, InkController.inkLayer, Icons.edit_outlined),
            _row(context, InkController.baseLayer, Icons.picture_as_pdf_outlined),
          ]),
        ),
      ),
    );
  }

  Widget _row(BuildContext context, int id, IconData icon) {
    final p = c.layerProps(id);
    LayerProps with_({bool? visible, bool? locked, double? opacity}) => LayerProps(p.name,
        visible: visible ?? p.visible, locked: locked ?? p.locked, opacity: opacity ?? p.opacity);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(icon, size: 18),
          const SizedBox(width: 8),
          Expanded(child: Text(p.name, overflow: TextOverflow.ellipsis)),
          IconButton(
            tooltip: p.visible ? 'Hide' : 'Show',
            icon: Icon(p.visible ? Icons.visibility : Icons.visibility_off),
            onPressed: () => c.setLayerProps(id, with_(visible: !p.visible)),
          ),
          IconButton(
            tooltip: p.locked ? 'Unlock' : 'Lock',
            icon: Icon(p.locked ? Icons.lock : Icons.lock_open),
            onPressed: () => c.setLayerProps(id, with_(locked: !p.locked)),
          ),
        ]),
        Row(children: [
          const Text('Opacity', style: TextStyle(fontSize: 12)),
          Expanded(
            child: Slider(
              value: p.opacity,
              min: 0.05,
              onChanged: (v) => c.setLayerProps(id, with_(opacity: v)),
            ),
          ),
          SizedBox(width: 36, child: Text('${(p.opacity * 100).round()}%', style: const TextStyle(fontSize: 12))),
        ]),
      ]),
    );
  }
}
