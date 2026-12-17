# Zelador de disco do mini 16 (ga-l2v26z2)

## Contents

• Por que existe · O que ele decide, worktree por worktree · Os três estados: o que acontece quando uma leitura falha · Ligar no nó (Mayor) · Conferir e ler o log · Interruptores e prazos · O que não foi provado

## Por que existe

Em 17/12 o mini 16 ficou abaixo do piso de 12 GB livres e parou de abrir sessão (ga-f8cp8tn). A limpeza foi à mão (ga-nb309ev, +5,3 GB), e a volta do problema não tinha dono: nada limpa o disco do 16 sozinho. Dois fatos da bead ga-l2v26z2, lidos e não remedidos aqui:

- `com.gascity.worktree-reaper` e `com.gascity.city-disk-autoprune` estão `disabled` no 16 (`launchctl print gui/<uid>`; presumo que sejam restos do servidor aposentado, não conferi). E não adiantaria ligá-los: o reaper decide por estado de bead (`_bead_lookup`, `bd list`) e o autoprune parte do `gc rig list` e dos logs da cidade em `~/gt`, enquanto as sessões de hoje moram em `~/gt-remote/git` e o 16 não tem Dolt (li os dois scripts; não os rodei no 16).
- O provider (`gc-session-ssh`) recolhe o worktree da sessão no `stop` só se o commit está em `origin/main` ou na ref `worker/<nome>` (`WTCLEAN_SH`). O dog entrega empurrando `fix/<bead>-…` (prompt do `dog-remote-mini16`), que esse teste não reconhece, então o worktree de quem commitou fica no disco (lido no código; não medido no nó).

O zelador é o `scripts/mini16-janitor.py`: roda NO 16, como o dono da casa, por launchd a cada 2 h, em duas passadas independentes e só em raízes de uma lista fechada: (1) os worktrees de sessão em `~/gt-remote/git/<rig>/wt/<nome>`; (2) caches regeneráveis (npm 7 dias, Homebrew e pip 14, restic 30, `pytest-of-<usuário>` 24 h). Não toca em `~/gt`, `~/.wa-bridge`, `~/.dolt` nem em dado da WA.

## O que ele decide, worktree por worktree

Na ordem; o primeiro motivo que vale mantém o worktree. Só chega a remover o que passa por todos. A remoção é `git worktree remove` SEM `--force` (o próprio git recusa o que ficou sujo ou travado entre o julgamento e o remove); o que o git ignora (build, cache, `.env` copiado) sai junto, como já sai no `stop` do provider.

| `reason` em `kept` | Quer dizer |
|---|---|
| `symlink`, `orphan`, `not_mine`, `bad_name`, `gone` | a entrada não é uma pasta nossa de worktree (link nunca é seguido; sem `.git`; dono ou nome fora do formato) |
| `live` | há sessão com esse nome no tmux (socket `gc-remote`) |
| `in_use` | algum processo tem o cwd dentro da árvore (`lsof`) |
| `foreign` | o `.git` não é o arquivo de um worktree ligado, ou o git diz que é de OUTRO clone |
| `locked`, `op_in_progress` | trava do git; rebase, merge, cherry-pick, revert ou bisect a meio |
| `young` | algo da árvore (pasta, `.git`, HEAD, índice, reflog) mudou há menos de 6 h |
| `dirty` | alteração não commitada ou arquivo novo: trabalho, nunca é removido |
| `unreferenced_head` | HEAD solto num commit que nenhuma ref do `repo.git` guarda: a pasta seria o único lugar dele |
| `young_unpublished` | o commit não está no origin e a árvore está parada há menos de 48 h |
| `git_unreadable`, `status_unreadable`, `head_unreadable` | o git não deixou ler (ou avisou ao ler): «não sei», fica; conta em `worktrees.unknown` |
| `cap`, `deadline`, `remove_failed` | teto de 25 por passada; prazo de 540 s acabou; o `git worktree remove` recusou |

Passou: sai o CHECKOUT. Os commits ficam no `repo.git`: toda remoção exige uma ref que guarde o HEAD (o branch `worker/<nome>`, outro branch ou o origin), e o branch `worker/<nome>` só é apagado quando o commit dele está publicado (em `refs/remotes/origin/*`). O `wt-add` do mesmo nome reaproveita o branch. «Publicado» = ancestral de `origin/main` ou contido em qualquer `refs/remotes/origin/*` do clone; o zelador NÃO faz fetch (o que o clone já tem decide; o selftest prova que roda sem a origem).

