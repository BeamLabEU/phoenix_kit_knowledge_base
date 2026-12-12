defmodule PhoenixKitKnowledgeBase.Integration.VaultLiveTest do
  @moduledoc """
  The admin pages, mounted. Routed through `Test.Router` with the scope core's
  admin hook would assign; core's chrome (the header bar and its toolbar) is
  not there, so the toolbar is rendered as the component it is.

  The vault page's fixture has a folder with a note in it on purpose: a page
  that renders an empty tree has not rendered the tree (see AGENTS.md on
  `smoke_http.exs`).
  """
  use PhoenixKitKnowledgeBase.DataCase

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKitKnowledgeBase.{Notes, Paths, Storage, Vaults}
  alias PhoenixKitKnowledgeBase.Web.VaultLive

  @endpoint PhoenixKitKnowledgeBase.Test.Endpoint

  setup do
    me = user_fixture()
    scope = Scope.for_user(me)
    {:ok, vault} = Vaults.create(%{"name" => "Research"}, scope, :user)
    {:ok, _} = Notes.create_folder(vault, "", "papers")

    {:ok, note} =
      Notes.create_note(
        vault,
        %{title: "Ideas", folder_path: "papers", content: "first draft"},
        me.uuid
      )

    conn = Plug.Test.init_test_session(build_conn(), %{"user_uuid" => me.uuid})
    %{conn: conn, me: me, vault: vault, note: note}
  end

  defp file(vault, relative_path),
    do: File.read!(Path.join(Storage.vault_path(vault.directory), relative_path))

  # What Leaf sends when the buffer changes.
  defp type(lv, note, markdown) do
    send(
      lv.pid,
      {:leaf_changed, %{editor_id: VaultLive.editor_id(note), markdown: markdown, dirty: true}}
    )

    render(lv)
  end

  describe "rendering" do
    test "the vault list", %{conn: conn} do
      {:ok, _lv, html} = live(conn, Paths.vaults())
      assert html =~ "Research"
      assert html =~ "My vaults"
      assert html =~ "1 note"
    end

    test "the vault, with its tree", %{conn: conn, vault: vault, me: me} do
      # At the root, where the collapsed tree still shows it.
      {:ok, _} = Notes.create_note(vault, %{title: "Inbox"}, me.uuid)
      {:ok, _lv, html} = live(conn, Paths.vault(vault.slug))
      assert html =~ "kb-folder-explorer"
      assert html =~ "data-draggable-file"
      assert html =~ "data-drop-folder"
      assert html =~ "Pick a note from the sidebar."
    end

    test "a note", %{conn: conn, vault: vault, note: note} do
      {:ok, _lv, html} = live(conn, Paths.note(vault.slug, note.uuid))
      assert html =~ VaultLive.editor_id(note)
      assert html =~ "papers/Ideas.md"
    end

    test "the members page", %{conn: conn, vault: vault} do
      {:ok, _lv, html} = live(conn, Paths.members(vault.slug))
      assert html =~ "Add someone"
      assert html =~ "kb-member-search-input"
    end

    test "in Russian", %{conn: conn, vault: vault, note: note} do
      conn = Plug.Test.init_test_session(conn, %{"locale" => "ru"})

      {:ok, _lv, html} = live(conn, Paths.note(vault.slug, note.uuid))
      assert html =~ "Обратные ссылки"
      assert html =~ "Наберите [["
      assert html =~ "Корень хранилища"
    end

    test "the header toolbar: the vault's actions, and Rescan only for a writer", %{vault: vault} do
      assigns = %{
        vault: vault,
        role: "owner",
        can_manage: true,
        can_write: true,
        trash_open: false
      }

      html = render_component(&VaultLive.header_toolbar/1, assigns)
      assert html =~ "Members"
      assert html =~ "Rescan"
      assert html =~ "data-drop-trash"

      html =
        render_component(&VaultLive.header_toolbar/1, %{
          assigns
          | can_write: false,
            can_manage: false
        })

      refute html =~ "Rescan"
      refute html =~ "Members"
    end

    test "front matter holding a list of maps renders, and does not take the page down", %{
      conn: conn,
      vault: vault,
      me: me
    } do
      content = "---\nauthors:\n  - name: Ada\n    year: 1843\ntags: [x]\n---\nbody"
      {:ok, note} = Notes.create_note(vault, %{title: "Props", content: content}, me.uuid)

      {:ok, _lv, html} = live(conn, Paths.note(vault.slug, note.uuid))
      assert html =~ "name: Ada; year: 1843"
    end
  end

  describe "Leaf messages" do
    test "only a successful save advances the editor's saved text", %{
      conn: conn,
      vault: vault,
      note: note
    } do
      {:ok, lv, _} = live(conn, Paths.note(vault.slug, note.uuid))
      id = VaultLive.editor_id(note)
      type(lv, note, "second draft")

      assert_push_event(lv, "leaf-command:" <> ^id, %{
        action: "mark_saved",
        content: "second draft"
      })

      {:ok, _} = Storage.write_note(vault.directory, note.relative_path, "outside edit")
      type(lv, note, "third draft")
      assert file(vault, note.relative_path) == "outside edit"
      refute_push_event(lv, "leaf-command:" <> id, %{action: "mark_saved"})
    end

    test "a late link click cannot navigate away from the new editor", %{
      conn: conn,
      vault: vault,
      note: note,
      me: me
    } do
      {:ok, other} = Notes.create_note(vault, %{title: "Other"}, me.uuid)
      {:ok, lv, _} = live(conn, Paths.note(vault.slug, note.uuid))
      render_patch(lv, Paths.note(vault.slug, other.uuid))
      send(lv.pid, {:leaf_link_clicked, %{editor_id: VaultLive.editor_id(note), target: "Ideas"}})
      assert render(lv) =~ VaultLive.editor_id(other)

      send(
        lv.pid,
        {:leaf_link_clicked, %{editor_id: VaultLive.editor_id(other), target: "Ideas"}}
      )

      assert_patch(lv, Paths.note(vault.slug, note.uuid))
    end
  end

  describe "someone else saving the note on screen" do
    test "reload reads an external edit even before a rescan", %{
      conn: conn,
      vault: vault,
      note: note
    } do
      {:ok, lv, _} = live(conn, Paths.note(vault.slug, note.uuid))
      id = VaultLive.editor_id(note)
      {:ok, _} = Storage.write_note(vault.directory, note.relative_path, "external #draft")
      assert type(lv, note, "mine") =~ "This note changed since you opened it"
      html = render_click(lv, "reload_note")

      assert_push_event(lv, "leaf-command:" <> ^id, %{
        action: "set_content",
        content: "external #draft"
      })

      refute html =~ "This note changed on disk"
      assert Notes.get_note(vault.uuid, note.uuid).tags == ["draft"]
      type(lv, note, "merged")
      assert file(vault, note.relative_path) == "merged"
    end

    test "rescan keeps an unsaved draft until the writer chooses", %{
      conn: conn,
      vault: vault,
      note: note
    } do
      {:ok, lv, _} = live(conn, Paths.note(vault.slug, note.uuid))
      {:ok, _} = Storage.write_note(vault.directory, note.relative_path, "external")
      assert type(lv, note, "mine") =~ "This note changed since you opened it"
      assert render_click(lv, "rescan") =~ "This note changed since you opened it"
      assert file(vault, note.relative_path) == "external"
      refute render_click(lv, "overwrite_note") =~ "Someone else just saved this note"
      assert file(vault, note.relative_path) == "mine"
    end

    test "rescan closes a note that has disappeared from disk", %{
      conn: conn,
      vault: vault,
      note: note
    } do
      {:ok, lv, _} = live(conn, Paths.note(vault.slug, note.uuid))
      File.rm!(Path.join(Storage.vault_path(vault.directory), note.relative_path))
      render_click(lv, "rescan")
      assert_patch(lv, Paths.vault(vault.slug))
      refute render(lv) =~ VaultLive.editor_id(note)
    end

    test "a failed reload leaves the conflict and draft available", %{
      conn: conn,
      vault: vault,
      note: note
    } do
      {:ok, lv, _} = live(conn, Paths.note(vault.slug, note.uuid))
      File.rm!(Path.join(Storage.vault_path(vault.directory), note.relative_path))
      type(lv, note, "recover me")
      assert render_click(lv, "reload_note") =~ "That file no longer exists on disk."
      assert has_element?(lv, "[phx-click=overwrite_note]")
      render_click(lv, "overwrite_note")
      assert file(vault, note.relative_path) == "recover me"
    end

    test "explicit reload takes the peer's content and lets editing resume", %{
      conn: conn,
      vault: vault,
      note: note
    } do
      {:ok, lv, _} = live(conn, Paths.note(vault.slug, note.uuid))
      {:ok, _} = Notes.update_content(vault, note, "their version")
      render(lv)

      render_click(lv, "reload_note")
      type(lv, note, "their version, and mine")

      assert file(vault, note.relative_path) == "their version, and mine"
    end

    test "patching to the open note keeps the buffer's stale guard", %{
      conn: conn,
      vault: vault,
      note: note
    } do
      {:ok, lv, _} = live(conn, Paths.note(vault.slug, note.uuid))
      {:ok, _} = Notes.update_content(vault, note, "their version")
      assert render(lv) =~ "Someone else just saved this note"

      render_patch(lv, Paths.note(vault.slug, note.uuid))
      html = type(lv, note, "first draft, and mine")

      assert file(vault, note.relative_path) == "their version"
      assert html =~ "This note changed since you opened it"
    end

    test "dragging the open note keeps the buffer's stale guard", %{
      conn: conn,
      vault: vault,
      note: note
    } do
      {:ok, lv, _} = live(conn, Paths.note(vault.slug, note.uuid))
      {:ok, _} = Notes.update_content(vault, note, "their version")
      render(lv)

      render_hook(lv, "move_file_to_folder", %{"file_uuid" => note.uuid, "folder_uuid" => ""})
      html = type(lv, note, "first draft, and mine")

      assert file(vault, "Ideas.md") == "their version"
      assert html =~ "This note changed since you opened it"
    end

    test "dragging a folder keeps the open buffer's stale guard", %{
      conn: conn,
      vault: vault,
      note: note
    } do
      {:ok, destination} = Notes.create_folder(vault, "", "archive")
      folder = Notes.get_folder_by_path(vault.uuid, "papers")
      {:ok, lv, _} = live(conn, Paths.note(vault.slug, note.uuid))
      {:ok, _} = Notes.update_content(vault, note, "their version")
      render(lv)

      render_hook(lv, "move_folder_to_folder", %{
        "folder_uuid" => folder.uuid,
        "target_uuid" => destination.uuid
      })

      html = type(lv, note, "first draft, and mine")

      assert file(vault, "archive/papers/Ideas.md") == "their version"
      assert html =~ "This note changed since you opened it"
    end

    test "selecting the note's current folder keeps the buffer's stale guard", %{
      conn: conn,
      vault: vault,
      note: note
    } do
      {:ok, lv, _} = live(conn, Paths.note(vault.slug, note.uuid))
      {:ok, _} = Notes.update_content(vault, note, "their version")
      render(lv)

      lv |> element("#kb-move-form") |> render_change(%{"folder" => "papers"})
      html = type(lv, note, "first draft, and mine")

      assert file(vault, note.relative_path) == "their version"
      assert html =~ "This note changed since you opened it"
    end

    # A rename is a move, and a move is stale-checked: renaming over a save
    # this buffer never saw is refused with the conflict choice, and the
    # peer's bytes stay where they are.
    test "renaming the open note after a peer's save is refused, not taken over", %{
      conn: conn,
      vault: vault,
      note: note
    } do
      {:ok, lv, _} = live(conn, Paths.note(vault.slug, note.uuid))
      {:ok, _} = Notes.update_content(vault, note, "their version")
      render(lv)

      html = lv |> form("#kb-rename-form", %{"title" => "Better ideas"}) |> render_submit()
      assert html =~ "This note changed since you opened it"

      type(lv, note, "first draft, and mine")
      assert file(vault, "papers/Ideas.md") == "their version"

      refute File.exists?(
               Path.join(Storage.vault_path(vault.directory), "papers/Better ideas.md")
             )
    end

    test "raises the banner and keeps the guard: the next keystroke does not overwrite them", %{
      conn: conn,
      vault: vault,
      note: note
    } do
      {:ok, lv, _} = live(conn, Paths.note(vault.slug, note.uuid))

      # A peer's save — from this test process, so not the page's own.
      {:ok, _} = Notes.update_content(vault, note, "their version")
      assert render(lv) =~ "Someone else just saved this note"

      html = type(lv, note, "first draft, and mine")

      assert file(vault, note.relative_path) == "their version"
      assert html =~ "This note changed since you opened it"
    end

    test "a rename elsewhere is followed: the next keystroke saves under the new name", %{
      conn: conn,
      vault: vault,
      note: note
    } do
      {:ok, lv, _} = live(conn, Paths.note(vault.slug, note.uuid))

      {:ok, renamed} = Notes.rename_note(vault, note, "Better ideas")
      render(lv)

      html = type(lv, note, "first draft, edited")

      refute html =~ "This note changed since you opened it"
      assert file(vault, renamed.relative_path) == "first draft, edited"
    end

    test "a folder moved elsewhere is followed too", %{conn: conn, vault: vault, note: note} do
      {:ok, lv, _} = live(conn, Paths.note(vault.slug, note.uuid))

      folder = Notes.get_folder_by_path(vault.uuid, "papers")
      {:ok, _} = Notes.relocate_folder(vault, folder, "archive")
      render(lv)

      type(lv, note, "moved and edited")
      assert file(vault, "archive/Ideas.md") == "moved and edited"
    end

    # An edit and a move. The old path is then taken by another note. "Keep
    # mine" forces the write, so it has to land on the moved note — writing
    # the path the page opened overwrites the newcomer, and the index follows
    # the path.
    test "keep mine after a move and an edit does not write the old path", %{
      conn: conn,
      me: me,
      vault: vault,
      note: note
    } do
      {:ok, lv, _} = live(conn, Paths.note(vault.slug, note.uuid))
      {:ok, edited} = Notes.update_content(vault, note, "theirs")
      render(lv)
      {:ok, _} = Notes.move_note(vault, edited, "")
      render(lv)

      {:ok, occupant} =
        Notes.create_note(
          vault,
          %{title: "Ideas", folder_path: "papers", content: "occupant"},
          me.uuid
        )

      render(lv)
      assert type(lv, note, "mine") =~ "This note changed since you opened it"
      assert file(vault, "Ideas.md") == "theirs"
      assert file(vault, "papers/Ideas.md") == "occupant"

      lv |> element("button", "Keep mine, overwrite") |> render_click()

      assert file(vault, "Ideas.md") == "mine"
      assert file(vault, "papers/Ideas.md") == "occupant"
      assert Notes.get_note(vault.uuid, note.uuid).folder_path == ""
      assert Notes.get_note(vault.uuid, occupant.uuid).content == "occupant"
    end

    test "deleting after a move does not trash the note now at the old path", %{
      conn: conn,
      me: me,
      vault: vault,
      note: note
    } do
      {:ok, lv, _} = live(conn, Paths.note(vault.slug, note.uuid))
      {:ok, edited} = Notes.update_content(vault, note, "theirs")
      render(lv)
      {:ok, _} = Notes.move_note(vault, edited, "")
      render(lv)

      {:ok, occupant} =
        Notes.create_note(
          vault,
          %{title: "Ideas", folder_path: "papers", content: "occupant"},
          me.uuid
        )

      render(lv)
      lv |> element("button[aria-label='Move to trash']") |> render_click()

      refute Notes.get_note(vault.uuid, note.uuid)
      assert file(vault, "papers/Ideas.md") == "occupant"
      assert Notes.get_note(vault.uuid, occupant.uuid).content == "occupant"
      refute File.exists?(Path.join(Storage.vault_path(vault.directory), "Ideas.md"))
    end
  end

  describe "access changes while the page is open" do
    setup %{vault: vault} do
      editor = user_fixture()
      {:ok, member} = Vaults.put_member(vault, editor.uuid, "editor")
      conn = Plug.Test.init_test_session(build_conn(), %{"user_uuid" => editor.uuid})
      %{editor: editor, member: member, conn: conn}
    end

    test "a demoted editor's autosave and delete are refused", %{
      conn: conn,
      editor: editor,
      vault: vault,
      note: note
    } do
      {:ok, lv, _} = live(conn, Paths.note(vault.slug, note.uuid))
      {:ok, _} = Vaults.put_member(vault, editor.uuid, "viewer")

      type(lv, note, "no longer permitted")
      assert file(vault, note.relative_path) == "first draft"

      render_click(lv, "delete_note")
      assert Notes.get_note(vault.uuid, note.uuid)
      assert file(vault, note.relative_path) == "first draft"
    end

    test "a removed member cannot search for new content", %{
      conn: conn,
      member: member,
      vault: vault,
      note: note
    } do
      {:ok, lv, _} = live(conn, Paths.note(vault.slug, note.uuid))
      {:ok, _} = Vaults.remove_member(member)

      assert {:error, {:live_redirect, %{to: to}}} =
               render_click(lv, "search", %{"query" => "draft"})

      assert to == Paths.vaults()
    end

    test "a removed member's PubSub refresh cannot deliver new content", %{
      conn: conn,
      member: member,
      vault: vault,
      note: note
    } do
      {:ok, lv, _} = live(conn, Paths.note(vault.slug, note.uuid))
      {:ok, _} = Vaults.remove_member(member)
      {:ok, _} = Notes.update_content(vault, note, "new private content")

      assert_redirect(lv, Paths.vaults())
    end
  end

  describe "moving and creating" do
    test "a hand-sent move to a folder that is not in the index is refused", %{
      conn: conn,
      vault: vault,
      note: note
    } do
      {:ok, lv, _} = live(conn, Paths.note(vault.slug, note.uuid))

      lv |> element("#kb-move-form") |> render_change(%{"folder" => "made:up#folder"})

      refute File.exists?(Path.join(Storage.vault_path(vault.directory), "made:up#folder"))
      assert Notes.get_note(vault.uuid, note.uuid).folder_path == "papers"
    end

    test "the select moves a note to an indexed folder", %{conn: conn, vault: vault, note: note} do
      {:ok, lv, _} = live(conn, Paths.note(vault.slug, note.uuid))

      lv |> element("#kb-move-form") |> render_change(%{"folder" => "root"})
      assert Notes.get_note(vault.uuid, note.uuid).relative_path == "Ideas.md"
    end

    test "an unresolved path-qualified link creates the note in that folder", %{
      conn: conn,
      vault: vault
    } do
      {:ok, lv, _} = live(conn, Paths.new_note(vault.slug, "drafts/Later"))

      lv |> form("#kb-new-note-form", %{"title" => "drafts/Later"}) |> render_submit()

      assert %{title: "Later", folder_path: "drafts"} =
               Notes.get_note_by_path(vault.uuid, "drafts/Later.md")
    end
  end

  # Core's `MediaDragDrop` pushes these for selection and picker features this
  # module does not have. Unmatched, each would be a FunctionClauseError that
  # takes the page down with the editor in it.
  describe "core's drag hook vocabulary" do
    test "selection and picker events are dropped, not crashed on", %{
      conn: conn,
      vault: vault,
      note: note
    } do
      {:ok, lv, _} = live(conn, Paths.note(vault.slug, note.uuid))

      for {event, params} <- [
            {"move_selected_to_folder", %{"folder-uuid" => ""}},
            {"delete_selected", %{}},
            {"long_press_select", %{"type" => "file", "uuid" => note.uuid}},
            {"box_select", %{"files" => [note.uuid], "folders" => [], "additive" => false}},
            {"move_picked_to_folder", %{"folder-uuid" => ""}},
            {"pick_quick_confirm", %{"file-uuid" => note.uuid}}
          ] do
        render_hook(lv, event, params)
      end

      assert render(lv) =~ "Ideas"
      assert Notes.get_note(vault.uuid, note.uuid).relative_path == "papers/Ideas.md"
    end
  end

  describe "place_new_note/2" do
    test "a bare title stays in the selected folder" do
      assert VaultLive.place_new_note("Ideas", "papers") == {:ok, "papers", "Ideas"}
    end

    test "a path names its folder from the vault root, every segment checked" do
      assert VaultLive.place_new_note("a/b/Note", "papers") == {:ok, "a/b", "Note"}
      assert {:error, {:forbidden_characters, [":"]}} = VaultLive.place_new_note("a:b/Note", "")
      assert {:error, :blank} = VaultLive.place_new_note("a//Note", "")
    end
  end
end
