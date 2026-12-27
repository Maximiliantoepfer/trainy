import '../models/training_program.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../l10n/planning_l10n.dart';
import '../l10n/running_pace_l10n.dart';
import '../l10n/cardio_l10n.dart';
import '../models/cardio.dart';
import '../providers/cardio_provider.dart';
import '../repositories/training_program_repository.dart';
import '../services/profile_readiness.dart';
import '../services/running_assessment.dart';
import '../widgets/profile_question.dart';
import '../models/running_preferences.dart';
import '../widgets/favorite_routes_editor.dart';
import 'running_replan_screen.dart';

class CardioProfileScreen extends StatefulWidget {
  const CardioProfileScreen({
    super.key,
    required this.provider,
    this.setupRepository,
    this.initialQuestion,
    this.offerReplan = true,
    this.planDays,
    this.planCount,
    this.planMinutes,
    this.dailyLimit,
    this.reassess = false,
    this.planGoal,
  });
  final CardioProvider provider;
  final TrainingProgramRepository? setupRepository;
  final String? initialQuestion;
  final bool offerReplan;
  final List<int>? planDays;
  final int? planCount, planMinutes, dailyLimit;
  final bool reassess;
  final String? planGoal;
  @override
  State<CardioProfileScreen> createState() => _CardioProfileScreenState();
}

class _CardioProfileScreenState extends State<CardioProfileScreen> {
  final _form = GlobalKey<FormState>();
  final _fields = <String, TextEditingController>{};
  final _originalText = <String, String>{};
  final _canonical = <String, double>{};
  final _confirmed = <String>{};
  final _planning = <String, dynamic>{};
  List<int> _availableDays = [1, 2, 3, 4, 5, 6, 7];
  static const _adaptive = {
    'goal',
    'complaints',
    'walkMinutes',
    'walkPreparation',
    'weeklyMinutes',
    'longestMinutes',
    'longestDate',
    'longestEffort',
    'desiredDays',
    'availableDays',
    'minutesPerSession',
    'hardTrainingDays',
    'highLoadTolerated',
    'pulseSource',
    'zoneMethod',
    'routePreference',
    'walkBreaks',
    'audio',
    'customDayBudgets',
    'routeMeters',
    'breakWeeks',
  };
  late final _repo =
      widget.setupRepository ??
      TrainingProgramRepository(database: widget.provider.repository.db);
  late AthleteRunningProfile _original;
  // A complete profile can edit the reference without revisiting other pages.
  late final bool _referenceOnly =
      widget.initialQuestion == 'reference' &&
      ProfileReadiness.running(_original).isEmpty;
  late double? _originalSeconds;
  AthleteRunningProfile? _history;
  String _loadSource = 'unknown';
  RunningLevel? _level;
  int? _months, _frequency;
  double? _volume;
  String? _kind, _error;
  DateTime? _date;
  bool _returning = false,
      _otherDistance = false,
      _ready = false,
      _busy = false;
  String _current = 'goal';
  final _trail = <String>[];
  bool _showDetails = false;
  bool _failedWrite = false;
  static const _details = {
    'reference',
    'referenceKind',
    'testDate',
    'restPulse',
    'maxPulse',
    'pulseSource',
    'zoneMethod',
    'routes',
    'hardTrainingDays',
    'customDayBudgets',
    'longest',
    'week',
  };
  bool get _sharedWeek =>
      widget.planDays != null &&
      widget.planCount != null &&
      widget.planMinutes != null;
  bool get _advanced =>
      !_returning &&
      (_level == RunningLevel.intermediate ||
          _level == RunningLevel.experienced);
  bool get _walk =>
      _fields.containsKey('continuous') && (_number('continuous') ?? 30) < 30;
  bool get _hasLong =>
      _planning['longestMinutes'] != null ||
      (_fields.containsKey('longest') && _meters('longest') > 0);
  String get _draftKey =>
      widget.initialQuestion != null
          ? 'running-profile:${widget.initialQuestion}'
          : widget.reassess
          ? 'running-profile:restart'
          : 'running-profile';
  Future<void> _writes = Future.value();
  List<String> get _steps => [
    'goal',
    'complaints',
    'level',
    if (_advanced) 'experience',
    if (_returning) 'breakWeeks',
    'continuous',
    if (_walk) 'walkMinutes',
    'frequency',
    if (_advanced) 'longest',
    if (_hasLong) ...['longestDate', 'longestEffort'],
    if (!_sharedWeek) 'week',
    if (_advanced && _level == RunningLevel.experienced) 'highLoadTolerated',
    'review',
  ];

  String _page(String key) => switch (key) {
    'availableDays' || 'desiredDays' || 'minutesPerSession' => 'week',
    'walkPreparation' => 'walkMinutes',
    'volume' || 'weeklyMinutes' => 'frequency',
    'referenceKind' when _seconds == null => 'reference',
    _ => key,
  };

  void _open(String key) {
    if (_current == key) return;
    if (key == 'review' && _trail.contains('review')) {
      // Finishing a detail opened from the review should not add a loop
      // back through the same review and the just-confirmed detail.
      _trail.removeRange(_trail.lastIndexOf('review'), _trail.length);
    } else {
      _trail.add(_current);
    }
    _current = key;
  }

