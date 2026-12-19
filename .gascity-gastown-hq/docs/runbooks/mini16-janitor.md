# Zelador de disco do mini 16 (ga-l2v26z2)

## Contents

• Por que existe · O que ele decide, worktree por worktree · Caches regeneráveis · Lojas de ferramenta e logs mortos (ga-1av98jm) · Os três estados: o que acontece quando uma leitura falha · Ligar no nó (Mayor) · Conferir e ler o log · Interruptores e prazos · Degraus do piso de admissão do 16 · O que não foi provado

## Por que existe

Em 17/12 o mini 16 ficou abaixo do piso de abertura de sessão (10-11 GB livres, piso 12, segundo a ga-l2v26z2) e parou de abrir sessão (ga-f8cp8tn). A limpeza foi à mão (ga-nb309ev, +5,3 GB), e a volta do problema não tinha dono: nada limpa o disco do 16 sozinho; o `host-disk-floor-watch` só detecta. Dois fatos, o primeiro lido da bead e o segundo no código:

- `com.gascity.worktree-reaper` e `com.gascity.city-disk-autoprune` estão `disabled` no 16 (`launchctl print gui/<uid>`, medido na ga-l2v26z2 em 17/12; não remedido aqui). E não adiantaria ligá-los como estão: o reaper decide por estado de bead (`_bead_lookup`, que roda `bd list`, em `scripts/worktree-reaper.sh`) e o autoprune parte do `gc rig list` e dos logs da cidade (`scripts/city-disk-autoprune.sh`), enquanto as sessões do 16 moram em `~/gt-remote/git` e o 16 não tem Dolt. Li os dois scripts; não os rodei no 16.
- O provider (`gc-session-ssh`) recolhe o worktree da sessão no `stop` só se o commit está em `origin/main` ou é o da ref da própria sessão (`WTCLEAN_SH`). O dog entrega empurrando `fix/<bead>-…` (prompt do `dog-remote-mini16`), que esse teste não reconhece, então o worktree de quem commitou fica no disco (lido no código; não medido no nó).

O zelador é o `scripts/mini16-janitor.py`. **Esta fatia (3/4, ga-l2v26z2.3) acrescenta os caches regeneráveis e o instalador do job**; a 2/4 (ga-l2v26z2.2) já julga e, ligada, REMOVE os worktrees. `run` faz duas passadas independentes: (1) lê o tmux (socket `gc-remote`), o `lsof` e os clones em `~/gt-remote/git/<rig>/wt/<nome>`, julga cada worktree de sessão e grava um evento JSON por worktree dizendo se o checkout seria removível (`would_remove`, dry-run), foi removido (`removed`, apply) ou fica (`kept` e o motivo); (2) varre os caches regeneráveis de uma lista fechada (seção «Caches regeneráveis»). **Nasce em dry-run**: só `--apply` ou a palavra `apply` em `~/gt-remote/janitor/mode` liga a remoção das duas passadas (seção «Interruptores e prazos»). `install` imprime o plist do job do launchd (a cada 2 h) e, com `--apply`, o grava e o carrega; **ninguém o instalou**: hoje nada roda sozinho, e ligar no nó é a fatia 4/4 (ga-l2v26z2.4, seção «Ligar no nó (Mayor)»). Rodar: `python3 -I scripts/mini16-janitor.py run [--apply | --dry-run]`; a última linha da stdout é o resumo em JSON e o log vai para `~/gt-remote/janitor/janitor.jsonl` (`--state` troca a pasta). Só mexe nas sessões em `~/gt-remote/git` e nas raízes de cache: não toca em `~/gt`, `~/.wa-bridge`, `~/.dolt` nem em dado da WA.

## O que ele decide, worktree por worktree

Na ordem; o primeiro motivo que vale mantém o worktree. Só chega a `would_remove` (em apply, `removed`) o que passa por todos.

| `reason` em `kept` | Quer dizer |
|---|---|
| `symlink`, `orphan`, `not_mine`, `bad_name`, `gone` | a entrada não é uma pasta nossa de worktree (link nunca é seguido; sem `.git`; dono ou nome fora do formato; sumiu no meio da passada) |
| `live` | há sessão com esse nome no tmux (o tmux troca `.` e `:` por `_` no nome da sessão, e o zelador confere os dois); vale também para a que só apareceu depois do julgamento (releitura antes de remover) |
| `in_use` | algum processo tem o cwd dentro da árvore (`lsof`); idem para o que só apareceu depois do julgamento |
| `foreign` | o `.git` não é o arquivo de um worktree ligado, ou o git diz que é de OUTRO clone |
| `locked`, `op_in_progress` | trava do git; rebase, merge, cherry-pick, revert ou bisect a meio |
| `young` | algo da árvore (pasta, `.git`, HEAD, índice, reflog) mudou há menos de 6 h (`--min-idle-hours`) |
| `dirty` | alteração não commitada ou arquivo novo: trabalho, nunca entra no relatório |
| `unreferenced_head` | HEAD solto num commit que nenhuma ref do `repo.git` guarda: a pasta seria o único lugar dele |
| `young_unpublished` | o commit não está no origin e a árvore está parada há menos de 48 h (`--min-idle-unpublished-hours`) |
| `git_unreadable`, `status_unreadable`, `head_unreadable`, `published_unreadable`, `recheck_unreadable` | o git não deixou ler (ou avisou ao ler; `published_unreadable` = não consegui ver se o origin guarda o commit, em qualquer idade; `recheck_unreadable` = a releitura de tmux e lsof antes de remover não respondeu): «não sei», fica; conta em `worktrees.unknown` |
| `deadline` | o prazo da passada (`--max-seconds`, 540) acabou antes de julgar este; o resultado sai `PARCIAL` |
| `cap` | já passaram `--max-remove` (25) itens nesta passada, e o teto vale também em dry-run (o relatório mostra o que o apply faria); o resto fica para a próxima |
| `remove_failed` | o `git worktree remove` recusou (sujo, travado, prazo de 300 s) ou saiu com rc 0 e a pasta continua lá: a passada sai `ERROS` e o item fica |

