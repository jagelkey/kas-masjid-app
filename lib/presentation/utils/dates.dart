import 'package:intl/intl.dart';

// Built per call: the locale data is loaded at start-up, after top-level
// finals could already have been touched.
String _f(String pattern, DateTime d) => DateFormat(pattern, 'id').format(d);

/// "Selasa, 22 Desember 2026"
String fullDate(DateTime d) => _f('EEEE, d MMMM yyyy', d);

/// "Selasa, 22 Des"
String dayLabel(DateTime d) => _f('EEEE, d MMM', d);

/// "22 Des 2026"
String shortDate(DateTime d) => _f('d MMM yyyy', d);

/// "22 Des"
String dayMonth(DateTime d) => _f('d MMM', d);

/// "Desember 2026"
String monthYear(DateTime d) => _f('MMMM yyyy', d);

/// "Desember"
String monthName(DateTime d) => _f('MMMM', d);

/// "Des"
String monthShort(DateTime d) => _f('MMM', d);

/// "19.30"
String clock(DateTime d) => _f('HH.mm', d);

DateTime dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

bool sameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

/// Heading of a day group: "Hari ini", "Kemarin", else the date (with the year
/// once it is not the current one).
String relativeDay(DateTime d) {
  final today = dateOnly(DateTime.now());
  if (sameDay(d, today)) return 'Hari ini, ${dayMonth(d)}';
  if (sameDay(d, DateTime(today.year, today.month, today.day - 1))) {
    return 'Kemarin, ${dayMonth(d)}';
  }
  return d.year == today.year ? dayLabel(d) : _f('EEEE, d MMM yyyy', d);
}

/// "Selasa"
String weekday(DateTime d) => _f('EEEE', d);
