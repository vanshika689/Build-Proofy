import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import '../../core/design/app_theme.dart';

class TimezoneChoice {
  const TimezoneChoice(this.name, this.offset);

  final String name;
  final Duration offset;

  String get label => name.replaceAll('_', ' ');

  String get offsetLabel {
    final minutes = offset.inMinutes.abs();
    final sign = offset.isNegative ? '-' : '+';
    final hours = (minutes ~/ 60).toString().padLeft(2, '0');
    final rest = (minutes % 60).toString().padLeft(2, '0');
    return 'UTC$sign$hours:$rest';
  }
}

// Region zones from the IANA database, with today's offset
final timezoneChoicesProvider = Provider<List<TimezoneChoice>>((ref) {
  tzdata.initializeTimeZones();
  final names =
      tz.timeZoneDatabase.locations.keys
          .where((name) => name.contains('/') && !name.startsWith('Etc/'))
          .toList()
        ..add('UTC')
        ..sort();
  return [
    for (final name in names)
      TimezoneChoice(
        name,
        // The package keeps UTC apart from the named zones
        name == 'UTC'
            ? Duration.zero
            : tz.TZDateTime.now(tz.getLocation(name)).timeZoneOffset,
      ),
  ];
});

List<TimezoneChoice> filterTimezones(List<TimezoneChoice> all, String query) {
  final words = query
      .toLowerCase()
      .split(RegExp(r'[\s_/]+'))
      .where((word) => word.isNotEmpty)
      .toList();
  if (words.isEmpty) return all;
  return [
    for (final choice in all)
      if (words.every(
        (word) =>
            choice.name.toLowerCase().contains(word) ||
            choice.offsetLabel.toLowerCase().contains(word),
      ))
        choice,
  ];
}

// Returns the chosen zone, or null when the sheet is closed
Future<String?> pickTimezone(BuildContext context, String? current) =>
    showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _TimezoneSheet(current: current),
    );

class _TimezoneSheet extends ConsumerStatefulWidget {
  const _TimezoneSheet({required this.current});

  final String? current;

  @override
  ConsumerState<_TimezoneSheet> createState() => _TimezoneSheetState();
}

class _TimezoneSheetState extends ConsumerState<_TimezoneSheet> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final choices = filterTimezones(
      ref.watch(timezoneChoicesProvider),
      _search.text,
    );
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.85,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              Spacing.md,
              Spacing.md,
              Spacing.md,
              Spacing.sm,
            ),
            child: TextField(
              controller: _search,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'Search time zones',
                hintText: 'City, region or UTC+05:30',
                prefixIcon: Icon(Icons.search),
              ),
              onChanged: (_) => setState(() {}),
            ),
          ),
          Expanded(
            child: choices.isEmpty
                ? const Center(child: Text('No time zone matches.'))
                : ListView.builder(
                    itemCount: choices.length,
                    itemBuilder: (context, index) {
                      final choice = choices[index];
                      final selected = choice.name == widget.current;
                      return ListTile(
                        title: Text(choice.label),
                        subtitle: Text(choice.offsetLabel),
                        selected: selected,
                        trailing: selected ? const Icon(Icons.check) : null,
                        onTap: () => Navigator.of(context).pop(choice.name),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
