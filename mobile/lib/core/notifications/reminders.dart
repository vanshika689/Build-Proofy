import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:timezone/timezone.dart' as tz;

import '../format.dart';
import '../providers.dart';

import '../data/documents.dart';
import '../data/sync_controller.dart';
import '../data/task_models.dart';
import '../data/task_store.dart';

class Reminder {
  const Reminder(
    this.taskId,
    this.title,
    this.time, {
    this.body = 'Reminder for your task',
    this.daily = false,
    this.fixedId,
  });

  // The task to open, or today for the daily summary
  final String taskId;
  final String title;
  final DateTime time;
  final String body;
  final bool daily;
  final int? fixedId;

  // Android needs a number of at most 31 bits
  int get id => fixedId ?? int.parse(taskId.substring(0, 7), radix: 16);
  String get payload => '$taskId|${time.millisecondsSinceEpoch}|$title|$body';
}

const todayTarget = 'today';
// Above the numbers task reminders use, one per day ahead
const _dailyIds = 0x10000000;
const dailySummaryDays = 7;

// Planned for the next days from the tasks saved on this phone, so a day with
// nothing due gets no message
List<Reminder> planDailySummaries(
  List<Task> tasks,
  DateTime now, {
  required DailySummary settings,
}) {
  if (!settings.enabled) return const [];
  final today = dayOf(now);
  return [
    for (var ahead = 0; ahead < dailySummaryDays; ahead++)
      ?_summaryFor(
        tasks,
        DateTime(
          today.year,
          today.month,
          today.day + ahead,
          settings.minutes ~/ 60,
          settings.minutes % 60,
        ),
        now,
        ahead,
      ),
  ];
}

Reminder? _summaryFor(List<Task> tasks, DateTime at, DateTime now, int ahead) {
  if (!at.isAfter(now)) return null;
  final due = [
    for (final task in tasks)
      if (task.status.isOpen &&
          task.dueAt != null &&
          dayOf(task.dueAt!) == dayOf(at))
        task,
  ];
  if (due.isEmpty) return null;
  final proof = due.where((task) => task.requiresProof).length;
  final count = due.length == 1 ? '1 task' : '${due.length} tasks';
  final needs = proof == 1 ? '1 needs proof' : '$proof need proof';
  return Reminder(
    todayTarget,
    'Due today',
    at,
    body: proof == 0 ? count : '$count, $needs',
    daily: true,
    fixedId: _dailyIds + ahead,
  );
}

class DailySummary {
  const DailySummary({this.enabled = false, this.minutes = 8 * 60});

  final bool enabled;
  // Minutes after midnight on this phone
  final int minutes;
}

// Kept on this phone, like the reminders it plans
final dailySummaryProvider =
    NotifierProvider<DailySummaryController, DailySummary>(
      DailySummaryController.new,
    );

class DailySummaryController extends Notifier<DailySummary> {
  static const _enabledKey = 'daily_summary';
  static const _minutesKey = 'daily_summary_minutes';

  @override
  DailySummary build() {
    final saved = ref.watch(preferencesProvider);
    return DailySummary(
      enabled: saved.getBool(_enabledKey) ?? false,
      minutes: saved.getInt(_minutesKey) ?? 8 * 60,
    );
  }

  Future<void> setEnabled(bool enabled) async {
    state = DailySummary(enabled: enabled, minutes: state.minutes);
    await ref.read(preferencesProvider).setBool(_enabledKey, enabled);
  }

  Future<void> setMinutes(int minutes) async {
    state = DailySummary(enabled: state.enabled, minutes: minutes);
    await ref.read(preferencesProvider).setInt(_minutesKey, minutes);
  }
}

// Android keeps at most 500 alarms, so only the next ones are planned
List<Reminder> planReminders(
  List<Task> tasks,
  DateTime now, {
  required bool enabled,
}) {
  if (!enabled) return const [];
  final planned = [
    for (final task in tasks)
      if (task.status.isOpen && (task.remindAt?.isAfter(now) ?? false))
        Reminder(task.id, task.title, task.remindAt!),
  ]..sort((a, b) => a.time.compareTo(b.time));
  return planned.take(100).toList();
}

