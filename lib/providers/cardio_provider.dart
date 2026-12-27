import 'dart:async';
import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import '../models/cardio.dart';
import '../repositories/cardio_repository.dart';
import '../services/cardio_training.dart';
import '../services/generated/cardio_api.g.dart';
import '../services/cardio_health_service.dart';
import '../services/data_operation.dart';
import '../services/running_fitness.dart';
import '../services/profile_readiness.dart';
import '../services/running_rules.dart';
import '../services/running_workout_edit.dart';

class CardioProvider extends ChangeNotifier {
  CardioProvider({CardioRepository? repository, CardioHostApi? api})
    : repository = repository ?? CardioRepository(),
      api = api ?? CardioHostApi() {
    DataOperation.instance.register(this, _suspendPolling, _resumePolling);
  }
  final CardioRepository repository;
  final CardioHostApi api;
  late final CardioHealthService health = CardioHealthService(repository);
  Future<void>? _healthSync;
  Future<void> syncHealth({bool allowRoutePrompt = false}) =>
      _healthSync ??= _read(() async {
        if (!(await repository.profile()).healthEnabled) return;
        try {
          final sync = health.refresh(allowRoutePrompt: allowRoutePrompt);
          _notify();
          await sync;
        } catch (_) {
          // The shared service retains the actionable error/status for both views.
        }
        await _load();
      }).whenComplete(() => _healthSync = null);
  Future<void> onAppResumed() async {
    final before = revision;
    if (_nativeRecorder) await poll();
    if (revision == before) await load();
    await syncHealth();
  }

  AthleteRunningProfile profile = const AthleteRunningProfile();
  List<CardioWorkout> workouts = [];
  List<CardioWorkout> runningBlocks = [];
  List<ScheduledCardioWorkout> occurrences = [];
  List<Map<String, Object?>> history = [];
  Map<String, dynamic>? runtime;
  Map<String, dynamic> capabilities = {};
  Object? error;
  bool loaded = false;
  int revision = 0;
  RunningAdaptationProposal? recommendation;
  Map<String, dynamic>? automaticAdjustment;
  Object? recommendationError;
  int _recommendationEpoch = 0;
  int _loadEpoch = 0;
  bool _disposed = false, _polling = false;
  bool _starting = false;
  bool _saving = false, _saveFailed = false;
  bool get saving => _saving;
  bool get saveFailed => _saveFailed;
  bool _suspended = false;
  Completer<void>? _pollDone;
  final _reads = <Completer<void>>{};
  Timer? _timer;
  int _lastSequence = -1;
  String? _lastSessionId;
  String? _pendingAck;
  bool get active => runtime != null && runtime!['status'] != 'completed';

  Future<void> load() => _read(_load);

  Future<void> _read(Future<void> Function() action) async {
    if (_disposed ||
        DataOperation.instance.databaseUnavailable ||
        (_suspended && !DataOperation.instance.ownsOperation)) {
      return;
    }
    final done = Completer<void>();
    _reads.add(done);
    try {
      await action();
    } finally {
      _reads.remove(done);
      done.complete();
    }
  }

