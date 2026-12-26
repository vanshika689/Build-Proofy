import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:build_proof/app/router.dart';
import 'package:build_proof/core/data/evidence_queue.dart';
import 'package:build_proof/core/data/local_database.dart';
import 'package:build_proof/core/data/picker_cache.dart';
import 'package:build_proof/core/data/sync_controller.dart';
import 'package:build_proof/core/data/update_notice.dart';
import 'package:build_proof/core/network/api_client.dart';
import 'package:build_proof/core/notifications/reminders.dart';
import 'package:build_proof/core/session/auth_client.dart';
import 'package:build_proof/core/session/session.dart';
import 'package:build_proof/core/session/session_controller.dart';
import 'package:build_proof/features/auth/setup_screen.dart';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show DatabaseConnection;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'app_helpers.dart';
import 'helpers.dart';

typedef Body = Map<String, dynamic>;

class Refusal {
  const Refusal(this.status, this.code, this.message);

  final int status;
  final String code;
  final String message;
}

// Answers by method and path, and remembers every request. An answer is a
// body, a refusal, or a function that receives the sent body
class FakeBackend extends ScriptedServer {
  FakeBackend([Map<String, Object> answers = const {}]) : super(const []) {
    this.answers.addAll(answers);
  }

  bool online = true;
  final sent = <(String, Object?)>[];
  final answers = <String, Object>{
    'GET /health/ready': {'version': '0.1.0', 'minimumAppBuild': 1},
    'GET /v1/app/release': {'release': null},
    'GET /v1/me': profile(),
    'GET /v1/notifications': {'notifications': <Object>[], 'unread': 0},
    'GET /v1/changes': changes(),
    'POST /v1/operations': (Object? body) => {
      'results': [
        for (final item in ((body! as Body)['operations'] as List).cast<Body>())
          {
            'operationId': item['operationId'],
            'status': 'applied',
            if (item['type'] == 'task.create')
              'task': serverTask(
                id: item['entityId'] as String,
                more: item['data'] as Body,
              ),
          },
      ],
    },
  };

  List<Object?> bodiesOf(String request) => [
    for (final (name, body) in sent)
      if (name == request) body,
  ];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    // A server reads the whole request, which also closes an uploaded file
    await requestStream?.drain<void>();
    if (!online) return offline();
    final name = '${options.method} ${options.uri.path}';
    var body = options.data;
    if (body is String) body = jsonDecode(body);
    sent.add((name, body));
    final rule = answers[name];
    final answer = rule is Function ? Function.apply(rule, [body]) : rule;
    return switch (answer) {
      null => replyJson(404, {
        'error': {'code': 'not_found', 'message': 'No answer for $name.'},
      })(),
      Refusal(:final status, :final code, :final message) => replyJson(status, {
        'error': {'code': code, 'message': message},
      })(),
      _ => replyJson(200, (answer as Map).cast())(),
    };
  }
}

Body profile({bool ready = true, bool consent = true, Body more = const {}}) =>
    {
      'id': 'user',
      'displayName': 'Asha',
      'timezone': 'Asia/Kolkata',
      'onboardingCompleted': ready,
      'consent': {
        'granted': consent,
        'grantedAt': null,
        'policyVersion': consent ? '2026-12' : null,
      },
      'preferences': {
        'feedbackStyle': 'supportive',
        'themeMode': 'system',
        'challengesEnabled': true,
        'notificationsEnabled': true,
        'notifyVerification': true,
        'notifyAppeals': true,
        'notifyReminders': true,
        'reminderLeadMinutes': 60,
        'evidenceRetentionDays': 90,
      },
      'github': null,
      'usage': {
        'storageBytes': 1048576,
        'storageLimitBytes': 52428800,
        'verificationsToday': 1,
        'verificationsPerDay': 10,
        'generationsToday': 0,
        'generationsPerDay': 10,
      },
      'features': {
        'evidenceAnalysis': true,
        'browserTests': true,
        'github': true,
        'push': false,
      },
      ...more,
    };

const taskId = '11111111-1111-4111-8111-111111111111';