  String _nextMissing() {
    final missing = ProfileReadiness.running(_profile()).map(_page).toSet();
    if (_advanced && !_confirmed.contains('longest') && !_hasLong) {
      missing.add('longest');
    }
    if (_advanced &&
        _level == RunningLevel.experienced &&
        _planning['highLoadTolerated'] == null) {
      missing.add('highLoadTolerated');
    }
    return _steps.where(missing.contains).firstOrNull ??
        missing.firstOrNull ??
        'review';
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  Future<void> _load() async {
    try {
      final p = widget.provider.profile;
      _original = p;
      final best =
          _referenceOnly &&
          p.bestSeconds != null &&
          (p.referenceSeconds == null ||
              p.isMaximal ||
              p.referenceKind != 'runWalk' &&
                  p.hasRecentBenchmark(DateTime.now()));
      _originalSeconds = best ? p.bestSeconds : p.referenceSeconds;
      final meters =
          best
              ? p.bestMeters
              : _referenceOnly && _originalSeconds == null
              ? 5000.0
              : p.referenceMeters;
      _planning.addAll(p.planning.toJson());
      _planning['customDayBudgets'] = p.planning.dayMinutes.isNotEmpty;
      _planning['audio'] ??= true;
      _planning['walkBreaks'] ??= true;
      _availableDays =
          p.setupVersion == 0 ? [1, 2, 3, 4, 5, 6, 7] : [...p.weekdays];
      _loadSource = p.loadSource;
      final unit = CardioUnits.distanceUnit(p.units);
      final locale = Localizations.localeOf(context).toString();
      String distance(double m) =>
          NumberFormat('0.########', locale).format(m / unit);
      final values = <String, String>{
        'distance': distance(meters),
        'time':
            _originalSeconds == null
                ? ''
                : CardioUnits.clock(_originalSeconds!),
        'continuous':
            p.confirmedAnswers.contains('continuous') || p.continuousMinutes > 0
                ? '${p.continuousMinutes}'
                : '',
        'longest': p.longestMeters == 0 ? '' : distance(p.longestMeters),
        'restPulse': p.restingHeartRate?.toString() ?? '',
        'maxPulse': p.maximumHeartRate?.toString() ?? '',
      };
      _canonical.addAll({'distance': meters, 'longest': p.longestMeters});
      _originalText.addAll(values);
      _level = p.level;
      _months =
          p.confirmedAnswers.contains('experience') ? p.experienceMonths : null;
      _frequency = p.recentRunsPerWeek;
      _volume =
          p.weeklyMeters == 0 && p.loadSource == 'unknown'
              ? null
              : p.weeklyMeters;
      _kind = best ? 'maximal' : p.referenceKind;
      _date = best ? p.bestDate : p.referenceDate;
      _returning = p.returningAfterBreak;
      _confirmed.addAll(p.confirmedAnswers);
      final draft = await _repo.draft(_draftKey);
      if (!mounted) return;
      String? restoredStep;
      if (draft != null) {
        _planning.addAll(
          Map<String, dynamic>.from(draft['planning'] as Map? ?? {}),
        );
        if (draft['availableDays'] is List) {
          _availableDays = List<int>.from(draft['availableDays'] as List);
        }
        // Older values survive, but visited flags never count as confirmation.
        final saved = Map<String, dynamic>.from(draft['fields'] as Map? ?? {});
        for (final key in values.keys) {
          if (saved[key] is String) values[key] = saved[key] as String;
        }
        final oldUnit = CardioUnits.distanceUnit(
          DistanceSystem.values.byName(
            draft['units'] as String? ?? p.units.name,
          ),
        );
        for (final key in ['distance', 'longest']) {
          final exact = (draft['canonicalMeters'] as Map?)?[key] as num?;
          final meters =
              exact?.toDouble() ??
              (double.tryParse(values[key]!.replaceAll(',', '.')) ?? 0) *
                  oldUnit;
          _canonical[key] = meters;
          values[key] = key == 'longest' && meters == 0 ? '' : distance(meters);
          _originalText[key] = values[key]!;
        }
        if (draft['paceMode'] == true) {
          final pace = CardioUnits.parseDuration(values['time']!);
          if (pace != null) {
            values['time'] = CardioUnits.clock(
              pace * _canonical['distance']! / oldUnit,
            );
          }
        }
        _level =
            RunningLevel.values
                .where((l) => l.name == draft['level'])
                .firstOrNull ??
            _level;
        if ([1, 2].contains(draft['version'])) {
          _months = draft['months'] as int?;
          _frequency = draft['frequency'] as int?;
          _volume = (draft['volume'] as num?)?.toDouble();
          _loadSource = draft['loadSource'] as String? ?? 'unknown';
          _kind = draft['kind'] as String?;
          _date = DateTime.tryParse(draft['date'] as String? ?? '');
          _returning = draft['returning'] == true;
          _confirmed
            ..clear()
            ..addAll(List<String>.from(draft['confirmed'] as List? ?? []));
          if (draft['version'] == 2) restoredStep = draft['stepKey'] as String?;
        }
      }
      // Only external appointments belong in the profile. Strength slots are
      // accounted for by the plan engine on their actual dates.
      if (!_confirmed.contains('hardTrainingDays')) {
        _planning['hardTrainingDays'] = <int>[];
      }
      if (!_confirmed.contains('complaints')) _planning['complaints'] = null;
      if (!_confirmed.contains('goal')) _planning['goal'] = null;
      if (widget.planGoal?.isNotEmpty == true && draft == null) {
        _planning['goal'] = widget.planGoal;
      }
      if (_sharedWeek) {
        _availableDays = widget.planDays!.toSet().toList()..sort();
        _planning['desiredDays'] = widget.planCount;
        // A shared time limit is a default, not seven permanent overrides.
        // Otherwise later edits of the session length would have no effect.
        _planning['minutesPerSession'] = widget.planMinutes!.clamp(
          10,
          widget.dailyLimit ?? 300,
        );
        _confirmed.addAll([
          'availableDays',
          'desiredDays',
          'minutesPerSession',
        ]);
      }
      if (_kind == null && values['time']!.isEmpty) _kind = 'none';
      if (widget.reassess && draft == null) {
        _confirmed.removeAll([
          'level',
          'complaints',
          'breakWeeks',
          'continuous',
          'frequency',
          'volume',
          'walkPreparation',
          'walkMinutes',
        ]);
        _planning['complaints'] = null;
        _planning['breakWeeks'] = null;
        _planning['walkPreparation'] = null;
        _planning['walkMinutes'] = null;
        _returning = false;
        _level = null;
      }
      _otherDistance = _canonical['distance'] != 5000;
      for (final entry in values.entries) {
        _fields[entry.key] = TextEditingController(text: entry.value)
          ..addListener(_persist);
      }
      // Conditional questions depend on restored controller values. Resolve
      // the named step only after all those values have been installed.
      final restored =
          _referenceOnly ? 'reference' : restoredStep ?? widget.initialQuestion;
      final page = restored == null ? null : _page(restored);
      _current =
          page != null &&
                  (_steps.contains(page) ||
                      _details.contains(page) ||
                      RegExp(r'^zone[0-5]$').hasMatch(page))
              ? page
              : _nextMissing();
      if (widget.initialQuestion == null && _sharedWeek && _current == 'week') {
        _current = _nextMissing();
      }
      if (page == 'reference' && _kind == 'none') _kind = null;
      setState(() => _ready = true);
      if (_referenceOnly) return;
      // History is a suggestion, never an implicit answer to a required question.
      try {
        final suggested = await _repo.withRecentLoad(
          const AthleteRunningProfile(),
          DateTime.now(),
        );
        if (mounted &&
            (suggested.recentRunsPerWeek != null ||
                suggested.weeklyMeters > 0)) {
          setState(() => _history = suggested);
        }
      } catch (_) {
        /* History availability must not block local setup. */
      }
    } catch (_) {
      if (mounted) setState(() => _error = 'error');
    }
  }

  double? _number(String key) {
    final value = double.tryParse(
      _fields[key]!.text.trim().replaceAll(',', '.'),
    );
    return value != null && value.isFinite ? value : null;
  }

  double _meters(String key) =>
      _fields[key]!.text == _originalText[key]
          ? _canonical[key]!
          : (_number(key) ?? 0) * CardioUnits.distanceUnit(_original.units);
  double? get _seconds =>
      _kind == 'none'
          ? null
          : _fields['time']!.text == _originalText['time']
          ? _originalSeconds
          : CardioUnits.parseDuration(_fields['time']!.text);

  void _persist() {
    if (!_ready) return;
    final data = <String, dynamic>{
      'version': 2,
      'stepKey': _current,
      'planning': Map<String, dynamic>.from(_planning),
      'availableDays': [..._availableDays],
      'level': _level?.name,
      'months': _months,
      'frequency': _frequency,
      'volume': _volume,
      'kind': _kind,
      'loadSource': _loadSource,
      'date': _date?.toIso8601String(),
      'returning': _returning,
      'confirmed': _confirmed.toList(),
      'units': _original.units.name,
      'fields': {for (final e in _fields.entries) e.key: e.value.text},
      'canonicalMeters': {
        for (final key in ['distance', 'longest'])
          key: _meters(key).isFinite ? _meters(key) : null,
      },
    };
    _writes = _writes
        .then((_) async {
          await _repo.saveDraft(_draftKey, data);
          _failedWrite = false;
        })
        .catchError((Object _) {
          _failedWrite = true;
          if (mounted) setState(() => _error = 'savingError');
        });
  }

  void _change(VoidCallback action) {
    setState(() {
      _error = null;
      action();
    });
    _persist();
  }

  AthleteRunningProfile _profile() => AthleteRunningProfile.fromJson({
    ..._original.toJson(),
    'confirmedAnswers':
        _referenceOnly
            ? {
              ..._original.confirmedAnswers,
              'reference',
              if (_kind != 'none') 'referenceKind',
            }.toList()
            : _confirmed.toList(),
    'referenceKind': _kind,
    'referenceMeters':
        _kind == 'none' ? _original.referenceMeters : _meters('distance'),
    'referenceSeconds': _seconds,
    'referenceDate': _kind == 'maximal' ? _date?.toIso8601String() : null,
    'isMaximal': _kind == 'maximal',
    if (_kind == 'maximal' || _referenceOnly) ...{
      'bestSeconds': null,
      'bestDate': null,
    },
    'canRunFiveKm':
        _kind == 'runWalk'
            ? false
            : (_seconds != null &&
                    _meters('distance') >= 5000 &&
                    (_number('continuous') ?? 0) * 60 >= _seconds!
                ? true
                : null),
    if (!_referenceOnly) ...{
      'setupVersion': 4,
      'planning': _planning,
      'weekdays': _availableDays,
      'level': _level?.name,
      'experienceMonths': _months ?? 0,
      'returningAfterBreak': _returning,
      'continuousMinutes': _number('continuous')?.toInt() ?? 0,
      'recentRunsPerWeek': _frequency,
      'weeklyMeters': _volume,
      'loadSource':
          _volume == null && _planning['weeklyMinutes'] == null
              ? 'unknown'
              : _loadSource,
      'longestMeters': _meters('longest'),
      'restingHeartRate': _number('restPulse')?.toInt(),
      'maximumHeartRate': _number('maxPulse')?.toInt(),
    },
  });

  String? _validate(String key, String? raw) {
    final empty = (raw ?? '').trim().isEmpty;
    if (_kind == 'none' && key == 'distance') return null;
    if (key == 'time') {
      if (_kind == 'none') return null;
      final seconds = _seconds;
      if (seconds == null || !seconds.isFinite || seconds <= 0) {
        return context.planning('normalDurationError');
      }
      final speed = _meters('distance') / seconds;
      // Catch unit mistakes such as entering a pace instead of a total time.
      return speed < .1 || speed > 12 ? context.paceCopy('invalidPace') : null;
    }
    if (empty && ['longest', 'restPulse', 'maxPulse'].contains(key)) {
      return null;
    }
    final n = _number(key);
    if (n == null || !n.isFinite) return context.planning('numberError');
    if (key == 'continuous') {
      return n < 0 || n != n.roundToDouble()
          ? context.planning('nonNegativeError')
          : null;
    }
    if (key == 'restPulse' || key == 'maxPulse') {
      if (n < 25 || n > 250 || n != n.roundToDouble()) {
        return context.planning('pulseError');
      }
      if (key == 'maxPulse' &&
          _number('restPulse') != null &&
          n <= _number('restPulse')!) {
        return context.planning('pulseOrder');
      }
    }
    return n <= 0 ? context.planning('positiveError') : null;
  }

  Future<void> _later() async {
    if (_busy) return;
    setState(() => _busy = true);
    _persist();
    await _writes;
    if (!mounted) return;
    if (_failedWrite) {
      setState(() => _busy = false);
      if (!await confirmUnsavedProfileExit(context) || !mounted) return;
    }
    Navigator.pop(context, false);
  }

  Future<void> _next() async {
    if (_busy || !_form.currentState!.validate()) return;
    final key = _current;
    if (_adaptive.contains(key) &&
        ![
          'weeklyMinutes',
          'longestMinutes',
          'hardTrainingDays',
          'availableDays',
          'pulseSource',
        ].contains(key) &&
        _planning[key] == null) {
      setState(() => _error = 'answerRequired');
      return;
    }
    if (key == 'week' &&
        (_planning['desiredDays'] == null ||
            (_planning['minutesPerSession'] as int? ?? 0) < 10 ||
            (_planning['minutesPerSession'] as int? ?? 0) > 300 ||
            _availableDays.isEmpty ||
            _availableDays.length < (_planning['desiredDays'] as int? ?? 1))) {
      setState(() => _error = 'noWeekFits');
      return;
    }
    if (key == 'week') {
      _confirmed.addAll(['availableDays', 'desiredDays', 'minutesPerSession']);
    }
    if (key == 'walkMinutes' && _planning['walkPreparation'] == null) {
      setState(() => _error = 'answerRequired');
      return;
    }
    if ((key == 'level' && _level == null) ||
        (key == 'experience' && _months == null) ||
        (key == 'frequency' && !_confirmed.contains(key)) ||
        ((key == 'referenceKind' || _referenceOnly) && _kind == null)) {
      setState(() => _error = 'answerRequired');
      return;
    }
    if ((key == 'testDate' || _referenceOnly && _kind == 'maximal') &&
        (_date == null || _date!.isAfter(DateTime.now()))) {
      setState(() => _error = 'dateRequired');
      return;
    }
    _confirmed.add(key);
    if (key == 'frequency') _confirmed.add('volume');
    if (key == 'customDayBudgets' && _planning[key] != true) {
      _planning['dayMinutes'] = <String, int>{};
    }
    if (key == 'routes') {
      _planning['routePreference'] = 'distance';
      _confirmed.add('routes');
    }
    if (key != 'review' && !_referenceOnly) {
      final followUp = switch (key) {
        'longest' => _hasLong ? 'longestDate' : null,
        'longestDate' => 'longestEffort',
        'reference' => _kind != 'none' ? 'referenceKind' : null,
        'referenceKind' => _kind == 'maximal' ? 'testDate' : null,
        'zoneMethod' => _planning['zoneMethod'] == 'manual' ? 'zone0' : null,
        'zone0' => 'zone1',
        'zone1' => 'zone2',
        'zone2' => 'zone3',
        'zone3' => 'zone4',
        'zone4' => 'zone5',
        _ => null,
      };
      final target = followUp ?? _nextMissing();
      if (target != 'review' || widget.initialQuestion == null) {
        _change(() => _open(target));
        return;
      }
    }
    // Validate all screens again, including imported or restored drafts.
    for (final e
        in {
          'continuous': 'continuous',
          'distance': 'reference',
          'time': 'reference',
          'longest': 'longest',
          'restPulse': 'restPulse',
          'maxPulse': 'maxPulse',
        }.entries) {
      if (_referenceOnly && e.value != 'reference') continue;
      if (_kind == 'none' && e.value == 'reference') continue;
      if (_validate(e.key, _fields[e.key]!.text) != null) {
        _change(() => _open(e.value));
        return;
      }
    }
    final p = _profile();
    final missing =
        ProfileReadiness.running(
          p,
        ).where((k) => k != 'confirmProfile').toList();
    if (missing.isNotEmpty) {
      _change(() {
        _open(_page(missing.first));
        _error = 'answerRequired';
      });
      return;
    }
    try {
      p.validate();
    } catch (_) {
      setState(() => _error = 'numberError');
      return;
    }
    // The generator already uses the assessed level. A disagreement with
    // self-rating is explained on review instead of blocking the user.
    setState(() => _busy = true);
    try {
      await _writes;
      ProfileReadiness.requireRunning(p);
      await widget.provider.repository.saveProfile(p);
      if (!_referenceOnly) {
        final user = await _repo.userProfile();
        await _repo.saveUserProfile(
          UserTrainingProfile.fromJson({
            ...user.toJson(),
            'interests': {...user.interests, 'running'}.toList(),
            'interestsVersion': 1,
          }),
        );
      }
      await widget.provider.load();
      if (widget.provider.error != null) throw StateError('profile_reload');
      await _repo.clearDraft(_draftKey);
      if (widget.offerReplan && widget.setupRepository == null) {
        final activeId = await _repo.activeId();
        final active =
            (await _repo.plans())
                .where((p) => p.id == activeId && p.hasRunning)
                .firstOrNull;
        if (active != null && mounted) {
          Navigator.pushReplacement(
            context,
            MaterialPageRoute(
              builder: (_) => RunningReplanScreen(plan: active),
            ),
          );
          return;
        }
      }
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) setState(() => _error = 'savingError');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _reviewLink(String key, {String? value, String? label}) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(label ?? context.planning('input$key')),
    subtitle: value == null ? null : Text(value),
    trailing: const Icon(Icons.chevron_right),
    onTap:
        _busy
            ? null
            : () => _change(() {
              if (key == 'reference' && _kind == 'none') _kind = null;
              _open(_page(key));
            }),
  );

  Widget _field(String key, {String? suffix, String? label}) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: TextFormField(
      controller: _fields[key],
      key: ValueKey('running-$key'),
      keyboardType:
          key == 'time'
              ? TextInputType.datetime
              : const TextInputType.numberWithOptions(decimal: true),
      decoration: InputDecoration(
        labelText: label,
        suffixText: suffix,
        errorMaxLines: 3,
      ),
      validator: (v) => _validate(key, v),
    ),
  );
  Widget _choice<T>(
    T value,
    T? selected,
    String title,
    ValueChanged<T> change,
  ) => RadioListTile<T>(
    value: value,
    groupValue: selected,
    title: Text(title),
    contentPadding: EdgeInsets.zero,
    onChanged: (v) {
      if (v != null) _change(() => change(v));
    },
  );
  Future<void> _pickDate() async {
    final d = await showDatePicker(
      context: context,
      initialDate:
          _date != null &&
                  !_date!.isAfter(DateTime.now()) &&
                  _date!.year >= 2000
              ? _date
              : DateTime.now(),
      firstDate: DateTime(2000),
      lastDate: DateTime.now(),
    );
    if (d != null && mounted) _change(() => _date = d);
  }

