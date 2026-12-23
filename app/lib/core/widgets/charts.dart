import 'package:flutter/material.dart';
import '../format/labels.dart';
import '../theme/viola_theme.dart';

/// One bar in [BarChart]. `label` is the readable name (also used for screen readers).
class ChartPoint {
  final String key;
  final String label; // axis label, e.g. "2 PM" or "7 Dec"
  final String
      detail; // full label for the selection strip, e.g. "2 PM - 3 PM" or "Mon 7 Dec"
  final int valuePaisa;
  final int count;

  const ChartPoint({
    required this.key,
    required this.label,
    required this.detail,
    required this.valuePaisa,
    required this.count,
  });
}

/// Real-data column chart built from plain widgets (no placeholder data).
/// Tap a bar, or use the previous/next buttons, to select one; the selection strip
/// under the chart states its exact amount and bill count in text.
class BarChart extends StatelessWidget {
  final List<ChartPoint> points;
  final int? selectedIndex;
  final ValueChanged<int> onSelect;
  final double height;
  final String countLabel; // "bills"

  const BarChart({
    super.key,
    required this.points,
    required this.selectedIndex,
    required this.onSelect,
    this.height = 220,
    this.countLabel = 'bills',
  });

  @override
  Widget build(BuildContext context) {
    final maxVal =
        points.fold<int>(0, (m, p) => p.valuePaisa > m ? p.valuePaisa : m);
    final niceMax = _niceCeil(maxVal);
    final labelEvery = points.length <= 12
        ? 1
        : (points.length <= 16 ? 2 : (points.length <= 31 ? 5 : 10));
    final sel = selectedIndex != null &&
            selectedIndex! >= 0 &&
            selectedIndex! < points.length
        ? points[selectedIndex!]
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: height,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: 56,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(formatCompactPkr(niceMax, prefix: false),
                        style: ViolaType.caption12),
                    Text(formatCompactPkr(niceMax ~/ 2, prefix: false),
                        style: ViolaType.caption12),
                    const Padding(
                      padding: EdgeInsets.only(bottom: 20),
                      child: Text('0', style: ViolaType.caption12),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: ViolaSpace.s8),
              Expanded(
                child: Stack(
                  children: [
                    Positioned.fill(
                      bottom: 20,
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: List.generate(
                          3,
                          (_) =>
                              Container(height: 1, color: ViolaColors.border),
                        ),
                      ),
                    ),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (var i = 0; i < points.length; i++)
                          Expanded(
                            child: _Bar(
                              point: points[i],
                              fraction: niceMax == 0
                                  ? 0
                                  : points[i].valuePaisa / niceMax,
                              selected: i == selectedIndex,
                              showLabel: i % labelEvery == 0,
                              countLabel: countLabel,
                              onTap: () => onSelect(i),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: ViolaSpace.s12),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s4),
          decoration: BoxDecoration(
            color: ViolaColors.surfaceSubtle,
            borderRadius: BorderRadius.circular(ViolaRadius.md),
          ),
          child: Row(
            children: [
              IconButton(
                tooltip: 'Previous',
                onPressed: points.isNotEmpty && (selectedIndex == null || selectedIndex! > 0)
                    ? () => onSelect(selectedIndex == null ? points.length - 1 : selectedIndex! - 1)
                    : null,
                icon: const Icon(Icons.chevron_left_outlined),
              ),
              Expanded(
                child: Center(
                  child: sel == null
                      ? Text('Select a bar to see its sales',
                          style: ViolaType.body14
                              .copyWith(color: ViolaColors.muted))
                      : Padding(
                          padding: const EdgeInsets.symmetric(
                              vertical: ViolaSpace.s8),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(sel.detail,
                                  textAlign: TextAlign.center,
                                  style: ViolaType.body14Semi),
                              Text.rich(
                                TextSpan(
                                  children: [
                                    TextSpan(
                                      text: formatPkr0(sel.valuePaisa),
                                      style: ViolaType.amount14(
                                          color: ViolaColors.primary),
                                    ),
                                    TextSpan(
                                      text:
                                          ' \u2022 ${_countText(sel.count, countLabel)}',
                                      style: ViolaType.body14
                                          .copyWith(color: ViolaColors.muted),
                                    ),
                                  ],
                                ),
                                textAlign: TextAlign.center,
                              ),
                            ],
                          ),
                        ),
                ),
              ),
              IconButton(
                tooltip: 'Next',
                onPressed: points.isNotEmpty && (selectedIndex == null || selectedIndex! < points.length - 1)
                    ? () => onSelect(selectedIndex == null ? 0 : selectedIndex! + 1)
                    : null,
                icon: const Icon(Icons.chevron_right_outlined),
              ),
            ],
          ),
        ),
      ],
    );
  }

  static int _niceCeil(int v) {
    if (v <= 0) return 100000; // empty chart still shows a PKR 1,000 scale
    var step = 100000; // PKR 1,000 in paisa
    while (step < v) {
      step *= 2;
      if (step < v) step = (step * 5) ~/ 2;
    }
    // Round up to 1/2/2.5/5 x 10^n paisa
    final candidates = <int>[];
    var base = 100000;
    while (candidates.isEmpty || candidates.last < v) {
      for (final m in [1, 2, 5]) {
        candidates.add(base * m);
      }
      base *= 10;
    }
    return candidates.firstWhere((c) => c >= v);
  }
}

