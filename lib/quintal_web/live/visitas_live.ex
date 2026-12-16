defmodule QuintalWeb.VisitasLive do
  @moduledoc """
  A página visitas (briefing 5.5): "alguém passou por aqui?" sem
  ansiedade.

  Uma linha de resumo desde a última passada, os eventos agrupados por
  dia com cabeçalhos em sussurro, e os depoimentos pendentes com
  aceitar e deixar quieto inline. O resumo zera a cada visita e não
  existe contador permanente: a página é um registro de carinho, não
  uma caixa de entrada com dívidas.
  """

  use QuintalWeb, :live_view

  import QuintalWeb.Formatacao, only: [avatar_url: 2, tempo_relativo: 1, prosa_path: 2]

  alias Quintal.Cantos
  alias Quintal.Depoimentos
  alias Quintal.Visitas

  @meses ~w(janeiro fevereiro março abril maio junho julho agosto setembro outubro novembro dezembro)

  @impl true
  def mount(_params, _session, socket) do
    case socket.assigns.sessao do
      nil ->
        {:ok, redirect(socket, to: ~p"/")}

      sessao ->
        did = sessao.did
        resumo = Visitas.resumo(did)
        eventos = Visitas.eventos_desde_ultima(did)
        # o corte de "já vistas" é o mesmo de eventos_desde_ultima/1:
        # carregamos antes de marcar_lido/1 subir a marca.
        anteriores = Visitas.eventos_anteriores(did)
        pendentes = Depoimentos.pendentes(did)
        if connected?(socket), do: Visitas.marcar_lido(did)
        uris_pendentes = MapSet.new(pendentes, & &1.uri)

        eventos = filtrar_pendentes(eventos, uris_pendentes)
        anteriores = filtrar_pendentes(anteriores, uris_pendentes)

        dids = Enum.uniq(Enum.map(eventos ++ anteriores ++ pendentes, & &1.autor_did))

        {:ok,
         assign(socket,
           page_title: "visitas",
           novidade: false,
           resumo: resumo,
           dias: agrupar_por_dia(eventos),
           dias_anteriores: agrupar_por_dia(anteriores),
           pendentes: pendentes,
           avatars: Cantos.avatars(dids),
           nomes: Cantos.nomes(dids),
           vazia: zerado?(resumo) && pendentes == []
         )}
    end
  end

  @impl true
  def handle_event("aceitar", %{"uri" => uri}, socket) do
    case Depoimentos.aceitar(socket.assigns.sessao, uri) do
      {:ok, _depoimento} ->
        {:noreply,
         socket
         |> put_flash(:info, "depoimento pendurado na parede do seu canto")
         |> atualizar_pendentes(uri)}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "ih, algo deu errado. tenta de novo?")}
    end
  end

  def handle_event("deixar_quieto", %{"uri" => uri}, socket) do
    case Depoimentos.deixar_quieto(socket.assigns.sessao, uri) do
      {:ok, _depoimento} ->
        {:noreply, atualizar_pendentes(socket, uri)}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "ih, algo deu errado. tenta de novo?")}
    end
  end

  defp atualizar_pendentes(socket, uri) do
    pendentes = Enum.reject(socket.assigns.pendentes, &(&1.uri == uri))

    assign(socket,
      pendentes: pendentes,
      vazia: zerado?(socket.assigns.resumo) && pendentes == []
    )
  end

  defp zerado?(resumo) do
    resumo.recado == 0 && resumo.resposta == 0 && resumo.novo_leitor == 0 &&
      resumo.depoimento == 0 && resumo.leitura == 0 && resumo.mencao == 0
  end

  defp filtrar_pendentes(eventos, uris_pendentes) do
    Enum.reject(eventos, fn evento ->
      to_string(evento.tipo) == "depoimento" and MapSet.member?(uris_pendentes, evento.ref_uri)
    end)
  end

  # agrupamento por dia, cabeçalhos em sussurro: "hoje", "ontem", "12 de agosto"
  defp agrupar_por_dia(eventos) do
    hoje = Date.utc_today()

    eventos
    |> Enum.group_by(fn evento -> DateTime.to_date(evento.created_at) end)
    |> Enum.sort_by(fn {dia, _eventos} -> dia end, {:desc, Date})
    |> Enum.map(fn {dia, eventos} -> {rotulo_dia(dia, hoje), eventos} end)
  end

  defp rotulo_dia(dia, hoje) do
    cond do
      dia == hoje -> "hoje"
      dia == Date.add(hoje, -1) -> "ontem"
      true -> "#{dia.day} de #{Enum.at(@meses, dia.month - 1)}"
    end
  end

  # a linha de resumo: só as partes com movimento, no plural certo
  defp linha_resumo(resumo) do
    [
      contagem(resumo.recado, "recado", "recados"),
      contagem(resumo.resposta, "resposta", "respostas"),
      contagem(resumo.mencao, "menção", "menções"),
      contagem(resumo.leitura, "prosa lida", "prosas lidas"),
      leitores(resumo.novo_leitor),
      contagem(resumo.depoimento, "depoimento", "depoimentos")
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(", ")
  end

  defp contagem(0, _singular, _plural), do: nil
  defp contagem(1, singular, _plural), do: "1 #{singular}"
  defp contagem(n, _singular, plural), do: "#{n} #{plural}"

  defp leitores(0), do: nil
  defp leitores(1), do: "1 vizinho novo te lendo"
  defp leitores(n), do: "#{n} vizinhos novos te lendo"

  # o destino do evento: resposta abre a prosa resposta (que carrega o
  # fio pra mãe), menção abre a prosa onde o nome apareceu, leitura
  # abre a prosa lida. recado, depoimento e novo leitor já resolvem no
  # canto de quem passou.
  defp path_evento(evento, meu_handle) do
    case to_string(evento.tipo) do
      "resposta" -> prosa_path(evento.ref_uri, evento.autor.handle)
      "mencao" -> prosa_path(evento.ref_uri, evento.autor.handle)
      "leitura" -> prosa_path(evento.ref_uri, meu_handle)
      tipo when tipo in ["recado", "depoimento"] -> ~p"/canto/#{meu_handle}"
      _outro -> nil
    end
  end

  # linha única por evento (briefing 4.6)
  defp frase_evento(tipo) do
    case to_string(tipo) do
      "recado" -> "deixou um recado"
      "resposta" -> "respondeu sua prosa"
      "mencao" -> "falou de você numa prosa"
      "leitura" -> "leu sua prosa"
      "novo_leitor" -> "começou a ler seu canto"
      "depoimento" -> "te deixou um depoimento"
      _outro -> "passou pelo seu canto"
    end
  end

  # o ícone discreto de cada tipo de visita
  attr :tipo, :string, required: true

  defp icone_evento(assigns) do
    ~H"""
    <%= case to_string(@tipo) do %>
      <% "recado" -> %>
        <Lucideicons.message_square aria-hidden="true" />
      <% "resposta" -> %>
        <Lucideicons.corner_down_right aria-hidden="true" />
      <% "mencao" -> %>
        <Lucideicons.at_sign aria-hidden="true" />
      <% "leitura" -> %>
        <Lucideicons.book_open aria-hidden="true" />
      <% "novo_leitor" -> %>
        <Lucideicons.sprout aria-hidden="true" />
      <% "depoimento" -> %>
        <Lucideicons.heart_handshake aria-hidden="true" />
      <% _outro -> %>
        <Lucideicons.footprints aria-hidden="true" />
    <% end %>
    """
  end

  # cada visita é uma linha app-native: avatar pequeno, ícone do tipo,
  # nome + frase e o tempo em sussurro à direita.
  attr :dia, :string, required: true
  attr :eventos, :list, required: true
  attr :avatars, :map, required: true
  attr :nomes, :map, required: true
  attr :handle, :string, required: true

  defp grupo_visitas(assigns) do
    ~H"""
    <section class="visitas__grupo">
      <h2 class="visitas__dia">{@dia}</h2>
      <ul class="visitas__lista">
        <li :for={evento <- @eventos} class="visitas__linha">
          <.link
            navigate={~p"/canto/#{evento.autor.handle}"}
            class="visitas__quem"
            aria-label={"canto de #{Map.get(@nomes, evento.autor_did) || evento.autor.handle}"}
          >
            <.avatar
              src={avatar_url(evento.autor, Map.get(@avatars, evento.autor_did))}
              initial={Map.get(@nomes, evento.autor_did) || evento.autor.handle}
              class="visitas__avatar"
            />
          </.link>
          <span class="visitas__icone"><.icone_evento tipo={evento.tipo} /></span>
          <span class="visitas__texto">
            <.link navigate={~p"/canto/#{evento.autor.handle}"} class="visitas__nome">
              {Map.get(@nomes, evento.autor_did) || evento.autor.handle}
            </.link>
            {" "}
            <% path = path_evento(evento, @handle) %>
            <.link :if={path} navigate={path} class="visitas__evento">
              {frase_evento(evento.tipo)}
            </.link>
            <span :if={!path}>{frase_evento(evento.tipo)}</span>
          </span>
          <time class="visitas__quando" datetime={DateTime.to_iso8601(evento.created_at)}>
            {tempo_relativo(evento.created_at)}
          </time>
        </li>
      </ul>
    </section>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} sessao={@sessao} novidade={@novidade} ativo={@destino_ativo}>
      <div class="visitas">
        <h1>visitas</h1>

        <.vazio
          :if={@vazia}
          pose={:dormindo}
          titulo="ninguém passou por aqui desde sua última visita. aproveita o silêncio."
        >
          <.link navigate={~p"/passear"} class="botao botao--fantasma">passear com o axô</.link>
        </.vazio>

        <div :if={!@vazia}>
          <p :if={linha_resumo(@resumo) != ""} class="visitas__resumo">{linha_resumo(@resumo)}</p>

          <section :if={@pendentes != []} class="visitas__pendentes">
            <div
              :for={depoimento <- @pendentes}
              id={"pendente-#{:erlang.phash2(depoimento.uri)}"}
              class="visita-pendente"
            >
              <header class="visita-pendente__cabecalho">
                <.avatar
                  src={avatar_url(depoimento.autor, Map.get(@avatars, depoimento.autor_did))}
                  initial={Map.get(@nomes, depoimento.autor_did) || depoimento.autor.handle}
                />
                <div class="visita-pendente__quem">
                  <.link
                    navigate={~p"/canto/#{depoimento.autor.handle}"}
                    class="visita-pendente__nome"
                  >
                    {Map.get(@nomes, depoimento.autor_did) || depoimento.autor.handle}
                  </.link>
                  <time
                    class="visita-pendente__quando"
                    datetime={DateTime.to_iso8601(depoimento.created_at)}
                  >
                    {tempo_relativo(depoimento.created_at)}
                  </time>
                </div>
              </header>
              <p class="visita-pendente__titulo">te deixou um depoimento, quer pendurar na parede?</p>
              <blockquote class="visita-pendente__texto">{depoimento.texto}</blockquote>
              <div class="visita-pendente__acoes">
                <.botao variante={:fantasma} phx-click="aceitar" phx-value-uri={depoimento.uri}>
                  aceitar
                </.botao>
                <.botao variante={:sutil} phx-click="deixar_quieto" phx-value-uri={depoimento.uri}>
                  deixar quieto
                </.botao>
              </div>
            </div>
          </section>

          <.grupo_visitas
            :for={{dia, eventos} <- @dias}
            dia={dia}
            eventos={eventos}
            avatars={@avatars}
            nomes={@nomes}
            handle={@sessao.handle}
          />
        </div>

        <section
          :if={@dias_anteriores != []}
          class="visitas__ja-vistas"
          aria-labelledby="visitas-ja-vistas"
        >
          <h2 id="visitas-ja-vistas" class="visitas__secao-titulo">já vistas</h2>
          <.grupo_visitas
            :for={{dia, eventos} <- @dias_anteriores}
            dia={dia}
            eventos={eventos}
            avatars={@avatars}
            nomes={@nomes}
            handle={@sessao.handle}
          />
        </section>
      </div>
    </Layouts.app>
    """
  end
end
