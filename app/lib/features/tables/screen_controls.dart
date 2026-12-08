import 'dart:async';
import 'package:flutter/material.dart';
import '../../core/theme/viola_theme.dart';
import '../../core/widgets/common_widgets.dart';

/// Plain-language text for an exception thrown by the API client.
String errorText(Object e) {
  if (e is TimeoutException) {
    return 'The server took too long to answer. Check the connection and try again.';
  }
  final s = e.toString();
  if (s.startsWith('ClientException') || s.contains('SocketException')) {
    return 'Cannot reach the server. Check the connection and try again.';
  }
  return s.isEmpty ? 'Something went wrong. Please try again.' : s;
}

/// One choice in a [ViolaSectionSelector].
class SectionOption<T> {
  final T id;
  final String label;
  final int? count;
  const SectionOption(this.id, this.label, {this.count});
}

/// Labeled segmented selector. On phones it can be shown as a labeled dropdown
/// instead (for many or long options) so nothing is clipped or scrolled sideways.
class ViolaSectionSelector<T> extends StatelessWidget {
  final List<SectionOption<T>> options;
  final T value;
  final ValueChanged<T> onChanged;
  final String label;

  /// Use a dropdown on phones (good for 4+ options).
  final bool dropdownOnPhone;

  /// Show label and count on two lines (phone, three short options).
  final bool stacked;

  const ViolaSectionSelector({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
    this.label = 'View',
    this.dropdownOnPhone = false,
    this.stacked = false,
  });

  @override
  Widget build(BuildContext context) {
    final phone = isPhoneWidth(context);
    if (phone && dropdownOnPhone) {
      return DropdownButtonFormField<T>(
        key: ValueKey('sel-$label-$value'),
        initialValue: value,
        isExpanded: true,
        decoration: InputDecoration(labelText: label),
        items: options
            .map((o) => DropdownMenuItem<T>(
                  value: o.id,
                  child: Text(o.count == null ? o.label : '${o.label} (${o.count})'),
                ))
            .toList(),
        onChanged: (v) {
          if (v != null) onChanged(v);
        },
      );
    }
    final segments = options.map((o) {
      final Widget text;
      if (stacked && o.count != null) {
        text = Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(o.label, maxLines: 1, overflow: TextOverflow.ellipsis),
            Text('${o.count}', style: ViolaType.amount16(color: ViolaColors.ink)),
          ],
        );
      } else {
        text = Text(
          o.count == null ? o.label : '${o.label} ${o.count}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        );
      }
      return ButtonSegment<T>(value: o.id, label: text);
    }).toList();
    return SegmentedButton<T>(
      showSelectedIcon: false,
      segments: segments,
      selected: {value},
      onSelectionChanged: (s) => onChanged(s.first),
      style: ButtonStyle(
        minimumSize: WidgetStatePropertyAll(Size(0, stacked ? 56 : 48)),
        padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: ViolaSpace.s8)),
        textStyle: const WidgetStatePropertyAll(ViolaType.body14Semi),
        backgroundColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? ViolaColors.primaryTint : ViolaColors.surface,
        ),
        foregroundColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? ViolaColors.primary : ViolaColors.ink,
        ),
        side: const WidgetStatePropertyAll(BorderSide(color: ViolaColors.borderStrong)),
      ),
    );
  }
}

/// Opens a [ViolaFormDialog]; resolves to true when the form was saved.
Future<bool> showViolaForm(
  BuildContext context, {
  required String title,
  String? subtitle,
  String? confirmLabel,
  String cancelLabel = 'Cancel',
  bool fullScreenOnPhone = false,
  double maxWidth = 480,
  required Widget Function(BuildContext context, VoidCallback refresh, Future<void> Function() submit) builder,
  Future<String?> Function()? onSubmit,
}) async {
  final ok = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => ViolaFormDialog(
      title: title,
      subtitle: subtitle,
      confirmLabel: confirmLabel,
      cancelLabel: cancelLabel,
      fullScreenOnPhone: fullScreenOnPhone,
      maxWidth: maxWidth,
      builder: builder,
      onSubmit: onSubmit,
    ),
  );
  return ok == true;
}

