---
name: run-terra-ce
description: Sobe, roda e dirige a pilha local do Terra.Ce a partir do código (PostGIS + terraGeoDataMiniServer + dashboard_fundiario_ceara). Use para rodar, iniciar, subir ou derrubar o dashboard ou o miniserver localmente, tirar screenshot/foto de uma página, testar uma mudança no navegador, chamar a API com token ou rodar os testes. Run, start, stop, screenshot, test the dashboard and the miniserver.
---

A pilha local sobe e desce com `.claude/skills/run-terra-ce/pilha.sh`, e o dashboard é
dirigido com `.claude/skills/run-terra-ce/navegador.py`: um driver em Playwright que lê
comandos da entrada padrão (abrir página, escolher opção, clicar, fotografar, baixar).
O miniserver é dirigido com `pilha.sh api ROTA`, que já manda o token JWT.

Todos os caminhos são relativos à raiz do terra.ce. Verificado no Fedora 44 com podman
5.8, Python 3.13 e curl; o `pilha.sh` usa o docker se não houver podman.

## Pré-requisitos

A malha fundiária real não está no git (tem nomes de pessoas). Sem `terraGeoDataMiniServer/datasets/malha_fundiaria_ceara.csv`,
a pilha sobe com dados sintéticos: `scripts/gerar_dados_sinteticos.py` do miniserver sorteia
lotes e nomes fictícios dentro dos limites reais dos municípios, a partir dos CSVs públicos
de `datasets/` (municípios, regiões e assentamentos, versionados na branch `dados-sinteticos`
do miniserver).

Venvs dos dois submódulos (cerca de 35 s cada) e o venv do driver, fora do projeto:

```bash
python3 -m venv terraGeoDataMiniServer/.venv && terraGeoDataMiniServer/.venv/bin/pip install -r terraGeoDataMiniServer/requirements-dev.txt
python3 -m venv dashboard_fundiario_ceara/.venv && dashboard_fundiario_ceara/.venv/bin/pip install -r dashboard_fundiario_ceara/requirements-dev.txt
python3 -m venv ~/.cache/run-terra-ce/venv && ~/.cache/run-terra-ce/venv/bin/pip install playwright
~/.cache/run-terra-ce/venv/bin/python -m playwright install --only-shell chromium
```

## Rodar (caminho do agente)

```bash
.claude/skills/run-terra-ce/pilha.sh subir     # do zero: 1min40s com dados reais, 46 s com sintéticos
```

Sobe só o que falta: container `terra_run_postgis` (porta 55432), carga dos CSVs,
miniserver em http://127.0.0.1:58000 e dashboard em http://127.0.0.1:8501/paineis/.
`DADOS` escolhe a carga: `reais` (233.366 lotes de `datasets/`), `sinteticos` (58.627 lotes
gerados em `/tmp/run-terra-ce/datasets-sinteticos`, sempre os mesmos) ou `auto`, o padrão,
que usa os reais quando a malha está em `datasets/`. Portas trocam com `PORTA_BANCO`,
`PORTA_API` e `PORTA_DASHBOARD`; o container, com `CONTAINER_BANCO`; venvs, com
`VENV_MINISERVER` e `VENV_DASHBOARD`. Logs e PIDs ficam em `$TMPDIR/run-terra-ce/` (`/tmp`).

Uma segunda pilha, com dados sintéticos, ao lado da primeira (verificado):

```bash
TMPDIR=/tmp/pilha2 CONTAINER_BANCO=terra_run_sintetico PORTA_BANCO=55433 PORTA_API=58001 \
  PORTA_DASHBOARD=8502 DADOS=sinteticos .claude/skills/run-terra-ce/pilha.sh subir
```

As mesmas variáveis valem para `estado`, `api` e `descer` dessa pilha.

