import 'package:flutter/material.dart';
import '../widgets/pill_tab_bar.dart';
import '../widgets/page_heading.dart';
import '../widgets/trainy_icon.dart';
import '../l10n/planning_l10n.dart';
import '../providers/exercise_provider.dart';
import '../services/catalog_repository.dart';
import '../utils/catalog_localization.dart';
import '../utils/exercise_localization.dart';
import '../services/strength_templates.dart';
import 'strength_template_screen.dart';
import 'package:provider/provider.dart';
import '../l10n/plan_l10n.dart';
import '../l10n/cardio_l10n.dart';
import '../models/cardio.dart';
import '../models/workout.dart';
import '../models/workout_planning.dart';
import '../providers/workout_provider.dart';
import '../providers/cardio_provider.dart';
import '../services/cardio_training.dart';
import '../widgets/plan_controls.dart';
import 'exercise_screen.dart';
import 'workout_detail_screen.dart';
import 'cardio_editor_screen.dart';
import 'cardio_session_screen.dart';

class TrainingLibraryScreen extends StatefulWidget {
  const TrainingLibraryScreen({
    super.key,
    this.initialSport = 'all',
    this.pickWorkout = false,
  });
  final String initialSport;
  final bool pickWorkout;
  @override
  State<TrainingLibraryScreen> createState() => _TrainingLibraryScreenState();
}

