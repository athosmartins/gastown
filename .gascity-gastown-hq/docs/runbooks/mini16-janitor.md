# Zelador de disco do mini 16 (ga-l2v26z2)

## Contents

• Por que existe · O que ele decide, worktree por worktree · Os três estados: o que acontece quando uma leitura falha

## Por que existe

Em 17/12 o mini 16 ficou abaixo do piso de abertura de sessão (10-11 GB livres, piso 12, segundo a ga-l2v26z2) e parou de abrir sessão (ga-f8cp8tn). A limpeza foi à mão (ga-nb309ev, +5,3 GB), e a volta do problema não tinha dono: nada limpa o disco do 16 sozinho; o `host-disk-floor-watch` só detecta. Dois fatos, o primeiro lido da bead e o segundo no código:

- `com.gascity.worktree-reaper` e `com.gascity.city-disk-autoprune` estão `disabled` no 16 (`launchctl print gui/<uid>`, medido na ga-l2v26z2 em 17/12; não remedido aqui). E não adiantaria ligá-los como estão: o reaper decide por estado de bead (`_bead_lookup`, que roda `bd list`, em `scripts/worktree-reaper.sh`) e o autoprune parte do `gc rig list` e dos logs da cidade (`scripts/city-disk-autoprune.sh`), enquanto as sessões do 16 moram em `~/gt-remote/git` e o 16 não tem Dolt. Li os dois scripts; não os rodei no 16.
- O provider (`gc-session-ssh`) recolhe o worktree da sessão no `stop` só se o commit está em `origin/main` ou é o da ref da própria sessão (`WTCLEAN_SH`). O dog entrega empurrando `fix/<bead>-…` (prompt do `dog-remote-mini16`), que esse teste não reconhece, então o worktree de quem commitou fica no disco (lido no código; não medido no nó).

O zelador é o `scripts/mini16-janitor.py`. **Esta fatia (1/4, ga-l2v26z2.1) só RELATA**: `run` lê o tmux (socket `gc-remote`), o `lsof` e os clones em `~/gt-remote/git/<rig>/wt/<nome>`, julga cada worktree de sessão e grava um evento JSON por worktree dizendo se o checkout seria removível (`would_remove`) ou fica (`kept` e o motivo). Não há caminho de remoção no arquivo: a remoção (`--apply`), os caches e o job do launchd são as fatias 2/4, 3/4 e 4/4 (ga-l2v26z2.2 a .4). Rodar: `python3 -I scripts/mini16-janitor.py run`; a última linha da stdout é o resumo em JSON e o log vai para `~/gt-remote/janitor/janitor.jsonl` (`--state` troca a pasta). Só lê as sessões em `~/gt-remote/git`: não toca em `~/gt`, `~/.wa-bridge`, `~/.dolt` nem em dado da WA.

## O que ele decide, worktree por worktree

Na ordem; o primeiro motivo que vale mantém o worktree. Só chega a `would_remove` o que passa por todos.

| `reason` em `kept` | Quer dizer |
|---|---|
| `symlink`, `orphan`, `not_mine`, `bad_name`, `gone` | a entrada não é uma pasta nossa de worktree (link nunca é seguido; sem `.git`; dono ou nome fora do formato; sumiu no meio da passada) |
| `live` | há sessão com esse nome no tmux (o tmux troca `.` e `:` por `_` no nome da sessão, e o zelador confere os dois) |
| `in_use` | algum processo tem o cwd dentro da árvore (`lsof`) |
| `foreign` | o `.git` não é o arquivo de um worktree ligado, ou o git diz que é de OUTRO clone |
| `locked`, `op_in_progress` | trava do git; rebase, merge, cherry-pick, revert ou bisect a meio |
| `young` | algo da árvore (pasta, `.git`, HEAD, índice, reflog) mudou há menos de 6 h (`--min-idle-hours`) |
| `dirty` | alteração não commitada ou arquivo novo: trabalho, nunca entra no relatório |
| `unreferenced_head` | HEAD solto num commit que nenhuma ref do `repo.git` guarda: a pasta seria o único lugar dele |
| `young_unpublished` | o commit não está no origin e a árvore está parada há menos de 48 h (`--min-idle-unpublished-hours`) |
| `git_unreadable`, `status_unreadable`, `head_unreadable`, `published_unreadable` | o git não deixou ler (ou avisou ao ler; `published_unreadable` = não consegui ver se o origin guarda o commit, em qualquer idade): «não sei», fica; conta em `worktrees.unknown` |
| `deadline` | o prazo da passada (`--max-seconds`, 540) acabou antes de julgar este; o resultado sai `PARCIAL` |

