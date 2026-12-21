defmodule Quintal.Collections do
  @moduledoc """
  Coleções atuais e legadas do quintal.

  Records `place.quintal.*` continuam legíveis após a mudança de
  autoridade para `br.blog.quintal.*`. Novas escritas usam sempre a
  coleção atual; a legada existe para backfill, ingestão e operações
  sobre AT URIs já existentes.
  """

  @definitions %{
    prosa: {"br.blog.quintal.feed.prosa", "place.quintal.feed.prosa"},
    follow: {"br.blog.quintal.graph.follow", "place.quintal.graph.follow"},
    recado: {"br.blog.quintal.canto.recado", "place.quintal.canto.recado"},
    depoimento: {"br.blog.quintal.canto.depoimento", "place.quintal.canto.depoimento"},
    blogroll: {"br.blog.quintal.canto.blogroll", "place.quintal.canto.blogroll"},
    canto_config: {"br.blog.quintal.canto.config", "place.quintal.canto.config"}
  }

  @by_collection for {kind, {current, legacy}} <- @definitions,
                     collection <- [current, legacy],
                     into: %{},
                     do: {collection, kind}

  @type kind :: :prosa | :follow | :recado | :depoimento | :blogroll | :canto_config

  @spec current(kind()) :: String.t()
  def current(kind), do: @definitions |> Map.fetch!(kind) |> elem(0)

  @spec legacy(kind()) :: String.t()
  def legacy(kind), do: @definitions |> Map.fetch!(kind) |> elem(1)

  @doc "Legada primeiro, atual por último: backfills dão precedência à versão atual."
  @spec all(kind()) :: [String.t()]
  def all(kind), do: [legacy(kind), current(kind)]

  @spec all() :: [String.t()]
  def all do
    Enum.flat_map(@definitions, fn {_kind, {current, legacy}} -> [legacy, current] end)
  end

  @spec kind(String.t()) :: {:ok, kind()} | :error
  def kind(collection), do: Map.fetch(@by_collection, collection)

  @doc "Decompõe uma AT URI de coleção conhecida, preservando sua coleção original."
  @spec parse_uri(String.t()) :: {:ok, String.t(), String.t(), String.t()} | :error
  def parse_uri("at://" <> rest) do
    case String.split(rest, "/") do
      [did, collection, rkey] ->
        if Map.has_key?(@by_collection, collection),
          do: {:ok, did, collection, rkey},
          else: :error

      _ ->
        :error
    end
  end

  def parse_uri(_uri), do: :error
end