## Os três estados: o que acontece quando uma leitura falha

«Não consegui ler» nunca vira «não tem». Duas famílias:

- **Leitura da passada inteira** (tmux, lsof, a pasta dos clones): sem resposta, a passada de worktrees não remove nada, o resultado é `NAO-CONSEGUI` (rc 2) e o motivo vai a `inert` no resumo. O lsof só vale se a lista traz o próprio zelador (canário). O tmux «no server running» é lista vazia de verdade, não erro.
- **Leitura de UM item** (o git de um worktree, os carimbos, um diretório de cache): só aquele item fica e a passada segue, para um worktree quebrado não calar o zelador para sempre. `worktrees.unknown` conta quantos ficaram por «não sei»: um número que não zera passada após passada é o sinal para olhar à mão.
- O arquivo `mode` ilegível cai em dry-run (nota em `mode_note`); `--now` que não é número finito é recusado (rc 64); log que não grava (a pasta de estado não abre, ou o disco enche no meio) NÃO impede a limpeza (é quando ela mais importa), mas a passada sai `ERROS` (rc 1), nunca `LIMPO`.

## Ligar no nó (Mayor)

O job nasce em **dry-run**: só relata (`would_remove`). Quem liga a remoção é o Mayor, depois de ler o relatório. Do mini 64:

```bash
SSH=athos@mini-16.tail707232.ts.net
P='export PATH=/opt/homebrew/bin:$PATH;'   # o ssh sem login só tem o PATH do sistema; o instalador e o provider (path_extra) fazem o mesmo
# 1. leva o script para fora de qualquer worktree de sessão (o install recusa um caminho com /wt/)
ssh "$SSH" 'cat > ~/gt-remote/bin/mini16-janitor.py && chmod 755 ~/gt-remote/bin/mini16-janitor.py' < "$GC_CITY_PATH/scripts/mini16-janitor.py"
# 2. prova em dry-run, sem instalar nada: a última linha é o resumo (JSON)
ssh "$SSH" "$P python3 -I ~/gt-remote/bin/mini16-janitor.py run --dry-run | tail -n 1"
# 3. instala o job (grava ~/Library/LaunchAgents/com.gascity.mini16-janitor.plist e o carrega); continua em dry-run
ssh "$SSH" "$P python3 -I ~/gt-remote/bin/mini16-janitor.py install --apply"
# 4. depois de ler uma ou duas passadas, liga a remoção (desligar: apagar o arquivo)
ssh "$SSH" 'echo apply > ~/gt-remote/janitor/mode'
```

O passo 3 grava no plist o `python3` que o instalador enxerga (por isso o `$P`: o do Homebrew, não o atalho do sistema) e usa `launchctl bootstrap gui/<uid>`. **Não sei se o 16 tem esse domínio**: `gui/<uid>` só existe com o dono logado no console, e o provider do 16 abre o tmux pelo próprio ssh (sem `gui_agent`), então não depende disso. Se faltar, o instalador sai com rc 3 e mostra a mensagem do `launchctl` (nada fica carregado; o plist gravado fica para inspeção); a saída prevista é repetir o passo 3 com `MINI16_JANITOR_DOMAIN=user/<uid>` (aceita só `gui/<uid>` ou `user/<uid>`), também não testada no 16. `install` sem `--apply` só imprime o plist. O plist leva `BEADS_DOLT_AUTO_START=0` (regra da cidade, ga-d3ryi7k; o zelador não chama `bd`).

## Conferir e ler o log

```bash
ssh "$SSH" "tail -n 1 ~/gt-remote/janitor/janitor.jsonl"   # o resumo da última passada
ssh "$SSH" "$P jq -c 'select(.event==\"worktree\" and .decision!=\"kept\") | {name,decision,reason,kb,sha,branch_deleted}' ~/gt-remote/janitor/janitor.jsonl | tail -n 20"   # precisa do jq no 16 (não conferi)
ssh "$SSH" "df -g /System/Volumes/Data | tail -n 1"        # o número que decide: o livre no volume
```

