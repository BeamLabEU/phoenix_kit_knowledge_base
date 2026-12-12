defmodule PhoenixKitKnowledgeBase.GettextCatalogueTest do
  @moduledoc """
  The module ships translated: Russian and Estonian, for its own strings (the
  `default` domain). A message added without its translations would show
  English in the middle of a Russian page — this fails first.

  The Leaf editor's strings are Leaf's to translate, so there is no `leaf`
  domain here, and a copy of Leaf's catalogue must not come back.
  """
  use ExUnit.Case, async: true

  @locales ~w(ru et)
  @domains ~w(default)

  defp entries(path) do
    path
    |> File.read!()
    |> String.split(~r/\n\n+/)
    |> Enum.flat_map(fn block ->
      case Regex.run(~r/^msgid "((?:[^"\\]|\\.)*)"$/m, block) do
        [_, ""] -> []
        [_, id] -> [{id, Regex.scan(~r/^msgstr(?:\[\d+\])? "((?:[^"\\]|\\.)*)"$/m, block)}]
        nil -> []
      end
    end)
  end

  for domain <- @domains do
    test "the #{domain} template has messages" do
      assert entries("priv/gettext/#{unquote(domain)}.pot") != []
    end

    for locale <- @locales do
      test "#{locale}/#{domain}.po translates every message of #{domain}.pot" do
        template = "priv/gettext/#{unquote(domain)}.pot" |> entries() |> Enum.map(&elem(&1, 0))
        translated = entries("priv/gettext/#{unquote(locale)}/LC_MESSAGES/#{unquote(domain)}.po")

        assert Enum.sort(Enum.map(translated, &elem(&1, 0))) == Enum.sort(template),
               "#{unquote(locale)}/#{unquote(domain)}.po is out of step with the template — run mix gettext.merge priv/gettext"

        empty =
          for {id, strs} <- translated, Enum.any?(strs, fn [_, str] -> str == "" end), do: id

        assert empty == [], "untranslated in #{unquote(locale)}: #{inspect(empty)}"
      end
    end
  end

  test "the module carries no copy of Leaf's catalogue" do
    assert Path.wildcard("priv/gettext/**/leaf.po*") == []
  end
end