  Future<void> _load({bool deferHistory = false}) async {
    final epoch = ++_loadEpoch;
    ++_recommendationEpoch;
    try {
      final nextProfile = await repository.profile();
      final nextWorkouts = await repository.workouts();
      final nextOccurrences = await repository.occurrences();
      final nextHistory = deferHistory ? history : await repository.history();
      final automatic =
          nextProfile.planning.adaptationHistory
              .where(
                (e) => e['automaticTrigger'] != null && e['undoneAt'] == null,
              )
              .toList();
      final plan =
          automatic.isEmpty ? null : await repository.activeProgramId();
      if (epoch != _loadEpoch || _disposed) return;
      profile = nextProfile;
      workouts = nextWorkouts.where((w) => !RunningBlock.isBlock(w)).toList();
      runningBlocks = nextWorkouts.where(RunningBlock.isBlock).toList();
      occurrences = nextOccurrences;
      history = nextHistory;
      automaticAdjustment =
          automatic.reversed
              .where(
                (e) =>
                    e['planId'] == plan &&
                    nextOccurrences.any(
                      (o) =>
                          o.planId == plan &&
                          o.status == 'planned' &&
                          o.sessionId == null &&
                          !o.locked &&
                          CardioRepository.dateKey(o.date).compareTo(
                                CardioRepository.dateKey(DateTime.now()),
                              ) >=
                              0 &&
                          (e['dates'] as Map? ?? const {})[o.id] ==
                              CardioRepository.dateKey(o.date) &&
                          jsonEncode(
                                (e['changes'] as Map? ?? const {})[o.id],
                              ) ==
                              jsonEncode(o.workout.toJson()),
                    ),
              )
              .firstOrNull;
      if (!_saveFailed && _pendingAck == null) error = null;
      loaded = true;
      revision++;
      if (deferHistory) {
        recommendation = null;
        _notify();
        unawaited(_read(() => _loadHistory(epoch)));
        return;
      }
      await _refreshRecommendations(notify: false);
    } catch (e) {
      if (epoch != _loadEpoch || _disposed) return;
      error = e;
    }
    if (epoch != _loadEpoch || _disposed) return;
    _notify();
  }

  // Only for cold startup. A save, import or newer refresh owns its own
  // history and must never be replaced by this earlier snapshot.
  Future<void> _loadHistory(int epoch) async {
    try {
      final rows = await repository.history();
      if (_disposed || epoch != _loadEpoch) return;
      history = rows;
      revision++;
      _notify();
      if (occurrences.isNotEmpty) await _refreshRecommendations();
    } catch (e) {
      if (_disposed || epoch != _loadEpoch) return;
      error = e;
      _notify();
    }
  }

  /// Completion, feedback, accepted imports and profile edits all call load().
  /// Calculations are local; no modal or plan mutation happens during refresh.
  Future<void> refreshRecommendations({bool notify = true}) =>
      _read(() => _refreshRecommendations(notify: notify));

  Future<void> _refreshRecommendations({bool notify = true}) async {
    final epoch = ++_recommendationEpoch;
    if (occurrences.isEmpty) {
      recommendation = null;
      recommendationError = null;
      if (notify) _notify();
      return;
    }
    try {
      final next = await repository.adaptation((key) => key);
      if (epoch != _recommendationEpoch || _disposed) return;
      recommendation =
          next.changes.isNotEmpty &&
                  !profile.planning.dismissedAdaptations.contains(
                    next.evidenceKey,
                  )
              ? next
              : null;
      recommendationError = null;
    } on ProfileIncomplete {
      if (epoch != _recommendationEpoch || _disposed) return;
      recommendation = null;
      recommendationError = null;
    } catch (e) {
      if (epoch != _recommendationEpoch || _disposed) return;
      recommendation = null;
      recommendationError = e;
    }
    if (notify) _notify();
  }

  bool get _nativeRecorder =>
      !kIsWeb &&
      [
        TargetPlatform.android,
        TargetPlatform.iOS,
      ].contains(defaultTargetPlatform);

  Future<void> initialize({bool deferHistory = false}) async {
    final before = revision;
    if (_nativeRecorder) await poll();
    if (revision == before) {
      await _read(() => _load(deferHistory: deferHistory));
    }
    if (!_nativeRecorder || _disposed || _suspended) return;
    try {
      capabilities =
          jsonDecode(await api.capabilities()) as Map<String, dynamic>;
    } catch (e) {
      error = e;
      _notify();
    }
    if (profile.healthEnabled) {
      // Optional post-workout discovery must not block local readiness.
      unawaited(syncHealth());
    }
  }

