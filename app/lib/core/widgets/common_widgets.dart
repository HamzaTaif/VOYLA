import 'dart:async';
import 'package:flutter/material.dart';
import 'package:viola_shared/viola_shared.dart';
import '../theme/viola_theme.dart';

/// Plain-language error message for any API, network, or validation exception.
String friendlyError(Object e) {
  if (e is TimeoutException) {
    return 'The server took too long to answer. Please try again in a moment.';
  }
  var s = e.toString().trim();
  if (s.startsWith('Exception:')) {
    s = s.substring('Exception:'.length).trim();
  }
  if (s.startsWith('ClientException') ||
      s.contains('SocketException') ||
      s.contains('XMLHttpRequest') ||
      s.contains('Failed to fetch') ||
      s.contains('Connection refused') ||
      s.contains('HandshakeException')) {
    return 'Cannot reach the server. Check your internet connection or server address and try again.';
  }
  if (s.startsWith('FormatException')) {
    return 'Received an unexpected reply from the server. Please try again.';
  }
  return s.isEmpty ? 'Something went wrong. Please try again.' : s;
}

String formatPkr(dynamic paisa, {bool showDecimals = false}) {
  final p = paisa is int ? paisa : int.tryParse(paisa?.toString() ?? '0') ?? 0;
  return Money(p).format(showDecimals: showDecimals);
}

int toInt(dynamic v, [int fallback = 0]) {
  if (v == null) return fallback;
  if (v is int) return v;
  if (v is num) return v.round();
  return int.tryParse(v.toString()) ?? fallback;
}

double toDouble(dynamic v, [double fallback = 0]) {
  if (v == null) return fallback;
  if (v is double) return v;
  if (v is num) return v.toDouble();
  return double.tryParse(v.toString()) ?? fallback;
}

void showToast(BuildContext context, String message, {bool isError = false}) {
  if (!context.mounted) return;
  final clean = isError && (message.startsWith('Exception:') || message.contains('SocketException') || message.startsWith('ClientException'))
      ? friendlyError(message)
      : message;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Row(
          children: [
            Icon(
              isError ? Icons.error_outline : Icons.check_circle_outline,
              color: Colors.white,
              size: 18,
            ),
            const SizedBox(width: ViolaSpace.s8),
            Expanded(
              child: Text(clean, style: ViolaType.body14Semi.copyWith(color: Colors.white)),
            ),
          ],
        ),
        showCloseIcon: true,
        closeIconColor: Colors.white70,
        backgroundColor: isError ? ViolaColors.danger : ViolaColors.ink,
        duration: Duration(seconds: isError ? 5 : 3),
      ),
    );
}

/// Page gutter: 24 on desktop, 16 on phones.
double pageGutter(BuildContext context) =>
    MediaQuery.of(context).size.width >= 720 ? ViolaSpace.s24 : ViolaSpace.s16;

bool isPhoneWidth(BuildContext context) => MediaQuery.of(context).size.width < 720;

/// Page title row used at the top of every screen: one clear title, an optional
/// one-line subtitle, ONE obvious main action, and optional quieter actions.
class PageHeader extends StatelessWidget {
  final String title;
  final String? subtitle;
  final Widget? primaryAction;
  final List<Widget> actions;

  const PageHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.primaryAction,
    this.actions = const [],
  });

  @override
  Widget build(BuildContext context) {
    final phone = isPhoneWidth(context);
    final titleBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          header: true,
          child: Text(title, style: phone ? ViolaType.title20 : ViolaType.heading24),
        ),
        if (subtitle != null && subtitle!.isNotEmpty) ...[
          const SizedBox(height: ViolaSpace.s4),
          Text(subtitle!, style: ViolaType.body14.copyWith(color: ViolaColors.muted)),
        ],
      ],
    );
    final buttons = <Widget>[...actions, if (primaryAction != null) primaryAction!];
    if (buttons.isEmpty) return titleBlock;
    if (phone) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          titleBlock,
          const SizedBox(height: ViolaSpace.s12),
          Wrap(spacing: ViolaSpace.s8, runSpacing: ViolaSpace.s8, children: buttons),
        ],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(child: titleBlock),
        const SizedBox(width: ViolaSpace.s16),
        Wrap(spacing: ViolaSpace.s8, runSpacing: ViolaSpace.s8, children: buttons),
      ],
    );
  }
}

/// Branded VOILA logo badge rendered from `assets/images/voila.jpg`.
class ViolaLogo extends StatelessWidget {
  final double size;
  final double radius;