`would_remove` (dry-run) e `removed` (apply) querem dizer que o CHECKOUT sai do disco, com o que o git ignora (build, cache), como já sai no `stop` do provider (o `wt-rm` remove com `--force`; o zelador NÃO usa `--force`: o próprio git recusa o que ficou sujo ou travado entre o julgamento e a remoção); os commits ficam no `repo.git`, e por isso uma ref do repo tem de guardar o HEAD (o branch `worker/<nome>`, outro branch ou o origin; `unreferenced_head` cobre o HEAD solto). O evento traz `reason` `published` ou `unpublished` (o commit passou dos 48 h sem estar no origin), o `sha` e o `kb` do checkout. «Publicado» = o commit é ancestral de `origin/main` ou está contido em `refs/remotes/origin/*` (ou `refs/gt/published/*`) do clone: o zelador NÃO faz fetch, vale o que o clone já tem (o selftest prova que roda sem a origem).

**Remover, em apply** (dentro do teto de `--max-remove`), para cada worktree liberado: (1) RELÊ o tmux e o lsof: a sessão ou o processo que apareceu depois do retrato do início da passada vira `kept/live` ou `kept/in_use`, e a releitura sem resposta vira `kept/recheck_unreadable`; (2) repete o `git status --porcelain --untracked-files=all` (arquivo novo ou alteração que apareceu depois do julgamento = `kept/dirty`, não é erro; o `showUntrackedFiles=no` do gitconfig do nó não o esconde) e roda `git -c status.showUntrackedFiles=all worktree remove <pasta>` sem `--force` (o `-c` faz o próprio git recusar o arquivo novo que nascer entre o status e o remove); (3) confere que a pasta saiu (rc ≠ 0, ou rc 0 com a pasta ainda lá = `remove_failed`); (4) só então, se o commit do branch `worker/<nome>` está publicado, apaga o branch com `git update-ref -d <ref> <sha julgado>`: se o branch andou desde o julgamento o git recusa, o branch fica e a passada sai `ERROS`. O branch cujo commit não está no origin fica guardando o commit (o evento diz `branch_deleted: false` e `branch_state: kept_unpublished`), e o `wt-add` do mesmo nome o reaproveita.

Premissas conferidas no nó em 18/12, numa sessão do 16: o nome da sessão no tmux (socket `gc-remote`) é igual ao do diretório em `wt/`, e `lsof -d cwd -Fpn` devolve `p<pid>`, `fcwd` e `n<caminho>`. O que NÃO foi provado:

