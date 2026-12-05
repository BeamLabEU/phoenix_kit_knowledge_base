# PR #6 — Fix Leaf editor rendered without the page's CSP nonces

**Author:** timujinne (Tymofii Shapovalov)
**Reviewer:** Claude (2026-12-05, merge `446bd4b` plus the follow-up `657f0df`)
**Verdict:** Approve. The change is correct and well tested. One documentation
error that it sat next to is fixed. After the review the core floor was raised
to 3.10.0 at the maintainer's request, which made the PR's feature-detecting
wrapper unnecessary, so the wrapper is gone.

The Codex and Vibe reviews of this PR found nothing to fix after `657f0df`.
This review re-read the PR against the installed core 3.10.0 and Leaf 0.13.10.

## What was checked and is fine

- **Both Leaf renders get both nonces.** That is `VaultLive`'s note view and
  `NotesPanel`'s editor. Both use `<.live_component module={Leaf}>`, so a Leaf
  older than 0.13.5 ignores `style_nonce` without a compile warning.
- **Core's `nonce/1` is what a render should call.** It reads the process
  dictionary. `put_nonces/1` fills it on the dead render and empties it when
  the response is sent, and `on_mount/4` fills it from the live session once
  connected. It returns only usable values (`from_conn/1` and
  `from_session/1` filter them), so the wrapper's `""` → `nil` normalisation
  never did anything.
- **The notes panel runs in the host's process**, so it sees the host's nonces.
  For a host outside core's live sessions, the README and moduledoc give the
  `session:` / `on_mount:` pair, and `HostLive` in the tests does the same.
- **Core 3.6 → 3.10 drag vocabulary.** AGENTS.md asks for this check on every
  core bump. `MediaDragDrop` in `phoenix_kit_admin.js` pushes
  `move_file_to_folder`, `move_folder_to_folder`, `trash_file`,
  `trash_folder`, and for multi-select and picker features `box_select`,
  `long_press_select`, `delete_selected`, `move_selected_to_folder`,
  `move_picked_to_folder` and `pick_quick_confirm`. `VaultLive` handles or
  drops every one of them (`vault_live.ex`, the `when event in ~w(…)` clause).
  `NotesPanel` has its catch-all. Nothing is new.
- **Leaf 0.12 → 0.13.10 behaviour.** `height` still defaults to 480px.
  `submit_on_enter` is on only with `chrome={:minimal}`, which this module
  does not use. Since 0.13.4 the template draws from a copy that only the host
  changes. Both reload paths already go through `send_update(… :set_content)`,
  as AGENTS.md requires.

## Findings

### IMPROVEMENT - MEDIUM: the docs sent hosts to jsDelivr for `leaf.js` (fixed)

The README ("How Leaf's JS arrives"), the main moduledoc and AGENTS.md all said
core's `phoenix_kit.js` lazy-loads `leaf.js` from jsDelivr, so "a strict
`script-src` CSP has to allow it". That has been false since core 2.58.0
(`ViewerLibraries`, PR #915), which is far below any floor this module has had.
Core copies the installed Leaf's `leaf.js` into the host's
`priv/static/assets/vendor/lib/` and loads it from the host's own origin. A
CDN is used only with `config :phoenix_kit, library_cdn_fallback: true`.

It matters more now than before: this PR documents running under a strict
nonce policy, and the paragraph just above told the same host to open
`script-src` to a third-party CDN. All three places now describe how core
actually loads it. The README's sentence on Leaf versions also says that the
served file follows the package after a recompile or `mix phoenix_kit.update`.

### BUG - MEDIUM: Leaf 0.13.9 added a string the module did not translate (fixed)

The lock moved Leaf from 0.12.0 to 0.13.10. In 0.13.9 the headings menu gained
"Normal text". `priv/gettext/leaf.pot` did not carry it, so a Russian or
Estonian notes panel showed that entry in English.
`GettextCatalogueTest` ("Leaf's catalogue is the one the Leaf in the lock
ships, or newer") failed on the merged tree. The Vibe review reported 398
green, so that run was before the last lock update (`a6d372f`). The string is
added to the template and to `en`, `ru` ("Обычный текст") and `et`
("Tavaline tekst").

### CHANGE (requested): core floor 3.5.0 → 3.10.0, `Web.CSP` removed

`PhoenixKitWeb.CSP` exists in every admitted core now, so:

- `PhoenixKitKnowledgeBase.Web.CSP` is deleted (its moduledoc said to do so
  once the floor reached 3.10). Both Leaf renders call
  `PhoenixKitWeb.CSP.nonce/1` directly.
- The test router and `HostLive` install the plug, live session and `on_mount`
  unconditionally. `csp_nonce_test.exs` skips only where Leaf lacks
  `style_nonce`.
- The source test "PhoenixKitWeb.CSP is called through the feature-detecting
  helper only" is removed, because that rule is gone. The nonce patterns
  accept `PhoenixKitWeb.CSP.nonce(:kind)`.
- **The Leaf floor is unchanged on purpose.** Core 3.10 still admits
  `leaf ~> 0.4.1 … or ~> 0.12.0 or ~> 0.13.5`, so a host on core 3.10 may
  hold a Leaf with no `style_nonce`, or with no `notify` (the panel's textarea
  fallback). Both detections stay.

### NITPICK (not changed)

`Web.CSP.nonce/1` used to run `Code.ensure_loaded?` on every render. That
was negligible, and with the wrapper gone it no longer applies.

## Gate

`mix precommit` passes: `compile --force --warnings-as-errors`,
`gettext.extract --check-up-to-date`, `deps.unlock --check-unused`,
`hex.audit`, `format --check-formatted`, `credo --strict` and `dialyzer` (0
errors). `mix test` against the test Postgres: 397 tests, 0 failures. All 15
CSP tests ran (traced) and none were skipped.

Not run: `scripts/smoke_http.exs` and the live-DB scripts. They need the host
at `/www/app`, which is not in this environment. Browser enforcement of the
policy is still unverified.