/// Dialog for a form. [onSubmit] returns an error message to show inside the dialog,
/// or null when the data was saved (the dialog then closes). With no [confirmLabel]
/// it is a read-only dialog with a Close button.
class ViolaFormDialog extends StatefulWidget {
  final String title;
  final String? subtitle;
  final String? confirmLabel;
  final String cancelLabel;
  final bool fullScreenOnPhone;
  final double maxWidth;
  final Widget Function(BuildContext context, VoidCallback refresh, Future<void> Function() submit) builder;
  final Future<String?> Function()? onSubmit;

  const ViolaFormDialog({
    super.key,
    required this.title,
    this.subtitle,
    this.confirmLabel,
    this.cancelLabel = 'Cancel',
    this.fullScreenOnPhone = false,
    this.maxWidth = 480,
    required this.builder,
    this.onSubmit,
  });

  @override
  State<ViolaFormDialog> createState() => _ViolaFormDialogState();
}

class _ViolaFormDialogState extends State<ViolaFormDialog> {
  bool _busy = false;
  String? _error;

  Future<void> _submit() async {
    if (_busy || widget.onSubmit == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    String? err;
    try {
      err = await widget.onSubmit!();
    } catch (e) {
      err = errorText(e);
    }
    if (!mounted) return;
    if (err == null) {
      Navigator.of(context).pop(true);
    } else {
      setState(() {
        _busy = false;
        _error = err;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final phone = isPhoneWidth(context);
    final full = phone && widget.fullScreenOnPhone;
    final hasConfirm = widget.confirmLabel != null && widget.onSubmit != null;

    final header = Padding(
      padding: const EdgeInsets.fromLTRB(ViolaSpace.s24, ViolaSpace.s16, ViolaSpace.s8, ViolaSpace.s8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: ViolaSpace.s8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(header: true, child: Text(widget.title, style: ViolaType.title20)),
                  if (widget.subtitle != null) ...[
                    const SizedBox(height: ViolaSpace.s4),
                    Text(widget.subtitle!, style: ViolaType.body14.copyWith(color: ViolaColors.muted)),
                  ],
                ],
              ),
            ),
          ),
          IconButton(
            tooltip: 'Close',
            onPressed: _busy ? null : () => Navigator.of(context).pop(false),
            icon: const Icon(Icons.close_outlined),
          ),
        ],
      ),
    );

    final body = SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(ViolaSpace.s24, ViolaSpace.s8, ViolaSpace.s24, ViolaSpace.s16),
      child: widget.builder(context, () => setState(() {}), _submit),
    );

    final errorBox = _error == null
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.fromLTRB(ViolaSpace.s24, 0, ViolaSpace.s24, ViolaSpace.s8),
            child: Container(
              padding: const EdgeInsets.all(ViolaSpace.s12),
              decoration: BoxDecoration(
                color: ViolaColors.dangerBg,
                borderRadius: BorderRadius.circular(ViolaRadius.md),
                border: Border.all(color: ViolaColors.dangerBorder),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.error_outline, size: 20, color: ViolaColors.danger),
                  const SizedBox(width: ViolaSpace.s8),
                  Expanded(
                    child: Text(_error!, style: ViolaType.body14Semi.copyWith(color: ViolaColors.danger)),
                  ),
                ],
              ),
            ),
          );

    final actions = Container(
      padding: const EdgeInsets.fromLTRB(ViolaSpace.s24, ViolaSpace.s12, ViolaSpace.s24, ViolaSpace.s16),
      decoration: const BoxDecoration(border: Border(top: BorderSide(color: ViolaColors.border))),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          if (hasConfirm) ...[
            OutlinedButton(
              onPressed: _busy ? null : () => Navigator.of(context).pop(false),
              child: Text(widget.cancelLabel),
            ),
            const SizedBox(width: ViolaSpace.s8),
            ElevatedButton(
              onPressed: _busy ? null : _submit,
              child: _busy
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2, color: ViolaColors.muted),
                    )
                  : Text(widget.confirmLabel!),
            ),
          ] else
            ElevatedButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Close'),
            ),
        ],
      ),
    );

    final column = Column(
      mainAxisSize: full ? MainAxisSize.max : MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        header,
        const Divider(),
        Flexible(fit: full ? FlexFit.tight : FlexFit.loose, child: body),
        errorBox,
        actions,
      ],
    );

    if (full) {
      return Dialog.fullscreen(child: SafeArea(child: column));
    }
    return Dialog(
      insetPadding: const EdgeInsets.all(ViolaSpace.s16),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: widget.maxWidth),
        child: column,
      ),
    );
  }
}
