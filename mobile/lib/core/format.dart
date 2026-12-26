import 'package:intl/intl.dart';

import 'data/task_models.dart';

DateTime dayOf(DateTime time) => DateTime(time.year, time.month, time.day);

// Counted by calendar day, so a clock change does not move a date
int daysBetween(DateTime from, DateTime to) => DateTime.utc(
  to.year,
  to.month,
  to.day,
).difference(DateTime.utc(from.year, from.month, from.day)).inDays;

String formatDay(DateTime time, {DateTime? now}) =>
    switch (daysBetween(now ?? DateTime.now(), time)) {
      0 => 'Today',
      1 => 'Tomorrow',
      -1 => 'Yesterday',
      _ => DateFormat(
        time.year == (now ?? DateTime.now()).year ? 'EEE, d MMM' : 'd MMM y',
      ).format(time),
    };

String formatTime(DateTime time) => DateFormat.jm().format(time);

String formatMoment(DateTime time, {DateTime? now}) =>
    '${formatDay(time, now: now)}, ${formatTime(time)}';

DateTime? readTime(Object? value) =>
    value is String ? DateTime.tryParse(value)?.toLocal() : null;

String formatBytes(num bytes) => bytes >= 1024 * 1024
    ? '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB'
    : '${(bytes / 1024).ceil()} KB';

String plural(int count, String one, [String? many]) =>
    '$count ${count == 1 ? one : many ?? '${one}s'}';

extension TaskStatusText on TaskStatus {
  String get label => switch (this) {
    TaskStatus.pending => 'Not started',
    TaskStatus.inProgress => 'In progress',
    TaskStatus.awaitingEvidence => 'Needs evidence',
    TaskStatus.verificationQueued => 'Waiting for review',
    TaskStatus.verifying => 'Being verified',
    TaskStatus.partiallyCompleted => 'Partly verified',
    TaskStatus.uncertain => 'Not settled',
    TaskStatus.rejected => 'Not met yet',
    TaskStatus.challengePending => 'Challenge open',
    TaskStatus.completed => 'Proven',
    TaskStatus.done => 'Done',
    TaskStatus.archived => 'Archived',
  };
}

extension PriorityText on TaskPriority {
  String get label => switch (this) {
    TaskPriority.low => 'Low',
    TaskPriority.medium => 'Medium',
    TaskPriority.high => 'High',
    TaskPriority.urgent => 'Urgent',
  };
}

extension RecurrenceText on TaskRecurrence {
  String get label => switch (this) {
    TaskRecurrence.daily => 'Every day',
    TaskRecurrence.weekdays => 'Monday to Friday',
    TaskRecurrence.weekly => 'Every week',
    TaskRecurrence.monthly => 'Every month',
  };
}

const evidenceTypeLabels = {
  'screenshot': 'Screenshot',
  'photo': 'Photo',
  'text': 'Text',
  'website': 'Website',
  'github_commit': 'GitHub commit',
  'github_repository': 'GitHub repository',
  'document': 'Document',
};

const outcomeLabels = {
  'accepted': 'Verified',
  'partially_completed': 'Partly verified',
  'rejected': 'Not met yet',
  'uncertain': 'Not settled',
  'additional_evidence_required': 'More evidence needed',
  'infrastructure_error': 'Could not be checked',
};

// A time today, or a short day and time otherwise
String formatShort(DateTime time, DateTime now) => daysBetween(now, time) == 0
    ? formatTime(time)
    : formatMoment(time, now: now);