| comando | o que faz |
|---|---|
| `pilha.sh estado` | mostra o que está no ar e quais dados o banco tem |
| `pilha.sh api "geojson?municipio=salitre&tolerance=0"` | GET no miniserver com token válido |
| `pilha.sh token-pesquisa [DIAS]` | token de pesquisador para a ferramenta `?pesquisa` (exportação para o QGIS) |
| `pilha.sh reiniciar` | reinicia miniserver e dashboard (depois de mudar código); mantém o banco |
| `pilha.sh descer` | para tudo e remove o container |

Dirigir o dashboard (exemplo verificado; o pacote de Salitre fica pronto em 2 s). Desde a
1.3.1, a exportação para o QGIS não está no menu: abre em `?pesquisa`, com token de pesquisador.

```bash
TOKEN=$(.claude/skills/run-terra-ce/pilha.sh token-pesquisa)
~/.cache/run-terra-ce/venv/bin/python .claude/skills/run-terra-ce/navegador.py <<EOF
abrir ?pesquisa
digitar "Token de acesso" "$TOKEN"
clicar "Entrar"
selecionar "Município" "Salitre"
clicar "Gerar arquivos para o QGIS"
foto exportar.png
baixar "salitre-shapefile.zip" salitre-shapefile.zip
largura
erros "i.imgur.com"
EOF
```

Cada linha é ecoada com o tempo gasto; no primeiro erro o driver salva `erro.png` e sai com
código 1. Fotos e downloads vão para `/tmp/run-terra-ce/fotos/` (`--saida` muda). Olhe a
foto com o Read antes de concluir qualquer coisa.

| comando | o que faz |
|---|---|
| `abrir` | carrega o dashboard e abre a barra lateral |
| `pagina ROTULO` | clica no botão da barra lateral |
| `radio OPCAO` / `selecionar ROTULO OPCAO` / `clicar TEXTO` | interagem e esperam o rerun do Streamlit terminar |
| `esperar TEXTO [SEGUNDOS]` | espera um texto aparecer |
| `foto ARQUIVO` | captura a página inteira, depois que mapas e tabelas terminam de desenhar |
| `baixar TEXTO ARQUIVO` | salva o arquivo de um `st.download_button` |
| `largura` | falha se a página passar da largura da janela (rolagem horizontal) |
| `erros [REGEX]` | falha com exceção do Streamlit, erro no console ou resposta HTTP >= 400 |
| `js EXPRESSAO` / `pausa SEGUNDOS` | avalia JavaScript / espera |

Opções: `--janela 1500x900`, `--limite 180` (segundos por ação), `--url`.

## Rodar (caminho humano)

`pilha.sh subir` e abrir http://127.0.0.1:8501/paineis/ no navegador. `pilha.sh descer` ao terminar.

## Testes e invocação direta

Não precisam da pilha no ar:

```bash
(cd terraGeoDataMiniServer && .venv/bin/python -m pytest -q)      # 134 testes na branch dados-sinteticos
(cd dashboard_fundiario_ceara && .venv/bin/python -m pytest -q)   # 320 testes, usam AppTest e API simulada
(cd dashboard_fundiario_ceara && .venv/bin/python scripts/gerarPacoteQgis.py municipio salitre --destino /tmp/run-terra-ce/pacotes --sobrescrever)
(cd terraGeoDataMiniServer && .venv/bin/python scripts/gerar_dados_sinteticos.py --saida datasets_sinteticos)  # 9 s
```

## Armadilhas

- **O `JWT_SECRET` do `dashboard_fundiario_ceara/.streamlit/secrets.toml` vence a variável
  de ambiente** (o `streamlit run` copia o arquivo para o ambiente). O `pilha.sh` lê esse
  valor e o passa ao miniserver; sem o arquivo, gera um segredo em `/tmp/run-terra-ce/jwt`.
  Com outro segredo, o miniserver responde 401 a todo token do dashboard.
- **O PostGIS responde duas vezes ao subir.** A imagem roda os scripts de inicialização num
  servidor temporário, só no socket, e depois o reinicia. `pg_isready` pelo socket passa aos
  5 s e o servidor some em seguida; por isso o script testa pela rede (`-h 127.0.0.1`), que só
  responde no servidor definitivo, aos 10 s.
