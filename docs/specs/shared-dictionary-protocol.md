# Shared Dictionary Protocol (v1)

Local, owner-only, consent-gated bidirectional sync for Personal Vocabulary and Text Replacements between Secreteo and Portavoz.

## Scope

- Shared: Personal Vocabulary terms, Text Replacements, and deletions (tombstones).
- Never shared: dictation history, audio, shortcuts, credentials, recipes, or app settings.
- Disabled by default. While a participant's opt-in preference is `false`, it performs zero filesystem I/O (never creates, stats, reads, or writes the folder or files).
- Each participant stores its opt-in preference independently (`sharedDictionaryPortavozEnabled` in Secreteo). It is never copied by manual settings import.

## Location and Security

- Folder: `<accountHome>/Library/Application Support/com.johnny4young.shared-dictionary/`, where `<accountHome>` comes from `getpwuid_r(getuid(), ...)` (ignoring `CFFIXED_USER_HOME`). If lookup fails, fail closed.
- Sandboxed processes fail closed as `sandboxed` without touching the folder.
- Folder permissions: created with `0700`, opened with `O_DIRECTORY | O_NOFOLLOW` (rejecting symlinks), checked with `fstat` as owned by the user, repaired to `0700` when the mode differs, and marked `isExcludedFromBackup = true` (best effort).
- Lock file: `dictionary.lock`, opened per operation with `O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW` and mode `0600`, checked with `fstat` (`S_ISREG`), repaired to `0600` if needed, locked with `flock(fd, LOCK_EX | LOCK_NB)` polled up to 1 s, and identity-verified (`fstat` dev+ino matches `lstat` dev+ino). `ENOTSUP`/`EOPNOTSUPP` fails closed as `lockUnsupported`. A busy lock is retried up to five times, 5 s apart.
- State file: `dictionary.json`, maximum size 5 MiB (`5 * 1_024 * 1_024` bytes).
  - Read: `O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK`, `fstat` must report `S_ISREG`, repair `0600` if group/other bits are set, bounded read up to `maximumBytes + 1`. Missing (`ENOENT`) reads as an empty v1 document. Empty zero-byte files, symlinks, FIFOs, oversized files, and invalid JSON fail closed as `corruptFile` without overwriting.
  - Write: remove stale `dictionary.json.*.tmp` files while holding the lock, create a unique temp file with `O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW` and mode `0600`, write all bytes, flush with `F_FULLFSYNC` (falling back to `fsync`), close, and atomically `rename` over `dictionary.json`.
  - Reset: only on an explicit user action, and only while the locked read still returns `corruptFile`, rename `dictionary.json` to `dictionary.damaged.json` (replacing an earlier one) and sync as if the file were missing. The rename never follows a link, and a valid or newer-version file stays. Every participant publishes its own list again on its next sync; deletions another participant had not applied yet are lost. The damaged file can hold private names, so the first write more than 90 days later removes it.
- Privacy: never log terms, triggers, replacements, or metadata.

## Schema (v1)

```json
{
  "version": 1,
  "vocabulary": [
    {
      "key": "johnny",
      "term": "Johnny",
      "updatedAt": "2026-05-01T12:00:00.000Z",
      "deletedAt": "2026-05-02T08:30:00.500Z",
      "metadata": {
        "kind": "person",
        "aliases": ["J"],
        "roleOrNote": "Owner"
      }
    }
  ],
  "replacements": [
    {
      "key": "fase api",
      "trigger": "fase API",
      "replacement": "FastAPI",
      "updatedAt": "2026-05-01T12:00:00.000Z"
    }
  ]
}
```

- `version`: integer `1`. A document with `version > 1` fails closed as `newerVersion(n)` without altering local preferences or rewriting `dictionary.json`. A document with `version < 1` fails closed as `corruptFile`.
- Canonical keys:
  - Vocabulary `key`: `precomposedStringWithCanonicalMapping.lowercased()`.
  - Replacement `key`: `precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive], locale: nil)`.
- Timestamps: UTC ISO-8601 with millisecond precision (`YYYY-MM-DDTHH:MM:SS.sssZ`). Participants emit monotonic timestamps (`max(nowMs, previousMs + 1)`, where `previousMs` is the last one they hold for the same key, including its last deletion they know of) for every local add, edit, or tombstone. An entry dated after the current time comes from a wrong clock: a local change to that key is stamped 1 ms after it so it can win, and no other key adopts that date. A write that lands late, for example after a failed one, carries the time of the last local edit, not the time of the write.
- Unknown metadata preservation: participants preserve `metadata` and any unknown top-level fields on entries across read -> merge -> write. When a winning live update does not supply `metadata` (for example, Secreteo editing casing), retain the losing entry's `metadata` and unknown top-level fields.
- Unknown document fields: participants also preserve fields next to `version`, `vocabulary`, and `replacements`. If two documents disagree on one, the value whose sorted-key JSON is lexicographically lower wins.
- Output arrays are sorted ascending by `key` with sorted JSON keys so unchanged documents stay byte-stable.

