// If you want to use Phoenix channels, run `mix help phx.gen.channel`
// to get started and then uncomment the line below.
// import "./user_socket.js"

// You can include dependencies in two ways.
//
// The simplest option is to put them in assets/vendor and
// import them using relative paths:
//
//     import "../vendor/some-package.js"
//
// Alternatively, you can `npm install some-package --prefix assets` and import
// them using a path starting with the package name:
//
//     import "some-package"
//
// If you have dependencies that try to import CSS, esbuild will generate a separate `app.css` file.
// To load it, simply add a second `<link>` to your `root.html.heex` file.

// Include phoenix_html to handle method=PUT/DELETE in forms and buttons.
import "../css/app.css";

import "phoenix_html";
// Establish Phoenix Socket and LiveView configuration.
import { Socket } from "phoenix";
import { LiveSocket } from "phoenix_live_view";
import { hooks as colocatedHooks } from "phoenix-colocated/quintal";
import topbar from "../vendor/topbar";

// A régua de formatação markdown dos composers (componente
// `md_ferramentas`): os botões escrevem a sintaxe no cursor ou em volta
// da seleção, estilo app do github. Depois de cada gesto dispara
// `input` pro Composer (rascunho, contador, auto-grow) ver a mudança, e
// devolve o foco pro campo.

function mdAplica(campo, texto, inicio, fim) {
  const { selectionStart: s, selectionEnd: e, value } = campo;
  campo.value = value.slice(0, s) + texto + value.slice(e);
  campo.setSelectionRange(inicio, fim ?? inicio);
  campo.dispatchEvent(new Event("input", { bubbles: true }));
  campo.focus();
}

function ligaMd(el, campo) {
  if (!campo) return;
  el.querySelectorAll("[data-md-wrap],[data-md-prefix],[data-md-link]").forEach(
    (botao) => {
      botao.addEventListener("click", (e) => {
        e.preventDefault();
        const { selectionStart: s, selectionEnd: f, value } = campo;
        const selecao = value.slice(s, f);
        if (botao.dataset.mdWrap !== undefined) {
          const m = botao.dataset.mdWrap;
          if (s !== f) {
            // envolve a seleção e deixa ela marcada por dentro
            mdAplica(campo, m + selecao + m, s + m.length, f + m.length);
          } else {
            mdAplica(campo, m + m, s + m.length);
          }
        } else if (botao.dataset.mdPrefix !== undefined) {
          const p = botao.dataset.mdPrefix;
          const antes = value.slice(0, s);
          if (s !== f) {
            // prefixo em cada linha da seleção, mantendo ela marcada
            const quebra = antes === "" || antes.endsWith("\n") ? "" : "\n";
            const prefixado = selecao
              .split("\n")
              .map((linha) => p + linha)
              .join("\n");
            const inicio = s + quebra.length;
            mdAplica(campo, quebra + prefixado, inicio, inicio + prefixado.length);
          } else {
            // prefixo de bloco só faz sentido no começo de linha
            const quebra = antes === "" || antes.endsWith("\n") ? "" : "\n";
            mdAplica(campo, quebra + p, s + quebra.length + p.length);
          }
        } else {
          if (s !== f) {
            // o cursor cai dentro dos parênteses pra colar a URL
            mdAplica(campo, `[${selecao}]()`, s + selecao.length + 3);
          } else {
            mdAplica(campo, "[]()", s + 1);
          }
        }
      });
    },
  );
}

// MdToolbar: a régua nos forms soltos (bio do onboarding, depoimento),
// que não têm o Composer. Aqui ela é o único hook do form.
const MdToolbar = {
  mounted() {
    ligaMd(this.el, this.el.querySelector("textarea"));
  },
};

// Composer: o gesto de escrita do quintal, em duas superfícies: o
// card inline do desktop (home, thread, canto) e a página de escrita
// (/prosear, /recadar). auto-grow, contador de palavras quieto que
// acorda com texto (limite à vista em campo curto), rascunho local
// opcional oferecido de volta e ctrl/cmd+enter publica. Nada de sheet
// nem overlay: no mobile a escrita é sempre a página, em fluxo de
// documento, e o teclado rola a página sozinho.
// `data-rascunho` liga o rascunho local com a chave dada; sem o
// atributo, nada fica guardado.
// rascunho local: em alguns contextos de PWA o localStorage lanca
// SecurityError; sem o rascunho o composer ainda precisa abrir
const rascunhoStore = {
  get(k) {
    try {
      return localStorage.getItem(k);
    } catch {
      return null;
    }
  },
  set(k, v) {
    try {
      localStorage.setItem(k, v);
    } catch {}
  },
  remove(k) {
    try {
      localStorage.removeItem(k);
    } catch {}
  },
};

// tamanho de cada tipo de prosa: referencia pro anel e pro contador,
// e limite duro do campo (o maxlength troca junto com o radio). sem
// radios (resposta, recado) vale o maxlength do atributo
const REF_TIPO = { nota: 280, pergunta: 280, cronica: 2000, ensaio: 10000 };