class _TrainingLibraryScreenState extends State<TrainingLibraryScreen> {
  late String _sport = widget.initialSport;
  String? _error;
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _strength(Workout w) async {
    if (widget.pickWorkout) {
      Navigator.pop(context, w.canonicalId);
      return;
    }
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => WorkoutDetailScreen(workout: w)),
    );
    if (mounted) await context.read<WorkoutProvider>().loadWorkouts();
  }

  Future<void> _create() async {
    final sport =
        widget.pickWorkout
            ? _sport
            : await choosePlanValue(context, 'typeQuestion', [
              'strength',
              'running',
              'cardio',
              'mobility',
            ], _sport);
    if (sport == null || !mounted) return;
    setState(() {
      _sport = sport;
      _search.clear();
    });
    if (sport == 'strength' || sport == 'mobility') {
      final w = await Navigator.push<Workout>(
        context,
        MaterialPageRoute(
          builder:
              (_) => WorkoutEditorScreen(
                initialGoal:
                    sport == 'mobility'
                        ? WorkoutPrimaryGoal.mobility
                        : WorkoutPrimaryGoal.strength,
              ),
        ),
      );
      if (!mounted) return;
      await context.read<WorkoutProvider>().loadWorkouts();
      if (w != null && mounted) await _strength(w);
    } else {
      await Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => CardioTemplatePicker(sport: sport)),
      );
      if (mounted) await context.read<CardioProvider>().load();
    }
  }

  Widget _workouts() {
    final cardio = context.watch<CardioProvider>();
    final query = _query(_search.text);
    final searching = query.isNotEmpty;
    final exercises = context.watch<ExerciseProvider?>()?.exercises;
    final names = {
      if (searching && exercises != null)
        for (final e in exercises) e.id: displayExerciseName(context, e),
    };
    bool matches(String value) => !searching || _query(value).contains(query);
    final mine =
        context
            .watch<WorkoutProvider>()
            .workouts
            .where(
              (w) =>
                  !w.isOccurrencePart &&
                  (_sport == 'all' ||
                      w.primaryGoalCode == _sport ||
                      (_sport == 'cardio' &&
                          w.primaryGoalCode == 'endurance')) &&
                  (matches(w.name) ||
                      matches(w.description) ||
                      w.exerciseIds.any((id) => matches(names[id] ?? ''))),
            )
            .toList();
    final running =
        cardio.workouts
            .where(
              (w) =>
                  !widget.pickWorkout &&
                  (_sport == 'all' ||
                      (_sport == 'running' && w.sport == CardioSport.running) ||
                      (_sport == 'cardio' && w.sport != CardioSport.running)) &&
                  (matches(w.name) ||
                      matches(context.cardio(w.sport.name)) ||
                      matches(w.routeName ?? '')),
            )
            .toList();
    final templates = [
      if (_sport == 'all' || _sport == 'strength')
        for (final code in StrengthTemplates.codes)
          if (matches(context.plan(code)) ||
              StrengthTemplates.exercises(code).any(
                (e) => e.alternatives.any(
                  (a) => matches(catalogName(context, a.catalogId)),
                ),
              ))
            code,
    ];
    final runTemplates = [
      if (!widget.pickWorkout && (_sport == 'all' || _sport == 'running'))
        for (final code in CardioTraining.templateCodes)
          if (matches(context.cardio(code))) code,
    ];
    final sports = [
      if (!widget.pickWorkout && (_sport == 'all' || _sport == 'cardio'))
        for (final sport in CardioSport.values)
          if (sport != CardioSport.running &&
              matches(context.cardio(sport.name)))
            sport,
    ];
    final hasMine = mine.isNotEmpty || running.isNotEmpty;
    final hasTemplates =
        templates.isNotEmpty || runTemplates.isNotEmpty || sports.isNotEmpty;
    return ListView(
      key: const PageStorageKey('workout-library'),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
      children: [
        _LibrarySearch(controller: _search, onChanged: () => setState(() {})),
        const SizedBox(height: 8),
        if (widget.pickWorkout)
          Text(
            context.plan(_sport),
            style: Theme.of(context).textTheme.titleMedium,
          ),
        if (!widget.pickWorkout)
          Wrap(
            spacing: 6,
            children: [
              for (final s in [
                'all',
                'strength',
                'running',
                'cardio',
                'mobility',
              ])
                ChoiceChip(
                  showCheckmark: false,
                  padding: const EdgeInsets.symmetric(
                    vertical: 4,
                    horizontal: 6,
                  ),
                  labelPadding: const EdgeInsets.symmetric(horizontal: 4),
                  label: Text(
                    s == 'cardio'
                        ? context.planning('shortCardio')
                        : context.plan(s),
                  ),
                  selected: _sport == s,
                  onSelected: (_) => setState(() => _sport = s),
                ),
            ],
          ),
        const SizedBox(height: 12),
        if (!searching)
          FilledButton.icon(
            onPressed: _create,
            icon: const Icon(Icons.add),
            label: Text(context.plan('newWorkout')),
          ),
        if (hasMine || !searching) ...[
          const SizedBox(height: 20),
          Text(
            context.plan('ownWorkouts'),
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 10),
        ],
        if (!hasMine && !searching)
          Text(
            context.plan('emptyWorkouts'),
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        if (searching && !hasMine && !hasTemplates)
          _NoMatches(
            onReset:
                () => setState(() {
                  _search.clear();
                  _sport = widget.initialSport;
                }),
          ),
        for (final w in mine)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Card(
              child: ListTile(
                leading: Icon(
                  w.primaryGoalCode == 'mobility'
                      ? Icons.self_improvement
                      : Icons.fitness_center,
                ),
                title: Text(w.name),
                subtitle: Text(
                  '${w.exerciseIds.length} ${context.plan('exercises')}',
                ),
                onTap: () => _strength(w),
                trailing:
                    widget.pickWorkout
                        ? const Icon(Icons.chevron_right)
                        : PopupMenuButton<String>(
                          itemBuilder:
                              (c) => [
                                PopupMenuItem(
                                  value: 'open',
                                  child: Text(c.plan('edit')),
                                ),
                                PopupMenuItem(
                                  value: 'delete',
                                  child: Text(c.plan('delete')),
                                ),
                              ],
                          onSelected: (action) async {
                            if (action == 'open') {
                              await _strength(w);
                              return;
                            }
                            final remove = await showDialog<bool>(
                              context: context,
                              builder:
                                  (c) => AlertDialog(
                                    title: Text(c.plan('deleteWorkout')),
                                    actions: [
                                      TextButton(
                                        onPressed:
                                            () => Navigator.pop(c, false),
                                        child: Text(c.plan('cancel')),
                                      ),
                                      FilledButton(
                                        onPressed: () => Navigator.pop(c, true),
                                        child: Text(c.plan('delete')),
                                      ),
                                    ],
                                  ),
                            );
                            if (remove == true && mounted) {
                              try {
                                await context
                                    .read<WorkoutProvider>()
                                    .deleteWorkout(w.id);
                              } catch (_) {
                                if (mounted) setState(() => _error = 'error');
                              }
                            }
                          },
                        ),
              ),
            ),
          ),
        if (!widget.pickWorkout)
          for (final w in running)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Card(
                child: ListTile(
                  leading: Icon(
                    w.sport == CardioSport.running
                        ? Icons.directions_run
                        : Icons.directions_bike,
                  ),
                  title: Text(w.name),
                  subtitle: Text(context.cardio(w.sport.name)),
                  trailing: const Icon(Icons.chevron_right),
                  onTap:
                      () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => CardioWorkoutDetail(workout: w),
                        ),
                      ),
                ),
              ),
            ),
        if (hasTemplates) ...[
          const SizedBox(height: 20),
          Text(
            context.plan('templates'),
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 10),
          Card(
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (final code in templates)
                  ListTile(
                    leading: const TrainyIcon(TrainySymbol.training, size: 22),
                    title: Text(context.plan(code)),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () async {
                      final workout = await Navigator.push<Workout>(
                        context,
                        MaterialPageRoute(
                          builder: (_) => StrengthTemplateScreen(code: code),
                        ),
                      );
                      if (workout != null && mounted) await _strength(workout);
                    },
                  ),
                for (final code in runTemplates)
                  ListTile(
                    leading: const Icon(Icons.directions_run_rounded),
                    title: Text(context.cardio(code)),
                    trailing: const Icon(Icons.chevron_right),
                    onTap:
                        () => Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder:
                                (_) => CardioWorkoutDetail(
                                  workout: CardioTraining.template(
                                    code,
                                    cardio.profile,
                                    context.cardio,
                                  ),
                                  template: true,
                                ),
                          ),
                        ),
                  ),
                for (final sport in sports)
                  ListTile(
                    title: Text(context.cardio(sport.name)),
                    leading: const Icon(Icons.directions_bike),
                    trailing: const Icon(Icons.chevron_right),
                    onTap:
                        () => Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder:
                                (_) => CardioTemplatePicker(
                                  sport: 'cardio',
                                  activity: sport,
                                ),
                          ),
                        ),
                  ),
              ],
            ),
          ),
        ],
        if (_error != null) PlanError(_error!),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => DefaultTabController(
    length: widget.pickWorkout ? 1 : 2,
    child: Scaffold(
      appBar: AppBar(
        title: PageHeading(
          context.plan(widget.pickWorkout ? 'assignWorkout' : 'training'),
          help: context.planning(
            widget.pickWorkout ? 'assignmentHelp' : 'libraryHelp',
          ),
        ),
        bottom:
            widget.pickWorkout
                ? null
                : PillTabBar(
                  height: PillTabBar.heightFor(context),
                  labels: [context.plan('workouts'), context.plan('exercises')],
                ),
      ),
      body:
          widget.pickWorkout
              ? _workouts()
              : TabBarView(
                children: [_workouts(), const ExerciseScreen(embedded: true)],
              ),
    ),
  );
}

