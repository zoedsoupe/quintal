defmodule QuintalWeb.ProsaLive do
  @moduledoc """
  A página de leitura de uma prosa: a medida de 68ch, fraunces e nada na
  tela além da prosa e do essencial (spec 7.3, "a página de leitura é o
  produto"). Notas curtas também abrem aqui, mas é nas crônicas e
  ensaios que a página paga o clique do "continuar lendo".

  Abaixo da prosa, uma hairline e a thread (briefing 5.4): respostas em
  ordem cronológica, no mesmo formato de card do feed, e no fim um
  composer de resposta. Resposta não é comentário: é uma prosa com
  `reply`, e clicar nela abre a página dela.

  O "li até aqui" é uma visita de leitura: nunca rastreamos leitura, a
  visita nasce do gesto do leitor.
  """

  use QuintalWeb, :live_view

  import Ecto.Query, only: [from: 2]

  import QuintalWeb.Formatacao,
    only: [
      tempo_relativo: 1,
      prosa_path: 2,
      imagens_card: 1,
      audio_card: 1,
      avatar_url: 2,
      primeira_frase: 1
    ]

  import QuintalWeb.ProsearForm, only: [limpa_links: 1, audio_do_anexo: 1, permitir_anexos: 1, erro: 1]

  alias Quintal.Cantos
  alias Quintal.Collections
  alias Quintal.Follows
  alias Quintal.Identidade
  alias Quintal.Prosa
  alias Quintal.Prosas
  alias Quintal.Repo
  alias Quintal.Visitas
  alias QuintalWeb.Markdown

  require Logger

  @impl true
  def mount(%{"handle" => handle, "rkey" => rkey}, _session, socket) do
    sessao = socket.assigns.sessao
    dados = dados_leitura(handle, rkey)

    {:ok,
     socket
     |> permitir_anexos()
     |> assign(assigns_iniciais(sessao, handle, dados))}
  end

  defp dados_leitura(handle, rkey) do
    prosa = buscar_prosa(handle, rkey)
    canto = canto_da_prosa(prosa, handle)
    thread = thread_da_prosa(prosa)
    mae = buscar_mae(prosa)
    dids = dids_da_thread(prosa, mae, thread)

    %{
      prosa: prosa,
      canto: canto,
      canto_encontrado?: canto_encontrado?(prosa, handle),
      thread: thread,
      mae: mae,
      dids: dids
    }
  end

  defp canto_da_prosa(%Prosa{autor_did: did}, _handle), do: Cantos.get(did)
  defp canto_da_prosa(nil, handle), do: canto_pelo_handle(handle)

  defp canto_encontrado?(%Prosa{}, _handle), do: true
  defp canto_encontrado?(nil, handle), do: not is_nil(Repo.get_by(Identidade, handle: handle))

  defp thread_da_prosa(nil), do: []
  defp thread_da_prosa(%Prosa{uri: uri}), do: Prosas.respostas(uri)

  defp dids_da_thread(prosa, mae, thread) do
    Enum.reject(
      [prosa && prosa.autor_did, mae && mae.autor_did | Enum.map(thread, & &1.autor_did)],
      &is_nil/1
    )
  end

  defp assigns_iniciais(sessao, handle, dados) do
    %{
      novidade: novidade(sessao),
      handle: handle,
      canto_encontrado?: dados.canto_encontrado?,
      prosa: dados.prosa,
      imagens: imagens(dados.prosa),
      audio: audio(dados.prosa),
      mae: dados.mae,
      thread: dados.thread,
      tipo: "nota",
      nomes: Cantos.nomes(dados.dids),
      avatars: Cantos.avatars(dados.dids),
      mencoes: mencoes(sessao),
      visita_deixada: visita_deixada?(dados.prosa, sessao),
      tema_canto: tema_canto(dados.canto),
      cor_canto: dados.canto && dados.canto.cor,
      page_title: titulo(dados.prosa, handle)
    }
  end

  defp novidade(nil), do: nil
  defp novidade(sessao), do: Visitas.novidade?(sessao.did)

  defp imagens(nil), do: nil
  defp imagens(prosa), do: imagens_card(prosa)

  defp audio(nil), do: nil
  defp audio(prosa), do: audio_card(prosa)

  defp mencoes(nil), do: []
  defp mencoes(sessao), do: Follows.mencoes(sessao.did)

  defp tema_canto(nil), do: "papel"
  defp tema_canto(canto), do: canto.tema || "papel"

  # o título da aba precisa dizer qual prosa é, não só de quem é: 400
  # prosas com o mesmo rótulo viram 400 abas indistintas. lero não tem
  # texto, então ele cai no rótulo do tipo.
  defp titulo(%Prosa{texto: ""}, _handle), do: "lero"
  defp titulo(%Prosa{texto: texto}, handle), do: "#{markdown_liso(texto)} · #{handle}"
  defp titulo(_prosa, _handle), do: "prosa não encontrada"

  defp markdown_liso(texto), do: texto |> primeira_frase() |> String.replace(~r/[*_`>\[\]#]/u, "")

  defp buscar_prosa(handle, rkey) do
    with %Identidade{did: did} <- Repo.one(from i in Identidade, where: i.handle == ^handle),
         %Prosa{} = prosa <- buscar_prosa_por_rkey(did, rkey) do
      Repo.preload(prosa, [:autor, :imagens])
    else
      _nao_achou -> nil
    end
  end

  defp buscar_prosa_por_rkey(did, rkey) do
    :prosa
    |> Collections.all()
    |> Enum.reverse()
    |> Enum.map(&"at://#{did}/#{&1}/#{rkey}")
    |> Enum.find_value(&Repo.get(Prosa, &1))
  end

  defp canto_pelo_handle(handle) do
    case Repo.one(from i in Identidade, where: i.handle == ^handle, select: i.did) do
      nil -> nil
      did -> Cantos.get(did)
    end
  end

  defp buscar_mae(%Prosa{reply_parent: parent}) when is_binary(parent) do
    Prosa |> Repo.get(parent) |> Repo.preload(:autor)
  end

  defp buscar_mae(_prosa), do: nil

  @impl true
  def handle_event(event, _params, %{assigns: %{sessao: nil}} = socket)
      when event in ["deixar_visita", "remover-audio", "responder", "apagar"], do: exigir_sessao(socket)

  def handle_event("deixar_visita", _params, socket) do
    %{prosa: prosa, sessao: sessao} = socket.assigns

    case Visitas.registrar(prosa.autor_did, "leitura", prosa.uri, sessao.did) do
      :ok ->
        {:noreply, assign(socket, visita_deixada: true)}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "ih, algo deu errado. tenta de novo?")}
    end
  end

  def handle_event("validar", params, socket) do
    # o phx-change existe pro tipo da resposta trocar no server junto
    # com o client (CSS :has no radio): um re-render futuro remarca o
    # radio pelo @tipo
    tipo = params["tipo"]

    socket =
      if tipo in tipos_validos() do
        assign(socket, tipo: tipo)
      else
        socket
      end

    {:noreply, socket}
  end

  def handle_event("remover-audio", %{"ref" => ref}, socket) do
    {:noreply, cancel_upload(socket, :audio, ref)}
  end

  def handle_event("responder", %{"texto" => texto} = params, socket) do
    {texto, tirou?} = limpa_links(texto)

    with {:ok, audio} <- audio_do_anexo(socket),
         {:ok, resposta} <-
           Prosas.responder(socket.assigns.sessao, socket.assigns.prosa, texto, Map.get(params, "tipo"), audio) do
      {:noreply,
       socket
       |> put_flash(:info, flash_resposta(tirou?))
       |> update(:thread, &(&1 ++ [resposta]))
       |> update(:nomes, &Map.merge(&1, Cantos.nomes([resposta.autor_did])))
       |> update(:avatars, &Map.merge(&1, Cantos.avatars([resposta.autor_did])))
       |> push_event("composer-publicado", %{})}
    else
      {:error, reason} ->
        Logger.warning("[#{__MODULE__}] responder falhou: #{inspect(reason)}")
        {:noreply, put_flash(socket, :error, erro(reason))}
    end
  end

  def handle_event("apagar", %{"uri" => uri}, socket) do
    case Prosas.apagar(socket.assigns.sessao, uri) do
      :ok ->
        if uri == socket.assigns.prosa.uri do
          {:noreply, push_navigate(socket, to: ~p"/canto/#{socket.assigns.handle}")}
        else
          {:noreply, update(socket, :thread, &Enum.reject(&1, fn prosa -> prosa.uri == uri end))}
        end

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "ih, algo deu errado. tenta de novo?")}
    end
  end

  defp flash_resposta(true = _tirou),
    do: "pronto, sua prosa tá no quintal. os links de instagram, tiktok e shorts ficaram de fora, aqui eles não tocam"

  defp flash_resposta(_nao_tirou), do: "pronto, sua prosa tá no quintal"

  # nunca rastreamos leitura: a visita nasce do gesto do leitor
  defp visita_deixada?(%Prosa{uri: uri}, %{did: did}), do: Visitas.leitura_marcada?(uri, did)
  defp visita_deixada?(_prosa, _sessao), do: false

  defp exigir_sessao(socket) do
    {:noreply, socket |> put_flash(:info, "entre para prosear") |> redirect(to: "/")}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} sessao={@sessao} novidade={@novidade}>
      <h1 class="sr-only">{@page_title}</h1>

      <div
        class="canto-tema"
        data-theme={if @tema_canto != "papel", do: @tema_canto}
        style={@cor_canto && "--acento: #{@cor_canto}"}
        phx-hook="TemaCanto"
        id="canto-tema"
      >
        <.vazio
          :if={!@prosa}
          pose={:lupa}
          titulo="o axô procurou, procurou... e não achou essa prosa"
        >
          <.link
            navigate={
              if @sessao,
                do: ~p"/inicio",
                else: if(@canto_encontrado?, do: ~p"/canto/#{@handle}", else: ~p"/passear")
            }
            class="botao botao--fantasma"
          >
            {if @sessao,
              do: "voltar pro início",
              else: if(@canto_encontrado?, do: "voltar pro canto", else: "passear pelo quintal")}
          </.link>
        </.vazio>

        <article :if={@prosa} class="prosa-pagina">
          <.link
            navigate={if @sessao, do: ~p"/inicio", else: ~p"/canto/#{@handle}"}
            class="prosa-pagina__voltar"
          >
            ← voltar
          </.link>
          <.link
            :if={@mae}
            navigate={prosa_path(@mae.uri, @mae.autor.handle)}
            class="prosa-pagina__mae"
          >
            em resposta a {Map.get(@nomes, @mae.autor_did, @mae.autor.handle)}
          </.link>
          <header class="prosa-pagina__meta">
            <.avatar
              src={avatar_url(@prosa.autor, @avatars[@prosa.autor_did])}
              initial={Map.get(@nomes, @prosa.autor_did, @handle)}
            />
            <.link navigate={~p"/canto/#{@handle}"} class="prosa-pagina__autor">
              {Map.get(@nomes, @prosa.autor_did, @handle)}
            </.link>
            <time datetime={DateTime.to_iso8601(@prosa.created_at)}>
              {tempo_relativo(@prosa.created_at)}
            </time>
            <span :if={@sessao && @prosa.autor_did == @sessao.did} class="prosa-pagina__acoes">
              <%!-- lero não tem texto: editar e copiar não fazem sentido --%>
              <.link
                :if={@prosa.tipo != "lero"}
                navigate={"/prosear?editar=#{URI.encode_www_form(@prosa.uri)}"}
              >
                editar
              </.link>
              <button
                :if={@prosa.tipo != "lero"}
                type="button"
                phx-click={JS.dispatch("quintal:copiar", detail: %{texto: @prosa.texto})}
              >
                copiar
              </button>
            </span>
          </header>

          <div class="prosa-pagina__texto">
            {Markdown.render(@prosa.texto)}
          </div>

          <div :if={@imagens != []} class="prosa-pagina__imagens">
            <img :for={img <- @imagens} src={img.src} alt={img.alt} loading="lazy" />
          </div>

          <div :if={@audio} class="prosa-pagina__audio">
            <.audio_player audio={@audio} />
          </div>

          <footer class="prosa-pagina__rodape">
            <span :if={@visita_deixada} class="rodape__visita">visita deixada</span>
            <.botao
              :if={pode_visitar?(@sessao, @prosa) && !@visita_deixada}
              variante={:sutil}
              phx-click="deixar_visita"
            >
              li até aqui
            </.botao>
          </footer>
        </article>

        <section :if={@prosa} class="thread" aria-label="respostas">
          <.prosa
            :for={resposta <- @thread}
            autor={Map.get(@nomes, resposta.autor_did, resposta.autor.handle)}
            canto={resposta.autor.handle}
            avatar={avatar_url(resposta.autor, @avatars[resposta.autor_did])}
            data={tempo_relativo(resposta.created_at)}
            datetime={DateTime.to_iso8601(resposta.created_at)}
            texto={resposta.texto}
            tipo={resposta.tipo}
            path={prosa_path(resposta.uri, resposta.autor.handle)}
            imagens={imagens_card(resposta)}
            audio={audio_card(resposta)}
          >
            <:acoes :if={@sessao && resposta.autor_did == @sessao.did}>
              <.link
                :if={resposta.tipo != "lero"}
                navigate={"/prosear?editar=#{URI.encode_www_form(resposta.uri)}"}
                class="icone-botao"
                aria-label="editar prosa"
              >
                <Lucideicons.pencil aria-hidden="true" />
              </.link>
              <button
                type="button"
                class="icone-botao"
                phx-click="apagar"
                phx-value-uri={resposta.uri}
                data-confirm="apagar essa prosa? ela sai do seu pds também."
                aria-label="apagar prosa"
              >
                <Lucideicons.trash_2 aria-hidden="true" />
              </button>
            </:acoes>
          </.prosa>

          <%!-- no mobile a resposta é página (/prosear?reply=), com a
             mãe à vista; no desktop o form inline cresce no fluxo --%>
          <.link
            :if={@sessao}
            navigate={"/prosear?reply=#{URI.encode_www_form(@prosa.uri)}"}
            class="prosear-atalho thread__responder"
          >
            <span class="prosear-atalho__placeholder">responder com uma prosa...</span>
          </.link>
          <p :if={!@sessao} class="thread__responder">
            <.link navigate={~p"/"}>entre para responder</.link>
          </p>

          <form
            :if={@sessao}
            id="responder"
            phx-submit="responder"
            phx-change="validar"
            phx-hook="Composer"
            class="prosear thread__responder"
            data-modo="resposta"
            data-tipo={@tipo}
            data-rascunho={"quintal:rascunho:responder:#{@prosa.uri}"}
            data-mencoes={@mencoes != [] && JSON.encode!(@mencoes)}
          >
            <%!-- resposta é prosa com reply: todos os tipos, inclusive
               lero (a resposta falada, com gravador no lugar do texto) --%>
            <div class="prosear__topo">
              <div class="prosear__topo-interno">
                <div class="prosear__tipos" role="radiogroup" aria-label="tipo da prosa">
                  <label :for={{valor, rotulo, placeholder} <- tipos_inline()}>
                    <input
                      type="radio"
                      name="tipo"
                      value={valor}
                      checked={valor == @tipo}
                      data-placeholder={placeholder}
                    />
                    {rotulo}
                  </label>
                </div>
                <.md_ferramentas />
              </div>
            </div>

            <.campo
              name="texto"
              area
              aria-label="responder com uma prosa"
              placeholder={placeholder_tipo(@tipo)}
              rows="1"
              maxlength="10000"
              required={@tipo != "lero"}
              phx-debounce="blur"
            />
            <.lero_gravador uploads={@uploads} />

            <div :if={@uploads.audio.entries != []} class="prosear__anexos">
              <.anexos uploads={@uploads} />
            </div>
            <div class="prosear__rodape">
              <div class="prosear__ferramentas">
                <span class="prosear__atalho" aria-hidden="true">ctrl+enter pra responder</span>
                <.botao type="submit">responder</.botao>
              </div>
            </div>
          </form>

          <footer class="rodape">
            <.link navigate={~p"/canto/#{@handle}"}>
              mais prosas de {Map.get(@nomes, @prosa.autor_did, @handle)}
            </.link>
          </footer>
        </section>
      </div>
    </Layouts.app>
    """
  end

  defp tipos_validos, do: for({v, _r, _p} <- tipos(), do: v)

  defp pode_visitar?(%{did: did}, %Prosa{autor_did: autor_did}), do: did != autor_did
  defp pode_visitar?(_sessao, _prosa), do: false

  # o placeholder acompanha o tipo marcado (o server re-renderiza no
  # validar e o morph resetaria o atributo pro valor estático)
  defp placeholder_tipo(tipo) do
    case Enum.find(tipos(), fn {valor, _rotulo, _ph} -> valor == tipo end) do
      {"nota", _rotulo, _placeholder} -> "responder com uma prosa..."
      {_valor, _rotulo, placeholder} -> placeholder
      nil -> "responder com uma prosa..."
    end
  end
end