const Composer = {
  mounted() {
    this.campo = this.el.querySelector("textarea");
    this.botao = this.el.querySelector("button[type=submit]");
    this.contador = this.el.querySelector(".prosear__contador");
    this.progresso = this.el.querySelector(".prosear__progresso-arco");
    this.aviso = this.el.querySelector(".prosear__rascunho");
    this.titulo = this.el.querySelector("input[name=titulo]");
    this.chave = this.el.dataset.rascunho;
    this.modo = this.el.dataset.modo;
    this.tipoAtual = this.el.dataset.tipo || "nota";
    this.limite = Number(this.campo.getAttribute("maxlength")) || 10000;

    ligaMd(this.el, this.campo);

    // trocar de tipo troca o placeholder e o limite junto; o inicial
    // vem do radio marcado (a pagina pode abrir direto num tipo, ex.
    // ?tipo=ensaio). lero nao tem texto: o campo escondido nao pode
    // segurar o submit com o required
    const marcado = this.el.querySelector("input[name=tipo]:checked");
    if (marcado) {
      this.tipoAtual = marcado.value;
      this.campo.placeholder = marcado.dataset.placeholder;
      this.campo.required = marcado.value !== "lero";
      this.aplicaLimite(marcado.value);
    }

    this.el.querySelectorAll("input[name=tipo]").forEach((radio) => {
      radio.addEventListener("change", () => {
        this.tipoAtual = radio.value;
        this.campo.placeholder = radio.dataset.placeholder;
        this.campo.required = radio.value !== "lero";
        this.aplicaLimite(radio.value);
        this.conta();
        this.expande();
      });
    });

    if (this.chave) {
      const rascunho = rascunhoStore.get(this.chave);
      if (rascunho && !this.campo.value) {
        this.campo.value = rascunho;
        if (this.aviso) this.aviso.hidden = false;
      }

      if (this.titulo) {
        const titulo = rascunhoStore.get(this.chave + ":titulo");
        if (titulo && !this.titulo.value) this.titulo.value = titulo;
      }
    }

    this.descartar = this.el.querySelector(".prosear__descartar");
    if (this.descartar) {
      this.descartar.addEventListener("click", () => this.descartaRascunho());
    }

    this.campo.addEventListener("input", () => {
      this.cresce();
      this.conta();
      this.expande();
      if (!this.chave) return;
      if (this.campo.value) {
        rascunhoStore.set(this.chave, this.campo.value);
      } else {
        rascunhoStore.remove(this.chave);
      }
    });

    if (this.titulo) {
      this.titulo.addEventListener("input", () => {
        if (!this.chave) return;
        if (this.titulo.value) {
          rascunhoStore.set(this.chave + ":titulo", this.titulo.value);
        } else {
          rascunhoStore.remove(this.chave + ":titulo");
        }
      });
    }

    // clicar fora recolhe o card inline so quando o campo ta vazio;
    // com texto ele fica aberto pra nao perder o fio da prosa.
    // pointerdown, nao click: no PWA standalone do iOS o foco rola a
    // pagina e o click sintetizado cai retargetado num elemento fora do
    // composer, o que desfocava o campo no mesmo gesto que abria
    this.cliqueFora = (e) => {
      if (!this.el.contains(e.target) && !this.campo.value.trim()) {
        this.fecha();
      }
    };
    document.addEventListener("pointerdown", this.cliqueFora);

    this.el.addEventListener("focusin", () => {
      this.aberto = true;
      this.expande();
    });

    this.campo.addEventListener("keydown", (e) => {
      if (this.teclaMencao(e)) return;

      if (e.key === "Enter" && (e.ctrlKey || e.metaKey)) {
        e.preventDefault();
        this.el.requestSubmit();
      }

      if (e.key === "Escape") this.fecha();
    });

    this.ligaMencoes();

    // pagina de escrita: o teclado virtual encolhe a visualViewport sem
    // encolher a pagina. mede a sobra e entrega pro CSS respirar o texto
    // acima do teclado (--teclado-offset)
    if (
      this.el.classList.contains("prosear--pagina") &&
      window.visualViewport
    ) {
      this._onViewport = () => {
        const vv = window.visualViewport;
        const offset = Math.max(
          0,
          Math.round(window.innerHeight - vv.height - vv.offsetTop),
        );
        this.el.style.setProperty("--teclado-offset", `${offset}px`);
      };
      window.visualViewport.addEventListener("resize", this._onViewport);
      window.visualViewport.addEventListener("scroll", this._onViewport);
      this._onViewport();
    }

    this.handleEvent("composer-publicado", () => {
      this.campo.value = "";
      if (this.titulo) this.titulo.value = "";
      if (this.chave) {
        rascunhoStore.remove(this.chave);
        rascunhoStore.remove(this.chave + ":titulo");
      }
      if (this.aviso) this.aviso.hidden = true;

      this.cresce();
      this.conta();
      this.fecha();
    });

    this.cresce();
    this.conta();
    this.expande();
  },

  destroyed() {
    document.removeEventListener("pointerdown", this.cliqueFora);
    if (this._onViewport && window.visualViewport) {
      window.visualViewport.removeEventListener("resize", this._onViewport);
      window.visualViewport.removeEventListener("scroll", this._onViewport);
    }
  },

  updated() {
    // re-render do server (troca de tipo, anexo) remarca o form sem a
    // classe de expansao, que so existe no client: reexpande do estado
    // local pra o card nao colapsar no meio do gesto
    this.cresce();
    this.conta();
    this.expande();
  },

  // limite duro do tipo: o maxlength nativo barra tecla e cola alem
  // dele. texto ja escrito maior que o tipo novo fica, mas nao publica
  // (expande desabilita o botao e o contador avisa quanto cortar)
  aplicaLimite(tipo) {
    this.tipoAtual = tipo;
    this.limite = REF_TIPO[tipo] || 10000;
    this.campo.maxLength = this.limite;
  },

  // com texto no campo o rodape fica aberto mesmo sem foco: trocar o
  // tipo no desktop nao pode esconder o botao de prosear. vazio, o botao
  // dorme em ghost ate a primeira letra. lero nao tem texto: o botao
  // acorda quando o chip do audio gravado aparece
  expande() {
    const vazio = this.campo.value.trim().length === 0;
    const estourou = [...this.campo.value].length > this.limite;
    const lero = this.el.querySelector("input[name=tipo]:checked")?.value === "lero";
    const semAudio = lero && !this.el.querySelector(".prosear__anexo--audio");
    const expandido = this.aberto || !vazio || lero;
    this.el.classList.toggle("prosear--expandido", expandido);
    this.botao.disabled = (vazio && !lero) || estourou || semAudio;
  },

  // recolher o card inline: tira a expansao e o foco junto, senao o
  // :focus-within reabre na hora
  fecha() {
    this.aberto = false;
    this.campo.blur();
    this.expande();
  },

  // descartar o rascunho oferecido: apaga a chave local (texto e
  // título), limpa o campo, esconde o aviso e dispara input pro
  // auto-grow, contador, anel e botão voltarem ao estado vazio
  descartaRascunho() {
    if (this.chave) {
      rascunhoStore.remove(this.chave);
      rascunhoStore.remove(this.chave + ":titulo");
    }
    this.campo.value = "";
    if (this.titulo) this.titulo.value = "";
    if (this.aviso) this.aviso.hidden = true;
    this.campo.dispatchEvent(new Event("input", { bubbles: true }));
    this.campo.focus();
  },

  cresce() {
    this.campo.style.height = "auto";
    this.campo.style.height = `${this.campo.scrollHeight}px`;
  },

  conta() {
    const len = [...this.campo.value].length;
    const palavras = this.campo.value
      .trim()
      .split(/\s+/)
      .filter(Boolean).length;
    const tipo = this.el.querySelector("input[name=tipo]:checked")?.value || this.tipoAtual;
    const ref = this.modo === "depoimento" ? this.limite : REF_TIPO[tipo] || REF_TIPO.nota;

    if (this.contador) {
      // acorda nos ultimos 20% da referencia do tipo, ou na reta final
      // do limite real (500 grafemes, ou 10% em campos curtos tipo o
      // recado), o que chegar primeiro
      const faltamRef = ref - len;
      const faltamReal = this.limite - len;
      const margemReal = Math.min(500, this.limite * 0.1);
      let faltam = null;
      if (faltamRef > 0 && faltamRef <= ref * 0.2) faltam = faltamRef;
      if (faltamReal > 0 && faltamReal <= margemReal) faltam = faltamReal;

      if (len > this.limite) {
        // trocou pra um tipo menor com texto comprido: avisa quanto
        // cortar; o botao dorme ate caber (expande)
        this.contador.hidden = false;
        this.contador.textContent = `não cabe nesse tipo, corta ${len - this.limite}`;
      } else if (faltam != null) {
        this.contador.hidden = false;
        this.contador.textContent = `tá chegando no limite, faltam ${faltam}`;
      } else if (this.modo === "recado") {
        // recado: limite curto e explícito, como pede a spec
        this.contador.hidden = false;
        this.contador.textContent = `${len}/${this.limite}`;
      } else if (palavras > 0) {
        this.contador.hidden = false;
        this.contador.textContent = `${palavras} ${palavras === 1 ? "palavra" : "palavras"}`;
      } else {
        this.contador.hidden = true;
      }
    }

    // anel de progresso: o arco acompanha o tanto escrito na escala do
    // tipo; cheio na referencia
    if (this.progresso) {
      const frac = Math.min(1, len / ref);
      this.progresso.style.strokeDashoffset = (56.55 * (1 - frac)).toFixed(2);
    }
  },

  // autofill de mencao: a vizinhanca vem embutida no form
  // (data-mencoes) e o filtro rola em casa, sem rede por tecla. a
  // lista entra no fluxo logo depois do campo, quieta
  // ponytail: nada de popover ancorado no caret; se incomodar, vira absolute
  ligaMencoes() {
    let vizinhos = [];
    try {
      vizinhos = JSON.parse(this.el.dataset.mencoes || "[]");
    } catch {}
    if (vizinhos.length === 0) return;

    this.menu = document.createElement("ul");
    this.menu.className = "mencoes";
    this.menu.hidden = true;
    this.menu.id = `${this.el.id || "prosear"}-mencoes`;
    this.menu.setAttribute("role", "listbox");
    this.menu.setAttribute("aria-label", "mencionar vizinho");
    this.campo.setAttribute("aria-expanded", "false");
    this.campo.insertAdjacentElement("afterend", this.menu);

    this.campo.addEventListener("input", () => this.sugereMencao(vizinhos));
    this.campo.addEventListener("blur", () => this.fechaMencao());
  },

  // palavra sob o caret e mencao em aberto? "@", "@ze", "@zoey.s"
  sugereMencao(vizinhos) {
    const caret = this.campo.selectionStart;
    const casamento = this.campo.value.slice(0, caret).match(/(?:^|\s)@([\w.-]*)$/);
    if (!casamento) return this.fechaMencao();

    const q = casamento[1].toLowerCase();
    const itens = vizinhos
      .filter((v) => v.handle.toLowerCase().includes(q) || (v.nome && v.nome.toLowerCase().includes(q)))
      .slice(0, 5);
    if (itens.length === 0) return this.fechaMencao();

    this.mencao = { inicio: caret - casamento[1].length - 1, itens, ativa: 0 };
    this.desenhaMencao();
  },

  desenhaMencao() {
    this.menu.textContent = "";

    this.mencao.itens.forEach((item, i) => {
      const li = document.createElement("li");
      li.className = "mencoes__item";
      li.id = `${this.menu.id}-opt-${i}`;
      li.setAttribute("role", "option");
      li.setAttribute("aria-selected", i === this.mencao.ativa ? "true" : "false");
      li.classList.toggle("mencoes__item--ativa", i === this.mencao.ativa);
      li.textContent = item.nome ? `${item.nome} (@${item.handle})` : `@${item.handle}`;
      // pointerdown com preventDefault: o foco fica no campo e a
      // insercao acontece no mesmo gesto (sem blur no meio)
      li.addEventListener("pointerdown", (e) => {
        e.preventDefault();
        this.insereMencao(item);
      });
      this.menu.appendChild(li);
    });

    this.menu.hidden = false;
    this.campo.setAttribute("aria-expanded", "true");
    this.campo.setAttribute("aria-controls", this.menu.id);
    this.campo.setAttribute(
      "aria-activedescendant",
      `${this.menu.id}-opt-${this.mencao.ativa}`,
    );
  },

  // setas navegam, enter/tab insere, escape so fecha o menu (o composer
  // segue aberto). true = tecla consumida aqui
  teclaMencao(e) {
    if (!this.menu || this.menu.hidden) return false;
    const { itens, ativa } = this.mencao;

    if (e.key === "ArrowDown" || e.key === "ArrowUp") {
      e.preventDefault();
      this.mencao.ativa = (ativa + (e.key === "ArrowDown" ? 1 : itens.length - 1)) % itens.length;
      this.desenhaMencao();
      return true;
    }

    if ((e.key === "Enter" && !e.ctrlKey && !e.metaKey) || e.key === "Tab") {
      e.preventDefault();
      this.insereMencao(itens[ativa]);
      return true;
    }

    if (e.key === "Escape") {
      this.fechaMencao();
      return true;
    }

    return false;
  },

  insereMencao(item) {
    const antes = this.campo.value.slice(0, this.mencao.inicio);
    const depois = this.campo.value.slice(this.campo.selectionStart);
    this.campo.value = `${antes}@${item.handle} ${depois}`;
    const pos = antes.length + item.handle.length + 2;
    this.campo.setSelectionRange(pos, pos);
    this.fechaMencao();
    // input sintetico: rascunho, contador e auto-grow ja escutam ele
    this.campo.dispatchEvent(new Event("input", { bubbles: true }));
  },

  fechaMencao() {
    if (this.menu) this.menu.hidden = true;
    if (this.campo) {
      this.campo.removeAttribute("aria-activedescendant");
      this.campo.setAttribute("aria-expanded", "false");
    }
    this.mencao = null;
  },
};

