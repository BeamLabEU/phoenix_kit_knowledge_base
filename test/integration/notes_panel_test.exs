defmodule PhoenixKitKnowledgeBase.Integration.NotesPanelTest do
  @moduledoc """
  The drop-in notes panel in a host page that knows nothing about it.

  Leaf's messages are delivered the way `notify: {NotesPanel, id}` delivers
  them — `send_update(NotesPanel, id: …, leaf: message)` — so these tests do not
  depend on which Leaf the lock resolves.
  """
  use PhoenixKitKnowledgeBase.DataCase

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias PhoenixKit.Users.{Auth, Permissions, Roles}
  alias PhoenixKitKnowledgeBase.{Notes, Places, Storage}
  alias PhoenixKitKnowledgeBase.Schemas.Vault
  alias PhoenixKitKnowledgeBase.Test.HostLive
  alias PhoenixKitKnowledgeBase.Web.NotesPanel

  @endpoint PhoenixKitKnowledgeBase.Test.Endpoint
  @path ["CRM", "Clients", "Acme"]

  setup do
    on_exit(fn -> Application.delete_env(:phoenix_kit_knowledge_base, :authorize) end)
    %{conn: build_conn(), me: user_fixture(), other: user_fixture()}
  end

  defp mount_panel(conn, user, opts \\ []) do
    {locale, opts} = Keyword.pop(opts, :locale)
    opts = Keyword.merge([path: @path, poll: 0], opts)

    live_isolated(conn, HostLive,
      session: %{"user_uuid" => user && user.uuid, "opts" => opts, "locale" => locale}
    )
  end

  # An event as the browser could send it, to the panel (not the host page).
  defp fire(lv, event, params \\ %{}),
    do: lv |> with_target("#panel") |> render_click(event, params)

  defp submit(lv, form, params),
    do: lv |> form("#panel-#{form}", params) |> render_submit()

  # What Leaf does with `notify` set.
  defp leaf(lv, message) do
    Phoenix.LiveView.send_update(lv.pid, NotesPanel, id: "panel", leaf: message)
    render(lv)
  end

  # One beat of the poll, without waiting for it (the tests mount with `poll: 0`).
  defp tick(lv) do
    Phoenix.LiveView.send_update(lv.pid, NotesPanel, id: "panel", tick: true)
    render(lv)
  end

  defp reconfigure(lv, user, opts) do
    assigns = Keyword.merge([id: "panel", current_user: user, path: @path, poll: 0], opts)
    Phoenix.LiveView.send_update(lv.pid, NotesPanel, assigns)
    render(lv)
  end

  defp place!(path, visibility) do
    {:ok, place} = Places.parse(path, visibility)
    place
  end

  defp note!(user, title, path \\ @path, visibility \\ :shared, content \\ "") do
    place = place!(path, visibility)
    {:ok, vault} = Places.ensure(place, user)

    {:ok, note} =
      Notes.create_note(
        vault,
        %{title: title, folder_path: place.folder, content: content},
        user.uuid
      )

    {vault, note}
  end

  defp file(vault, note),
    do: File.read!(Path.join(Storage.vault_path(vault.directory), note.relative_path))

  defp vaults, do: Repo.all(from(v in Vault, where: not is_nil(v.path_key)))

  defmodule Hooks do
    def view_only(action, _user, _path), do: action == :view
    def nobody(_action, _user, _path), do: false
  end

  describe "rendering" do
    test "nothing for nobody signed in", %{conn: conn} do
      {:ok, _lv, html} = mount_panel(conn, nil)
      refute html =~ "No notes here"
    end

    test "a path that cannot be used is reported, not raised", %{conn: conn, me: me} do
      {:ok, _lv, html} = mount_panel(conn, me, path: ["CRM", "../etc"])
      assert html =~ "path"
      assert html =~ "not usable"
    end

    test "an empty place offers to start, and creates nothing by being looked at", %{
      conn: conn,
      me: me
    } do
      {:ok, _lv, html} = mount_panel(conn, me)
      assert html =~ "No notes here yet."
      assert html =~ "Everyone here"
      assert html =~ "Only me"
      assert vaults() == []
    end

    test "the label defaults to the last path segment", %{conn: conn, me: me} do
      {:ok, _lv, html} = mount_panel(conn, me)
      assert html =~ "Acme"
      {:ok, _lv, html} = mount_panel(conn, me, label: "Client notes")
      assert html =~ "Client notes"
    end

    test "one visibility hides the switch", %{conn: conn, me: me} do
      {:ok, _lv, html} = mount_panel(conn, me, visibility_options: [:private])
      refute html =~ "Everyone here"
    end

    test "the top strip is drawn only when it has a switch or a link", %{conn: conn, me: me} do
      {:ok, _lv, html} = mount_panel(conn, me, visibility_options: [:private])
      refute html =~ "<header"
      assert html =~ "Acme"

      {:ok, _lv, html} = mount_panel(conn, me)
      assert html =~ "<header"
    end

    test "the label can be turned off", %{conn: conn, me: me} do
      {:ok, _lv, html} = mount_panel(conn, me, label: "Client notes")
      assert html =~ ~r{<h2[^>]*>\s*Client notes}

      # The tree still names its top after the panel; the title goes.
      {:ok, _lv, html} = mount_panel(conn, me, show_label: false, label: "Client notes")
      refute html =~ ~r{<h2[^>]*>\s*Client notes}
    end
  end

  describe "host updates" do
    test "a new path releases the previous folder's editor", %{conn: conn, me: me} do
      {_vault, note} = note!(me, "Acme secret", @path, :shared, "Acme body")
      note!(me, "Globex note", ["CRM", "Clients", "Globex"])
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "open_note", %{"uuid" => note.uuid})

      html = reconfigure(lv, me, path: ["CRM", "Clients", "Globex"])

      refute html =~ NotesPanel.editor_id("panel", note)
      refute html =~ "Acme secret"
      assert html =~ "Globex note"
    end

    test "switching users releases the previous user's private editor", %{
      conn: conn,
      me: me,
      other: other
    } do
      {_vault, note} = note!(me, "My secret", @path, :private, "private body")
      note!(other, "Their note", @path, :private)
      {:ok, lv, _} = mount_panel(conn, me, visibility_options: [:private])
      fire(lv, "open_note", %{"uuid" => note.uuid})

      html = reconfigure(lv, other, visibility_options: [:private])

      refute html =~ NotesPanel.editor_id("panel", note)
      refute html =~ "My secret"
      assert html =~ "Their note"
    end

    test "removing the selected visibility switches to an allowed one", %{conn: conn, me: me} do
      {_vault, note} = note!(me, "Private note", @path, :private)
      note!(me, "Shared note")
      {:ok, lv, _} = mount_panel(conn, me, default_visibility: :private)
      fire(lv, "open_note", %{"uuid" => note.uuid})

      html = reconfigure(lv, me, visibility_options: [:shared])

      refute html =~ NotesPanel.editor_id("panel", note)
      refute html =~ "Private note"
      assert html =~ "Shared note"
    end

    test "an unchanged context keeps the editor and its stale guard", %{conn: conn, me: me} do
      {vault, note} = note!(me, "Plan", @path, :shared, "original")
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "open_note", %{"uuid" => note.uuid})
      {:ok, _} = Notes.update_content(vault, note, "theirs")

      assert reconfigure(lv, me, label: "New label") =~ NotesPanel.editor_id("panel", note)

      leaf(
        lv,
        {:leaf_changed,
         %{editor_id: NotesPanel.editor_id("panel", note), markdown: "mine", dirty: true}}
      )

      assert file(vault, note) == "theirs"
    end
  end

  describe "creating" do
    test "one click makes \"Note 1\": the vault, the folder chain and the file", %{
      conn: conn,
      me: me
    } do
      {:ok, lv, _} = mount_panel(conn, me)
      html = fire(lv, "new_note")

      [vault] = vaults()
      assert vault.name == "CRM"
      [note] = Notes.list_notes(vault.uuid)
      assert note.title == "Note 1"
      assert note.folder_path == "Clients/Acme"

      assert File.exists?(
               Path.join(Storage.vault_path(vault.directory), "Clients/Acme/Note 1.md")
             )

      # Opened straight away, in an editor keyed to this panel and this note.
      assert html =~ NotesPanel.editor_id("panel", note)
    end

    test "the next note takes the next free number in the folder", %{conn: conn, me: me} do
      note!(me, "Note 1")
      note!(me, "Note 3")
      note!(me, "Note 7", ["CRM", "Clients", "Globex"])

      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "new_note")
      fire(lv, "close_note")
      fire(lv, "new_note")

      [vault] = vaults()
      titles = vault.uuid |> Notes.list_notes(folder_path: "Clients/Acme") |> Enum.map(& &1.title)
      assert Enum.sort(titles) == ["Note 1", "Note 3", "Note 4", "Note 5"]
    end

    # `\d` under the `u` flag is any Unicode decimal digit, and
    # `String.to_integer/1` takes ASCII only: "Note ٣" (a valid file name) used
    # to raise inside the host's process on the next click.
    test "a number in another script is not a number here, and not a crash", %{
      conn: conn,
      me: me
    } do
      note!(me, "Note ٣")
      note!(me, "Note ３")

      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "new_note")
      assert Process.alive?(lv.pid)

      [vault] = vaults()
      titles = vault.uuid |> Notes.list_notes() |> Enum.map(& &1.title) |> Enum.sort()
      assert titles == ["Note 1", "Note ٣", "Note ３"]
    end

    test "a new note can be given a real name straight away", %{conn: conn, me: me} do
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "new_note")
      fire(lv, "start_rename")
      assert submit(lv, "rename", %{"title" => "First call"}) =~ "First call"

      [vault] = vaults()

      assert File.exists?(
               Path.join(Storage.vault_path(vault.directory), "Clients/Acme/First call.md")
             )
    end

    test "a folder, then a note inside it", %{conn: conn, me: me} do
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "start", %{"what" => "folder"})
      html = submit(lv, "create", %{"name" => "Calls"})
      assert html =~ "Calls"

      html = fire(lv, "open_folder", %{"path" => "Clients/Acme/Calls"})
      assert html =~ "Acme"

      fire(lv, "new_note")

      [vault] = vaults()

      assert [%{folder_path: "Clients/Acme/Calls", title: "Note 1"}] =
               Notes.list_notes(vault.uuid)
    end

    test "a name that cannot be a file is explained", %{conn: conn, me: me} do
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "new_note")
      fire(lv, "start_rename")
      assert submit(lv, "rename", %{"title" => "a/b"}) =~ "cannot contain"
    end

    test "an event the panel does not know is ignored, not a crash of the page", %{
      conn: conn,
      me: me
    } do
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "start", %{"what" => "note"})
      fire(lv, "create_note", %{"title" => "x"})
      fire(lv, "no_such_event", %{})
      assert Process.alive?(lv.pid)
      assert vaults() == []
    end
  end

  describe "in the reader's language" do
    test "Russian: the panel and the default title", %{conn: conn, me: me} do
      {:ok, lv, html} = mount_panel(conn, me, locale: "ru")
      assert html =~ "Только мои"
      assert html =~ "Здесь пока нет заметок."

      fire(lv, "new_note")
      [vault] = vaults()
      assert [%{title: "Заметка 1"}] = Notes.list_notes(vault.uuid)

      fire(lv, "close_note")
      fire(lv, "new_note")
      titles = vault.uuid |> Notes.list_notes() |> Enum.map(& &1.title) |> Enum.sort()
      assert titles == ["Заметка 1", "Заметка 2"]
    end

    test "Estonian", %{conn: conn, me: me} do
      {:ok, lv, html} = mount_panel(conn, me, locale: "et")
      assert html =~ "Ainult minu"
      fire(lv, "new_note")
      [vault] = vaults()
      assert [%{title: "Märge 1"}] = Notes.list_notes(vault.uuid)
    end

    test "dates use the reader's month names", %{conn: conn, me: me} do
      note!(me, "Dated")
      {:ok, _lv, html} = mount_panel(conn, me, locale: "ru")

      # Core's `Date.short/1` and core's catalogue, as everywhere else in the
      # admin; its capitalisation is core's call.
      month =
        Enum.at(~w(янв фев мар апр мая июн июл авг сен окт ноя дек), Date.utc_today().month - 1)

      assert String.downcase(html) =~ month
    end
  end

  describe "the fence around the panel's folder" do
    test "a note elsewhere in the same vault is not listed and cannot be opened", %{
      conn: conn,
      me: me
    } do
      {_vault, outside} = note!(me, "Globex secret", ["CRM", "Clients", "Globex"])
      note!(me, "Acme note")

      {:ok, lv, html} = mount_panel(conn, me)
      assert html =~ "Acme note"
      refute html =~ "Globex secret"

      html = fire(lv, "open_note", %{"uuid" => outside.uuid})
      refute html =~ "Globex secret"
    end

    test "a folder outside, or a path that climbs out, is not opened", %{conn: conn, me: me} do
      note!(me, "Globex secret", ["CRM", "Clients", "Globex"])
      {:ok, lv, _} = mount_panel(conn, me)

      for path <- ["Clients/Globex", "Clients", "", "Clients/Acme/../Globex"] do
        refute fire(lv, "open_folder", %{"path" => path}) =~ "Globex secret"
      end
    end

    test "links and suggestions only know notes inside it", %{conn: conn, me: me} do
      note!(me, "Globex secret", ["CRM", "Clients", "Globex"])
      {_vault, inside} = note!(me, "Acme plan")
      {_vault, open} = note!(me, "Acme call")

      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "open_note", %{"uuid" => open.uuid})
      id = NotesPanel.editor_id("panel", open)

      leaf(lv, {:leaf_suggest, %{editor_id: id, trigger: "[[", query: "", seq: 1}})
      assert_push_event(lv, "leaf-suggestions:" <> ^id, %{seq: 1, results: results})
      labels = Enum.map(results, & &1.label)
      assert inside.title in labels
      refute "Globex secret" in labels
      refute "Acme call" in labels

      leaf(
        lv,
        {:leaf_resolve_links, %{editor_id: id, targets: ["Acme plan", "Globex secret"], seq: 2}}
      )

      assert_push_event(lv, "leaf-link-targets:" <> ^id, %{seq: 2, targets: targets})
      assert targets["Acme plan"].exists
      refute targets["Globex secret"].exists
      # No admin URL is handed out.
      assert targets["Acme plan"].href == nil
    end

    test "a followed link opens the note here; a missing one is created here", %{
      conn: conn,
      me: me
    } do
      {_vault, plan} = note!(me, "Acme plan", @path, :shared, "the plan")
      {_vault, open} = note!(me, "Acme call")

      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "open_note", %{"uuid" => open.uuid})

      html =
        leaf(
          lv,
          {:leaf_link_clicked,
           %{editor_id: NotesPanel.editor_id("panel", open), target: "Acme plan"}}
        )

      assert html =~ NotesPanel.editor_id("panel", plan)

      html =
        leaf(
          lv,
          {:leaf_link_clicked,
           %{editor_id: NotesPanel.editor_id("panel", plan), target: "Not yet written"}}
        )

      [vault] = vaults()
      created = Notes.get_note_by_title(vault.uuid, "Not yet written")
      assert created.folder_path == "Clients/Acme"
      assert html =~ NotesPanel.editor_id("panel", created)
    end
  end

  describe "access" do
    test "view only: the notes are shown, nothing can be made or saved", %{
      conn: conn,
      me: me,
      other: other
    } do
      {vault, note} = note!(me, "Shared note", @path, :shared, "original")

      Application.put_env(:phoenix_kit_knowledge_base, :authorize, {Hooks, :view_only})
      {:ok, lv, html} = mount_panel(conn, other)
      assert html =~ "Shared note"
      refute html =~ "hero-document-plus"

      # The buttons are gone, and the events behind them are refused anyway.
      assert fire(lv, "new_note") =~ "You cannot do that here."
      assert fire(lv, "start", %{"what" => "folder"}) =~ "You cannot do that here."
      fire(lv, "open_note", %{"uuid" => note.uuid})
      id = NotesPanel.editor_id("panel", note)
      leaf(lv, {:leaf_link_clicked, %{editor_id: id, target: "Sneaky"}})
      assert length(Notes.list_notes(vault.uuid)) == 1

      leaf(lv, {:leaf_changed, %{editor_id: id, markdown: "vandalised", html: "", dirty: true}})
      assert file(vault, note) == "original"
    end

    test "no access: nothing is shown", %{conn: conn, me: me, other: other} do
      note!(me, "Shared note")
      Application.put_env(:phoenix_kit_knowledge_base, :authorize, {Hooks, :nobody})
      {:ok, _lv, html} = mount_panel(conn, other)
      assert html =~ "You do not have access"
      refute html =~ "Shared note"
    end

    test "private notes are each person's own", %{conn: conn, me: me, other: other} do
      note!(me, "My private thought", @path, :private)

      {:ok, lv, html} = mount_panel(conn, me, default_visibility: :private)
      assert html =~ "My private thought"

      {:ok, _lv, html} = mount_panel(conn, other, default_visibility: :private)
      refute html =~ "My private thought"

      # Switching to the shared notes does not show it either.
      refute fire(lv, "visibility", %{"to" => "shared"}) =~ "My private thought"
    end

    test "a forged visibility is ignored", %{conn: conn, me: me} do
      {:ok, lv, _} = mount_panel(conn, me, visibility_options: [:shared])
      fire(lv, "visibility", %{"to" => "private"})
      fire(lv, "new_note")
      assert [%{scope: "system"}] = vaults()
    end

    test "a plain user is not shown the admin link", %{conn: conn, me: me} do
      note!(me, "Anything")
      {:ok, _lv, html} = mount_panel(conn, me)
      refute html =~ "Open the whole vault"
    end

    test "the vault link is off unless asked for, even for an admin", %{conn: conn, me: me} do
      {:ok, _} = Roles.assign_role(me, "Admin")
      # The module is not registered in the test app, so its own key would be
      # refused; the wildcard key holds every module's.
      admin = Roles.get_role_by_name("Admin")
      {:ok, _} = Permissions.grant_permission(admin.uuid, "*")
      # Their own vault: they own it, so the admin page would open for them.
      note!(me, "Anything", @path, :private)

      {:ok, _lv, html} = mount_panel(conn, me, default_visibility: :private)
      refute html =~ "Open the whole vault"

      {:ok, _lv, html} = mount_panel(conn, me, default_visibility: :private, vault_link: true)
      assert html =~ "Open the whole vault"
    end

    test "the vault link stays hidden from a plain user who asks for it", %{conn: conn, me: me} do
      note!(me, "Anything")
      {:ok, _lv, html} = mount_panel(conn, me, vault_link: true)
      refute html =~ "Open the whole vault"
    end

    test "the list says who wrote each note and who changed it last", %{
      conn: conn,
      me: me,
      other: other
    } do
      {:ok, _} = Auth.update_user_profile(me, %{"first_name" => "Ada", "last_name" => "Lovelace"})

      {:ok, _} =
        Auth.update_user_profile(other, %{"first_name" => "Grace", "last_name" => "Hopper"})

      {vault, note} = note!(me, "Minutes")
      {:ok, _} = Notes.update_content(vault, note, "changed", actor_uuid: other.uuid)

      {:ok, _lv, html} = mount_panel(conn, me)
      assert html =~ "Created"
      assert html =~ "Modified"
      assert html =~ "Ada Lovelace"
      assert html =~ "Grace Hopper"
    end

    # Everyone who may read the panel reads its bylines: a person with no name
    # is shown as core shows them, by the email's local part, never the address.
    test "a writer with no name is not shown by their whole email address", %{
      conn: conn,
      me: me,
      other: other
    } do
      {vault, note} = note!(me, "Minutes")
      {:ok, _} = Notes.update_content(vault, note, "changed", actor_uuid: other.uuid)

      {:ok, _lv, html} = mount_panel(conn, me)
      [local, _domain] = String.split(other.email, "@")
      assert html =~ local
      refute html =~ other.email
    end
  end

  describe "writing" do
    setup %{me: me} do
      {vault, note} = note!(me, "Call notes", @path, :shared, "before")
      %{vault: vault, note: note}
    end

    test "an edit is written to the file", %{conn: conn, me: me, vault: vault, note: note} do
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "open_note", %{"uuid" => note.uuid})
      id = NotesPanel.editor_id("panel", note)

      lv
      |> with_target("##{id}")
      |> render_hook("content_changed", %{markdown: "after", html: "", dirty: true})

      assert_push_event(lv, "leaf-command:" <> ^id, %{action: "mark_saved", content: "after"})
      html = render(lv)
      assert file(vault, note) == "after"
      assert html =~ "Saved"
    end

    test "reload takes the file even when the index still has the opening text", %{
      conn: conn,
      me: me,
      vault: vault,
      note: note
    } do
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "open_note", %{"uuid" => note.uuid})
      id = NotesPanel.editor_id("panel", note)
      {:ok, _} = Storage.write_note(vault.directory, note.relative_path, "external")
      leaf(lv, {:leaf_changed, %{editor_id: id, markdown: "mine", dirty: true}})
      fire(lv, "reload_note")
      assert_push_event(lv, "leaf-command:" <> ^id, %{action: "set_content", content: "external"})
      leaf(lv, {:leaf_changed, %{editor_id: id, markdown: "merged", dirty: true}})
      assert file(vault, note) == "merged"
    end

    test "a late link click cannot create a note in another folder", %{
      conn: conn,
      me: me,
      note: note
    } do
      {vault, other} = note!(me, "Other", ["CRM", "Clients", "Globex"])
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "open_note", %{"uuid" => note.uuid})
      reconfigure(lv, me, path: ["CRM", "Clients", "Globex"])
      fire(lv, "open_note", %{"uuid" => other.uuid})

      html =
        leaf(
          lv,
          {:leaf_link_clicked,
           %{editor_id: NotesPanel.editor_id("panel", note), target: "Old target"}}
        )

      assert is_nil(Notes.get_note_by_title(vault.uuid, "Old target"))
      assert html =~ NotesPanel.editor_id("panel", other)
    end

    test "a late edit from another note's editor is dropped", %{
      conn: conn,
      me: me,
      vault: vault,
      note: note
    } do
      {_vault, other} = note!(me, "Other note", @path, :shared, "other")
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "open_note", %{"uuid" => note.uuid})

      leaf(
        lv,
        {:leaf_changed,
         %{editor_id: NotesPanel.editor_id("panel", other), markdown: "wrong", dirty: true}}
      )

      assert file(vault, note) == "before"
      assert file(vault, other) == "other"
    end

    test "opening a note does not rewrite it", %{conn: conn, me: me, vault: vault, note: note} do
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "open_note", %{"uuid" => note.uuid})
      mtime = File.stat!(Path.join(Storage.vault_path(vault.directory), note.relative_path)).mtime

      leaf(
        lv,
        {:leaf_changed,
         %{editor_id: NotesPanel.editor_id("panel", note), markdown: "before", dirty: false}}
      )

      assert File.stat!(Path.join(Storage.vault_path(vault.directory), note.relative_path)).mtime ==
               mtime
    end

    test "a file changed elsewhere is not overwritten until the writer chooses to",
         %{conn: conn, me: me, vault: vault, note: note} do
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "open_note", %{"uuid" => note.uuid})
      id = NotesPanel.editor_id("panel", note)

      # Someone else's save, straight to disk.
      {:ok, _} = Storage.write_note(vault.directory, note.relative_path, "theirs")

      html = leaf(lv, {:leaf_changed, %{editor_id: id, markdown: "mine", html: "", dirty: true}})
      assert html =~ "changed somewhere else"
      assert file(vault, note) == "theirs"

      refute_push_event(lv, "leaf-command:" <> id, %{action: "mark_saved"})
      fire(lv, "overwrite_note")
      assert_push_event(lv, "leaf-command:" <> ^id, %{action: "mark_saved", content: "mine"})
      assert file(vault, note) == "mine"
    end

    test "rename and trash", %{conn: conn, me: me, vault: vault, note: note} do
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "open_note", %{"uuid" => note.uuid})
      fire(lv, "start_rename")
      assert submit(lv, "rename", %{"title" => "Renamed call"}) =~ "Renamed call"
      assert [%{title: "Renamed call"}] = Notes.list_notes(vault.uuid)

      html = fire(lv, "trash_note")
      assert html =~ "trash"
      assert Notes.list_notes(vault.uuid) == []
    end

    test "without a Leaf that supports notify, a plain markdown editor edits in place",
         %{conn: conn, me: me, vault: vault, note: note} do
      Application.put_env(:phoenix_kit_knowledge_base, :leaf_notify, false)
      on_exit(fn -> Application.delete_env(:phoenix_kit_knowledge_base, :leaf_notify) end)

      {:ok, lv, _} = mount_panel(conn, me)
      html = fire(lv, "open_note", %{"uuid" => note.uuid})
      refute html =~ NotesPanel.editor_id("panel", note)
      assert has_element?(lv, "#panel-plain-#{note.uuid}", "before")
      assert html =~ "Saved as you type"

      # What the textarea sends (browsers use CRLF).
      html =
        lv
        |> form("#panel-plain-form", %{"note" => note.uuid, "content" => "line one\r\nline two"})
        |> render_change()

      assert file(vault, note) == "line one\nline two"
      assert html =~ "Saved"
    end

    test "the plain editor drops a late change for a note no longer open, and keeps the guard",
         %{conn: conn, me: me, vault: vault, note: note} do
      Application.put_env(:phoenix_kit_knowledge_base, :leaf_notify, false)
      on_exit(fn -> Application.delete_env(:phoenix_kit_knowledge_base, :leaf_notify) end)
      {_vault, other} = note!(me, "Other note", @path, :shared, "other")

      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "open_note", %{"uuid" => note.uuid})

      # A debounced change naming another note: ignored.
      fire(lv, "plain_edit", %{"note" => other.uuid, "content" => "wrong"})
      assert file(vault, note) == "before"
      assert file(vault, other) == "other"

      # Someone else's save, straight to disk: not overwritten until chosen.
      {:ok, _} = Storage.write_note(vault.directory, note.relative_path, "theirs")
      html = fire(lv, "plain_edit", %{"note" => note.uuid, "content" => "mine"})
      assert html =~ "changed somewhere else"
      assert file(vault, note) == "theirs"

      fire(lv, "overwrite_note")
      assert file(vault, note) == "mine"
    end

    test "the plain editor is read-only, and refuses, for view-only access",
         %{conn: conn, other: other, vault: vault, note: note} do
      Application.put_env(:phoenix_kit_knowledge_base, :leaf_notify, false)
      on_exit(fn -> Application.delete_env(:phoenix_kit_knowledge_base, :leaf_notify) end)
      Application.put_env(:phoenix_kit_knowledge_base, :authorize, {Hooks, :view_only})

      {:ok, lv, _} = mount_panel(conn, other)
      fire(lv, "open_note", %{"uuid" => note.uuid})
      assert has_element?(lv, "#panel-plain-#{note.uuid}[readonly]")

      fire(lv, "plain_edit", %{"note" => note.uuid, "content" => "forged"})
      assert file(vault, note) == "before"
    end

    test "a note moved out of the folder is let go of, not followed", %{
      conn: conn,
      me: me,
      vault: vault,
      note: note
    } do
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "open_note", %{"uuid" => note.uuid})
      id = NotesPanel.editor_id("panel", note)

      # Moved elsewhere in the vault, on the admin page, while it is open here.
      {:ok, _} = Notes.create_folder(vault, "Clients", "Globex")
      {:ok, moved} = Notes.move_note(vault, note, "Clients/Globex")
      {:ok, _} = Notes.update_content(vault, moved, "Globex's now")

      # The next save fails (the file is gone from here), which offers "Take
      # theirs". Taking it must not open the note where it went.
      leaf(lv, {:leaf_changed, %{editor_id: id, markdown: "mine", html: "", dirty: true}})
      html = fire(lv, "reload_note")
      refute html =~ "Globex&#39;s now"
      refute html =~ id
      assert html =~ "moved or deleted"

      # And the poll lets go of it too.
      fire(lv, "open_note", %{"uuid" => note.uuid})
      refute tick(lv) =~ id
    end

    test "the poll lets go of an open note the panel's fence no longer holds", %{
      conn: conn,
      me: me,
      vault: vault,
      note: note
    } do
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "open_note", %{"uuid" => note.uuid})
      id = NotesPanel.editor_id("panel", note)

      {:ok, _} = Notes.create_folder(vault, "Clients", "Globex")
      {:ok, _} = Notes.move_note(vault, note, "Clients/Globex")

      html = tick(lv)
      refute html =~ id
      assert html =~ "moved or deleted"
    end

    test "a note renamed elsewhere stays open and saves under its new name", %{
      conn: conn,
      me: me,
      vault: vault,
      note: note
    } do
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "open_note", %{"uuid" => note.uuid})
      id = NotesPanel.editor_id("panel", note)

      {:ok, renamed} = Notes.rename_note(vault, note, "Renamed elsewhere")
      assert tick(lv) =~ "Renamed elsewhere"

      html = leaf(lv, {:leaf_changed, %{editor_id: id, markdown: "after", html: "", dirty: true}})
      refute html =~ "changed somewhere else"
      assert file(vault, renamed) == "after"
    end

    test "the vault deleted under an open note closes the note, not the page", %{
      conn: conn,
      me: me,
      vault: vault,
      note: note
    } do
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "open_note", %{"uuid" => note.uuid})
      id = NotesPanel.editor_id("panel", note)

      {:ok, _} = PhoenixKitKnowledgeBase.Vaults.delete(vault)
      refute tick(lv) =~ id

      # A keystroke Leaf had already debounced arrives after.
      leaf(lv, {:leaf_changed, %{editor_id: id, markdown: "late", html: "", dirty: true}})
      assert Process.alive?(lv.pid)
    end

    test "losing view access stops the editor's messages opening anything", %{
      conn: conn,
      me: me,
      note: note
    } do
      {_vault, plan} = note!(me, "Acme plan", @path, :shared, "the plan")
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "open_note", %{"uuid" => note.uuid})

      Application.put_env(:phoenix_kit_knowledge_base, :authorize, {Hooks, :nobody})

      html =
        leaf(
          lv,
          {:leaf_link_clicked,
           %{editor_id: NotesPanel.editor_id("panel", note), target: "Acme plan"}}
        )

      refute html =~ NotesPanel.editor_id("panel", plan)
    end

    test "the host page never receives a message meant for the panel", %{
      conn: conn,
      me: me,
      note: note
    } do
      # HostLive has no handle_info/2 at all: anything sent to it would crash it.
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "open_note", %{"uuid" => note.uuid})
      leaf(lv, {:leaf_mode_changed, %{editor_id: "x", mode: :markdown}})
      leaf(lv, {:leaf_focus, %{editor_id: "x"}})
      assert Process.alive?(lv.pid)
    end
  end

  describe "renaming from the title" do
    setup %{me: me} do
      {vault, note} = note!(me, "Call notes")
      %{vault: vault, note: note}
    end

    test "the title reads as the way to rename", %{conn: conn, me: me, note: note} do
      {:ok, lv, _} = mount_panel(conn, me)
      html = fire(lv, "open_note", %{"uuid" => note.uuid})
      assert html =~ "Click to rename"
      assert html =~ "Rename “Call notes”"
    end

    test "leaving the field saves the new title", %{conn: conn, me: me, note: note} do
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "open_note", %{"uuid" => note.uuid})
      fire(lv, "start_rename")
      html = fire(lv, "rename_note", %{"value" => "Call with Acme"})
      assert html =~ "Call with Acme"
      refute html =~ ~s(id="panel-rename")
    end

    test "an unchanged title just closes the field", %{conn: conn, me: me, note: note} do
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "open_note", %{"uuid" => note.uuid})
      fire(lv, "start_rename")
      html = fire(lv, "rename_note", %{"value" => "Call notes "})
      refute html =~ ~s(id="panel-rename")
      refute html =~ "already here"
    end

    test "a blur after Escape renames nothing", %{conn: conn, me: me, note: note} do
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "open_note", %{"uuid" => note.uuid})
      fire(lv, "start_rename")
      fire(lv, "cancel")
      html = fire(lv, "rename_note", %{"value" => "Typed then abandoned"})
      refute html =~ "Typed then abandoned"
      assert Notes.get_note(note.vault_uuid, note.uuid).title == "Call notes"
    end
  end

  describe "the folder tree and drag and drop" do
    # The panel's folder is "Clients/Acme" in the "CRM" vault.
    setup %{me: me} do
      {vault, note} = note!(me, "Loose note")
      {:ok, calls} = Notes.create_folder(vault, "Clients/Acme", "Calls")
      {:ok, _} = Notes.create_folder(vault, "Clients/Acme/Calls", "2026")
      {:ok, outside} = Notes.create_folder(vault, "Clients", "Globex")
      %{vault: vault, note: note, calls: calls, outside: outside}
    end

    defp folder!(vault, path), do: Notes.get_folder_by_path(vault.uuid, path)

    test "the tree shows the panel's folders and notes, and nothing above them", %{
      conn: conn,
      me: me,
      calls: calls,
      outside: outside
    } do
      {:ok, _lv, html} = mount_panel(conn, me)
      assert html =~ ~s(id="panel-tree")
      assert html =~ ~s(phx-hook="MediaDragDrop")
      assert html =~ ~s(data-drop-folder="#{calls.uuid}")
      assert html =~ ~s(data-draggable-file=)
      refute html =~ outside.uuid
      refute html =~ "Globex"
    end

    test "a folder has a back arrow up one level; the panel's own folder has none", %{
      conn: conn,
      me: me,
      calls: calls
    } do
      back = ~s(phx-value-path="Clients/Acme")
      {:ok, lv, html} = mount_panel(conn, me)
      refute html =~ ~s(aria-label="Back")

      html = fire(lv, "navigate_folder", %{"folder-uuid" => calls.uuid})
      assert html =~ ~s(aria-label="Back")
      assert html =~ back

      # Two levels down, it goes up one.
      html = fire(lv, "open_folder", %{"path" => "Clients/Acme/Calls/2026"})
      assert html =~ ~s(phx-value-path="Clients/Acme/Calls")

      html = fire(lv, "open_folder", %{"path" => "Clients/Acme"})
      assert html =~ "Loose note"
      refute html =~ ~s(aria-label="Back")
    end

    test "the tree starts collapsed, and opens on its chevron", %{conn: conn, me: me} do
      {:ok, lv, html} = mount_panel(conn, me)
      assert html =~ ~r/id="panel-tree-expanded-0"[^>]*class="[^"]*hidden/
      refute html =~ ~r/id="panel-tree-collapsed-0"[^>]*class="[^"]*hidden/

      html = fire(lv, "toggle_sidebar")
      refute html =~ ~r/id="panel-tree-expanded-0"[^>]*class="[^"]*hidden/
    end

    test "a folder's row says how much is in it and who changed it last", %{
      conn: conn,
      me: me,
      other: other,
      vault: vault
    } do
      {:ok, _} =
        Auth.update_user_profile(other, %{"first_name" => "Grace", "last_name" => "Hopper"})

      {:ok, inner} =
        Notes.create_note(
          vault,
          %{title: "Deep", folder_path: "Clients/Acme/Calls/2026"},
          me.uuid
        )

      {:ok, _} = Notes.update_content(vault, inner, "changed", actor_uuid: other.uuid)

      {:ok, _lv, html} = mount_panel(conn, me)

      [row] =
        Regex.run(
          ~r/<tr[^>]*id="panel-folder-[^"]+"(?:(?!<\/tr>).)*Calls(?:(?!<\/tr>).)*<\/tr>/s,
          html
        )

      assert row =~ "1 note"
      assert row =~ "Grace Hopper"
    end

    test "a folder is opened from the tree, and a forged one is ignored", %{
      conn: conn,
      me: me,
      calls: calls,
      outside: outside
    } do
      {:ok, lv, _} = mount_panel(conn, me)
      html = fire(lv, "navigate_folder", %{"folder-uuid" => calls.uuid})
      assert html =~ "2026"

      html = fire(lv, "navigate_folder", %{"folder-uuid" => outside.uuid})
      assert html =~ "2026"
      refute html =~ "Globex"

      html = fire(lv, "navigate_root")
      assert html =~ "Loose note"
    end

    test "a note dropped on a folder moves there on disk", %{
      conn: conn,
      me: me,
      vault: vault,
      note: note,
      calls: calls
    } do
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "move_file_to_folder", %{"file_uuid" => note.uuid, "folder_uuid" => calls.uuid})

      moved = Notes.get_note(vault.uuid, note.uuid)
      assert moved.folder_path == "Clients/Acme/Calls"
      assert File.exists?(Path.join(Storage.vault_path(vault.directory), moved.relative_path))

      # …and back to the top of the panel ("" is the hook's name for it).
      fire(lv, "move_file_to_folder", %{"file_uuid" => note.uuid, "folder_uuid" => ""})
      assert Notes.get_note(vault.uuid, note.uuid).folder_path == "Clients/Acme"
    end

    test "nothing is moved out of the panel's folder", %{
      conn: conn,
      me: me,
      vault: vault,
      note: note,
      calls: calls,
      outside: outside
    } do
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "move_file_to_folder", %{"file_uuid" => note.uuid, "folder_uuid" => outside.uuid})
      assert Notes.get_note(vault.uuid, note.uuid).folder_path == "Clients/Acme"

      fire(lv, "move_folder_to_folder", %{
        "folder_uuid" => calls.uuid,
        "target_uuid" => outside.uuid
      })

      assert folder!(vault, "Clients/Acme/Calls")

      # A folder outside cannot be pulled in either.
      fire(lv, "move_folder_to_folder", %{
        "folder_uuid" => outside.uuid,
        "target_uuid" => calls.uuid
      })

      assert folder!(vault, "Clients/Globex")
    end

    test "a folder dropped on another moves with what is in it", %{
      conn: conn,
      me: me,
      vault: vault,
      note: note,
      calls: calls
    } do
      {:ok, archive} = Notes.create_folder(vault, "Clients/Acme", "Archive")
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "move_file_to_folder", %{"file_uuid" => note.uuid, "folder_uuid" => calls.uuid})

      fire(lv, "move_folder_to_folder", %{
        "folder_uuid" => calls.uuid,
        "target_uuid" => archive.uuid
      })

      assert folder!(vault, "Clients/Acme/Archive/Calls")
      assert folder!(vault, "Clients/Acme/Archive/Calls/2026")
      assert Notes.get_note(vault.uuid, note.uuid).folder_path == "Clients/Acme/Archive/Calls"
    end

    test "a folder is not dropped into itself", %{conn: conn, me: me, vault: vault, calls: calls} do
      inner = folder!(vault, "Clients/Acme/Calls/2026")
      {:ok, lv, _} = mount_panel(conn, me)

      fire(lv, "move_folder_to_folder", %{
        "folder_uuid" => calls.uuid,
        "target_uuid" => inner.uuid
      })

      assert folder!(vault, "Clients/Acme/Calls")
    end

    test "the open note follows its folder, and is saved where it went", %{
      conn: conn,
      me: me,
      vault: vault,
      note: note,
      calls: calls
    } do
      {:ok, archive} = Notes.create_folder(vault, "Clients/Acme", "Archive")
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "move_file_to_folder", %{"file_uuid" => note.uuid, "folder_uuid" => calls.uuid})
      fire(lv, "open_note", %{"uuid" => note.uuid})

      fire(lv, "move_folder_to_folder", %{
        "folder_uuid" => calls.uuid,
        "target_uuid" => archive.uuid
      })

      id = NotesPanel.editor_id("panel", note)

      html =
        leaf(lv, {:leaf_changed, %{editor_id: id, markdown: "moved, then typed", dirty: true}})

      assert html =~ "Saved"
      assert file(vault, Notes.get_note(vault.uuid, note.uuid)) == "moved, then typed"
    end

    test "a folder is renamed from the tree", %{conn: conn, me: me, vault: vault, calls: calls} do
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "start_rename_folder", %{"folder-uuid" => calls.uuid})
      fire(lv, "rename_folder", %{"folder_uuid" => calls.uuid, "name" => "Meetings"})
      assert folder!(vault, "Clients/Acme/Meetings")
      refute folder!(vault, "Clients/Acme/Calls")
    end

    test "the tree's \"+\" beside an open note brings up the folder name field", %{
      conn: conn,
      me: me,
      note: note
    } do
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "open_note", %{"uuid" => note.uuid})
      html = fire(lv, "open_new_folder_modal")
      assert html =~ ~s(id="panel-create")
    end

    # With `poll: 0` the tree is the mount's picture until the panel itself
    # changes something; every folder an event names is read again.
    test "a folder moved away since the tree was drawn is neither moved nor renamed", %{
      conn: conn,
      me: me,
      vault: vault,
      note: note,
      calls: calls
    } do
      {:ok, lv, _} = mount_panel(conn, me)
      {:ok, _} = Notes.relocate_folder(vault, calls, "Clients/Globex/Calls")
      # Another folder takes the old path.
      {:ok, newcomer} = Notes.create_folder(vault, "Clients/Acme", "Calls")
      refute newcomer.uuid == calls.uuid

      fire(lv, "rename_folder", %{"folder_uuid" => calls.uuid, "name" => "Meetings"})
      refute folder!(vault, "Clients/Acme/Meetings")
      assert folder!(vault, "Clients/Acme/Calls").uuid == newcomer.uuid
      assert folder!(vault, "Clients/Globex/Calls")

      # Nor is the old picture a drop target: the note stays where it is.
      fire(lv, "move_file_to_folder", %{"file_uuid" => note.uuid, "folder_uuid" => calls.uuid})
      assert Notes.get_note(vault.uuid, note.uuid).folder_path == "Clients/Acme"
    end

    test "the panel's own folder is not renamed or moved from it", %{
      conn: conn,
      me: me,
      vault: vault,
      calls: calls
    } do
      own = folder!(vault, "Clients/Acme")
      {:ok, lv, _} = mount_panel(conn, me)

      fire(lv, "rename_folder", %{"folder_uuid" => own.uuid, "name" => "Renamed"})
      fire(lv, "move_folder_to_folder", %{"folder_uuid" => own.uuid, "target_uuid" => calls.uuid})

      assert folder!(vault, "Clients/Acme").uuid == own.uuid
      refute folder!(vault, "Clients/Renamed")
    end

    test "someone who may only read gets no drag and no moves", %{
      conn: conn,
      me: me,
      vault: vault,
      note: note,
      calls: calls
    } do
      with_hook({Hooks, :view_only}, fn ->
        {:ok, lv, html} = mount_panel(conn, me)
        refute html =~ "MediaDragDrop"
        refute html =~ "data-draggable-file"

        fire(lv, "move_file_to_folder", %{"file_uuid" => note.uuid, "folder_uuid" => calls.uuid})
        assert Notes.get_note(vault.uuid, note.uuid).folder_path == "Clients/Acme"
      end)
    end
  end

  # `@note.content_hash` is what the stale guard compares the file against. A
  # row read after someone else saved carries their hash; taking it whole lets
  # the next keystroke overwrite their save with no prompt.
  describe "a peer's save is never adopted by the open editor" do
    setup %{me: me} do
      {vault, note} = note!(me, "Shared", @path, :shared, "v1")
      {:ok, calls} = Notes.create_folder(vault, "Clients/Acme", "Calls")
      %{vault: vault, note: note, calls: calls}
    end

    defp type(lv, note, markdown) do
      leaf(
        lv,
        {:leaf_changed,
         %{editor_id: NotesPanel.editor_id("panel", note), markdown: markdown, dirty: true}}
      )
    end

    defp peer_saves(vault, note) do
      {:ok, _} = Notes.update_content(vault, Notes.get_note(vault.uuid, note.uuid), "peer edit")
    end

    defp on_disk(vault, note), do: file(vault, Notes.get_note(vault.uuid, note.uuid))

    test "dragging the open note into a folder", %{
      conn: conn,
      me: me,
      vault: vault,
      note: note,
      calls: calls
    } do
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "open_note", %{"uuid" => note.uuid})
      peer_saves(vault, note)

      html =
        fire(lv, "move_file_to_folder", %{"file_uuid" => note.uuid, "folder_uuid" => calls.uuid})

      assert html =~ "Someone else changed this note."

      html = type(lv, note, "v1 and mine")
      assert html =~ "This note was changed somewhere else"
      assert on_disk(vault, note) == "peer edit"
      assert Notes.get_note(vault.uuid, note.uuid).folder_path == "Clients/Acme/Calls"
    end

    test "moving a folder while a note is open", %{
      conn: conn,
      me: me,
      vault: vault,
      note: note,
      calls: calls
    } do
      {:ok, archive} = Notes.create_folder(vault, "Clients/Acme", "Archive")
      {:ok, _} = Notes.move_note(vault, note, "Clients/Acme/Calls")
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "open_note", %{"uuid" => note.uuid})
      peer_saves(vault, note)

      fire(lv, "move_folder_to_folder", %{
        "folder_uuid" => calls.uuid,
        "target_uuid" => archive.uuid
      })

      assert type(lv, note, "v1 and mine") =~ "This note was changed somewhere else"
      assert on_disk(vault, note) == "peer edit"

      # Their version, then typing on, saves where the note went.
      fire(lv, "reload_note")
      type(lv, note, "peer edit and mine")
      assert on_disk(vault, note) == "peer edit and mine"
      assert Notes.get_note(vault.uuid, note.uuid).folder_path == "Clients/Acme/Archive/Calls"
    end

    test "renaming the open note", %{conn: conn, me: me, vault: vault, note: note} do
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "open_note", %{"uuid" => note.uuid})
      peer_saves(vault, note)
      fire(lv, "start_rename")
      fire(lv, "rename_note", %{"value" => "Renamed"})

      assert type(lv, note, "v1 and mine") =~ "This note was changed somewhere else"
      assert %{title: "Renamed"} = Notes.get_note(vault.uuid, note.uuid)
      assert on_disk(vault, note) == "peer edit"
    end

    test "opening the note that is already open", %{conn: conn, me: me, vault: vault, note: note} do
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "open_note", %{"uuid" => note.uuid})
      peer_saves(vault, note)
      assert tick(lv) =~ "Someone else changed this note."

      assert fire(lv, "open_note", %{"uuid" => note.uuid}) =~ "Someone else changed this note."
      assert type(lv, note, "v1 and mine") =~ "This note was changed somewhere else"
      assert on_disk(vault, note) == "peer edit"
    end

    # Before the next poll `@note` still names the path the note was opened
    # at. "Keep mine" forces the write and skips the stale guard, so that path
    # must not be where the bytes go: a different note may be there now.
    test "keeping mine after a move writes where the note is, not where it was", %{
      conn: conn,
      me: me,
      vault: vault,
      note: note,
      calls: calls
    } do
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "open_note", %{"uuid" => note.uuid})
      {:ok, moved} = Notes.move_note(vault, note, calls.relative_path)
      {:ok, _} = Notes.update_content(vault, moved, "peer edit")

      {:ok, occupant} =
        Notes.create_note(
          vault,
          %{title: note.title, folder_path: "Clients/Acme", content: "occupant"},
          me.uuid
        )

      assert type(lv, note, "mine") =~ "changed somewhere else"
      assert on_disk(vault, note) == "peer edit"
      assert file(vault, occupant) == "occupant"

      fire(lv, "overwrite_note")

      saved = Notes.get_note(vault.uuid, note.uuid)
      assert saved.folder_path == calls.relative_path
      assert file(vault, saved) == "mine"
      assert file(vault, Notes.get_note(vault.uuid, occupant.uuid)) == "occupant"
    end

    test "a keystroke before the next poll saves a moved note where it went", %{
      conn: conn,
      me: me,
      vault: vault,
      note: note,
      calls: calls
    } do
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "open_note", %{"uuid" => note.uuid})
      {:ok, _} = Notes.move_note(vault, note, calls.relative_path)

      html = type(lv, note, "typed after the move")

      refute html =~ "changed somewhere else"
      assert html =~ "Saved"
      saved = Notes.get_note(vault.uuid, note.uuid)
      assert saved.folder_path == calls.relative_path
      assert file(vault, saved) == "typed after the move"
      refute File.exists?(Path.join(Storage.vault_path(vault.directory), note.relative_path))
    end
  end

  describe "stale pictures of the panel's own state" do
    setup %{me: me} do
      {vault, note} = note!(me, "Open one")
      {:ok, calls} = Notes.create_folder(vault, "Clients/Acme", "Calls")
      %{vault: vault, note: note, calls: calls}
    end

    test "trash acts on the note as it is now, not as it was opened", %{
      conn: conn,
      me: me,
      vault: vault,
      note: note
    } do
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "open_note", %{"uuid" => note.uuid})
      {:ok, _} = Notes.create_folder(vault, "Clients", "Globex")
      {:ok, out} = Notes.move_note(vault, note, "Clients/Globex")

      assert fire(lv, "trash_note") =~ "That note was moved or deleted."
      assert %{folder_path: "Clients/Globex"} = Notes.get_note(vault.uuid, note.uuid)
      assert File.exists?(Path.join(Storage.vault_path(vault.directory), out.relative_path))
    end

    test "a note is not created in a folder moved away since it was shown", %{
      conn: conn,
      me: me,
      vault: vault,
      calls: calls
    } do
      {:ok, archive} = Notes.create_folder(vault, "Clients/Acme", "Archive")
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "navigate_folder", %{"folder-uuid" => calls.uuid})
      {:ok, _} = Notes.relocate_folder(vault, calls, "#{archive.relative_path}/Calls")

      assert fire(lv, "new_note") =~ "That folder was moved or deleted."
      refute File.exists?(Path.join(Storage.vault_path(vault.directory), "Clients/Acme/Calls"))
      assert Notes.get_folder_by_path(vault.uuid, "Clients/Acme/Calls") == nil
    end

    test "closing a note after access was withdrawn shows no fresh listing", %{
      conn: conn,
      me: me,
      vault: vault,
      note: note
    } do
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "open_note", %{"uuid" => note.uuid})
      Application.put_env(:phoenix_kit_knowledge_base, :authorize, {Hooks, :nobody})

      {:ok, _} =
        Notes.create_note(vault, %{title: "Written later", folder_path: "Clients/Acme"}, me.uuid)

      refute fire(lv, "close_note") =~ "Written later"
    end

    test "the tree opens a folder where it is now, not where it was drawn", %{
      conn: conn,
      me: me,
      vault: vault,
      calls: calls
    } do
      {:ok, archive} = Notes.create_folder(vault, "Clients/Acme", "Archive")
      {:ok, lv, _} = mount_panel(conn, me)
      {:ok, _} = Notes.relocate_folder(vault, calls, "#{archive.relative_path}/Calls")

      fire(lv, "navigate_folder", %{"folder-uuid" => calls.uuid})
      fire(lv, "new_note")

      assert %{folder_path: "Clients/Acme/Archive/Calls"} =
               Notes.get_note_by_path(vault.uuid, "Clients/Acme/Archive/Calls/Note 1.md")

      refute Notes.get_folder_by_path(vault.uuid, "Clients/Acme/Calls")
    end

    test "the tree does not open a folder that has left the panel", %{
      conn: conn,
      me: me,
      vault: vault,
      calls: calls
    } do
      {:ok, lv, _} = mount_panel(conn, me)
      {:ok, _} = Notes.relocate_folder(vault, calls, "Clients/Globex/Calls")

      assert fire(lv, "navigate_folder", %{"folder-uuid" => calls.uuid}) =~
               "That folder was moved or deleted."

      refute Notes.get_folder_by_path(vault.uuid, "Clients/Acme/Calls")
    end

    test "a poll leaves a folder that has since moved", %{
      conn: conn,
      me: me,
      vault: vault,
      note: note,
      calls: calls
    } do
      {:ok, lv, _} = mount_panel(conn, me)
      fire(lv, "navigate_folder", %{"folder-uuid" => calls.uuid})
      {:ok, _} = Notes.relocate_folder(vault, calls, "Clients/Globex/Calls")

      html = tick(lv)
      assert html =~ "That folder was moved or deleted."
      assert html =~ note.title
      refute Notes.get_folder_by_path(vault.uuid, "Clients/Acme/Calls")
    end

    test "a tick from an earlier timer chain is dropped", %{conn: conn, me: me, vault: vault} do
      {:ok, lv, _} = mount_panel(conn, me)

      {:ok, _} =
        Notes.create_note(vault, %{title: "Not yet listed", folder_path: "Clients/Acme"}, me.uuid)

      Phoenix.LiveView.send_update(lv.pid, NotesPanel, id: "panel", tick: make_ref())
      refute render(lv) =~ "Not yet listed"
      assert tick(lv) =~ "Not yet listed"
    end
  end
end
