# Knowledge Base 0.4.0 pre-release review

Reviewed `v0.3.0..0caa5b3` and the editor, file and index paths affected by the Leaf upgrade. The release version was already set to 0.4.0. The baseline passed all 394 tests with PostgreSQL.

## Findings fixed

- **High — Reload could discard a draft and still show old text.** Both editors used the cached row after the stale guard detected a file edit. Reload now checks the current location, reads the file, updates the index when needed and sends Leaf the actual text. A failed read keeps the conflict unresolved.
- **High — Rescan replaced the open draft.** Pressing Rescan sent the same editor command as an explicit discard. It now follows renames and reports changes while preserving the buffer and its original hash. A note removed from the index closes.
- **High — A room could overwrite an indexed external edit.** A rescan advanced the row's hash and the room reused it on the next flush. The room now keeps its own last loaded or successfully written hash and checks the current path. The LiveViews do not open collaboration rooms yet.
- **High — Undo after autosave could be ignored.** Leaf compared later input against the opening text. Each successful write now acknowledges the exact saved Markdown with `:mark_saved`. Failed writes send no acknowledgement. The tests cover the server commands. Client timing still needs a browser check.
- **Medium — A queued wiki-link click could act on a different note.** The panel could create a missing target in the next record's folder. The vault page could navigate away from the newly opened note. Both editors check the originating editor ID for clicks and suggestions.
- **Medium — Whitespace-only Markdown lost its bytes in the index.** Ecto treated it as an empty value. The content field now preserves whitespace, including newlines.
- **Medium — PhoenixKit reported 0.1.0.** The version callback now reads the package version at compile time. Tests cover version agreement and the supported PhoenixKit range.

## Verification

- 406 tests passed with PostgreSQL on each of PhoenixKit 3.12.0 and 3.11.0, both using Leaf 0.15.0. The lower-bound run used the extracted Hex package via `PHOENIX_KIT_PATH` in a temporary project copy.
- `mix precommit`, `mix docs --warnings-as-errors`, `mix hex.build` and `git diff --check` passed. Only source references changed in the Gettext files.
- The 36-file Hex archive excludes development files and Leaf catalogues. A separate consumer project compiled the extracted archive and reported module version 0.4.0.
- Using the test repo and a disposable vault root, the live database scripts passed 15/15 link checks and 17/17 folder checks. The historical collaboration script passed 20/21. Its deliberate Leaf 0.6 assertion expects `:ok` on conflict. A temporary copy expecting `{:error, :conflict}` passed 21/21. The committed integration test also checks both conflict notifications and the file after the room stops.
- A temporary test router with the real PhoenixKit admin layout and a test user rendered all five page variants, including toolbar and drag markers. The documented host at `/www/app` was unavailable. The authenticated host smoke script and browser interaction were not exercised.

Before publishing, check undo after a completed autosave in both editor modes, then edit a file externally and try Rescan, Reload and Keep mine in the host. Include the fixes above in the release notes. The review made no version bump, schema changes, tag or publication.