// ArrumarBlocos: drag and drop nativo dos blocos do canto no desktop
// (briefing 5.3). no mobile as setas de cada bloco fazem o trabalho.
// o alvo do drop ganha um indicador calmo (antes/depois pela metade do
// ponteiro) e cada reordenação — arrastada ou pelas setas — anima com
// FLIP, sem mudar a ordem no servidor.
const ArrumarBlocos = {
  mounted() {
    this.arrastado = null;
    this.alvo = null;
    this.posicoes = null;

    this.el.addEventListener("dragstart", (e) => {
      const bloco = e.target.closest("[data-bloco]");
      if (!bloco) return;
      this.arrastado = bloco;
      bloco.classList.add("canto-bloco--arrastando");
      e.dataTransfer.effectAllowed = "move";
      e.dataTransfer.setData("text/plain", bloco.dataset.bloco || "");
    });

    this.el.addEventListener("dragend", () => {
      if (this.arrastado) {
        this.arrastado.classList.remove("canto-bloco--arrastando");
      }
      this.arrastado = null;
      this.limparAlvo();
    });

    this.el.addEventListener("dragover", (e) => {
      e.preventDefault();
      e.dataTransfer.dropEffect = "move";
      if (!this.arrastado) return;

      const alvo = e.target.closest("[data-bloco]");
      if (!alvo || alvo === this.arrastado) {
        this.limparAlvo();
        return;
      }

      const caixa = alvo.getBoundingClientRect();
      const antes = e.clientY < caixa.top + caixa.height / 2;
      if (this.alvo && this.alvo.bloco === alvo && this.alvo.antes === antes) return;

      this.marcarAlvo(alvo, antes);
    });

    this.el.addEventListener("dragleave", (e) => {
      const bloco = e.target.closest("[data-bloco]");
      // trocar entre filhos do mesmo bloco não apaga o indicador
      if (bloco && e.relatedTarget && bloco.contains(e.relatedTarget)) return;
      this.limparAlvo();
    });

    this.el.addEventListener("drop", (e) => {
      e.preventDefault();
      const alvo = this.alvo || this.alvoPeloAlvo(e.target, e.clientY);
      const arrastado = this.arrastado;
      this.limparAlvo();
      if (!alvo || !arrastado || alvo.bloco === arrastado) return;

      if (alvo.antes) alvo.bloco.before(arrastado);
      else alvo.bloco.after(arrastado);

      const ordem = [...this.el.querySelectorAll("[data-bloco]")].map(
        (b) => b.dataset.bloco,
      );
      this.pushEvent("reordenar", { ordem });
    });
  },

  alvoPeloAlvo(elemento, clientY) {
    const bloco = elemento.closest("[data-bloco]");
    if (!bloco || bloco === this.arrastado) return null;
    const caixa = bloco.getBoundingClientRect();
    return { bloco, antes: clientY < caixa.top + caixa.height / 2 };
  },

  marcarAlvo(bloco, antes) {
    this.limparAlvo();
    this.alvo = { bloco, antes };
    bloco.classList.add("canto-bloco--alvo");
    bloco.classList.add(
      antes ? "canto-bloco--alvo-antes" : "canto-bloco--alvo-depois",
    );
  },

  limparAlvo() {
    this.alvo = null;
    this.el
      .querySelectorAll(
        ".canto-bloco--alvo, .canto-bloco--alvo-antes, .canto-bloco--alvo-depois",
      )
      .forEach((bloco) =>
        bloco.classList.remove(
          "canto-bloco--alvo",
          "canto-bloco--alvo-antes",
          "canto-bloco--alvo-depois",
        ),
      );
  },

  // beforeUpdate guarda onde cada bloco estava; updated mede de novo e
  // anima a diferença, então subir/descer por botão desliza como um
  // gesto nativo em vez de saltar.
  beforeUpdate() {
    this.posicoes = new Map(
      [...this.el.querySelectorAll("[data-bloco]")].map((bloco) => [
        bloco.dataset.bloco,
        bloco.getBoundingClientRect().top,
      ]),
    );
  },

  updated() {
    const antes = this.posicoes;
    this.posicoes = null;
    if (!antes || window.matchMedia("(prefers-reduced-motion: reduce)").matches)
      return;

    this.el.querySelectorAll("[data-bloco]").forEach((bloco) => {
      const antesTop = antes.get(bloco.dataset.bloco);
      if (antesTop === undefined) return;

      const deltaY = antesTop - bloco.getBoundingClientRect().top;
      if (Math.abs(deltaY) <= 1) return;

      bloco.style.transition = "none";
      bloco.style.transform = `translateY(${deltaY}px)`;
      bloco.getBoundingClientRect();

      const limpar = () => {
        bloco.style.transition = "";
        bloco.style.transform = "";
        bloco.removeEventListener("transitionend", limpar);
      };

      requestAnimationFrame(() => {
        bloco.style.transition =
          "transform var(--dur-ui, 200ms) var(--curva-saida, cubic-bezier(0.22, 1, 0.36, 1))";
        bloco.style.transform = "";
      });

      bloco.addEventListener("transitionend", limpar);
      window.setTimeout(limpar, 400);
    });
  },
};

