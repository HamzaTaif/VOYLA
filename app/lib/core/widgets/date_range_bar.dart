import 'package:flutter/material.dart';
import '../format/labels.dart';
import '../theme/viola_theme.dart';

/// A date range in café business dates (`YYYY-MM-DD`, PKT) plus how it was chosen.
class DateRangeValue {
  final String from;
  final String to;
  final String preset; // today | 7d | 30d | custom

  const DateRangeValue(this.from, this.to, this.preset);

  factory DateRangeValue.today() {
    final t = todayPkt();
    return DateRangeValue(t, t, 'today');
  }

  factory DateRangeValue.lastDays(int days) {
    final t = todayPkt();
    return DateRangeValue(shiftDay(t, -(days - 1)), t, days == 7 ? '7d' : '30d');
  }

  bool get isSingleDay => from == to;

  String get label {
    if (preset == 'today') return 'Today, ${formatDayShort(from)}';
    if (isSingleDay) return formatDay(from);
    final sameYear = from.length >= 4 && to.length >= 4 && from.substring(0, 4) == to.substring(0, 4);
    return '${sameYear ? formatDayTiny(from) : formatDay(from)} to ${formatDay(to)}';
  }

  String get query => 'from_date=$from&to_date=$to';
}

/// Today / Last 7 days / Last 30 days / Custom. The selected range is always written out in text.
class DateRangeBar extends StatelessWidget {
  final DateRangeValue value;
  final ValueChanged<DateRangeValue> onChanged;
  final bool showToday;

  const DateRangeBar({super.key, required this.value, required this.onChanged, this.showToday = true});

  Future<void> _pickCustom(BuildContext context) async {
    final today = DateTime.tryParse(todayPkt()) ?? DateTime.now();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(today.year - 3),
      lastDate: today,
      initialDateRange: DateTimeRange(
        start: DateTime.tryParse(value.from) ?? today,
        end: DateTime.tryParse(value.to) ?? today,
      ),
      helpText: 'Choose dates',
      saveText: 'Apply',
    );
    if (picked == null) return;
    String ymd(DateTime d) =>
        '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    onChanged(DateRangeValue(ymd(picked.start), ymd(picked.end), 'custom'));
  }

  @override
  Widget build(BuildContext context) {
    Widget choice(String label, String id, VoidCallback onTap, {IconData? icon}) {
      final selected = value.preset == id;
      final style = OutlinedButton.styleFrom(
        minimumSize: const Size(48, 48),
        padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s16),
        backgroundColor: selected ? ViolaColors.primaryTint : ViolaColors.surface,
        foregroundColor: selected ? ViolaColors.primary : ViolaColors.ink,
        side: BorderSide(
          color: selected ? ViolaColors.primary : ViolaColors.borderStrong,
          width: selected ? 1.5 : 1,
        ),
      );
      return Semantics(
        selected: selected,
        button: true,
        label: '$label${selected ? ', selected' : ''}',
        child: ExcludeSemantics(
          child: icon != null
              ? OutlinedButton.icon(
                  style: style,
                  onPressed: onTap,
                  icon: Icon(icon, size: 18),
                  label: Text(label),
                )
              : OutlinedButton(
                  style: style,
                  onPressed: onTap,
                  child: Text(label),
                ),
        ),
      );
    }

    return Wrap(
      spacing: ViolaSpace.s8,
      runSpacing: ViolaSpace.s8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (showToday) choice('Today', 'today', () => onChanged(DateRangeValue.today())),
        choice('7 days', '7d', () => onChanged(DateRangeValue.lastDays(7))),
        choice('30 days', '30d', () => onChanged(DateRangeValue.lastDays(30))),
        choice('Custom', 'custom', () => _pickCustom(context), icon: Icons.date_range_outlined),
      ],
    );
  }
}