  Future<void> poll() async {
    if (_disposed || _suspended) return;
    if (_polling) return _pollDone!.future;
    _polling = true;
    final done = _pollDone = Completer<void>();
    var retry = false;
    try {
      var raw = await api.state();
      if (raw == null) {
        _pendingAck = null;
        if (_starting) return;
        for (final row in await repository.recoverable()) {
          if (row['runtime_json'] == null) {
            // Interrupted before the native start was committed: no measured data exists.
            await repository.cancelStart(row['id'] as String);
          } else {
            await api.recover(row['runtime_json'] as String);
            // Restore the paused state before the onboarding gate decides
            // whether a welcome screen is safe to show.
            raw = await api.state();
            retry = raw == null;
            break;
          }
        }
        if (raw == null) return;
      }
      final state = jsonDecode(raw) as Map<String, dynamic>;
      final id = state['sessionId'] as String;
      if (id != _lastSessionId) {
        _lastSessionId = id;
        _lastSequence = -1;
      }
      final completed = state['status'] == 'completed';
      if (completed && _pendingAck == id) {
        await _acknowledge(id);
        error = null;
        _notify();
        return;
      }
      if (completed) {
        _saving = true;
        _saveFailed = false;
        // The summary is only available after the final samples and the
        // completion transaction succeed. Keep the last checkpoint usable.
        runtime ??= {...state, 'status': 'paused'};
        _notify();
      } else {
        runtime = state;
        await repository.saveRuntime(state);
      }
      var more = true;
      while (more) {
        final values =
            (jsonDecode(await api.samples(_lastSequence)) as List)
                .map((v) => Map<String, dynamic>.from(v as Map))
                .toList();
        if (values.isNotEmpty) {
          await repository.saveSamples(id, values);
          _lastSequence = (values.last['sequence'] as num).toInt();
        }
        more = completed && values.length == 1000;
      }
      if (completed) {
        await repository.saveRuntime(state);
        _saving = false;
        _saveFailed = false;
        _pendingAck = id;
        runtime = state;
        _notify();
        // Lost acknowledgement is retried by the next poll. The local
        // record is already durable and must not be rewritten on replay.
        await load();
        await _acknowledge(id);
      }
      error = null;
      _notify();
    } catch (e) {
      retry = true;
      if (_saving) {
        _saving = false;
        _saveFailed = true;
      }
      error = e;
      _notify();
    } finally {
      _polling = false;
      _updatePolling(retry: retry);
      done.complete();
    }
  }