`would_remove` quer dizer que o CHECKOUT sairia do disco, com o que o git ignora (build, cache), como já sai no `stop` do provider (o `wt-rm` remove com `--force`); os commits ficam no `repo.git`, e por isso uma ref do repo tem de guardar o HEAD (o branch `worker/<nome>`, outro branch ou o origin; `unreferenced_head` cobre o HEAD solto). O evento traz `reason` `published` ou `unpublished` (o commit passou dos 48 h sem estar no origin), o `sha` e o `kb` do checkout. «Publicado» = o commit é ancestral de `origin/main` ou está contido em `refs/remotes/origin/*` (ou `refs/gt/published/*`) do clone: o zelador NÃO faz fetch, vale o que o clone já tem (o selftest prova que roda sem a origem).

Premissas conferidas no nó em 18/12, numa sessão do 16: o nome da sessão no tmux (socket `gc-remote`) é igual ao do diretório em `wt/`, e `lsof -d cwd -Fpn` devolve `p<pid>`, `fcwd` e `n<caminho>`. O que NÃO foi provado:

- **Nada rodou contra as árvores reais do 16.** O selftest (`scripts/mini16-janitor.selftest.sh`) é hermético: mundo montado pelo `node-remote-git.sh` real, tmux e lsof de mentira. Não se mediu quanto o zelador liberaria no 16, nem o tempo de uma passada com o load dele. O tmux e o `lsof` REAIS foram conferidos à mão em 18/12, num mundo sintético (nenhum worktree real tocado): a passada saiu `LIMPO` sem erro e um `sleep` com o cwd dentro do worktree virou `kept/in_use`; como teste automático isso fica para a fatia 2/4. `not_mine` não tem teste (precisa de outro uid).
- **Não existe o portão «bead fechada» do reaper do mini 64** (o nó não lê bead). O critério é outro: sem sessão no tmux, sem processo dentro, parado há horas, git limpo, commit guardado por ref. Efeito: um worktree de sessão MORTA e parado há 6 h entra no relatório mesmo que a bead siga aberta; o trabalho dela está no branch `worker/<nome>` ou no origin.
- **Árvore suja nunca entra**: fica em `kept.dirty` até um humano decidir (o `git status` roda com `--untracked-files=all`: a config do nó não esconde arquivo novo).
- **Para a fatia 2/4 (remoção):** os snapshots do tmux e do lsof são tirados uma vez no início e o prazo só é checado entre worktrees (um `judge` faz ~5 chamadas de git de até 60 s); quem remove tem de reler `live` e `in_use` de cada item logo antes de remover. O `GIT_NO_LAZY_FETCH=1` só vale no git ≥ 2.44 e a versão do git do 16 não foi conferida.
- **O tmux «no server running» vale «ninguém vivo».** Se o socket que o zelador procura não for o do provider (outro `TMUX_TMPDIR`, como pode acontecer sob o launchd), toda sessão parece morta e só o `lsof` e as 6 h de parada protegem. Rodado à mão por ssh o ambiente é o do provider; antes de agendar o job (fatia 3/4) confira que ele enxerga as sessões vivas.

## Os três estados: o que acontece quando uma leitura falha

«Não consegui ler» nunca vira «não tem». Duas famílias:

- **Leitura da passada inteira** (tmux, lsof, a pasta dos clones, o `repo.git` de um clone): sem resposta, nenhum worktree é julgado, o resultado é `NAO-CONSEGUI` (rc 2) e o motivo vai a `inert` no resumo. O `lsof` só vale se a lista traz o próprio zelador (canário). O tmux «no server running» é lista vazia de verdade, não erro; a entrada de `~/gt-remote/git` que não é clone (sem `repo.git`, ou arquivo solto) é pulada, mas um `repo.git` que não abre por permissão ou E/S é «não sei».
- **Leitura de UM item** (o git de um worktree, os carimbos, o `wt/` de um clone): só aquele item fica e a passada segue, para um worktree quebrado não calar o zelador para sempre. `worktrees.unknown` conta quantos ficaram por «não sei»: um número que não zera passada após passada é o sinal para olhar à mão (a passada segue `LIMPO` com `unknown` > 0, de propósito). O resumo diz também onde olhou (`gr`, a pasta dos clones) e quantos clones achou (`rigs`): `seen` 0 com `rigs` 0 é pasta errada, não «nenhum worktree». `worktrees.kb` é um MÍNIMO: o que não deu para medir vai em `kb_unmeasured`. O `wt/` de um clone que não abre vai a `inert` (`wt:<rig>`): os outros clones seguem, e a passada não sai `LIMPO`.
- `--now` e os limites (`--min-idle-hours`, `--min-idle-unpublished-hours`, `--max-seconds`) que não são números finitos > 0 são recusados (rc 64), assim como qualquer flag que o zelador não tem (a `--apply` ainda não existe). Log que não grava (a pasta de estado não abre, ou o disco enche no meio) não derruba o relatório, que sai pela stdout, mas a passada sai `ERROS` (rc 1), nunca `LIMPO`. `PARCIAL` (prazo estourado) sai 0.
