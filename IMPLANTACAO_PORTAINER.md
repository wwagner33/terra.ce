# Implantação da stack do Terra.Ce no Portainer

A stack atual foi criada pela linha de comando do servidor (`docker compose`), e
por isso o Portainer avisa que o controle sobre ela é limitado. Este roteiro
recria a stack pelo Portainer, que passa a gerenciá-la por completo, **sem
perder os dados**: o volume do Postgres é reaproveitado.

Arquivos usados, na raiz do superprojeto:

- `docker-compose.stack.yml`: a stack para colar no Portainer;
- `stack.env.example`: o modelo das variáveis.

A indisponibilidade esperada é de poucos minutos: com
`IMPORTAR_DADOS_NA_INICIALIZACAO=false`, o miniserver não recarrega os CSVs ao subir.

Os containers da stack se chamam `terrace-postgres`, `terrace-gdmserver` e
`terrace-dashboard`. Os atuais têm outros nomes (por exemplo `terra_postgis`,
`terra_geodata_mini_server_v120` e `dashboard_fundiario_ce`); abaixo eles são
chamados de "container atual do Postgres", "do miniserver" e "do dashboard".

## 1. Inventário (antes de parar qualquer coisa)

No Portainer, anote os valores abaixo. Todos aparecem na página de cada
container, na seção *Env*, ou em *Inspect*.

| Onde | O que anotar | Variável da stack |
|---|---|---|
| Container atual do Postgres | `PG_MAJOR` e `POSTGIS_VERSION` | `POSTGIS_TAG`, no formato `PG_MAJOR-POSTGIS maior.menor`, por exemplo `17-3.5` |
| Container atual do Postgres | `POSTGRES_PASSWORD`, `POSTGRES_USER`, `POSTGRES_DB` | mesmos nomes |
| Container atual do Postgres, seção *Volumes* | nome do volume montado em `/var/lib/postgresql/data` | `POSTGRES_VOLUME` |
| Container atual do miniserver | `JWT_SECRET` e os `TABLE_*` | mesmos nomes |
| Container atual do dashboard | `CARTO_API_KEY`, se existir | `CARTO_API_KEY` |

Confira que a tag de `POSTGIS_TAG` existe em <https://hub.docker.com/r/postgis/postgis/tags>.
Ela precisa ter **a mesma versão principal do Postgres** que está rodando hoje;
outra versão principal não abre o volume atual.

Copie `stack.env.example` para um arquivo **fora do repositório** (por exemplo
`stack.env` no seu computador) e preencha. Sem aspas em nenhum valor. Os
`TABLE_*` só precisam ser preenchidos se forem diferentes dos padrões do modelo.

## 2. Backup do banco

No Portainer, abra o console do container atual do Postgres (*Console*, `/bin/bash`, *Connect*) e rode:

```bash
pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Fc -f /var/lib/postgresql/data/backup_antes_portainer.dump
```

O arquivo fica dentro do volume, que será mantido. Se você tiver SSH no
servidor, prefira tirar a cópia para fora:

```bash
docker exec NOME_DO_CONTAINER_ATUAL_DO_POSTGRES pg_dump -U terra -d geodata -Fc > geodata_$(date +%F).dump
```

## 3. Remover os containers antigos (não os volumes)

Em *Containers*, selecione os três containers atuais (dashboard, miniserver e
Postgres), clique em *Stop* e depois em *Remove*. **Não marque** a opção de
remover volumes. Não remova a stack antiga pela tela de *Stacks* nem o volume em
*Volumes*.

**Não pule este passo.** Como a stack nova usa outros nomes, o Portainer não
acusa conflito se os antigos continuarem lá, e um segundo Postgres subiria no
mesmo volume, o que corrompe o banco. Confira que os três antigos sumiram da
lista antes de seguir.

## 4. Criar a stack no Portainer

1. *Stacks → Add stack*.
2. Nome: `terrace` (ou outro de sua preferência).
3. *Build method*: *Web editor*. Cole o conteúdo de `docker-compose.stack.yml`.
4. Em *Environment variables*, use *Load variables from .env file* e escolha o
   arquivo preenchido. Confira que os valores aparecem sem aspas.
5. Clique em *Deploy the stack*.

Se faltar uma variável obrigatória, o Portainer recusa a implantação com uma
mensagem que diz qual é.

## 5. Acompanhar a subida

1. `terrace-postgres` fica *healthy* em segundos.
2. `terrace-gdmserver` sobe em segundos: com `IMPORTAR_DADOS_NA_INICIALIZACAO=false`
   (padrão), os logs mostram `Importação na inicialização desativada.` e depois
   `Iniciando Gunicorn`, e os dados vêm do volume do Postgres. Com `true`, ele
   refaz a carga dos CSVs antes (aparece `RESUMO DA IMPORTAÇÃO UNIFICADA`), o que
   leva de 2 a 5 minutos; o healthcheck espera até 15.
