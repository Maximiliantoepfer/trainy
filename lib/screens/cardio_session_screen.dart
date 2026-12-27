import 'dart:async';
import '../widgets/hold_to_finish_button.dart';
import '../widgets/session_assignment.dart';
import '../widgets/offline_voice_setup.dart';
import '../models/cardio_recording.dart';
import '../repositories/cardio_recordings.dart';
import '../services/cardio_training.dart';
import '../services/training_completion.dart';
import 'package:intl/intl.dart' show NumberFormat;
import '../services/cardio_speech.dart';
import '../themes/app_theme.dart';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../widgets/running_recommendation_card.dart';
import '../widgets/cardio_route_view.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:video_player/video_player.dart';
import '../l10n/cardio_l10n.dart';
import '../models/cardio.dart';
import '../providers/cardio_provider.dart';

Future<void> startCardioWorkout(
  BuildContext context,
  CardioWorkout original, {
  String? occurrenceId,
}) async {
  final provider = context.read<CardioProvider>();
  var workout = CardioTraining.effectiveWorkout(original, provider.profile);
  try {
    if (provider.active) {
      await Navigator.of(
        context,
      ).push(MaterialPageRoute(builder: (_) => const CardioSessionScreen()));
      return;
    }
    if (workout.indoor &&
        workout.steps.any((s) => s.goal == StepGoal.distance)) {
      if (workout.steps.any((s) => s.goal == StepGoal.distance && !s.hasPace)) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.session('distanceNeedsTime'))),
        );
        return;
      }
      final convert = await showDialog<bool>(
        context: context,
        builder:
            (ctx) => AlertDialog(
              title: Text(ctx.cardio('indoor')),
              content: Text(ctx.cardio('indoorInfo')),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text(ctx.cardio('cancel')),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(ctx.cardio('convert')),
                ),
              ],
            ),
      );
      if (convert != true || !context.mounted) return;
      workout = workout.timeReplacement();
    }
    if (workout.indoor && provider.capabilities['indoorBackground'] != true) {
      final proceed = await showDialog<bool>(
        context: context,
        builder:
            (ctx) => AlertDialog(
              title: Text(ctx.cardio('indoor')),
              content: Text(ctx.cardio('backgroundLimited')),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text(ctx.cardio('cancel')),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(ctx.cardio('continueLabel')),
                ),
              ],
            ),
      );
      if (proceed != true || !context.mounted) return;
    }
    final choice = await _prepareStart(context, provider, workout);
    if (choice == null || !context.mounted) return;
    workout = choice.workout;
    if (workout.warmup.isNotEmpty) {
      final ready = await Navigator.of(context).push<bool>(
        MaterialPageRoute(
          builder:
              (_) => CardioRoutinePlayer(
                steps: workout.warmup,
                cooling: false,
                audioEnabled: choice.audio,
              ),
        ),
      );
      if (ready != true || !context.mounted) return;
    }
    final t = context.cardio;
    final locale = Localizations.localeOf(context).toLanguageTag();
    await provider.start(
      workout,
      t,
      locale,
      occurrenceId: occurrenceId,
      waitForGps: choice.waitForGps,
      audioEnabled: choice.audio,
    );
    if (context.mounted) {
      await Navigator.of(
        context,
      ).push(MaterialPageRoute(builder: (_) => const CardioSessionScreen()));
    }
  } catch (error) {
    if (context.mounted) {
      await _recordingError(
        context,
        provider,
        workout.indoor,
        error,
        'startError',
      );
    }
  }
}

Future<void> _recordingError(
  BuildContext context,
  CardioProvider provider,
  bool indoor,
  Object error,
  String fallback,
) async {
  if (error is PlatformException &&
      const {
        'location_disabled',
        'approximate',
        'denied',
      }.contains(error.code)) {
    await _permissionDialog(context, provider, indoor, error.code);
    return;
  }
  ScaffoldMessenger.of(
    context,
  ).showSnackBar(SnackBar(content: Text(context.cardio(fallback))));
}

Future<void> _permissionDialog(
  BuildContext context,
  CardioProvider provider,
  bool indoor,
  String permission,
) async {
  final german = Localizations.localeOf(context).languageCode == 'de';
  final reason =
      indoor
          ? context.session(
            Theme.of(context).platform == TargetPlatform.iOS
                ? 'indoorHealth'
                : 'indoorPermission',
          )
          : switch (permission) {
            'location_disabled' =>
              german
                  ? 'Aktiviere den Standortdienst, um draußen eine Route aufzuzeichnen.'
                  : 'Enable location services to record an outdoor route.',
            'approximate' =>
              german
                  ? 'Aktiviere „Genauer Standort“ in den App-Berechtigungen.'
                  : 'Enable precise location in the app permissions.',
            _ =>
              german
                  ? 'Indoor-Training ist ohne GPS möglich.'
                  : 'Indoor workouts are available without GPS.',
          };
  await showDialog<void>(
    context: context,
    builder:
        (ctx) => AlertDialog(
          scrollable: true,
          title: Text(ctx.cardio(indoor ? 'indoor' : 'locationDenied')),
          content: Text(reason),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(ctx.cardio('cancel')),
            ),
            FilledButton(
              onPressed: () async {
                Navigator.pop(ctx);
                try {
                  await provider.api.openSettings();
                } catch (_) {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(context.cardio('error'))),
                    );
                  }
                }
              },
              child: Text(ctx.cardio('openSettings')),
            ),
          ],
        ),
  );
}

