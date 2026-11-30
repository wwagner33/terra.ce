"""Driver do dashboard no Chromium headless (Playwright), com comandos lidos da entrada padrão.

Uso:
    navegador.py [--url URL] [--saida PASTA] [--janela 1500x900] [--limite SEGUNDOS] <<'EOF'
    abrir ?pesquisa
    digitar "Token de acesso" "$TOKEN"
    clicar "Entrar"
    selecionar "Município" "Salitre"
    clicar "Gerar arquivos para o QGIS"
    foto salitre.png
    EOF

Comandos (argumentos com espaço entre aspas):
    abrir [CAMINHO]             carrega o dashboard (mais CAMINHO, ex.: ?pesquisa) e abre a barra lateral
    pagina ROTULO               clica no botão da barra lateral
    radio OPCAO                 marca a opção de um st.radio
    selecionar ROTULO OPCAO     escolhe OPCAO no st.selectbox de rótulo ROTULO
    digitar ROTULO TEXTO        preenche o st.text_input de rótulo ROTULO (não roda o script)
    clicar TEXTO                clica no botão que contém TEXTO
    esperar TEXTO [SEGUNDOS]    espera TEXTO aparecer
    foto ARQUIVO                captura a página inteira em PASTA/ARQUIVO
    baixar TEXTO ARQUIVO        clica no st.download_button com TEXTO e salva em PASTA/ARQUIVO
    largura                     falha se a página passar da largura da janela
    erros [REGEX]               falha se houver exceção do Streamlit, erro no console ou resposta
                                HTTP >= 400 (o que casar com REGEX é ignorado)
    js EXPRESSAO                avalia JavaScript na página e mostra o resultado
    pausa SEGUNDOS              espera um tempo fixo

Depois de cada ação, o driver espera o script do Streamlit terminar de rodar.
"""

import argparse
import json
import os
import re
import shlex
import sys
import time
from pathlib import Path

from playwright.sync_api import Error as ErroPlaywright
from playwright.sync_api import TimeoutError as TempoEsgotado
from playwright.sync_api import sync_playwright

PASTA_PADRAO = Path(os.environ.get("TMPDIR", "/tmp")) / "run-terra-ce" / "fotos"
APP_RODANDO = '[data-testid="stApp"][data-test-script-state="running"]'
APP_PARADO = '[data-testid="stApp"][data-test-script-state="notRunning"]'


