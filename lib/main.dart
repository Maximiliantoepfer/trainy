import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'providers/theme_provider.dart';
import 'themes/app_theme.dart';

import 'providers/exercise_provider.dart';
import 'providers/workout_provider.dart';
import 'providers/training_profile_provider.dart';
import 'providers/progress_provider.dart';
import 'providers/cloud_sync_provider.dart';
import 'providers/active_workout_provider.dart';
import 'providers/cardio_provider.dart';
import 'providers/training_program_provider.dart';
import 'providers/locale_provider.dart';
import 'providers/data_lifecycle_provider.dart';
import 'l10n/l10n.dart';
import 'navigation/main_navigation.dart';
import 'widgets/onboarding_gate.dart';
import 'widgets/data_recovery_screen.dart';

import 'package:firebase_core/firebase_core.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'firebase_options.dart';
import 'services/data_lifecycle_coordinator.dart';
import 'services/data_operation.dart';
import 'package:firebase_auth/firebase_auth.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const TrainyStartup(initialize: _initialize));
}

/// SDK initialization does not read remote backups. Overlap it with SQLite,
/// but let both settle before retrying or reconciling account deletion.
Future<DataStartupResult> prepareAppStorage({
  required Future<void> Function() initializeSdk,
  required Future<DataStartupResult> Function() prepareLocal,
}) async {
  final (_, startup) =
      await (
        Future<void>.sync(initializeSdk),
        Future<DataStartupResult>.sync(prepareLocal),
      ).wait;
  return startup;
}

Future<DataStartupResult> _initialize() async {
  final startup = await prepareAppStorage(
    initializeSdk:
        () => Firebase.initializeApp(
          options: DefaultFirebaseOptions.currentPlatform,
        ),
    prepareLocal: DataLifecycleCoordinator.instance.ensureReady,
  );
  // An unfinished cloud request is not permission to erase local data. Only
  // the post-Auth recovery phase may need a stale sign-in checked on startup.
  if (startup.isReady &&
      await DataLifecycleCoordinator.instance.reconcileAccountDeletion(
        FirebaseAuth.instance.currentUser?.uid,
      )) {
    final current = FirebaseAuth.instance.currentUser;
    if (current != null) {
      try {
        await current.reload().timeout(const Duration(seconds: 3));
      } on TimeoutException {
        // Keep the journal. A network timeout cannot block local training.
      } on FirebaseAuthException catch (error) {
        if (error.code == 'user-not-found' &&
            FirebaseAuth.instance.currentUser?.uid == current.uid) {
          await FirebaseAuth.instance.signOut();
        }
      }
    }
    await DataLifecycleCoordinator.instance
        .completePendingAccountDeletionIfNeeded(
          isSignedIn: FirebaseAuth.instance.currentUser != null,
        );
  }
  await initializeDateFormatting();
  return startup;
}

/// Show the first frame while the local database is prepared. Only mount the
/// data providers after the account and recovery checks have completed.
class TrainyStartup extends StatefulWidget {
  const TrainyStartup({super.key, required this.initialize});
  final Future<DataStartupResult> Function() initialize;

  @override
  State<TrainyStartup> createState() => _TrainyStartupState();
}

class _TrainyStartupState extends State<TrainyStartup> {
  late Future<DataStartupResult> _startup = widget.initialize();

  void _retry() {
    final attempt = widget.initialize();
    setState(() {
      _startup = attempt;
    });
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<DataStartupResult>(
    future: _startup,
    builder: (context, snapshot) {
      if (snapshot.hasData) {
        return TrainyApp(initialStartupResult: snapshot.requireData);
      }
      final failed = snapshot.connectionState == ConnectionState.done;
      return MaterialApp(
        debugShowCheckedModeBanner: false,
        darkTheme: ThemeData.dark(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        localeResolutionCallback: resolveAppLocale,
        home: Builder(builder: (context) => _status(context, failed)),
      );
    },
  );

  Widget _status(BuildContext context, bool failed) => Scaffold(
    body: SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Trainy', style: Theme.of(context).textTheme.headlineMedium),
              const SizedBox(height: 20),
              if (failed) ...[
                Text(context.l10n.genericError, textAlign: TextAlign.center),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: _retry,
                  child: Text(context.l10n.retry),
                ),
              ] else
                const CircularProgressIndicator(),
            ],
          ),
        ),
      ),
    ),
  );
}