  const ViolaLogo({super.key, this.size = 44, this.radius = ViolaRadius.md});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: ViolaColors.surface,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: ViolaColors.border),
        boxShadow: const [
          BoxShadow(color: Color(0x0A1A1E2E), blurRadius: 8, offset: Offset(0, 2)),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular((radius - 1).clamp(0, radius)),
        child: Image.asset(
          'assets/images/voila.jpg',
          fit: BoxFit.cover,
          filterQuality: FilterQuality.medium,
          errorBuilder: (_, __, ___) => Icon(
            Icons.storefront_outlined,
            color: ViolaColors.primary,
            size: size * 0.52,
          ),
        ),
      ),
    );
  }
}

/// Crisp bordered panel with subtle elevation and an optional heading row.
class ViolaPanel extends StatelessWidget {
  final String? title;
  final Widget? trailing;
  final Widget child;
  final EdgeInsetsGeometry padding;

  const ViolaPanel({
    super.key,
    this.title,
    this.trailing,
    required this.child,
    this.padding = const EdgeInsets.all(ViolaSpace.s16),
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: ViolaColors.surface,
        borderRadius: BorderRadius.circular(ViolaRadius.lg),
        border: Border.all(color: ViolaColors.border),
        boxShadow: const [
          BoxShadow(color: Color(0x071A1E2E), blurRadius: 10, offset: Offset(0, 2)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (title != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(ViolaSpace.s16, ViolaSpace.s12, ViolaSpace.s16, ViolaSpace.s8),
              child: Row(
                children: [
                  Expanded(child: Text(title!, style: ViolaType.body16Bold)),
                  if (trailing != null) ...[
                    const SizedBox(width: ViolaSpace.s8),
                    Flexible(child: trailing!),
                  ],
                ],
              ),
            ),
          if (title != null) const Divider(),
          Padding(padding: padding, child: child),
        ],
      ),
    );
  }
}

/// Convenience card widget matching ViolaPanel styling for enterprise panels.
class ViolaCard extends StatelessWidget {
  final String? title;
  final String? subtitle;
  final Widget? trailing;
  final Widget child;
  final EdgeInsetsGeometry padding;

  const ViolaCard({
    super.key,
    this.title,
    this.subtitle,
    this.trailing,
    required this.child,
    this.padding = const EdgeInsets.all(ViolaSpace.s16),
  });

  @override
  Widget build(BuildContext context) {
    final hasHeader = title != null || subtitle != null || trailing != null;
    return Container(
      decoration: BoxDecoration(
        color: ViolaColors.surface,
        borderRadius: BorderRadius.circular(ViolaRadius.lg),
        border: Border.all(color: ViolaColors.border),
        boxShadow: const [
          BoxShadow(color: Color(0x071A1E2E), blurRadius: 10, offset: Offset(0, 2)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (hasHeader)
            Padding(
              padding: const EdgeInsets.fromLTRB(ViolaSpace.s16, ViolaSpace.s12, ViolaSpace.s16, ViolaSpace.s8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (title != null) Text(title!, style: ViolaType.body16Bold),
                        if (subtitle != null && subtitle!.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(subtitle!, style: ViolaType.caption12.copyWith(color: ViolaColors.muted)),
                        ],
                      ],
                    ),
                  ),
                  if (trailing != null) ...[
                    const SizedBox(width: ViolaSpace.s8),
                    Flexible(child: trailing!),
                  ],
                ],
              ),
            ),
          if (hasHeader) const Divider(height: 1),
          Padding(padding: padding, child: child),
        ],
      ),
    );
  }
}

/// Consistent status badge showing both clear text label and subtle semantic border/tint.
class StatusPill extends StatelessWidget {
  final String label;
  final Color fg;
  final Color bg;
  final Color borderColor;

  const StatusPill({
    super.key,
    required this.label,
    required this.fg,
    required this.bg,
    required this.borderColor,
  });

  factory StatusPill.fromStatus(String status) {
    final s = status.toLowerCase();
    final clean = status.replaceAll('_', ' ').trim();
    final formatted = clean.isEmpty
        ? 'Status'
        : clean
            .split(' ')
            .map((w) => w.isEmpty ? '' : '${w[0].toUpperCase()}${w.substring(1).toLowerCase()}')
            .join(' ');

    if ([
      'completed',
      'submitted',
      'paid',
      'ready',
      'served',
      'available',
      'printed',
      'resolved',
      'clocked_in',
      'balanced',
      'seated',
      'kpra submitted',
    ].contains(s)) {
      return StatusPill(
        label: formatted,
        fg: ViolaColors.success,
        bg: ViolaColors.successBg,
        borderColor: ViolaColors.successBorder,
      );
    }
    if ([
      'failed',
      'voided',
      'refunded',
      'sold_out',
      'low_stock',
      'overdue',
      'duplicate',
      'open_conflict',
      'kpra failed',
    ].contains(s)) {
      return StatusPill(
        label: formatted,
        fg: ViolaColors.danger,
        bg: ViolaColors.dangerBg,
        borderColor: ViolaColors.dangerBorder,
      );
    }
    if ([
      'pending',
      'pending_review',
      'preparing',
      'held',
      'partially_paid',
      'partially_refunded',
      'reserved',
      'waiting',
      'kpra pending',
    ].contains(s)) {
      return StatusPill(
        label: formatted,
        fg: ViolaColors.warning,
        bg: ViolaColors.warningBg,
        borderColor: ViolaColors.warningBorder,
      );
    }
    return StatusPill(
      label: formatted,
      fg: ViolaColors.ink,
      bg: ViolaColors.surfaceSubtle,
      borderColor: ViolaColors.border,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s8, vertical: ViolaSpace.s4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(ViolaRadius.sm),
        border: Border.all(color: borderColor, width: 1),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: ViolaType.caption12Semi.copyWith(color: fg),
      ),
    );
  }
}

