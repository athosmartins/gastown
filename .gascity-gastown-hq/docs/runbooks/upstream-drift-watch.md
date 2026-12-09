# Vigia de distância dos upstreams (upstream-drift-watch) · runbook

## Contents

• O que faz · Como mede · Limites · Beads · Mensagem · Como rodar · Quando diz NÃO MEDIDO / PARCIAL · Códigos de saída · Limites do próprio vigia

Camada 2 do épico «Infra sempre atualizada» (ga-3gh8dx7, pedido do Athos em 08/12). Toda segunda 08:05 (hora local) mede quão atrás do upstream está o núcleo da cidade (**gc**, **bd**, **Dolt**, **gastown**) e abre, ou atualiza sem duplicar, uma bead P1 «atualizar X em cidade de teste» para cada um que passar do limite. **Nunca atualiza nada sozinho**: trocar o motor é janela do Mayor, não de worker.

## O que faz
Order `upstream-drift-watch` (`packs/town-deltas/orders/`, cron `5 11 * * 1` em UTC = 08:05 local, cinco minutos depois do resumo da auto-melhoria) → `scripts/upstream-drift-watch.py --apply`. Testes: `python3 -I scripts/test_upstream_drift_watch.py`.

## Como mede
- **O nosso** vem do artefato, não de um clone velho: `gc version --long` (commit) e `bd version --json` (versão + build) são o **CLI do PATH**, em disco (o rótulo diz «CLI do PATH»: um supervisor ou daemon que não reiniciou depois de um upgrade ainda roda o anterior); o Dolt é o binário do **servidor vivo** (o caminho do processo do `dolt_server_pid`, lido por `lsof`, porque no macOS o `ps` só dá o nome «dolt» e rodá-lo seria uma busca no PATH). Quando não acha servidor, ou acha o servidor mas não consegue ler/rodar o binário dele, cai no `dolt` do PATH e o relatório diz «CLI do PATH» e por quê (nunca «servidor vivo» para um binário que não foi o dele). A quarta parte é a `main` publicada do fork `athosmartins/gastown`. **O `build` do bd só vale como âncora de commit quando é um commit (hex de 7 a 40 caracteres):** num build local o `bd version --json` imprime `"build": "dev"` e o `commit` dele é o HEAD do repositório onde o `bd` foi rodado, não o código-fonte do bd, então nenhum dos dois vai à API de comparação. Sem âncora, o bd é medido só pelas releases (a primeira estável mais nova que a nossa dá o «desde quando», como no Dolt) e a linha diz «sem âncora de commit»: isso é uma observação, não uma falha, e não deixa a rodada «parcial». Um build do gc com alterações locais (`-dirty`) aparece com esse sufixo e a distância é medida do commit base.
- **Quanto atrás**: API de compare do GitHub, nosso commit ... `main` do upstream. `ahead_by` = commits que o upstream tem e nós não; a data do mais antigo deles = **desde quando**. O Dolt não tem âncora de commit: «desde» = a primeira release estável mais nova que a nossa.
- **Releases**: só estáveis (sem `-rc`, sem draft). Atraso em minors = minor da última estável − minor da nossa; major diferente conta como acima do limite.
- **gc e gastown não têm número de release próprio**: a release-base é **derivada** (a estável mais nova publicada até a data do commit mais antigo que nos falta) e o relatório escreve «derivado». É uma estimativa para dar ordem de grandeza, não um fato do binário.

## Limites
Um componente passa do limite quando vale **qualquer um**: mais de **1 minor** de atraso · atrás há mais de **60 dias** (com algo a puxar) · uma release mais nova que a nossa com **pista de segurança ou perda de dado** nas notas (palavras-chave: `CVE-…`, security, vulnerab, data loss, corrupt…). A pista é por palavra-chave e não é veredito: a bead traz só a tag, a palavra que bateu e o link da release (o texto das notas é do upstream, não confiável, e **nunca** é copiado para a bead); quem decide lê pelo link.