typedef _StartChoice = ({CardioWorkout workout, bool waitForGps, bool audio});

Future<_StartChoice?> _prepareStart(
  BuildContext context,
  CardioProvider provider,
  CardioWorkout workout,
) async {
  final locale = Localizations.localeOf(context).toLanguageTag();
  final permission = await provider.prepare(workout, locale);
  if (!context.mounted) return null;
  if (permission != 'ready' && permission != 'ready_silent') {
    await _permissionDialog(context, provider, workout.indoor, permission);
    return null;
  }
  final enabled = provider.profile.planning.audio != false;
  if (workout.indoor && !enabled) {
    return (workout: workout, waitForGps: false, audio: false);
  }
  final outdoor = !workout.indoor;
  final hasDistance = workout.steps.any((s) => s.goal == StepGoal.distance);
  CardioWorkout? timed = workout;
  if (hasDistance) {
    try {
      timed = workout.timeReplacement();
      timed.validate();
    } on FormatException {
      timed = null;
    }
  }
  final timedWorkout = timed;
  final first =
      CardioTraining.recordingSteps(
        workout,
        provider.profile.units,
        context.cardio,
        locale,
      ).first;
  var speechAvailable = enabled && permission == 'ready';
  var listening = false;
  var triedPreview = false;
  try {
    return await showDialog<_StartChoice>(
      context: context,
      builder:
          (ctx) => StatefulBuilder(
            builder:
                (ctx, update) => AlertDialog(
                  scrollable: true,
                  title: Text(workout.name),
                  content: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(first['startCue'] as String),
                      if (outdoor) ...[
                        const SizedBox(height: 12),
                        Text(ctx.session('gpsHint')),
                        if (timedWorkout != null) Text(ctx.session('noFix')),
                      ],
                      if (speechAvailable)
                        TextButton.icon(
                          icon: const Icon(Icons.volume_up_outlined),
                          label: Text(ctx.session('listen')),
                          onPressed:
                              listening
                                  ? null
                                  : () async {
                                    triedPreview = true;
                                    update(() => listening = true);
                                    final ok = await provider.previewSpeech(
                                      first['startCue'] as String,
                                      locale,
                                    );
                                    if (ctx.mounted) {
                                      update(() {
                                        listening = false;
                                        speechAvailable = ok;
                                      });
                                    }
                                  },
                        )
                      else if (enabled) ...[
                        const SizedBox(height: 12),
                        if (OfflineVoiceSetup.supported)
                          OfflineVoiceSetup(
                            provider: provider,
                            onReady: () => update(() => speechAvailable = true),
                          )
                        else
                          Text(ctx.cardio('audioUnavailable')),
                      ],
                    ],
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: Text(ctx.cardio('cancel')),
                    ),
                    if (outdoor && timedWorkout != null)
                      TextButton(
                        onPressed:
                            () => Navigator.pop(ctx, (
                              workout: timedWorkout,
                              waitForGps: false,
                              audio: speechAvailable,
                            )),
                        child: Text(
                          [
                            ctx.session('startNow'),
                            if (hasDistance)
                              CardioUnits.clock(
                                timedWorkout.expandedSteps().fold<double>(
                                  0,
                                  (n, s) => n + s.amount,
                                ),
                              ),
                          ].join(' · '),
                        ),
                      ),
                    FilledButton(
                      onPressed:
                          () => Navigator.pop(ctx, (
                            workout: workout,
                            waitForGps: outdoor,
                            audio: speechAvailable,
                          )),
                      child: Text(
                        outdoor ? ctx.session('gpsStart') : ctx.cardio('start'),
                      ),
                    ),
                  ],
                ),
          ),
    );
  } finally {
    if (triedPreview) await provider.stopPreview();
  }
}

/// Routines intentionally have no repository: they are guided preparation, not tracked efforts.
class CardioRoutinePlayer extends StatefulWidget {
  const CardioRoutinePlayer({
    super.key,
    required this.steps,
    required this.cooling,
    this.audioEnabled = true,
  });
  final List<RoutineStep> steps;
  final bool cooling;
  final bool audioEnabled;
  @override
  State<CardioRoutinePlayer> createState() => _RoutinePlayerState();
}

