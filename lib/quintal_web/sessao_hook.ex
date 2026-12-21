defmodule QuintalWeb.SessaoHook do
  @moduledoc """
  Resolve a sessão atproto a partir da sessão http (`session["quintal_did"]`)
  e deixa em `@sessao` para todas as LiveViews do `live_session :quintal`.

  `nil` quando a pessoa está deslogada. O struct da sessão vem do
  `Quintal.Auth.impl().current_session/1`, com refresh proativo por
  trás (spec 8.2): a interface nunca pensa em token.

  A variante `:privado` cobre o caso da sessão expirar no meio da
  navegação: manda a pessoa de volta para a home. A pipeline `:portaria`
  também protege as requisições http das rotas privadas.

  `@destino_ativo` acende o destino certo nas navegações (briefing 3):
  o hook de `handle_params` resolve início, passear, visitas, conta e o
  próprio canto a cada navegação viva. O canto de outra pessoa não
  acende “meu canto”.
  """

  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [put_flash: 3, redirect: 2, attach_hook: 4]

  @privadas [
    QuintalWeb.HomeLive,
    QuintalWeb.BoasVindasLive,
    QuintalWeb.EscreverLive,
    QuintalWeb.VisitasLive,
    QuintalWeb.ContaLive
  ]

  def on_mount(:default, _params, session, socket) do
    {:cont, socket |> assign(:sessao, sessao(session)) |> acompanhar_destino()}
  end

  def on_mount(:privado, _params, session, socket) do
    case sessao_com_status(session) do
      {:ok, sessao} ->
        {:cont, socket |> assign(:sessao, sessao) |> acompanhar_destino()}

      {:error, motivo} ->
        {:halt, redirecionar_para_entrar(socket, session, motivo)}
    end
  end

  def on_mount(:unificado, _params, session, socket) do
    case sessao_com_status(session) do
      {:ok, sessao} ->
        {:cont, socket |> assign(:sessao, sessao) |> acompanhar_destino()}

      {:error, motivo} ->
        if socket.view in @privadas do
          {:halt, redirecionar_para_entrar(socket, session, motivo)}
        else
          {:cont, socket |> assign(:sessao, nil) |> acompanhar_destino()}
        end
    end
  end

  defp acompanhar_destino(socket) do
    socket
    |> assign(:destino_ativo, nil)
    |> attach_hook(:destino_ativo, :handle_params, &atribuir_destino_ativo/3)
  end

  defp atribuir_destino_ativo(params, _uri, socket) do
    {:cont, assign(socket, :destino_ativo, destino_ativo(socket.view, socket.assigns.sessao, params))}
  end

  defp destino_ativo(QuintalWeb.HomeLive, _sessao, _params), do: :inicio
  defp destino_ativo(QuintalWeb.PassearLive, _sessao, _params), do: :passear
  defp destino_ativo(QuintalWeb.VisitasLive, _sessao, _params), do: :visitas
  defp destino_ativo(QuintalWeb.ContaLive, _sessao, _params), do: :conta

  defp destino_ativo(QuintalWeb.CantoLive, sessao, params) do
    handle = sessao && Map.get(sessao, :handle)
    if is_binary(handle) && params["handle"] == handle, do: :canto
  end

  defp destino_ativo(_view, _sessao, _params), do: nil

  defp sessao(session) do
    case sessao_com_status(session) do
      {:ok, sessao} -> sessao
      {:error, _motivo} -> nil
    end
  end

  defp sessao_com_status(session) do
    did = session["quintal_did"] || Application.get_env(:quintal, :dev_identidade)

    with did when is_binary(did) <- did,
         {:ok, sessao} <- Quintal.Auth.impl().current_session(did) do
      {:ok, sessao}
    else
      {:error, motivo} -> {:error, motivo}
      _outro -> {:error, :sem_sessao}
    end
  end

  defp redirecionar_para_entrar(socket, session, motivo) do
    socket =
      case mensagem_de_sessao(session, motivo) do
        nil -> socket
        mensagem -> put_flash(socket, :info, mensagem)
      end

    redirect(socket, to: "/")
  end

  defp mensagem_de_sessao(_session, :reauthorization_required) do
    "sua sessão precisa ser reconectada para liberar as novas permissões de escrita. entre novamente para continuar."
  end

  defp mensagem_de_sessao(session, _motivo) do
    if session["quintal_did"], do: "sua sessão expirou. entre novamente para continuar."
  end
end
