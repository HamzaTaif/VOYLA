import 'package:flutter/material.dart';
import '../../core/theme/viola_theme.dart';
import '../../core/widgets/common_widgets.dart';

/// One selectable section inside a screen (for example "Waste" inside Stock).
class SectionOption {
  final String id;
  final String label;
  final IconData icon;
  const SectionOption(this.id, this.label, this.icon);
}

/// Lays out a screen's sections with a compact local selector:
/// a small left list when there is room, and a labelled dropdown on phones and narrow windows.
/// Replaces long tab strips. The [child] is the body of the selected section.
class SectionLayout extends StatelessWidget {
  final List<SectionOption> options;
  final String selectedId;
  final ValueChanged<String> onChanged;
  final Widget child;
  final String label;

  const SectionLayout({
    super.key,
    required this.options,
    required this.selectedId,
    required this.onChanged,
    required this.child,
    this.label = 'Section',
  });

  @override
  Widget build(BuildContext context) {
    final gutter = pageGutter(context);
    return LayoutBuilder(
      builder: (context, c) {
        final wide = c.maxWidth >= 760;
        if (wide) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 208,
                decoration: const BoxDecoration(
                  border: Border(right: BorderSide(color: ViolaColors.border)),
                ),
                child: ListView(
                  padding: EdgeInsets.fromLTRB(gutter, ViolaSpace.s8, ViolaSpace.s8, ViolaSpace.s16),
                  children: [
                    for (final o in options)
                      _SectionTile(option: o, selected: o.id == selectedId, onTap: () => onChanged(o.id)),
                  ],
                ),
              ),
              Expanded(child: child),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(gutter, ViolaSpace.s8, gutter, ViolaSpace.s8),
              child: DropdownButtonFormField<String>(
                key: ValueKey('section-$selectedId'),
                initialValue: selectedId,
                isExpanded: true,
                decoration: InputDecoration(labelText: label),
                items: [
                  for (final o in options)
                    DropdownMenuItem(
                      value: o.id,
                      child: Row(
                        children: [
                          Icon(o.icon, size: 20, color: ViolaColors.muted),
                          const SizedBox(width: ViolaSpace.s12),
                          Expanded(child: Text(o.label, overflow: TextOverflow.ellipsis)),
                        ],
                      ),
                    ),
                ],
                onChanged: (v) {
                  if (v != null) onChanged(v);
                },
              ),
            ),
            Expanded(child: child),
          ],
        );
      },
    );
  }
}

class _SectionTile extends StatelessWidget {
  final SectionOption option;
  final bool selected;
  final VoidCallback onTap;
  const _SectionTile({required this.option, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: ViolaSpace.s4),
      child: Semantics(
        button: true,
        selected: selected,
        label: option.label,
        child: Material(
          color: selected ? ViolaColors.primaryTint : Colors.transparent,
          borderRadius: BorderRadius.circular(ViolaRadius.md),
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(ViolaRadius.md),
            focusColor: ViolaColors.primaryBorder,
            hoverColor: ViolaColors.surfaceSubtle,
            child: Container(
              constraints: const BoxConstraints(minHeight: 48),
              padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s12, vertical: ViolaSpace.s8),
              child: Row(
                children: [
                  Icon(option.icon, size: 20, color: selected ? ViolaColors.primary : ViolaColors.muted),
                  const SizedBox(width: ViolaSpace.s12),
                  Expanded(
                    child: Text(
                      option.label,
                      style: selected
                          ? ViolaType.body14Semi.copyWith(color: ViolaColors.primary)
                          : ViolaType.body14,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
