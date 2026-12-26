enum TaskPriority { low, medium, high, urgent }

enum TaskRecurrence { daily, weekdays, weekly, monthly }

enum TaskStatus {
  pending,
  inProgress('in_progress'),
  awaitingEvidence('awaiting_evidence'),
  verificationQueued('verification_queued'),
  verifying,
  partiallyCompleted('partially_completed'),
  completed,
  uncertain,
  rejected,
  challengePending('challenge_pending'),
  // Ticked off by hand; never counted as proven
  done,
  archived;

  const TaskStatus([this._code]);

  final String? _code;
  String get code => _code ?? name;

  static TaskStatus parse(String code) => values.firstWhere(
    (status) => status.code == code,
    // A newer server may know more states than this version
    orElse: () => TaskStatus.pending,
  );

  bool get isBeingVerified => this == verificationQueued || this == verifying;
  bool get isOpen => this != completed && this != done && this != archived;
  bool get isFinished => this == completed || this == done;
}

class Task {
  Task(this.json);

  final Map<String, dynamic> json;

  String get id => json['id'] as String;
  String get title => json['title'] as String;
  String get description => json['description'] as String? ?? '';
  String? get categoryId => json['categoryId'] as String?;
  String? get parentTaskId => json['parentTaskId'] as String?;
  String? get recurrenceSourceId => json['recurrenceSourceId'] as String?;
  bool get hasCriteria => json['hasCriteria'] as bool? ?? false;
  // Finished by evidence and verification instead of a tick
  bool get requiresProof => json['requiresProof'] as bool? ?? hasCriteria;
  int get progress => json['progress'] as int? ?? 0;
  List<String> get tagIds => (json['tagIds'] as List? ?? const []).cast();
  TaskStatus get status => TaskStatus.parse(json['status'] as String);
  TaskPriority get priority =>
      TaskPriority.values.asNameMap()[json['priority']] ?? TaskPriority.medium;
  TaskRecurrence? get recurrence =>
      TaskRecurrence.values.asNameMap()[json['recurrence']];
  DateTime? get dueAt => _date('dueAt');
  DateTime? get remindAt => _date('remindAt');
  DateTime? get completedAt => _date('completedAt');
  DateTime? get doneAt => _date('doneAt');
  DateTime? get finishedAt => completedAt ?? doneAt;
  DateTime? get createdAt => _date('createdAt');

  DateTime? _date(String field) {
    final value = json[field] as String?;
    return value == null ? null : DateTime.parse(value).toLocal();
  }

  bool isOverdue(DateTime now) =>
      status.isOpen && (dueAt?.isBefore(now) ?? false);
}

class TaskCategory {
  const TaskCategory(this.id, this.name, this.color);

  final String id;
  final String name;
  final String color;
}

class TaskTag {
  const TaskTag(this.id, this.name);

  final String id;
  final String name;
}
