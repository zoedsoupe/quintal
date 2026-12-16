defmodule QuintalWeb.TemaPlug do
  @moduledoc """
  Estampa o tema do canto no `<html>` do root layout: o preset (papel,
  madrugada, gloss) vira `data-theme` e a cor de acento vira `--acento`
  inline, cascateando para todas as telas (spec 7.2).

  Na página `/canto/:handle` o tema é o do canto visitado, mesmo para
  quem só passa: a casa é do dono, quem visita vê a decoração dele.
  Nas demais telas vale o canto da pessoa logada. Papel não vira
  atributo: é o preset default e a lamparina (`prefers-color-scheme`)
  resolve a noite sozinha. Deslogada fora de canto, nada.
  """

  import Ecto.Query, only: [from: 2]
  import Plug.Conn

  alias Quintal.Repo

  @tinta_escura "#14101c"
  @tinta_clara "#faf6f1"

  def init(opts), do: opts

  def call(conn, _opts) do
    canto =
      case conn.path_info do
        ["canto", handle | _resto] -> canto_pelo_handle(handle)
        _ -> conn |> get_session("quintal_did") |> canto_do_dono()
      end

    conn
    |> assign(:tema, if(canto && canto.tema != "papel", do: canto.tema))
    |> assign(:cor, canto && canto.cor)
  end

  @doc """
  Tinta legível em cima de uma cor de acento customizada (WCAG 2.1).

  Escura sobre acento claro, clara sobre acento escuro. `nil` ou um
  valor fora do formato `#rrggbb` não têm tinta: quem decide é o tema.
  """
  def tinta_no_acento(cor) when is_binary(cor) do
    case Regex.run(~r/\A#([0-9a-fA-F]{6})\z/, cor) do
      [_, hex] ->
        if luminancia(hex) > 0.179, do: @tinta_escura, else: @tinta_clara

      nil ->
        nil
    end
  end

  def tinta_no_acento(_cor), do: nil

  @doc """
  Estilo inline do acento: a cor e, quando é um hex válido, a tinta
  que passa em AA em cima dela. Cor livre (fora do hex) segue sozinha,
  como já era; vazio não gera estilo.
  """
  def estilo_acento(cor) when is_binary(cor) and cor != "" do
    case tinta_no_acento(cor) do
      nil -> "--acento: #{cor}"
      tinta -> "--acento: #{cor}; --tinta-no-acento: #{tinta}"
    end
  end

  def estilo_acento(_cor), do: nil

  defp luminancia(hex) do
    <<r::binary-size(2), g::binary-size(2), b::binary-size(2)>> = hex
    {r, _} = Integer.parse(r, 16)
    {g, _} = Integer.parse(g, 16)
    {b, _} = Integer.parse(b, 16)

    0.2126 * lineariza(r / 255.0) + 0.7152 * lineariza(g / 255.0) + 0.0722 * lineariza(b / 255.0)
  end

  defp lineariza(canal) when canal <= 0.03928, do: canal / 12.92
  defp lineariza(canal), do: :math.pow((canal + 0.055) / 1.055, 2.4)

  # uma query, sem preload: o plug roda em todo request e só precisa de
  # tema e cor (Cantos.get/1 traria a identidade junto, desperdiçada)
  defp canto_pelo_handle(handle) do
    Repo.one(
      from c in Quintal.Canto,
        join: i in Quintal.Identidade,
        on: i.did == c.dono_did,
        where: i.handle == ^handle,
        select: %{tema: c.tema, cor: c.cor}
    )
  end

  defp canto_do_dono(nil), do: nil

  defp canto_do_dono(did) do
    Repo.one(from c in Quintal.Canto, where: c.dono_did == ^did, select: %{tema: c.tema, cor: c.cor})
  end
end
