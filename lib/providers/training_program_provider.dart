import 'package:flutter/foundation.dart';
import '../models/training_program.dart';
import '../repositories/training_program_repository.dart';

class TrainingProgramProvider extends ChangeNotifier {
  TrainingProgramProvider({TrainingProgramRepository? repository})
    : repository = repository ?? TrainingProgramRepository();
  final TrainingProgramRepository repository;
  List<TrainingProgram> plans = [];
  TrainingProgram? active;
  bool loaded = false;
  Object? error;
  Map<String, dynamic>? pendingDraft;
  int _generation = 0;
  bool _disposed = false;
  _WeekBatch? _pending;

  /// Consecutive weeks mounted together share one calendar snapshot. Never
  /// retain a completed read across a subsequent edit, refresh or retry.
  Future<List<ProgramEntry>> calendarWeek(
    TrainingProgram? plan,
    DateTime monday,
  ) async {
    final end = DateTime(monday.year, monday.month, monday.day + 7);
    final pending = _pending;
    final _WeekBatch batch;
    if (pending != null &&
        pending.plan == plan &&
        !pending.to.isBefore(monday) &&
        !pending.from.isAfter(end)) {
      batch = pending;
      if (monday.isBefore(batch.from)) batch.from = monday;
      if (end.isAfter(batch.to)) batch.to = end;
    } else {
      batch = _pending = _WeekBatch(plan, monday, end);
      batch.entries = Future.microtask(() {
        if (_pending == batch) _pending = null;
        return repository.weekEntries(plan, batch.from, batch.to);
      });
    }
    return (await batch.entries)
        .where((e) => !e.date.isBefore(monday) && e.date.isBefore(end))
        .toList();
  }

  Future<void> load() async {
    final generation = ++_generation;
    try {
      await repository.initialize();
      final next = await repository.plans(), id = await repository.activeId();
      final draft = await repository.draft('plan:new');
      if (_disposed || generation != _generation) return;
      plans = next;
      active = next.where((p) => p.id == id).firstOrNull;
      pendingDraft = draft;
      error = null;
      loaded = true;
    } catch (e) {
      if (!_disposed && generation == _generation) error = e;
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> activate(String id) async {
    await repository.activate(id);
    await load();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

class _WeekBatch {
  _WeekBatch(this.plan, this.from, this.to);
  final TrainingProgram? plan;
  DateTime from, to;
  late final Future<List<ProgramEntry>> entries;
}