class _RoutinePlayerState extends State<CardioRoutinePlayer>
    with WidgetsBindingObserver {
  int _index = 0;
  double _seconds = 0;
  bool _playing = false;
  final _watch = Stopwatch();
  Timer? _timer;
  VideoPlayerController? _video;
  int _videoGeneration = 0;
  int _speechGeneration = 0;
  bool _muted = false, _speechFailed = false;
  CardioProvider? _speaker;
  RoutineStep get _step => widget.steps[_index];
  @override
  void initState() {
    super.initState();
    final provider = context.read<CardioProvider?>();
    if (widget.audioEnabled && provider?.profile.planning.audio != false) {
      _speaker = provider;
    }
    WidgetsBinding.instance.addObserver(this);
    if (widget.steps.isNotEmpty) _loadVideo();
    _timer = Timer.periodic(const Duration(milliseconds: 200), (_) {
      if (!_playing || !mounted) return;
      setState(() => _seconds = _watch.elapsedMilliseconds / 1000);
      if (_seconds >= _step.seconds) _next();
    });
  }

  Future<void> _announce() async {
    final speaker = _speaker;
    if (!_playing || _muted || speaker == null) return;
    final generation = ++_speechGeneration;
    final locale = Localizations.localeOf(context).toLanguageTag();
    final text = CardioSpeech.routine(
      _step,
      context.cardio,
      locale,
      cooling: widget.cooling,
      first: _index == 0,
      remaining: (_step.seconds - _seconds).ceil(),
      resuming: _seconds > 0,
    );
    final failed = !await speaker.previewSpeech(text, locale);
    if (mounted && generation == _speechGeneration && _speechFailed != failed) {
      setState(() => _speechFailed = failed);
    }
  }

  void _stopSpeech() {
    if (_speechGeneration == 0) return;
    _speechGeneration++;
    unawaited(_speaker?.stopPreview());
  }

  Future<void> _loadVideo() async {
    final generation = ++_videoGeneration;
    final old = _video;
    _video = null;
    await old?.dispose();
    final asset = 'assets/cardio/videos/${_step.exercise}.mp4';
    try {
      final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
      if (!manifest.listAssets().contains(asset)) return;
      final video = VideoPlayerController.asset(asset);
      await video.initialize();
      await video.setLooping(true);
      if (!mounted || generation != _videoGeneration) {
        await video.dispose();
        return;
      }
      setState(() => _video = video);
      if (_playing) await video.play();
    } catch (_) {
      /* Optional media must never block an offline routine. */
    }
  }

  void _toggle() {
    setState(() => _playing = !_playing);
    if (_playing) {
      _watch.start();
      _video?.play();
      unawaited(_announce());
    } else {
      _watch.stop();
      _video?.pause();
      _stopSpeech();
    }
  }

  void _endRoutine() {
    _watch.stop();
    _playing = false;
    _stopSpeech();
    _speaker = null;
    Navigator.pop(context, true);
  }

  void _next() {
    if (_index + 1 >= widget.steps.length) {
      _endRoutine();
      return;
    }
    setState(() {
      _index++;
      _seconds = 0;
      _watch.reset();
    });
    _loadVideo();
    unawaited(_announce());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && _playing) _toggle();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _watch.stop();
    _stopSpeech();
    _videoGeneration++;
    _video?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.steps.isEmpty) return const SizedBox.shrink();
    return Scaffold(
      appBar: AppBar(
        title: Text(context.cardio(widget.cooling ? 'cooldown' : 'warmup')),
        actions: [
          if (_speaker != null)
            IconButton(
              tooltip: context.session('routineAudio'),
              icon: Icon(
                _muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
              ),
              onPressed: () {
                setState(() => _muted = !_muted);
                if (_muted) {
                  _stopSpeech();
                } else {
                  unawaited(_announce());
                }
              },
            ),
          TextButton(
            onPressed: _endRoutine,
            child: Text(context.cardio('skip')),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Text(
              '${_index + 1} / ${widget.steps.length}',
              style: Theme.of(context).textTheme.labelLarge,
            ),
            if (_speechFailed && !_muted)
              Text(context.cardio('audioUnavailable')),
            const SizedBox(height: 12),
            Text(
              _step.customName.isNotEmpty
                  ? _step.customName
                  : context.cardio(_step.exercise),
              style: Theme.of(context).textTheme.headlineMedium,
            ),
            const SizedBox(height: 24),
            if (_video != null)
              AspectRatio(
                aspectRatio: _video!.value.aspectRatio,
                child: VideoPlayer(_video!),
              )
            else
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    children: [
                      const Icon(Icons.accessibility_new, size: 64),
                      const SizedBox(height: 16),
                      Text(
                        _step.exercise == 'custom'
                            ? _step.instructions
                            : context.cardio('${_step.exercise}Instruction'),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        context.cardio('mediaPending'),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: 24),
            Text(
              CardioUnits.clock(math.max(0, _step.seconds - _seconds)),
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.displayLarge,
            ),
            const SizedBox(height: 16),
            LinearProgressIndicator(
              value: (_seconds / _step.seconds).clamp(0, 1),
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: _toggle,
              icon: Icon(_playing ? Icons.pause : Icons.play_arrow),
              label: Text(context.cardio(_playing ? 'pause' : 'start')),
            ),
            TextButton(onPressed: _next, child: Text(context.cardio('next'))),
            Text(context.cardio('routineInfo')),
          ],
        ),
      ),
    );
  }
}

class CardioSessionScreen extends StatefulWidget {
  const CardioSessionScreen({super.key});
  @override
  State<CardioSessionScreen> createState() => _SessionState();
}

