# Codex review of PR #6

Both editor call sites pass the page's script and style nonces to Leaf.
Core reads them from the request and restores them in the connected LiveView
process. The wrapper feature-detects core's nonce support for older installs.

- The source check accepted a script nonce on a style tag, and treated
  `data-src` as an external script. The review fix checks the attribute and
  nonce kind, with regression cases for both.
- The host setup guide omitted the order of the nonce plug. The README now
  specifies that it must run before PhoenixKit's integration plug for the
  initial HTTP render.
- Resolved the lockfile conflict using main's tested dependency set, including
  Leaf 0.13.7. The merged change needs no additional package update.

The PostgreSQL-backed suite passed all 398 tests, including the initial vault
render, connected navigation between notes, and opening the embedded editor.
The documented host at `/www/app` was unavailable for the live DB scripts and
authenticated HTTP smoke check. Browser CSP enforcement remains unverified.
