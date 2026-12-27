import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../l10n/running_pace_l10n.dart';
import '../models/cardio.dart';
import '../services/cardio_training.dart';
import '../services/running_rules.dart';

/// Both the plan form and the standalone profile edit the same two results.
/// Keep partially typed times local. Only complete results enter a plan draft.
class RunningReferenceFields extends StatefulWidget {
  const RunningReferenceFields({
    super.key,
    required this.profile,
    required this.start,
    required this.onChanged,
    this.showTitle = true,
    this.initialDraft,
    this.onDraft,
  });

  final AthleteRunningProfile profile;
  final DateTime start;
  final ValueChanged<AthleteRunningProfile> onChanged;
  final bool showTitle;
  final Map<String, dynamic>? initialDraft;
  final ValueChanged<Map<String, dynamic>>? onDraft;

  @override
  State<RunningReferenceFields> createState() => _RunningReferenceFieldsState();
}

class _Result {
  _Result(
    this.meters,
    double? seconds,
    this.date,
    this.units, {
    this.legacy = false,
  }) : time = TextEditingController(
         text: seconds == null ? '' : CardioUnits.clock(seconds),
       ),
       initialSeconds = seconds,
       other = seconds != null && meters != 5000,
       distance = TextEditingController(
         text: (meters / CardioUnits.distanceUnit(units))
             .toStringAsFixed(3)
             .replaceFirst(RegExp(r'\.?0+$'), ''),
       );

  final double meters;
  final double? initialSeconds;
  final DistanceSystem units;
  final TextEditingController time, distance;
  DateTime? date;
  bool other, legacy;
  bool distanceEdited = false;
  bool get empty => time.text.trim().isEmpty;
  double get length =>
      !other
          ? 5000
          : !distanceEdited
          ? meters
          : (double.tryParse(distance.text.replaceAll(',', '.')) ?? 0) *
              CardioUnits.distanceUnit(units);
  double? get seconds =>
      initialSeconds != null && time.text == CardioUnits.clock(initialSeconds!)
          ? initialSeconds
          : CardioUnits.parseDuration(time.text);

  bool get plausible {
    final t = seconds;
    if (t == null || !length.isFinite) return false;
    final speed = length / t;
    return speed >= .1 && speed <= 12;
  }

  Map<String, dynamic> draft() => {
    'time': time.text,
    'distance': distance.text,
    'units': units.name,
    'other': other,
    'edited': distanceEdited,
    'date': date?.toIso8601String(),
    'legacy': legacy,
  };

  void restore(Map? data) {
    if (data == null) return;
    time.text = data['time'] as String? ?? time.text;
    date = DateTime.tryParse(data['date'] as String? ?? '');
    other = data['other'] == true;
    legacy = data['legacy'] == true;
    distanceEdited = data['edited'] == true;
    if (!distanceEdited) return;
    final value = data['distance'] as String? ?? '';
    final number = double.tryParse(value.replaceAll(',', '.'));
    if (data['units'] == units.name || number == null) {
      distance.text = value;
    } else {
      final oldUnit = DistanceSystem.values.byName(data['units'] as String);
      distance.text =
          (number *
                  CardioUnits.distanceUnit(oldUnit) /
                  CardioUnits.distanceUnit(units))
              .toString();
    }
  }

  void dispose() {
    time.dispose();
    distance.dispose();
  }
}