String _query(String value) {
  final normalized = CatalogRepository.normalizeSearchText(value);
  return normalized.isEmpty ? value.trim().toLowerCase() : normalized;
}

class _LibrarySearch extends StatelessWidget {
  const _LibrarySearch({required this.controller, required this.onChanged});
  final TextEditingController controller;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    textInputAction: TextInputAction.search,
    onChanged: (_) => onChanged(),
    decoration: InputDecoration(
      hintText: context.planning('searchWorkouts'),
      prefixIcon: const Icon(Icons.search_rounded),
      suffixIcon:
          controller.text.isEmpty
              ? null
              : IconButton(
                tooltip: context.planning('clearSearch'),
                icon: const Icon(Icons.close_rounded),
                onPressed: () {
                  controller.clear();
                  onChanged();
                },
              ),
    ),
  );
}

class _NoMatches extends StatelessWidget {
  const _NoMatches({required this.onReset});
  final VoidCallback onReset;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 24),
    child: Column(
      children: [
        Text(context.planning('noResults')),
        TextButton(
          onPressed: onReset,
          child: Text(context.planning('resetSearch')),
        ),
      ],
    ),
  );
}

class CardioTemplatePicker extends StatefulWidget {
  const CardioTemplatePicker({super.key, required this.sport, this.activity});
  final String sport;
  final CardioSport? activity;
  @override
  State<CardioTemplatePicker> createState() => _CardioTemplatePickerState();
}

