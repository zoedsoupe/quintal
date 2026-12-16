defmodule QuintalWeb.BoasVindasLive do
  @moduledoc """
  O onboarding depois do primeiro acesso (briefing 5.7): do código ao
  primeiro canto sem formulário cansativo. O passo 1 (o convite) mora no
  `ConviteLive`, antes do oauth; aqui ficam os passos que precisam de
  sessão, porque arrumar o canto é escrita no pds.

  Passo 2, seu canto: o nome de exibição (só aparece no quintal, o
  handle segue sendo o endereço oficial) e a bio de uma linha, ambos
  opcionais. Passo 3, o tema: os três presets como swatches visuais,
  escolha com um toque, e o "entrar no quintal" cai na home com o
  composer esperando. Sem tour, sem tooltip em sequência: o produto é
  pequeno o suficiente para se explicar sozinho.
  """

  use QuintalWeb, :live_view

  alias Quintal.Cantos

  # swatches grandes do onboarding: mesma paleta do modo arrumar
  @presets [
    {"papel", %{fundo: "#faf6f1", acento: "#7663ab", tinta: "#2e2833"}},
    {"madrugada", %{fundo: "#14101c", acento: "#b9a7e0", tinta: "#ece6f2"}},
    {"gloss", %{fundo: "#fff5fa", acento: "#dc006b", tinta: "#3d2b3a"}}
  ]

  @impl true
  def mount(_params, _session, socket) do
    canto = Cantos.get(socket.assigns.sessao.did)
    novidade = Quintal.Visitas.novidade?(socket.assigns.sessao.did)

    {:ok,
     assign(socket,
       page_title: "boas vindas",
       novidade: novidade,
       passo: :canto,
       tema: (canto && canto.tema) || "papel",
       nome: (canto && canto.nome) || "",
       bio: (canto && canto.bio) || ""
     )}
  end

  @impl true
  def handle_event("guardar_canto", params, socket) do
    nome = Map.get(params, "nome", socket.assigns.nome)
    bio = Map.get(params, "bio", socket.assigns.bio)

    attrs =
      %{nome: nome, bio: bio}
      |> Enum.reject(fn {_chave, valor} -> String.trim(valor || "") == "" end)
      |> Map.new()

    socket = assign(socket, nome: nome, bio: bio)

    case Cantos.arrumar(socket.assigns.sessao, attrs) do
      {:ok, _canto} ->
        {:noreply, assign(socket, passo: :tema)}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "não consegui guardar isso. tenta de novo ou segue e a gente arruma depois")}
    end
  end

  def handle_event("voltar", _params, socket) do
    {:noreply, assign(socket, passo: :canto)}
  end

  def handle_event("pular", _params, socket) do
    {:noreply, assign(socket, passo: :tema)}
  end

  def handle_event("tema", %{"tema" => tema}, socket) do
    case Cantos.arrumar(socket.assigns.sessao, %{tema: tema}) do
      {:ok, canto} ->
        {:noreply,
         socket
         |> assign(tema: canto.tema)
         |> push_event("aplicar-tema", %{tema: canto.tema, cor: canto.cor})}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "ih, algo deu errado. tenta de novo?")}
    end
  end

  def handle_event("entrar", _params, socket) do
    {:noreply, push_navigate(socket, to: ~p"/inicio")}
  end

  defp presets, do: @presets

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} sessao={@sessao} novidade={@novidade}>
      <div :if={@passo == :canto} class="boas-vindas-onboarding">
        <p class="boas-vindas-onboarding__passo" aria-label="etapa 1 de 2">1 de 2</p>
        <h1>seu canto</h1>
        <p class="boas-vindas-onboarding__linha">
          um nome pra sua casa e uma linha sobre você, pra quem passar saber quem mora aqui.
          os dois opcionais, dá pra mudar depois. o nome só aparece no quintal:
          teu handle continua sendo teu endereço oficial.
        </p>

        <form
          phx-submit="guardar_canto"
          id="boas-vindas-onboarding__form"
          phx-hook="MdToolbar"
          class="boas-vindas-onboarding__form"
        >
          <.campo
            name="nome"
            label="nome do canto"
            placeholder="quintal da zoey"
            value={@nome}
            maxlength="60"
            autofocus
          />
          <.campo
            name="bio"
            area
            label="bio de uma linha"
            placeholder="escrevo sobre plantas, código e domingos"
            value={@bio}
            rows="2"
            maxlength="500"
          />
          <.md_ferramentas />
          <div class="boas-vindas-onboarding__acoes">
            <.botao type="submit">guardar e continuar</.botao>
            <.botao variante={:sutil} type="button" phx-click="pular">pular</.botao>
          </div>
        </form>
      </div>

      <div :if={@passo == :tema} class="boas-vindas-onboarding">
        <p class="boas-vindas-onboarding__passo" aria-label="etapa 2 de 2">2 de 2</p>
        <h1>a cara do seu canto</h1>
        <p class="boas-vindas-onboarding__linha">
          três jeitos de arrumar a casa. dá pra trocar quando quiser.
        </p>

        <div class="tema-opcoes" role="group" aria-label="tema do canto">
          <button
            :for={{tema, preset} <- presets()}
            type="button"
            class={["tema-opcao", @tema == tema && "tema-opcao--selecionado"]}
            style={"background: #{preset.fundo}"}
            phx-click="tema"
            phx-value-tema={tema}
            aria-pressed={@tema == tema}
          >
            <span class="tema-opcao__linha" style={"background: #{preset.tinta}"}></span>
            <span
              class="tema-opcao__linha tema-opcao__linha--curta"
              style={"background: #{preset.tinta}"}
            ></span>
            <span class="tema-opcao__pill" style={"background: #{preset.acento}"}></span>
            <span class="tema-opcao__nome" style={"color: #{preset.tinta}"}>{tema}</span>
          </button>
        </div>

        <div class="boas-vindas-onboarding__acoes boas-vindas-onboarding__acoes--tema">
          <.botao phx-click="entrar">entrar no quintal</.botao>
          <.botao variante={:sutil} type="button" phx-click="voltar">voltar</.botao>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