  List<Widget> _volumeQuestion() {
    final mode =
        _planning['volumeUnit'] as String? ??
        (_planning['weeklyMinutes'] != null
            ? 'minutes'
            : _volume != null
            ? 'distance'
            : 'unknown');
    return [
      Wrap(
        spacing: 8,
        children: [
          for (final value in ['minutes', 'distance', 'unknown'])
            ChoiceChip(
              label: Text(context.recording(value)),
              selected: mode == value,
              onSelected: (selected) {
                if (!selected) return;
                _change(() {
                  _planning['volumeUnit'] = value;
                  _volume = null;
                  _planning['weeklyMinutes'] = null;
                  _loadSource = value == 'unknown' ? 'unknown' : 'selfReported';
                });
              },
            ),
        ],
      ),
      const SizedBox(height: 16),
      if (mode != 'unknown')
        TextFormField(
          key: ValueKey('volume-$mode'),
          initialValue:
              mode == 'minutes'
                  ? _planning['weeklyMinutes']?.toString() ?? ''
                  : _volume == null
                  ? ''
                  : (_volume! / CardioUnits.distanceUnit(_original.units))
                      .toString(),
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(
            suffixText:
                mode == 'minutes'
                    ? 'min'
                    : _original.units == DistanceSystem.metric
                    ? 'km'
                    : 'mi',
          ),
          validator: (raw) {
            final v = double.tryParse((raw ?? '').replaceAll(',', '.'));
            return v != null &&
                    v.isFinite &&
                    v >= 0 &&
                    v <= (mode == 'minutes' ? 1800 : 300)
                ? null
                : context.planning('numberError');
          },
          onChanged: (raw) {
            final v = double.tryParse(raw.replaceAll(',', '.'));
            if (mode == 'minutes') {
              _planning['weeklyMinutes'] = v;
            } else {
              _volume =
                  v == null
                      ? null
                      : v * CardioUnits.distanceUnit(_original.units);
            }
            _loadSource = 'selfReported';
            _persist();
          },
        ),
    ];
  }