Body serverTask({
  String id = taskId,
  String title = 'Build the login page',
  String status = 'pending',
  Body more = const {},
}) => {
  'id': id,
  'title': title,
  'description': 'A page with a form',
  'status': status,
  'priority': 'medium',
  'progress': 0,
  'dueAt': null,
  'remindAt': null,
  'recurrence': null,
  'categoryId': null,
  'parentTaskId': null,
  'recurrenceSourceId': null,
  'tagIds': <Object>[],
  'hasCriteria': false,
  'requiresProof': true,
  'completedAt': null,
  'createdAt': '2026-12-01T08:00:00.000Z',
  'updatedAt': '2026-12-01T08:00:00.000Z',
  'revision': 1,
  ...more,
};

Body changes([List<Body> tasks = const []]) => {
  'reset': false,
  'cursor': 1,
  'more': false,
  'tasks': tasks,
  'categories': <Object>[],
  'tags': <Object>[],
  'deleted': <Object>[],
};

Body criterion({
  String id = 'c1',
  String description = 'The form has an email field',
  int weight = 100,
  bool mandatory = true,
}) => {
  'id': id,
  'position': 0,
  'description': description,
  'weight': weight,
  'mandatory': mandatory,
  'evidenceTypes': ['screenshot'],
  'evidenceHint': 'A picture of the form',
  'method': 'model',
  'check': null,
};

Body version(List<Body> criteria, {Body more = const {}}) => {
  'id': 'v1',
  'number': 1,
  'status': 'confirmed',
  'source': 'user',
  'criteria': criteria,
  'suggestedSubtasks': <Object>[],
  'clarifyingQuestions': <Object>[],
  'suggestedRewrite': null,
  'confirmedAt': null,
  ...more,
};

Body overview({
  Body? criteria,
  Body? draft,
  Body? job,
  Body? challenge,
  Body verdicts = const {},
  List<Body> evidence = const [],
  List<Body> attempts = const [],
}) => {
  'task': serverTask(),
  'criteria': criteria,
  'draft': draft,
  'verdicts': verdicts,
  'evidence': evidence,
  'job': job,
  'attempts': attempts,
  'challenge': challenge,
};

Body evidenceItem({String id = 'e1', String type = 'text'}) => {
  'id': id,
  'taskId': taskId,
  'type': type,
  'status': 'submitted',
  'filename': type == 'text' ? null : 'form.png',
  'mimeType': type == 'text' ? null : 'image/png',
  'sizeBytes': null,
  'url': null,
  'text': type == 'text' ? 'My notes about the form' : null,
  'testingAuthorized': false,
  'submittedAt': '2026-12-02T08:00:00.000Z',
  'deleted': false,
};

Body attempt({String outcome = 'partially_completed', Body more = const {}}) =>
    {
      'id': 'a1',
      'taskId': taskId,
      'number': 1,
      'kind': 'verification',
      'outcome': outcome,
      'progress': 60,
      'summary': 'One of two points is met.',
      'reducedMode': false,
      'startedAt': '2026-12-02T08:00:00.000Z',
      'finishedAt': '2026-12-02T08:01:00.000Z',
      ...more,
    };

class QuietReminders implements ReminderService {
  List<Reminder> planned = const [];

  @override
  Future<void> apply(List<Reminder> reminders) async => planned = reminders;
  @override
  Future<bool> isAllowed() async => true;
  @override
  Future<bool> requestPermission() async => true;
  @override
  Future<String?> start(void Function(String taskId) onOpen) async => null;
}

Session savedSession() => Session(
  userId: 'user',
  email: 'asha@example.com',
  accessToken: 'access',
  refreshToken: 'refresh',
  expiresAt: DateTime.now().add(const Duration(days: 1)),
);

class TestApp {
  TestApp(this.container, this.backend, this.sessions, this.opened);

  final ProviderContainer container;
  final FakeBackend backend;
  final MemoryStore sessions;
  final List<Uri> opened;
}

