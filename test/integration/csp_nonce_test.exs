defmodule PhoenixKitKnowledgeBase.Integration.CSPNonceTest do
  @moduledoc """
  The note editors on a host with a nonce Content-Security-Policy: the inline
  `<style>` and `<script>` Leaf renders carry the page's nonces. Two different
  nonces, so each is seen to reach its own tag.

  The vault page renders Leaf on the first (dead) render of a note, where the
  nonces come from the host's plug, and again once connected, where they come
  from the live session. The notes panel opens a note only on an event, so its
  Leaf arrives by patch, in the host's LiveView.
  """
  use PhoenixKitKnowledgeBase.DataCase

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKitKnowledgeBase.{Notes, Paths, Places, Vaults}
  alias PhoenixKitKnowledgeBase.Test.HostLive

  @endpoint PhoenixKitKnowledgeBase.Test.Endpoint
  @path ["CRM", "Clients", "Acme"]

  # `PhoenixKitWeb.CSP` is newer than the module's core floor, and Leaf's
  # `style_nonce` newer than its Leaf floor: the tests are skipped, visibly,
  # where either is missing.
  @compile {:no_warn_undefined, PhoenixKitWeb.CSP}
  @core_csp? Code.ensure_loaded?(PhoenixKitWeb.CSP)
  @leaf_style_nonce? :style_nonce in Enum.map(
                       Leaf.__components__().leaf_editor.attrs,
                       & &1.name
                     )
  @missing Enum.filter(
             [
               !@core_csp? && "the installed core has no PhoenixKitWeb.CSP",
               !@leaf_style_nonce? && "the installed Leaf has no style_nonce"
             ],
             & &1
           )

  setup do
    previous = Application.fetch_env(:phoenix_kit, :csp_nonce_assign_key)

    Application.put_env(:phoenix_kit, :csp_nonce_assign_key, %{
      script: :script_nonce,
      style: :style_nonce
    })

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:phoenix_kit, :csp_nonce_assign_key, value)
        :error -> Application.delete_env(:phoenix_kit, :csp_nonce_assign_key)
      end
    end)

    me = user_fixture()
    {:ok, vault} = Vaults.create(%{"name" => "Research"}, Scope.for_user(me), :user)
    {:ok, first} = Notes.create_note(vault, %{title: "First", content: "one"}, me.uuid)
    {:ok, second} = Notes.create_note(vault, %{title: "Second", content: "two"}, me.uuid)

    %{me: me, vault: vault, first: first, second: second}
  end

  # What the host's own plug does.
  defp conn_with_nonces(me) do
    build_conn()
    |> Plug.Test.init_test_session(%{"user_uuid" => me.uuid})
    |> Plug.Conn.assign(:script_nonce, "script-n0nce")
    |> Plug.Conn.assign(:style_nonce, "style-n0nce")
  end

  defp leaf(html),
    do: html |> LazyHTML.from_fragment() |> LazyHTML.query("[phx-hook='Leaf']")

  # The nonces of Leaf's own inline tags, one tag of each.
  defp leaf_nonces(html) do
    for tag <- ["style", "script"], into: %{} do
      tags = html |> leaf() |> LazyHTML.query(tag)
      assert Enum.count(tags) == 1
      {tag, LazyHTML.attribute(tags, "nonce")}
    end
  end

  defp leaf_id(html), do: html |> leaf() |> LazyHTML.attribute("id") |> hd()

  defp open_panel_note(session, me) do
    {:ok, place} = Places.parse(@path, :shared)
    {:ok, vault} = Places.ensure(place, me)

    {:ok, note} =
      Notes.create_note(vault, %{title: "Call", folder_path: place.folder}, me.uuid)

    session =
      Map.merge(session, %{"user_uuid" => me.uuid, "opts" => [path: @path, poll: 0]})

    {:ok, lv, html} = live_isolated(build_conn(), HostLive, session: session)
    assert Enum.empty?(leaf(html))

    lv |> with_target("#panel") |> render_click("open_note", %{"uuid" => note.uuid})
    render(lv)
  end

  describe "with the host's nonces" do
    if @missing != [] do
      @describetag skip: Enum.join(@missing, "; ")
    end

    @nonces %{"style" => ["style-n0nce"], "script" => ["script-n0nce"]}

    test "the first render of a note carries them", %{me: me, vault: vault, first: first} do
      # The router's plug reads the request's nonces, as core's does.
      conn = get(conn_with_nonces(me), Paths.note(vault.slug, first.uuid))
      html = html_response(conn, 200)

      assert leaf_nonces(html) == @nonces
    end

    test "the connected page and a Leaf mounted later carry them",
         %{me: me, vault: vault, first: first, second: second} do
      # The connected view is its own process: it has the nonces only from the
      # live session, restored by its `on_mount`.
      {:ok, lv, _html} = live(conn_with_nonces(me), Paths.note(vault.slug, first.uuid))
      html = render(lv)

      assert leaf_nonces(html) == @nonces
      # Leaf's `style="…"` attributes, which such a policy blocks, moved aside.
      assert html |> leaf() |> LazyHTML.attribute("data-leaf-style") != []
      assert html |> leaf() |> LazyHTML.attribute("style") == []

      later = render_patch(lv, Paths.note(vault.slug, second.uuid))

      refute leaf_id(later) == leaf_id(html)
      assert leaf_nonces(later) == @nonces
    end

    test "the notes panel's editor carries them in a host's page", %{me: me} do
      session = PhoenixKitWeb.CSP.live_session(conn_with_nonces(me))
      html = open_panel_note(session, me)

      assert leaf_nonces(html) == @nonces
    end
  end

  describe "without a nonce" do
    setup do
      Application.delete_env(:phoenix_kit, :csp_nonce_assign_key)
    end

    @empty %{"style" => [""], "script" => [""]}

    test "the vault page renders as before", %{me: me, vault: vault, first: first} do
      conn = Plug.Test.init_test_session(build_conn(), %{"user_uuid" => me.uuid})
      {:ok, lv, _html} = live(conn, Paths.note(vault.slug, first.uuid))
      html = render(lv)

      assert leaf_nonces(html) == @empty
      assert html |> leaf() |> LazyHTML.attribute("data-leaf-style") == []
      assert html |> leaf() |> LazyHTML.attribute("style") != []
    end

    test "the notes panel renders as before", %{me: me} do
      assert leaf_nonces(open_panel_note(%{}, me)) == @empty
    end
  end
end