- **Nada rodou contra as árvores reais do 16.** O selftest (`scripts/mini16-janitor.selftest.sh`) é hermético: mundo montado pelo `node-remote-git.sh` real, tmux e lsof de mentira. Não se mediu quanto o zelador liberaria no 16, nem o tempo de uma passada com o load dele. O tmux e o `lsof` REAIS foram conferidos à mão em 18/12, num mundo sintético (nenhum worktree real tocado): a passada saiu `LIMPO` sem erro e um `sleep` com o cwd dentro do worktree virou `kept/in_use`; esse caso agora é teste automático (`sc_realproc`, com o `lsof` do host onde ele existe). `not_mine` não tem teste (precisa de outro uid).
- **Não existe o portão «bead fechada» do reaper do mini 64** (o nó não lê bead). O critério é outro: sem sessão no tmux, sem processo dentro, parado há horas, git limpo, commit guardado por ref. Efeito: um worktree de sessão MORTA e parado há 6 h entra no relatório (e, em apply, sai) mesmo que a bead siga aberta; o trabalho dela está no branch `worker/<nome>` ou no origin.
- **Árvore suja nunca entra nem sai**: fica em `kept.dirty` até um humano decidir (o `git status` roda com `--untracked-files=all`: a config do nó não esconde arquivo novo).
- **O prazo e o git:** o prazo (`--max-seconds`) só é checado entre worktrees; um `judge` faz ~5 chamadas de git de até 60 s e uma remoção pode levar até 300 s, então uma passada pode passar do prazo por um item. O `GIT_NO_LAZY_FETCH=1` só vale no git ≥ 2.44 e a versão do git do 16 não foi conferida.
- **Corrida que sobra:** o `wt-add` de um nome que já existe só diz «já existe» e não mexe na pasta (lido em `node-remote-git.sh`), então um worktree velho reaproveitado continua parecendo parado até a sessão abrir no tmux; se uma passada em apply cair entre o `wt-add` e o `new-session`, o checkout sai e o start da sessão falha. A releitura de tmux e lsof antes de remover estreita a janela, mas não a fecha. Não medi o tamanho dela nem se o provider reaproveita nomes.
- **Remoção cortada no meio** (o prazo de 300 s do `git worktree remove`, o processo morto): deixa uma pasta pela metade; pelo que o `judge` testa, ela cai em `orphan` (sem `.git`) ou `dirty` (arquivo apagado) e nunca é removida, o que é leitura do código e não está no selftest. A primeira passada já sai `ERROS`. Limpar à mão.
- **O tmux «no server running» vale «ninguém vivo».** Se o socket que o zelador procura não for o do provider (outro `TMUX_TMPDIR`, como pode acontecer sob o launchd), toda sessão parece morta e só o `lsof` e as 6 h de parada protegem. Rodado à mão por ssh o ambiente é o do provider; o passo 4 de «Ligar no nó (Mayor)» confere que o JOB enxerga as sessões vivas, e `apply` só se liga depois disso.

## Caches regeneráveis

Só estas raízes (lista fechada no script: raiz nova só com medida; as lojas de ferramenta e os logs têm a seção própria logo abaixo), e só o que está velho, por `max(mtime, ctime)` do arquivo ou do link mais velho que o prazo da raiz (carimbo no futuro conta como novo):

| `key` no log | Onde | Prazo |
|---|---|---|
| `npm` | `~/.npm/_cacache` | 7 dias |
| `brew` | `~/Library/Caches/Homebrew` | 14 dias |
| `pip`, `pip-xdg` | `~/Library/Caches/pip`, `~/.cache/pip` | 14 dias |
| `restic` | `~/Library/Caches/restic` | 30 dias |
| `pbh` | `~/.whatsapp-automation/pbh_auto_cache` | 30 dias |
| `pytest` | `<TMPDIR>/pytest-of-<usuário>/pytest-N` | 24 h, pela ÁRVORE inteira |

Apaga arquivo e link (o link, nunca o alvo: não se desce por link, nem por link de pasta); depois as pastas que ficaram vazias e velhas; nunca a raiz. A raiz que é link, que não é pasta ou que não é do usuário é pulada; uma pasta de OUTRO dispositivo não entra e conta 1 erro. `pytest-N` sai inteiro ou fica inteiro: se o arquivo mais novo da árvore tem menos de 24 h (um teste pode estar rodando) ela fica; `pytest-current`, link com nome de `pytest-N`, pasta com outro nome e arquivo solto não são tocados. Sem `--apply` só conta (`would_remove`). Não há teto de itens, só o prazo da passada. Roda também quando a passada de worktrees ficou sem resposta (não depende de tmux nem de `lsof`).

Leitura ou remoção que falha deixa o item como está, conta 1 erro e a passada sai `ERROS` (rc 1), nunca `LIMPO`: pasta que não abre, carimbo que não se lê, arquivo que não sai, raiz cujo `lstat` falha (pulada como `unreadable`, que não é `absent`), entrada do `pytest-of-<usuário>` que não se alcança, uid sem nome no sistema ou sem pasta temporária.

## Lojas de ferramenta e logs mortos (ga-1av98jm)

Medido no nó em 18/12 (só leitura, `ssh`, caminho explícito), para subir a folga de disco do 16: três lojas de ferramenta e dois diretórios de log. Mesma lista fechada, mesmos três estados, mesmo `--apply`.

**Lojas de ferramenta: a UNIDADE sai inteira ou fica inteira, pelo ÚLTIMO USO.** O cache do ms-playwright, o de toolchains do go e o do huggingface não envelhecem pelo `mtime`: a ferramenta instalada há 40 dias e aberta ontem tem `mtime` velho e `atime` de ontem (o volume de dados do macOS atualiza o `atime`; medido no nó, `lstat`, `scandir` e `ls` NÃO o movem). Por isso aqui vale o MAIS NOVO entre `mtime`, `ctime` e, nos arquivos comuns, `atime` da árvore da unidade, e o prazo é `STORE_DAYS` (30). Um arquivo tocado lá no fundo segura a unidade toda.

