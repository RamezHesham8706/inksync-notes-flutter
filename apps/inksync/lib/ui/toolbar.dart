import 'package:flutter/material.dart';
import 'package:ink_core/ink_core.dart';
import '../state/ink_controller.dart';

class InkToolbar extends StatelessWidget {
  final InkController c;
  const InkToolbar(this.c, {super.key});

  static const _colors = [0xFF000000, 0xFF1A237E, 0xFFD32F2F, 0xFF2E7D32, 0xFF1565C0, 0xFF7B1FA2, 0xFFEF6C00, 0xFF616161];
  static const _widths = [0.3, 0.5, 0.8, 1.2, 2.0];

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: c,
      builder: (context, _) {
        Widget tool(IconData i, String tip, ActiveTool t) => IconButton(
              tooltip: tip,
              isSelected: c.tool == t,
              icon: Icon(i),
              selectedIcon: Icon(i, color: Theme.of(context).colorScheme.primary),
              onPressed: () => c.setTool(t),
            );
        return Material(
          elevation: 2,
          child: SizedBox(
            height: 56,
            child: ListView(scrollDirection: Axis.horizontal, children: [
              IconButton(tooltip: 'Undo', icon: const Icon(Icons.undo), onPressed: c.canUndo ? c.undo : null),
              IconButton(tooltip: 'Redo', icon: const Icon(Icons.redo), onPressed: c.canRedo ? c.redo : null),
              const VerticalDivider(width: 16),
              tool(Icons.edit, 'Pen', ActiveTool.pen),
              tool(Icons.highlight, 'Highlighter', ActiveTool.highlighter),
              tool(Icons.cleaning_services_outlined, 'Eraser (stroke)', ActiveTool.eraserStroke),
              tool(Icons.auto_fix_normal, 'Eraser (precise)', ActiveTool.eraserPrecision),
              const VerticalDivider(width: 16),
              for (final p in PenType.values)
                ChoiceChip(
                  label: Text(p.name),
                  selected: c.penStyle.pen == p,
                  onSelected: (_) => c.setPenStyle(_with(c.penStyle, pen: p)),
                ),
              const VerticalDivider(width: 16),
              for (final w in _widths)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: ChoiceChip(
                    label: Text('$w'),
                    selected: c.penStyle.widthMm == w,
                    onSelected: (_) => c.setPenStyle(_with(c.penStyle, widthMm: w)),
                  ),
                ),
              const VerticalDivider(width: 16),
              for (final col in _colors)
                GestureDetector(
                  onTap: () => c.setPenStyle(_with(c.penStyle, color: col)),
                  child: Container(
                    width: 28,
                    height: 28,
                    margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 14),
                    decoration: BoxDecoration(
                      color: Color(col),
                      shape: BoxShape.circle,
                      border: Border.all(
                          width: c.penStyle.colorArgb == col ? 3 : 1,
                          color: c.penStyle.colorArgb == col ? Colors.blueAccent : Colors.black26),
                    ),
                  ),
                ),
              const VerticalDivider(width: 16),
              IconButton(icon: const Icon(Icons.chevron_left), onPressed: () => c.goToPage(c.pageIndex - 1)),
              Center(child: Text('Page ${c.pageIndex + 1} of ${c.pageCount}')),
              IconButton(icon: const Icon(Icons.chevron_right), onPressed: () => c.goToPage(c.pageIndex + 1)),
              IconButton(tooltip: 'Add page', icon: const Icon(Icons.add), onPressed: c.addPage),
            ]),
          ),
        );
      },
    );
  }

  StrokeStyle _with(StrokeStyle s, {PenType? pen, double? widthMm, int? color}) => StrokeStyle(
      tool: s.tool,
      pen: pen ?? s.pen,
      colorArgb: color ?? s.colorArgb,
      widthMm: widthMm ?? s.widthMm,
      pressureEnabled: s.pressureEnabled,
      tiltEnabled: s.tiltEnabled,
      smoothing: s.smoothing);
}
