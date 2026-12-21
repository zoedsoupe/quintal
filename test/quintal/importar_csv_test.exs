defmodule Quintal.ImportarCSVTest do
  use Quintal.DataCase, async: false

  alias Quintal.Auth.Sessao
  alias Quintal.Canto
  alias Quintal.ImportarCSV
  alias Quintal.Prosa
  alias Quintal.Repo
  alias Quintal.VisitaEvento

  @did "did:plc:importacao"
  @uri "at://#{@did}/place.quintal.feed.prosa/abc"
  @timestamp "2026-10-21 12:34:56.123456+00"

  test "importa as treze tabelas preservando tipos e conteúdo" do
    directory = export_dir()

    write_table(directory, "identidades", ["did", "handle", "pds_url", "atualizado_em"], [
      [@did, "importacao.test", "https://pds.test", @timestamp]
    ])

    write_table(
      directory,
      "prosas",
      [
        "uri",
        "autor_did",
        "cid",
        "texto",
        "tipo",
        "reply_root",
        "reply_parent",
        "langs",
        "audio_blob",
        "audio_alt",
        "created_at",
        "indexed_at"
      ],
      [
        [
          @uri,
          @did,
          "bafyprosa",
          "olá,\n\"quintal\"",
          "nota",
          nil,
          nil,
          ~s({"pt-BR","en"}),
          nil,
          nil,
          @timestamp,
          @timestamp
        ]
      ]
    )

    write_table(directory, "prosa_imagens", ["prosa_uri", "posicao", "blob", "alt"], [
      [@uri, 0, ~s({"ref":{"$link":"bafyimagem"},"mimeType":"image/png","size":42}), "um axô"]
    ])

    write_table(directory, "recados", ["uri", "autor_did", "subject_did", "texto", "oculto", "created_at"], [
      ["at://#{@did}/place.quintal.canto.recado/abc", @did, @did, "recado", "t", @timestamp]
    ])

    write_table(directory, "depoimentos", ["uri", "autor_did", "subject_did", "texto", "aceito", "created_at"], [
      ["at://#{@did}/place.quintal.canto.depoimento/abc", @did, @did, "depoimento", nil, @timestamp]
    ])

    write_table(directory, "blogrolls", ["dono_did", "items", "updated_at"], [
      [@did, ~s([{"did":"did:plc:cumadi","note":"leitura boa"}]), @timestamp]
    ])

    write_table(
      directory,
      "cantos",
      ["dono_did", "tema", "cor", "blocos", "bio", "links", "updated_at", "nome", "avatar"],
      [
        [
          @did,
          "papel",
          "#aabbcc",
          ~s({"prosas","recados"}),
          "bio",
          ~s([{"titulo":"site","url":"https://example.com"}]),
          @timestamp,
          "canto",
          ~s({"ref":{"$link":"bafyavatar"}})
        ]
      ]
    )

    write_table(directory, "follows", ["seguidor_did", "seguido_did", "uri", "created_at"], [
      [@did, @did, "at://#{@did}/place.quintal.graph.follow/abc", @timestamp]
    ])

    write_table(directory, "visitas_eventos", ["id", "dono_did", "tipo", "ref_uri", "autor_did", "created_at"], [
      [42, @did, "leitura", @uri, @did, @timestamp]
    ])

    write_table(directory, "visitas_lido_em", ["dono_did", "visto_em"], [[@did, @timestamp]])

    write_table(directory, "convites", ["codigo", "criado_por", "usado_por", "criado_em", "usado_em"], [
      ["ABC", @did, nil, @timestamp, nil]
    ])

    write_table(directory, "sessoes", ["did", "blob", "inserted_at", "updated_at"], [
      [@did, "\\x00ff01", @timestamp, @timestamp]
    ])

    write_table(directory, "firehose_cursor", ["id", "cursor"], [[1, 9_876_543]])

    assert {:ok, counts} = ImportarCSV.run(directory)
    assert length(counts) == 13
    assert Enum.all?(counts, fn {_table, count} -> count == 1 end)

    prosa = Repo.get!(Prosa, @uri)
    assert prosa.texto == "olá,\n\"quintal\""
    assert prosa.langs == ["pt-BR", "en"]
    assert prosa.created_at.microsecond == {123_456, 6}

    assert Repo.get!(Sessao, @did).blob == <<0, 255, 1>>
    assert Repo.get!(Canto, @did).blocos == ["prosas", "recados"]
    assert [%{titulo: "site", url: "https://example.com"}] = Repo.get!(Canto, @did).links
    assert Repo.get!(VisitaEvento, 42).created_at.microsecond == {123_456, 6}
  end

  test "uma linha inválida desfaz inclusive as tabelas anteriores" do
    directory = export_dir()

    for table <-
          ~w(identidades prosas prosa_imagens recados depoimentos blogrolls cantos visitas_eventos visitas_lido_em convites sessoes firehose_cursor) do
      File.write!(Path.join(directory, "#{table}.csv"), "id\n")
    end

    File.write!(
      Path.join(directory, "identidades.csv"),
      "did,handle,pds_url,atualizado_em\n\"#{@did}\",\"handle\",\"https://pds.test\",\"#{@timestamp}\"\n"
    )

    File.write!(
      Path.join(directory, "follows.csv"),
      "seguidor_did,seguido_did,uri,created_at\n\"did:plc:inexistente\",\"#{@did}\",\"at://invalido\",\"#{@timestamp}\"\n"
    )

    assert_raise ArgumentError, ~r/follows.csv:2/, fn -> ImportarCSV.run(directory) end
    assert Repo.aggregate(Quintal.Identidade, :count) == 0
  end

  test "reconhece null vazio não entre aspas do COPY CSV e preserva texto vazio" do
    assert [[{"", true}, {"valor", true}], [{"", false}, {"\\N", false}]] =
             ImportarCSV.parse!(~s("","valor"\r\n,\\N))
  end

  defp export_dir do
    directory = Path.join(System.tmp_dir!(), "quintal-import-#{System.unique_integer([:positive])}")
    File.mkdir_p!(directory)
    on_exit(fn -> File.rm_rf!(directory) end)
    directory
  end

  defp write_table(directory, table, headers, rows) do
    content = [headers | rows] |> Enum.map_intersperse("\n", &csv_row/1) |> IO.iodata_to_binary()
    File.write!(Path.join(directory, "#{table}.csv"), content <> "\n")
  end

  defp csv_row(values), do: Enum.map_join(values, ",", &csv_value/1)
  defp csv_value(nil), do: "\\N"
  defp csv_value(value), do: ~s("#{value |> to_string() |> String.replace("\"", "\"\"")}")
end
