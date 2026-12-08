## Contents

* Para que serve e como funciona
* As regras do Athos e onde vivem no código
* O que nunca fecha (e o caso do Chrome)
* Ligar, desligar e ensaiar
* Ler o log
* A primeira noite (aceite)
* O que NÃO foi provado

# MBP à noite: fechar os apps do Athos (ga-niwhqu6)

## Para que serve e como funciona

Decisão do Athos em 07/12 ~17:10: *«depois das 10 horas da noite, você tem autonomia para fechar tudo que tiver aberto no MacBook Pro para maximizar o espaço livre pro setup produzir»*. O caso vivo: 07/12 16:41, o MBP livre recusou por RAM (2921 MB < 3072) com Zen, Claude, WhatsApp e Raycast abertos (ga-o01cub8). Com mais `avail_mb` o preflight do `mbp-run.sh` deixa de recusar e o teto de slots (`1 + (avail − 3072) / 768`) sobe: 3840 MB são 2 sessões.

O order `mbp-night-quit` (cron UTC `*/10 1-9`, 22:00-06:59 locais) roda `scripts/mbp-night-quit.sh` **no mini**: janela → chaves → lock → `mbp-run.sh --check` (presença e `avail_mb` de antes: o MESMO número que o Pilot lê) → `ssh bash -s` com `mbp-presence.sh` e `mbp-night-quit-remote.sh` coladas → no MBP, `ps` lista os apps, cada um é classificado e os que podem fechar saem um a um (o mais pesado primeiro) por `osascript … to quit` → o mini espera ~15 s, lê o `--check` de novo e grava uma linha em `.gc/logs/mbp-night-quit.jsonl`.

## As regras do Athos e onde vivem no código

| Regra (bead) | Onde |
|---|---|
| 1 só depois das 22h e só com o MBP livre | janela `MBP_NQ_FROM_H`=22 até `MBP_NQ_TO_H`=7 (minha escolha: «início do expediente» não tem hora escrita), hora local do mini; livre = `mbp-presence.sh` (bloqueada, ou ociosa ≥ `MBP_AWAY_IDLE_S`=600 s); precisa de `.gc/mbp-offload.on` e respeita a pausa do Athos |
| 2 quit normal, nunca kill/força | `tell application id <id> to quit` (o id vai por argv); app que não sai em `NQ_WAIT_S`=30 s (pediu para salvar) é **recusa** e não é reperguntado na mesma noite; o único `kill` do código é o do prazo, no próprio `osascript` |
| 3 o que nunca fecha | próxima seção |
| 4 log do que fechou, recusou, memória antes/depois | jsonl abaixo |
| 5 destravou, para na hora | o corpo remoto reavalia presença e pausa antes de CADA app; prazo total `MBP_NQ_TOTAL_S`=200 s (não começa app novo depois dele; o em curso termina em até 15 + 30 s) |

## O que nunca fecha (e o caso do Chrome)

* **O Chrome de automação.** `com.athos.chrome-cdp` é o *label do launchd*, não um bundle id: o Chrome de automação é o **mesmo `Google Chrome.app`** do Chrome pessoal, lançado com `--remote-debugging-port=9222 --user-data-dir=~/.chrome-cdp`. O AppleScript endereça o app, não a instância; por isso o app que tem QUALQUER processo com `chrome-cdp`, `--remote-debugging-port` ou `--remote-debugging-pipe` (Playwright `channel=chrome`) na linha de comando fica **inteiro** (o pessoal junto, enquanto os dois rodam).
* **Agentes de barra de menu** (`LSUIElement`/`LSBackgroundOnly`): Tailscale e também o **Raycast** da bead. A regra 3 protege «agentes do setup» e daqui não se sabe quais são; fechar o Raycast é mudança de política (bead nova).
* Terminais (Terminal, iTerm, Ghostty, Warp, kitty, Alacritty, WezTerm, Hyper), Finder e o que estiver em `.gc/mbp-night-quit.keep` (um nome ou bundle id por linha, `#` comenta; **linha fora de `[A-Za-z0-9 ._+()-]` recusa a lista inteira e nada é tocado**).
* **Só é app o bundle com o executável principal rodando** (`<app>/Contents/MacOS/...` no `ps`). No `ps` de um Mac de verdade aparecem bundles do sistema (Weather, Home, Stocks, Journal, Photos...) só por causa de um processo de widget/extensão (`.appex`, `.xpc`): não são apps em execução, e o job nem os cita. Se mesmo assim o macOS responder que o app não está em execução (saiu entre o `ps` e o `quit`, ou o `ps` lista um processo que já morria), o log traz `kept` com `nao_rodando`: nada foi enviado, nada foi esperado, não conta como fechado nem como recusa.
* Só entra app sob `/Applications`, `/System/Applications`, o caminho do Cryptex da Apple e `~/Applications`. Daemons, launchd e tmux não são apps.
* O que não deu para classificar (Info.plist, `ps` ou lista ilegíveis) **fica aberto**: leitura que falha nunca vira «pode fechar».

## Ligar, desligar e ensaiar

