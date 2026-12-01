defmodule PhoenixKitKnowledgeBase.Web.CSP do
  @moduledoc """
  The module's one door to core's Content-Security-Policy support
  (`PhoenixKitWeb.CSP`).

  A host may run a policy that allows inline code by nonce only
  (`script-src 'self' 'nonce-…'`, and the same for `style-src`). The policy is
  the host's; the module only has to work under it. Two rules do that:

  1. **An inline `<style>` or `<script>` carries the page's nonce.** The module
     writes none of its own; the Leaf editor of a note (`Web.VaultLive` and
     `Web.NotesPanel`) renders one of each and takes the nonces as attributes
     of the live component:

         <.live_component
           module={Leaf}
           script_nonce={PhoenixKitKnowledgeBase.Web.CSP.nonce(:script) || ""}
           style_nonce={PhoenixKitKnowledgeBase.Web.CSP.nonce(:style)}
         />

     `script_nonce` is a string to Leaf, `""` for none; `style_nonce` is `nil`
     for none. Leaf before 0.13.5 has no `style_nonce`: through
     `<.live_component module={Leaf}>` it ignores it, without a warning, and
     puts `script_nonce` on the `<style>` too. **Only through that form**: the
     function component `<Leaf.leaf_editor style_nonce={…}>` declares its
     attributes and warns on Leaf before 0.13.5, which fails
     `--warnings-as-errors`.

  2. **No inline event handlers** (`onclick="…"`, `onerror="…"`): no nonce can
     cover an attribute. Use a `phx-` binding or `Phoenix.LiveView.JS`.

  ## The live session

  The nonces are in the process that renders. The admin pages are routed by
  core into its admin live session, which restores them after the socket
  connects. `Web.NotesPanel` runs in the host's LiveView: a host that places it
  outside core's live sessions restores them itself, with core's two halves
  (core 3.10 and later), or they are `nil` once connected:

      live_session :mine,
        session: {PhoenixKitWeb.CSP, :live_session, []},
        on_mount: [PhoenixKitWeb.CSP]

  ## Why a wrapper and not a direct call

  `PhoenixKitWeb.CSP` (core 3.10) is newer than this module's core floor. A
  direct call would not compile against the floor, and raising the floor for it
  would lock out every host on an older core. So the call is
  **feature-detected**: without the function `nonce/1` answers `nil`. It goes
  through `apply/3`, which both the compiler (`--warnings-as-errors`) and
  dialyzer accept on either core. Once the floor in `mix.exs` reaches a core
  that has it, this file can be deleted and its callers can name core directly.

  `test/csp_inline_tags_test.exs` fails on an inline tag without the nonce, on
  a Leaf render without both attributes, and on any inline handler.
  """

  @core PhoenixKitWeb.CSP

  @type kind :: :script | :style

  @doc """
  The page's nonce for `kind`, or `nil`: the host set none, or the installed
  core has no nonce support.
  """
  @spec nonce(kind) :: String.t() | nil
  def nonce(kind) when kind in [:script, :style] do
    case core(:nonce, [kind], nil) do
      value when is_binary(value) and value != "" -> value
      _ -> nil
    end
  end

  # The one call into core. `apply/3`, because the core floor has no such
  # module: a direct call would fail the compiler and dialyzer there.
  defp core(function, args, default) do
    if Code.ensure_loaded?(@core) and function_exported?(@core, function, length(args)) do
      apply(@core, function, args)
    else
      default
    end
  end
end
