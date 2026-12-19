import 'package:drift/drift.dart';

export 'package:drift/drift.dart' show Value;

part 'local_database.g.dart';

// The last copy received from the server, and the copy shown in the app,
// which also contains the changes that are still waiting to be sent
class Records extends Table {
  TextColumn get kind => text()();
  TextColumn get id => text()();
  TextColumn get server => text().nullable()();
  TextColumn get visible => text().nullable()();

  @override
  Set<Column> get primaryKey => {kind, id};
}

enum OperationState { waiting, conflict, rejected }

class Operations extends Table {
  IntColumn get position => integer().autoIncrement()();
  TextColumn get operationId => text().unique()();
  TextColumn get type => text()();
  TextColumn get entityId => text()();
  TextColumn get payload => text()();
  TextColumn get state => textEnum<OperationState>()();
  TextColumn get problem => text().nullable()();
}

class Settings extends Table {
  TextColumn get name => text()();
  TextColumn get value => text()();

  @override
  Set<Column> get primaryKey => {name};
}

// Last answers of the server, shown while there is no connection
class Documents extends Table {
  TextColumn get path => text()();
  TextColumn get data => text()();
  DateTimeColumn get savedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {path};
}

// Evidence that the server does not have yet. Files are named, text is not
class Drafts extends Table {
  TextColumn get id => text()();
  TextColumn get taskId => text()();
  TextColumn get type => text()();
  TextColumn get content => text()();
  TextColumn get name => text().nullable()();
  BoolColumn get testingAuthorized => boolean()();
  TextColumn get problem => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

// One database per account, so accounts on the same phone never mix
@DriftDatabase(tables: [Records, Operations, Settings, Documents, Drafts])
class LocalDatabase extends _$LocalDatabase {
  LocalDatabase(super.executor);

  @override
  int get schemaVersion => 1;
}