## Merge and Tombstone Rules

For each canonical `key`:

1. Effective timestamp is `max(updatedAt, deletedAt ?? -infinity)`. The higher effective timestamp wins.
2. An entry is a tombstone when `deletedAt != nil && deletedAt >= updatedAt`.
3. On equal effective timestamps:
   - If one entry is a tombstone and the other is live, the tombstone wins (prevents resurrection).
   - If both are live, break ties lexicographically ascending on `term` (vocabulary) or `(trigger, replacement)` (replacements) so both peers converge identically regardless of merge order.
4. A live entry with `updatedAt > deletedAt` revives the key and clears `deletedAt`.
5. Pruning: when writing, drop tombstones whose `deletedAt` is strictly older than 90 days (`90 * 86_400` seconds) relative to `now`. A participant keeps an expired tombstone in the file while its own list still holds that entry or cannot be read, and prunes it on a later write. A key missing from the file is never read as a deletion, because the file may have been removed or replaced, so an entry whose tombstone another participant pruned first is published again.
6. Deleted text: a replacement tombstone is written with an empty `replacement`, and a writer clears the text of any other it finds. The `term` or `trigger` stays because `key` derives from it. Readers accept an empty `replacement` only on a tombstone.

## Cap and Failure Safety

- Secreteo enforces its local caps (100 vocabulary terms, 500 replacements, and character limits) after applying tombstones so deletions free slots before new remote additions are merged.
- A slot freed by a local deletion stays free for local additions while shared entries are left out, across syncs and relaunches. A slot freed by a peer's deletion is filled from the shared file. Once every shared entry fits, or when sharing is turned off, the freed slots are forgotten, so turning sharing on again fills the list. This is local state: entries left out stay live in the shared file, and Settings shows how many there are.
- Entries that exceed a participant's local cap or character limits are not stored locally and are never recorded in that participant's sync baseline, so it never emits tombstones for them. While a shared replacement is too long for a participant, that participant keeps its own text for the key and publishes nothing for it.
- If a participant's local replacement list is unreadable, it freezes the replacement channel completely (emitting no replacement additions, edits, or tombstones and leaving shared replacements and the replacement baseline untouched) while vocabulary continues syncing. Resetting that list clears the replacement baseline first, so it merges like a list that never synced and the shared replacements come back.
- Secreteo syncs at launch, when it becomes active, when its dictation settings open, and after a local change. Each dictation also compares the file's device, inode, size, and modification time with the version it last synced, in the background and without the lock, and syncs only if they differ. That dictation does not wait for it, so peer changes apply from the next one. Writers must therefore always replace the file instead of editing it in place.
- If local entries change while a write is in flight, the entries just published become the baseline and the sync runs again. A term added and removed in that window gets a tombstone, and one removed and added back gets a newer `updatedAt`.
- Turning sharing off stops a queued or waiting sync before its next filesystem step, up to the final `rename`. Nothing touches the folder again until it is turned on.
- Turning sharing off pauses the participant's sync baseline instead of clearing it, so a copy of the synced terms and replacements stays in its preferences. The baseline also keeps the key and date of each known deletion, so an entry added back is dated after it; a date older than 90 days is dropped at the next dictionary change or sync. Entries deleted while sharing is off leave that copy and are never published as tombstones, nor are deletions still unpublished when it was turned off; they come back if the shared file still has them. On re-enable, unchanged entries keep their old timestamps, so newer peer edits and deletions win, and entries edited meanwhile carry the time of the last local edit.
- A list that never synced has no baseline, so its timestamps cannot be compared. On that first merge, live shared entries win over local ones with the same key, and a local entry whose key is a tombstone is published with an `updatedAt` just after it, so enabling deletes nothing locally.
- Manual one-way import (`Import Dictionary…`) also accepts `portavoz-settings` v1 files, extracting only `settings.vocabulary`, JSON-encoded `settings.glossary` canonical terms, and legacy JSON-encoded `settings.replacements` while ignoring unrelated settings keys.