- **Venv movido de pasta quebra os scripts de `.venv/bin`** (gunicorn, pytest, pip): o shebang
  guarda o caminho antigo e falha com "interpretador incorreto". Foi o caso do venv do miniserver,
  criado quando o projeto se chamava `ccterra/` (recriado em 29/10/2026 com `venv --clear`).
  `python -m` sempre funciona, por isso o `pilha.sh` usa `python -m gunicorn`.
- **Não use `pkill -f` para parar os servidores**: o padrão casa com o próprio shell do
  comando, que morre junto (saída 144). O `pilha.sh` guarda os PIDs e mata o grupo do `setsid`.
- **A barra lateral começa recolhida** em qualquer largura (`initial_sidebar_state="collapsed"`);
  os botões existem no DOM, mas ocultos. O `abrir` e o `pagina` a abrem com `stExpandSidebarButton`.
- **Não espere `networkidle` para saber se o Streamlit terminou.** O sinal é o atributo
  `data-test-script-state` do `[data-testid=stApp]` (`running` / `notRunning`), e logo depois
  do clique ele ainda mostra `notRunning` por alguns décimos de segundo. As tabelas
  (`st.dataframe`, em canvas) são desenhadas depois disso; uma foto imediata sai com a tabela vazia.
- **O `full_page` do Playwright só pega a janela**: quem rola é o `stMain`, não o `body`.
  O `foto` aumenta a janela até a altura do `stMain` antes de capturar.
- **`st.selectbox`**: clicar no centro do widget pode cair no rótulo, quando ele quebra em duas
  linhas, e a lista não abre. O alvo certo é o `combobox` com o rótulo como nome acessível. O
  texto digitado se soma ao valor atual, então é preciso Ctrl+A antes. As opções são o texto
  exibido: "Salitre" na página de exportação, "quixada" e "CARIRI" na Malha Fundiária.
- **A página Início tem dois 403** em imagens do IDACE no `i.imgur.com`; num Chrome comum
  elas também aparecem quebradas. É do app, não da pilha; ignore com `erros "i.imgur.com"`.
- **Tempos**: Gráficos e Quadros e os mapas levam de 10 a 20 s no primeiro acesso; o pacote do
  estado na página de exportação, cerca de 75 s. O `--limite` padrão (180 s) cobre os dois.
  Com dados sintéticos, cada página abre em poucos segundos.
- **Trocar de dados exige `descer`.** Com `DADOS=auto`, a pilha fica com o que já está no banco;
  um `DADOS` explícito diferente do carregado é recusado ("o banco tem dados sinteticos; rode
  descer antes..."). Quem diz o que foi carregado é `$TMPDIR/run-terra-ce/dados`.
- **O Mapa de Concentração só calcula o Gini de municípios com 200 lotes ou mais**
  (`LIMITE_MINIMO_IMOVEIS`); abaixo disso, o município fica amarelo. Por isso o gerador põe
  pelo menos 250 lotes em cada um. Com `--lotes-por-municipio` menor, o mapa fica amarelo.
- **O Mapa da Malha Fundiária mostra menos lotes que os Gráficos.** `/geojson` simplifica com
  0,001° por padrão, e os lotes pequenos somem: em Quixadá, 1.626 de 1.999 nos dados reais.
  É do app, não da pilha; a exportação para o QGIS pede `tolerance=0` e vem completa.

## Solução de problemas

- **`wait_for_selector ... resolved to hidden <section aria-expanded="false" data-testid="stSidebar">`**:
  barra lateral recolhida. Comece o roteiro com `abrir`.
- **`Locator.click: Timeout ... get_by_role("option", name=...)`, com a página toda selecionada em `erro.png`**:
  o clique não abriu a caixa e o Ctrl+A pegou a página. O rótulo passado ao `selecionar` tem
  de ser o rótulo exato do widget.
- **`... gunicorn: ... interpretador incorreto`**: venv movido de pasta. Recrie com
  `python3 -m venv --clear .venv` e reinstale o `requirements-dev.txt`.