3. `terrace-dashboard` sobe logo. Até o miniserver terminar, as páginas de
   dados mostram "Não foi possível carregar os dados".

## 6. Conferir

- <https://terrace.virtual.ufc.br/paineis> abre todas as páginas com dados.
- Os mapas usam o fundo da CARTO. Se aparecer o do OpenStreetMap, falta
  `CARTO_API_KEY`.
- A Malha Fundiária mostra "Pessoa física (protegido pela LGPD)" no lugar dos
  nomes de pessoas físicas.
- O mapa de Assentamentos mostra o número real de assentamentos. Se havia
  duplicatas, a contagem cai.
- Os três containers aparecem como *healthy* ou *running*.

Depois de conferir, apague o backup de dentro do volume, se tiver criado:
`rm /var/lib/postgresql/data/backup_antes_portainer.dump` no console do `terrace-postgres`.

## Atualizações futuras

As imagens estão fixadas por versão. Para atualizar, em *Stacks → terrace*,
mude `TGDM_TAG` e `DFUNDCE_TAG` nas variáveis e clique em *Update the stack*
com *Re-pull image* ligado. Quando sair versão nova dos dois, atualize os dois juntos.
A 1.3.1 é só do dashboard: `DFUNDCE_TAG=1.3.1` com `TGDM_TAG=1.3.0`.

## Acesso de pesquisadores à exportação para o QGIS

Desde a 1.3.1 do dashboard, a exportação para o QGIS saiu do menu. Ela abre em
<https://terrace.virtual.ufc.br/paineis/?pesquisa> e só com um token de acesso
gerado por você, com o nome do pesquisador e a data de expiração.

1. Uma vez só: gere um segredo no seu computador com
   `python3 -c "import secrets; print(secrets.token_urlsafe(48))"`, ponha em
   `PESQUISA_SECRET` nas variáveis da stack (sem aspas, diferente do `JWT_SECRET`)
   e atualize a stack. Sem ele, a página mostra que a ferramenta não está habilitada.
2. Para cada pesquisador, em *Containers → terrace-dashboard → Console*
   (`/bin/bash`, *Connect*):

   ```bash
   python -m modules.acessoPesquisa --pesquisador "Maria Souza (UFC)" --ate 2027-03-31
   ```

   Envie ao pesquisador o endereço e o token (a última linha). Anote o identificador
   mostrado pelo comando.
3. Para cortar um acesso antes do prazo, ponha o identificador em
   `PESQUISA_TOKENS_REVOGADOS` (vários separados por vírgula) e atualize a stack.
   Trocar o `PESQUISA_SECRET` corta todos.

Os logs do `terrace-dashboard` registram cada entrada e cada pacote pedido, em
linhas que começam com `[pesquisa]`.

## Carregar uma malha nova

Desde a 1.3.0, a imagem do miniserver não traz os CSVs: eles têm dados pessoais e não
podem ir para o Docker Hub. A carga troca o conteúdo da tabela numa transação só: os lotes
que saíram da malha não ficam no banco, e uma falha no meio deixa a malha anterior intacta.

O console do Portainer abre dentro de um container e não alcança as pastas do servidor.
Sem SSH no servidor, a malha vai numa imagem de uso único, enviada pelo próprio Portainer
(opção A, usada na carga de 29/11/2026). Com SSH, dá para montar uma pasta do servidor
(opção B). Nos dois casos, a cópia cifrada (`.csv.zst.gpg`) é decifrada no seu computador.

### Opção A: imagem de uso único, só com o Portainer

1. No seu computador, numa pasta fora dos repositórios, ponha o `malha_fundiaria_ceara.csv`
   e um arquivo `Containerfile` com a versão do miniserver em produção:

   ```dockerfile
   # Carga única da malha. Não publicar no Docker Hub: a imagem leva a malha fundiária.
   FROM docker.io/wellingtonwfsarmento/terra-geodata-mini-server:1.3.0
   COPY --chmod=644 malha_fundiaria_ceara.csv /tgdmserver/datasets/malha_fundiaria_ceara.csv
   ```

   Gere a imagem e o arquivo de envio. **Nunca dê `push` da tag `-carga`.**

   ```bash
   podman build --format docker -t docker.io/wellingtonwfsarmento/terra-geodata-mini-server:1.3.0-carga .
   podman save --format docker-archive docker.io/wellingtonwfsarmento/terra-geodata-mini-server:1.3.0-carga | gzip > carga.tar.gz
   ```