class Navegador:
    def __init__(self, pagina, url, saida, limite):
        self.pagina = pagina
        self.url = url
        self.saida = saida
        self.limite = limite
        self.errosConsole = []
        self.falhasHttp = []
        # "Failed to load resource" não traz a URL; as respostas com erro vêm por "response".
        pagina.on("console", lambda m: m.type == "error" and not m.text.startswith("Failed to load resource")
                  and self.errosConsole.append(m.text))
        pagina.on("pageerror", lambda e: self.errosConsole.append(str(e)))
        pagina.on("response", lambda r: r.status >= 400 and self.falhasHttp.append(f"{r.status} {r.url}"))

    def aguardarExecucao(self):
        # Logo depois do clique o app ainda está "notRunning"; o rerun começa em seguida.
        try:
            self.pagina.wait_for_selector(APP_RODANDO, state="attached", timeout=1500)
        except TempoEsgotado:
            pass
        self.pagina.wait_for_selector(APP_PARADO, state="attached", timeout=self.limite * 1000)

    def assentar(self):
        """Espera mapas (iframes com tiles) e tabelas (canvas) terminarem de desenhar."""
        try:
            self.pagina.wait_for_load_state("networkidle", timeout=15000)
        except TempoEsgotado:
            pass
        self.pagina.wait_for_timeout(1000)

    def abrir(self, caminho=""):
        self.pagina.goto(self.url + caminho)
        self.pagina.wait_for_selector(APP_PARADO, state="attached", timeout=self.limite * 1000)
        self.abrirBarraLateral()

    def abrirBarraLateral(self):
        # O app usa initial_sidebar_state="collapsed": a barra começa fechada em qualquer largura.
        # A ferramenta de pesquisadores (?pesquisa) não tem barra lateral.
        barra = self.pagina.get_by_test_id("stSidebar")
        if barra.count() and barra.get_attribute("aria-expanded") != "true":
            self.pagina.get_by_test_id("stExpandSidebarButton").click()
            self.pagina.wait_for_selector('[data-testid="stSidebar"][aria-expanded="true"]')

    def pagina_(self, rotulo):
        self.abrirBarraLateral()
        self.pagina.get_by_test_id("stSidebar").get_by_role("button").filter(has_text=rotulo).click()
        self.aguardarExecucao()

    def radio(self, opcao):
        self.pagina.get_by_test_id("stRadio").get_by_text(opcao, exact=True).click()
        self.aguardarExecucao()

    def selecionar(self, rotulo, opcao):
        # Clicar no centro do st.selectbox pode cair no rótulo (quando ele quebra em duas
        # linhas) e não abre a lista; o input com role=combobox tem o rótulo como aria-label.
        self.pagina.get_by_role("combobox", name=rotulo, exact=True).click()
        # O texto digitado se soma ao valor atual da caixa; sem apagar, a busca não acha nada.
        self.pagina.keyboard.press("Control+A")
        self.pagina.keyboard.type(opcao)
        self.pagina.get_by_role("option", name=opcao, exact=True).click()
        self.aguardarExecucao()

    def digitar(self, rotulo, texto):
        self.pagina.get_by_label(rotulo, exact=True).fill(texto)

    def clicar(self, texto):
        self.pagina.get_by_role("button").filter(has_text=texto).click()
        self.aguardarExecucao()

    def esperar(self, texto, segundos=None):
        limite = float(segundos) if segundos else self.limite
        self.pagina.get_by_text(texto).first.wait_for(timeout=limite * 1000)

    def foto(self, arquivo):
        self.assentar()
        # O que rola é o stMain, não o body: o full_page do Playwright só pega a janela.
        janela = self.pagina.viewport_size
        altura = self.pagina.evaluate("() => document.querySelector('[data-testid=stMain]').scrollHeight")
        self.pagina.set_viewport_size({"width": janela["width"], "height": max(janela["height"], altura)})
        self.pagina.wait_for_timeout(500)
        caminho = self.saida / arquivo
        self.pagina.screenshot(path=caminho)
        self.pagina.set_viewport_size(janela)
        return str(caminho)

    def baixar(self, texto, arquivo):
        with self.pagina.expect_download(timeout=self.limite * 1000) as download:
            self.pagina.get_by_test_id("stDownloadButton").filter(has_text=texto).click()
        caminho = self.saida / arquivo
        download.value.save_as(caminho)
        return f"{caminho} ({caminho.stat().st_size / 1e6:.1f} MB)"

    def largura(self):
        medida = self.pagina.evaluate("""() => {
            const vw = document.documentElement.clientWidth;
            const largos = [...document.querySelectorAll('[data-testid]')]
                .filter(e => e.getBoundingClientRect().right > vw + 1)
                .map(e => e.dataset.testid);
            return {janela: vw, conteudo: document.documentElement.scrollWidth, passam: [...new Set(largos)].slice(0, 5)};
        }""")
        if medida["conteudo"] > medida["janela"]:
            raise AssertionError(f"a página passa da janela: {medida}")
        return f"ok, {medida['conteudo']} px"

    def erros(self, ignorar=None):
        excecoes = self.pagina.get_by_test_id("stException").all_inner_texts()
        console = [m for m in self.errosConsole if not (ignorar and re.search(ignorar, m))]
        http = [f for f in self.falhasHttp if not (ignorar and re.search(ignorar, f))]
        if excecoes or console or http:
            raise AssertionError(json.dumps({"excecoes": excecoes, "console": console, "http": http}, ensure_ascii=False))
        return "nenhum"

    def js(self, expressao):
        return json.dumps(self.pagina.evaluate(expressao), ensure_ascii=False)

    def pausa(self, segundos):
        self.pagina.wait_for_timeout(float(segundos) * 1000)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--url", default="http://127.0.0.1:8501/paineis/")
    parser.add_argument("--saida", type=Path, default=PASTA_PADRAO)
    parser.add_argument("--janela", default="1500x900")
    parser.add_argument("--limite", type=float, default=180, help="segundos para cada ação terminar")
    args = parser.parse_args()
    args.saida.mkdir(parents=True, exist_ok=True)
    largura, altura = (int(v) for v in args.janela.split("x"))

    with sync_playwright() as p:
        navegador = p.chromium.launch()
        pagina = navegador.new_page(viewport={"width": largura, "height": altura}, accept_downloads=True)
        driver = Navegador(pagina, args.url, args.saida, args.limite)
        comandos = {"pagina": driver.pagina_}
        for linha in sys.stdin:
            partes = shlex.split(linha, comments=True)
            if not partes:
                continue
            nome, argumentos = partes[0], partes[1:]
            acao = comandos.get(nome) or getattr(driver, nome, None)
            if nome.startswith("_") or not callable(acao):
                print(f"> {linha.strip()}\n  ERRO: comando desconhecido", flush=True)
                sys.exit(2)
            inicio = time.monotonic()
            try:
                resultado = acao(*argumentos)
            except (ErroPlaywright, AssertionError, TypeError) as erro:
                pagina.screenshot(path=args.saida / "erro.png")
                print(f"> {linha.strip()}\n  ERRO: {erro}\n  tela: {args.saida / 'erro.png'}", flush=True)
                sys.exit(1)
            sufixo = f": {resultado}" if resultado else ""
            print(f"> {linha.strip()}  [{time.monotonic() - inicio:.1f}s]{sufixo}", flush=True)
        navegador.close()


if __name__ == "__main__":
    main()