// FeedNovidade: a hairline "a partir daqui você já viu" entre o que é
// novo e o que já foi lido (briefing 5.2). a marca de quando a pessoa
// esteve no início mora no localStorage, escrita ao sair da página:
// voltar pra home já conta como "viu". sem contador, sem badge.
const FeedNovidade = {
  mounted() {
    this.chave = "quintal:feed:visto_em";
    try {
      this.visto = localStorage.getItem(this.chave);
    } catch {
      this.visto = null;
    }
    this.roladoAnterior = null;
    this.rolagemPendente = false;

    // só avisa o servidor quando o booleano "rolou o feed" muda: sem
    // um evento de rede por pixel de rolagem
    this.aoRolar = () => {
      if (this.rolagemPendente) return;
      this.rolagemPendente = true;

      requestAnimationFrame(() => {
        this.rolagemPendente = false;
        if (!this.el.isConnected) return;

        const rolado = window.scrollY > 180;
        if (rolado !== this.roladoAnterior) {
          this.roladoAnterior = rolado;
          this.pushEvent("feed-rolagem", { rolado });
        }
      });
    };

    window.addEventListener("scroll", this.aoRolar, { passive: true });
    this.handleEvent("feed-topo", () => {
      window.scrollTo({ top: 0, behavior: "smooth" });
    });

    this.marca();
    this.aoRolar();
  },

  // o remendo do liveview some com o separador (ele não existe no dom
  // do servidor): depois de cada patch, recoloca se ainda fizer sentido
  updated() {
    this.marca();
  },

  destroyed() {
    window.removeEventListener("scroll", this.aoRolar);
    try {
      localStorage.setItem(this.chave, new Date().toISOString());
    } catch {}
  },

  marca() {
    if (!this.visto || this.el.querySelector(".feed__ja-viu")) return;

    const itens = [...this.el.querySelectorAll(".feed__item[data-criado]")];
    const primeiroVisto = itens.find((el) => el.dataset.criado <= this.visto);

    if (primeiroVisto && itens.indexOf(primeiroVisto) > 0) {
      const sep = document.createElement("p");
      sep.className = "feed__ja-viu";
      sep.textContent = "a partir daqui você já viu";
      primeiroVisto.before(sep);
    }
  },
};

// nav móvel com cara de tab bar nativa (briefing 3): some ao rolar pra
// baixo, volta ao rolar pra cima. a classe mora no <html>, fora da
// árvore que o liveview remenda. a deadzone de 10px absorve o tremor
// do dedo e o rubber-band do ios; perto do topo ou do fim, a barra
// sempre volta.
let ultimoY = window.scrollY;
let descendo = false;
let rolagemPendente = false;

const pertoDoTopo = (y) => y <= 60;

const pertoDoFim = (y) =>
  window.innerHeight + y >= document.documentElement.scrollHeight - 40;

const mostrarBarra = () => {
  descendo = false;
  document.documentElement.classList.remove("rolagem-descendo");
};

window.addEventListener(
  "scroll",
  () => {
    if (rolagemPendente) return;
    rolagemPendente = true;

    requestAnimationFrame(() => {
      const y = window.scrollY;

      if (pertoDoTopo(y) || pertoDoFim(y)) {
        mostrarBarra();
        ultimoY = y;
        rolagemPendente = false;
        return;
      }

      const delta = y - ultimoY;
      if (Math.abs(delta) < 10) {
        rolagemPendente = false;
        return;
      }

      descendo = delta > 0;
      document.documentElement.classList.toggle("rolagem-descendo", descendo);
      ultimoY = y;
      rolagemPendente = false;
    });
  },
  { passive: true },
);

// troca de tela no liveview: a barra nunca fica presa escondida de
// uma navegação anterior
window.addEventListener("phx:page-loading-stop", () => {
  mostrarBarra();
  ultimoY = window.scrollY;
});

// limpar-campo: o servidor pede para esvaziar um campo depois de uma
// escrita otimista (recado deixado, canto adicionado às cumadis)
window.addEventListener("phx:limpar-campo", (e) => {
  const campo = document.getElementById(e.detail.id);
  if (campo) campo.value = "";
});

// quintal:copiar: copia um código de convite para a área de transferência
// e confirma quieto no próprio botão. o evento pode mirar o svg ou o
// span dentro do botão, então o closest garante o alvo certo. o anúncio
// vive numa região aria-live para quem usa leitor de tela.
let copiarTimer = null;
let copiarRestaurar = null;

window.addEventListener("quintal:copiar", (e) => {
  navigator.clipboard?.writeText(e.detail.texto)?.catch(() => {});

  const botao = e.target.closest?.("button");
  if (!botao) return;

  // um segundo clique antes dos 1800ms devolve o botão anterior ao
  // estado quieto antes de começar a confirmação nova
  if (copiarTimer) {
    window.clearTimeout(copiarTimer);
    copiarTimer = null;
    if (copiarRestaurar) {
      copiarRestaurar();
      copiarRestaurar = null;
    }
  }

  const texto = botao.querySelector(".conta__copiar-texto");
  const atual = texto ? texto.textContent : botao.textContent;
  const antes = atual === "copiado" ? "copiar" : atual;
  const anuncio = document.querySelector("[data-copiar-anuncio]");

  botao.classList.add("conta__link--copiado");
  if (texto) {
    texto.textContent = "copiado";
  } else {
    botao.textContent = "copiado";
  }
  if (anuncio) anuncio.textContent = "código copiado";

  copiarRestaurar = () => {
    botao.classList.remove("conta__link--copiado");
    if (texto) {
      texto.textContent = antes;
    } else {
      botao.textContent = antes;
    }
    if (anuncio) anuncio.textContent = "";
  };

  copiarTimer = window.setTimeout(() => {
    copiarRestaurar();
    copiarTimer = null;
    copiarRestaurar = null;
  }, 1800);
});

// menu da conta (details no chrome): fecha ao clicar fora ou ao seguir
// um link dele; o toggle nativo do summary cuida do resto
document.addEventListener("click", (e) => {
  document.querySelectorAll(".menu-conta[open]").forEach((menu) => {
    if (!menu.contains(e.target) || e.target.closest("a")) {
      menu.removeAttribute("open");
    }
  });
});

// escape fecha o menu da conta e devolve o foco ao gatilho, como um
// menu nativo de app
document.addEventListener("keydown", (e) => {
  if (e.key !== "Escape") return;

  document.querySelectorAll(".menu-conta[open]").forEach((menu) => {
    menu.removeAttribute("open");
    const gatilho = menu.querySelector("summary");
    if (gatilho) gatilho.focus();
  });
});

// prosa-card: o card inteiro é a porta da prosa. clicar no corpo (sem
// selecionar texto, sem modificador, fora de controles) segue o link
// interno com o clique de verdade, então a navegação registrada do
// LiveView continua valendo sem reload completo
document.addEventListener("click", (e) => {
  const card = e.target.closest?.(".prosa-card[data-prosa-path]");
  if (!card || e.defaultPrevented) return;
  if (window.getSelection()?.toString()) return;
  if (e.metaKey || e.ctrlKey || e.shiftKey || e.altKey || e.button !== 0) return;

  const interativo = e.target.closest?.(
    "a, button, input, textarea, select, label, summary, audio, video, .audio, .prosa-card__imagens img",
  );
  if (interativo) return;

  const link =
    card.querySelector("a.prosa-card__tempo-link") || card.querySelector("a.prosa-card__responder");
  if (link) link.click();
});

// lightbox: imagem do card ou da página ampliada num <dialog> nativo.
// o mesmo dialog é reaproveitado entre cliques; fechar é escape,
// backdrop ou o botão do canto
const abrirLightbox = (img) => {
  let dialog = document.querySelector("dialog.lightbox");

  if (!dialog) {
    dialog = document.createElement("dialog");
    dialog.className = "lightbox";
    dialog.setAttribute("aria-label", "imagem ampliada");

    const fechar = document.createElement("button");
    fechar.type = "button";
    fechar.className = "lightbox__fechar";
    fechar.setAttribute("aria-label", "fechar imagem");
    fechar.textContent = "×";
    fechar.addEventListener("click", () => dialog.close());

    const figura = document.createElement("figure");
    figura.className = "lightbox__figura";

    const grande = document.createElement("img");
    grande.className = "lightbox__img";

    const legenda = document.createElement("figcaption");
    legenda.className = "lightbox__legenda";

    figura.append(grande, legenda);
    dialog.append(fechar, figura);
    dialog.addEventListener("click", (e) => {
      if (e.target === dialog) dialog.close();
    });
    document.body.appendChild(dialog);
  }

  const grande = dialog.querySelector(".lightbox__img");
  const legenda = dialog.querySelector(".lightbox__legenda");
  grande.src = img.currentSrc || img.src;
  grande.alt = img.alt || "";
  legenda.textContent = img.alt || "";
  legenda.hidden = !img.alt;

  if (!dialog.open) dialog.showModal();
};

