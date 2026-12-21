# quintal: plano de migração postgres → sqlite + fly → homelab

v0.1, outubro 2026. plano de execução, documento vivo até o cutover. este plano
**reverte** a decisão registrada na spec v0.3 (§8.3, linha `banco`: "sqlite
considerado e rejeitado"); a reconciliação da spec faz parte da fase 5.

---

## 1. motivação

- matar o app `quintal-db` (fly postgres unmanaged: custo + responsabilidade de DR sem contrapartida).
- mover o quintal do fly para o homelab, onde já rodam `pds.zeetech.io`, `knot.zeetech.io` e `taina`.
- portabilidade + custo: quintal passa a ser **um container + um volume + um arquivo**. o destino do deploy (homelab hoje, vps amanhã) vira variável livre, não mudança de arquitetura.
- taina já migrou para sqlite: a stack zeetech converge para single-file, single-node. nenhum postgres roda no homelab.

## 2. por que a rejeição da spec não se sustenta

a rejeição de 2026-08 citava "escrita do jetstream concorrente com leitura web". fatos medidos em 2026-10:

- banco de prod: **10 MB, ~1000 linhas** (450 prosas, 352 visitas_eventos, 13 identidades) após ~2 meses.
- o banco **nunca está no caminho crítico de escrita do usuário**: a prosa vai para o PDS (escrita otimista) e chega no índice como eco do jetstream. o único escritor pesado é o GenServer único de ingestão.
- WAL + `busy_timeout` + transações `:immediate`: 1 escritor serializado + N leitores concorrentes é exatamente o modelo do sqlite. milhares de write tx/s em NVMe; a carga real é ordens de magnitude menor.
- homelab = disco local (melhor que volume de rede do fly).

**teto aceito de propósito**: uma máquina, uma região, para sempre (nesta arquitetura). se um dia quintal abrir ao público: mesmo artefato num VPS. se um dia virar índice de escala de rede: outra arquitetura (indexadores particionados ou volta ao PG); o schema segue portável, a porta de saída continua barata.

## 3. inventário de compatibilidade (já verificado no código)

| item | estado | ação |
| --- | --- | --- |
| `:map` (avatar, blob, items, links, audio_blob) | suportado pelo ecto_sqlite3 ≥ 0.19 (JSON em TEXT) | nenhuma |
| `{:array, :string}` (langs, blocos) | suportado (JSON em TEXT) | nenhuma |
| `utc_datetime_usec` | microssegundos preservados desde 0.17.2 (cursor do feed depende) | usar ecto_sqlite3 atual (~> 0.26) |
| upserts (`on_conflict` + `conflict_target`) | todos já passam conflict_target explícito, inclusive `:replace_all` em `Prosas.indexar` | nenhuma |
| `fragment("RANDOM()")` em passear.ex | funciona no sqlite | nenhuma |
| locks / ilike / push-pull / raw SQL em lib | inexistentes | nenhuma |
| `foreign_key_constraint/3` | **degrada**: sqlite não reporta nome de constraint → FK violation vira raise `Ecto.ConstraintError` em vez de erro de changeset | latente apenas: todos os caminhos FK já são guardados a montante (`Repo.exists?(Identidade)` na ingestão e nas menções). nenhum teste depende disso. registrar, não corrigir |
| `unique_constraint/3` | funciona (adapter deriva o nome pela convenção do ecto; nossos índices seguem a convenção) | nenhuma |
| migrations antigas | 2 usam SQL só-postgres: default `'[]'::jsonb` (blogrolls) e `unnest`/`array_agg`/`&&` (canto_blocos_sem_bio_links) | não rodam no sqlite → squash (fase 1) |
| testes `async: true` | sandbox do sqlite **não suporta async** (o gerador do phoenix emite `async: false` para sqlite3) | varredura (fase 1) |

## 4. fases

### fase 1 — código (branch, sem tocar em nada vivo)

- [x] `mix.exs`: remover `postgrex`, adicionar `{:ecto_sqlite3, "~> 0.26"}`.
- [x] `Quintal.Repo`: adapter → `Ecto.Adapters.SQLite3`.
- [x] `config/dev.exs`: `database: Path.expand("../quintal_dev.db", __DIR__)`, `pool_size: 5`.
- [x] `config/test.exs`: database em arquivo, `pool: Ecto.Adapters.SQL.Sandbox`, `pool_size: 5` (padrão do gerador phx sqlite3).
- [x] `config/runtime.exs` (prod): `DATABASE_URL` → `DATABASE_PATH` (ex.: `/data/quintal.db`), `pool_size: 5`, `default_transaction_mode: :immediate`. manter `force_ssl` com `rewrite_on: [:x_forwarded_proto]` (já é o formato reverse proxy).
- [x] squash das migrations: **1 migration baseline** com o schema atual (13 tabelas de dados). fonte da verdade: transcrever de `priv/repo/migrations/*` + schemas; conferir com `pg_dump --schema-only` de um banco dev. histórico postgres fica no git, não roda mais.
- [x] varredura `async: true` → `async: false` nos testes com DataCase/ConnCase (~25 arquivos). testes sem banco podem manter async.
- [x] `.gitignore`: `*.db`, `*.db-shm`, `*.db-wal`.
- [x] Dockerfile: entrypoint que roda `/app/bin/migrate` antes do server (substitui o `release_command` do fly).
- [x] `docker-compose.yml` (homelab): imagem, volume/bind em `/data` (**disco local, nunca NFS/SMB**), env `PHX_HOST=quintal.blog.br`, `PORT=8080`, `DATABASE_PATH=/data/quintal.db`, `SECRET_KEY_BASE` e `QUINTAL_SESSION_KEY` **idênticos aos do fly**.
- [ ] opcional (barato, decidir na execução): contadores de telemetria na `Ingestao` (eventos processados, duração do flush, erros busy). gatilho do batch de ingestão é telemetria, não achismo.

**fora do escopo (deferido de propósito)**: batch/fila na ingestão. o GenServer já é o ponto natural de buffer (mesmo padrão do cursor, que persiste a cada 5s), upserts idempotentes + cursor tornam replay seguro, ~30 linhas quando a telemetria pedir. custo: latência do flush nos updates de feed via pubsub.

**aceite da fase**: `mix test` verde contra sqlite; app sobe local, login e ingestão funcionam em dev.

### fase 2 — dados (ensaio local)

- [x] export do `quintal-db`: `psql \copy` por tabela → CSV (credencial repmgr está no `.pgpass` da máquina; não versionar). tabelas: identidades, prosas, prosa_imagens, recados, depoimentos, blogrolls, cantos, follows, visitas_eventos, visitas_lido_em, convites, sessoes, firehose_cursor.
- [x] transferir para a máquina local (via `fly proxy`, sem versionar os CSVs).
- [x] task one-off `mix quintal.importar_csv`: insere via schemas (tipos serializam arrays/maps/usec de graça). ordem respeita FKs: identidades primeiro.
- [x] ensaio (2026-12-21): importar num sqlite local, conferir as 13 contagens e todos os valores com o export, arrays (`langs`, `blocos`), maps (`audio_blob`, `avatar`), timestamps com microssegundos e bytes do blob de `sessoes`; `integrity_check` e `foreign_key_check` sem erros.

**rede de segurança**: o conteúdo (prosas, follows, recados, depoimentos, cantos, blogrolls) é índice reconstruível — o `Bootstrap.run/1` refaz tudo idempotente no próximo login de cada pessoa. só são locais de verdade: sessoes, convites, visitas_eventos, visitas_lido_em, cursor.

**aceite da fase**: import round-trip conferido localmente.

o importador aceita exatamente a saída padrão de `\\copy tabela to ... csv header`,
inclusive null `\\N`, arrays postgres, json, timestamps e blobs `\\x...`. exportar
os treze arquivos num diretório vazio e, com o sqlite já migrado e vazio, rodar:

```sh
mix quintal.importar_csv /caminho/do/export
```

a transação é única e as contagens importadas são impressas por tabela.

### fase 3 — deploy homelab (ainda sem tráfego)

- [ ] build da imagem, subir no homelab com o arquivo importado, proxy desligado para quintal.
- [ ] `Ingestao` retoma do cursor exportado e faz replay do gap via jetstream (janela de retenção do relay: dias).
- [ ] verificar: refresh de sessão existente sem re-login, página visitas renderiza, feed lê do índice.

### fase 4 — cutover (janela única, mudanças juntas)

- [ ] parar a máquina do `quintal` no fly (congela escritas; gap coberto pelo replay do cursor).
- [ ] re-apontar no reverse proxy do VPS: `quintal.blog.br` **e** `quintal.place` → túnel do homelab. DNS não muda → `client_id` oauth (`https://quintal.blog.br/oauth/client-metadata.json`), redirect URIs e cookies seguem válidos.
- [ ] verificar em prod: sessão viva sem re-login, postar uma prosa (escrita otimista + eco no índice), passear, recado → visitas.
- [ ] manter `quintal` e `quintal-db` no fly **parados mas vivos por 2–4 semanas** (rollback = re-apontar o proxy). depois destruir.

**aceite da fase**: 1 semana de operação normal no homelab, sem erro de banco nos logs.

### fase 5 — limpeza e reconciliação da spec

- [x] remover `fly.toml`, referências a fly e `quintal.fly.dev` do `check_origin`.
- [x] `docs/quintal-spec.md`: §8.3 linha `banco` → sqlite + rationale novo; §8.4 título "(postgres)" → "(sqlite)"; linha `dev e infra` → homelab; changelog v0.4 registrando a reversão.
- [ ] backup contínuo ligado: litestream **ou** cron `sqlite3 quintal.db ".backup ..."` → offsite (restic/taina/minIO). **nunca `cp` do arquivo vivo** (WAL); snapshots ZFS são bônus, não substituem offsite.
- [ ] arquivar este plano como concluído (ou virar seção da spec).

## 5. riscos e mitigação

| risco | mitigação |
| --- | --- |
| downtime de homelab (ISP/energia) maior que a retenção do jetstream | conteúdo self-heal via bootstrap no login; só se perdem visitas_eventos do gap. aceitar (uso kno-only) |
| SQLITE_BUSY sob escrita concorrente | WAL + busy_timeout (defaults do adapter) + `default_transaction_mode: :immediate`; telemetria avisa antes de virar problema; batch na ingestão é a válvula pronta |
| erro na conversão de tipos no import | fase 2 é ensaio local com conferência 1:1 antes de qualquer cutover |
| arquivo em filesystem de rede quebrar locking sutilmente | regra dura do compose: `/data` em disco local do host |
| perda do arquivo sqlite | backup contínuo da fase 5 ligado **antes** do cutover ser considerado estável |

## 6. gatilhos para revisitar (observáveis, não vibes)

- **batch de ingestão**: erros busy recorrentes ou lag de ingestão vs. cabeça do jetstream.
- **VPS**: quintal abrir ao público (ou primeira comunidade não-kno pedir convite). homelab não hospeda produto público: residencial, sem SLA, DDoS apontando pra casa.
- **postgres de volta**: só se precisar de mais de um nó de aplicação. schema portável mantém essa porta barata.

## 7. estimativa

2–4 dias de trabalho focado (fase 1 ≈ 1–2 dias, fases 2–4 ≈ 1 dia, fase 5 ≈ meio dia), a maior parte mecânica e verificação. nada bloqueante foi encontrado no código.