class _CardioTemplatePickerState extends State<CardioTemplatePicker> {
  final _search = TextEditingController();
  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.watch<CardioProvider>();
    final selected =
        widget.activity ??
        (widget.sport == 'running' ? CardioSport.running : CardioSport.cycling);
    final query = _query(_search.text);
    final chooseSport = widget.sport == 'cardio' && widget.activity == null;
    final sports = CardioSport.values.where(
      (s) =>
          s != CardioSport.running &&
          _query(context.cardio(s.name)).contains(query),
    );
    final templates = (selected == CardioSport.running
            ? CardioTraining.templateCodes
            : ['easySession', 'intervalSession'])
        .where((code) => _query(context.cardio(code)).contains(query));
    return Scaffold(
      appBar: AppBar(title: Text(context.plan('templates'))),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          _LibrarySearch(controller: _search, onChanged: () => setState(() {})),
          if (query.isNotEmpty &&
              (chooseSport ? sports.isEmpty : templates.isEmpty))
            _NoMatches(onReset: () => setState(_search.clear)),
          if (query.isEmpty)
            ListTile(
              title: Text(context.plan('emptyWorkout')),
              trailing: const Icon(Icons.add),
              onTap: () async {
                final edited = await Navigator.push<CardioWorkout>(
                  context,
                  MaterialPageRoute(
                    builder:
                        (_) => CardioEditorScreen(
                          workout: CardioWorkout(
                            name: context.cardio(selected.name),
                            sport: selected,
                            steps: [CardioStep(amount: 1800)],
                          ),
                          units: p.profile.units,
                        ),
                  ),
                );
                if (edited != null) {
                  try {
                    await p.repository.saveWorkout(edited);
                    await p.load();
                    if (context.mounted) Navigator.pop(context);
                  } catch (_) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(context.plan('savingError'))),
                      );
                    }
                  }
                }
              },
            ),
          if (chooseSport)
            for (final s in sports)
              ListTile(
                title: Text(context.cardio(s.name)),
                trailing: const Icon(Icons.chevron_right),
                onTap:
                    () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder:
                            (_) => CardioTemplatePicker(
                              sport: 'cardio',
                              activity: s,
                            ),
                      ),
                    ),
              )
          else
            for (final code in templates)
              ListTile(
                title: Text(context.cardio(code)),
                trailing: const Icon(Icons.chevron_right),
                onTap:
                    () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder:
                            (_) => CardioWorkoutDetail(
                              workout: CardioTraining.template(
                                code,
                                p.profile,
                                context.cardio,
                                sport: selected,
                                indoor:
                                    ![
                                      CardioSport.running,
                                      CardioSport.cycling,
                                      CardioSport.walking,
                                    ].contains(selected),
                              ),
                              template: true,
                            ),
                      ),
                    ),
              ),
        ],
      ),
    );
  }
}

class CardioWorkoutDetail extends StatefulWidget {
  const CardioWorkoutDetail({
    super.key,
    required this.workout,
    this.template = false,
  });
  final CardioWorkout workout;
  final bool template;
  @override
  State<CardioWorkoutDetail> createState() => _CardioWorkoutDetailState();
}

class _CardioWorkoutDetailState extends State<CardioWorkoutDetail> {
  late CardioWorkout _workout = widget.workout;
  bool _saved = false, _busy = false;
  String? _error;
  Future<void> _edit() async {
    final p = context.read<CardioProvider>();
    final value = await Navigator.push<CardioWorkout>(
      context,
      MaterialPageRoute(
        builder:
            (_) =>
                CardioEditorScreen(workout: _workout, units: p.profile.units),
      ),
    );
    if (value == null || !mounted) return;
    try {
      await p.repository.saveWorkout(value);
      await p.load();
      if (mounted) {
        setState(() {
          _workout = value;
          _saved = true;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _error = 'savingError');
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.watch<CardioProvider>();
    return Scaffold(
      appBar: AppBar(
        title: Text(_workout.name),
        actions: [
          IconButton(
            tooltip: context.plan('edit'),
            onPressed: _edit,
            icon: const Icon(Icons.edit_outlined),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.all(20),
        child: FilledButton.icon(
          onPressed:
              _busy
                  ? null
                  : () async {
                    setState(() => _busy = true);
                    await startCardioWorkout(context, _workout);
                    if (mounted) setState(() => _busy = false);
                  },
          icon: const Icon(Icons.play_arrow),
          label: Text(context.cardio('start')),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text(
            '${context.cardio(_workout.sport.name)} · ${context.cardio(_workout.indoor ? 'indoor' : 'outdoor')}',
          ),
          const SizedBox(height: 20),
          for (final step in _workout.steps)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                step.name.isEmpty
                    ? context.cardio(step.intensity.name)
                    : step.name,
              ),
              subtitle: Text(
                '${step.repeat > 1 ? '${step.repeat} × ' : ''}${cardioStepDescription(step, p.profile.units, context)}',
              ),
            ),
          if (widget.template && !_saved)
            OutlinedButton(onPressed: _edit, child: Text(context.plan('save'))),
          if (!widget.template || _saved)
            TextButton(
              onPressed: () async {
                final remove = await showDialog<bool>(
                  context: context,
                  builder:
                      (c) => AlertDialog(
                        title: Text(c.plan('deleteWorkout')),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(c, false),
                            child: Text(c.plan('cancel')),
                          ),
                          FilledButton(
                            onPressed: () => Navigator.pop(c, true),
                            child: Text(c.plan('delete')),
                          ),
                        ],
                      ),
                );
                if (remove == true) {
                  try {
                    await p.repository.deleteWorkout(_workout.id);
                    await p.load();
                    if (context.mounted) Navigator.pop(context);
                  } catch (_) {
                    if (mounted) setState(() => _error = 'error');
                  }
                }
              },
              child: Text(context.plan('delete')),
            ),
          if (_error != null) PlanError(_error!),
        ],
      ),
    );
  }
}