  List<Widget> _planningQuestion(String key) {
    String label(String value) => context.running(value);
    final choices = <String, List<Object>>{
      'goal': ['runFaster', 'runFurther', 'firstDistance'],
      'complaints': ['none', 'pain', 'medical'],
      'walkPreparation': [true, false],
      'highLoadTolerated': [true, false],
      'walkBreaks': [true, false],
      'audio': [true, false],
      'customDayBudgets': [false, true],
      'desiredDays': [1, 2, 3, 4, 5, 6],
      'pulseSource': ['unknown', 'watch', 'chest', 'diagnostic'],
      'zoneMethod': ['karvonen', 'manual'],
      'routePreference': ['time', 'distance'],
    };
    if (choices.containsKey(key)) {
      return [
        for (final v in choices[key]!)
          _choice<Object>(
            v,
            _planning[key],
            v is bool
                ? label(v ? 'yes' : 'no')
                : v is int
                ? '$v'
                : label('$v'),
            (value) {
              _planning[key] = value;
              _confirmed.add(key);
            },
          ),
        if (key == 'desiredDays' && _planning[key] == 1)
          Text(label('singleDayHint')),
        if (key == 'complaints' &&
            _planning[key] != null &&
            _planning[key] != 'none')
          Text(label('restrictedTraining')),
        if (key == 'customDayBudgets' && _planning[key] == true)
          for (final day in _availableDays)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  SizedBox(
                    width: 80,
                    child: Text(
                      DateFormat.EEEE(
                        Localizations.localeOf(context).toString(),
                      ).format(DateTime(2026, 10, 18 + day)),
                    ),
                  ),
                  Expanded(
                    child: TextFormField(
                      key: ValueKey('day-budget-$day'),
                      initialValue:
                          '${(_planning['dayMinutes'] as Map?)?['$day'] ?? _planning['minutesPerSession'] ?? 45}',
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(suffixText: 'min'),
                      validator: (raw) {
                        final n = int.tryParse(raw ?? '');
                        return n != null && n >= 10 && n <= 300
                            ? null
                            : context.planning('numberError');
                      },
                      onChanged: (raw) {
                        final values = Map<String, dynamic>.from(
                          _planning['dayMinutes'] as Map? ?? {},
                        );
                        final minutes = int.tryParse(raw);
                        if (minutes == null) {
                          values.remove('$day');
                        } else {
                          values['$day'] = minutes;
                        }
                        _planning['dayMinutes'] = values;
                        _persist();
                      },
                    ),
                  ),
                ],
              ),
            ),
        if (key == 'zoneMethod') Text(label('manualZoneHint')),
      ];
    }
    if (key == 'availableDays' || key == 'hardTrainingDays') {
      final selected =
          key == 'availableDays'
              ? _availableDays
              : List<int>.from(_planning['hardTrainingDays'] as List? ?? []);
      return [
        for (var day = 1; day <= 7; day++)
          CheckboxListTile(
            title: Text(
              DateFormat.EEEE(
                Localizations.localeOf(context).toString(),
              ).format(DateTime(2026, 10, 19 + day - 1)),
            ),
            value: selected.contains(day),
            onChanged:
                (v) => _change(() {
                  v == true ? selected.add(day) : selected.remove(day);
                  selected.sort();
                  if (key == 'availableDays') {
                    _availableDays = selected;
                  } else {
                    _planning[key] = selected;
                  }
                }),
          ),
      ];
    }
    if (key == 'longestDate') {
      return [
        ListTile(
          title: Text(
            _planning[key] == null
                ? label(key)
                : DateFormat.yMMMd().format(
                  DateTime.parse(_planning[key] as String),
                ),
          ),
          trailing: const Icon(Icons.calendar_today_outlined),
          onTap: () async {
            final now = DateTime.now();
            final result = await showDatePicker(
              context: context,
              initialDate: now,
              firstDate: now.subtract(const Duration(days: 30)),
              lastDate: now,
            );
            if (result != null) {
              _change(() => _planning[key] = result.toIso8601String());
            }
          },
        ),
      ];
    }
    final zone = key.startsWith('zone') && key != 'zoneMethod';
    final dayBudget = key.startsWith('budget');
    final day = dayBudget ? key.substring(6) : null;
    final dayMinutes = Map<String, dynamic>.from(
      _planning['dayMinutes'] as Map? ?? {},
    );
    final route = key == 'routeMeters';
    final distanceUnit = CardioUnits.distanceUnit(_original.units);
    final zoneIndex = zone ? int.parse(key.substring(4)) : -1;
    final bounds = List<int>.from(_planning['zoneBounds'] as List? ?? []);
    final optional = ['weeklyMinutes', 'longestMinutes'].contains(key);
    return [
      if (key == 'minutesPerSession') Text(label('timeBudgetHint')),
      TextFormField(
        key: ValueKey(key),
        initialValue:
            zone
                ? (bounds.length > zoneIndex ? '${bounds[zoneIndex]}' : '')
                : dayBudget
                ? '${dayMinutes[day] ?? _planning['minutesPerSession'] ?? 45}'
                : route
                ? (_planning[key] == null
                    ? ''
                    : ((_planning[key] as num) / distanceUnit).toStringAsFixed(
                      2,
                    ))
                : _planning[key]?.toString() ?? '',
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: InputDecoration(
          suffixText:
              zone
                  ? 'bpm'
                  : route
                  ? (_original.units == DistanceSystem.metric ? 'km' : 'mi')
                  : key == 'longestEffort'
                  ? '/ 10'
                  : key == 'breakWeeks'
                  ? context.recording('weeks')
                  : 'min',
        ),
        validator: (raw) {
          if (optional && (raw ?? '').trim().isEmpty) return null;
          if (route) {
            final meters =
                (double.tryParse((raw ?? '').replaceAll(',', '.')) ?? 0) *
                distanceUnit;
            return meters >= 100 && meters <= 100000
                ? null
                : context.planning('numberError');
          }
          final v = int.tryParse(raw ?? '');
          if (v == null ||
              v <
                  (zone
                      ? 25
                      : key == 'weeklyMinutes'
                      ? 0
                      : 1) ||
              v >
                  (zone
                      ? 250
                      : key == 'longestEffort'
                      ? 10
                      : key == 'weeklyMinutes'
                      ? 1800
                      : key == 'breakWeeks'
                      ? 520
                      : 300) ||
              ((key == 'minutesPerSession' || dayBudget) && v < 10)) {
            return context.planning('numberError');
          }
          if (zone &&
              zoneIndex > 0 &&
              bounds.length >= zoneIndex &&
              v <= bounds[zoneIndex - 1]) {
            return context.planning('pulseOrder');
          }
          return null;
        },
        onChanged: (text) {
          final value = int.tryParse(text);
          if (route) {
            _planning[key] =
                (double.tryParse(text.replaceAll(',', '.')) ?? 0) *
                distanceUnit;
          } else if (dayBudget) {
            dayMinutes[day!] = value;
            _planning['dayMinutes'] = dayMinutes;
          } else if (zone) {
            while (bounds.length <= zoneIndex) {
              bounds.add(0);
            }
            bounds[zoneIndex] = value ?? 0;
            _planning['zoneBounds'] = bounds;
            _planning['zoneSource'] = 'manual';
          } else {
            _planning[key] = value;
          }
          _persist();
        },
      ),
      if (optional) Text(label('unknown')),
    ];
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) {
      return Scaffold(
        body: Center(
          child:
              _error == null
                  ? const CircularProgressIndicator()
                  : TextButton(
                    onPressed: _load,
                    child: Text(context.planning(_error ?? 'retry')),
                  ),
        ),
      );
    }
    final key = _current,
        unit = _original.units == DistanceSystem.metric ? 'km' : 'mi';
    final german = Localizations.localeOf(context).languageCode == 'de';
    final steps = _steps;
    final step = steps.indexOf(key);
    final detail = step < 0;
    final title = switch (key) {
      'week' => 'currentWeekPlan',
      'experience' => 'experienceQuestion',
      'continuous' => 'continuousQuestion',
      'frequency' => 'frequencyQuestion',
      'volume' => 'volumeQuestion',
      'reference' =>
        _otherDistance ? 'referenceOtherQuestion' : 'referenceQuestion',
      'referenceKind' => 'referenceKindQuestion',
      'longest' => 'longestQuestion',
      'restPulse' => 'restPulseQuestion',
      'maxPulse' => 'maxPulseQuestion',
      'review' => 'profileReview',
      _ => key,
    };
    final content = <Widget>[
      if (_adaptive.contains(key) ||
          key.startsWith('budget') ||
          RegExp(r'^zone[0-5]$').hasMatch(key))
        ..._planningQuestion(key),
      if (key == 'walkMinutes') ...[
        Text(
          german
              ? 'Bitte gib mindestens eine Minute an. Wenn du noch nicht beschwerdefrei gehen kannst, verschiebe die Planung.'
              : 'Enter at least one minute. If walking is uncomfortable, plan your runs later.',
        ),
        const SizedBox(height: 16),
        Text(context.running('walkPreparation')),
        ..._planningQuestion('walkPreparation'),
      ],
      if (key == 'week') ...[
        Text(context.planning('sessionsWeekly')),
        Wrap(
          spacing: 8,
          children: [
            for (int i = 1; i <= 6; i++)
              ChoiceChip(
                label: Text('$i×'),
                selected: _planning['desiredDays'] == i,
                onSelected: (_) => _change(() => _planning['desiredDays'] = i),
              ),
          ],
        ),
        const SizedBox(height: 16),
        Text(context.planning('inputminutesPerSession')),
        ..._planningQuestion('minutesPerSession'),
        const SizedBox(height: 16),
        Text(context.planning('inputavailableDays')),
        Wrap(
          spacing: 8,
          children: [
            for (int day = 1; day <= 7; day++)
              FilterChip(
                label: Text(
                  DateFormat.E(
                    Localizations.localeOf(context).toString(),
                  ).format(DateTime(2024, 1, day)),
                ),
                selected: _availableDays.contains(day),
                onSelected:
                    (v) => _change(() {
                      if (v) {
                        _availableDays.add(day);
                        _availableDays.sort();
                      } else {
                        _availableDays.remove(day);
                      }
                    }),
              ),
          ],
        ),
      ],
      if (key == 'level') ...[
        if (widget.reassess) Text(context.planning('reviewPause')),
        _choice(
          'new',
          _returning
              ? 'returning'
              : _level == RunningLevel.starting
              ? 'new'
              : _level?.name,
          context.recording('newRunner'),
          (_) {
            _level = RunningLevel.starting;
            _returning = false;
          },
        ),
        _choice(
          'returning',
          _returning ? 'returning' : null,
          context.recording('returning'),
          (_) {
            _returning = true;
            _level ??= RunningLevel.beginner;
            if (widget.reassess) {
              _planning['easySpeed'] = null;
              _planning['paceUpdatedAt'] = null;
              _planning['longestMinutes'] = null;
              _planning['longestDate'] = null;
              _planning['longestEffort'] = null;
              _kind = 'none';
              _fields['time']!.clear();
              _fields['longest']!.clear();
              _planning['weeklyMinutes'] = null;
              _planning['volumeUnit'] = 'unknown';
              _volume = null;
            }
          },
        ),
        for (final l in RunningLevel.values.skip(1))
          _choice(l, _returning ? null : _level, context.planning(l.name), (v) {
            _level = v;
            _returning = false;
          }),
      ],
      if (key == 'experience') ...[
        for (final e
            in {
              0: 'newRunner',
              2: 'twoMonths',
              6: 'sixMonths',
              24: 'twoYears',
            }.entries)
          _choice(e.key, _months, context.planning(e.value), (v) {
            _months = v;
          }),
      ],
      if (key == 'continuous') ...[
        Align(
          alignment: Alignment.centerRight,
          child: IconButton(
            icon: const Icon(Icons.info_outline),
            tooltip: context.planning('continuousHelp'),
            onPressed:
                () => showDialog<void>(
                  context: context,
                  builder:
                      (c) => AlertDialog(
                        content: Text(c.planning('continuousHelp')),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(c),
                            child: const Text('OK'),
                          ),
                        ],
                      ),
                ),
          ),
        ),
        const SizedBox(height: 16),
        _field('continuous', suffix: 'min'),
      ],
      if (key == 'frequency') ...[
        Text(context.recording('frequencyHint')),
        if (_history?.recentRunsPerWeek != null)
          Text(
            '${context.planning('historySuggestion')}: ${_history!.recentRunsPerWeek}',
          ),
        Wrap(
          spacing: 8,
          children: [
            for (int i = 0; i <= 8; i++)
              ChoiceChip(
                label: Text(i == 8 ? context.planning('unknown') : '$i'),
                selected:
                    _confirmed.contains(key) &&
                    (i == 8 ? _frequency == null : _frequency == i),
                onSelected:
                    (_) => _change(() {
                      _frequency = i == 8 ? null : i;
                      _confirmed.add(key);
                    }),
              ),
          ],
        ),
        const SizedBox(height: 20),
        Text(
          context.planning('volumeQuestion'),
          style: Theme.of(context).textTheme.titleMedium,
        ),
        if ((_history?.weeklyMeters ?? 0) > 0)
          OutlinedButton(
            onPressed:
                () => _change(() {
                  _volume = _history!.weeklyMeters;
                  _planning['weeklyMinutes'] = null;
                  _planning['volumeUnit'] = 'distance';
                  _loadSource = 'historyConfirmed';
                  _confirmed.add('volume');
                }),
            child: Text(
              '${context.planning('historySuggestion')}: ${CardioUnits.distance(_history!.weeklyMeters, _original.units)}',
            ),
          ),
        ..._volumeQuestion(),
      ],
      if (key == 'reference') ...[
        if (!_referenceOnly)
          TextButton(
            onPressed:
                () => _change(() {
                  _kind = 'none';
                  _fields['time']!.clear();
                  _confirmed.add('reference');
                  _open(_nextMissing());
                }),
            child: Text(context.running('skipReference')),
          ),
        if (_otherDistance)
          _field('distance', suffix: unit, label: context.planning('distance')),
        Text(context.planning('referenceHelp')),
        const SizedBox(height: 16),
        _field(
          'time',
          suffix: 'min',
          label: _referenceOnly ? context.paceCopy('duration') : null,
        ),
        if (_kind == 'none')
          TextButton(
            onPressed: () => _change(() => _kind = null),
            child: Text(context.planning('referenceQuestion')),
          ),
        if (_otherDistance)
          TextButton(
            onPressed:
                () => _change(() {
                  _otherDistance = false;
                  _canonical['distance'] = 5000;
                  _originalText['distance'] = NumberFormat(
                    '0.########',
                    Localizations.localeOf(context).toString(),
                  ).format(5000 / CardioUnits.distanceUnit(_original.units));
                  _fields['distance']!.text = _originalText['distance']!;
                }),
            child: Text(context.paceCopy('fiveKm')),
          )
        else
          TextButton(
            onPressed: () => _change(() => _otherDistance = true),
            child: Text(context.planning('otherDistance')),
          ),
      ],
      if (key == 'referenceKind' || _referenceOnly) ...[
        if (_referenceOnly)
          Text(
            context.planning('referenceKindQuestion'),
            style: Theme.of(context).textTheme.titleMedium,
          ),
        for (final e
            in {
              'normal': 'normalReference',
              'runWalk': 'walkReference',
              'maximal': 'maximalReference',
            }.entries)
          _choice(e.key, _kind, context.planning(e.value), (v) => _kind = v),
        Text(
          context.planning('estimatedHelp'),
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
      if (key == 'testDate' || _referenceOnly && _kind == 'maximal')
        ListTile(
          title: Text(
            _date == null
                ? context.planning('testDate')
                : DateFormat.yMMMd(
                  Localizations.localeOf(context).toString(),
                ).format(_date!),
          ),
          trailing: const Icon(Icons.calendar_today_outlined),
          onTap: _pickDate,
        ),
      if (_referenceOnly && _originalSeconds != null)
        TextButton.icon(
          onPressed: () {
            _change(() {
              _kind = 'none';
              _fields['time']!.clear();
            });
            _next();
          },
          icon: const Icon(Icons.delete_outline_rounded),
          label: Text(context.paceCopy('remove')),
        ),
      if (key == 'longest') ...[
        ..._planningQuestion('longestMinutes'),
        ExpansionTile(
          title: Text(context.recording('optionalDistance')),
          children: [_field('longest', suffix: unit)],
        ),
        const SizedBox(height: 16),
        TextButton(
          onPressed:
              () => _change(() {
                _fields['longest']!.clear();
                _planning['longestMinutes'] = null;
                _planning['longestDate'] = null;
                _planning['longestEffort'] = null;
                _confirmed.add('longest');
                _open(_nextMissing());
              }),
          child: Text(context.recording('unknown')),
        ),
      ],
      if (key == 'restPulse' || key == 'maxPulse') ...[
        Text(context.planning('pulseOptional')),
        const SizedBox(height: 16),
        _field(key, suffix: 'bpm'),
      ],
      if (key == 'review') ...[
        Text(
          context.planning(RunningAssessment.level(_profile()).name),
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 12),
        Text(
          context.planning(switch (RunningAssessment.level(_profile())) {
            RunningLevel.starting => 'baseReason',
            RunningLevel.beginner => 'beginnerReason',
            _ => 'advancedReason',
          }),
        ),
        const SizedBox(height: 16),
        _reviewLink(
          'goal',
          value:
              _planning['goal'] == null
                  ? null
                  : context.running(_planning['goal'] as String),
        ),
        _reviewLink(
          'complaints',
          value:
              _planning['complaints'] == null
                  ? null
                  : context.running(_planning['complaints'] as String),
        ),
        _reviewLink(
          'level',
          value:
              _returning
                  ? context.recording('returning')
                  : _level == null
                  ? null
                  : context.planning(_level!.name),
        ),
        if (_advanced)
          _reviewLink(
            'experience',
            value: '${_months ?? 0} ${context.planning('months')}',
          ),
        if (_returning)
          _reviewLink(
            'breakWeeks',
            label: context.recording('breakWeeks'),
            value: '${_planning['breakWeeks']} ${context.recording('weeks')}',
          ),
        _reviewLink('continuous', value: '${_fields['continuous']!.text} min'),
        if (_walk)
          _reviewLink(
            'walkMinutes',
            label: context.running('walkMinutes'),
            value: '${_planning['walkMinutes']} min',
          ),
        _reviewLink(
          'frequency',
          value: [
            if (_frequency != null) '$_frequency×',
            if (_planning['weeklyMinutes'] != null)
              '${_planning['weeklyMinutes']} min'
            else if (_volume != null)
              CardioUnits.distance(_volume!, _original.units)
            else
              context.recording('unknown'),
          ].join(' · '),
        ),
        if (!_sharedWeek)
          _reviewLink(
            'week',
            label: context.planning('currentWeekPlan'),
            value:
                '${_planning['desiredDays']}× · ${_planning['minutesPerSession']} min',
          ),
        if (!_sharedWeek)
          _reviewLink(
            'reference',
            value:
                _seconds == null
                    ? context.recording('unknown')
                    : '${CardioUnits.distance(_meters('distance'), _original.units, locale: Localizations.localeOf(context).toString())} · ${CardioUnits.clock(_seconds!)}',
          ),
        _reviewLink(
          'longest',
          value:
              _planning['longestMinutes'] != null
                  ? '${_planning['longestMinutes']} min'
                  : _meters('longest') > 0
                  ? CardioUnits.distance(_meters('longest'), _original.units)
                  : context.recording('unknown'),
        ),
        TextButton.icon(
          onPressed: () => setState(() => _showDetails = !_showDetails),
          icon: Icon(_showDetails ? Icons.expand_less : Icons.expand_more),
          label: Text(
            german ? 'Weitere Angaben (optional)' : 'More details (optional)',
          ),
        ),
        if (_showDetails) ...[
          for (final detail in [
            'hardTrainingDays',
            if (!_sharedWeek) 'customDayBudgets',
            'routes',
            'restPulse',
            'maxPulse',
            'zoneMethod',
          ])
            _reviewLink(detail),
          _reviewLink('pulseSource', label: context.running('pulseSource')),
        ],
        if (_profile().zones.isNotEmpty)
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 20),
              Text(
                _planning['zoneMethod'] == 'manual'
                    ? '${context.cardio('heartRate')} · ${context.running('manual')}'
                    : context.cardio('zones'),
                style: Theme.of(context).textTheme.titleMedium,
              ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  _planning['zoneMethod'] == 'manual'
                      ? context.running('manualZoneHint')
                      : context.planning('zoneInfo'),
                ),
              ),
              for (final zone in _profile().zones.indexed)
                ListTile(
                  title: Text('Zone ${zone.$1 + 1}'),
                  trailing: Text(
                    '${zone.$2.$1}–${zone.$2.$2} bpm',
                    style: Theme.of(context).textTheme.bodyLarge,
                  ),
                ),
            ],
          ),
        if (_level != null &&
            _level!.index > RunningAssessment.level(_profile()).index &&
            !_returning)
          TextButton(
            onPressed:
                () =>
                    _change(() => _level = RunningAssessment.level(_profile())),
            child: Text(context.planning('useSuggestedLevel')),
          ),
      ],
      if (key == 'routes')
        FavoriteRoutesEditor(
          routes:
              (_planning['favoriteRoutes'] as List? ?? [])
                  .map(
                    (r) => FavoriteRunningRoute.fromJson(
                      Map<String, dynamic>.from(r as Map),
                    ),
                  )
                  .toList(),
          units: _original.units,
          onChanged:
              (routes) => _change(
                () =>
                    _planning['favoriteRoutes'] =
                        routes.map((r) => r.toJson()).toList(),
              ),
        ),
    ];
    return ProfileQuestion(
      key: ValueKey('running-page-$key'),
      title: context.planning('runningProfile'),
      question:
          [
                'level',
                'volume',
                'longest',
                'routes',
                'breakWeeks',
                'customDayBudgets',
              ].contains(key)
              ? context.recording(
                key == 'level'
                    ? 'context'
                    : key == 'customDayBudgets'
                    ? 'dayBudgets'
                    : key,
              )
              : key.startsWith('budget')
              ? '${context.running('minutesPerSession')} · ${DateFormat.EEEE(Localizations.localeOf(context).toString()).format(DateTime(2026, 10, 18 + int.parse(key.substring(6))))}'
              : _adaptive.contains(key)
              ? context.running(key)
              : RegExp(r'^zone[0-5]$').hasMatch(key)
              ? '${context.running('zoneBoundary')} ${int.parse(key.substring(4)) + 1} / 6'
              : context.planning(title),
      step:
          _referenceOnly
              ? 0
              : detail
              ? 1
              : _trail.isNotEmpty && step == 0
              ? 1
              : step,
      count:
          _referenceOnly
              ? 1
              : detail
              ? 3
              : steps.length,
      formKey: _form,
      nextLabel:
          _referenceOnly
              ? context.paceCopy('save')
              : _sharedWeek || key != 'review'
              ? context.planning('next')
              : null,
      onNext: _next,
      onBack: () {
        if (_trail.isEmpty) {
          _later();
        } else {
          _change(() {
            if (_current == 'reference' &&
                _kind == null &&
                _fields['time']!.text.isEmpty) {
              _kind = 'none';
            }
            _current = _trail.removeLast();
          });
        }
      },
      onLater: _later,
      busy: _busy,
      error: _error,
      children: content,
    );
  }

  @override
  void dispose() {
    for (final field in _fields.values) {
      field.dispose();
    }
    super.dispose();
  }
}