// Opens the whole app on a page, with everything real except the network,
// the disk and the phone services
Future<TestApp> openApp(
  WidgetTester tester, {
  FakeBackend? backend,
  ScriptedServer? auth,
  String path = '/today',
  bool signedIn = true,
  List<Override> more = const [],
  Future<String?> Function()? phoneTimezone,
}) async {
  tester.view
    ..physicalSize = const Size(412, 915)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final server = backend ?? FakeBackend();
  final sessions = MemoryStore(signedIn ? savedSession().encode() : null);
  final opened = <Uri>[];
  final folder = Directory.systemTemp.createTempSync('evidence');
  addTearDown(() => folder.deleteSync(recursive: true));
  final container = await createContainer(
    server,
    sessions: sessions,
    more: [
      authClientProvider.overrideWithValue(
        AuthClient(
          ApiClient(
            Uri.parse('https://auth.example.com'),
            adapter: auth ?? ScriptedServer([offline]),
          ),
        ),
      ),
      openDatabaseProvider.overrideWithValue(
        (_) => LocalDatabase(
          DatabaseConnection(
            NativeDatabase.memory(),
            closeStreamsSynchronously: true,
          ),
        ),
      ),
      draftFolderProvider.overrideWithValue(() async => folder),
      pickerCacheProvider.overrideWithValue(QuietPickerCache()),
      reminderServiceProvider.overrideWithValue(QuietReminders()),
      phoneTimezoneProvider.overrideWithValue(
        phoneTimezone ?? () async => 'Europe/Berlin',
      ),
      openLinkProvider.overrideWithValue((address) async {
        opened.add(address);
        return true;
      }),
      ...more,
    ],
  );
  addTearDown(container.dispose);
  await container.read(sessionProvider.future);
  container.read(routerProvider).go(path);
  await tester.pumpWidget(appWith(container));
  await settle(tester);
  return TestApp(container, server, sessions, opened);
}

// Progress circles never stop, so this waits a fixed time
Future<void> settle(WidgetTester tester, [int seconds = 2]) async {
  for (var i = 0; i < seconds * 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> tapText(WidgetTester tester, String text) async {
  final target = find.text(text).last;
  await tester.ensureVisible(target);
  await tester.pump();
  await tester.tap(target);
  await settle(tester);
}

Future<void> scrollTo(WidgetTester tester, Finder target) async {
  await tester.scrollUntilVisible(
    target,
    200,
    scrollable: find.byType(Scrollable).hitTestable().first,
  );
  await settle(tester, 1);
}

Body report() => attempt(
  more: {
    'taskTitle': 'Build the login page',
    'criteriaVersion': 1,
    'usedModel': true,
    'signals': [
      {'code': 'reused', 'evidenceId': 'e1', 'message': 'Used before.'},
    ],
    'report': {
      'facts': [
        {
          'evidenceId': 'e1',
          'lines': ['5 words'],
        },
      ],
    },
    'results': [
      {
        'criterion': criterion(),
        'verdict': 'failed',
        'basis': 'model_assessment',
        'confidence': 0.82,
        'reasoning': 'No email field is visible.',
        'missing': ['A picture with the email field'],
        'evidenceIds': ['e1'],
      },
    ],
    'evidence': [evidenceItem()],
    'appeal': null,
    'canAppeal': true,
  },
);

Body analytics() => {
  'timezone': 'Asia/Kolkata',
  'totals': {'total': 5, 'completed': 1, 'done': 1, 'overdue': 1},
  'days': [
    for (var i = 1; i <= 30; i++)
      {'date': '2026-11-${'$i'.padLeft(2, '0')}', 'completed': i % 5},
  ],
  'week': {
    'completed': 1,
    'done': 2,
    'completedBefore': 0,
    'verifications': 3,
    'accepted': 1,
  },
  'month': {
    'completed': 1,
    'completedBefore': 2,
    'verifications': 5,
    'accepted': 2,
  },
  'outcomes': {'accepted': 2, 'rejected': 3},
  'categories': [
    {'name': 'Study', 'total': 3, 'completed': 1, 'progress': 45},
  ],
  'recent': [
    {
      'action': 'criteria_confirmed',
      'createdAt': '2026-12-02T08:00:00.000Z',
      'taskId': taskId,
      'taskTitle': 'Build the login page',
    },
  ],
};

// The cache is real files, tested on a real clock in picker_cache_test.dart
class QuietPickerCache extends PickerCache {
  QuietPickerCache() : super(() async => Directory.systemTemp);

  @override
  Future<void> discard(String? path) async {}

  @override
  Future<void> sweep({DateTime? olderThan}) async {}
}
