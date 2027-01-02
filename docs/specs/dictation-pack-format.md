# Dictation Pack Format (`secreteo-pack/1`)

An offline, portable JSON file for sharing Personal Vocabulary, Text Replacements, and custom Polish Recipes between Secreteo installations.

## Schema

```json
{
  "format": "secreteo-pack/1",
  "metadata": {
    "name": "Swift Team",
    "description": "Shared vocabulary and concise review recipes.",
    "languages": ["en", "es"],
    "author": "Optional name"
  },
  "vocabulary": ["SwiftUI", "FastAPI"],
  "replacements": [
    { "trigger": "fase api", "replacement": "FastAPI" }
  ],
  "recipes": [
    { "id": "status-brief", "name": "Status", "instruction": "Summarize in short bullets." }
  ]
}
```

- Top-level `format` is `"secreteo-pack/1"` and **must not** include a top-level `version` key, so legacy Dictionary Backup importers reject packs instead of bypassing preview.
- Files without `format` decode through legacy `DictationDictionaryBackup` validation while preserving raw arrays for duplicate, limit, and too-long reporting.
- Unknown `format` values fail with `invalidFormat` with no fallback to legacy backup. Future versions (`secreteo-pack/<N>`, `N > 1`) fail with `unsupportedVersion(N)`.
- Excluded by contract: dictation history, statistics, app profiles, website rules, credentials, audio, and file paths.

## Bounds and Validation

- Maximum file size: 5 MiB (`DictationDictionaryBackup.maximumBytes`). Files are opened non-blocking after symlink resolution and rejected unless `S_ISREG`. Exported files are staged in a private folder and moved into place owner-only (`0600`).
- Raw arrays beyond 10,000 terms, 10,000 rules or 500 recipes are rejected with `invalidFormat`.
- Besides its character limit, every text field holds at most 32 UTF-8 bytes per allowed character and 32 Unicode scalars in any one character. This is checked before normalization, and Dictionary Backup import applies it too. An entry over the bound counts as `tooLong`; metadata over it is rejected with `invalidFormat`.
- Metadata (control characters stripped, trimmed; all-blank normalized to `nil`):
  - `name`: ≤ 80 characters
  - `description`: ≤ 280 characters
  - `author`: ≤ 80 characters
  - `languages`: ≤ 12 entries, each ≤ 32 characters
- Vocabulary and Text Replacements share `DictationDictionaryBackup` limits (100 terms × 64 chars, 500 rules × 80-char trigger / 2,000-char body). Terms and rules with control, bidirectional or invisible characters are skipped and counted in `unsafe`. That includes U+034F and variation selectors, which can hide text from the preview, except one right after an ideograph and one U+FE0E or U+FE0F after any other character. Replacement bodies and instructions keep tabs and line breaks, and joiners (U+200C, U+200D) are kept outside terms and recipe IDs.
- Recipes share `DictationRecipe` limits (20 custom recipes, 60-char name, 500-char instruction, 32,768 encoded UTF-8 bytes):
  - `builtin.` IDs are counted in `builtInRecipes` and skipped.
  - Blank, control-character, or > 128-character IDs, or blank name/instruction entries, are counted in `invalidRecipes` and skipped per entry. So are recipes with the same hidden characters in the name or instruction.
  - Over-length names/instructions are counted in `tooLong`.

## Non-Destructive Merge Semantics

- Existing vocabulary casing, accents, triggers, and custom recipes are never overwritten.
- Unreadable stored categories leave stored data untouched and report `0` duplicates for that category.
- Recipe deduplication has three outcomes:
  1. Same trimmed `(name, instruction)` as a stored recipe (regardless of `id`) → duplicate (skipped).
  2. Same trimmed `id` as a stored recipe with different content → kept yours (`existingRecipeIDConflicts`).
  3. Intra-pack duplicate `id` or `(name, instruction)` → first valid occurrence wins.
- Import confirm re-evaluates live preferences, pre-encodes all changed categories (aborting with zero writes on encoding failure), commits changed keys in a single `store(_:)` call, and reloads `DictationTextSettingsModel`.
- Imported vocabulary and replacements follow the same path as a dictionary import, so they also reach the [shared dictionary](shared-dictionary-protocol.md) when sharing is on. Recipes never do.
- An imported recipe gets a new ID. A deleted recipe leaves its ID in the global and per-app settings, so an ID from a file could otherwise turn the import on.
- Export offers only what the codec accepts and writes the values the sheet showed, even if a sync changes the library meanwhile.