bool remindersEnabled(Json? profile) {
  final preferences = profile?['preferences'] as Json?;
  return preferences?['notifyReminders'] != false &&
      preferences?['notificationsEnabled'] != false;
}

bool notificationsAllowed(Json? profile) =>
    (profile?['preferences'] as Json?)?['notificationsEnabled'] != false;

final reminderServiceProvider = Provider<ReminderService>(
  (ref) => ReminderService(FlutterLocalNotificationsPlugin()),
);

// Reminders are planned on the phone, so they also arrive without a connection
class ReminderService {
  ReminderService(this._plugin);

  final FlutterLocalNotificationsPlugin _plugin;
  // Nothing is planned before the plugin is ready
  final _ready = Completer<void>();
  late Future<void> _last = _ready.future;

  AndroidFlutterLocalNotificationsPlugin? get _android =>
      _plugin.resolvePlatformSpecificImplementation();

  static String? _taskOf(NotificationResponse? response) =>
      response?.payload?.split('|').first;

  // Returns the task whose reminder opened the app
  Future<String?> start(void Function(String taskId) onOpen) async {
    await _plugin.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('ic_notification'),
      ),
      onDidReceiveNotificationResponse: (response) {
        final taskId = _taskOf(response);
        if (taskId != null) onOpen(taskId);
      },
    );
    await _android?.createNotificationChannel(
      const AndroidNotificationChannel(
        'updates',
        'Verification results',
        description: 'Finished verifications and appeals',
      ),
    );
    if (!_ready.isCompleted) _ready.complete();
    final launch = await _plugin.getNotificationAppLaunchDetails();
    return launch?.didNotificationLaunchApp ?? false
        ? _taskOf(launch?.notificationResponse)
        : null;
  }

  Future<bool> requestPermission() async =>
      await _android?.requestNotificationsPermission() ?? false;
  Future<bool> isAllowed() async =>
      await _android?.areNotificationsEnabled() ?? false;

  // Calls run one after the other, so an old plan never replaces a newer one
  Future<void> apply(List<Reminder> reminders) => _last = _last
      .then((_) => _apply(reminders))
      .catchError(
        (Object _) {},
        test: (error) =>
            error is PlatformException || error is MissingPluginException,
      );

  Future<void> _apply(List<Reminder> reminders) async {
    final pending = {
      for (final item in await _plugin.pendingNotificationRequests())
        item.id: item.payload,
    };
    final wanted = {for (final item in reminders) item.id};
    for (final id in pending.keys) {
      if (!wanted.contains(id)) await _plugin.cancel(id: id);
    }
    for (final item in reminders) {
      if (pending[item.id] == item.payload) continue;
      await _plugin.zonedSchedule(
        id: item.id,
        title: item.title,
        body: item.body,
        payload: item.payload,
        // A fixed moment, so the zone of the phone does not matter
        scheduledDate: tz.TZDateTime.from(item.time.toUtc(), tz.UTC),
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        notificationDetails: item.daily ? _dailyDetails : _reminderDetails,
      );
    }
  }
}

const _reminderDetails = NotificationDetails(
  android: AndroidNotificationDetails(
    'reminders',
    'Task reminders',
    channelDescription: 'Reminders you set for tasks',
    importance: Importance.high,
    priority: Priority.high,
  ),
);
const _dailyDetails = NotificationDetails(
  android: AndroidNotificationDetails(
    'daily',
    'Daily summary',
    channelDescription: 'What is due each day',
  ),
);

// Plans again whenever tasks or settings change
final reminderPlanProvider = Provider<void>((ref) {
  final service = ref.watch(reminderServiceProvider);
  if (ref.watch(userIdProvider) == null) {
    unawaited(service.apply(const []));
    return;
  }
  final tasks = ref.watch(tasksProvider).value;
  final enabled = ref.watch(profileProvider.select(remindersEnabled));
  final allowed = ref.watch(profileProvider.select(notificationsAllowed));
  final daily = ref.watch(dailySummaryProvider);
  if (tasks == null) return;
  final now = DateTime.now();
  unawaited(
    service.apply([
      ...planReminders(tasks, now, enabled: enabled),
      if (allowed) ...planDailySummaries(tasks, now, settings: daily),
    ]),
  );
});