String formatPkr0(int paisa) {
  final rupees = (paisa / 100).round();
  final s = rupees.abs().toString();
  final buf = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) buf.write(',');
    buf.write(s[i]);
  }
  return '${rupees < 0 ? '-' : ''}PKR $buf';
}

class _Bar extends StatelessWidget {
  final ChartPoint point;
  final double fraction;
  final bool selected;
  final bool showLabel;
  final String countLabel;
  final VoidCallback onTap;

  const _Bar({
    required this.point,
    required this.fraction,
    required this.selected,
    required this.showLabel,
    required this.countLabel,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label:
          '${point.detail}, ${formatPkr0(point.valuePaisa)}, ${_countText(point.count, countLabel)}',
      child: InkWell(
        onTap: onTap,
        child: Column(
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: FractionallySizedBox(
                    heightFactor:
                        point.valuePaisa == 0 ? 0 : fraction.clamp(0.02, 1.0),
                    widthFactor: 1,
                    child: Container(
                      decoration: BoxDecoration(
                        color: selected
                            ? ViolaColors.primary
                            : ViolaColors.primaryBorder,
                        borderRadius: const BorderRadius.vertical(
                            top: Radius.circular(ViolaRadius.sm)),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            SizedBox(
              height: 20,
              child: showLabel
                  ? OverflowBox(
                      maxWidth: 48,
                      child: Text(
                        point.label,
                        maxLines: 1,
                        style: selected
                            ? ViolaType.caption12Semi
                                .copyWith(color: ViolaColors.ink)
                            : ViolaType.caption12,
                      ),
                    )
                  : null,
            ),
          ],
        ),
      ),
    );
  }
}

/// One row of [HorizontalBars].
class BarRow {
  final String label;
  final String? sublabel;
  final int value; // used only for bar length
  final String valueLabel;
  final VoidCallback? onTap;

  const BarRow({
    required this.label,
    this.sublabel,
    required this.value,
    required this.valueLabel,
    this.onTap,
  });
}

/// Horizontal bars with the real item/payment name and total beside each bar.
class HorizontalBars extends StatelessWidget {
  final List<BarRow> rows;
  final double labelWidth;

  const HorizontalBars({super.key, required this.rows, this.labelWidth = 160});

  @override
  Widget build(BuildContext context) {
    final maxV = rows.fold<int>(0, (m, r) => r.value > m ? r.value : m);
    return LayoutBuilder(builder: (context, box) {
      // Narrow panels (phone, or the payment panel next to best sellers) stack the bar under the name.
      final phone = box.maxWidth < 520;
      return Column(
        children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) const Divider(),
            InkWell(
              onTap: rows[i].onTap,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: ViolaSpace.s8),
                  child: phone
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(rows[i].label,
                                      style: ViolaType.body14Semi,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis),
                                ),
                                const SizedBox(width: ViolaSpace.s8),
                                Text(rows[i].valueLabel,
                                    style: ViolaType.amount14()),
                                if (rows[i].onTap != null)
                                  const Icon(Icons.chevron_right_outlined,
                                      size: 18, color: ViolaColors.muted),
                              ],
                            ),
                            const SizedBox(height: ViolaSpace.s4),
                            _bar(rows[i], maxV),
                            if (rows[i].sublabel != null) ...[
                              const SizedBox(height: ViolaSpace.s4),
                              Text(rows[i].sublabel!,
                                  style: ViolaType.caption12),
                            ],
                          ],
                        )
                      : Row(
                          children: [
                            SizedBox(
                              width: labelWidth,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(rows[i].label,
                                      style: ViolaType.body14Semi,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis),
                                  if (rows[i].sublabel != null)
                                    Text(rows[i].sublabel!,
                                        style: ViolaType.caption12),
                                ],
                              ),
                            ),
                            const SizedBox(width: ViolaSpace.s12),
                            Expanded(child: _bar(rows[i], maxV)),
                            const SizedBox(width: ViolaSpace.s12),
                            SizedBox(
                              width: 124,
                              child: Text(rows[i].valueLabel,
                                  textAlign: TextAlign.right,
                                  style: ViolaType.amount14()),
                            ),
                            SizedBox(
                              width: 24,
                              child: rows[i].onTap != null
                                  ? const Icon(Icons.chevron_right_outlined,
                                      size: 18, color: ViolaColors.muted)
                                  : null,
                            ),
                          ],
                        ),
                ),
              ),
            ),
          ],
        ],
      );
    });
  }

  Widget _bar(BarRow r, int maxV) {
    final f = maxV <= 0 ? 0.0 : (r.value / maxV).clamp(0.0, 1.0);
    return SizedBox(
      height: 12,
      child: Stack(
        children: [
          Container(
            decoration: BoxDecoration(
              color: ViolaColors.surfaceSubtle,
              borderRadius: BorderRadius.circular(ViolaRadius.sm),
            ),
          ),
          FractionallySizedBox(
            widthFactor: f == 0 ? 0.0 : f.clamp(0.02, 1.0),
            child: Container(
              decoration: BoxDecoration(
                color: ViolaColors.primary,
                borderRadius: BorderRadius.circular(ViolaRadius.sm),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Date x hour grid: one row per business date, one column per hour. Each cell is
/// shaded by net sales and shows the amount as text; tapping a cell reports its own date and hour.
class HourHeatmap extends StatelessWidget {
  final List<String> dates; // business dates, oldest first
  final List<int> hours;
  final Map<String, Map<int, ({int net, int bills})>> cells;
  final void Function(String date, int hour) onSelect;
  final String? selectedDate;
  final int? selectedHour;

  const HourHeatmap({
    super.key,
    required this.dates,
    required this.hours,
    required this.cells,
    required this.onSelect,
    this.selectedDate,
    this.selectedHour,
  });

  @override
  Widget build(BuildContext context) {
    var maxNet = 0;
    for (final d in cells.values) {
      for (final c in d.values) {
        if (c.net > maxNet) maxNet = c.net;
      }
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        const dateWidth = 96.0;
        const minCellWidth = 44.0;
        final neededWidth = dateWidth + hours.length * minCellWidth;
        final totalWidth = neededWidth > constraints.maxWidth ? neededWidth : constraints.maxWidth;
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SizedBox(
            width: totalWidth,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const SizedBox(width: dateWidth, child: Text('Date', style: ViolaType.caption12Semi)),
                    for (final h in hours)
                      Expanded(
                        child: Center(
                          child: Text(
                            hours.length > 14
                                ? '${h % 12 == 0 ? 12 : h % 12}${h >= 12 ? 'p' : 'a'}'
                                : formatHourShort(h).replaceAll(' ', ''),
                            style: ViolaType.caption12Semi,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: ViolaSpace.s4),
                for (final date in dates)
                  Row(
                    children: [
                      SizedBox(width: dateWidth, child: Text(formatDayShort(date), style: ViolaType.body14Semi)),
                      for (final h in hours) Expanded(child: _cell(context, date, h, cells[date]?[h], maxNet)),
                    ],
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _cell(BuildContext context, String date, int hour,
      ({int net, int bills})? c, int maxNet) {
    final has = c != null && c.net != 0;
    final t = has && maxNet > 0 ? (c.net / maxNet).clamp(0.0, 1.0) : 0.0;
    final selected = date == selectedDate && hour == selectedHour;
    final fill = has
        ? Color.lerp(ViolaColors.primaryTint, const Color(0xFF7FB898), t)!
        : ViolaColors.surfaceSubtle;
    return Semantics(
      button: has,
      label: has
          ? '${formatDay(date)}, ${formatHourWindow(hour)}, ${formatPkr0(c.net)}, ${billCount(c.bills)}'
          : '${formatDay(date)}, ${formatHourWindow(hour)}, no sales',
      child: InkWell(
        onTap: has ? () => onSelect(date, hour) : null,
        child: Container(
          height: 36,
          margin: const EdgeInsets.all(1),
          decoration: BoxDecoration(
            color: fill,
            borderRadius: BorderRadius.circular(ViolaRadius.sm),
            border:
                selected ? Border.all(color: ViolaColors.ink, width: 2) : null,
          ),
          alignment: Alignment.center,
          child: has
              ? Text(
                  formatCompactPkr(c.net, prefix: false),
                  maxLines: 1,
                  style:
                      ViolaType.caption12Semi.copyWith(color: ViolaColors.ink),
                )
              : null,
        ),
      ),
    );
  }
}

String _countText(int n, String label) =>
    '$n ${n == 1 && label.endsWith('s') ? label.substring(0, label.length - 1) : label}';
