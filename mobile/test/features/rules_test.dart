import 'package:build_proof/core/data/task_models.dart';
import 'package:build_proof/core/notifications/reminders.dart';
import 'package:build_proof/features/calendar/calendar_screen.dart';
import 'package:build_proof/features/criteria/criteria_screen.dart';
import 'package:build_proof/features/evidence/evidence_screen.dart';
import 'package:build_proof/features/today/today_screen.dart';
import 'package:flutter_test/flutter_test.dart';

import '../fake_backend.dart';

Task task(
  String status, {
  DateTime? due,
  DateTime? remind,
  int id = 1,
  bool proof = false,
  Map<String, dynamic> more = const {},
}) => Task(
  serverTask(
    id: '${'$id'.padLeft(8, '0')}-1111-4111-8111-111111111111',
    status: status,
    more: {
      'dueAt': due?.toUtc().toIso8601String(),
      'remindAt': remind?.toUtc().toIso8601String(),
      'requiresProof': proof,
      ...more,
    },
  ),
);

void main() {
  final now = DateTime(2026, 12, 17, 12);

  test('weights always end at 100 and stay at 1 or more', () {
    for (final weights in [
      [1],
      [50, 50],
      [33, 33, 33],
      [100, 100, 1],
      [1, 1, 1, 1, 1, 1, 1],
      [100, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1],
      [0, 0, 0],
    ]) {
      final result = balanceWeights(weights);
      expect(result.fold<int>(0, (a, b) => a + b), 100, reason: '$weights');
      expect(result.every((weight) => weight >= 1), isTrue);
    }
    expect(balanceWeights([]), isEmpty);
  });

  test('the start page shows each open task once', () {
    final tasks = [
      task('pending', id: 1, due: now.subtract(const Duration(days: 2))),
      task('rejected', id: 2, due: now),
      task('rejected', id: 3),
      task('verifying', id: 4, due: now),
      task('pending', id: 5),
      task('completed', id: 6, due: now),
      task('archived', id: 7),
    ];
    final groups = groupForToday(tasks, now);
    expect(groups.due, [tasks[0], tasks[1]]);
    expect(groups.act, [tasks[2]]);
    expect(groups.review, [tasks[3]]);
    expect(groups.next, [tasks[4]]);
    expect(groups.focus, isNull);
  });

  test('the most pressing task that needs proof comes first, once', () {
    final finishedToday = now.subtract(const Duration(hours: 1));
    final tasks = [
      task('pending', id: 1, due: now.subtract(const Duration(days: 1))),
      task('awaiting_evidence', id: 2, proof: true),
      task('pending', id: 3, due: now, proof: true),
      task(
        'done',
        id: 4,
        more: {'doneAt': finishedToday.toUtc().toIso8601String()},
      ),
      task(
        'completed',
        id: 5,
        proof: true,
        more: {'completedAt': finishedToday.toUtc().toIso8601String()},
      ),
      task(
        'done',
        id: 6,
        more: {
          'doneAt': now
              .subtract(const Duration(days: 2))
              .toUtc()
              .toIso8601String(),
        },
      ),
    ];
    final groups = groupForToday(tasks, now);
    expect(groups.focus, tasks[2]);
    expect(groups.due, [tasks[0]]);
    expect(groups.act, [tasks[1]]);
    expect(groups.finished, unorderedEquals([tasks[3], tasks[4]]));
    expect(tasks[3].status.isOpen, isFalse);
    expect(tasks[3].requiresProof, isFalse);
  });

  group('reminders', () {
    final later = now.add(const Duration(hours: 1));

    test('are planned only for open tasks in the future', () {
      final planned = planReminders(
        [
          task('pending', id: 1, remind: later),
          task('completed', id: 2, remind: later),
          task('pending', id: 3, remind: now.subtract(const Duration(days: 1))),
          task('pending', id: 4),
        ],
        now,
        enabled: true,
      );
      expect(planned.single.taskId, startsWith('00000001'));
    });

    test('stop when they are switched off', () {
      final tasks = [task('pending', remind: later)];
      expect(planReminders(tasks, now, enabled: false), isEmpty);
      expect(remindersEnabled(null), isTrue);
      for (final preferences in [
        {'notifyReminders': false},
        {'notifyReminders': true, 'notificationsEnabled': false},
      ]) {
        expect(remindersEnabled({'preferences': preferences}), isFalse);
      }
    });

    test('keep the nearest ones below the Android limit', () {
      final planned = planReminders(
        [
          for (var i = 150; i > 0; i--)
            task(
              'pending',
              id: i,
              remind: now.add(Duration(hours: i)),
            ),
        ],
        now,
        enabled: true,
      );
      expect(planned, hasLength(100));
      expect(planned.first.time, now.add(const Duration(hours: 1)));
    });
  });

  test('months start on the right weekday', () {
    // 1 December 2026 is a Tuesday
    final first = DateTime(2026, 12);
    expect(monthCells(first, 0).take(3), [null, null, first]);
    expect(monthCells(first, 1).take(2), [null, first]);
    expect(
      monthCells(DateTime(2028, 2), 0).whereType<DateTime>(),
      hasLength(29),
    );
  });

  test('addresses are checked before they are sent', () {
    for (final (type, address, valid) in [
      ('website', 'https://example.com/a', true),
      ('website', 'example.com', false),
      ('website', 'javascript:alert(1)', false),
      ('website', 'http://localhost', false),
      ('github_repository', 'https://github.com/a/b', true),
      ('github_repository', 'https://github.com/a', false),
      ('github_commit', 'https://github.com/a/b/commit/0123456789ab', true),
      ('github_commit', 'https://github.com/a/b', false),
    ]) {
      expect(checkAddress(type, address) == null, valid, reason: address);
    }
  });
}
