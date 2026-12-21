defmodule Quintal.BootstrapTest do
  use Quintal.DataCase, async: false

  import Mox

  alias ProtoRune.Atproto.OAuth.Session
  alias Quintal.Bootstrap
  alias Quintal.PDS.Mock, as: PDSMock
  alias Quintal.Repo

  setup :verify_on_exit!

  setup do
    session = %Session{
      did: "did:plc:alice",
      handle: "alice.bsky.social",
      access_token: "token-abc",
      dpop_key: "key",
      dpop_jwk: %{},
      service_url: "https://pds.example"
    }

    {:ok, session: session}
  end

  defp prosa_value(text, created_at) do
    %{text: text, created_at: created_at}
  end

  defp record(did, collection, rkey, value) do
    %{uri: "at://#{did}/#{collection}/#{rkey}", cid: "cid-#{rkey}", value: value}
  end

  defp insere_identidade(did, handle) do
    Repo.insert!(%Quintal.Identidade{
      did: did,
      handle: handle,
      pds_url: "https://pds.example",
      atualizado_em: DateTime.utc_now()
    })
  end

  test "backfill indexa legado e atual preservando as AT URIs", %{session: session} do
    insere_identidade("did:plc:beto", "beto.bsky.social")
    insere_identidade("did:plc:carol", "carol.bsky.social")

    stub(PDSMock, :get_record, fn _session, _did, _collection, _rkey ->
      {:error, :record_not_found}
    end)

    stub(PDSMock, :list_records, fn _session, did, collection, _opts ->
      {:ok, %{records: registros(did, collection)}}
    end)

    assert :ok = Bootstrap.run(session)

    assert Repo.get!(Quintal.Prosa, "at://did:plc:alice/place.quintal.feed.prosa/velha").texto ==
             "prosa legada"

    assert Repo.get!(Quintal.Prosa, "at://did:plc:alice/br.blog.quintal.feed.prosa/nova").texto ==
             "prosa atual"

    assert Repo.get_by!(
             Quintal.Follow,
             uri: "at://did:plc:alice/place.quintal.graph.follow/velho"
           ).seguido_did == "did:plc:beto"

    assert Repo.get_by!(
             Quintal.Follow,
             uri: "at://did:plc:alice/br.blog.quintal.graph.follow/novo"
           ).seguido_did == "did:plc:carol"

    assert Repo.get!(
             Quintal.Recado,
             "at://did:plc:alice/place.quintal.canto.recado/velho"
           ).subject_did == "did:plc:beto"

    assert Repo.get!(
             Quintal.Recado,
             "at://did:plc:alice/br.blog.quintal.canto.recado/novo"
           ).subject_did == "did:plc:carol"

    assert Repo.get!(
             Quintal.Depoimento,
             "at://did:plc:alice/place.quintal.canto.depoimento/velho"
           ).subject_did == "did:plc:beto"

    assert Repo.get!(
             Quintal.Depoimento,
             "at://did:plc:alice/br.blog.quintal.canto.depoimento/novo"
           ).subject_did == "did:plc:carol"
  end

  test "backfill de singletons e follow: atual prevalece sobre legado", %{session: session} do
    insere_identidade("did:plc:beto", "beto.bsky.social")
    insere_identidade("did:plc:carol", "carol.bsky.social")

    stub(PDSMock, :get_record, fn
      _session, "did:plc:alice", "place.quintal.canto.config", "self" ->
        {:ok,
         %{
           value: %{
             "tema" => "madrugada",
             "blocos" => ["recados"],
             "updatedAt" => "2026-08-01T10:00:00Z"
           }
         }}

      _session, "did:plc:alice", "br.blog.quintal.canto.config", "self" ->
        {:ok,
         %{
           value: %{
             "tema" => "gloss",
             "blocos" => ["prosas"],
             "updatedAt" => "2026-08-02T10:00:00Z"
           }
         }}

      _session, "did:plc:alice", "place.quintal.canto.blogroll", "self" ->
        {:ok,
         %{
           value: %{
             "items" => [%{"did" => "did:plc:carol", "note" => "legado"}],
             "updatedAt" => "2026-08-01T10:00:00Z"
           }
         }}

      _session, "did:plc:alice", "br.blog.quintal.canto.blogroll", "self" ->
        {:ok,
         %{
           value: %{
             "items" => [%{"did" => "did:plc:beto", "note" => "atual"}],
             "updatedAt" => "2026-08-02T10:00:00Z"
           }
         }}

      _session, _did, _collection, _rkey ->
        {:error, :record_not_found}
    end)

    stub(PDSMock, :list_records, fn
      _session, "did:plc:alice", "place.quintal.graph.follow", _opts ->
        {:ok,
         %{
           records: [
             record("did:plc:alice", "place.quintal.graph.follow", "velho", %{
               "subject" => "did:plc:beto",
               "createdAt" => "2026-08-01T10:00:00Z"
             })
           ]
         }}

      _session, "did:plc:alice", "br.blog.quintal.graph.follow", _opts ->
        {:ok,
         %{
           records: [
             record("did:plc:alice", "br.blog.quintal.graph.follow", "novo", %{
               "subject" => "did:plc:beto",
               "createdAt" => "2026-08-02T10:00:00Z"
             })
           ]
         }}

      _session, _did, _collection, _opts ->
        {:ok, %{records: []}}
    end)

    assert :ok = Bootstrap.run(session)

    assert Quintal.Cantos.get("did:plc:alice").tema == "gloss"
    assert Quintal.Cantos.get("did:plc:alice").blocos == ["prosas"]

    assert [%{did: "did:plc:beto", note: "atual"}] =
             Quintal.Blogrolls.get("did:plc:alice").items

    assert Repo.get_by!(
             Quintal.Follow,
             uri: "at://did:plc:alice/br.blog.quintal.graph.follow/novo"
           ).seguido_did == "did:plc:beto"

    assert Repo.get_by(Quintal.Follow, uri: "at://did:plc:alice/place.quintal.graph.follow/velho") ==
             nil
  end

  defp registros(did, "place.quintal.feed.prosa") do
    [
      record(did, "place.quintal.feed.prosa", "velha", %{
        "text" => "prosa legada",
        "createdAt" => "2026-08-01T10:00:00Z"
      })
    ]
  end

  defp registros(did, "br.blog.quintal.feed.prosa") do
    [
      record(did, "br.blog.quintal.feed.prosa", "nova", %{
        "text" => "prosa atual",
        "createdAt" => "2026-08-02T10:00:00Z"
      })
    ]
  end

  defp registros(did, "place.quintal.graph.follow") do
    [
      record(did, "place.quintal.graph.follow", "velho", %{
        "subject" => "did:plc:beto",
        "createdAt" => "2026-08-01T10:00:00Z"
      })
    ]
  end

  defp registros(did, "br.blog.quintal.graph.follow") do
    [
      record(did, "br.blog.quintal.graph.follow", "novo", %{
        "subject" => "did:plc:carol",
        "createdAt" => "2026-08-02T10:00:00Z"
      })
    ]
  end

  defp registros(did, "place.quintal.canto.recado") do
    [
      record(did, "place.quintal.canto.recado", "velho", %{
        "subject" => "did:plc:beto",
        "text" => "recado legado",
        "createdAt" => "2026-08-01T10:00:00Z"
      })
    ]
  end

  defp registros(did, "br.blog.quintal.canto.recado") do
    [
      record(did, "br.blog.quintal.canto.recado", "novo", %{
        "subject" => "did:plc:carol",
        "text" => "recado atual",
        "createdAt" => "2026-08-02T10:00:00Z"
      })
    ]
  end

  defp registros(did, "place.quintal.canto.depoimento") do
    [
      record(did, "place.quintal.canto.depoimento", "velho", %{
        "subject" => "did:plc:beto",
        "text" => "depoimento legado",
        "createdAt" => "2026-08-01T10:00:00Z"
      })
    ]
  end

  defp registros(did, "br.blog.quintal.canto.depoimento") do
    [
      record(did, "br.blog.quintal.canto.depoimento", "novo", %{
        "subject" => "did:plc:carol",
        "text" => "depoimento atual",
        "createdAt" => "2026-08-02T10:00:00Z"
      })
    ]
  end

  defp registros(_did, _collection), do: []

  test "canto.config existe: não escreve nada, só faz backfill", %{session: session} do
    stub(PDSMock, :get_record, fn
      _session, "did:plc:alice", "place.quintal.canto.config", "self" ->
        {:ok, %{uri: "at://did:plc:alice/place.quintal.canto.config/self"}}

      _session, _did, _collection, _rkey ->
        {:error, :record_not_found}
    end)

    stub(PDSMock, :list_records, fn
      _session, "did:plc:alice", "place.quintal.feed.prosa", _opts ->
        {:ok,
         %{
           records: [
             %{
               uri: "at://did:plc:alice/place.quintal.feed.prosa/3k",
               cid: "bafy1",
               value: prosa_value("primeira prosa", "2026-08-01T10:00:00Z")
             }
           ]
         }}

      _session, _did, _collection, _opts ->
        {:ok, %{records: []}}
    end)

    assert :ok = Bootstrap.run(session)

    identidade = Repo.get!(Quintal.Identidade, "did:plc:alice")
    assert identidade.handle == "alice.bsky.social"
    assert identidade.pds_url == "https://pds.example"

    prosa = Repo.get!(Quintal.Prosa, "at://did:plc:alice/place.quintal.feed.prosa/3k")
    assert prosa.texto == "primeira prosa"
    assert prosa.cid == "bafy1"
    esperado = "2026-08-01T10:00:00Z" |> DateTime.from_iso8601() |> elem(1)
    assert DateTime.compare(prosa.created_at, esperado) == :eq
  end

  test "canto.config ausente: não escreve nada, o record nasce na primeira arrumação", %{
    session: session
  } do
    stub(PDSMock, :get_record, fn _session, _did, _collection, _rkey ->
      {:error, :record_not_found}
    end)

    stub(PDSMock, :list_records, fn _session, _did, _collection, _opts ->
      {:ok, %{records: []}}
    end)

    assert :ok = Bootstrap.run(session)
    assert Repo.get(Quintal.Canto, "did:plc:alice") == nil
  end

  test "backfill pagina até acabar o cursor", %{session: session} do
    stub(PDSMock, :get_record, fn
      _session, _did, "place.quintal.canto.config", "self" -> {:ok, %{}}
      _session, _did, _collection, _rkey -> {:error, :record_not_found}
    end)

    expect(PDSMock, :list_records, fn _session, _did, "place.quintal.feed.prosa", [limit: 100] ->
      {:ok,
       %{
         records: [
           %{
             uri: "at://did:plc:alice/place.quintal.feed.prosa/1",
             cid: "c1",
             value: prosa_value("um", "2026-08-01T10:00:00Z")
           }
         ],
         cursor: "pagina-2"
       }}
    end)

    expect(PDSMock, :list_records, fn _session, _did, "place.quintal.feed.prosa", [limit: 100, cursor: "pagina-2"] ->
      {:ok,
       %{
         records: [
           %{
             uri: "at://did:plc:alice/place.quintal.feed.prosa/2",
             cid: "c2",
             value: prosa_value("dois", "2026-08-02T10:00:00Z")
           }
         ]
       }}
    end)

    stub(PDSMock, :list_records, fn _session, _did, _collection, _opts ->
      {:ok, %{records: []}}
    end)

    assert :ok = Bootstrap.run(session)

    assert Repo.get!(Quintal.Prosa, "at://did:plc:alice/place.quintal.feed.prosa/1").texto == "um"
    assert Repo.get!(Quintal.Prosa, "at://did:plc:alice/place.quintal.feed.prosa/2").texto == "dois"
  end

  test "falha no pds vira log, nunca exceção", %{session: session} do
    stub(PDSMock, :get_record, fn _session, _did, _collection, _rkey ->
      {:error, :pds_fora_do_ar}
    end)

    stub(PDSMock, :list_records, fn _session, _did, _collection, _opts ->
      {:error, :pds_fora_do_ar}
    end)

    assert :ok = Bootstrap.run(session)
  end
end