## Beads
Uma por componente, achada pelo rótulo `upstream-drift:<id>` (`gc`, `bd`, `dolt`, `gastown`) em **todos** os status.
- **Aberta/em andamento** → comentário só quando a foto mudou (commits, release, tipos de gatilho); a contagem de dias sozinha não comenta, mas o número de commits à frente entra na foto: num repositório ativo ele cresce, então a bead aberta ganha um comentário novo quase toda segunda enquanto o componente segue acima do limite.
- **Fechada há menos de 28 dias** (ou sem data legível) → não reabre. O Mayor que fechar como «nada a puxar» não vê a bead voltar na segunda seguinte.
- **Nenhuma** → cria. Nasce parada: `pilot:no-auto-dispatch` + `next-action:mayor`, **sem** `gc.routed_to`; prioridade 1.
- Se a consulta por rótulo falha, o vigia **não sabe** se já existe: não cria nada, sai com código 1 e a mensagem diz qual bead ficou sem abrir. Depois de criar, confere que o rótulo a encontra.
- Estado: `$GC_CITY_PATH/.gc/upstream-drift-state.json` (assinatura da última foto). Se sumir ou ficar ilegível, o custo é um comentário repetido, nunca uma bead perdida: a criação é deduplicada pelo rótulo, não por ele.

## Mensagem
Uma linha de cabeçalho + uma por componente, em português, por `notify` e mail ao Mayor, **separada** da mensagem de 3 a 5 linhas da auto-melhoria (que tem o formato travado em teste). Dentro da janela de silêncio 00h–08h local, ou se a janela não puder ser lida, a mensagem **não é enviada** e a rodada adiada não se repete sozinha: rode à mão depois das 08h. As beads são abertas de qualquer jeito (não são mensagens).

## Como rodar
- `python3 -I scripts/upstream-drift-watch.py` → dry-run: relatório na tela, nada aberto, nada enviado, nada gravado.
- `… --apply` → abre/atualiza beads, grava o estado e envia a mensagem.
- `--json` dá o relatório em JSON; `--now AAAA-MM-DDTHH:MM:SSZ` fixa o relógio; `--city`, `--gh`, `--bd`, `--gc`, `--dolt`, `--notify`, `--mayor` trocam executáveis/destinos (usados nos testes). Depois de um reload: `gc order show upstream-drift-watch` (fonte `town-deltas`).

## Quando diz NÃO MEDIDO / PARCIAL
Cada componente tem três estados: **ok**, **PARCIAL** (um pedaço não pôde ser lido: o relatório diz qual, nunca vira zero) e **NÃO MEDIDO** (nada legível). Um componente que falha não derruba os outros. Um pedaço não lido **nunca abre bead**: só o que foi lido pode disparar gatilho. Causas comuns: `gh` sem autenticação ou sem rede (`gh auth status`), limite de requisições do GitHub, `gc`/`bd` fora do PATH da order, servidor Dolt parado (cai no CLI do PATH, dito no relatório), commit local que o upstream não conhece (compare 404).

## Códigos de saída
`0` tudo medido e entregue (ou adiado pela janela) · `1` um canal ou uma ação de bead falhou · `2` algo não foi medido, ou a janela de silêncio não pôde ser lida · `64` uso · `70` exceção não prevista (traceback no stderr; depois de `--apply` as beads e o envio podem ter saído).

## Limites do próprio vigia
- Mede **commits do upstream que nos faltam**, não quantos deles importam; o número de gc (milhares) assusta mais do que informa. O que decide a ação é o par «desde quando» + minors + pista de risco, e a análise de o que puxar é a da bead (ver `docs/research/upstream-drift-2026-12-08.md`).
- O gastown é comparado com o fork publicado (`athosmartins/gastown` `main`), não com o checado no disco; a pista de risco é palavra-chave e erra para os dois lados.
- Só olha as 3 primeiras páginas de releases (300 releases); passando disso a derivação diz «release-base não achada» e o componente fica PARCIAL.