class _RunningReferenceFieldsState extends State<RunningReferenceFields>
    with AutomaticKeepAliveClientMixin {
  // The plan uses a lazy ListView. Invalid times must still block submission
  // after scrolling down to goal and schedule.
  @override
  bool get wantKeepAlive => true;

  late final _Result _easy, _test;
  bool _unknown = false;
  bool _walk = false;
  int get _days => RunningRules.bundled.integer('benchmarkDays');

  @override
  void initState() {
    super.initState();
    final p = widget.profile;
    _walk = p.referenceKind == 'runWalk';
    final regular = !p.isMaximal && !_walk && p.referenceSeconds != null;
    _easy = _Result(
      regular ? p.referenceMeters : 5000,
      regular ? p.referenceSeconds : null,
      regular ? p.referenceDate : null,
      p.units,
      legacy: regular && p.referenceKind != 'easy',
    );
    _test = _Result(
      p.benchmarkSeconds == null ? 5000 : p.benchmarkMeters,
      p.benchmarkSeconds,
      p.benchmarkDate,
      p.units,
    );
    final raw = widget.initialDraft;
    _easy.restore(raw?['easy'] as Map?);
    _test.restore(raw?['test'] as Map?);
    _unknown = raw?['unknown'] == true && _easy.empty && _test.empty;
  }

  void _saveDraft() {
    widget.onDraft?.call({
      'easy': _easy.draft(),
      'test': _test.draft(),
      'unknown': _unknown,
    });
  }

  @override
  void dispose() {
    _easy.dispose();
    _test.dispose();
    super.dispose();
  }

  String? _error(_Result r) {
    if (r.empty) return null;
    if (!r.plausible) return context.paceCopy('invalidPace');
    if (!r.legacy && (r.date == null || r.date!.isAfter(DateTime.now()))) {
      return context.paceCopy('dateRequired');
    }
    if (r == _test &&
        !_easy.empty &&
        _easy.plausible &&
        AthleteRunningProfile.current(_easy.date, widget.start, _days) &&
        AthleteRunningProfile.current(_test.date, widget.start, _days) &&
        AthleteRunningProfile.incompatibleTimes(
          easyMeters: _easy.length,
          easySeconds: _easy.seconds!,
          testMeters: _test.length,
          testSeconds: _test.seconds!,
        )) {
      return context.paceCopy('compare');
    }
    return null;
  }

  void _update(_Result r) {
    setState(() {
      _unknown = false;
      r.legacy = false;
      if (r.empty) r.date = null;
      if (r == _easy) _walk = false;
    });
    _saveDraft();
    if (_error(_easy) != null || _error(_test) != null) return;
    final p = widget.profile;
    final kind =
        _walk
            ? 'runWalk'
            : _easy.empty
            ? 'none'
            : _easy.legacy
            ? 'normal'
            : 'easy';
    final fiveKm = [_easy, _test].any(
      (entry) =>
          !entry.empty &&
          entry.length >= 5000 &&
          p.continuousMinutes * 60 >= entry.seconds!,
    );
    widget.onChanged(
      AthleteRunningProfile.fromJson({
        ...p.toJson(),
        'confirmedAnswers':
            {...p.confirmedAnswers, 'reference', 'referenceKind'}.toList(),
        'referenceKind': kind,
        'referenceMeters':
            _walk
                ? p.referenceMeters
                : _easy.empty
                ? 5000
                : _easy.length,
        'referenceSeconds': _walk ? p.referenceSeconds : _easy.seconds,
        'referenceDate':
            _walk
                ? p.referenceDate?.toIso8601String()
                : _easy.date?.toIso8601String(),
        'isMaximal': false,
        'bestMeters': _test.empty ? 5000 : _test.length,
        'bestSeconds': _test.seconds,
        'bestDate': _test.date?.toIso8601String(),
        'canRunFiveKm':
            _walk && !fiveKm
                ? false
                : fiveKm
                ? true
                : null,
      }),
    );
  }

  Future<void> _pickDate(_Result r) async {
    final now = DateTime.now();
    final date = await showDatePicker(
      context: context,
      initialDate:
          r.date != null && !r.date!.isAfter(now) && r.date!.year >= 2000
              ? r.date
              : now,
      firstDate: DateTime(2000),
      lastDate: now,
    );
    if (date == null || !mounted) return;
    r.date = date;
    _update(r);
  }

  Widget _input(_Result r) {
    final test = r == _test;
    final id = test ? 'running-best' : 'running';
    final units = r.units == DistanceSystem.metric ? 'km' : 'mi';
    final theme = Theme.of(context).textTheme;
    return Column(
      key: ValueKey('$id-result'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          context.paceCopy(test ? 'bestQuestion' : 'easyQuestion'),
          style: theme.titleMedium,
        ),
        const SizedBox(height: 4),
        Text(
          context.paceCopy(
            r.legacy
                ? 'legacy'
                : test
                ? 'bestHint'
                : 'easyHint',
          ),
          style: theme.bodySmall,
        ),
        const SizedBox(height: 12),
        if (r.other) ...[
          TextFormField(
            key: ValueKey('$id-distance'),
            controller: r.distance,
            decoration: InputDecoration(
              labelText: context.paceCopy('distance'),
              suffixText: units,
            ),
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            onChanged: (_) {
              r.distanceEdited = true;
              _update(r);
            },
          ),
          const SizedBox(height: 12),
        ],
        TextFormField(
          key: ValueKey('$id-time'),
          controller: r.time,
          decoration: InputDecoration(
            labelText: context.paceCopy(r.other ? 'duration' : 'time5k'),
            hintText: 'mm:ss',
            errorMaxLines: 5,
            suffixIcon:
                r.empty
                    ? null
                    : IconButton(
                      tooltip: context.paceCopy('remove'),
                      icon: const Icon(Icons.clear_rounded),
                      onPressed: () {
                        r.time.clear();
                        _update(r);
                      },
                    ),
          ),
          keyboardType: TextInputType.datetime,
          onChanged: (_) => _update(r),
          validator: (_) => _error(r),
        ),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          children: [
            if (!r.empty)
              TextButton.icon(
                key: ValueKey('$id-date'),
                icon: const Icon(Icons.calendar_today_outlined, size: 18),
                onPressed: () => _pickDate(r),
                label: Text(
                  r.date == null
                      ? context.paceCopy('date')
                      : DateFormat.yMMMd(
                        Localizations.localeOf(context).toString(),
                      ).format(r.date!),
                ),
              ),
            TextButton(
              onPressed: () {
                r.other = !r.other;
                _update(r);
              },
              child: Text(context.paceCopy(r.other ? 'use5' : 'different')),
            ),
          ],
        ),
        if (!r.empty &&
            r.date != null &&
            !AthleteRunningProfile.current(r.date, widget.start, _days))
          Text(context.paceCopy('stale'), style: theme.bodySmall),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final profile = widget.profile;
    if (CardioTraining.isRunWalkStarter(profile)) {
      // Older profiles can contain an undated result that blocks saving.
      // Allow repairs without asking beginners for new times.
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(context.paceCopy('byEffort')),
          for (final result in [_easy, _test])
            if (_error(result) != null) ...[
              const SizedBox(height: 12),
              _input(result),
            ],
        ],
      );
    }
    final easy = CardioTraining.prescribe(
      profile,
      CardioIntensity.easy,
      now: widget.start,
    );
    final interval = CardioTraining.prescribe(
      profile,
      CardioIntensity.interval,
      now: widget.start,
    );
    final source = switch (easy.targetSource) {
      'benchmark' => 'easyTest',
      'easyReported' || 'easyHistory' => easy.targetSource,
      _ => 'easyEstimate',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.showTitle) ...[
          Text(
            context.paceCopy('times'),
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 12),
        ],
        if (_walk) Text(context.paceCopy('otherLegacy')),
        if (!_unknown) ...[
          _input(_easy),
          const Divider(height: 24),
          _input(_test),
        ],
        if (_easy.empty && _test.empty)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilterChip(
              label: Text(context.paceCopy('none')),
              selected: _unknown,
              onSelected: (v) {
                setState(() => _unknown = v);
                _saveDraft();
              },
            ),
          ),
        if (_error(_easy) == null && _error(_test) == null) ...[
          if (easy.maxSpeed != null)
            Text(
              '${context.paceCopy(source)} · ${CardioUnits.pace(easy.maxSpeed, profile.units)} ${context.paceCopy('slower')}',
            ),
          if (!interval.hasPace) Text(context.paceCopy('effortHelp')),
        ],
      ],
    );
  }
}