| `key` no log | Raiz | Unidade (nome inteiro, pasta nossa) |
|---|---|---|
| `playwright` | `~/Library/Caches/ms-playwright` | `<navegador>-<número>`, p.ex. `chromium-1223`, `chromium_headless_shell-1228`, `ffmpeg-1011` |
| `go-toolchain` | `~/go/pkg/mod/golang.org` | `toolchain@...` (as pastas e arquivos do cache de módulos são só-leitura: o zelador dá `u+rwx` SÓ nas pastas de uma unidade que já provou estar parada, sem sair do dispositivo e sem link, e remove) |
| `hf` | `~/.cache/huggingface` | `hub` e `xet` (o `token` solto na raiz nunca é tocado) |

Não toca: a raiz, arquivo solto, nome fora do padrão, link com nome de unidade, pasta que não é nossa, `~/go/bin` (são binários instalados, não cache) e `~/go/pkg/mod/cache`. Unidade com uma pasta que não abre ou um carimbo que não se lê fica inteira e conta 1 erro (`ERROS`). O mesmo vale para o «w»: se alguma pasta da unidade não o ganha (o `chmod` é negado), nada da unidade é varrido — nem o arquivo de uma pasta que já era gravável — e cada pasta que falhou conta 1 erro (`ERROS`); varrer assim deixaria a instalação pela metade. Evento por loja com `reason: idle` e `kept_new` (unidades seguradas por uso recente). **Medido: em 18/12 as três lojas rendem 0 hoje**, porque tudo foi usado nos últimos 17 dias (o Playwright, há horas). A 14 dias renderiam ~1,4 GB; o prazo é a constante `STORE_DAYS`.

**Logs mortos: só arquivo de log, só no topo da pasta, velho e sem ninguém com ele aberto.**

| `key` no log | Raiz |
|---|---|
| `logs-shared` | `~/shared/logs` |
| `logs-gc` | `~/gt/.gascity-gastown-hq/.gc/logs` |

Entra só o arquivo regular nosso, no topo da raiz (não desce em pasta, não segue link), com nome `*.log`, `*.log.N`, `*.out` ou `*.err` (`LOG_NAME`), cujo `mtime`/`ctime` é mais velho que `LOG_DAYS` (14). `.jsonl`, `.json`, `.csv`, `.lock`, `.sh`, os ledgers de undo e tudo que não tem nome de log ficam, por velhos que sejam (~400 MB medidos: vão para decisão, não para a lista). **O arquivo aberto por algum processo fica** (`kept_open` no evento): a raiz é lida UMA vez por `lsof -nP -Fn +D <raiz>`, e o rc só vale se for 0 ou 1 **com o stderr vazio** (no nó o `+D` sai rc 1 mesmo com achados, e rc 1 sem saída é «ninguém tem aberto»). Qualquer outra coisa (rc fora de 0/1, aviso no stderr, tempo esgotado, `lsof` ausente) é «não sei»: a raiz inteira é pulada como `unreadable`, conta 1 erro e a passada sai `ERROS`. Os dois diretórios têm escritores vivos (o watchdog do Chrome, o `disk-snapshot-guard`, os controladores node): a idade sozinha não prova que o log está morto, o `lsof` prova. Evento por raiz com `reason: old`. Medido em 18/12: ~2,6 GB removíveis.

O que NÃO entrou, de propósito: `~/.dolt/eventsData` (território do Dolt), o `pytest-of-<usuário>` da pasta temporária (já coberto pelo `pytest`, 24 h: 1,46 GB medidos, nenhum com mais de 24 h hoje) e o espelho velho de `~/gt` no 16 (decisão do Mayor).

## Os três estados: o que acontece quando uma leitura falha

«Não consegui ler» nunca vira «não tem». Duas famílias:

- **Leitura da passada inteira** (tmux, lsof, a pasta dos clones — inclusive a que NÃO existe, o sinal de HOME ou `GT_REMOTE_GIT` errado no job do launchd —, o `repo.git` de um clone): sem resposta, nenhum worktree é julgado nem removido, o resultado é `NAO-CONSEGUI` (rc 2) e o motivo vai a `inert` no resumo. O `lsof` só vale se a lista traz o próprio zelador (canário). O tmux «no server running» é lista vazia de verdade, não erro; a entrada de `~/gt-remote/git` que não é clone (sem `repo.git`, ou arquivo solto) é pulada, mas um `repo.git` que não abre por permissão ou E/S é «não sei».
- **Leitura de UM item** (o git de um worktree, os carimbos, o `wt/` de um clone, a releitura de tmux e lsof antes de remover): só aquele item fica e a passada segue, para um worktree quebrado não calar o zelador para sempre. `worktrees.unknown` conta quantos ficaram por «não sei»: um número que não zera passada após passada é o sinal para olhar à mão (a passada segue `LIMPO` com `unknown` > 0, de propósito). Nos caches o «não sei» de um item conta em `caches.errors` e leva a passada a `ERROS` (rc 1): uma raiz que não foi olhada não pode passar por limpa. O resumo diz também onde olhou (`gr`, a pasta dos clones) e quantos clones achou (`rigs`): `seen` 0 com `rigs` 0 é pasta errada, não «nenhum worktree». `worktrees.kb` é um MÍNIMO: o que não deu para medir vai em `kb_unmeasured`. O `wt/` de um clone que não abre vai a `inert` (`wt:<rig>`): os outros clones seguem, e a passada não sai `LIMPO`.
- `--now` e os limites (`--min-idle-hours`, `--min-idle-unpublished-hours`, `--max-seconds`) que não são números finitos > 0, e `--max-remove` que não é um inteiro >= 1, são recusados (rc 64), assim como qualquer flag que o zelador não tem e a execução como root. Log que não grava (a pasta de estado não abre, ou o disco enche no meio) não derruba o relatório, que sai pela stdout, nem para a limpeza (o disco cheio é quando ela mais importa), mas a passada sai `ERROS` (rc 1), nunca `LIMPO`. `PARCIAL` (prazo estourado) sai 0.