document.addEventListener("click", (e) => {
  const img = e.target.closest?.(".prosa-card__imagens img, .prosa-pagina__imagens img");
  if (img) abrirLightbox(img);
});

// confirmação temática: o data-confirm continua funcionando em TODO
// lugar (phoenix_html, phx-click, links), mas com a cara do quintal no
// lugar do window.confirm. a interceptação é na fase de captura, antes
// dos handlers do LiveView e do phoenix_html; depois do "sim" o
// atributo some por um instante para o clique sintético não abrir um
// segundo diálogo
const abrirConfirmacao = (mensagem) =>
  new Promise((resolve) => {
    const dialog = document.createElement("dialog");
    dialog.className = "confirmacao";
    dialog.setAttribute("aria-modal", "true");

    const texto = document.createElement("p");
    texto.className = "confirmacao__texto";
    texto.textContent = mensagem;

    const acoes = document.createElement("div");
    acoes.className = "confirmacao__acoes";

    const cancelar = document.createElement("button");
    cancelar.type = "button";
    cancelar.className = "confirmacao__botao confirmacao__botao--cancelar";
    cancelar.textContent = "cancelar";

    const confirmar = document.createElement("button");
    confirmar.type = "button";
    confirmar.className = "confirmacao__botao confirmacao__botao--confirmar";
    confirmar.textContent = "confirmar";

    acoes.append(cancelar, confirmar);
    dialog.append(texto, acoes);
    document.body.appendChild(dialog);

    let resultado = false;
    let fechando = false;

    const fechar = (valor) => {
      if (fechando) return;
      fechando = true;
      resultado = valor;
      dialog.close();
    };

    cancelar.addEventListener("click", () => fechar(false));
    confirmar.addEventListener("click", () => fechar(true));
    dialog.addEventListener("click", (e) => {
      if (e.target === dialog) fechar(false);
    });
    dialog.addEventListener("close", () => {
      dialog.remove();
      resolve(resultado);
    });

    dialog.showModal();
    cancelar.focus();
  });

document.addEventListener(
  "click",
  async (e) => {
    const alvo = e.target.closest?.("[data-confirm]");
    if (!alvo) return;

    e.preventDefault();
    e.stopImmediatePropagation();

    const msg = alvo.getAttribute("data-confirm");
    if (!(await abrirConfirmacao(msg))) return;

    alvo.removeAttribute("data-confirm");
    alvo.click();
    alvo.setAttribute("data-confirm", msg);
  },
  true,
);

// o player de áudio tem controles próprios dentro do card de leitura

// LeroRecorder: o lero e a prosa falada. um botao, dois estados:
// parado ("fala ai...") -> gravando (cronometro, "pronto?" para). parar
// NAO proseia: o blob entra no input de arquivo do form (DataTransfer)
// e um preview inline aparece com "regravar". quem decide se publica e
// o botao de prosear — quem gravou 40s de lero ainda quer ouvir antes
// de mandar. durante a gravacao, um AnalyserNode move as barrinhas no
// ritmo da voz (sem quebrar nada se o AudioContext nao rolar)
const LeroRecorder = {
  mounted() {
    this.botao = this.el.querySelector(".lero__botao");
    this.rotulo = this.el.querySelector(".lero__rotulo");
    this.tempo = this.el.querySelector(".lero__tempo");
    this.erro = this.el.querySelector(".lero__erro");
    this.input = this.el.querySelector("input[type=file]");
    this.ondas = this.el.querySelector(".lero__ondas");
    this.barras = Array.from(this.el.querySelectorAll(".lero__barra"));
    this.preview = this.el.querySelector(".lero__preview");
    this.previewAudio = this.el.querySelector(".lero__preview-audio");
    this.regravar = this.el.querySelector(".lero__regravar");
    this.estado = "parado";

    this.regravar?.addEventListener("click", () => this.limpaGravacao());

    this.handleEvent("composer-publicado", () => {
      this.limpaPreview();
      this.estado = "parado";
      this.rotulo.textContent = "fala aí...";
      this.tempo.hidden = true;
      this.el.classList.remove("lero--gravando");
      if (this.botao) this.botao.hidden = false;
    });

    if (!navigator.mediaDevices?.getUserMedia || typeof MediaRecorder === "undefined") {
      this.botao.disabled = true;
      this.rotulo.textContent = "esse navegador não grava lero";
      return;
    }

    this.botao.addEventListener("click", () => {
      if (this.estado === "parado") this.grava();
      else if (this.estado === "gravando") this.para();
    });
  },

  destroyed() {
    clearInterval(this.cronometro);
    this.destruido = true;
    try {
      if (this.recorder && this.recorder.state !== "inactive") this.recorder.stop();
    } catch {}
    this.recorder?.stream?.getTracks().forEach((t) => t.stop());
    this.desligaNivel();
    this.limpaPreview();
  },

  async grava() {
    this.erro.hidden = true;

    let stream;
    try {
      stream = await navigator.mediaDevices.getUserMedia({ audio: true });
    } catch {
      this.erro.textContent = "sem microfone não rola lero. confere a permissão aí";
      this.erro.hidden = false;
      return;
    }

    const mime = ["audio/mp4", "audio/webm;codecs=opus", "audio/webm", "audio/ogg;codecs=opus"].find(
      (t) => MediaRecorder.isTypeSupported(t)
    );

    this.chunks = [];
    this.recorder = new MediaRecorder(stream, mime ? { mimeType: mime } : undefined);
    this.recorder.addEventListener("dataavailable", (e) => {
      if (e.data.size > 0) this.chunks.push(e.data);
    });
    this.recorder.addEventListener("stop", () => this.envia());
    this.recorder.start();

    this.ligaNivel(stream);

    this.segundos = 0;
    this.tempo.textContent = "0:00";
    this.tempo.hidden = false;
    this.cronometro = setInterval(() => {
      this.segundos += 1;
      const mm = Math.floor(this.segundos / 60);
      const ss = String(this.segundos % 60).padStart(2, "0");
      this.tempo.textContent = `${mm}:${ss}`;
    }, 1000);

    this.estado = "gravando";
    this.rotulo.textContent = "pronto?";
    this.el.classList.add("lero--gravando");
  },

  ligaNivel(stream) {
    const Ctx = window.AudioContext || window.webkitAudioContext;
    if (this.ondas) this.ondas.hidden = false;

    if (!Ctx) {
      this.el.classList.add("lero--ondas-pulso");
      return;
    }

    try {
      this.audioCtx = new Ctx();
      this.fonteNivel = this.audioCtx.createMediaStreamSource(stream);
      this.analisador = this.audioCtx.createAnalyser();
      this.analisador.fftSize = 64;
      this.fonteNivel.connect(this.analisador);
      this.frequencias = new Uint8Array(this.analisador.frequencyBinCount);

      const passo = Math.max(
        1,
        Math.floor(this.frequencias.length / Math.max(1, this.barras.length)),
      );
      const desenha = () => {
        this.analisador.getByteFrequencyData(this.frequencias);
        this.barras.forEach((barra, i) => {
          const valor = this.frequencias[i * passo] || 0;
          const altura = 0.2 + (valor / 255) * 0.8;
          barra.style.transform = `scaleY(${altura.toFixed(3)})`;
        });
        this.raf = requestAnimationFrame(desenha);
      };
      this.raf = requestAnimationFrame(desenha);
    } catch {
      this.el.classList.add("lero--ondas-pulso");
    }
  },

  desligaNivel() {
    if (this.raf) {
      cancelAnimationFrame(this.raf);
      this.raf = null;
    }
    try {
      this.audioCtx?.close();
    } catch {}
    this.audioCtx = null;
    this.analisador = null;
    this.fonteNivel = null;
    if (this.ondas) this.ondas.hidden = true;
    this.barras.forEach((barra) => barra.style.removeProperty("transform"));
    this.el.classList.remove("lero--ondas-pulso");
  },

  para() {
    clearInterval(this.cronometro);
    this.desligaNivel();
    if (this.recorder?.state === "recording") this.recorder.stop();
    this.recorder?.stream?.getTracks().forEach((t) => t.stop());
  },

  envia() {
    if (this.destruido) return;

    this.tempo.hidden = true;
    this.estado = "parado";
    this.rotulo.textContent = "fala aí...";
    this.el.classList.remove("lero--gravando");

    const tipo = (this.recorder.mimeType || "audio/webm").split(";")[0];
    const ext = { "audio/mp4": "m4a", "audio/ogg": "ogg", "audio/webm": "webm" }[tipo] || "webm";
    const blob = new Blob(this.chunks, { type: tipo });

    if (blob.size === 0) return;

    const arquivo = new DataTransfer();
    arquivo.items.add(new File([blob], `lero.${ext}`, { type: tipo }));
    this.input.files = arquivo.files;
    this.input.dispatchEvent(new Event("change", { bubbles: true }));

    this.limpaPreview();
    this.previewUrl = URL.createObjectURL(blob);
    if (this.previewAudio) {
      this.previewAudio.src = this.previewUrl;
      this.previewAudio.load?.();
    }
    if (this.preview) this.preview.hidden = false;
    if (this.botao) this.botao.hidden = true;
    (this.previewAudio || this.regravar)?.focus?.();
  },

  limpaPreview() {
    if (this.previewAudio) {
      this.previewAudio.pause?.();
      this.previewAudio.removeAttribute("src");
      this.previewAudio.load?.();
    }
    if (this.previewUrl) {
      URL.revokeObjectURL(this.previewUrl);
      this.previewUrl = null;
    }
    if (this.preview) this.preview.hidden = true;
  },

  limpaGravacao() {
    this.limpaPreview();
    if (this.input) {
      this.input.files = new DataTransfer().files;
      this.input.dispatchEvent(new Event("change", { bubbles: true }));
    }
    this.estado = "parado";
    this.rotulo.textContent = "fala aí...";
    this.el.classList.remove("lero--gravando");
    if (this.botao) {
      this.botao.hidden = false;
      this.botao.focus();
    }
  },
};

