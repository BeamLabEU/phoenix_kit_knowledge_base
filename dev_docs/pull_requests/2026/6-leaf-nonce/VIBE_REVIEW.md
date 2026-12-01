# Vibe review of PR #6 (and follow-up 657f0df)

PR #6 "Pass page CSP nonces to Leaf" plus the maintainer's follow-up
`657f0df` "Strengthen Leaf nonce checks and document host plug order".
Reviewed against the installed core 3.10.0 (`deps/phoenix_kit`) and Leaf 0.13.7
(`deps/leaf`), not just the PR description.

## What the change does

- New `PhoenixKitKnowledgeBase.Web.CSP` wraps core's `PhoenixKitWeb.CSP`
  feature-detected through `apply/3`, so `nonce/1` answers `nil` on a core
  older than 3.10 (the module's floor is 3.5.0) instead of failing to compile.
- Both Leaf renders (`Web.VaultLive` note view, `Web.NotesPanel`) pass
  `script_nonce={CSP.nonce(:script) || ""}` and `style_nonce={CSP.nonce(:style)}`
  through `<.live_component module={Leaf}>` — the form that an older Leaf
  ignores without a warning; `<Leaf.leaf_editor>` would fail
  `--warnings-as-errors` on Leaf before 0.13.5.
- Test router and `HostLive` reproduce core's two halves (plug + live session +
  `on_mount`) behind `Code.ensure_loaded?`, so the suite runs on either core.
- `test/csp_inline_tags_test.exs` scans `lib/` for inline tags, handlers and
  Leaf renders; 657f0df fixed two holes in that scan (a script nonce accepted on
  a `<style>`, and `data-src=` matching the `src=` exemption) and pinned both
  with regression cases.
- `test/integration/csp_nonce_test.exs` renders the real pages with two
  distinct nonces and asserts each lands on its own tag, on the first (dead)
  render, on the connected view, on a Leaf mounted by a later patch, and in the
  panel inside a host page — plus the no-nonce baseline (Leaf emits `nonce=""`
  and keeps `style="…"`).

## Findings

None requiring a fix. Verified specifically:

- Core 3.10.0 exports `nonce/1`, `put_nonces/1`, `live_session/1`,
  `on_mount/4`; the test router's calls match those signatures. Leaf 0.13.7
  declares both `script_nonce` and `style_nonce` attrs, so the integration
  skip guards are inactive here and all 5 nonce tests really ran (traced).
- The AGENTS.md claims about the live session check out against core's source:
  `use PhoenixKitWeb, :live_view` installs `on_mount PhoenixKitWeb.CSP`
  (`deps/phoenix_kit/lib/phoenix_kit_web.ex:63`), and every kit live session is
  generated with `session: {PhoenixKitWeb.CSP, :live_session, []}`
  (`integration.ex:1968`); the kit pipeline re-reads nonces after the whole
  `:browser` pipeline (`integration.ex:2594`), which is what the README's
  plug-order sentence complements for the host's own pages.
- `lib/` contains no inline `<script>`/`<style>` of its own outside `csp.ex`'s
  moduledoc (which the source scan blanks), and exactly two Leaf renders —
  both carry both nonces; the unit test pins both paths by name.
- The `priv/gettext` churn is line-reference only; no `msgid` changed
  (`git diff` over `priv/` shows no `[-+]msgid` lines).
- The `if Code.ensure_loaded?(...)` guards at module level expand only the
  taken branch, so no undefined-function warning is possible on an older core.

NITPICK (not fixed, recorded): AGENTS.md's CSP section does not repeat the
README's host plug-order note (added by 657f0df). The README is the host-facing
doc and core warns at runtime when the order is wrong, so this is deliberate
placement, not a gap.

## Gate

- `mix format --check-formatted` — clean
- `mix compile --warnings-as-errors` (dev and `MIX_ENV=test`) — clean
- `mix credo --strict` — 0 issues
- `mix dialyzer` (dev) — 0 errors, 0 skipped. (A `MIX_ENV=test` run was started
  but abandoned during its PLT build; test env compiles the same `lib/` plus
  thin `test/support`, so the dev run covers the changed code.)
- `mix gettext.extract --check-up-to-date`, `mix deps.unlock --check-unused`,
  `mix hex.audit` — clean
- `mix test` against the test Postgres — 398 tests, 0 failures, including all
  16 CSP tests (traced, none skipped)

Not run: `scripts/smoke_http.exs` — the documented host `/www/app` is not
present in this environment (same limitation as the Codex review). Browser
CSP enforcement remains unverified, as before.