class _SessionState extends State<CardioSessionScreen> {
  bool _busy = false;
  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) {
        final provider = context.read<CardioProvider>();
        await _recordingError(
          context,
          provider,
          provider.runtime?['indoor'] == true,
          error,
          'error',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _finish() => _run(context.read<CardioProvider>().finish);

  Future<void> _accessibleFinish() async {
    final yes = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(ctx.cardio('confirmFinish')),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(ctx.cardio('cancel')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(ctx.session('finishSave')),
              ),
            ],
          ),
    );
    if (yes == true && mounted) await _finish();
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<CardioProvider>();
    final r = provider.runtime;
    if ((provider.saving || provider.saveFailed) &&
        r?['status'] != 'completed') {
      return Scaffold(
        appBar: AppBar(title: Text(context.cardio('summary'))),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(24),
            children: [
              if (provider.saving) const LinearProgressIndicator(),
              const SizedBox(height: 16),
              Text(
                context.session(provider.saving ? 'saving' : 'saveFailed'),
                style: Theme.of(context).textTheme.titleLarge,
              ),
              if (!provider.saving) ...[
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: _busy ? null : _finish,
                  icon: const Icon(Icons.refresh),
                  label: Text(context.recording('retry')),
                ),
              ],
            ],
          ),
        ),
      );
    }
    if (r == null) {
      return Scaffold(
        appBar: AppBar(),
        body: Center(child: Text(context.cardio('noData'))),
      );
    }
    if (r['status'] == 'completed') return CardioSummaryScreen(runtime: r);
    final steps =
        (r['steps'] as List)
            .map((v) => Map<String, dynamic>.from(v as Map))
            .toList();
    final i = (r['index'] as num?)?.toInt() ?? 0;
    final continuing = r['goalReached'] == true;
    final step =
        continuing
            ? CardioStep(amount: 1, primaryTarget: 'effort')
            : CardioStep.fromJson(steps[i]);
    final progress =
        (r[step.goal == StepGoal.distance ? 'stepMeters' : 'stepSeconds']
                as num?)
            ?.toDouble() ??
        0;
    final amount = (r['stepTargetAmount'] as num?)?.toDouble() ?? step.amount;
    final remaining = math.max(0.0, amount - progress);
    final paused = r['status'] == 'paused';
    final countingDown = (r['countdown'] as num? ?? 0) > 0;
    final waiting =
        !paused &&
        countingDown &&
        r['waitForGps'] == true &&
        r['gps'] != 'gpsReady';
    final units = provider.profile.units;
    final title = r['name'] as String? ?? context.cardio('cardio');
    final phase =
        continuing
            ? context.cardio('continueEasy')
            : steps[i]['displayName'] as String? ??
                context.cardio(step.intensity.name);
    final gps = r['gps'] as String? ?? 'gpsWaiting';
    final seconds = (r['activeSeconds'] as num? ?? 0).toDouble();
    final meters = (r['distanceMeters'] as num? ?? 0).toDouble();
    final average = seconds > 0 ? meters / seconds : null;
    final zones = provider.profile.zones;
    final zoneTwo =
        zones.length > 1 &&
        step.minHeartRate == zones[1].$1 &&
        step.maxHeartRate == zones[1].$2;
    return Scaffold(
      appBar: AppBar(
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            tooltip: context.recording('audio'),
            icon: Icon(
              r['audioEnabled'] == false
                  ? Icons.volume_off_outlined
                  : Icons.volume_up_outlined,
            ),
            onPressed: () async {
              try {
                await provider.setAudioEnabled(r['audioEnabled'] == false);
              } catch (_) {
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(context.cardio('error'))),
                  );
                }
              }
            },
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (countingDown) ...[
              if (paused) ...[
                FilledButton.icon(
                  onPressed: _busy ? null : () => _run(provider.resume),
                  icon: const Icon(Icons.play_arrow),
                  label: Text(context.cardio('resume')),
                ),
                const SizedBox(height: 8),
              ],
              OutlinedButton(
                onPressed:
                    _busy
                        ? null
                        : () => _run(() async {
                          final cancelled = await provider.cancelCountdown();
                          if (cancelled && context.mounted) {
                            Navigator.maybePop(context);
                          }
                        }),
                child: Text(context.session('cancelStart')),
              ),
            ] else ...[
              FilledButton.icon(
                onPressed:
                    _busy
                        ? null
                        : () => _run(paused ? provider.resume : provider.pause),
                icon: Icon(paused ? Icons.play_arrow : Icons.pause),
                label: Text(context.cardio(paused ? 'resume' : 'pause')),
              ),
              const SizedBox(height: 8),
              HoldToFinishButton(
                busy: _busy,
                onFinish: _finish,
                onAccessibleFinish: _accessibleFinish,
              ),
            ],
          ],
        ),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (r['audioEnabled'] != false && r['audioUnavailable'] == true)
              Text(
                context.cardio('audioUnavailable'),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            if (r['storageError'] == true || provider.error != null)
              Text(
                context.cardio('storageError'),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            const SizedBox(height: 16),
            if (countingDown && !waiting && !paused)
              Text(
                '${(r['countdown'] as num).ceil()}',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.displayLarge,
              ),
            Card(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(
                      spacing: 18,
                      runSpacing: 8,
                      children: [
                        if (!countingDown || paused)
                          _RunStatus(
                            paused
                                ? Icons.pause_circle_filled_rounded
                                : Icons.fiber_manual_record,
                            paused && r['autoPaused'] == true
                                ? context.session('autoPaused')
                                : context.cardio(paused ? 'paused' : 'active'),
                            Theme.of(context).colorScheme.primary,
                          ),
                        if (r['indoor'] != true)
                          _RunStatus(
                            gps == 'gpsReady'
                                ? Icons.gps_fixed_rounded
                                : Icons.gps_not_fixed_rounded,
                            context.cardio(waiting ? 'gpsWaiting' : gps),
                            gps == 'gpsReady'
                                ? AppTheme.success(context)
                                : waiting || gps == 'gpsWaiting'
                                ? Theme.of(context).colorScheme.primary
                                : Theme.of(context).colorScheme.error,
                          ),
                        if (r['recovered'] == true)
                          Text(context.cardio('recovered')),
                      ],
                    ),
                    if (waiting) ...[
                      const SizedBox(height: 8),
                      Text(context.session('gpsHint')),
                    ],
                    const SizedBox(height: 12),
                    if (continuing || steps.length > 1)
                      Text(
                        continuing
                            ? context.cardio('goalReached')
                            : '${i + 1} / ${steps.length}',
                        style: Theme.of(context).textTheme.labelLarge,
                      ),
                    if (steps.length > 1 || phase != title) ...[
                      Text(
                        phase,
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                      const SizedBox(height: 12),
                    ],
                    if (continuing)
                      _Metric(
                        context.session('extra'),
                        CardioUnits.clock(r['stepSeconds'] as num? ?? 0),
                      )
                    else ...[
                      Text(
                        '${context.cardio('remaining')} · ${step.goal == StepGoal.time ? CardioUnits.clock(remaining) : CardioUnits.distance(remaining, units, locale: Localizations.localeOf(context).toLanguageTag())}',
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                      const SizedBox(height: 8),
                      LinearProgressIndicator(
                        minHeight: 6,
                        borderRadius: BorderRadius.circular(12),
                        value: amount > 0 ? (progress / amount).clamp(0, 1) : 1,
                      ),
                    ],
                    const SizedBox(height: 16),
                    if (r['indoor'] != true) ...[
                      Text(
                        r['sport'] == 'cycling'
                            ? context.cardio('speed')
                            : context.recording('currentPace'),
                      ),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          r['sport'] == 'cycling'
                              ? CardioUnits.speed(
                                gps == 'gpsReady' && !paused
                                    ? (r['speed'] as num?)?.toDouble()
                                    : null,
                                units,
                              )
                              : CardioUnits.pace(
                                gps == 'gpsReady' && !paused
                                    ? (r['speed'] as num?)?.toDouble()
                                    : null,
                                units,
                              ),
                          style: Theme.of(context).textTheme.displaySmall,
                        ),
                      ),
                      if (r['paceQuality'] == 'uncertain' &&
                          r['gps'] == 'gpsReady')
                        Text(context.recording('paceUncertain')),
                    ],
                    if (!continuing) ...[
                      const SizedBox(height: 8),
                      Text(
                        '${step.hasPace && r['sport'] != 'cycling' ? context.recording('targetPace') : context.cardio('target')} · ${CardioTraining.targetDescription(step, units, context.cardio, cycling: r['sport'] == 'cycling')}',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      if (step.minHeartRate != null &&
                          step.maxHeartRate != null)
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                '${context.recording('orientation')}: ${zoneTwo ? 'Zone 2 · ' : ''}${step.minHeartRate}–${step.maxHeartRate} bpm',
                              ),
                            ),
                            IconButton(
                              icon: const Icon(Icons.info_outline),
                              tooltip: context.recording('orientation'),
                              onPressed:
                                  () => showDialog<void>(
                                    context: context,
                                    builder:
                                        (c) => AlertDialog(
                                          content: Text(
                                            c.recording('zoneHint'),
                                          ),
                                          actions: [
                                            TextButton(
                                              onPressed: () => Navigator.pop(c),
                                              child: const Text('OK'),
                                            ),
                                          ],
                                        ),
                                  ),
                            ),
                          ],
                        ),
                    ],
                    const Divider(height: 24),
                    Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      spacing: 14,
                      runSpacing: 16,
                      children: [
                        _Metric(
                          context.cardio('activeTime'),
                          CardioUnits.clock(seconds),
                        ),
                        if (r['indoor'] != true)
                          _Metric(
                            context.cardio('distance'),
                            CardioUnits.distance(
                              meters,
                              units,
                              locale:
                                  Localizations.localeOf(
                                    context,
                                  ).toLanguageTag(),
                            ),
                          ),
                        if (r['indoor'] != true)
                          _Metric(
                            r['sport'] == 'cycling'
                                ? context.cardio('average')
                                : context.recording('averagePace'),
                            r['sport'] == 'cycling'
                                ? CardioUnits.speed(average, units)
                                : CardioUnits.pace(average, units),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            if (i + 1 < steps.length) ...[
              const SizedBox(height: 12),
              Card(
                margin: EdgeInsets.zero,
                child: ListTile(
                  leading: const Icon(Icons.skip_next_rounded),
                  title: Text(context.cardio('next')),
                  subtitle: Text(
                    steps[i + 1]['startCue'] as String? ??
                        steps[i + 1]['displayName'] as String? ??
                        '',
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _RunStatus extends StatelessWidget {
  const _RunStatus(this.icon, this.label, this.color);
  final IconData icon;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: 16, color: color),
      const SizedBox(width: 6),
      Flexible(
        child: Text(label, style: Theme.of(context).textTheme.labelLarge),
      ),
    ],
  );
}

class _Metric extends StatelessWidget {
  const _Metric(this.label, this.value);
  final String label, value;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(label),
      Text(value, style: Theme.of(context).textTheme.headlineSmall),
    ],
  );
}

class CardioSummaryScreen extends StatefulWidget {
  const CardioSummaryScreen({super.key, required this.runtime, this.snapshot});
  final Map<String, dynamic> runtime;
  final Map<String, dynamic>? snapshot;
  @override
  State<CardioSummaryScreen> createState() => _SummaryState();
}

class _SummaryState extends State<CardioSummaryScreen> {
  int? _effort;
  bool? _discomfort;
  bool _saved = false, _saving = false, _changed = false;
  bool? _talkComfort, _continuous;
  String? _recovery, _runType;
  String _environment = 'unknown';
  Future<List<Map<String, dynamic>>>? _route;
  String? _selected;
  bool _sourceChosen = false;
  Map<String, dynamic> _snapshot = {};
  Map<String, dynamic>? _phone;
  List<CardioRecording> _sources = [];
  int _sourceRevision = -1;
  void _refreshSources() {
    final p = context.read<CardioProvider>();
    _sourceRevision = p.revision;
    final row =
        p.history
            .where((r) => r['id'] == widget.runtime['sessionId'])
            .firstOrNull;
    _snapshot =
        row == null
            ? widget.snapshot ?? {}
            : jsonDecode(row['snapshot_json'] as String)
                as Map<String, dynamic>;
    final original =
        row == null
            ? widget.runtime
            : jsonDecode(row['runtime_json'] as String) as Map<String, dynamic>;
    _sources = CardioRecording.all(_snapshot, original);
    _phone = _sources.where((source) => source.phone).firstOrNull?.runtime;
    if (!_sourceChosen || !_sources.any((r) => r.id == _selected)) {
      _sourceChosen = false;
      _selected = CardioRecording.preferred(_snapshot, original)?.id;
    }
    _route = p.repository.route(
      widget.runtime['sessionId'] as String,
      recordingId: _selected,
    );
  }

  void _select(String id) => setState(() {
    _sourceChosen = true;
    _selected = id;
    _route = context.read<CardioProvider>().repository.route(
      widget.runtime['sessionId'] as String,
      recordingId: id,
    );
  });
  Future<void> _manage() async {
    final id = await showModalBottomSheet<String>(
      context: context,
      builder:
          (c) => SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    c.recording('recordings'),
                    style: Theme.of(c).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 8),
                  Text(c.recording('keepBoth')),
                  for (final source in _sources)
                    ListTile(
                      title: Text(
                        c.recording(source.phone ? 'phone' : 'watch'),
                      ),
                      subtitle: Text(source.source),
                      trailing: const Icon(Icons.delete_outline),
                      onTap: () => Navigator.pop(c, source.id),
                    ),
                ],
              ),
            ),
          ),
    );
    if (id == null || !mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder:
          (c) => AlertDialog(
            title: Text(c.recording('removeRecording')),
            content: Text(c.recording('removeHint')),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c),
                child: Text(c.cardio('cancel')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: Text(c.recording('remove')),
              ),
            ],
          ),
    );
    if (confirmed != true || !mounted) return;
    final p = context.read<CardioProvider>();
    try {
      await p.repository.removeRecording(
        widget.runtime['sessionId'] as String,
        id,
      );
      await p.load();
      if (mounted) setState(_refreshSources);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(context.cardio('error'))));
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _refreshSources();
    final feedback = _snapshot['feedback'] as Map?;
    _effort = (feedback?['rpe'] as num?)?.toInt();
    _discomfort = feedback?['discomfort'] as bool?;
    _talkComfort = feedback?['talkComfort'] as bool?;
    _recovery = feedback?['recovery'] as String?;
    _environment = feedback?['environment'] as String? ?? 'unknown';
    _runType = feedback?['runType'] as String?;
    _continuous = feedback?['continuous'] as bool?;
  }

  bool get _hasAnswer =>
      _effort != null ||
      _discomfort != null ||
      _talkComfort != null ||
      _recovery != null ||
      _environment != 'unknown' ||
      _runType != null ||
      _continuous != null;

  Widget _choices<T>(
    String question,
    Map<T, String> options,
    T? value,
    ValueChanged<T> update,
  ) {
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(question, style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 4),
          if (options.length == 10)
            LayoutBuilder(
              builder: (context, bounds) {
                final minWidth =
                    48.0 +
                    (MediaQuery.textScalerOf(context).scale(14) - 14).clamp(
                      0,
                      20,
                    );
                final columns = bounds.maxWidth >= 5 * minWidth ? 5 : 2;
                return Wrap(
                  runSpacing: 6,
                  children: [
                    for (final option in options.entries)
                      SizedBox(
                        width: bounds.maxWidth / columns,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 2),
                          child: OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(0, 48),
                              padding: EdgeInsets.zero,
                              foregroundColor:
                                  value == option.key
                                      ? Theme.of(context).colorScheme.onPrimary
                                      : null,
                              backgroundColor:
                                  value == option.key
                                      ? Theme.of(context).colorScheme.primary
                                      : null,
                            ),
                            onPressed:
                                _saving
                                    ? null
                                    : () => setState(() {
                                      update(option.key);
                                      _changed = true;
                                      _saved = false;
                                    }),
                            child: Semantics(
                              selected: value == option.key,
                              child: Text(option.value),
                            ),
                          ),
                        ),
                      ),
                  ],
                );
              },
            )
          else
            Wrap(
              spacing: 8,
              children: [
                for (final option in options.entries)
                  ChoiceChip(
                    label: Text(option.value),
                    selected: value == option.key,
                    onSelected:
                        _saving
                            ? null
                            : (selected) {
                              if (!selected) return;
                              setState(() {
                                update(option.key);
                                _changed = true;
                                _saved = false;
                              });
                            },
                  ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _recoveryQuestion() => _choices<String>(
    context.running('recovery'),
    {
      for (final key in ['ready', 'tired', 'poor']) key: context.running(key),
    },
    _recovery,
    (v) => _recovery = v,
  );

  Future<void> _saveFeedback() async {
    if (_saving || !_changed || !_hasAnswer) return;
    final provider = context.read<CardioProvider>();
    setState(() => _saving = true);
    try {
      await provider.repository.feedback(
        widget.runtime['sessionId'] as String,
        _effort,
        _discomfort,
        talkComfort: _talkComfort,
        recovery: _recovery,
        environment: _environment,
        runType: _runType,
        continuous: _continuous,
      );
      await provider.load();
      if (mounted) {
        setState(() {
          _saved = true;
          _changed = false;
        });
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(context.cardio('error'))));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final observed = context.watch<CardioProvider>();
    if (_sourceRevision != observed.revision) _refreshSources();
    final selected = _sources.where((r) => r.id == _selected).firstOrNull;
    final r = selected?.runtime ?? widget.runtime;
    // The watch describes its own measurements. It cannot change the
    // phone's plan completion or the position of section boundaries.
    final plan = _phone ?? r;
    final results = (plan['results'] as List? ?? []).cast<Map>();
    final plannedSeconds = results
        .where((s) => s['continuation'] != true)
        .fold<double>(0, (n, s) => n + (s['seconds'] as num? ?? 0));
    final covered = plan['plannedGpsCoveredSeconds'] as num?;
    final savedWorkout = _snapshot['workout'];
    final assigned = _snapshot['assignedTarget'];
    final workout =
        savedWorkout is Map<String, dynamic>
            ? CardioWorkout.fromJson(savedWorkout)
            : null;
    final fraction =
        workout == null
            ? null
            : TrainingCompletion.running(
              workout,
              plan,
              target:
                  assigned is Map<String, dynamic>
                      ? CardioWorkout.fromJson(assigned)
                      : null,
            );
    final partial =
        _snapshot['assignedPartial'] == true ||
        TrainingCompletion.interrupted(plan) ||
        (fraction != null && fraction < 0.999999);
    final unreliableDistance =
        workout != null &&
        fraction == null &&
        workout.steps.any((s) => s.goal == StepGoal.distance) &&
        TrainingCompletion.unreliableDistance(plan);
    final yesNo = {true: context.running('yes'), false: context.running('no')};
    final pulseSource =
        r['averageHeartRate'] != null
            ? selected
            : _sources
                .where((s) => s.runtime['averageHeartRate'] != null)
                .firstOrNull;
    final pulse =
        r['averageHeartRate'] ?? pulseSource?.runtime['averageHeartRate'];
    final p = context.read<CardioProvider>();
    final seconds = (r['activeSeconds'] as num? ?? 0).toDouble(),
        meters = (r['distanceMeters'] as num? ?? 0).toDouble();
    final cooldown =
        ((_snapshot['workout'] as Map?)?['cooldown'] as List? ??
                widget.runtime['cooldown'] as List? ??
                r['cooldown'] as List? ??
                [])
            .map(
              (v) => RoutineStep.fromJson(Map<String, dynamic>.from(v as Map)),
            )
            .toList();
    return Scaffold(
      appBar: AppBar(title: Text(context.cardio('summary'))),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            r['name'] as String? ?? context.cardio('completed'),
            style: Theme.of(context).textTheme.headlineMedium,
          ),
          const SizedBox(height: 8),
          Text(context.cardio('saved')),
          if (widget.snapshot == null && widget.runtime['sessionId'] is String)
            SessionAssignment(
              key: ValueKey(widget.runtime['sessionId']),
              sessionId: widget.runtime['sessionId'] as String,
            ),
          if (partial || plan['goalReached'] == true)
            Card(
              margin: const EdgeInsets.only(top: 12),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      context.session(partial ? 'partial' : 'goalMet'),
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    if (fraction != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        '${context.session("work")} · ${NumberFormat.percentPattern(Localizations.localeOf(context).toString()).format(fraction)}',
                      ),
                      const SizedBox(height: 8),
                      LinearProgressIndicator(
                        value: fraction,
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ] else if (unreliableDistance)
                      Text(context.session('uncertainDistance')),
                  ],
                ),
              ),
            ),
          const SizedBox(height: 16),
          if (_sources.length > 1) ...[
            Wrap(
              spacing: 8,
              children: [
                for (final source in _sources)
                  ChoiceChip(
                    selected: source.id == _selected,
                    onSelected: (_) => _select(source.id),
                    label: Text(
                      context.recording(source.phone ? 'phone' : 'watch'),
                    ),
                    avatar: Icon(
                      source.phone ? Icons.smartphone : Icons.watch_outlined,
                    ),
                  ),
              ],
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: _manage,
                child: Text(context.recording('recordings')),
              ),
            ),
          ],
          if (selected != null && !selected.phone) ...[
            Text(
              selected.source,
              style: Theme.of(context).textTheme.labelMedium,
            ),
            const SizedBox(height: 8),
          ],
          GestureDetector(
            onHorizontalDragEnd: (details) {
              if (_sources.length > 1) {
                final index = _sources.indexWhere((s) => s.id == _selected);
                _select(
                  _sources[(index + (details.primaryVelocity! < 0 ? 1 : -1)) %
                          _sources.length]
                      .id,
                );
              }
            },
            child: Wrap(
              spacing: 24,
              runSpacing: 16,
              children: [
                _Metric(
                  context.cardio(
                    r['durationBasis'] == 'elapsed' ? 'elapsed' : 'activeTime',
                  ),
                  CardioUnits.clock(seconds),
                ),
                if (r['distanceMeasured'] != false &&
                    r['distanceMeters'] != null &&
                    (r['indoor'] != true || r['distanceMeasured'] == true))
                  _Metric(
                    context.cardio('distance'),
                    CardioUnits.distance(meters, p.profile.units),
                  ),
                if (seconds > 0 && meters > 0)
                  _Metric(
                    context.cardio('average'),
                    CardioUnits.pace(meters / seconds, p.profile.units),
                  ),
                if (pulse != null)
                  _Metric(
                    '${context.cardio('heartRate')}${pulseSource?.id != selected?.id ? ' · ${context.recording(pulseSource!.phone ? 'phone' : 'watch')}' : ''}',
                    '${(pulse as num).round()} bpm',
                  ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          FutureBuilder<List<Map<String, dynamic>>>(
            future: _route,
            builder:
                (c, s) =>
                    !s.hasData
                        ? const SizedBox.shrink()
                        : CardioRouteView(
                          key: ValueKey(_selected),
                          samples: s.data!,
                        ),
          ),
          if (cooldown.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: FilledButton.icon(
                icon: const Icon(Icons.play_arrow),
                label: Text(context.cardio('cooldown')),
                onPressed:
                    () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder:
                            (_) => CardioRoutinePlayer(
                              steps: cooldown,
                              cooling: true,
                              audioEnabled:
                                  widget.runtime['audioEnabled'] != false,
                            ),
                      ),
                    ),
              ),
            ),
          if (results.isNotEmpty && _phone != null && selected?.phone == false)
            Text(context.session('plannedSteps')),
          for (final raw in results)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                raw['continuation'] == true
                    ? context.session('extra')
                    : raw['name'] as String? ?? '',
              ),
              subtitle: Text(
                [
                  CardioUnits.clock(raw['seconds'] as num? ?? 0),
                  if (plan['indoor'] != true)
                    CardioUnits.distance(
                      (raw['meters'] as num? ?? 0).toDouble(),
                      p.profile.units,
                    ),
                ].join(' · '),
              ),
            ),
          if (covered != null && plannedSeconds > 0 && plan['indoor'] != true)
            Text(
              '${context.session('planCoverage')} · ${((covered / plannedSeconds).clamp(0, 1) * 100).round()}%',
            ),
          if (r['indoor'] != true &&
              r['source'] == null &&
              r['gpsCoveredSeconds'] != null)
            Text(
              '${context.cardio('sensorCoverage')} · ${seconds == 0 ? 0 : (((r['gpsCoveredSeconds'] as num? ?? 0) / seconds).clamp(0, 1) * 100).round()}% GPS',
            ),
          const Divider(height: 32),
          Text(
            context.session('optional'),
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 4),
          Text(context.session('feedbackHint')),
          _choices<int>(
            context.cardio('rpe'),
            {for (var i = 1; i <= 10; i++) i: '$i'},
            _effort,
            (v) => _effort = v,
          ),
          _choices<bool>(
            context.cardio('discomfort'),
            yesNo,
            _discomfort,
            (v) => _discomfort = v,
          ),
          if (plan['sport'] == 'running') ...[
            _choices<bool>(
              context.running('talkComfort'),
              yesNo,
              _talkComfort,
              (v) => _talkComfort = v,
            ),
            if (widget.snapshot != null || _recovery != null)
              _recoveryQuestion()
            else
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text(context.session('later')),
                children: [_recoveryQuestion()],
              ),
            _choices<String>(
              context.running('environment'),
              {
                for (final key in ['unknown', 'flat', 'hills', 'heat'])
                  key: context.running(key),
              },
              _environment == 'unknown' ? null : _environment,
              (v) => _environment = v,
            ),
            if (_snapshot['health'] != null) ...[
              const SizedBox(height: 16),
              Text(context.forecast('healthEvidence')),
              _choices<bool>(
                context.forecast('continuous'),
                yesNo,
                _continuous,
                (v) => _continuous = v,
              ),
              _choices<String>(
                context.running('runType'),
                {
                  for (final key in ['easy', 'otherRun'])
                    key: context.running(key),
                },
                _runType,
                (v) => _runType = v,
              ),
            ],
          ],
          const SizedBox(height: 16),
          FilledButton(
            onPressed:
                _changed && !_saving && _hasAnswer ? _saveFeedback : null,
            child: Text(
              context.session(_saved ? 'feedbackSaved' : 'saveFeedback'),
            ),
          ),
          if (_saved) const RunningRecommendationCard(),
        ],
      ),
    );
  }
}

Map<String, dynamic> cardioHistoryRuntime(Map<String, Object?> row) =>
    CardioRecording.display(row);