// AudioPlayer: skin minima das prosas com áudio. o <audio> nativo
// escondido faz decodificação, buffering e streaming; o hook liga o
// botão play/pause e o slider da trilha. progresso anda com
// transform: scaleX (GPU), nunca com width. um player por vez: tocar
// um pausa os outros da página
function formataTempo(seg) {
  if (!Number.isFinite(seg) || seg < 0) return "0:00";
  const total = Math.floor(seg);
  const mm = Math.floor(total / 60);
  const ss = String(total % 60).padStart(2, "0");
  return `${mm}:${ss}`;
}

const AudioPlayer = {
  mounted() {
    this.audio = this.el.querySelector("audio");
    this.progresso = this.el.querySelector(".audio__progresso");
    this.slider = this.el.querySelector(".audio__slider");
    this.tempo = this.el.querySelector(".audio__tempo");

    this.el.querySelector(".audio__play").addEventListener("click", (e) => {
      e.stopPropagation();
      if (this.audio.paused) {
        document.querySelectorAll(".audio audio").forEach((a) => a.pause());
        this.audio.play();
      } else {
        this.audio.pause();
      }
    });

    if (this.slider) {
      this.slider.addEventListener("click", (e) => e.stopPropagation());
      this.slider.addEventListener("pointerdown", (e) => e.stopPropagation());
      this.slider.addEventListener("input", (e) => {
        const d = this.audio.duration;
        if (!Number.isFinite(d) || d <= 0) return;
        this.audio.currentTime = (Number(e.target.value) / 1000) * d;
        this.pinta();
      });
    }

    this.audio.addEventListener("play", () => this.el.classList.add("audio--tocando"));
    this.audio.addEventListener("pause", () => this.el.classList.remove("audio--tocando"));
    this.audio.addEventListener("waiting", () => this.el.classList.add("audio--carregando"));
    ["playing", "canplay", "pause", "ended", "error"].forEach((evento) =>
      this.audio.addEventListener(evento, () => this.el.classList.remove("audio--carregando")),
    );

    this.audio.addEventListener("timeupdate", () => this.pinta());
    this.audio.addEventListener("loadedmetadata", () => this.pinta());
    this.audio.addEventListener("durationchange", () => this.pinta());

    this.audio.addEventListener("ended", () => {
      this.el.classList.remove("audio--tocando");
      if (this.progresso) this.progresso.style.transform = "scaleX(0)";
      if (this.slider) this.slider.value = "0";
      this.atualizaTempo();
    });

    this.pinta();
  },

  pinta() {
    const d = this.audio.duration;
    const cur = this.audio.currentTime || 0;
    const conhecido = Number.isFinite(d) && d > 0;
    const ratio = conhecido && !this.audio.ended ? Math.min(1, Math.max(0, cur / d)) : 0;

    if (this.progresso) this.progresso.style.transform = `scaleX(${ratio})`;
    if (this.slider) this.slider.value = String(Math.round(ratio * 1000));
    this.atualizaTempo();
  },

  atualizaTempo() {
    if (!this.tempo) return;

    const d = this.audio.duration;
    const cur = this.audio.currentTime || 0;
    const conhecido = Number.isFinite(d) && d > 0;

    if (!conhecido) {
      this.tempo.textContent = "0:00";
      this.slider?.setAttribute("aria-valuetext", "0:00");
      return;
    }

    if (this.audio.ended) {
      this.tempo.textContent = formataTempo(d);
      this.slider?.setAttribute("aria-valuetext", formataTempo(d));
      return;
    }

    const tocando = !this.audio.paused;
    if (cur > 0 || tocando) {
      const texto = `${formataTempo(cur)} / ${formataTempo(d)}`;
      this.tempo.textContent = texto;
      this.slider?.setAttribute("aria-valuetext", texto);
    } else {
      this.tempo.textContent = formataTempo(d);
      this.slider?.setAttribute("aria-valuetext", formataTempo(d));
    }
  },
};

// tintaNoAcento: espelho no cliente do guardrail WCAG 2.1 do
// TemaPlug.tinta_no_acento/1. acento claro pede tinta escura e vice-versa;
// o que não é hex #rrggbb não tem tinta própria e volta pro tema.
function tintaNoAcento(hex) {
  const achado = typeof hex === "string" && /^#[0-9a-f]{6}$/i.exec(hex);
  if (!achado) return null;

  const valor = parseInt(hex.slice(1), 16);
  const canais = [(valor >> 16) & 255, (valor >> 8) & 255, valor & 255].map(
    (canal) => {
      const c = canal / 255;
      return c <= 0.03928 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4;
    },
  );
  const luminancia =
    0.2126 * canais[0] + 0.7152 * canais[1] + 0.0722 * canais[2];

  return luminancia > 0.179 ? "#14101c" : "#faf6f1";
}

// a barra do navegador veste o fundo do canto. o chrome escolhe a
// primeira meta theme-color sem media, então a dinâmica mora antes das
// estáticas no <head>; sem canto tematizado, ela some e as metas do
// sistema voltam a decidir.
function atualizaThemeColorDinamico() {
  const fundo = getComputedStyle(document.documentElement)
    .getPropertyValue("--fundo")
    .trim();
  if (!fundo) return;

  let meta = document.querySelector(
    'meta[name="theme-color"][data-dinamico="true"]',
  );
  if (!meta) {
    meta = document.createElement("meta");
    meta.name = "theme-color";
    meta.dataset.dinamico = "true";
    document.head.prepend(meta);
  }
  meta.setAttribute("content", fundo);
}

