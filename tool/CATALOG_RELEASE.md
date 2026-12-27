# Offline catalog release checklist

1. Check out Free Exercise DB at `a859101d633a01c4a1a920d6a8ce41dabba0705f`.
2. Keep the 11 project-owned WebP files in `assets/catalog/covers/`. The
   importer copies these category covers and skips all upstream photos.
3. Optionally copy `tool/catalog_translations_de.template.json` to
   `tool/catalog_translations_de.json` and supply complete reviewed German
   records with `"reviewed": true`. Omit the translation path below if unused.
4. To refresh the upstream definitions, run this from the repository root.
   The import replaces the generated catalog and retains curated Trainy entries.

   ```powershell
   dart run tool/import_free_exercise_db.dart C:\path\to\free-exercise-db tool\catalog_translations_de.json --replace
   ```

5. After a fresh import, missing German records use the English original
   with `"reviewed": false` and `"fallbackLocale": "en"`. For a full release,
   set `DEEPL_AUTH_KEY` locally and run `dart run tool/translate_catalog_de.dart`
   to fill these gaps. Keep the key and translation cache out of Git.
6. Run `dart run tool/apply_catalog_release.dart` to merge curated additions,
   apply display names and rebuild the manifest. For local metadata changes to
   the complete catalog, start here. Both languages must match all 904 IDs,
   including 876 pinned Free Exercise DB entries and 28 Trainy entries
   (five activities, two mobility exercises, four strength exercises and
   17 routine movements).
7. Run `flutter gen-l10n`, `flutter analyze`, `flutter test` and
   `flutter build apk --debug`.

The importer validates the upstream commit, record count, unique IDs, English
content and presence of the category covers before replacing the catalog.
The release manifest records asset checksums and counts reviewed translations,
machine translations and English fallbacks separately. The bundled German
catalog must have zero English fallbacks.