Uma linha JSON por worktree (`event: worktree`, com `decision`, `reason`, `kb`, `sha` e, se o branch saiu, `branch_deleted`), por raiz de cache (`event: cache`, com `files`, `dirs`, `kb`, `kept_new`, `errors`) e o `sweep` do resumo (também na stdout: `mode`, `result`, `worktrees`, `caches`, `inert`, `free_kb_before`/`free_kb_after`, `log_errors`). `result`: `LIMPO` e `PARCIAL` saem 0; `ERROS` sai 1; `NAO-CONSEGUI` sai 2; `PULADO` (outra instância com o lock) sai 0. O log passa de 4 MB e vira `.1`. O aceite da bead é uma passada em `mode: apply` com `result` `LIMPO`, o que saiu listado no log, o que ficou com o motivo, e `free_kb_after` maior que `free_kb_before`.

## Interruptores e prazos

- `run --dry-run` vence `--apply` e o arquivo `mode`. Sem nenhum dos dois, vale o arquivo `~/gt-remote/janitor/mode`: só a palavra exata `apply` liga (qualquer outra coisa, ou arquivo ilegível, é dry-run).
- `--min-idle-hours` (6), `--min-idle-unpublished-hours` (48), `--max-remove` (25 por passada), `--max-seconds` (540), `--tmux-socket` (`gc-remote`), `--state` (`~/gt-remote/janitor`), `--skip-worktrees`, `--skip-caches`. A raiz dos clones vem de `GT_REMOTE_GIT` (padrão `~/gt-remote/git`).
- Os prazos dos caches e a lista de raízes são constantes do script (`CACHES`, `PYTEST_HOURS`): mudar é mudar o código, pelo gate. Raiz nova só com medida.
- O job: `StartInterval` 7200, `ThrottleInterval` 300, `RunAtLoad` falso, prioridade baixa. Desligar de vez: `launchctl bootout gui/<uid>/com.gascity.mini16-janitor` e apagar o plist.

## O que não foi provado

- **Nada rodou no 16 de verdade.** O selftest (`scripts/mini16-janitor.selftest.sh`: 223 verificações e 39 mutantes, cada regra de segurança estragada numa cópia e reprovada por um cenário) é hermético: mundo sintético com origem local e o `node-remote-git.sh` real, tmux, lsof e launchctl de mentira. Não se mediu o tamanho que o zelador libera no 16, nem o tempo de uma passada com o load dele, nem o `lsof` do macOS contra processos de outros usuários.
- **Não existe o portão «bead fechada» do reaper do mini 64.** O nó não lê bead (sem Dolt; o atalho `bd` só existe no PATH de uma sessão e o puxador só aceita nome de sessão), então o critério é outro: sem sessão no tmux, sem processo dentro, parado há horas, git limpo, commit guardado por ref. Efeito: um worktree de sessão MORTA e parado há 6 h sai mesmo que a bead siga aberta; o trabalho dela está no branch `worker/<nome>` ou no origin.
- **Árvore suja nunca sai**: fica em `kept.dirty` até um humano decidir. O zelador não empurra WIP (o `git push` do 16 usa a credencial do dono, e um job não deve usá-la).
- **Corrida que sobra**: se o provider reaproveita um worktree antigo de mesmo nome (aliases `…-mini16-1`) entre o `wt-add` e o `tmux new-session` (~1 min), uma passada que caia ali remove o checkout e o start falha pelo caminho normal. Janela de uma passada a cada 2 h; não fechada.
- **Fora do escopo, medido pelo dog da ga-nb309ev em 17/12 e não remedido**: `~/gt` 53,7 GB (servidor aposentado), `~/.wa-bridge` 16 GB, `~/.dolt` 5,5 GB, `/opt/homebrew` 8,5 GB. As ~91 pastas `code_sign_clone` do Chrome em `/private/var/folders` são clones APFS: apagar não libera nada (provado com duas). No temp do usuário o dog viu `pytest-of-athos` 3,2 GB (coberto aqui) e «selftests ~0,5 GB» (não coberto: não sei que pastas são; raiz nova só depois de o primeiro dry-run mostrar).
- **Prazos de cache escolhidos por mim, não medidos**: npm 7, Homebrew e pip 14, restic 30 dias. Não comparei com a política de limpeza de cada ferramenta nem medi quanto cada raiz libera; o que sustenta a escolha é que cache é regenerável (apagar o velho custa um download a mais). Um cache que o npm lê no modo offline pode falhar até ser reabastecido.