// TemaCanto: visitar um canto veste a página inteira com o tema dele,
// não só o miolo (o chrome mora fora do wrapper .canto-tema). espelha
// o data-theme, o --acento e a tinta no acento do wrapper no <html> e
// devolve o que havia antes ao sair. na carga cheia o TemaPlug já
// estampa o tema certo; o hook cobre a navegação viva, que não passa
// pelo plug.
const TemaCanto = {
  mounted() {
    const raiz = document.documentElement;
    this.antes = {
      tema: raiz.getAttribute("data-theme"),
      acento: raiz.style.getPropertyValue("--acento"),
      tinta: raiz.style.getPropertyValue("--tinta-no-acento"),
    };
    this.espelhar();
    this.atualizarThemeColor();
  },

  updated() {
    this.espelhar();
    this.atualizarThemeColor();
  },

  destroyed() {
    const raiz = document.documentElement;
    if (this.antes.tema) raiz.setAttribute("data-theme", this.antes.tema);
    else raiz.removeAttribute("data-theme");
    if (this.antes.acento) raiz.style.setProperty("--acento", this.antes.acento);
    else raiz.style.removeProperty("--acento");
    if (this.antes.tinta)
      raiz.style.setProperty("--tinta-no-acento", this.antes.tinta);
    else raiz.style.removeProperty("--tinta-no-acento");

    const meta = document.querySelector('meta[name="theme-color"][data-dinamico="true"]');
    if (meta) meta.remove();
  },

  espelhar() {
    const raiz = document.documentElement;
    const tema = this.el.getAttribute("data-theme");
    const acento = this.el.style.getPropertyValue("--acento");
    const tintaInline = this.el.style.getPropertyValue("--tinta-no-acento");
    if (tema) raiz.setAttribute("data-theme", tema);
    else raiz.removeAttribute("data-theme");
    if (acento) {
      raiz.style.setProperty("--acento", acento);
      const tinta = tintaInline || tintaNoAcento(acento);
      if (tinta) raiz.style.setProperty("--tinta-no-acento", tinta);
      else raiz.style.removeProperty("--tinta-no-acento");
    } else {
      raiz.style.removeProperty("--acento");
      raiz.style.removeProperty("--tinta-no-acento");
    }
  },

  atualizarThemeColor() {
    atualizaThemeColorDinamico();
  },
};

// aplicar-tema: o canto guardou tema/cor novos; espelha no <html> para o
// site inteiro sem esperar o próximo carregamento (o TemaPlug estampa no
// root layout a cada página cheia). papel volta ao default sem atributo,
// deixando a lamparina (prefers-color-scheme) decidir a noite. a tinta
// no acento acompanha a cor, e a meta theme-color acompanha o preset.
window.addEventListener("phx:aplicar-tema", (e) => {
  const raiz = document.documentElement;
  const { tema, cor } = e.detail;
  const temaAntes = raiz.getAttribute("data-theme");

  if (tema && tema !== "papel") raiz.dataset.theme = tema;
  else delete raiz.dataset.theme;

  if (cor) {
    raiz.style.setProperty("--acento", cor);
    const tinta = tintaNoAcento(cor);
    if (tinta) raiz.style.setProperty("--tinta-no-acento", tinta);
    else raiz.style.removeProperty("--tinta-no-acento");
  } else {
    raiz.style.removeProperty("--acento");
    raiz.style.removeProperty("--tinta-no-acento");
  }

  if (temaAntes !== raiz.getAttribute("data-theme")) {
    atualizaThemeColorDinamico();
  }
});

const csrfToken = document
  .querySelector("meta[name='csrf-token']")
  .getAttribute("content");

// envia o form assim que o arquivo e escolhido; com auto_upload o
// o input e comum (nao live_file_input) e quem sobe e o hook via this.upload,
// depois da pessoa arrastar a foto no recorte redondo. cortar no cliente vira
// ~100KB em vez de 5MB de foto de celular. a versao anterior trocava
// input.files no meio do change do LiveView: corrida, upload ficava pendente
// pra sempre e o servidor respondia noreply em silencio.
const AvatarUpload = {
  mounted() {
    // o live_file_input escondido vem antes no dom: mira no input do recorte
    const input = this.el.querySelector(".canto__avatar-input");
    input.addEventListener("change", () => {
      const file = input.files && input.files[0];
      input.value = "";
      if (file) this.abrirRecorte(file);
    });
  },

  destroyed() {
    if (this.recorteFechar) this.recorteFechar();
  },

  abrirRecorte(file) {
    const url = URL.createObjectURL(file);
    const img = new Image();
    img.onload = () => this.montarRecorte(img, url);
    img.onerror = () => URL.revokeObjectURL(url);
    img.src = url;
  },

  montarRecorte(img, url) {
    const TAM = 280; // casa com .canto__recorte-area no canto.css
    const minZoom = Math.max(TAM / img.width, TAM / img.height);
    let zoom = minZoom;
    let dx = (TAM - img.width * zoom) / 2;
    let dy = (TAM - img.height * zoom) / 2;

    const overlay = document.createElement("div");
    overlay.className = "canto__recorte";
    overlay.setAttribute("role", "dialog");
    overlay.setAttribute("aria-modal", "true");
    overlay.setAttribute("aria-label", "recortar foto do canto");
    overlay.setAttribute("aria-describedby", "canto-recorte-ajuda");
    overlay.setAttribute("tabindex", "-1");
    overlay.innerHTML = `
      <div class="canto__recorte-caixa">
        <p class="canto__recorte-titulo">arruma a foto</p>
        <p class="canto__recorte-ajuda" id="canto-recorte-ajuda">
          arrasta pra enquadrar. com dois dedos (ou no controle abaixo) dá zoom.
        </p>
        <div class="canto__recorte-palco">
          <div class="canto__recorte-area"><img alt=""></div>
        </div>
        <input type="range" class="canto__recorte-zoom" aria-label="zoom"
               min="${minZoom}" max="${minZoom * 4}" step="${minZoom / 100}" value="${zoom}">
        <div class="canto__recorte-acoes">
          <button type="button" class="botao" data-usar>usar essa foto</button>
          <button type="button" class="botao botao--fantasma" data-cancelar>cancelar</button>
        </div>
      </div>`;

    const area = overlay.querySelector(".canto__recorte-area");
    const foto = overlay.querySelector("img");
    const slider = overlay.querySelector(".canto__recorte-zoom");
    const focoAnterior = document.activeElement;
    foto.src = url;

    const desenhar = () => {
      // a foto nunca deixa buraco: cobre sempre o circulo inteiro
      dx = Math.min(0, Math.max(TAM - img.width * zoom, dx));
      dy = Math.min(0, Math.max(TAM - img.height * zoom, dy));
      foto.style.transform = `translate(${dx}px, ${dy}px)`;
      foto.style.width = `${img.width * zoom}px`;
    };

    // um dedo/mouse faz pan; dois fazem pinch-to-zoom ancorado no ponto
    // sob os dedos. guardar os ponteiros num Map evita saltos quando um
    // dedo levanta e o outro continua: o pan recomeça da posição atual.
    const ponteiros = new Map();
    let pinca = null;

    const meio = (a, b) => ({ x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 });
    const distancia = (a, b) => Math.hypot(a.x - b.x, a.y - b.y);
    const limitarZoom = (valor) =>
      Math.min(minZoom * 4, Math.max(minZoom, valor));
    const posicaoNaArea = (x, y) => {
      const caixa = area.getBoundingClientRect();
      return { x: x - caixa.left, y: y - caixa.top };
    };

    const comecarPinca = () => {
      const [a, b] = [...ponteiros.values()];
      const centro = posicaoNaArea(meio(a, b).x, meio(a, b).y);
      pinca = {
        distancia: Math.max(1, distancia(a, b)),
        zoom,
        ancora: {
          x: (centro.x - dx) / zoom,
          y: (centro.y - dy) / zoom,
        },
      };
    };

    area.addEventListener("pointerdown", (e) => {
      try {
        area.setPointerCapture(e.pointerId);
      } catch {}
      ponteiros.set(e.pointerId, { x: e.clientX, y: e.clientY });
      if (ponteiros.size === 2) comecarPinca();
    });

    area.addEventListener("pointermove", (e) => {
      const anterior = ponteiros.get(e.pointerId);
      if (!anterior) return;
      ponteiros.set(e.pointerId, { x: e.clientX, y: e.clientY });

      if (ponteiros.size === 1) {
        dx += e.clientX - anterior.x;
        dy += e.clientY - anterior.y;
        desenhar();
      } else if (ponteiros.size === 2 && pinca) {
        const [a, b] = [...ponteiros.values()];
        const centro = posicaoNaArea(meio(a, b).x, meio(a, b).y);
        zoom = limitarZoom(pinca.zoom * (distancia(a, b) / pinca.distancia));
        dx = centro.x - pinca.ancora.x * zoom;
        dy = centro.y - pinca.ancora.y * zoom;
        slider.value = zoom;
        desenhar();
      }
    });

    const soltarPonteiro = (e) => {
      ponteiros.delete(e.pointerId);
      if (area.hasPointerCapture?.(e.pointerId))
        area.releasePointerCapture(e.pointerId);
      // com um dedo só, o pan segue da posição atual do dedo restante
      if (ponteiros.size < 2) pinca = null;
    };

    area.addEventListener("pointerup", soltarPonteiro);
    area.addEventListener("pointercancel", soltarPonteiro);

    slider.addEventListener("input", () => {
      const centro = { x: (TAM / 2 - dx) / zoom, y: (TAM / 2 - dy) / zoom };
      zoom = limitarZoom(parseFloat(slider.value));
      slider.value = zoom;
      dx = TAM / 2 - centro.x * zoom;
      dy = TAM / 2 - centro.y * zoom;
      desenhar();
    });

    const aoTecla = (e) => {
      if (e.key !== "Escape") return;
      e.preventDefault();
      fechar();
    };

    const fechar = () => {
      document.removeEventListener("keydown", aoTecla);
      URL.revokeObjectURL(url);
      overlay.remove();
      this.recorteFechar = null;
      if (
        focoAnterior &&
        focoAnterior !== document.body &&
        focoAnterior.isConnected &&
        typeof focoAnterior.focus === "function"
      ) {
        focoAnterior.focus();
      }
    };

    this.recorteFechar = fechar;
    document.addEventListener("keydown", aoTecla);

    overlay.addEventListener("click", (e) => {
      if (e.target === overlay) fechar();
    });
    overlay.querySelector("[data-cancelar]").addEventListener("click", fechar);
    overlay.querySelector("[data-usar]").addEventListener("click", () => {
      const escala = 512 / TAM;
      const canvas = document.createElement("canvas");
      canvas.width = canvas.height = 512;
      canvas
        .getContext("2d")
        .drawImage(img, dx * escala, dy * escala, img.width * zoom * escala, img.height * zoom * escala);
      canvas.toBlob((blob) => {
        if (!blob) return fechar();
        const leitor = new FileReader();
        leitor.onload = () => {
          // manda so o base64, sem o prefixo data:image/jpeg;base64,
          this.pushEvent("avatar", { data: leitor.result.split(",")[1] });
          fechar();
        };
        leitor.readAsDataURL(blob);
      }, "image/jpeg", 0.85);
    });

    desenhar();
    this.el.appendChild(overlay);
    overlay.querySelector("[data-usar]").focus();
  },
};

