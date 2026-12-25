defmodule PaperForge.Layout.Block do
  @moduledoc """
  Common block representation used by the unified layout engine.
  """

  defstruct [
    :id,
    :type,
    :content,
    options: [],
    children: []
  ]

  @type t :: %__MODULE__{
          id: binary(),
          type: atom(),
          content: term(),
          options: keyword(),
          children: [t()]
        }

  @spec new(atom(), term(), keyword()) :: t()
  def new(type, content, options \\ []) do
    id_res = Keyword.fetch(options, :id)
    children_res = Keyword.fetch(options, :children)
    {children, clean_options} = strip_structural_options(options, id_res, children_res)

    id =
      case id_res do
        {:ok, explicit_id} -> explicit_id
        :error -> stable_id(type, content, clean_options, children)
      end

    %__MODULE__{
      id: id,
      type: type,
      content: content,
      options: clean_options,
      children: children
    }
  end

  defp strip_structural_options(options, :error, :error), do: {[], options}
  defp strip_structural_options(options, {:ok, _}, :error), do: {[], Keyword.delete(options, :id)}

  defp strip_structural_options(options, :error, {:ok, children}),
    do: {children, Keyword.delete(options, :children)}

  defp strip_structural_options(options, {:ok, _}, {:ok, children}),
    do: {children, Keyword.drop(options, [:id, :children])}

  defp stable_id(:heading, content, clean_options, children) do
    base = {:heading, content, clean_options}

    identity =
      case children do
        [] -> base
        _ -> {base, Enum.map(children, & &1.id)}
      end

    data = :erlang.term_to_binary(identity)

    hash =
      :crypto.hash(:sha256, data)
      |> Base.encode16(case: :lower)
      |> binary_part(0, 12)

    "heading-#{hash}"
  end

  defp stable_id(type, content, clean_options, []) do
    hash_identity(type, {type, content, clean_options})
  end

  defp stable_id(type, content, clean_options, children) do
    child_ids = Enum.map(children, & &1.id)
    hash_identity(type, {{type, content, clean_options}, child_ids})
  end

  defp hash_identity(type, identity) do
    h1 = :erlang.phash2(identity, 4_294_967_295)
    h2 = :erlang.phash2({:pf_block_v2, identity}, 4_294_967_295)
    hash = Base.encode16(<<h1::32, h2::32>>, case: :lower)
    "#{type}-#{hash}"
  end
end