  void _updatePolling({bool retry = false}) {
    final needed =
        active ||
        _starting ||
        _saving ||
        _saveFailed ||
        _pendingAck != null ||
        retry;
    if (needed && !_disposed && !_suspended && _nativeRecorder) {
      _timer ??= Timer.periodic(const Duration(seconds: 1), (_) => poll());
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  Future<void> _acknowledge(String id) async {
    await api.acknowledge(id);
    _pendingAck = null;
    _lastSessionId = null;
    _lastSequence = -1;
    unawaited(syncHealth());
  }

  Future<void> _suspendPolling() async {
    _suspended = true;
    _timer?.cancel();
    _timer = null;
    await _pollDone?.future;
    await Future.wait(_reads.map((r) => r.future).toList());
  }

  void _resumePolling() {
    _suspended = false;
    // A restore may introduce an active session even if no timer was running.
    if (_nativeRecorder && !_disposed) unawaited(poll());
  }

  Future<void> discard() async {
    await _discard();
  }

  /// A delayed tap on "cancel start" must not discard a run that has begun
  /// since the last visible countdown tick, or a different session.
  Future<bool> cancelCountdown() async {
    final id = runtime?['sessionId'] as String?;
    if (id == null || _saving || _suspended || _disposed) return false;
    final cancelled = await _discard(countdownId: id);
    if (!cancelled) await poll();
    return cancelled;
  }

  Future<bool> _discard({String? countdownId}) async {
    final wasPolling = _timer != null;
    await _suspendPolling();
    try {
      if (countdownId != null) {
        final raw = await api.state();
        if (raw == null) return false;
        final state = jsonDecode(raw) as Map<String, dynamic>;
        if (state['sessionId'] != countdownId ||
            state['status'] == 'completed' ||
            (state['countdown'] as num? ?? 0) <= 0 ||
            (state['activeSeconds'] as num? ?? 0) > 0) {
          return false;
        }
      }
      await api.discard();
      final id = countdownId ?? _lastSessionId;
      if (id != null) await repository.cancelStart(id);
      runtime = null;
      _lastSessionId = null;
      _lastSequence = -1;
      await _load();
      return true;
    } finally {
      _suspended = false;
      if (wasPolling) _updatePolling();
    }
  }

  Future<String> prepare(CardioWorkout workout, String locale) => api.prepare(
    !workout.indoor,
    profile.planning.audio == false ? '' : locale,
  );

  static const _preview = MethodChannel('trainy/cardio_preview');

  Future<bool> previewSpeech(String text, String locale) =>
      _voiceAction('speak', {'text': text, 'locale': locale});

  Future<bool> offlineVoiceReady(String locale) =>
      _voiceAction('voiceReady', {'locale': locale});

  Future<bool> openVoiceInstaller() => _voiceAction('installVoice');

  Future<bool> _voiceAction(String method, [Map<String, String>? args]) async {
    if (active || profile.planning.audio == false) return false;
    try {
      return await _preview.invokeMethod<bool>(method, args) ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<void> stopPreview() async {
    try {
      await _preview.invokeMethod<bool>('stop');
    } on PlatformException {
      // A failed preview must never prevent recording.
    } on MissingPluginException {
      // Unsupported platform.
    }
  }

  Future<void> start(
    CardioWorkout workout,
    CardioTranslate t,
    String locale, {
    String? occurrenceId,
    bool waitForGps = false,
    bool? audioEnabled,
  }) async {
    if (active || _starting) throw StateError('active_session');
    if (workout.indoor &&
        workout.steps.any((s) => s.goal == StepGoal.distance)) {
      throw StateError('indoor_distance');
    }
    final steps = CardioTraining.recordingSteps(
      workout,
      profile.units,
      t,
      locale,
    );
    final messages = CardioTraining.recordingMessages(workout, t, locale);
    await poll();
    if (active || _starting || _saving || _pendingAck != null) {
      throw StateError('active_session');
    }
    _starting = true;
    late final String id;
    try {
      id = await repository.begin(workout, occurrenceId: occurrenceId);
    } catch (_) {
      _starting = false;
      rethrow;
    }
    try {
      await api.start(
        jsonEncode({
          'version': 1,
          'measurementVersion': 2,
          'trackingRules': {
            for (final key in [
              'paceWindowSeconds',
              'positionWindowSeconds',
              'paceToleranceSecondsPerKm',
              'paceSustainedSeconds',
              'paceGraceSeconds',
              'paceCooldownSeconds',
            ])
              key: RunningRules.bundled.number(key),
          },
          'sessionId': id,
          'workoutId': workout.id,
          'name': workout.name,
          'sport': workout.sport.name,
          'indoor': workout.indoor,
          'autoPause': workout.autoPause,
          'waitForGps': !workout.indoor && waitForGps,
          'audioEnabled': audioEnabled ?? profile.planning.audio ?? true,
          'locale': locale,
          'steps': steps,
          'startedAt': DateTime.now().toUtc().millisecondsSinceEpoch,
          'messages': messages,
          'unitMeters': CardioUnits.distanceUnit(profile.units),
          'cooldown': workout.cooldown.map((s) => s.toJson()).toList(),
        }),
      );
      // An app-resume read issued during native startup may still be returning
      // its pre-start state. Read once after it before scheduling active ticks.
      await _pollDone?.future;
      await poll();
    } catch (_) {
      final saved = await api.state();
      if (saved == null) {
        await repository.cancelStart(id);
      } else {
        await poll();
      }
      rethrow;
    } finally {
      _starting = false;
    }
  }

  Future<void> pause() async {
    await api.pause();
    await poll();
  }

  Future<void> resume() async {
    await api.resume();
    await poll();
  }

  Future<void> finish() async {
    if (_saving) return;
    await _pollDone?.future;
    if (_disposed || _suspended || _saving) return;
    if (!_saveFailed) await api.finish();
    await poll();
  }

  Future<void> setAudioEnabled(bool enabled) async {
    if (active) {
      await api.setAudioEnabled(enabled);
      await poll();
    }
    await repository.saveProfile(
      AthleteRunningProfile.fromJson({
        ...profile.toJson(),
        'planning': {...profile.planning.toJson(), 'audio': enabled},
      }),
    );
    await load();
  }

  void clearCompleted() {
    if (!active) {
      runtime = null;
      _notify();
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    DataOperation.instance.unregister(this);
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }
}
