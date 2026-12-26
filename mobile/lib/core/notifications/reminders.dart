import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:timezone/timezone.dart' as tz;

import '../data/documents.dart';
import '../data/sync_controller.dart';
import '../data/task_models.dart';
import '../data/task_store.dart';

class Reminder {
  const Reminder(this.taskId, this.title, this.time);

  final String taskId;
  final String title;
  final DateTime time;

  // Android needs a number of at most 31 bits
  int get id => int.parse(taskId.substring(0, 7), radix: 16);
  String get payload => '$taskId|${time.millisecondsSinceEpoch}|$title';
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
        body: 'Reminder for your task',
        payload: item.payload,
        // A fixed moment, so the zone of the phone does not matter
        scheduledDate: tz.TZDateTime.from(item.time.toUtc(), tz.UTC),
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails(
            'reminders',
            'Task reminders',
            channelDescription: 'Reminders you set for tasks',
            importance: Importance.high,
            priority: Priority.high,
          ),
        ),
      );
    }
  }
}

// Plans again whenever tasks or settings change
final reminderPlanProvider = Provider<void>((ref) {
  final service = ref.watch(reminderServiceProvider);
  if (ref.watch(userIdProvider) == null) {
    unawaited(service.apply(const []));
    return;
  }
  final tasks = ref.watch(tasksProvider).value;
  final enabled = ref.watch(profileProvider.select(remindersEnabled));
  if (tasks == null) return;
  unawaited(
    service.apply(planReminders(tasks, DateTime.now(), enabled: enabled)),
  );
});