## Ligar no nó (Mayor)

O job nasce em **dry-run**: só relata. Quem liga a remoção é o Mayor, depois de ler o relatório (fatia 4/4, ga-l2v26z2.4). Do mini 64, acesso `ssh athos@mini-16.tail707232.ts.net`:

```bash
SSH=athos@mini-16.tail707232.ts.net
P='export PATH=/opt/homebrew/bin:$PATH;'   # o ssh sem login só tem o PATH do sistema; o instalador grava no plist o python3 que enxerga, e o provider (path_extra) faz o mesmo
# 1. leva o script para fora de qualquer worktree de sessão (o install recusa um caminho com /wt/)
ssh "$SSH" 'mkdir -p ~/gt-remote/bin && cat > ~/gt-remote/bin/mini16-janitor.py && chmod 755 ~/gt-remote/bin/mini16-janitor.py' < "$GC_CITY_PATH/scripts/mini16-janitor.py"
# 2. prova em dry-run, sem instalar nada: a última linha é o resumo (JSON)
ssh "$SSH" "$P python3 -I ~/gt-remote/bin/mini16-janitor.py run --dry-run | tail -n 1"
# 3. instala o job (grava ~/Library/LaunchAgents/com.gascity.mini16-janitor.plist e o carrega); continua em dry-run
ssh "$SSH" "$P python3 -I ~/gt-remote/bin/mini16-janitor.py install --apply"
# 4. dispara uma passada DO JOB e confere que ele enxerga as mesmas sessões vivas que o ssh (ver abaixo)
ssh "$SSH" 'launchctl kickstart gui/$(id -u)/com.gascity.mini16-janitor'
# 5. só depois de ler uma ou duas passadas, liga a remoção (desligar: apagar o arquivo)
ssh "$SSH" 'echo apply > ~/gt-remote/janitor/mode'
```

**Passo 4, o que impede de ligar a remoção:** o job do launchd não tem o ambiente do ssh. Se o tmux dele olhar outro socket (`TMUX_TMPDIR`), «sem servidor» vale «ninguém vivo» e só o `lsof` e as 6 h de parada protegem a sessão. Espere a passada acabar (o `~/gt-remote/janitor/launchd.out` ganha o resumo) e compare `ssh "$SSH" "$P tmux -L gc-remote list-sessions -F '#{session_name}'"` com os worktrees que a passada do job marcou `kept/live`, lidos no 16 com `jq -c 'select(.event=="worktree" and .reason=="live") | .name' ~/gt-remote/janitor/janitor.jsonl`: tem de listar as sessões vivas que têm worktree em `wt/`. Lista vazia com sessão viva = **não ligue `apply`**.

O passo 3 grava no plist o `python3` que o instalador enxerga (por isso o `$P`: o do Homebrew, não o do sistema) e usa `launchctl bootstrap gui/<uid>`. **Não provei o `bootstrap` nesse domínio no 16**: `gui/<uid>` só existe com o dono logado no console. A ga-l2v26z2 leu `launchctl print gui/<uid>` no 16 em 17/12 (os jobs do mini 64 apareciam `disabled`), o que indica que o domínio existe, mas é leitura de segunda mão. O provider não depende dele: o tmux do 16 nasce no próprio ssh, sem `gui_agent` (`gc-session-ssh.md`, «O mini 16 como host»). Se faltar, o instalador sai com rc 3 e mostra a mensagem do `launchctl` (nada fica carregado; o plist gravado fica para inspeção); a saída prevista é repetir o passo 3 com `MINI16_JANITOR_DOMAIN=user/<uid>` (aceita só `gui/<uid>` ou `user/<uid>`), também não testada no 16. `install` sem `--apply` só imprime o plist. O plist roda `run` SEM `--apply` e leva `BEADS_DOLT_AUTO_START=0` (regra da cidade, ga-d3ryi7k; o zelador não chama `bd`).

## Conferir e ler o log

No 16 (o `jq` é o do PATH do usuário; não conferi que o 16 o tem):

```bash
tail -n 1 ~/gt-remote/janitor/janitor.jsonl   # o resumo da última passada
jq -c 'select(.event=="worktree" and .decision!="kept") | {name,decision,reason,kb,sha,branch,branch_deleted}' ~/gt-remote/janitor/janitor.jsonl | tail -n 20   # o que saiu (ou sairia)
df -g /System/Volumes/Data | tail -n 1        # o número que decide: o livre no volume
```

