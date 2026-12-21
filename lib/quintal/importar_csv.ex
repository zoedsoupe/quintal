defmodule Quintal.ImportarCSV do
  @moduledoc """
  Importa os CSVs produzidos pelo `\\copy` do PostgreSQL para o índice SQLite.

  Cada arquivo usa o nome da tabela e tem cabeçalho. A importação é uma
  transação única, na ordem das foreign keys; qualquer linha inválida cancela
  tudo. Valores JSON, arrays e timestamps passam pelos changesets dos schemas.
  """

  alias Quintal.Auth.Sessao
  alias Quintal.Blogroll
  alias Quintal.Canto
  alias Quintal.Convite
  alias Quintal.Depoimento
  alias Quintal.FirehoseCursor
  alias Quintal.Follow
  alias Quintal.Identidade
  alias Quintal.Prosa
  alias Quintal.ProsaImagem
  alias Quintal.Recado
  alias Quintal.Repo
  alias Quintal.VisitaEvento
  alias Quintal.VisitaLidoEm

  @tables [
    {:identidades, Identidade},
    {:prosas, Prosa},
    {:prosa_imagens, ProsaImagem},
    {:recados, Recado},
    {:depoimentos, Depoimento},
    {:blogrolls, Blogroll},
    {:cantos, Canto},
    {:follows, Follow},
    {:visitas_eventos, VisitaEvento},
    {:visitas_lido_em, VisitaLidoEm},
    {:convites, Convite},
    {:sessoes, Sessao},
    {:firehose_cursor, FirehoseCursor}
  ]

  @doc "Importa um diretório e retorna as contagens por tabela."
  @spec run(Path.t()) :: {:ok, [{atom(), non_neg_integer()}]}
  def run(directory) do
    Repo.transaction(fn ->
      Enum.map(@tables, &import_table!(directory, &1))
    end)
  end

  defp import_table!(directory, {table, schema}) do
    path = Path.join(directory, "#{table}.csv")

    count =
      path
      |> File.read!()
      |> parse!()
      |> rows(path, schema)
      |> Enum.with_index(2)
      |> Enum.reduce(0, fn {attrs, line}, count ->
        insert!(schema, attrs, path, line)
        count + 1
      end)

    {table, count}
  end

  defp rows([headers | records], path, schema) do
    fields = schema.__schema__(:fields)
    columns = Map.new(fields, &{Atom.to_string(&1), &1})
    headers = Enum.map(headers, &elem(&1, 0))

    Enum.map(records, fn record ->
      if length(record) != length(headers) do
        raise ArgumentError, "#{path}: esperava #{length(headers)} colunas, recebeu #{length(record)}"
      end

      headers
      |> Enum.zip(record)
      |> Map.new(fn {header, {value, quoted}} ->
        field = Map.fetch!(columns, header)
        {field, value(field, schema, value, quoted)}
      end)
    end)
  end

  defp rows([], path, _schema), do: raise(ArgumentError, "#{path}: cabeçalho ausente")

  defp insert!(FirehoseCursor, attrs, path, line) do
    %FirehoseCursor{}
    |> Ecto.Changeset.cast(attrs, [:id, :cursor])
    |> insert_changeset!(path, line)
  end

  defp insert!(Sessao, attrs, path, line) do
    %Sessao{}
    |> Sessao.changeset(attrs)
    |> Ecto.Changeset.cast(attrs, [:inserted_at, :updated_at])
    |> insert_changeset!(path, line)
  end

  defp insert!(VisitaEvento, attrs, path, line) do
    %VisitaEvento{}
    |> VisitaEvento.changeset(attrs)
    |> Ecto.Changeset.cast(attrs, [:id])
    |> insert_changeset!(path, line)
  end

  defp insert!(schema, attrs, path, line) do
    schema
    |> struct()
    |> schema.changeset(attrs)
    |> insert_changeset!(path, line)
  end

  defp insert_changeset!(changeset, path, line) do
    Repo.insert!(changeset)
  rescue
    error in [Ecto.InvalidChangesetError, Ecto.ConstraintError] ->
      reraise ArgumentError, "#{path}:#{line}: #{Exception.message(error)}", __STACKTRACE__
  end

  defp value(field, _schema, null, false) when field in [:items, :links] and null in ["", "\\N"], do: []
  defp value(_field, _schema, null, false) when null in ["", "\\N"], do: nil

  defp value(field, schema, value, _quoted) do
    case {field, schema.__schema__(:type, field)} do
      {field, _type} when field in [:items, :links] -> JSON.decode!(value)
      {_field, :map} -> JSON.decode!(value)
      {_field, {:array, :string}} -> parse_array!(value)
      {_field, :binary} -> decode_postgres_binary!(value)
      {_field, :boolean} when value in ["t", "f"] -> value == "t"
      {_field, type} when type in [:utc_datetime, :utc_datetime_usec] -> postgres_datetime(value)
      {_field, _type} -> value
    end
  end

  defp postgres_datetime(value) do
    value
    |> String.replace(" ", "T")
    |> String.replace(~r/([+-]\d{2})(\d{2})$/, "\\1:\\2")
    |> String.replace(~r/([+-]\d{2})$/, "\\1:00")
    |> String.replace(~r/\+00:00$/, "Z")
  end

  defp decode_postgres_binary!("\\x" <> hex) do
    case Base.decode16(hex, case: :mixed) do
      {:ok, binary} -> binary
      :error -> raise ArgumentError, "blob PostgreSQL inválido"
    end
  end

  defp decode_postgres_binary!(_value), do: raise(ArgumentError, "blob PostgreSQL deve começar com \\x")

  defp parse_array!("{}"), do: []

  defp parse_array!("{" <> rest) do
    if !String.ends_with?(rest, "}"), do: raise(ArgumentError, "array PostgreSQL inválido")

    rest
    |> binary_part(0, byte_size(rest) - 1)
    |> array_elements([], [], :unquoted)
    |> Enum.map(fn
      {"NULL", false} -> nil
      {value, _quoted} -> value
    end)
  end

  defp parse_array!(_value), do: raise(ArgumentError, "array PostgreSQL inválido")

  defp array_elements(<<>>, current, acc, :unquoted), do: Enum.reverse([element(current) | acc])

  defp array_elements(<<?,, rest::binary>>, current, acc, :unquoted),
    do: array_elements(rest, [], [element(current) | acc], :unquoted)

  defp array_elements(<<?", rest::binary>>, [], acc, :unquoted), do: array_elements(rest, [], acc, :quoted)

  defp array_elements(<<?\\, char::utf8, rest::binary>>, current, acc, :quoted),
    do: array_elements(rest, [char | current], acc, :quoted)

  defp array_elements(<<?", rest::binary>>, current, acc, :quoted), do: array_elements(rest, current, acc, :after_quote)

  defp array_elements(<<char::utf8, rest::binary>>, current, acc, :quoted),
    do: array_elements(rest, [char | current], acc, :quoted)

  defp array_elements(<<?,, rest::binary>>, current, acc, :after_quote),
    do: array_elements(rest, [], [element(current, true) | acc], :unquoted)

  defp array_elements(<<>>, current, acc, :after_quote), do: Enum.reverse([element(current, true) | acc])

  defp array_elements(<<char::utf8, rest::binary>>, current, acc, :unquoted),
    do: array_elements(rest, [char | current], acc, :unquoted)

  defp array_elements(_rest, _current, _acc, _state), do: raise(ArgumentError, "array PostgreSQL inválido")

  defp element(current, quoted \\ false), do: {current |> Enum.reverse() |> List.to_string(), quoted}

  @doc false
  def parse!(csv) do
    csv
    |> String.replace(~r/(?:\r\n|\n)\z/, "")
    |> csv_records([], [], [], :unquoted, false)
    |> Enum.reverse()
  end

  defp csv_records(<<>>, [], [], [], :unquoted, false), do: []

  defp csv_records(<<>>, field, record, records, state, _quoted) when state in [:unquoted, :after_quote],
    do: [Enum.reverse([csv_field(field, state) | record]) | records]

  defp csv_records(<<?", rest::binary>>, [], record, records, :unquoted, _quoted),
    do: csv_records(rest, [], record, records, :quoted, true)

  defp csv_records(<<?", ?", rest::binary>>, field, record, records, :quoted, quoted),
    do: csv_records(rest, [?" | field], record, records, :quoted, quoted)

  defp csv_records(<<?", rest::binary>>, field, record, records, :quoted, quoted),
    do: csv_records(rest, field, record, records, :after_quote, quoted)

  defp csv_records(<<char::utf8, rest::binary>>, field, record, records, :quoted, quoted),
    do: csv_records(rest, [char | field], record, records, :quoted, quoted)

  defp csv_records(<<?,, rest::binary>>, field, record, records, state, _quoted) when state in [:unquoted, :after_quote],
    do: csv_records(rest, [], [csv_field(field, state) | record], records, :unquoted, false)

  defp csv_records(<<"\r\n", rest::binary>>, field, record, records, state, _quoted)
       when state in [:unquoted, :after_quote],
       do: csv_records(rest, [], [], [Enum.reverse([csv_field(field, state) | record]) | records], :unquoted, false)

  defp csv_records(<<?\n, rest::binary>>, field, record, records, state, _quoted) when state in [:unquoted, :after_quote],
    do: csv_records(rest, [], [], [Enum.reverse([csv_field(field, state) | record]) | records], :unquoted, false)

  defp csv_records(<<char::utf8, rest::binary>>, field, record, records, :unquoted, quoted),
    do: csv_records(rest, [char | field], record, records, :unquoted, quoted)

  defp csv_records(_rest, _field, _record, _records, _state, _quoted), do: raise(ArgumentError, "CSV inválido")

  defp csv_field(field, :after_quote), do: {field |> Enum.reverse() |> List.to_string(), true}
  defp csv_field(field, :unquoted), do: {field |> Enum.reverse() |> List.to_string(), false}
end