2. No Portainer, em *Images → Import*, envie o `carga.tar.gz` (cerca de 270 MB) e confira
   a tag `1.3.0-carga` na lista.
3. Em *Stacks → terrace*, deixe **comentado** o bloco `volumes` do `tgdmserver` (uma pasta
   montada esconde o CSV da imagem) e mude as variáveis `TGDM_TAG` para `1.3.0-carga` e
   `IMPORTAR_DADOS_NA_INICIALIZACAO` para `true`. Clique em *Update the stack* com o
   *Re-pull image* **desligado**: a imagem não existe no Docker Hub.
4. Nos logs do `terrace-gdmserver`, espere o `RESUMO DA IMPORTAÇÃO UNIFICADA`. A malha deve
   aparecer como `✓ SUCESSO`, com o número de lotes do CSV. As outras tabelas aparecem como
   `✗ ERRO` (arquivo não encontrado) e ficam como estavam. No console do `terrace-postgres`:

   ```bash
   psql -U terra -d geodata -tAc "select count(*), count(distinct lote_id) from malha_fundiaria_ceara"
   ```

   Os dois números devem ser o número de lotes do CSV.
5. Volte `TGDM_TAG` para a versão normal e `IMPORTAR_DADOS_NA_INICIALIZACAO` para `false` e
   atualize a stack. Sem isso, cada reinício refaz a carga.
6. Apague a `1.3.0-carga` em *Images* no Portainer e, no seu computador, a imagem
   (`podman rmi`) e o `carga.tar.gz`.

### Opção B: pasta do servidor, com SSH

1. Copie a malha para `/opt/terrace/datasets/malha_fundiaria_ceara.csv` (por exemplo, com
   `scp -C`). O miniserver roda como o usuário `terra` (uid 10001), então a pasta e o
   arquivo precisam ser legíveis por outros usuários:

   ```bash
   chmod 755 /opt/terrace/datasets && chmod 644 /opt/terrace/datasets/malha_fundiaria_ceara.csv
   ```

   Os outros CSVs (municípios, regiões, assentamentos e reservatórios) só precisam ir se
   também mudaram.
2. Em *Stacks → terrace → Editor*, descomente o bloco `volumes` do `tgdmserver`, ajuste o
   caminho da pasta, mude `IMPORTAR_DADOS_NA_INICIALIZACAO` para `true` e atualize a stack.
3. Confira os logs e a contagem como no passo 4 da opção A. `Arquivo CSV não encontrado`
   na malha quer dizer que o arquivo não está na pasta, tem outro nome ou não pode ser lido
   (permissões ou SELinux). Se a pasta não existia, o Docker a criou vazia.
4. Comente de novo o bloco `volumes`, volte `IMPORTAR_DADOS_NA_INICIALIZACAO` para `false`,
   atualize a stack e apague o CSV do servidor.

O dashboard percebe a carga nova em até 5 minutos e descarta o cache sozinho.

## Voltar à versão anterior

As imagens 1.2.0 foram apagadas do Docker Hub e do servidor em 30/11/2026. Restam só as
cópias no computador de quem publica as imagens (`podman images | grep 1.2.0`). Numa
emergência, elas voltam ao servidor como na opção A da carga: `podman save` de cada uma,
*Images → Import* no Portainer e, na stack, `TGDM_TAG` e `DFUNDCE_TAG` em `1.2.0`, com o
*Re-pull image* desligado. O esquema do banco é o mesmo, e a 1.2.0 mostra a malha que
estiver no banco.

**Nunca use a 1.2.0 com `IMPORTAR_DADOS_NA_INICIALIZACAO=true`**: a imagem 1.2.0 do
miniserver traz a malha de 2025 e a recarrega por cima da atual. Para voltar também aos
dados antigos, restaure o backup do passo 2.

Desde a 1.3.0, as imagens não levam dados nem segredos, e a tag pode continuar no Docker
Hub depois que sair a versão seguinte. Aí, voltar é só mudar as tags e atualizar a stack.

## Observações

- As portas 5432 (Postgres) e 8000 (miniserver) agora só aceitam conexão da
  própria máquina do servidor. O dashboard usa a rede interna `terra_network`.
  Se algo de fora do servidor usava essas portas, use um túnel SSH ou tire o
  `127.0.0.1:` da linha correspondente.
- O Terra-AI não faz parte desta stack. Se ele rodar no mesmo servidor, continua
  acessando o miniserver em `http://localhost:8000`.
- Rotação de segredos: veja `dashboard_fundiario_ceara/doc/rotacao_segredos.md`.
  Com a stack no Portainer, basta mudar as variáveis e atualizar a stack. A
  senha do Postgres precisa antes ser trocada por SQL (`ALTER USER`), porque
  `POSTGRES_PASSWORD` só vale na criação do banco.
