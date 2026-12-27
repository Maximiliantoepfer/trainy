# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Build & Run Commands

```bash
flutter pub get              # Install dependencies
flutter run                  # Run on connected device/emulator
flutter build apk --release  # Android release build
flutter build ipa --release  # iOS release build
flutter analyze              # Run static analysis (uses flutter_lints)
```

Run `flutter test --no-pub` after package resolution. See `.github/workflows/trainy.yml` for the pinned Flutter version, Windows golden tests and Android checks.

## Architecture

The app reads and writes SQLite locally. Cloud backup is optional.

- Screens and widgets use `Consumer<T>` and `context.watch<T>()`.
- Providers use `ChangeNotifier` and are registered in `main.dart`.
- The active planning paths are `WorkoutPlanningRepository` and `TrainingProgramRepository`.
- `AppDatabase` opens `trainy_v2.db`. The current epoch and schema are defined in `database_schema_v2.dart`.
- `LocalBackupService` exports streaming ZIPs. Firebase Storage uses `users/{uid}/backups/v2/` and the rules in `storage.rules`.

Navigation uses `PageView` with `NavigationBar` (4 tabs) — no routing library.

## Key Conventions

- UI texts use German and English resources in `lib/l10n/`. Regenerate ARB outputs with `flutter gen-l10n`.
- Use stable text IDs for training records, including exercise and workout references in snapshots. Only singleton settings and selection rows use the fixed integer key 0.
- **Models**: Manual `copyWith()` pattern, no code generation (no freezed, no json_serializable, no build_runner)
- **DB Services**: Singleton pattern with private constructor (`static final instance = FooDatabase._()`)
- Schema upgrades run in `DatabaseSchemaV2.upgrade`. Check both the SQLite migration and the ZIP restore path when changing tables.
- **Theme**: Material 3 with manual color overrides (no `ColorScheme.fromSeed()`), custom accent color persisted in SharedPreferences. Design constants in `themes/app_theme.dart` (border radii: 12/16/20px)
- **State changes**: Always call `notifyListeners()` after mutations in providers
- **Firebase**: Project ID `trainy-39fd1`, config in `firebase_options.dart` (auto-generated)

## Platform Configuration

- Android: minSdk 26, compileSdk 36, targetSdk 35, App ID `com.example.trainy`
- iOS: Standard Flutter setup
- Web/Desktop: Minimal configuration (experimental)