class TrainyApp extends StatelessWidget {
  const TrainyApp({super.key, required this.initialStartupResult});

  final DataStartupResult initialStartupResult;

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => LocaleProvider()..init()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
        ChangeNotifierProvider(
          create:
              (_) => DataLifecycleProvider(initialResult: initialStartupResult),
        ),
      ],
      child: const _DataProviders(),
    );
  }
}

class _DataProviders extends StatelessWidget {
  const _DataProviders();

  @override
  Widget build(BuildContext context) {
    final (needsRecovery, generation) = context.select(
      (DataLifecycleProvider lifecycle) => (
        lifecycle.needsRecovery,
        lifecycle.generation,
      ),
    );
    if (needsRecovery) {
      return const _ThemedApp(home: DataRecoveryScreen());
    }
    return MultiProvider(
      key: ValueKey(generation),
      providers: [
        ChangeNotifierProvider(
          create: (_) => TrainingProfileProvider()..reload(),
        ),
        ChangeNotifierProvider(
          create: (_) => ExerciseProvider()..loadExercises(),
        ),
        ChangeNotifierProvider(
          create: (_) => WorkoutProvider()..loadWorkouts(),
        ),
        ChangeNotifierProvider(create: (_) => TrainingProgramProvider()),
        ChangeNotifierProvider(create: (_) => CardioProvider(), lazy: false),
        ChangeNotifierProvider(
          create:
              (context) => ProgressProvider(
                cardio: context.read<CardioProvider>(),
                programs: context.read<TrainingProgramProvider>(),
              ),
        ),
        ChangeNotifierProvider(create: (_) => CloudSyncProvider()),
        ChangeNotifierProvider(create: (_) => ActiveWorkoutProvider()),
      ],
      child: const _ThemedApp(),
    );
  }
}

class _ThemedApp extends StatelessWidget {
  const _ThemedApp({this.home});

  final Widget? home;

  @override
  Widget build(BuildContext context) {
    final theme = context.watch<ThemeProvider>();
    final locale = context.watch<LocaleProvider>();
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      builder:
          (context, child) => AnimatedBuilder(
            animation: DataOperation.instance,
            builder:
                (context, _) => Stack(
                  children: [
                    AbsorbPointer(
                      absorbing: DataOperation.instance.blocksInteraction,
                      child: child,
                    ),
                    if (DataOperation.instance.isBusy)
                      const Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        child: SafeArea(child: LinearProgressIndicator()),
                      ),
                  ],
                ),
          ),
      onGenerateTitle: (context) => context.l10n.appName,
      theme: AppTheme.light(theme.accent),
      darkTheme: AppTheme.dark(theme.accent),
      themeMode: theme.themeMode,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: locale.localeOverride,
      localeResolutionCallback: resolveAppLocale,
      home:
          home ??
          OnboardingGate(
            builder:
                (startInTraining) => _AppLifecycleReactor(
                  child: MainNavigation(startInTraining: startInTraining),
                ),
          ),
    );
  }
}

/// Reagiert auf App-Start & -Resume und triggert ggf. Auto-Backup.
class _AppLifecycleReactor extends StatefulWidget {
  final Widget child;
  const _AppLifecycleReactor({required this.child});

  @override
  State<_AppLifecycleReactor> createState() => _AppLifecycleReactorState();
}

class _AppLifecycleReactorState extends State<_AppLifecycleReactor>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        context.read<CloudSyncProvider>().maybeAutoBackup(reason: 'app_start');
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      context.read<CloudSyncProvider>().onAppResumed();
      unawaited(context.read<CardioProvider>().onAppResumed());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
