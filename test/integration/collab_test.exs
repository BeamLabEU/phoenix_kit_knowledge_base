defmodule PhoenixKitKnowledgeBase.Integration.CollabTest do
  use PhoenixKitKnowledgeBase.DataCase

  alias Leaf.Collab.Room
  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKitKnowledgeBase.{Collab, Events, Notes, Rescan, Storage, Vaults}

  setup do
    Enum.each(Collab.children(), &start_supervised!/1)
    me = user_fixture()
    {:ok, vault} = Vaults.create(%{"name" => "Shared"}, Scope.for_user(me), :user)
    {:ok, note} = Notes.create_note(vault, %{title: "Draft", content: "original"}, me.uuid)
    %{vault: vault, note: note}
  end

  @tag capture_log: true
  test "a room cannot overwrite a change already picked up by a rescan", %{
    vault: vault,
    note: note
  } do
    {:ok, room} = Collab.room_for(note)
    Room.join(room, "writer", self())
    %{topic: topic, pubsub: pubsub} = Room.info(room)
    Phoenix.PubSub.subscribe(pubsub, topic)
    Events.subscribe(vault.uuid)

    {:ok, _} = Storage.write_note(vault.directory, note.relative_path, "changed elsewhere")
    assert {:ok, %{updated: 1}} = Rescan.run(vault)
    Room.adopt(room, "writer", "local draft")
    assert {:error, :conflict} = Room.flush_now(room)
    assert_receive {:kb_note_conflict, %{note_uuid: uuid}}
    assert uuid == note.uuid
    assert_receive {:leaf_conflict, %{document_id: ^uuid}}
    Collab.close_room(uuid)

    assert {:ok, %{content: "changed elsewhere"}} =
             Storage.stat_note(vault.directory, note.relative_path)
  end

  test "a room follows a rename and can flush repeatedly after opening an external edit", %{
    vault: vault,
    note: note
  } do
    {:ok, _} = Storage.write_note(vault.directory, note.relative_path, "outside edit")
    {:ok, room} = Collab.room_for(note)
    assert Room.snapshot(room).document == "outside edit"
    Room.join(room, "writer", self())
    Room.adopt(room, "writer", "first")
    assert :ok = Room.flush_now(room)
    {:ok, renamed} = Notes.rename_note(vault, Notes.get_note(vault.uuid, note.uuid), "Moved")
    Room.adopt(room, "writer", "second")
    assert :ok = Room.flush_now(room)
    assert Notes.get_note(vault.uuid, note.uuid).content == "second"
    assert {:ok, %{content: "second"}} = Storage.stat_note(vault.directory, renamed.relative_path)
    assert {:error, :enoent} = Storage.stat_note(vault.directory, note.relative_path)
  end
end
