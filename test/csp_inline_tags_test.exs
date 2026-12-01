defmodule PhoenixKitKnowledgeBase.CSPInlineTagsTest do
  @moduledoc """
  The pages of this module work under a host Content-Security-Policy that allows inline code
  by nonce only (`script-src 'self' 'nonce-…'`): an inline `<style>` / `<script>` carries the
  page's nonce (`PhoenixKitKnowledgeBase.Web.CSP.nonce/1`), the Leaf editor, which renders
  its own, is given both nonces, and there is no inline event handler at all (no nonce can
  cover an attribute; a `phx-` binding does that work).

  Source checks only; what the rendered pages carry is
  `PhoenixKitKnowledgeBase.Integration.CSPNonceTest`.

  Modelled on core's `test/phoenix_kit_web/csp_inline_tags_test.exs`.
  """
  use ExUnit.Case, async: true

  alias PhoenixKitKnowledgeBase.Web.CSP

  @doc_heredoc ~r/@(?:moduledoc|doc|typedoc|shortdoc)\s+(?:~[sS])?"""\n.*?\n\s*"""/s

  # The opening tag of a component that may render Leaf, up to its own `>`: a value in `{…}`
  # (braces nested) or in quotes may hold a `>`, and a render with an inner block must not
  # borrow the attributes of what is inside it.
  @component_tag ~r/<(?:\.live_component|(?:Leaf)?\.leaf_editor)(?![\w.])(?:(\{(?:[^{}]++|(?1))*+\})|"[^"]*+"|[^>{}"])*+>/

  # What marks a Leaf render, counted on its own so that a tag the pattern above cannot
  # read (a brace inside a string, say) fails the test instead of being skipped.
  @leaf_mention ~r/\smodule=\{Leaf\}|<(?:Leaf)?\.leaf_editor(?![\w.])/

  @tag_opening ~r/<(script|style)\b[^>]*>/s

  # Exempt: a colocated hook (`<script :type={Phoenix.LiveView.ColocatedHook}>`) is taken out
  # of the template by the compiler and is never rendered as an inline tag.
  test "no inline <script> or <style> in lib/ is written without a nonce" do
    offenders =
      for path <- Path.wildcard("lib/**/*.{ex,heex}"),
          {opening, kind, number} <- tag_openings(path),
          not covered_tag?(opening, kind),
          do: "#{path}:#{number}"

    assert offenders == [],
           "inline tags without a nonce (feature-detect `PhoenixKitWeb.CSP.nonce/1`, " <>
             "see AGENTS.md, \"Content-Security-Policy\"):\n" <> Enum.join(offenders, "\n")
  end

  defp covered_tag?(opening, kind) do
    (kind == "script" and opening =~ ~r/\s(?:src\s*=|:type=\{Phoenix\.LiveView\.ColocatedHook\})/) or
      opening =~ ~r/\snonce=\{(?:PhoenixKitKnowledgeBase\.Web\.)?CSP\.nonce\(:#{kind}\)\}/
  end

  test "an inline tag needs its own kind of nonce on the nonce attribute" do
    assert covered_tag?("<style nonce={CSP.nonce(:style)}>", "style")
    refute covered_tag?("<style nonce={CSP.nonce(:script)}>", "style")
    refute covered_tag?("<script data-nonce={CSP.nonce(:script)}>", "script")
    refute covered_tag?("<script data-src='editor'>", "script")
    assert covered_tag?("<script src='/editor.js'>", "script")
  end

  # Leaf renders an inline `<style>` and `<script>` of its own, which the check above cannot
  # see (they are in the dependency): each render of it hands over both nonces.
  test "every Leaf editor rendered in lib/ is given both nonces" do
    sources =
      for path <- Path.wildcard("lib/**/*.{ex,heex}"),
          source = path |> File.read!() |> markup_source(),
          source =~ @leaf_mention,
          do: {path, source}

    paths = Enum.map(sources, &elem(&1, 0))

    assert "lib/phoenix_kit_knowledge_base/web/vault_live.ex" in paths
    assert "lib/phoenix_kit_knowledge_base/web/notes_panel.ex" in paths

    for {path, source} <- sources do
      renders = leaf_renders(source)

      assert length(renders) == length(Regex.scan(@leaf_mention, source)),
             "#{path}: a Leaf render the pattern cannot read"

      assert Enum.all?(renders, &both_nonces?/1),
             "#{path}: Leaf without `script_nonce` and `style_nonce`"
    end
  end

  test "the Leaf pattern matches what it is meant to" do
    assert [_] = leaf_renders(~s(<.live_component\n  id="a"\n  module={Leaf}\n/>))
    assert [_] = leaf_renders(~s(<.leaf_editor id="a" />))
    assert [_] = leaf_renders(~s(<Leaf.leaf_editor id="a" />))
    assert [] = leaf_renders(~s(<.live_component module={Other} id="a" />))
    assert [] = leaf_renders(~s(<.live_component module={Other} />\n<p module={Leaf} />))

    # A `>` inside a value does not end the tag.
    assert [tag] =
             leaf_renders(~s|<.live_component a={fn x -> %{y: x} end} b=">" module={Leaf} />|)

    assert String.ends_with?(tag, "module={Leaf} />")
  end

  # A render with an inner block ends at its own `>`, whatever the elements inside carry.
  test "only the render's own attributes count" do
    nonces =
      "script_nonce={PhoenixKitKnowledgeBase.Web.CSP.nonce(:script)} " <>
        "style_nonce={PhoenixKitKnowledgeBase.Web.CSP.nonce(:style)}"

    block = "<.live_component module={Leaf}>\n  <x #{nonces} />\n</.live_component>"

    assert [tag] = leaf_renders(block)
    refute both_nonces?(tag)
    assert [tag] = leaf_renders("<.live_component module={Leaf} #{nonces}>x</.live_component>")
    assert both_nonces?(tag)
  end

  # `nonce={…}` is HEEx. In a plain string it is rendered as written, a literal attribute
  # the browser cannot match.
  test "a `nonce={…}` attribute in an .ex file sits inside a ~H template" do
    offenders =
      for path <- Path.wildcard("lib/**/*.ex"),
          lines = path |> File.read!() |> code_lines(),
          {line, number} <- lines,
          line =~ "nonce={PhoenixKitKnowledgeBase.Web.CSP",
          not in_heex?(lines, number),
          do: "#{path}:#{number}"

    assert offenders == [], Enum.join(offenders, "\n")
  end

  # The nearest heredoc opener above the line is a `~H`.
  defp in_heex?(lines, number) do
    lines
    |> Enum.take(number - 1)
    |> Enum.reverse()
    |> Enum.find(fn {line, _} -> line =~ ~s(""") end)
    |> case do
      {opener, _} -> opener =~ ~s(~H""")
      nil -> false
    end
  end

  # Only the helper names core's module: it is newer than the core floor, and a direct call
  # anywhere else would not compile against the floor.
  test "PhoenixKitWeb.CSP is called through the feature-detecting helper only" do
    offenders =
      for path <- Path.wildcard("lib/**/*.{ex,heex}"),
          path != "lib/phoenix_kit_knowledge_base/web/csp.ex",
          {line, number} <- path |> File.read!() |> code_lines(),
          not (line =~ ~r/^\s*#/),
          line =~ ~r/PhoenixKitWeb\.CSP\.[a-z_]+\(/ or
            line =~ ~r/on_mount\(?\s*PhoenixKitWeb\.CSP\b/,
          do: "#{path}:#{number}"

    assert offenders == [], Enum.join(offenders, "\n")
  end

  # The core floor has no `PhoenixKitWeb.CSP`: no nonce, no crash. A core that has it
  # answers the nonce of the current page, and none outside one.
  test "Web.CSP.nonce/1 answers nil when no page nonce is set, on either core" do
    assert CSP.nonce(:style) == nil
    assert CSP.nonce(:script) == nil
  end

  # `onclick="…"`, `onclick='…'`, `onclick={…}`, and the same with spaces around `=` for the
  # events a browser knows (a bare `on\w+ =` would also match Elixir like `only = "x"`).
  @events ~w(click dblclick change input submit reset invalid select focus blur focusin focusout
             keydown keyup keypress load error scroll wheel resize toggle contextmenu copy cut
             paste drop) ++
            ~w(mousedown mouseup mouseover mouseout mousemove mouseenter mouseleave) ++
            ~w(touchstart touchend touchmove pointerdown pointerup pointermove) ++
            ~w(dragstart dragend dragover dragenter dragleave animationend transitionend)
  @handler Regex.compile!(
             "\\son(?!ly=)[a-z]+=[\"'{]|\\son(?:#{Enum.join(@events, "|")})\\s*=\\s*[\"'{]"
           )
  @js_url ~r/\b(?:href|src|action|formaction)\s*=\s*["'{]\s*["']?\s*javascript:/i

  test "no markup in lib/ carries an inline event handler" do
    offenders =
      for path <- Path.wildcard("lib/**/*.{ex,heex}"),
          {line, number} <- path |> File.read!() |> code_lines(),
          not (line =~ ~r/^\s*(#|iex>|\.\.\.>)/),
          line =~ @handler or line =~ @js_url,
          do: "#{path}:#{number}"

    assert offenders == [],
           "inline handlers (no nonce covers them; use a `phx-` binding):\n" <>
             Enum.join(offenders, "\n")
  end

  test "the handler pattern matches what it is meant to" do
    assert ~s[<ul onclick="x()">] =~ @handler
    assert ~s(<div onclick={@x}>) =~ @handler
    assert ~s(<img onerror = 'x'>) =~ @handler
    assert ~s[<a href="javascript:void(0)">] =~ @js_url
    refute ~s(<button phx-click="go">) =~ @handler
    refute ~s(<.table only={@only}>) =~ @handler
    refute ~s(only = "x") =~ @handler
  end

  # The module has no bundle, so there is no JavaScript to scan for tags it builds. Should
  # one appear, it needs those checks.
  test "the module ships no JavaScript" do
    assert Path.wildcard("{lib,priv}/**/*.{js,ts}") == []
  end

  defp leaf_renders(source) do
    for [tag | _] <- Regex.scan(@component_tag, source),
        tag =~ "leaf_editor" or tag =~ ~r/\smodule=\{Leaf\}/,
        do: tag
  end

  defp both_nonces?(tag) do
    tag =~ ~r/\sscript_nonce=\{[^\n]*CSP\.nonce\(:script\)/ and
      tag =~ ~r/\sstyle_nonce=\{[^\n]*CSP\.nonce\(:style\)/
  end

  # Every opening `<script …>` / `<style …>` of the file with the line it starts on.
  defp tag_openings(path) do
    source = path |> File.read!() |> markup_source()

    for [{start, length}, {kind_start, kind_length}] <-
          Regex.scan(@tag_opening, source, return: :index) do
      line = source |> binary_part(0, start) |> String.split("\n") |> length()
      {binary_part(source, start, length), binary_part(source, kind_start, kind_length), line}
    end
  end

  # The source with what is not markup blanked, line numbers kept: documentation, HEEx
  # comments and Elixir comment lines (a tag there is prose).
  defp markup_source(source) do
    blank = fn text -> String.replace(text, ~r/[^\n]/, "") end

    source
    |> then(&Regex.replace(@doc_heredoc, &1, blank))
    |> then(&Regex.replace(~r/<%!--.*?--%>/s, &1, blank))
    |> then(&Regex.replace(~r/^[ \t]*#[^\n]*$/m, &1, ""))
  end

  defp code_lines(source) do
    @doc_heredoc
    |> Regex.replace(source, fn doc -> String.replace(doc, ~r/[^\n]/, "") end)
    |> String.split("\n")
    |> Enum.with_index(1)
  end
end
