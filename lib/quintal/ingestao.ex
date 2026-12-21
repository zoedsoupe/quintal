defmodule Quintal.Ingestao do
  @moduledoc """
  O consumidor do jetstream (spec 8.1 e 9.5; marco m2).

  Assina `ProtoRune.Jetstream` filtrando as coleções atuais
  (`br.blog.quintal.*`) e legadas (`place.quintal.*`) no servidor (ao
  contrário do firehose cru, só o que é do quintal chega aqui), mais os
  eventos de identidade, e mantém o índice postgres em sincronia:

    * create/update de prosa, follow, recado e depoimento viram upsert
      idempotente por uri: a escrita otimista e o eco do stream são o
      mesmo evento chegando duas vezes (spec 8.2). blogroll e
      canto.config são records únicos (`literal:self`), upsert por dono.
      As duas coleções caem nas mesmas funções de indexação, preservando
      a AT URI original do record (os antigos continuam com
      `place.quintal.*`). Como o índice não guarda a origem, um replay
      legado de singleton ou follow só entra quando a pessoa ainda não
      tem linha indexada; sem current, o legado continua visível. No
      caso de follow, a guarda só se aplica quando a linha do mesmo
      seguidor/seguido já usa a URI da coleção atual, para que um update
      legado atrasado não troque a URI current por legacy;
    * deletes removem a linha do índice (hard delete, como o m1 já faz
      pela interface; os tombstones do spec 8.5 entram quando as threads
      de resposta forem renderizadas). delete de canto.config é
      ignorado nas duas coleções: sem config, o canto fica no padrão.
      delete do blogroll legado também é ignorado, para não derrubar o
      blogroll atual que o canto mostra; só o delete da coleção atual
      limpa o índice;
    * eventos `identity` atualizam a tabela de identidades.

  O cursor (`time_us` do último evento) é persistido na tabela
  `firehose_cursor` a cada `@persist_interval` ms e no terminate, para o
  boot retomar de onde parou. Entre boots, o próprio
  `ProtoRune.Jetstream` reconecta resumindo do último cursor entregue.

  Opções de `start_link/1`: `:relay` (padrão
  `wss://jetstream2.us-east.bsky.network`), `:name` e `:jetstream`
  (`false` não conecta, para testes que alimentam eventos com `send/2`).
  """

  use GenServer

  import Ecto.Query

  alias ProtoRune.Atproto.Identity.Cache, as: IdentityCache
  alias ProtoRune.Jetstream
  alias ProtoRune.Jetstream.Event
  alias Quintal.Blogroll
  alias Quintal.Blogrolls
  alias Quintal.Canto
  alias Quintal.Cantos
  alias Quintal.Collections
  alias Quintal.Depoimentos
  alias Quintal.FirehoseCursor
  alias Quintal.Follow
  alias Quintal.Follows
  alias Quintal.Identidade
  alias Quintal.Prosas
  alias Quintal.Recados
  alias Quintal.Record
  alias Quintal.Repo

  require Logger

  @default_relay "wss://jetstream2.us-east.bsky.network"
  @persist_interval 5_000
  @cursor_row_id 1

  @collections Collections.all()

  # 2024-01-01 em microssegundos: abaixo disso o cursor persistido é um
  # seq do firehose antigo, sem sentido como time_us, então retoma do live
  @min_time_us 1_704_067_200_000_000

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @impl true
  def init(opts) do
    cursor = load_cursor()

    jetstream =
      if Keyword.get(opts, :jetstream, true) do
        relay = Keyword.get(opts, :relay, @default_relay)

        {:ok, pid} =
          Jetstream.start_link(
            handler: self(),
            relay: relay,
            cursor: cursor,
            wanted_collections: @collections
          )

        pid
      end

    schedule_persist()
    {:ok, %{jetstream: jetstream, last_cursor: cursor}}
  end

  @impl true
  def handle_info({:jetstream, %Event{} = event}, state) do
    process(event)
    {:noreply, %{state | last_cursor: event.time_us || state.last_cursor}}
  end

  def handle_info(:persist_cursor, state) do
    persist_cursor(state.last_cursor)
    schedule_persist()
    {:noreply, state}
  end

  def handle_info(_message, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state), do: persist_cursor(state.last_cursor)

  # portaria do índice: o jetstream filtra por coleção, não por repo, e
  # qualquer pessoa da rede pode publicar place.quintal.* no próprio pds.
  # Evento de did que não mora no quintal vira no-op aqui, antes de
  # gastar query (o insert morreria na FK de identidades de qualquer
  # jeito) e sem encher a mailbox deste GenServer sob flood.
  defp process(%Event{type: :commit, did: did} = event) do
    if is_binary(did) and Repo.exists?(from i in Identidade, where: i.did == ^did) do
      process_commit(event)
    else
      :ok
    end
  end

  defp process(%Event{type: :identity, did: did, payload: payload}) when is_binary(did) do
    case payload do
      %{"identity" => %{"handle" => handle}} when is_binary(handle) ->
        old_handle = Repo.one(from i in Identidade, where: i.did == ^did, select: i.handle)

        Repo.update_all(
          from(i in Identidade, where: i.did == ^did),
          set: [handle: handle, atualizado_em: DateTime.utc_now()]
        )

        if is_binary(old_handle), do: IdentityCache.invalidate_handle(old_handle)
        IdentityCache.invalidate_handle(handle)
        IdentityCache.invalidate_did(did)

      _sem_handle ->
        :ok
    end
  end

  defp process(_event), do: :ok

  defp process_commit(%Event{operation: :delete} = event) do
    uri = event_uri(event)

    case Collections.kind(event.collection) do
      {:ok, :prosa} -> Prosas.desindexar(uri)
      {:ok, :follow} -> Follows.desindexar(uri)
      {:ok, :recado} -> Recados.desindexar(uri)
      {:ok, :depoimento} -> Depoimentos.desindexar(uri)
      {:ok, :blogroll} -> delete_blogroll(event)
      # delete de canto.config: sem config o canto fica no padrão, nada a fazer
      {:ok, :canto_config} -> :ok
      :error -> :ok
    end

    :ok
  end

  defp process_commit(%Event{} = event) do
    uri = event_uri(event)

    case Collections.kind(event.collection) do
      {:ok, :prosa} ->
        with %{} = record <- record(event), do: Prosas.indexar(event.did, %{uri: uri, cid: event.cid, value: record})

      {:ok, :follow} ->
        with %{} = record <- record(event),
             :ok <- aceita_follow(event) do
          Follows.indexar(event.did, %{uri: uri, value: record})
        end

      {:ok, :recado} ->
        with %{} = record <- record(event), do: Recados.indexar(event.did, %{uri: uri, value: record})

      {:ok, :depoimento} ->
        with %{} = record <- record(event), do: Depoimentos.indexar(event.did, %{uri: uri, value: record})

      {:ok, :blogroll} ->
        with %{} = record <- record(event),
             :ok <- aceita_singleton(:blogroll, event) do
          Blogrolls.indexar(event.did, %{value: record})
        end

      {:ok, :canto_config} ->
        with %{} = record <- record(event),
             :ok <- aceita_singleton(:canto_config, event) do
          Cantos.indexar(event.did, %{value: record})
        end

      :error ->
        :ok
    end

    :ok
  end

  # O blogroll legado não é mais escrito e não é copiado para o atual:
  # apagar o record antigo não pode limpar a lista que o canto mostra
  # hoje. Só o delete do blogroll atual limpa o índice.
  defp delete_blogroll(%Event{collection: collection, did: did}) do
    if collection == Collections.current(:blogroll) do
      Repo.delete_all(from b in Blogroll, where: b.dono_did == ^did)
    end

    :ok
  end

  # O índice não guarda a coleção de origem dos singletons. Depois que
  # existe linha, um create/update legado pode ser um replay antigo e
  # não pode sobrescrever o que a coleção atual (bootstrap ou escrita
  # nova) já indexou. Sem linha, o legado entra e continua visível até
  # a coleção atual existir.
  defp aceita_singleton(kind, %Event{collection: collection, did: did}) do
    if collection == Collections.legacy(kind) and singleton_indexado?(kind, did) do
      :ignore
    else
      :ok
    end
  end

  # Um follow é único por (seguidor, seguido), mas o índice guarda só
  # uma URI. Se a linha já veio da coleção atual, um create/update
  # legado atrasado não pode trocar essa URI: um delete legado posterior
  # apagaria o follow current por engano. Sem linha current, o legado
  # indexa normalmente e continua visível.
  defp aceita_follow(%Event{collection: collection, did: did, record: record}) do
    if collection == Collections.legacy(:follow) and current_follow_indexado?(did, record) do
      :ignore
    else
      :ok
    end
  end

  defp current_follow_indexado?(did, record) do
    case Record.campo(record, :subject) do
      subject when is_binary(subject) ->
        current_prefix = "at://#{did}/#{Collections.current(:follow)}/"

        from(f in Follow,
          where: f.seguidor_did == ^did and f.seguido_did == ^subject,
          select: f.uri
        )
        |> Repo.one()
        |> case do
          uri when is_binary(uri) -> String.starts_with?(uri, current_prefix)
          _ -> false
        end

      _ ->
        false
    end
  end

  defp singleton_indexado?(:blogroll, did) do
    Repo.exists?(from b in Blogroll, where: b.dono_did == ^did)
  end

  defp singleton_indexado?(:canto_config, did) do
    Repo.exists?(from c in Canto, where: c.dono_did == ^did)
  end

  defp event_uri(%Event{did: did, collection: collection, rkey: rkey}), do: "at://#{did}/#{collection}/#{rkey}"

  defp record(%Event{record: nil} = event) do
    Logger.warning("[#{__MODULE__}] record ausente no commit de #{event.did} (#{event.collection}/#{event.rkey})")

    nil
  end

  defp record(%Event{record: record}), do: record

  defp load_cursor do
    case Repo.one(from c in FirehoseCursor, where: c.id == @cursor_row_id, select: c.cursor) do
      cursor when is_integer(cursor) and cursor >= @min_time_us -> cursor
      _legado_ou_nulo -> nil
    end
  end

  defp persist_cursor(nil), do: :ok

  defp persist_cursor(cursor) do
    %FirehoseCursor{id: @cursor_row_id, cursor: cursor}
    |> Repo.insert(on_conflict: [set: [cursor: cursor]], conflict_target: :id)
    |> case do
      {:ok, _row} -> :ok
      {:error, reason} -> Logger.warning("[#{__MODULE__}] cursor #{cursor} não persistiu: #{inspect(reason)}")
    end
  end

  defp schedule_persist, do: Process.send_after(self(), :persist_cursor, @persist_interval)
end