Uma linha JSON por worktree (`event: worktree`: `decision` `removed`, `would_remove` ou `kept`; `reason`; `detail`; `kb`, o tamanho medido antes de remover, que é um MÍNIMO; `sha`, o que se recupera: o branch `worker/<nome>` o guarda quando não foi apagado; e, só em `removed`, `branch`, `branch_deleted` e `branch_state`: `deleted` (saiu), `delete_failed` (o `update-ref -d` recusou: conta em `errors`), `kept_unpublished` (o commit do branch não está no origin: fica de propósito), `kept_unknown` (não consegui ver se o origin guarda o commit: fica), `unreadable` (a leitura do branch falhou: fica, e quem lê não confunde com «não há branch») e `none` (não há branch `worker/<nome>`)), uma linha por raiz de cache (`event: cache`: `key`, `root`, `decision` `removed`, `would_remove` ou `skipped`, `reason`, `files`, `dirs`, `kb`, `kept_new`, `errors`) e o `sweep` do resumo, que também sai na stdout (`mode` e, se o arquivo de modo era ilegível, `mode_note`; `lock_note` (vazio, ou o motivo de o apply ter rodado SEM a trava de instância, ou de o dry-run não ter girado um log acima de 4 MB); `result`; `errors`; `worktrees` com `seen`, `removed`, `would_remove`, `kept` por motivo, `unknown`, `kb`, `kb_unmeasured`, `branches_deleted`; `caches` com `files`, `dirs`, `kb`, `kept_new`, `errors` e `skipped` por motivo; `inert`; `free_kb_before` e `free_kb_after`; `log_errors`). `result`: `LIMPO` e `PARCIAL` saem 0; `ERROS` sai 1 (uma remoção falhou, um branch publicado não saiu, um cache não abriu ou não saiu, ou o log não gravou); `NAO-CONSEGUI` sai 2; `PULADO` (outra instância com o lock) sai 0. O log passa de 4 MB e vira `.1` (só gira quem tem a trava: o apply que a tomou, ou o dry-run que a achou livre; a instância `PULADO` e o dry-run com a trava ocupada deixam o arquivo como está); o `launchd.out` e o `launchd.err` da mesma pasta recebem a stdout e o stderr do job (uma linha de resumo por passada). Uma passada boa em apply tem `mode: apply`, `result` `LIMPO`, o que saiu listado no log, o que ficou com o motivo e `free_kb_after` maior que `free_kb_before` (a conferir com o `df`). `errors` soma os `kept/remove_failed` (o `detail` traz a mensagem do git) e os branches publicados que o git não apagou (um `removed` com `branch_deleted: false`; o branch NÃO publicado também diz `false`, mas esse é de propósito e não conta).

## Interruptores e prazos

- `run --dry-run` vence `--apply` e o arquivo de modo. Sem nenhum dos dois vale `~/gt-remote/janitor/mode`: só a palavra exata `apply` liga a remoção; qualquer outra coisa, ou o arquivo ilegível, é dry-run (o resumo diz o motivo em `mode_note`). Para desligar: apagar o arquivo.
- `--min-idle-hours` (6), `--min-idle-unpublished-hours` (48), `--max-remove` (25 por passada, também em dry-run), `--max-seconds` (540), `--tmux-socket` (`gc-remote`) e `--state` (`~/gt-remote/janitor`). A raiz dos clones vem de `GT_REMOTE_GIT` (padrão `~/gt-remote/git`).
- **Prazo:** `--max-seconds` é checado antes de julgar cada worktree e antes de cada arquivo de cache. Estourou = `PARCIAL` (rc 0): nada mais é julgado nem removido nessa passada (a varredura de cache para onde está; o que já saiu fica contado), e o worktree que sobrou fica `kept/deadline` para a próxima. O prazo é um só para as duas passadas: worktrees primeiro, caches depois.
- **Trava:** em apply, `flock` em `<state>/lock`, para as duas passadas. Outra instância com o lock = `PULADO` (rc 0, nada é julgado); o dry-run só a toma, por um instante, para girar o log. Se a trava não abre por um erro que não é «ocupada», a passada segue sem trava e o resumo traz `lock_note` (e o log não gira); se a pasta de estado nem abre, segue sem trava e sem log, e sai `ERROS`.
- **Root:** recusa (rc 64) antes de olhar qualquer coisa.
- **Caches:** a lista de raízes e os prazos são constantes do script (`CACHES`, `PYTEST_HOURS`, `STORES`, `STORE_DAYS`, `LOGS`, `LOG_DAYS`, `LOG_NAME`): mudar é mudar o código, pelo gate. Não há flag para pular uma das passadas.
- **O job** (`install --apply`): `com.gascity.mini16-janitor`, `StartInterval` 7200, `ThrottleInterval` 300, `RunAtLoad` falso, prioridade baixa, `run` SEM `--apply` (só remove se `~/gt-remote/janitor/mode` disser `apply`). Desligar de vez: `launchctl bootout gui/<uid>/com.gascity.mini16-janitor` (ou `user/<uid>`, o domínio em que foi instalado) e apagar o plist.

