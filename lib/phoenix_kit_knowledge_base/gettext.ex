defmodule PhoenixKitKnowledgeBase.Gettext do
  @moduledoc """
  Gettext backend for the knowledge base's own translations.

  The host sets the locale per request; this module only owns the catalogue
  under `priv/gettext/`: the `default` domain, this module's own strings (the
  admin pages, the notes panel, the sidebar tab).

  The Leaf editor's strings are not here. They are Leaf's to translate
  (https://github.com/alexdont/leaf/issues/42), and Leaf is given no backend
  of ours: handing it this one would translate only the few strings the two
  catalogues happen to share.

  Shipped: Russian (`ru`) and Estonian (`et`); English is the source.
  """
  use Gettext.Backend, otp_app: :phoenix_kit_knowledge_base

  # The plural-form code `use Gettext.Backend` generates hands Expo's opaque
  # `PluralForms` to `Gettext.Plural.plural/2`, which dialyzer flags. It is the
  # library's code and the library's types; this module has nothing else in it.
  @dialyzer :no_opaque
end
