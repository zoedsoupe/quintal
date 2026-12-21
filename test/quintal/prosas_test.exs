defmodule Quintal.ProsasTest do
  use Quintal.DataCase, async: false

  import Mox

  alias ProtoRune.Atproto.OAuth.Session
  alias Quintal.PDS.Mock, as: PDSMock
  alias Quintal.Prosa
  alias Quintal.Prosas
  alias Quintal.Repo
  alias Quintal.Visitas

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

  defp indexa_identidade(did \\ "did:plc:alice") do
    Repo.insert!(%Quintal.Identidade{
      did: did,
      handle: did,
      pds_url: "https://pds.example",
      atualizado_em: DateTime.utc_now()
    })
  end

  describe "prosear/2" do
    test "escreve no pds e indexa otimista", %{session: session} do
      indexa_identidade()

      expect(PDSMock, :create_record, fn _session, "br.blog.quintal.feed.prosa", record ->
        assert record["text"] == "bom dia, quintal"
        assert {:ok, _, _} = DateTime.from_iso8601(record["createdAt"])

        {:ok, %{uri: "at://did:plc:alice/br.blog.quintal.feed.prosa/abc", cid: "bafy1"}}
      end)

      assert {:ok, prosa} = Prosas.prosear(session, "bom dia, quintal")

      assert prosa.uri == "at://did:plc:alice/br.blog.quintal.feed.prosa/abc"
      assert prosa.cid == "bafy1"
      assert prosa.texto == "bom dia, quintal"
      assert prosa.autor_did == "did:plc:alice"
      assert Repo.get!(Prosa, prosa.uri).texto == "bom dia, quintal"
    end

    test "texto em branco falha em casa, sem tocar no pds", %{session: session} do
      assert {:error, :texto_vazio} = Prosas.prosear(session, "   ")
      assert Repo.aggregate(Prosa, :count) == 0
    end

    test "markdown vira facets no record", %{session: session} do
      indexa_identidade()

      expect(PDSMock, :create_record, fn _session, "br.blog.quintal.feed.prosa", record ->
        assert [facet] = record["facets"]

        assert facet["index"] == %{"byteStart" => 2, "byteEnd" => 6}
        assert [%{"$type" => "br.blog.quintal.richtext.facet#bold"}] = facet["features"]

        {:ok, %{uri: "at://did:plc:alice/br.blog.quintal.feed.prosa/fac", cid: "bafy2"}}
      end)

      assert {:ok, _prosa} = Prosas.prosear(session, "**bold** dia")
    end

    test "texto sem markdown sai sem facets", %{session: session} do
      indexa_identidade()

      expect(PDSMock, :create_record, fn _session, "br.blog.quintal.feed.prosa", record ->
        refute Map.has_key?(record, "facets")

        {:ok, %{uri: "at://did:plc:alice/br.blog.quintal.feed.prosa/sem", cid: "bafy3"}}
      end)

      assert {:ok, _prosa} = Prosas.prosear(session, "bom dia, quintal")
    end

    test "tipo vai pro record quando é um valor conhecido", %{session: session} do
      indexa_identidade()

      expect(PDSMock, :create_record, fn _session, "br.blog.quintal.feed.prosa", record ->
        assert record["tipo"] == "pergunta"
        {:ok, %{uri: "at://did:plc:alice/br.blog.quintal.feed.prosa/p", cid: "bafy"}}
      end)

      assert {:ok, prosa} = Prosas.prosear(session, "alguém aí lê fraunces?", "pergunta")
      assert prosa.tipo == "pergunta"
    end

    test "tipo desconhecido fica fora do record", %{session: session} do
      indexa_identidade()

      expect(PDSMock, :create_record, fn _session, _collection, record ->
        refute Map.has_key?(record, "tipo")
        {:ok, %{uri: "at://did:plc:alice/place.quintal.feed.prosa/s", cid: "bafy"}}
      end)

      assert {:ok, prosa} = Prosas.prosear(session, "sem tipo", "poema")
      assert prosa.tipo == nil
    end

    test "erro do pds não indexa nada", %{session: session} do
      indexa_identidade()

      stub(PDSMock, :create_record, fn _session, _collection, _record ->
        {:error, :pds_fora_do_ar}
      end)

      assert {:error, :pds_fora_do_ar} = Prosas.prosear(session, "oi")
      assert Repo.aggregate(Prosa, :count) == 0
    end
  end

  describe "apagar/2" do
    test "apaga prosa legada do pds mantendo a coleção original", %{session: session} do
      indexa_identidade()
      uri = "at://did:plc:alice/place.quintal.feed.prosa/abc"

      {:ok, _} =
        Prosas.indexar(session.did, %{
          uri: uri,
          cid: "bafy",
          value: %{text: "vai embora", created_at: "2026-08-01T10:00:00Z"}
        })

      expect(PDSMock, :delete_record, fn _session, "place.quintal.feed.prosa", "abc", _opts ->
        :ok
      end)

      assert :ok = Prosas.apagar(session, uri)
      assert Repo.get(Prosa, uri) == nil
    end

    test "apaga prosa atual do pds na coleção atual", %{session: session} do
      indexa_identidade()
      uri = "at://did:plc:alice/br.blog.quintal.feed.prosa/abc"

      {:ok, _} =
        Prosas.indexar(session.did, %{
          uri: uri,
          cid: "bafy",
          value: %{text: "vai embora", created_at: "2026-08-01T10:00:00Z"}
        })

      expect(PDSMock, :delete_record, fn _session, "br.blog.quintal.feed.prosa", "abc", _opts ->
        :ok
      end)

      assert :ok = Prosas.apagar(session, uri)
      assert Repo.get(Prosa, uri) == nil
    end

    test "prosa alheia não sai de casa", %{session: session} do
      indexa_identidade("did:plc:beto")
      uri = "at://did:plc:beto/place.quintal.feed.prosa/xyz"

      {:ok, _} =
        Prosas.indexar("did:plc:beto", %{
          uri: uri,
          cid: "bafy",
          value: %{text: "prosa do beto", created_at: "2026-08-01T10:00:00Z"}
        })

      assert {:error, :prosa_alheia} = Prosas.apagar(session, uri)
      assert Repo.get(Prosa, uri)
    end

    test "erro do pds propaga e o índice fica intacto", %{session: session} do
      indexa_identidade()
      uri = "at://did:plc:alice/place.quintal.feed.prosa/abc"

      {:ok, _} =
        Prosas.indexar(session.did, %{
          uri: uri,
          cid: "bafy",
          value: %{text: "fica", created_at: "2026-08-01T10:00:00Z"}
        })

      stub(PDSMock, :delete_record, fn _session, _collection, _rkey, _opts ->
        {:error, :pds_fora_do_ar}
      end)

      assert {:error, :pds_fora_do_ar} = Prosas.apagar(session, uri)
      assert Repo.get(Prosa, uri)
    end

    test "uri de outra coleção não sai de casa", %{session: session} do
      uri = "at://did:plc:alice/br.blog.quintal.canto.recado/abc"

      assert {:error, :prosa_alheia} = Prosas.apagar(session, uri)
    end
  end

  describe "editar/3" do
    test "edita prosa legada no pds mantendo a coleção original", %{session: session} do
      indexa_identidade()
      uri = "at://did:plc:alice/place.quintal.feed.prosa/abc"

      {:ok, _} =
        Prosas.indexar(session.did, %{
          uri: uri,
          cid: "bafy",
          value: %{text: "texto velho", created_at: "2026-08-01T10:00:00Z"}
        })

      expect(PDSMock, :put_record, fn _session, "place.quintal.feed.prosa", "abc", record, _opts ->
        assert record["text"] == "texto novo"
        assert {:ok, ~U[2026-08-01 10:00:00.000000Z], 0} = DateTime.from_iso8601(record["createdAt"])
        refute Map.has_key?(record, "reply")
        {:ok, %{uri: uri, cid: "bafy2"}}
      end)

      assert {:ok, prosa} = Prosas.editar(session, uri, "texto novo")
      assert prosa.texto == "texto novo"
      assert prosa.cid == "bafy2"
    end

    test "edita prosa legada com markdown emitindo facets legados", %{session: session} do
      indexa_identidade()
      uri = "at://did:plc:alice/place.quintal.feed.prosa/abc"

      {:ok, _} =
        Prosas.indexar(session.did, %{
          uri: uri,
          cid: "bafy",
          value: %{text: "texto velho", created_at: "2026-08-01T10:00:00Z"}
        })

      expect(PDSMock, :put_record, fn _session, "place.quintal.feed.prosa", "abc", record, _opts ->
        assert [facet] = record["facets"]
        assert [%{"$type" => "place.quintal.richtext.facet#bold"}] = facet["features"]
        {:ok, %{uri: uri, cid: "bafy2"}}
      end)

      assert {:ok, prosa} = Prosas.editar(session, uri, "**novo** texto")
      assert prosa.texto == "**novo** texto"
    end

    test "edita prosa atual no pds na coleção atual", %{session: session} do
      indexa_identidade()
      uri = "at://did:plc:alice/br.blog.quintal.feed.prosa/abc"

      {:ok, _} =
        Prosas.indexar(session.did, %{
          uri: uri,
          cid: "bafy",
          value: %{text: "texto velho", created_at: "2026-08-01T10:00:00Z"}
        })

      expect(PDSMock, :put_record, fn _session, "br.blog.quintal.feed.prosa", "abc", record, _opts ->
        assert record["text"] == "**texto** novo"
        assert [facet] = record["facets"]
        assert [%{"$type" => "br.blog.quintal.richtext.facet#bold"}] = facet["features"]
        {:ok, %{uri: uri, cid: "bafy2"}}
      end)

      assert {:ok, prosa} = Prosas.editar(session, uri, "**texto** novo")
      assert prosa.texto == "**texto** novo"
      assert prosa.cid == "bafy2"
    end

    test "resposta mantém o reply do record", %{session: session} do
      indexa_identidade()
      mae_uri = "at://did:plc:alice/place.quintal.feed.prosa/raiz"
      uri = "at://did:plc:alice/place.quintal.feed.prosa/abc"

      {:ok, _} =
        Prosas.indexar(session.did, %{
          uri: mae_uri,
          cid: "bafymae",
          value: %{text: "mãe", created_at: "2026-08-01T10:00:00Z"}
        })

      {:ok, _} =
        Prosas.indexar(session.did, %{
          uri: uri,
          cid: "bafy",
          value: %{
            text: "resposta velha",
            created_at: "2026-08-01T11:00:00Z",
            reply: %{root: %{uri: mae_uri, cid: "bafymae"}, parent: %{uri: mae_uri, cid: "bafymae"}}
          }
        })

      expect(PDSMock, :put_record, fn _session, "place.quintal.feed.prosa", "abc", record, _opts ->
        assert record["reply"]["root"] == %{"uri" => mae_uri, "cid" => "bafymae"}
        {:ok, %{uri: uri, cid: "bafy2"}}
      end)

      assert {:ok, prosa} = Prosas.editar(session, uri, "resposta nova")
      assert prosa.reply_root == mae_uri
    end

    test "prosa alheia não sai de casa", %{session: session} do
      indexa_identidade("did:plc:beto")
      uri = "at://did:plc:beto/place.quintal.feed.prosa/xyz"

      {:ok, _} =
        Prosas.indexar("did:plc:beto", %{
          uri: uri,
          cid: "bafy",
          value: %{text: "prosa do beto", created_at: "2026-08-01T10:00:00Z"}
        })

      assert {:error, :prosa_alheia} = Prosas.editar(session, uri, "roubada")
      assert Repo.get(Prosa, uri).texto == "prosa do beto"
    end

    test "texto em branco falha em casa", %{session: session} do
      uri = "at://did:plc:alice/place.quintal.feed.prosa/abc"
      assert {:error, :texto_vazio} = Prosas.editar(session, uri, "   ")
    end

    test "uri de outra coleção é prosa alheia", %{session: session} do
      uri = "at://did:plc:alice/br.blog.quintal.canto.recado/abc"

      assert {:error, :prosa_alheia} = Prosas.editar(session, uri, "texto novo")
    end
  end

  describe "list_por_autor/2" do
    test "cronológica, da mais nova para a mais antiga", %{session: session} do
      indexa_identidade()

      for {texto, dia} <- [{"antiga", "2026-08-01"}, {"nova", "2026-08-03"}, {"meio", "2026-08-02"}] do
        {:ok, _} =
          Prosas.indexar(session.did, %{
            uri: "at://did:plc:alice/place.quintal.feed.prosa/#{texto}",
            cid: "bafy",
            value: %{text: texto, created_at: "#{dia}T10:00:00Z"}
          })
      end

      assert ["nova", "meio", "antiga"] ==
               session.did |> Prosas.list_por_autor() |> Enum.map(& &1.texto)
    end

    test "só as prosas da pessoa", %{session: session} do
      indexa_identidade()
      indexa_identidade("did:plc:beto")

      {:ok, _} =
        Prosas.indexar("did:plc:beto", %{
          uri: "at://did:plc:beto/place.quintal.feed.prosa/xyz",
          cid: "bafy",
          value: %{text: "prosa do beto", created_at: "2026-08-01T10:00:00Z"}
        })

      assert Prosas.list_por_autor(session.did) == []
    end
  end

  describe "indexar/2" do
    test "upsert idempotente: o eco do firehose é o mesmo evento" do
      indexa_identidade()

      record = %{
        uri: "at://did:plc:alice/place.quintal.feed.prosa/abc",
        cid: "bafy1",
        value: %{"text" => "original", "createdAt" => "2026-08-01T10:00:00Z"}
      }

      assert {:ok, _} = Prosas.indexar("did:plc:alice", record)
      assert {:ok, _} = Prosas.indexar("did:plc:alice", %{record | cid: "bafy2"})

      assert Repo.aggregate(Prosa, :count) == 1
      assert Repo.get!(Prosa, record.uri).cid == "bafy2"
    end

    test "audio indexa blob e alt, e some quando o record atualizado não tem mais" do
      indexa_identidade()
      uri = "at://did:plc:alice/place.quintal.feed.prosa/som"
      blob = %{"$type" => "blob", "ref" => %{"$link" => "bafysom"}, "mimeType" => "audio/mpeg", "size" => 99}

      value = %{
        "text" => "fiz esse som",
        "createdAt" => "2026-08-01T10:00:00Z",
        "audio" => %{"audio" => blob, "alt" => "uma demo de violão"}
      }

      assert {:ok, prosa} = Prosas.indexar("did:plc:alice", %{uri: uri, cid: "bafy", value: value})
      assert prosa.audio_blob == blob
      assert prosa.audio_alt == "uma demo de violão"

      sem_audio = %{"text" => "fiz esse som", "createdAt" => "2026-08-01T10:00:00Z"}

      assert {:ok, prosa} =
               Prosas.indexar("did:plc:alice", %{uri: uri, cid: "bafy2", value: sem_audio})

      assert prosa.audio_blob == nil
      assert prosa.audio_alt == nil
    end

    test "prosear com audio fora de lero falha em casa", %{session: session} do
      indexa_identidade()

      audio = %{
        "audio" => %{"$type" => "blob", "ref" => %{"$link" => "bafysom"}, "mimeType" => "audio/mpeg", "size" => 99}
      }

      assert {:error, :audio_so_lero} = Prosas.prosear(session, "fiz esse som", nil, [], audio)
      assert {:error, :audio_so_lero} = Prosas.prosear(session, "fiz esse som", "nota", [], audio)
    end

    test "lero exige audio e dispensa texto", %{session: session} do
      indexa_identidade()

      assert {:error, :audio_faltando} = Prosas.prosear(session, "", "lero")

      blob = %{"$type" => "blob", "ref" => %{"$link" => "bafysom"}, "mimeType" => "audio/webm", "size" => 99}
      audio = %{"audio" => blob}

      expect(PDSMock, :create_record, fn _session, "br.blog.quintal.feed.prosa", record ->
        assert record["tipo"] == "lero"
        assert record["text"] == ""
        assert record["audio"] == audio
        {:ok, %{uri: "at://did:plc:alice/br.blog.quintal.feed.prosa/som", cid: "bafy"}}
      end)

      assert {:ok, prosa} = Prosas.prosear(session, "", "lero", [], audio)
      assert prosa.tipo == "lero"
      assert prosa.texto == ""
      assert prosa.audio_blob == blob
    end

    test "lero sem audio não indexa" do
      indexa_identidade()

      value = %{"text" => "", "tipo" => "lero", "createdAt" => "2026-08-01T10:00:00Z"}

      assert {:error, changeset} =
               Prosas.indexar("did:plc:alice", %{
                 uri: "at://did:plc:alice/place.quintal.feed.prosa/som",
                 cid: "bafy",
                 value: value
               })

      assert %{audio_blob: [_ | _]} = errors_on(changeset)
    end

    test "resposta indexa root e parent do reply" do
      indexa_identidade()

      value = %{
        text: "concordo",
        created_at: "2026-08-01T10:00:00Z",
        reply: %{
          root: %{uri: "at://did:plc:alice/place.quintal.feed.prosa/raiz", cid: "c1"},
          parent: %{uri: "at://did:plc:alice/place.quintal.feed.prosa/mae", cid: "c2"}
        }
      }

      assert {:ok, prosa} =
               Prosas.indexar("did:plc:alice", %{
                 uri: "at://did:plc:alice/place.quintal.feed.prosa/resp",
                 cid: "bafy",
                 value: value
               })

      assert prosa.reply_root == "at://did:plc:alice/place.quintal.feed.prosa/raiz"
      assert prosa.reply_parent == "at://did:plc:alice/place.quintal.feed.prosa/mae"
    end

    test "imagens viram linhas ordenadas, com alt, e o reindex troca o conjunto" do
      indexa_identidade()
      uri = "at://did:plc:alice/place.quintal.feed.prosa/fotos"
      blob = %{"$type" => "blob", "ref" => %{"$link" => "bafkblob"}, "mimeType" => "image/png", "size" => 42}

      value = %{
        "text" => "olha o quintal",
        "createdAt" => "2026-08-01T10:00:00Z",
        "images" => [%{"image" => blob, "alt" => "um quintal de manhã"}]
      }

      assert {:ok, prosa} = Prosas.indexar("did:plc:alice", %{uri: uri, cid: "bafy", value: value})

      assert [%{alt: "um quintal de manhã", posicao: 0, blob: %{"ref" => %{"$link" => "bafkblob"}}}] =
               prosa.imagens

      assert {:ok, prosa} =
               Prosas.indexar("did:plc:alice", %{
                 uri: uri,
                 cid: "bafy2",
                 value: Map.delete(value, "images")
               })

      assert prosa.imagens == []
      assert Repo.aggregate(Quintal.ProsaImagem, :count) == 0
    end

    test "menção nos facets vira visita pra pessoa mencionada" do
      indexa_identidade()
      indexa_identidade("did:plc:beto")
      uri = "at://did:plc:alice/place.quintal.feed.prosa/mencao"

      value = %{
        "text" => "oi @beto.bsky.social",
        "createdAt" => "2026-08-01T10:00:00Z",
        "facets" => [
          %{
            "index" => %{"byteStart" => 3, "byteEnd" => 20},
            "features" => [%{"$type" => "app.bsky.richtext.facet#mention", "did" => "did:plc:beto"}]
          }
        ]
      }

      assert {:ok, _} = Prosas.indexar("did:plc:alice", %{uri: uri, cid: "bafy", value: value})
      # o eco do firehose reindexa o mesmo record: dedup pela tripla
      assert {:ok, _} = Prosas.indexar("did:plc:alice", %{uri: uri, cid: "bafy", value: value})

      assert Visitas.resumo("did:plc:beto").mencao == 1
      assert Visitas.resumo("did:plc:alice").mencao == 0
    end

    test "menção a did de fora do quintal não vira visita nem derruba a indexação" do
      indexa_identidade()
      uri = "at://did:plc:alice/place.quintal.feed.prosa/mencao-fora"

      value = %{
        "text" => "oi @estranho.bsky.social",
        "createdAt" => "2026-08-01T10:00:00Z",
        "facets" => [
          %{
            "index" => %{"byteStart" => 3, "byteEnd" => 25},
            "features" => [%{"$type" => "app.bsky.richtext.facet#mention", "did" => "did:plc:estranho"}]
          }
        ]
      }

      assert {:ok, _} = Prosas.indexar("did:plc:alice", %{uri: uri, cid: "bafy", value: value})
      assert Visitas.resumo("did:plc:estranho").mencao == 0
    end
  end

  describe "responder/3" do
    test "escreve o record com reply apontando pra raiz e pra mãe", %{session: session} do
      indexa_identidade()
      mae_uri = "at://did:plc:alice/place.quintal.feed.prosa/mae"

      {:ok, mae} =
        Prosas.indexar(session.did, %{
          uri: mae_uri,
          cid: "bafy-mae",
          value: %{text: "prosa mãe", created_at: "2026-08-01T10:00:00Z"}
        })

      expect(PDSMock, :create_record, fn _session, "br.blog.quintal.feed.prosa", record ->
        assert record["reply"] == %{
                 "root" => %{"uri" => mae_uri, "cid" => "bafy-mae"},
                 "parent" => %{"uri" => mae_uri, "cid" => "bafy-mae"}
               }

        {:ok, %{uri: "at://did:plc:alice/br.blog.quintal.feed.prosa/resp", cid: "bafy-resp"}}
      end)

      assert {:ok, resposta} = Prosas.responder(session, mae, "concordo demais")
      assert resposta.reply_root == mae_uri
      assert resposta.reply_parent == mae_uri
    end

    test "resposta a resposta ancora na raiz da thread", %{session: session} do
      indexa_identidade()

      {:ok, raiz} =
        Prosas.indexar(session.did, %{
          uri: "at://did:plc:alice/place.quintal.feed.prosa/raiz",
          cid: "bafy-raiz",
          value: %{text: "raiz", created_at: "2026-08-01T10:00:00Z"}
        })

      {:ok, mae} =
        Prosas.indexar(session.did, %{
          uri: "at://did:plc:alice/place.quintal.feed.prosa/mae",
          cid: "bafy-mae",
          value: %{
            text: "meio",
            created_at: "2026-08-01T11:00:00Z",
            reply: %{
              root: %{uri: raiz.uri, cid: raiz.cid},
              parent: %{uri: raiz.uri, cid: raiz.cid}
            }
          }
        })

      expect(PDSMock, :create_record, fn _session, "br.blog.quintal.feed.prosa", record ->
        assert record["reply"]["root"]["uri"] == raiz.uri
        assert record["reply"]["parent"]["uri"] == mae.uri
        {:ok, %{uri: "at://did:plc:alice/br.blog.quintal.feed.prosa/neta", cid: "bafy-neta"}}
      end)

      assert {:ok, neta} = Prosas.responder(session, mae, "fundindo a thread")
      assert neta.reply_root == raiz.uri
    end

    test "mãe fora do índice falha em casa", %{session: session} do
      mae = %Prosa{uri: "at://did:plc:sumiu/place.quintal.feed.prosa/x", cid: "c"}

      assert {:error, :mae_fora_do_indice} = Prosas.responder(session, mae, "alô?")
    end
  end

  describe "respostas/2 e pais/1" do
    test "thread cronológica e handle da mãe", %{session: session} do
      indexa_identidade()
      indexa_identidade("did:plc:beto")
      mae_uri = "at://did:plc:alice/place.quintal.feed.prosa/mae"

      {:ok, _} =
        Prosas.indexar(session.did, %{
          uri: mae_uri,
          cid: "bafy",
          value: %{text: "mãe", created_at: "2026-08-01T10:00:00Z"}
        })

      for {texto, hora} <- [{"segunda", "12"}, {"primeira", "11"}] do
        {:ok, _} =
          Prosas.indexar("did:plc:beto", %{
            uri: "at://did:plc:beto/place.quintal.feed.prosa/#{texto}",
            cid: "bafy",
            value: %{
              text: texto,
              created_at: "2026-08-01T#{hora}:00:00Z",
              reply: %{
                root: %{uri: mae_uri, cid: "bafy"},
                parent: %{uri: mae_uri, cid: "bafy"}
              }
            }
          })
      end

      assert ["primeira", "segunda"] == mae_uri |> Prosas.respostas() |> Enum.map(& &1.texto)

      resp_uri = "at://did:plc:beto/place.quintal.feed.prosa/primeira"

      assert Prosas.pais([mae_uri]) == %{
               mae_uri => %{uri: mae_uri, handle: "did:plc:alice", did: "did:plc:alice"}
             }

      assert Prosas.pais([resp_uri]) == %{
               resp_uri => %{uri: resp_uri, handle: "did:plc:beto", did: "did:plc:beto"}
             }

      assert Prosas.pais(["at://did:plc:ninguem/place.quintal.feed.prosa/x"]) == %{}
    end
  end
end