/// Flat, high-contrast metric card aligned to 4-point spacing and tabular numbers.
class KpiCard extends StatelessWidget {
  final String title;
  final String value;
  final String? subtitle;
  final IconData icon;
  final Color accent;
  final VoidCallback? onTap;

  const KpiCard({
    super.key,
    required this.title,
    required this.value,
    this.subtitle,
    required this.icon,
    this.accent = ViolaColors.primary,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final content = Container(
      padding: const EdgeInsets.all(ViolaSpace.s16),
      decoration: BoxDecoration(
        color: ViolaColors.surface,
        borderRadius: BorderRadius.circular(ViolaRadius.md),
        border: Border.all(color: ViolaColors.border, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: accent, size: 20),
              const SizedBox(width: ViolaSpace.s8),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ViolaType.body14Semi.copyWith(color: ViolaColors.muted),
                ),
              ),
              if (onTap != null)
                const Icon(Icons.chevron_right_outlined, size: 18, color: ViolaColors.subtle),
            ],
          ),
          const SizedBox(height: ViolaSpace.s8),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: ViolaType.amount24(color: ViolaColors.ink),
          ),
          if (subtitle != null && subtitle!.isNotEmpty) ...[
            const SizedBox(height: ViolaSpace.s4),
            Text(
              subtitle!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: ViolaType.caption12.copyWith(color: ViolaColors.muted),
            ),
          ],
        ],
      ),
    );

    if (onTap == null) return content;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(ViolaRadius.md),
      child: content,
    );
  }
}

/// Clear empty state for any list or report with zero rows.
class EmptyStatePanel extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;

  const EmptyStatePanel({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.actionLabel,
    this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Container(
          padding: const EdgeInsets.all(ViolaSpace.s24),
          decoration: BoxDecoration(
            color: ViolaColors.surface,
            borderRadius: BorderRadius.circular(ViolaRadius.md),
            border: Border.all(color: ViolaColors.border),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 32, color: ViolaColors.muted),
              const SizedBox(height: ViolaSpace.s12),
              Text(title, style: ViolaType.body16Bold, textAlign: TextAlign.center),
              const SizedBox(height: ViolaSpace.s4),
              Text(message, style: ViolaType.body14.copyWith(color: ViolaColors.muted), textAlign: TextAlign.center),
              if (actionLabel != null && onAction != null) ...[
                const SizedBox(height: ViolaSpace.s16),
                OutlinedButton(onPressed: onAction, child: Text(actionLabel!)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Clear error panel with explicit Retry button whenever a backend request fails.
class ErrorRetryPanel extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;

  const ErrorRetryPanel({super.key, required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Container(
          padding: const EdgeInsets.all(ViolaSpace.s24),
          decoration: BoxDecoration(
            color: ViolaColors.dangerBg,
            borderRadius: BorderRadius.circular(ViolaRadius.md),
            border: Border.all(color: ViolaColors.dangerBorder),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline, size: 32, color: ViolaColors.danger),
              const SizedBox(height: ViolaSpace.s12),
              Text('Could not load data', style: ViolaType.body16Bold.copyWith(color: ViolaColors.danger)),
              const SizedBox(height: ViolaSpace.s4),
              Text(message, style: ViolaType.body14.copyWith(color: ViolaColors.ink), textAlign: TextAlign.center),
              const SizedBox(height: ViolaSpace.s16),
              ElevatedButton.icon(
                onPressed: onRetry,
                icon: const Icon(Icons.refresh_outlined, size: 18),
                label: const Text('Retry'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Flat table header row with readable column titles and thin bottom divider.
class ViolaTableHeader extends StatelessWidget {
  final List<Widget> children;

  const ViolaTableHeader({super.key, required this.children});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s16, vertical: ViolaSpace.s12),
      decoration: const BoxDecoration(
        color: ViolaColors.surfaceSubtle,
        border: Border(
          top: BorderSide(color: ViolaColors.border),
          bottom: BorderSide(color: ViolaColors.border),
        ),
      ),
      child: Row(children: children),
    );
  }
}

