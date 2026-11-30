#!/usr/bin/env bash
# Pilha local do Terra.Ce a partir do código dos submódulos: PostGIS em container,
# carga dos CSVs do miniserver, miniserver (gunicorn) e dashboard (Streamlit).
#
#   pilha.sh subir        sobe o que faltar (banco, carga, miniserver, dashboard)
#   pilha.sh estado       mostra o que está no ar
#   pilha.sh api ROTA     GET autenticado no miniserver (ex.: "regioes", "geojson?municipio=salitre")
#   pilha.sh reiniciar    reinicia miniserver e dashboard, sem refazer a carga
#   pilha.sh descer       para tudo e remove o container do banco
#
# DADOS=reais carrega datasets/ do miniserver; DADOS=sinteticos gera e carrega dados
# fictícios; o padrão (auto) usa os reais quando a malha fundiária está em datasets/.
set -euo pipefail

RAIZ=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
MINISERVER=$RAIZ/terraGeoDataMiniServer
DASHBOARD=$RAIZ/dashboard_fundiario_ceara
VENV_MINISERVER=${VENV_MINISERVER:-$MINISERVER/.venv}
VENV_DASHBOARD=${VENV_DASHBOARD:-$DASHBOARD/.venv}
ESTADO=${TMPDIR:-/tmp}/run-terra-ce
CONTAINER=${CONTAINER_BANCO:-terra_run_postgis}
IMAGEM_BANCO=docker.io/postgis/postgis:17-3.5
PORTA_BANCO=${PORTA_BANCO:-55432}
PORTA_API=${PORTA_API:-58000}
PORTA_DASHBOARD=${PORTA_DASHBOARD:-8501}
BASE_DASHBOARD=paineis  # baseUrlPath do .streamlit/config.toml
MOTOR=$(command -v podman || command -v docker || true)
DADOS=${DADOS:-auto}

mkdir -p "$ESTADO"

falhar() { echo "ERRO: $*" >&2; exit 1; }

case "$DADOS" in
    auto | reais | sinteticos) ;;
    *) falhar "DADOS deve ser auto, reais ou sinteticos" ;;
esac