* Liga com o reload da pack: `gc order show mbp-night-quit` (Source: `.../packs/town-deltas/orders/`). Sem `.gc/mbp-offload.on` o job é inerte.
* Desliga sem deploy: `touch $GC_CITY_PATH/.gc/mbp-night-quit.off` (apague para religar). A pausa do Athos (`gascity-mbp pausar`) também o segura.
* **Ensaio, a qualquer hora, sem fechar nada:** `bash scripts/mbp-night-quit.sh --dry-run`. Lista o que fecharia (`would_close`) e testa a permissão de Automação do macOS com um evento inofensivo (`get name`) em cada candidato.

## Ler o log

`tail -n 3 $GC_CITY_PATH/.gc/logs/mbp-night-quit.jsonl | jq '{ts,verdict,reason,stop,avail_before,avail_after,freed_mb,closed,refused,kept}'`. `verdict` OK (rodou até o fim ou parou por regra: ver `stop` = `presence_uso`, `pausado` ou `tempo`), PULADO (nada tentado: `inalcancavel` é o MBP dormindo; `presenca_uso:<porquê>`; `offload_desligado`; `outro_em_andamento`, `outro_comecando`, `outro_tomando_o_lock` (outro processo tomou o lock velho primeiro) e `lock_ilegivel` (o `find` não respondeu: o lock fica de quem está nele)...) ou FALHOU (não deu para saber; exit 1). `kept`/`refused` trazem o porquê em `why` (código antes dos dois pontos): `automacao`, `agente`, `lista`, `ilegivel`, `id_invalido`, `recusou_esta_noite`, `nao_rodando`, `ficou_aberto`, `negado` (`-1743`: o macOS não deixou), `timeout`, `nao_sei`, `resposta_inesperada` (o osascript voltou 0 mas não disse `nq_ran` nem `nq_idle`: o app fica e vira recusa). `freed_mb` é a soma do RSS dos que fecharam (estimativa; o app que saiu sozinho entre o `ps` e o `quit` NÃO conta: vira `nao_rodando`); `avail_mb` é o que vale, e o «depois» é lido se algo fechou OU foi recusado (um quit enviado pode ter liberado memória sem o app sair a tempo), senão é `null`. **Lendo `refused`:** `ficou_aberto` pode ser só um app lento (muitas abas: Zen, Claude); se o `ps` mostrar que saiu logo depois, suba `MBP_NQ_WAIT_S` (variável do mini; o padrão está em `mbp-night-quit-remote.sh`) e, se precisar, `MBP_NQ_TOTAL_S` (o `timeout` do order é 360 s: 200 + 15 + 30 + folga). `timeout` (rc 124) também pode ser app que ainda estava saindo: o job não espera nesse caso e não repergunta na mesma noite, então o log pode dizer `refused` de um app que fechou. Fora da janela não grava nada.

## A primeira noite (aceite)

1. **De dia, com o Athos na frente do MBP:** `bash scripts/mbp-night-quit.sh --dry-run`. O macOS pode pedir, por app, consentimento de Automação (o cliente do evento é o `sshd`, não o Terminal); o Athos clica Permitir. Repita até `refused` não trazer `negado`.
**O ensaio pode listar menos do que fecha de verdade:** apps sem dicionário de AppleScript (Electron, baseados em Firefox) provavelmente respondem erro ao `get name` e aparecem em `refused` em vez de `would_close`, embora o `quit` os feche. Confira na 1ª rodada de dia: se Zen ou Claude vierem como `refused` sem `negado`, o ensaio subestima; o que vale é a noite.
2. Conferir `would_close` e `kept`; o que importa e aparecer em `would_close` vai para `.gc/mbp-night-quit.keep`.
3. **Depois das 22h, com o MBP travado:** o log da rodada tem `closed`, `avail_before` < `avail_after`; `bash scripts/mbp-run.sh --check | grep -E 'avail_mb|slot_cap'`; o Pilot leva ≥ 2 beads ao MBP (precisa `avail` ≥ 3840 MB; a ga-o01cub8 baixa o piso com o MBP livre e muda essa conta).

## O que NÃO foi provado

O selftest (`scripts/mbp-night-quit.selftest.sh`, bash 5.2 e 3.2.57, 60 mutantes mortos) usa dublês **estritos** de `ps`, `plutil`, `osascript`, `ssh`, `mbp-run.sh` e da presença. Provado com o `ps`/`plutil`/`awk` REAIS do macOS (no mini, bash 3.2.57, `osascript` trocado por um dublê que não envia evento nenhum): a lista de candidatos caiu de 14 para 4 apps (Bitwarden, Calendar, Preview, Safari; a única diferença entre as duas rodadas é a exigência do executável principal). Não foi provado: o `osascript` REAL (que a 1ª linha da saída é `nq_ran`/`nq_idle`, sem ruído de stderr antes: qualquer outra coisa vira `resposta_inesperada`, o lado seguro) e o `quit` de um app de verdade; o MBP em si (os testes reais rodaram no mini); o consentimento de Automação e o que acontece sem alguém para clicar (esperado: `negado` ou `timeout` no log); o caminho do Cryptex (Safari) e as raízes `/Applications`; o cron `*/10 1-9` no engine; e a noite de aceite (apps fechados, `avail_mb` subindo, Pilot levando ≥ 2 beads).
