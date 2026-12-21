defmodule Mix.Tasks.Quintal.ImportarCsv do
  @shortdoc "Importa os CSVs do PostgreSQL para o SQLite"

  @moduledoc """
  Importa os treze arquivos `<tabela>.csv` exportados com `psql \\copy`.

      mix quintal.importar_csv /caminho/do/export

  A operação é transacional e deve rodar sobre um banco SQLite vazio e migrado.
  """

  use Mix.Task

  @impl true
  def run([directory]) do
    Mix.Task.run("app.config")
    {:ok, _apps} = Application.ensure_all_started(:ecto_sql)
    {:ok, _repo} = Quintal.Repo.start_link()

    {:ok, counts} = Quintal.ImportarCSV.run(Path.expand(directory))
    Enum.each(counts, fn {table, count} -> Mix.shell().info("#{table}: #{count}") end)
  end

  def run(_args) do
    Mix.raise("uso: mix quintal.importar_csv /caminho/do/export")
  end
end
