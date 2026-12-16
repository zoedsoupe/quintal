defmodule QuintalWeb.HomeLive do
  @moduledoc """
  O início de quem mora no quintal (briefing 5.2): o composer no topo
  e embaixo o feed cronológico da vizinhança, paginado por cursor, com
  fim declarado. Sem contadores, sem ranqueamento: a vizinhança é sua
  e de mais ninguém.

  Só existe logada, atrás da portaria no live_session `:quintal`.
  Deslogada, a porta de entrada é o `LandingLive` em `/`.
  """

  use QuintalWeb, :live_view

  import QuintalWeb.Formatacao,
    only: [tempo_relativo: 1, trecho: 1, prosa_path: 2, imagens_card: 1, audio_card: 1, avatar_url: 2]

  import QuintalWeb.ProsearForm,
    only: [com_titulo: 2, imagens_dos_anexos: 2, audio_do_anexo: 1, limpa_links: 1, permitir_anexos: 1, erro: 1]

  alias Quintal.Cantos
  alias Quintal.Feed
  alias Quintal.Follows
  alias Quintal.Identidade
  alias Quintal.Prosas
  alias Quintal.Visitas

  require Logger

  @feed_pagina 20

  @impl true
  def mount(_params, _session, socket) do
    sessao = socket.assigns.sessao
    feed = Feed.list(sessao.did, limit: @feed_pagina)
    canto = Cantos.get(sessao.did)

    meu_avatar =
      case Identidade.buscar(sessao.did) do
        {:ok, identidade} -> avatar_url(identidade, canto && canto.avatar)
        _sem_identidade -> nil
      end

    # prosa nova da vizinhança entra no feed sem refresh (o próprio
    # prosear também transmite: a dedupe por uri absorve o eco)
    if connected?(socket), do: Phoenix.PubSub.subscribe(Quintal.PubSub, "prosas")

    {:ok,
     socket
     |> permitir_anexos()
     |> assign(
       handle: sessao.handle,
       novidade: Visitas.novidade?(sessao.did),
       mencoes: Follows.mencoes(sessao.did),
       tipo: "nota",
       feed: feed,
       feed_rolado: false,
       pendentes: [],
       feed_cursor: proxima_pagina(feed),
       meu_avatar: meu_avatar,
       meu_nome: (canto && canto.nome) || sessao.handle,
       pais: %{},
       nomes: %{},
       avatars: %{}
     )
     |> enriquecer(feed)}
  end

  @impl true
  def handle_event("validar", params, socket) do
    # o form precisa de um phx-change para as entradas de upload
    # aparecerem; a validação de verdade (alt em toda imagem) acontece
    # no prosear, antes de qualquer byte sair de casa. o tipo troca no
    # client (CSS :has no radio), mas o assign precisa acompanhar: o
    # render do upload do áudio remarca o radio pelo @tipo e derrubaria
    # o gravador do lero se ele ficasse pra trás
    tipo = params["tipo"]

    socket =
      if tipo in tipos_validos() do
        assign(socket, tipo: tipo)
      else
        socket
      end

    {:noreply, socket}
  end

  def handle_event("remover-imagem", %{"ref" => ref}, socket) do
    {:noreply, cancel_upload(socket, :imagens, ref)}
  end

  def handle_event("prosear", %{"texto" => texto} = params, socket) do
    {texto, tirou?} = texto |> com_titulo(params) |> limpa_links()

    with {:ok, imagens} <- imagens_dos_anexos(socket, params),
         {:ok, audio} <- audio_do_anexo(socket),
         {:ok, prosa} <- Prosas.prosear(socket.assigns.sessao, texto, Map.get(params, "tipo"), imagens, audio) do
      {:noreply,
       socket
       |> put_flash(:info, flash_prosear(tirou?))
       |> update(:feed, &[prosa | &1])
       |> push_event("composer-publicado", %{})}
    else
      {:error, reason} ->
        Logger.warning("[#{__MODULE__}] prosear falhou: #{inspect(reason)}")
        {:noreply, put_flash(socket, :error, erro(reason))}
    end
  end

  def handle_event("apagar", %{"uri" => uri}, socket) do
    case Prosas.apagar(socket.assigns.sessao, uri) do
      :ok ->
        {:noreply, update(socket, :feed, &Enum.reject(&1, fn prosa -> prosa.uri == uri end))}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "ih, algo deu errado. tenta de novo?")}
    end
  end

  def handle_event("mais", _params, socket) do
    pagina = Feed.list(socket.assigns.sessao.did, limit: @feed_pagina, cursor: socket.assigns.feed_cursor)

    {:noreply,
     socket
     |> update(:feed, &(&1 ++ pagina))
     |> assign(feed_cursor: proxima_pagina(pagina))
     |> enriquecer(pagina)}
  end

  def handle_event("feed-rolagem", %{"rolado" => rolado}, socket) do
    {:noreply, assign(socket, feed_rolado: rolado in [true, "true"])}
  end

  def handle_event("mostrar-novas", _params, socket) do
    pendentes = Enum.sort_by(socket.assigns.pendentes, & &1.created_at, {:desc, DateTime})

    {:noreply,
     socket
     |> assign(feed: pendentes ++ socket.assigns.feed, pendentes: [])
     |> enriquecer(pendentes)
     |> push_event("feed-topo", %{})}
  end

  defp flash_prosear(true = _tirou),
    do: "pronto, sua prosa tá no quintal. os links de instagram, tiktok e shorts ficaram de fora, aqui eles não tocam"

  defp flash_prosear(_nao_tirou), do: "pronto, sua prosa tá no quintal"

  @impl true
  def handle_info({:prosa_nova, prosa}, socket) do
    eu = socket.assigns.sessao.did

    cond do
      not entra_ao_vivo?(prosa, socket.assigns) ->
        {:noreply, socket}

      # quem rolou o feed não tem o texto empurrado: a prosa nova
      # espera quieta na pílula até o gesto de mostrar
      prosa.autor_did != eu and socket.assigns.feed_rolado ->
        {:noreply, update(socket, :pendentes, &(&1 ++ [prosa]))}

      true ->
        {:noreply, socket |> update(:feed, &[prosa | &1]) |> enriquecer([prosa])}
    end
  end

  defp entra_ao_vivo?(prosa, assigns) do
    da_vizinhanca?(prosa, assigns.sessao.did) and
      not prosa_conhecida?(prosa, assigns) and
      mais_nova_que_topo?(prosa, assigns.feed)
  end

  defp da_vizinhanca?(prosa, eu) do
    prosa.autor_did == eu or Follows.segue?(eu, prosa.autor_did)
  end

  defp prosa_conhecida?(prosa, assigns) do
    Enum.any?(assigns.feed, &(&1.uri == prosa.uri)) or
      Enum.any?(assigns.pendentes, &(&1.uri == prosa.uri))
  end

  # replay da firehose (reconnect, backfill de follow novo) entrega em
  # lote: prepend cego inverte o lote no topo. prosa mais velha que a
  # cabeça do feed não entra ao vivo, aparece na próxima carga
  defp mais_nova_que_topo?(_prosa, []), do: true

  defp mais_nova_que_topo?(prosa, [head | _]), do: DateTime.compare(prosa.created_at, head.created_at) != :lt

  # Só há próxima página se a atual veio cheia.
  defp proxima_pagina(pagina) do
    if length(pagina) == @feed_pagina do
      pagina |> List.last() |> Feed.cursor()
    end
  end

  # handles das mães, em lote e sem N+1: o card amarra o "em resposta
  # a" das respostas. nomes de exibição na mesma viagem.
  defp enriquecer(socket, feed) do
    pais_uris =
      feed |> Enum.map(& &1.reply_parent) |> Enum.reject(&is_nil/1) |> Enum.uniq()

    dids = feed |> Enum.map(& &1.autor_did) |> Enum.uniq()
    pais = Prosas.pais(pais_uris)
    dids = dids ++ Enum.map(pais, fn {_uri, pai} -> pai.did end)
    nomes = Cantos.nomes(dids)
    pais = Map.new(pais, fn {uri, pai} -> {uri, Map.put(pai, :nome, Map.get(nomes, pai.did, pai.handle))} end)

    socket
    |> update(:pais, &Map.merge(&1, pais))
    |> update(:nomes, &Map.merge(&1, nomes))
    |> update(:avatars, &Map.merge(&1, Cantos.avatars(dids)))
  end

  # o card inline nao tem ensaio: a lista vem da propria UI, nao de uma
  # copia que envelhece
  defp tipos_validos, do: for({v, _r, _p} <- tipos_inline(), do: v)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} sessao={@sessao} novidade={@novidade} ativo={@destino_ativo}>
      <h1 class="sr-only">o quintal de {@handle}</h1>

      <div class="home">
        <%!-- no mobile a escrita é página, nunca overlay: a linha
             colapsada é só a porta pra /prosear. no desktop o card
             inline expande no fluxo do feed --%>
        <.link navigate={~p"/prosear"} class="prosear-atalho">
          <.avatar src={@meu_avatar} initial={@meu_nome} class="prosear-atalho__avatar" />
          <span class="prosear-atalho__placeholder">como foi seu dia?</span>
        </.link>

        <.composer uploads={@uploads} mencoes={@mencoes} tipo={@tipo} />

        <section class="feed" id="feed" phx-hook="FeedNovidade">
          <.vazio
            :if={@feed == []}
            pose={:sentado}
            titulo="por aqui ainda tá quieto. que tal escrever a primeira prosa? ou passear para achar vizinhos."
          >
            <div class="vazio__acoes">
              <.link navigate={~p"/prosear"} class="botao botao--fantasma">
                escrever a primeira prosa
              </.link>
              <.link navigate={~p"/passear"}>passear com o axô</.link>
            </div>
          </.vazio>

          <div :if={@pendentes != []} class="feed__novas-wrap">
            <button type="button" class="feed__novas" phx-click="mostrar-novas">
              novas prosas no quintal ↑
            </button>
          </div>

          <div
            :for={prosa <- @feed}
            class="feed__item"
            data-criado={DateTime.to_iso8601(prosa.created_at)}
          >
            <% {texto, cortou?} = trecho(prosa.texto) %>
            <% handle = handle_de(prosa, @handle) %>
            <% autor = Map.get(@nomes, prosa.autor_did, handle) %>
            <.prosa
              autor={autor}
              canto={handle}
              avatar={avatar_url(prosa.autor, @avatars[prosa.autor_did])}
              data={tempo_relativo(prosa.created_at)}
              datetime={DateTime.to_iso8601(prosa.created_at)}
              texto={texto}
              tipo={prosa.tipo}
              path={prosa_path(prosa.uri, handle)}
              cortou={cortou?}
              em_resposta={prosa.reply_parent && Map.get(@pais, prosa.reply_parent)}
              imagens={imagens_card(prosa)}
              audio={audio_card(prosa)}
            >
              <:acoes :if={prosa.autor_did == @sessao.did}>
                <button
                  type="button"
                  class="icone-botao"
                  phx-click="apagar"
                  phx-value-uri={prosa.uri}
                  data-confirm="apagar essa prosa? ela sai do seu pds também."
                  aria-label="apagar prosa"
                >
                  <Lucideicons.trash_2 aria-hidden="true" />
                </button>
              </:acoes>
            </.prosa>
          </div>

          <p :if={@feed_cursor} class="feed__mais">
            <.botao variante={:sutil} phx-click="mais">mais prosas</.botao>
          </p>

          <p :if={@feed != [] && !@feed_cursor} class="feed__fim">
            você viu tudo do seu quintal por hoje. vai tomar um café.
          </p>
        </section>
      </div>
    </Layouts.app>
    """
  end

  # o handle da prosa: a recém-proseada ainda não tem a identidade
  # carregada, mostra o próprio até o eco da firehose confirmar no
  # índice. nome de exibição é só pra mostrar, nunca entra em url.
  defp handle_de(%{autor: %{handle: handle}}, _eu), do: handle
  defp handle_de(_prosa, eu), do: eu || "eu"
end