const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  params: { _csrf_token: csrfToken },
  hooks: { Composer, MdToolbar, ArrumarBlocos, FeedNovidade, TemaCanto, AvatarUpload, AudioPlayer, LeroRecorder, ...colocatedHooks },
});

// Show progress bar on live navigation and form submits
topbar.config({
  barColors: { 0: "#8b7bb8" },
  shadowColor: "rgba(0, 0, 0, .15)",
});

let axoLoading = null;
let axoAnimation = null;
let axoLoadingTimer = null;
const reducedMotion = window.matchMedia("(prefers-reduced-motion: reduce)");

const animateAxo = () => {
  if (!axoLoading || reducedMotion.matches || axoAnimation) return;

  axoAnimation = axoLoading.animate(
    [
      { transform: "translateY(0) rotate(-2deg)" },
      { transform: "translateY(-5px) rotate(2deg)" },
      { transform: "translateY(0) rotate(-2deg)" },
    ],
    { duration: 1800, iterations: Infinity, easing: "ease-in-out" },
  );
};

const showAxoLoading = () => {
  if (document.querySelector(".prosa-pagina")) {
    hideAxoLoading();
    return;
  }

  const axoSelectors = [".axo", ".passear__axo", ".convite__axo", ".boas-vindas__axo"];
  const mobileViewport = window.matchMedia("(max-width: 47.99rem)").matches;
  const axoAlreadyVisible = axoSelectors.some((selector) =>
    [...document.querySelectorAll(selector)].some((element) => element.getClientRects().length > 0),
  );

  if (mobileViewport || axoAlreadyVisible) {
    hideAxoLoading();
    return;
  }

  if (!axoLoading) {
    axoLoading = document.createElement("img");
    axoLoading.src = "/images/axo-swimming.png";
    axoLoading.alt = "";
    axoLoading.setAttribute("aria-hidden", "true");
    axoLoading.width = 80;
    axoLoading.height = 62;
    axoLoading.style.position = "fixed";
    axoLoading.style.right = "1rem";
    axoLoading.style.bottom = "1rem";
    axoLoading.style.zIndex = "100000";
    axoLoading.style.pointerEvents = "none";
    axoLoading.style.objectFit = "contain";
    document.body.appendChild(axoLoading);
  }

  axoLoading.hidden = false;
  animateAxo();
  if (axoAnimation) axoAnimation.play();
};

const hideAxoLoading = () => {
  if (axoLoadingTimer) {
    window.clearTimeout(axoLoadingTimer);
    axoLoadingTimer = null;
  }

  if (!axoLoading) return;

  axoLoading.hidden = true;
  if (axoAnimation) axoAnimation.pause();
};

reducedMotion.addEventListener("change", ({ matches }) => {
  if (matches && axoAnimation) {
    axoAnimation.cancel();
    axoAnimation = null;
  } else if (axoLoading && !axoLoading.hidden) {
    animateAxo();
  }
});

window.addEventListener("phx:page-loading-start", (_info) => {
  topbar.show(300);
  if (axoLoadingTimer) window.clearTimeout(axoLoadingTimer);
  axoLoadingTimer = window.setTimeout(() => {
    axoLoadingTimer = null;
    showAxoLoading();
  }, 300);
});
window.addEventListener("phx:page-loading-stop", (_info) => {
  topbar.hide();
  hideAxoLoading();
});

// connect if there are any LiveViews on the page
liveSocket.connect();

// expose liveSocket on window for web console debug logs and latency simulation:
// >> liveSocket.enableDebug()
// >> liveSocket.enableLatencySim(1000)  // enabled for duration of browser session
// >> liveSocket.disableLatencySim()
window.liveSocket = liveSocket;

// The lines below enable quality of life phoenix_live_reload
// development features:
//
//     1. stream server logs to the browser console
//     2. click on elements to jump to their definitions in your code editor
//
if (process.env.NODE_ENV === "development") {
  window.addEventListener(
    "phx:live_reload:attached",
    ({ detail: reloader }) => {
      // Enable server log streaming to client.
      // Disable with reloader.disableServerLogs()
      reloader.enableServerLogs();

      // Open configured PLUG_EDITOR at file:line of the clicked element's HEEx component
      //
      //   * click with "c" key pressed to open at caller location
      //   * click with "d" key pressed to open at function component definition location
      let keyDown;
      window.addEventListener("keydown", (e) => (keyDown = e.key));
      window.addEventListener("keyup", (_e) => (keyDown = null));
      window.addEventListener(
        "click",
        (e) => {
          if (keyDown === "c") {
            e.preventDefault();
            e.stopImmediatePropagation();
            reloader.openEditorAtCaller(e.target);
          } else if (keyDown === "d") {
            e.preventDefault();
            e.stopImmediatePropagation();
            reloader.openEditorAtDef(e.target);
          }
        },
        true,
      );

      window.liveReloader = reloader;
    },
  );
}