## Degraus do piso de admissão do 16

O piso que fecha as vagas do 16 é UM número só, e mora na config: `hosts.mini16.admission.disk_min_gb` em `.gc/session-ssh.json` (lido pelo freio do `gc-session-ssh` e pelo `host-disk-floor-watch`). Os comentários do vigia não repetem o número de propósito (ga-1av98jm.3): ele já ficou velho uma vez, e comentário com número velho faz o leitor achar que o piso é aquele. **Valor vigente: leia na config, não aqui.** Em 18/12 estava em 12 GB (lido com `python3 -I`, só leitura); a história do incidente de 12/12 (piso 15) fica como foi escrita.

| Degrau | Piso (`disk_min_gb`) | Só sobe quando |
|---|---|---|
| 1 (hoje) | 12 GB | — |
| 2 | 20 GB | a mediana do `disco` do mini16 nos últimos 3 dias é **≥ 30 GB** |
| 3 | 30 GB | a mediana de 3 dias é **≥ 45 GB** |

Regras, na ordem:

1. **Nunca à frente do ganho.** O piso só sobe depois que o livre medido já está acima do degrau seguinte com folga (a coluna «Só sobe quando»). Piso acima do livre real fecha as 3 vagas do 16 e, 15 min depois (3 amostras abaixo), o vigia abre a bead P0 `disk-floor:mini16`: com ~15 GB livres, um piso de 57 (a meta de 25% da ga-1av98jm) faz exatamente isso. A meta de 57 só vale quando o livre estiver bem acima dela, passando pelos degraus.
2. **Mediana ilegível ou com menos de 3 dias = NÃO sobe.** Três estados, nunca dois: mediana lida e ≥ limite (sobe um degrau), lida e abaixo (fica), não consegui ler, cobertura menor que 3 dias no tempo, ou amostras de menos dentro dos 3 dias (menos de ~90% das 864 esperadas: um buraco no meio, com o amostrador parado ou o ssh do 16 falhando) — fica, e diz o motivo. Sobe UM degrau por vez, e relê a mediana antes do degrau seguinte.
3. **O número muda editando `disk_min_gb` na config** (esta história NÃO mexeu nela). Mudou? Confira que o vigia lê o valor novo (`host-disk-floor-watch.py --dry-run`) e que a histerese (piso + 2 GB) cabe no livre. Disco que volta a apertar abre o P0 do vigia, que só detecta: o que fazer com o piso fica para a bead dele.

**Onde está a mediana, e o furo que ela tem hoje.** A fonte do `disco` do mini16 é `.gc/host-resources.jsonl` (uma amostra a cada 5 min, campo `hosts.mini16.disco`, GB livres). O amostrador (`girar()` em `host-resources-sampler.py`) mantém «ontem + hoje» (dia local), mas só relê e corta o arquivo quando ele passa de 256 KB (`CHECA_BYTES`): a cobertura varia de ~1 dia, logo depois de uma rotação, a ~4 dias, antes da próxima. Em 18/12 o arquivo tinha 737 linhas (~161 KB), da amostra de 16/12 00:05 (-03) à de agora: 2,6 dias, sem ter rotacionado ainda. **Logo o arquivo não garante 3 dias**, e a regra 2 vale por leitura: o trecho abaixo mede a cobertura de DOIS jeitos e diz «NÃO sobe» quando qualquer um não chega: pelo tempo (do 1º ponto da janela a agora, «MENOS DE 3 DIAS») e pela contagem (amostras lidas contra as ~864 esperadas, «AMOSTRAS DE MENOS»). O tempo sozinho não vê um buraco de dias no meio da janela; a contagem vê. Ele também conta as linhas sem leitura do mini16 (tortas, sem o campo ou sem `ts`). Não existe um registro próprio de 3 dias (por exemplo, a mediana diária do `disco` do mini16 gravada uma vez por dia); isso não foi feito nesta fatia. Sem ele, subir de degrau só acontece quando uma leitura cobrir 3 dias de fato (ou o Mayor decidir, com a medida citada na bead).

Medida da mediana (só leitura; no que o arquivo tem, nunca como prova de 3 dias):

