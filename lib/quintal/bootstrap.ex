defmodule Quintal.Bootstrap do
  @moduledoc """
  O que acontece depois do consentimento (spec 8.2, fluxo 1): indexa a
  identidade e faz o backfill do que a pessoa já escreveu no pds
  (prosas, follows, recados, depoimentos) mais os records únicos
  (canto.config, blogroll).

  O `canto.config` é só lido aqui, nunca escrito: o record nasce na
  primeira arrumação (boas-vindas ou modo arrumar), com a cara que a
  pessoa escolheu, e um default escrito pelo bootstrap correria contra
  essa primeira escrita.

  O backfill cobre as coleções legadas (`place.quintal.*`) e as atuais
  (`br.blog.quintal.*`), sempre legada primeiro e atual por último. Os
  records não são copiados nem apagados: cada AT URI original é
  indexada como veio do pds. Nos singletons (canto.config e blogroll) e
  nos follows (únicos por seguidor/seguido), a versão atual sobrescreve
  a legada no índice.

  Tudo idempotente: roda a cada login, não só no primeiro. Falha aqui
  nunca derruba o login. roda numa Task supervisionada fora do request.

  ponytail: Task.Supervisor basta no alpha; Oban entra no m2 com os
  jobs recorrentes (cache de blobs, eventos de visitas).
  """

  alias Quintal.Blogrolls
  alias Quintal.Cantos
  alias Quintal.Collections
  alias Quintal.Depoimentos
  alias Quintal.Follows
  alias Quintal.Identidade
  alias Quintal.Prosas
  alias Quintal.Recados
  alias Quintal.Repo

  require Logger

  @doc """
  Indexa a identidade e faz o backfill das prosas, follows, recados,
  depoimentos, canto.config e blogroll nas coleções legada e atual.
  """
  @spec run(Quintal.PDS.session()) :: :ok
  def run(session) do
    case indexar_identidade(session) do
      :ok ->
        backfill_singletons(session)
        backfill_records(session)

      {:error, reason} ->
        Logger.warning("[#{__MODULE__}] bootstrap de #{session.did} falhou: #{inspect(reason)}")
    end

    :ok
  end

  @doc """
  Upsert da identidade da sessão no índice. Só banco, sem rede: seguro
  de chamar inline no callback oauth, antes de qualquer escrita que
  dependa da foreign key de `identidades`.
  """
  @spec indexar_identidade(Quintal.PDS.session()) :: :ok | {:error, Ecto.Changeset.t()}
  def indexar_identidade(session) do
    attrs = %{
      did: session.did,
      handle: session.handle || session.did,
      pds_url: session.service_url,
      atualizado_em: DateTime.utc_now()
    }

    %Identidade{}
    |> Identidade.changeset(attrs)
    |> Repo.insert(
      on_conflict: [set: [handle: attrs.handle, pds_url: attrs.pds_url, atualizado_em: attrs.atualizado_em]],
      conflict_target: :did
    )
    |> case do
      {:ok, _identidade} -> :ok
      {:error, changeset} -> {:error, changeset}
    end
  end

  # Legada primeiro, atual por último: o upsert dos singletons e dos
  # follows fica com a versão atual quando as duas coleções existem.
  defp backfill_singletons(session) do
    for collection <- Collections.all(:canto_config) do
      index_singleton(session, collection, &Cantos.indexar/2)
    end

    for collection <- Collections.all(:blogroll) do
      index_singleton(session, collection, &Blogrolls.indexar/2)
    end

    :ok
  end

  defp backfill_records(session) do
    Enum.each(
      [
        {:prosa, &Prosas.indexar/2},
        {:follow, &Follows.indexar/2},
        {:recado, &Recados.indexar/2},
        {:depoimento, &Depoimentos.indexar/2}
      ],
      fn {kind, indexar} ->
        for collection <- Collections.all(kind) do
          backfill(session, collection, indexar)
        end
      end
    )
  end

  # só leitura: config/blogroll existentes (escritos em outro cliente,
  # ou antes de uma reinstalação) voltam pro índice; ausente não é erro
  # nem vira escrita, o record nasce na primeira arrumação
  defp index_singleton(session, collection, indexar) do
    case pds().get_record(session, session.did, collection, "self") do
      {:ok, %{value: value}} when is_map(value) -> index_singleton_value(session.did, value, indexar)
      _ausente_ou_sem_valor -> :ok
    end
  end

  # Singleton pode não existir ou vir sem o valor decodificado: não é erro.
  defp index_singleton_value(did, value, indexar) do
    case indexar.(did, %{value: value}) do
      {:ok, _indexado} -> :ok
      {:error, _fora_do_indice} -> :ok
    end
  end

  defp backfill(session, collection, indexar, cursor \\ nil) do
    opts = if cursor, do: [limit: 100, cursor: cursor], else: [limit: 100]

    case pds().list_records(session, session.did, collection, opts) do
      {:ok, %{records: records} = page} ->
        Enum.each(records, &indexar.(session.did, &1))

        case Map.get(page, :cursor) do
          nil -> :ok
          next -> backfill(session, collection, indexar, next)
        end

      {:error, _} = error ->
        error
    end
  end

  defp pds, do: Quintal.PDS.impl()
end