portaOcupada() { (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null; }

vivo() { [ -f "$ESTADO/$1.pid" ] && kill -0 "$(cat "$ESTADO/$1.pid")" 2>/dev/null; }

# O `streamlit run` copia o JWT_SECRET do .streamlit/secrets.toml para o ambiente,
# e ele vence a variável. Então o miniserver tem de usar o mesmo segredo.
segredoJwt() {
    local secrets=$DASHBOARD/.streamlit/secrets.toml
    if [ -f "$secrets" ] && grep -q '^JWT_SECRET' "$secrets"; then
        "$VENV_DASHBOARD/bin/python" -c 'import sys, tomllib; print(tomllib.load(open(sys.argv[1], "rb"))["JWT_SECRET"].strip())' "$secrets"
        return
    fi
    if [ ! -s "$ESTADO/jwt" ]; then
        (umask 077; python3 -c 'import secrets; print(secrets.token_urlsafe(48))' > "$ESTADO/jwt")
    fi
    cat "$ESTADO/jwt"
}

# Segredo local da ferramenta de pesquisadores (/paineis/?pesquisa), gerado uma vez.
segredoPesquisa() {
    if [ ! -s "$ESTADO/pesquisa" ]; then
        (umask 077; python3 -c 'import secrets; print(secrets.token_urlsafe(48))' > "$ESTADO/pesquisa")
    fi
    cat "$ESTADO/pesquisa"
}

exportarAmbienteMiniserver() {
    # TABLE_DADOS_RESERVATORIOS: o mesmo nome da docker-compose.stack.yml; o padrão do
    # config.py é "reseratorios_ceara" (sic).
    export DATABASE_TYPE=postgres POSTGRES_HOST=127.0.0.1 POSTGRES_PORT=$PORTA_BANCO \
        POSTGRES_USER=terra POSTGRES_PASSWORD=teste_local POSTGRES_DB=geodata \
        TABLE_DADOS_RESERVATORIOS=reservatorios_ceara
    JWT_SECRET=$(segredoJwt)
    export JWT_SECRET
}

subirBanco() {
    [ -n "$MOTOR" ] || falhar "podman ou docker não encontrado"
    if [ "$("$MOTOR" inspect -f '{{.State.Running}}' "$CONTAINER" 2>/dev/null)" != "true" ]; then
        portaOcupada "$PORTA_BANCO" && falhar "porta $PORTA_BANCO ocupada (defina PORTA_BANCO)"
        "$MOTOR" rm -f -v "$CONTAINER" >/dev/null 2>&1 || true
        echo "banco: criando o container $CONTAINER na porta $PORTA_BANCO"
        "$MOTOR" run -d --name "$CONTAINER" -e POSTGRES_USER=terra -e POSTGRES_PASSWORD=teste_local \
            -e POSTGRES_DB=geodata -p "127.0.0.1:$PORTA_BANCO:5432" "$IMAGEM_BANCO" >/dev/null
    fi
    # Pela rede, e não pelo socket: durante os scripts de inicialização da imagem, um
    # servidor temporário responde no socket e depois é reiniciado.
    for _ in $(seq 1 60); do
        "$MOTOR" exec "$CONTAINER" pg_isready -q -h 127.0.0.1 -U terra -d geodata && break
        sleep 1
    done
    "$MOTOR" exec "$CONTAINER" pg_isready -q -h 127.0.0.1 -U terra -d geodata || falhar "o banco não respondeu"
    echo "banco: pronto"
}

carregarDados() {
    local lotes carregados origem=$DADOS pasta=$MINISERVER/datasets
    lotes=$("$MOTOR" exec "$CONTAINER" psql -U terra -d geodata -tAc 'select count(*) from malha_fundiaria_ceara' 2>/dev/null || echo 0)
    if [ "${lotes:-0}" -gt 0 ]; then
        # Com DADOS=auto, fica o que já está no banco; a troca só é recusada quando pedida.
        carregados=$(cat "$ESTADO/dados" 2>/dev/null || echo desconhecidos)
        if [ "$DADOS" != auto ] && [ "$carregados" != "$DADOS" ]; then
            falhar "o banco tem dados $carregados; rode descer antes de subir com dados $DADOS"
        fi
        echo "carga: já feita ($lotes lotes, dados $carregados)"
        return
    fi
    if [ "$origem" = auto ]; then
        if [ -f "$pasta/malha_fundiaria_ceara.csv" ]; then origem=reais; else origem=sinteticos; fi
    fi
    if [ "$origem" = sinteticos ]; then
        pasta=$ESTADO/datasets-sinteticos
        if [ ! -s "$pasta/malha_fundiaria_ceara.csv" ]; then
            echo "carga: gerando dados sintéticos em $pasta"
            "$VENV_MINISERVER/bin/python" "$MINISERVER/scripts/gerar_dados_sinteticos.py" --saida "$pasta" > "$ESTADO/geracao.log" 2>&1 \
                || { tail -20 "$ESTADO/geracao.log" >&2; falhar "a geração falhou; log em $ESTADO/geracao.log"; }
            sed 's/^/carga: /' "$ESTADO/geracao.log"
        fi
    fi
    echo "carga: importando os CSVs de $pasta (dados $origem)"
    (cd "$MINISERVER" && exportarAmbienteMiniserver && DATASETS_DIR=$pasta "$VENV_MINISERVER/bin/python" importer_all.py > "$ESTADO/carga.log" 2>&1) \
        || { tail -20 "$ESTADO/carga.log" >&2; falhar "a carga falhou; log em $ESTADO/carga.log"; }
    grep -A6 'RESUMO DA IMPORTA' "$ESTADO/carga.log" | sed 's/^/carga: /'
    echo "$origem" > "$ESTADO/dados"
}

subirMiniserver() {
    if vivo miniserver; then echo "miniserver: já no ar"; return; fi
    portaOcupada "$PORTA_API" && falhar "porta $PORTA_API ocupada (defina PORTA_API)"
    # `python -m gunicorn`: o script .venv/bin/gunicorn pode ter o shebang de outra pasta.
    (cd "$MINISERVER" && exportarAmbienteMiniserver && exec setsid "$VENV_MINISERVER/bin/python" -m gunicorn \
        data_service.main:app --worker-class uvicorn.workers.UvicornWorker \
        --bind "127.0.0.1:$PORTA_API" --workers 2 --timeout 300) > "$ESTADO/miniserver.log" 2>&1 < /dev/null &
    echo $! > "$ESTADO/miniserver.pid"
    curl -sf --retry 30 --retry-connrefused --retry-delay 1 -o /dev/null "http://127.0.0.1:$PORTA_API/health" \
        || { tail -20 "$ESTADO/miniserver.log" >&2; falhar "o miniserver não subiu; log em $ESTADO/miniserver.log"; }
    echo "miniserver: http://127.0.0.1:$PORTA_API"
}

subirDashboard() {
    if vivo dashboard; then echo "dashboard: já no ar"; return; fi
    portaOcupada "$PORTA_DASHBOARD" && falhar "porta $PORTA_DASHBOARD ocupada (defina PORTA_DASHBOARD)"
    (cd "$DASHBOARD" && JWT_SECRET=$(segredoJwt) PESQUISA_SECRET=$(segredoPesquisa) DATA_SERVICE_URL="http://127.0.0.1:$PORTA_API" exec setsid \
        "$VENV_DASHBOARD/bin/python" -m streamlit run app.py --server.port "$PORTA_DASHBOARD" \
        --server.address 127.0.0.1 --server.headless true) > "$ESTADO/dashboard.log" 2>&1 < /dev/null &
    echo $! > "$ESTADO/dashboard.pid"
    curl -sf --retry 30 --retry-connrefused --retry-delay 1 -o /dev/null \
        "http://127.0.0.1:$PORTA_DASHBOARD/$BASE_DASHBOARD/_stcore/health" \
        || { tail -20 "$ESTADO/dashboard.log" >&2; falhar "o dashboard não subiu; log em $ESTADO/dashboard.log"; }
    echo "dashboard: http://127.0.0.1:$PORTA_DASHBOARD/$BASE_DASHBOARD/"
}

parar() {
    if vivo "$1"; then
        kill -- "-$(cat "$ESTADO/$1.pid")" 2>/dev/null || kill "$(cat "$ESTADO/$1.pid")"
        for _ in $(seq 1 20); do vivo "$1" || break; sleep 0.5; done
        echo "$1: parado"
    fi
    rm -f "$ESTADO/$1.pid"
}

api() {
    local token
    token=$("$VENV_MINISERVER/bin/python" - "$(segredoJwt)" <<'EOF'
import sys, time, jwt
agora = int(time.time())
print(jwt.encode({"sub": "run-terra-ce", "iss": "dashboard_fundiario_ceara", "aud": "terra-geodata-mini-server",
                  "iat": agora, "exp": agora + 1800}, sys.argv[1], algorithm="HS256"))
EOF
)
    curl -sf -H "Authorization: Bearer $token" "http://127.0.0.1:$PORTA_API/$1"
}

estado() {
    echo "banco: $("$MOTOR" inspect -f '{{.State.Status}}' "$CONTAINER" 2>/dev/null || echo ausente) (dados $(cat "$ESTADO/dados" 2>/dev/null || echo '?'))"
    for servico in miniserver dashboard; do
        if vivo "$servico"; then echo "$servico: no ar (pid $(cat "$ESTADO/$servico.pid"), log $ESTADO/$servico.log)"
        else echo "$servico: parado"; fi
    done
}

case "${1:-}" in
    subir) subirBanco; carregarDados; subirMiniserver; subirDashboard ;;
    estado) estado ;;
    api) [ -n "${2:-}" ] || falhar "uso: pilha.sh api ROTA"; api "$2" ;;
    token-pesquisa) (cd "$DASHBOARD" && PESQUISA_SECRET=$(segredoPesquisa) "$VENV_DASHBOARD/bin/python" \
        -m modules.acessoPesquisa --pesquisador "run-terra-ce" --dias "${2:-1}" | tail -1) ;;
    reiniciar) parar dashboard; parar miniserver; subirMiniserver; subirDashboard ;;
    descer)
        parar dashboard; parar miniserver
        [ -n "$MOTOR" ] && "$MOTOR" rm -f -v "$CONTAINER" >/dev/null 2>&1 && echo "banco: container removido"
        rm -rf "$ESTADO/jwt" "$ESTADO/dados" "$ESTADO/datasets-sinteticos"
        ;;
    *) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