```bash
python3 -I - "$GC_CITY_PATH/.gc/host-resources.jsonl" <<'PY'
import json, math, statistics, sys, time
ESPERADAS = 3 * 288                    # 3 dias, uma amostra a cada 5 min
agora = time.time()
vals, tss, sem_leitura = [], [], 0
# arquivo vazio → nenhuma amostra e o NAO-SEI abaixo (rc 1); não abre → o python para com o erro (rc 1), sem número
with open(sys.argv[1], encoding="utf-8") as f:
    for ln in f:
        if not ln.strip():
            continue                   # linha em branco não é leitura que faltou
        # linha torta, sem o campo ou sem `ts` → conta em sem_leitura, aparece na saída e a passada segue (nunca vira 0 nem amostra)
        try:
            d = json.loads(ln)
            v = d["hosts"]["mini16"]["disco"]
            ts = d["ts"]
        except (ValueError, KeyError, TypeError, RecursionError):
            sem_leitura += 1
            continue
        num = lambda x: isinstance(x, (int, float)) and not isinstance(x, bool) and math.isfinite(x)
        if not (num(v) and num(ts)) or ts > agora:    # valor ou carimbo que não é número (ou é do futuro): não é amostra
            sem_leitura += 1
            continue
        if agora - ts <= 3 * 86400:                   # fora da janela de 3 dias não conta e não é «sem leitura»
            vals.append(v); tss.append(ts)
if not vals:
    print("NAO-SEI: nenhuma amostra do mini16 nos últimos 3 dias (%d linha(s) sem leitura)" % sem_leitura); sys.exit(1)
dias = (agora - min(tss)) / 86400      # do 1º ponto da janela até agora: um buraco no meio NÃO aparece aqui, por isso a contagem abaixo
poucas = len(vals) < 0.9 * ESPERADAS   # menos de ~90% das amostras esperadas: o buraco aparece aqui
aviso = ""
if dias < 2.9: aviso += " — MENOS DE 3 DIAS"
if poucas: aviso += " — AMOSTRAS DE MENOS"
print("mediana %.1f GB em %d de ~%d amostras esperadas em 3 dias (%.0f%%), do 1º ponto a agora %.1f dia(s); %d linha(s) sem leitura%s" % (
    statistics.median(vals), len(vals), ESPERADAS, 100.0 * len(vals) / ESPERADAS, dias, sem_leitura, aviso + ": NÃO sobe" if aviso else ""))
PY
```

## O que não foi provado

Os pontos do julgamento e da remoção de worktrees (nada rodou nas árvores reais, o portão «bead fechada» que não existe, a corrida do `wt-add`, a remoção cortada no meio, o tmux «no server running») estão no fim de «O que ele decide, worktree por worktree». Os desta fatia:

- **Nada rodou no 16 de verdade.** O selftest é hermético: `launchctl`, tmux e `lsof` de mentira (o `lsof` real só entra num cenário), mundo sintético, `HOME` e `TMPDIR` do teste. Não se mediu quanto cada raiz de cache libera, nem o tempo de uma passada (um cache pode ter muitos arquivos; a varredura é em fluxo, com memória por pasta, mas o tempo não foi medido), nem o instalador contra o launchd.
- **O ambiente do job não é o do ssh.** O plist fixa o `PATH` (`/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin`); o resto do ambiente (`TMPDIR`, `TMUX_TMPDIR`) vem do launchd, e não conferi o que ele entrega. Um `TMPDIR` diferente só faz o `pytest-of-<usuário>` do job ser outra pasta (`skipped/absent`, sem dano). Um socket de tmux diferente é o que importa: é o que o passo 4 de «Ligar no nó» confere. Ferramenta que o PATH não alcança: sem `tmux` ou `lsof` a passada de worktrees sai `NAO-CONSEGUI`; sem `git` todo worktree fica `git_unreadable` e conta em `worktrees.unknown` (passada `LIMPO`). Nos dois casos nada sai, e o log diz.
- **Prazos escolhidos por mim, não medidos:** npm 7, Homebrew e pip 14, restic 30 dias, pytest 24 h. Não comparei com a política de limpeza de cada ferramenta; o que sustenta a escolha é que cache é regenerável (apagar o velho custa um download a mais). Apagar arquivos velhos de um `_cacache` pode deixar o índice apontando para conteúdo que sumiu, e um `npm` em modo offline pode falhar até reabastecer: não verifiquei como o npm trata isso.
- **O pytest e o relógio:** o zelador mede a árvore `pytest-N` (arquivo mais novo > 24 h) e só depois a apaga como «toda velha»; um teste que escrevesse nela nesse intervalo teria o arquivo novo apagado. O pytest abre um `pytest-N` novo por execução, então só um `--basetemp` reaproveitado cairia aí; não medi.
- **Sem teste:** raiz de cache de outro dono (`not_mine`: precisa de outro uid); montagem dentro do cache (provada só com o `dev` forjado numa chamada direta, sem volume de verdade); disco cheio no meio de uma varredura; arquivo com flag imutável; um `launchctl` que responde de forma diferente da mentira do selftest.
- **Fora do escopo, e não remedido aqui:** o dog que entregou a ga-l2v26z2 relatou, atribuindo à ga-nb309ev (17/12), `~/gt` 53,7 GB (servidor aposentado), `~/.wa-bridge` 16 GB, `~/.dolt` 5,5 GB e `/opt/homebrew` 8,5 GB. O zelador não toca em nenhum deles. Raiz de cache nova só depois de um dry-run mostrar o que há nela, e com medida.
