# PhoenixKitKnowledgeBase

An Obsidian-style linked knowledge base for [PhoenixKit](https://hex.pm/packages/phoenix_kit),
backed by **real markdown files on disk**.

```
priv/knowledge_base/users/ada-example-com/research/
├── Inbox.md
├── papers/
│   ├── Attention Is All You Need.md
│   └── Ideas.md
└── Ideas.md
```

A vault is a directory. A folder is a directory. A note is a `<Title>.md` file —
the filename *is* the title. So `rg`, `git`, `pandoc`, `vim`, `fzf` and Obsidian
itself all work on the tree directly. Postgres only indexes it.

## Install

```elixir
# host mix.exs
{:phoenix_kit_knowledge_base, "~> 0.3"}
```

```elixir
# host config/config.exs
config :phoenix_kit_knowledge_base,
  root: Path.expand("../priv/knowledge_base", __DIR__)
```

```bash
mix deps.get
mix phoenix_kit.update    # creates the five phoenix_kit_kb_* index tables
```

Enable **Knowledge Base** on the admin Modules page and grant the
`knowledge_base` permission to the roles that should have it.

Nothing else is asked of the host. The editor is [Leaf](https://hex.pm/packages/leaf)
— the same one PhoenixKit uses elsewhere — and rendering goes through core's MDEx
+ sanitizer. This module ships **no JavaScript**: no compiler entry, no script
tag, no `app.js` import.

> **How Leaf's JS arrives.** Through core, not this module: core copies the
> installed Leaf's `leaf.js` into the host's `priv/static/assets/vendor/lib/`
> (its compiler does it, and so do `mix phoenix_kit.install` and
> `mix phoenix_kit.update`), and `phoenix_kit.js` loads it from the host's own
> origin the first time an editor mounts. A `script-src 'self'` policy is
> enough, and the browser makes no third-party request. A CDN is tried only if
> the host opts in with `config :phoenix_kit, library_cdn_fallback: true`.
> After updating `leaf`, recompile or run `mix phoenix_kit.update`, so the
> served file matches the package.

Under a nonce-based Content-Security-Policy the editor is given the page's
nonces (`config :phoenix_kit, csp_nonce_assign_key: …`, see core's
`guides/content-security-policy.md`). In the browser pipeline, run the plug that assigns
the request nonces before `PhoenixKitWeb.Plugs.Integration` so the first
HTTP render can use them. A style nonce needs Leaf 0.13.5 or later, both the
Hex package and the `leaf.js` the page serves (core 3.10 still admits an
older Leaf, so check the lock): with a style nonce Leaf hands its inline styles to the hook, so an older
`leaf.js` leaves the editor without its height. An older Leaf package has one nonce, the script one, for
both of its inline tags.

## The storage model

**Files are the source of truth. Postgres is a cache.**

The index holds the note's content (for full-text search), its parsed front
matter, its tags, and the whole link graph. Every bit of that is derived from the
markdown — drop the tables, run a rescan, and it comes back identical.

```
<root>/system/<vault-slug>/…                organisation vaults
<root>/users/<email-slug>/<vault-slug>/…    personal vaults
```

To adopt notes you already have, move or symlink the directory into place, create
a vault with the matching slug, and press Rescan.

## Keeping the index honest

There is no filesystem watcher. Web edits index themselves; anything else is
picked up by a rescan:

```bash
mix phoenix_kit_knowledge_base.rescan            # every vault
mix phoenix_kit_knowledge_base.rescan research   # one vault
mix phoenix_kit_knowledge_base.rescan --quiet    # only report changes; for cron
```

or the **Rescan** button on any vault. A rescan:

- compares `(mtime, size)` first and only hashes what looks changed, so a large
  vault stays fast and a `touch` or a `git checkout` costs one read and no
  reindex;
- **detects renames by content hash** — a file that vanished plus a new file with
  identical bytes is a move, so the note keeps its uuid and every backlink and
  permalink into it survives. Without this, `mv Ideas.md archive/` in a shell
  would silently break every link to that note;
- removes index rows for deleted files, leaving links into them unresolved
  rather than dropping the mentions;
- rebuilds every link in the vault afterwards, because adding one note can change
  what an *existing* link resolves to.

Exits non-zero if any vault reported errors, so a cron job fails loudly.

### The web UI never clobbers an external edit

Before every save, the file's current hash is compared with the indexed one. If
they differ — you edited it in `vim` since opening the page — the save is
**refused**, and the UI offers to reload from disk or overwrite deliberately.
That is the difference between "eventually consistent" and "silently loses work".

### Titles are not unique

The filesystem allows `research/Ideas.md` and `archive/Ideas.md`, so the index
describes that rather than rejecting it. A bare `[[Ideas]]` resolves to:

1. a note in the **same folder** as the linking note, then
2. the **shortest path**, then
3. alphabetical order, so the answer is stable rather than whichever row came
   back first.

Write `[[research/Ideas]]` to be explicit. Path-qualified links match the path
and are never ambiguous.

## Two browsers, two people

Every vault page subscribes to a PubSub topic for that vault, so changes
propagate live:

- **another note changed** → your sidebar, backlinks and unresolved list refresh
- **the note you're on changed** → announced with a banner, never replaced.
  There is only one surface and it may hold unsaved keystrokes, so reloading is
  always your call
- **the note you're on was deleted** → you're returned to the vault
- **a rescan ran** from the Rescan button → every open browser refreshes.
  `mix phoenix_kit_knowledge_base.rescan` runs in its own OS process with no
  PubSub, so open pages pick its changes up on their next navigation; to
  refresh them at once, run `PhoenixKitKnowledgeBase.Rescan.run/1` on the live
  node instead (e.g. through a release's `rpc`)

A rescan emits **one** message, not one per file: reindexing a thousand notes
should not push a thousand messages through every open browser to say the same
thing. Messages carry the pid that caused them and subscribers ignore their own,
so the browser that just saved is never told to reload its own work.

### What happens when two people edit the same note

Not merged — **detected**. Before every write the file's hash is compared with
the one indexed when you opened it. The second writer is stopped with
`{:error, :stale}` and shown a banner with two explicit choices: *discard mine
and reload*, or *keep mine and overwrite*.

Autosave never resolves this on its own. An earlier version passed `force:` once
a conflict was flagged, reasoning that "saving again is an explicit overwrite" —
which is wrong under autosave, where saving again is just continuing to type.
Overwriting somebody's work is now only ever reachable through the button.

This is last-writer-wins with a guard rail, not collaborative editing. Two
people typing into the *same note* at the same time will keep tripping the
conflict banner. Real co-editing needs a CRDT and editor-level integration; two
people working on *different notes* in a shared vault is fully supported and is
the common case.

## Vaults and access

A vault is the namespace links resolve in — `[[Foo]]` never crosses a vault
boundary.

| | System vault | Personal vault |
|---|---|---|
| Created by | anyone with `knowledge_base.manage_system_vaults` | any user of the module |
| Implicit owner | everyone with that sub-permission | its creator |
| Visible to | its implicit owners, plus members | its owner, plus members |

Both share one membership model, so a personal vault can be shared with three
colleagues without becoming org-wide:

| Role | May |
|---|---|
| `owner` | everything, including membership and removing the vault |
| `editor` | create, edit, move and delete notes and folders |
| `viewer` | read |

**An administrator does not get implicit access to other people's personal
vaults.** `manage_system_vaults` stops at system vaults on purpose.

**But membership is enforced in the application, not the filesystem.** The notes
are files; anyone with shell access to the server can read every vault. That is
inherent to storing notes as files. If it matters, put personal vaults on a
subtree with restrictive permissions, or don't use this model.

Removing a vault deletes its row and its index — **not its files**. Notes are the
durable artifact; a mis-click in a web UI should not `rm -rf` somebody's writing.
Re-create the vault with the same slug and rescan to get it all back.

## Drop-in notes (`notes_panel`)

Notes about one place — a client, a project, a page — dropped into any page of
your app:

```heex
<PhoenixKitKnowledgeBase.Web.Components.notes_panel
  id="client-notes"
  current_user={@current_scope.user}
  path={["CRM", "Clients", @client.id]}
  label="Notes"
/>
```

`path` says where the notes live: the first segment is the vault, the rest the
folder the panel shows. Nothing is created until someone writes the first note
or makes the first folder; then the vault and the folder chain appear. People
make subfolders and write notes in the panel itself, with autosave. They never
see above `path`.

Writing comes first: **+ Note** creates "Note 1" (then "Note 2", … — the next
free number in that folder) and opens it with the caret already in it, so a
thought goes down in one click. The title is secondary: click it, or the
pencil, to rename. Clicking a `[[link]]` to a note that does not exist yet
creates it the same way, named as the link names it. Several panels share a vault by sharing its first segment —
one `CRM` vault with a folder per client.

- **Everyone here / Only me.** Shared notes live in an organisation vault of
  that name; private ones in each person's own vault of that name.
  `visibility_options` and `default_visibility` choose what is offered.
- **Who may use shared notes** is your call:
  `config :phoenix_kit_knowledge_base, :authorize, {MyApp.Notes, :can?}`,
  called as `can?(action, user, path)` with `action` `:view` or `:edit`.
  Unconfigured, any signed-in user may. A hook that raises or answers anything
  but `true`/`false` is a no. It grants access through the panel only; the
  admin pages keep their own rules (managers and members).
- **Keep the path stable.** Notes are kept by path, so a segment built from a
  name that changes starts a new, empty folder when it does; the old notes stay
  where they were. Prefer an id.
- **Inside the panel only.** `[[` and `#` suggestions, and which `[[links]]`
  exist, come from the panel's own folder — titles from elsewhere in the vault
  are never shown. A followed link opens the note in the panel, or offers to
  create it there.
- **A link to the whole vault**, with `vault_link={true}` (off by default): a
  button that opens the vault on the admin pages, shown only to someone who may
  open it there (the `knowledge_base` permission and a role on the vault).
- **The editor.** With Leaf 0.11 or later (its `notify` option) the panel
  edits with Leaf: formatting, `[[`/`#` autocomplete. With an older Leaf —
  which Leaf you get is capped by `phoenix_kit`'s own requirement, and 3.10
  still admits Leaf back to 0.6 — it edits with a plain markdown textarea
  instead: the same autosave, the same guard against overwriting a change made
  elsewhere (and the same "Take theirs / Keep mine" choice), read-only without
  edit access. It never sends the editor's messages to your page either way.
- **Drag and drop** in the panel's folder tree is core's `MediaDragDrop` hook.
  Since `phoenix_kit` 3.6 that hook is in core's admin bundle, which a public
  page fetches the first time the tree mounts for someone who may edit — so
  after upgrading core, run `mix phoenix_kit.update` as core asks, or the tree
  shows but nothing drags.
- **Under a nonce Content-Security-Policy**, a page outside PhoenixKit's own
  live sessions hands the nonces to the panel's editor with
  `session: {PhoenixKitWeb.CSP, :live_session, []}` on its `live_session` and
  `on_mount: [PhoenixKitWeb.CSP]`.

The panel polls (`poll`, default 5 s) because a component cannot subscribe to
anything, and shows every message inline. See `PhoenixKitKnowledgeBase.Web.NotesPanel`.

## File names

The filename **is** the title, plus `.md` — Obsidian's scheme, so a note created
here is indistinguishable from one created there:

```
Réunion, 2026 — notes!.md    →    title "Réunion, 2026 — notes!"
research/Ideas.md            →    title "Ideas", folder "research"
```

Spaces, punctuation and unicode are preserved verbatim. Names are **rejected
with a reason**, never silently repaired — typing `Ideas: Part 2` tells you `:`
isn't allowed rather than quietly filing a note called `Ideas Part 2`.

Refused, matching Obsidian:

| Characters | Why |
|---|---|
| `* " \ / < > : \| ?` | illegal or hostile on some filesystem this vault will be synced to |
| `[ ] # ^` | break link syntax — `Ideas [draft]` can't be written as `[[Ideas [draft]]]` |
| leading `.` | would make the note a hidden file, invisible to the scan |
| trailing `.` | ambiguous on Windows |
| `CON`, `COM1`, `LPT1`, … | Windows device names; the file cannot exist there at all |

Names over 200 bytes are refused rather than truncated.

**Files that already exist are indexed whatever they're called.** The rules above
govern names *this app creates*. Something made in Obsidian or a shell gets
indexed as-is — refusing to show a note because of its name would be worse than
the name.

## Trash

Deleting a note moves it to `.trash/` inside the vault — the same place Obsidian
puts its own deletions — rather than unlinking it. Being a dotfile, `.trash` is
skipped by the scan, so trashed notes leave the index, search and the link graph
without any special-casing, and a rescan never resurrects them.

```
.trash/1787697480-a1b2c3/research/Ideas.md
       └── deleted at   └── original path, verbatim
```

The original path is preserved under a per-deletion directory, so **restore is a
move** with no name to un-mangle, and deleting, recreating and deleting the same
note again keeps both copies rather than one overwriting the other.

The Trash panel lists what's there with **Restore**, **Delete permanently** and
**Empty**. Restoring reindexes the note and re-resolves every link that was
waiting for its title. It refuses to overwrite a note written at that path since.

Deleting a folder trashes the whole subtree, so the folder can be restored
intact.

## Writing

Notes are plain markdown, and everything the app knows is derived from the text:

- **YAML front matter** — Obsidian's "properties". Shown above the note, kept
  whole on a round trip, never rendered into the prose. Invalid YAML leaves the
  block visible in the body instead of swallowing what's underneath.
- **Tags** — front matter `tags:` merged with inline `#tags`, downcased. Nested
  tags (`#project/alpha`) work. A markdown heading is never a tag.
- **`[[Wiki-links]]`** — `[[Target]]`, `[[Target|alias]]`, `[[Target#heading]]`,
  `[[folder/Target]]`.

Tags and links are read only from *outside* code, so a `[[Foo]]` in a fenced
block stays literal rather than becoming a phantom entry in the unresolved list.

### Unresolved links are a feature

A link to a note that doesn't exist is stored as a real row, not discarded. So
clicking a dangling link offers to create it, the sidebar lists everything the
vault has referred to but not written (ordered by how many notes want it), and
writing a note **retroactively resolves** every link already pointing at its
title — write "Foo" and the six notes that mentioned `[[Foo]]` last week wire
themselves up, untouched.

### Editing

Obsidian's model, and only that: clicking a note puts you in the editor, the
editor is already a rendered view, and there is no second "reading" surface. Leaf
in **hybrid mode** — its Obsidian-style live preview, where formatting renders
inline while the source markers stay editable. Edits autosave.

Until Leaf renders `[[wiki-links]]` they are literal text in the editor; the
right-hand panel lists a note's outgoing links so navigation does not depend on
it. See [the Leaf spec](https://github.com/BeamLabEU/phoenix_kit_knowledge_base/blob/main/dev_docs/2026-08-25-leaf-collaboration-spec.md).

**Visual and HTML modes are denied.** Both round-trip the document through HTML,
and YAML front matter is `---`-delimited — which survives that trip as a
horizontal rule and a paragraph, silently destroying every property on the note.
Hybrid and markdown modes edit the source directly and are safe.

Autosave ignores Leaf's non-dirty change events, so merely opening a note never
rewrites its file.

### `[[` and `#` autocomplete

Leaf's inline-suggestion triggers, so this is the real thing: a caret-anchored
popup, ↑↓ to move, Enter or Tab to accept, Escape to dismiss, working
mid-paragraph because the client knows where the caret is.

- `[[` completes note titles, showing each note's folder as a sublabel
- `#` completes tags, showing how many notes carry each

Both allow creating what doesn't exist yet, so you can link ahead of yourself.
A suggestion whose title several notes share is inserted **path-qualified**
(`[[research/Ideas]]`), so the link records which note it meant instead of
leaving it to the tie-break.

Configuring the `#` trigger also tells Leaf that `#` means "tag" here, so
hashtags render as tinted tokens in the editor. `#` at the first column still
opens a heading — the trigger is `:not_line_start`, so the two never contend for
a keystroke.

## Search

Full-text over the cached content via a generated `tsvector` with a GIN index.
The title is weighted above the body, so an exact-title hit outranks a passing
mention. Queries are parsed with `websearch_to_tsquery`, so quoted phrases and
`-exclusions` work and punctuation can't produce an error.

Full-text matches whole words; the link picker and quick lookups use a separate
`ILIKE` path so they respond to a half-typed word.

## Path safety

Every path is built from user-supplied text — titles, folder names, vault slugs —
so containment is enforced twice, in two different ways:

1. the input is rejected outright if it is absolute, contains a `..` segment at
   any depth, or contains a NUL byte;
2. the joined result is expanded and re-checked to still be under the base.

Symlinks *inside* a vault are skipped rather than followed, so a planted link
can't pull `/etc/passwd` into an index. Names this app creates are validated and
**refused** when unusable rather than repaired (see [File names](#file-names)) —
a silently-stripped separator is a note filed somewhere its author didn't
choose. Writes are atomic — temp file plus rename — so no reader ever sees a
half-written note.

There are 300-odd tests on this module alone.

## Schema

Five index tables, all `phoenix_kit_kb_`-prefixed, UUIDv7 keys, created by this
module's own versioned coordinator:

| Table | Holds |
|---|---|
| `phoenix_kit_kb_vaults` | vault metadata, its directory, last scan time |
| `phoenix_kit_kb_vault_members` | per-vault membership |
| `phoenix_kit_kb_folders` | an index of the directories on disk |
| `phoenix_kit_kb_notes` | path, cached content, tags, front matter, hash/mtime/size |
| `phoenix_kit_kb_note_links` | the link index, including unresolved links |

Every schema uses `PhoenixKit.SchemaPrefix`, so installs into a named Postgres
schema (`--prefix "auth"`) work; a test scans `lib/` so a new schema can't
silently skip it.

## Routes

| Path | Page |
|---|---|
| `/admin/knowledge-base` | vault list |
| `/admin/knowledge-base/:vault` | workspace |
| `/admin/knowledge-base/:vault/notes/:id` | a note |
| `/admin/knowledge-base/:vault/notes/new?title=…` | create the note an unresolved link points at |
| `/admin/knowledge-base/:vault/members` | membership |

The workspace routes are one LiveView, so moving between notes patches the note
pane rather than remounting the sidebar.

## Not in this version

Each a clean addition later; none needs a schema change:

- **Filesystem watcher.** Deliberate — rescan is explicit. `inotify` via
  `file_system` would make it live.
- **Attachments.** External image URLs render (`![](https://…)`), but the
  editor shows no image or video button: Leaf draws those only when the host
  lists them in `toolbar`, and there is no upload path to give them — wiring
  `upload_handler` to core's `MediaBrowser` is the obvious way in.
- **Graph view.** The link index is already there; this is a JS rendering job.
- **Note history.** No revisions table — though the vault is a directory, so
  `git init` in it gives you exactly that.
- **Collaborative editing.** Concurrent edits to one note are detected, not
  merged. The route to Google-Docs-style editing is mapped out in
  [the Leaf spec](https://github.com/BeamLabEU/phoenix_kit_knowledge_base/blob/main/dev_docs/2026-08-25-leaf-collaboration-spec.md): `y_ex` holds the CRDT
  server-side, Postgres holds it while a note is open, and the `.md` file is
  flushed on a timer — files are deliberately not real-time. The blocker is
  Leaf needing a document model, not the CRDT layer.
- **Presence.** No "3 people viewing this vault" indicator.

## Translations

The module owns its catalogue (`PhoenixKitKnowledgeBase.Gettext`, under
`priv/gettext/`) and ships **Russian** and **Estonian**; English is the source.
The host only sets the locale. That covers the admin pages, the notes panel,
flash and error messages, the rescan report, the permission labels core shows
on its roles screens. Three things stay English for now: the Leaf editor's own
toolbar and popovers, whose translations belong to Leaf
([leaf#42](https://github.com/alexdont/leaf/issues/42)); the module's name on
core's Modules page, which core translates only from its own catalogue; and
the validation messages this module's own changesets define (the slug rule,
say) — Ecto's standard ones go through core's catalogue, as on every core
form.

`mix precommit` fails when a string is added to the code but not extracted, and
`test/gettext_catalogue_test.exs` fails when a locale misses one.

## Development

```bash
mix deps.get
mix test          # unit tests; the integration half too when Postgres answers
mix precommit     # compile --warnings-as-errors, gettext, format, credo --strict, dialyzer
```

Two levels in `mix test`. The unit half needs nothing: markdown parsing, path
containment and filename rules against a real temp directory, link-resolution
tie-breaking, editor identity, changeset invariants, behaviour compliance,
route ordering and migration bookkeeping. The integration half
(`test/integration/`) runs against Postgres — set `PGHOST`, `PGUSER`,
`PGPASSWORD`, `PGDATABASE` — and covers indexing, rescan, the migrations, the
notes panel, and the three admin pages mounted through a test router. With no
database it is excluded, and the run still exits 0: read the summary.

### Rendering pages

The test router mounts the pages but not core's admin chrome — the header bar
the toolbar renders in, the sidebar — and an unauthenticated `curl` never gets
past the login redirect, so it never renders a page either. A
`BadBooleanError` in the sidebar reached the browser through exactly that gap.
`scripts/smoke_http.exs` closes it by forging a session cookie and fetching
every page as a logged-in user in the real host:

```bash
cd /path/to/host_app
APP_PID=$(pgrep -f "mix phx.server" | head -1) \
  mix run --no-start ../phoenix_kit_knowledge_base/scripts/smoke_http.exs
```

It creates a scratch vault with a note, a dangling link and a trashed note,
fetches all five pages plus the not-found redirect, and fails on any 500 or
exception page. Host-specific values (repo module, session key, signing salt)
are at the top of the file.

For cross-repo work against a local PhoenixKit checkout:

```bash
export PHOENIX_KIT_PATH=../phoenix_kit
```

## Design notes and history

Working material lives in `dev_docs/`, date-prefixed:

| Document | What it is |
|---|---|
| [`2026-08-25-knowledge-base-goals.md`](https://github.com/BeamLabEU/phoenix_kit_knowledge_base/blob/main/dev_docs/2026-08-25-knowledge-base-goals.md) | The brief, the founding decisions and the reasoning behind them |
| [`2026-08-25-leaf-collaboration-spec.md`](https://github.com/BeamLabEU/phoenix_kit_knowledge_base/blob/main/dev_docs/2026-08-25-leaf-collaboration-spec.md) | What Leaf needs for multi-user editing, staged |
| [`reports/`](https://github.com/BeamLabEU/phoenix_kit_knowledge_base/tree/main/dev_docs/reports) | Dated progress reports |
| [`reviews/`](https://github.com/BeamLabEU/phoenix_kit_knowledge_base/tree/main/dev_docs/reviews) | Dated module reviews — what was checked, what was fixed, what is still open |

[`AGENTS.md`](https://github.com/BeamLabEU/phoenix_kit_knowledge_base/blob/main/AGENTS.md) is the contributor guide — the invariants, the
verification layers and every gotcha that has already cost time. `CLAUDE.md`
symlinks to it. None of this ships in the Hex package.

## License

MIT
