#!/usr/bin/env bash
# T-14: nó novo com o plugin sincroniza a cadeia INTEIRA a partir de um único par que só foi cadastrado
# no fim da cadeia — o pior caso do defeito #8.
#
# REGRESSÃO de RBBNet/besu-permissioning-plugin#8 (corrigido na v1.0.0-rc.2 pelo PR #11). Durante a
# sincronização FULL, o Besu reavalia as conexões a cada bloco importado, e o plugin decidia pelo estado
# da cabeça LOCAL, que é um bloco antigo. O par só cadastrado depois daquele bloco era derrubado
# ("Disconnecting from peer that is not permitted to maintain ongoing connection") e o nó podia travar.
# A evidência da correção no PR #11 usou a cadeia curta do T-08 (~128 blocos), com o par cadastrado no
# começo; aqui a cadeia é a da execução inteira (centenas de blocos) e o único par, o 'candidato' do
# T-12, só foi cadastrado perto do fim. Em quase todo o histórico, o contrato recusaria a conexão.
#
# Especificação (comportamento do antigo permissionamento nativo): até a 1ª sincronização, só a saída
# para os nós fixos (static-nodes.json) é permitida, sem consultar o contrato; depois, o contrato decide.

fase "Teste T-14: nó com plugin sincroniza cadeia longa por um par cadastrado tarde (regressão de #8 — plugin ${PLUGIN_VERSAO})"
ESTADO_ATUAL="${ESTADO_ATUAL:-E12}"
SN="$TRAB/start-network"
SP="$TRAB/scripts-permissionamento"
PORTA_TARDIO=${PORTA_TARDIO:-20011}
PORTA_CAND=${PORTA_CAND:-20010}
rbbcli() { em "$SN" executar "rbb-cli $*" ./rbb-cli "$@"; }
fatov() { jq -r --arg k "$1" 'select(.tipo=="fato" and .chave==$k) | .valor' "$EXEC_DIR/fatos.jsonl" | tail -1; }
LOG_PERM_TARDIO="$SN/volumes/tardio/logs/besu_permissionamento.log"


passo "Preparar o nó 'tardio': Besu ${BESU_VERSAO_PLUGIN} + plugin, Bonsai, discovery desligado, static-node só para o 'candidato'"
rbbcli node create tardio
K_TARDIO=$(sed 's/^0x//' "$SN/.env.configs/nodes/tardio/key.pub")
K_CAND=$(sed 's/^0x//' "$SN/.env.configs/nodes/candidato/key.pub")
fato no.tardio.chave_publica "0x$K_TARDIO"
rbbcli config set "nodes.tardio.ports+=[\"${PORTA_TARDIO}:8545\"]"
rbbcli config set nodes.tardio.environment.BESU_DISCOVERY_ENABLED=false
rbbcli config set 'nodes.tardio.environment.BESU_DATA_STORAGE_FORMAT="BONSAI"'
printf '[\n"enode://%s@candidato:30303"\n]\n' "$K_CAND" > "$SN/volumes/tardio/static-nodes.json"
rbbcli config render-templates
cat >> "$SN/docker-compose.override.yml" <<EOF2
  tardio:
    image: ${BESU_IMAGEM_PLUGIN}
    command: ${BESU_COMANDO_PLUGIN}
    volumes:
      - ${TRAB}/plugin/besu-plugin-permissioning.jar:/opt/besu/plugins/besu-plugin-permissioning.jar:ro
EOF2
cp "$SN/docker-compose.override.yml" "$EXEC_DIR/docker-compose.override.yml"
fato t14.bloco_antes_do_cadastro_tardio "$(bloco_atual "$PORTA_VALIDATOR")"
em "$SP" executar "addLocalNode tardio (Writer)" node node-rules-v2.js addLocalNode "0x${K_TARDIO:0:64}" "0x${K_TARDIO:64:64}" Writer tardio
estado E13 "E12 + nó 'tardio' (Besu ${BESU_VERSAO_PLUGIN} com plugin, sincronizando desde o gênesis só pelo 'candidato') cadastrado"
ESTADO_ATUAL="E13"

passo "Prova de que o caso é difícil: no estado anterior ao cadastro do 'candidato', o contrato recusa a conexão tardio → candidato"
B_ANTES_CAND=$(fatov t12.bloco_antes_do_cadastro_candidato)
BV=$(bloco_atual "$PORTA_VALIDATOR")
fato t14.bloco_antes_do_cadastro_candidato "${B_ANTES_CAND:-?}"
fato t14.altura_da_cadeia_ao_subir "$BV"
[ -n "$B_ANTES_CAND" ] || abortar "fato t12.bloco_antes_do_cadastro_candidato ausente (o T-14 depende do T-12)"
R=$(node "$RAIZ/ferramentas/ingress.js" caminhos "http://localhost:$PORTA_WRITER" "$B_ANTES_CAND" "0x$K_TARDIO" "0x$K_CAND")
echo "$R" >> "$EXEC_DIR/caminhos.jsonl"
verificar T-14a "Ingress de nós no bloco $B_ANTES_CAND ($(( B_ANTES_CAND * 100 / BV ))% da cadeia): tardio → candidato" "recusa" "$(jq -r .nativo_no <<<"$R")" "$R"
R=$(node "$RAIZ/ferramentas/ingress.js" caminhos "http://localhost:$PORTA_WRITER" "$BV" "0x$K_TARDIO" "0x$K_CAND")
echo "$R" >> "$EXEC_DIR/caminhos.jsonl"
verificar T-14b "Ingress de nós no bloco atual ($BV): tardio → candidato" "permite" "$(jq -r .nativo_no <<<"$R")" "$R"

passo "Subir o 'tardio' e acompanhar a sincronização (até 10 min), amostrando pares e bloco a cada 1 s"
# Cada amostra: instante UTC (epoch), pares e bloco do tardio. A trava "Node reached sync" do plugin
# divide as amostras em ANTES (sincronização: só nós fixos, regressão de #8) e DEPOIS (o contrato decide).
AMOSTRAS="$EXEC_DIR/t14-amostras.tsv"; printf 'epoch\tpares\tbloco_tardio\tbloco_validator\n' > "$AMOSTRAS"
em "$SN" executar "subir tardio" docker compose up -d tardio
esperar_ate "RPC do tardio" 180 responde "$PORTA_TARDIO" || abortar "tardio não respondeu"
t0=$SECONDS; sincronizou_em=""
while (( SECONDS - t0 < 600 )); do
  # instante lido por último: uma amostra só conta como anterior à trava se as leituras terminaram antes dela
  p=$(pares "$PORTA_TARDIO"); b=$(bloco_atual "$PORTA_TARDIO"); bv=$(bloco_atual "$PORTA_VALIDATOR")
  printf '%s\t%s\t%s\t%s\n' "$(python3 -c 'import time; print("%.3f" % time.time())')" "$p" "$b" "$bv" >> "$AMOSTRAS"
  if [ -z "$sincronizou_em" ] && acompanha "$PORTA_VALIDATOR" "$PORTA_TARDIO"; then sincronizou_em=$SECONDS; fi
  # depois de sincronizado, observa mais 60 s (reconexões após a trava)
  [ -n "$sincronizou_em" ] && (( SECONDS - sincronizou_em >= 60 )) && break
  sleep 1
done
fato t14.segundos_ate_sincronizar "$(( ${sincronizou_em:-$SECONDS} - t0 ))"
CONSOLE_TS=$(cd "$SN" && docker compose logs --timestamps tardio 2>/dev/null)
CONSOLE=$(cd "$SN" && docker compose logs tardio 2>/dev/null)
( cd "$SN" && docker compose logs --timestamps tardio > "$EXEC_DIR/nos/tardio-console-t14.log" 2>&1 )
# instante (epoch) da trava, pelo carimbo do docker (UTC) na linha do plugin
TRAVA_TS=$(grep -m1 'Node reached sync' <<<"$CONSOLE_TS" | grep -o '[0-9]\{4\}-[0-9-]*T[0-9:.]*Z' | head -1)
# (python3 em vez de "date -d", que não existe no macOS)
TRAVA=$( [ -n "$TRAVA_TS" ] && python3 -c 'import sys,datetime as d; t=sys.argv[1].rstrip("Z"); b,_,f=t.partition("."); print("%.3f" % (d.datetime.strptime(b,"%Y-%m-%dT%H:%M:%S").replace(tzinfo=d.timezone.utc).timestamp()+float("0."+(f or "0"))))' "$TRAVA_TS" )
fato t14.instante_da_trava "${TRAVA_TS:-nenhum}"
antes()  { awk -F'\t' -v t="${TRAVA:-9999999999}" 'NR>1 && $1 <  t' "$AMOSTRAS"; }
depois() { awk -F'\t' -v t="${TRAVA:-9999999999}" 'NR>1 && $1 >= t' "$AMOSTRAS"; }
# mínimo de pares ANTES da trava, a partir da 1ª amostra com par (antes de conectar, 0 é esperado)
MIN_ANTES=$(antes | awk -F'\t' 'c==0 && $2>=1 {c=1} c==1 && $2!="" {if (m=="" || $2<m) m=$2} END {print m}')
N_ANTES=$(antes | awk -F'\t' 'c==0 && $2>=1 {c=1} c==1' | wc -l | tr -d ' ')
BLOCO_TRAVA=$(antes | tail -1 | cut -f3); BV_TRAVA=$(antes | tail -1 | cut -f4)
ZEROS_DEPOIS=$(depois | awk -F'\t' '$2=="0"' | wc -l | tr -d ' ')
FIM_ZEROS=$(depois | awk -F'\t' '$2=="0" {u=$1} END {print u}')
RECON=$( [ -n "$FIM_ZEROS" ] && awk -v a="$TRAVA" -v b="$FIM_ZEROS" 'BEGIN {printf "%.0f", b - a + 1}' )
fato t14.amostras "$(($(wc -l < "$AMOSTRAS") - 1)) no total; $N_ANTES antes da trava com par (mínimo ${MIN_ANTES:-?}); $(depois | wc -l | tr -d ' ') depois ($ZEROS_DEPOIS com 0 par)"
fato t14.bloco_na_trava "tardio ${BLOCO_TRAVA:-?}, validator ${BV_TRAVA:-?} (última amostra antes da trava)"
info "amostras em torno da trava (epoch, pares, bloco tardio, bloco validator):"
awk -F'\t' -v t="${TRAVA:-0}" 'NR>1 && $1 >= t-4 && $1 <= t+8' "$AMOSTRAS" | sed 's/^/    │ /'
info "console do tardio — plugin, desconexões e erros (até 12 linhas):"
grep -i -E "fixed node|reached sync|not permitted|disconnect|invalid|BadBlock|DENIED|ERROR" <<<"$CONSOLE_TS" | head -12 | cut -c1-240 | sed 's/^/    │ /'
BV=$(bloco_atual "$PORTA_VALIDATOR"); BT=$(bloco_atual "$PORTA_TARDIO")
fato t14.bloco_validator "$BV"; fato t14.bloco_tardio "$BT"
# linhas de decisão do plugin antes/depois da trava, pela ordem no console
ATE_TRAVA=$(awk '/Node reached sync/ {exit} {print}' <<<"$CONSOLE")
APOS_TRAVA=$(awk 'f {print} /Node reached sync/ {f=1}' <<<"$CONSOLE")
conta() { grep -c "$1" <<<"$2" || true; }

verificar T-14c "plugin do tardio carregou o 'candidato' como nó fixo" "Loaded 1 fixed node(s)" "$(grep -o 'Loaded [0-9]* fixed node(s)' <<<"$CONSOLE" | tail -1)"
verificar_que T-14d "tardio baixou a cadeia inteira só pelo 'candidato'" "a ≤ 1 bloco do validator" "validator $BV, tardio ${BT:-?}" \
  acompanha "$PORTA_VALIDATOR" "$PORTA_TARDIO"
verificar_que T-14e "DURANTE a sincronização (antes da trava), o tardio não perdeu o par (regressão de ${ISSUE_PLUGIN_SYNC_DERRUBA_PARES:-#8})" \
  "≥ 1 par em todas as amostras após conectar; 0 'not permitted to maintain ongoing connection' e 0 'DENIED' antes da trava" \
  "mínimo ${MIN_ANTES:-?} par(es) em $N_ANTES amostra(s); $(conta 'not permitted to maintain ongoing connection' "$ATE_TRAVA") desconexão(ões) e $(conta DENIED "$ATE_TRAVA") DENIED antes da trava" \
  test "${MIN_ANTES:-0}" -ge 1 -a "$(conta 'not permitted to maintain ongoing connection' "$ATE_TRAVA")" -eq 0 -a "$(conta DENIED "$ATE_TRAVA")" -eq 0
verificar_que T-14f "plugin do tardio registrou que sincronizou (a partir daí o NodeRules decide)" "≥ 1 linha 'Node reached sync'" \
  "${TRAVA_TS:-nenhuma}" test -n "$TRAVA_TS"
# A trava fecha quando o Besu declara isInSync(): cabeça local a ≤ 5 blocos (DEFAULT_IN_SYNC_TOLERANCE) da
# altura estimada do melhor par (o nativo fazia o mesmo). Se o cadastro do próprio nó estiver nesses últimos
# blocos, a 1ª decisão do contrato o recusa; o Besu tenta de novo o static node em ~60 s. O "bloco na trava"
# abaixo é a última amostra (1 s) antes dela: a importação final pode ter acontecido no intervalo.
observar T-14h "logo após a trava (cabeça local a ≤ 5 blocos da rede), o contrato decide antes de enxergar o cadastro do tardio, feito depois do bloco $(fatov t14.bloco_antes_do_cadastro_tardio) (última amostra antes da trava: bloco ${BLOCO_TRAVA:-?})" \
  "0 'DENIED'; 0 amostra(s) sem par" \
  "$(conta DENIED "$APOS_TRAVA") 'DENIED'; $ZEROS_DEPOIS amostra(s) sem par$( [ -n "$RECON" ] && echo "; reconectado em até ${RECON} s após a trava")"
conectado_e_sincronizado() { tem_pares "$PORTA_TARDIO" 1 && acompanha "$PORTA_VALIDATOR" "$PORTA_TARDIO"; }
verificar_que T-14i "60 s após sincronizar, o tardio está conectado e acompanhando a cadeia" "≥ 1 par e a ≤ 1 bloco do validator" \
  "$(pares "$PORTA_TARDIO") par(es); validator $(bloco_atual "$PORTA_VALIDATOR"), tardio $(bloco_atual "$PORTA_TARDIO")" \
  conectado_e_sincronizado

passo "Depois da sincronização, o contrato decide: descadastrar o 'tardio' derruba a conexão"
em "$SP" executar "consultar o tardio" node node-rules-v2.js isNodeActive "0x${K_TARDIO:0:64}" "0x${K_TARDIO:64:64}"
em "$SP" executar "desativar o tardio no NodeRulesV2" node node-rules-v2.js updateLocalNodeStatus "0x${K_TARDIO:0:64}" "0x${K_TARDIO:64:64}" false
estado E14 "E13 com o 'tardio' desativado no NodeRulesV2"
ESTADO_ATUAL="E14"
sem_pares() { local n; n=$(pares "$PORTA_TARDIO"); [ -n "$n" ] && [ "$n" -eq 0 ]; }
esperar_ate "tardio perder a conexão com o candidato" 120 sem_pares || true
CONSOLE=$(cd "$SN" && docker compose logs --since 3m tardio 2>/dev/null)
verificar T-14g "desativado no contrato depois de sincronizado, o tardio é desconectado (o NodeRules decide)" "0 par(es)" "$(pares "$PORTA_TARDIO") par(es)"
( cd "$SN" && docker compose logs --timestamps tardio > "$EXEC_DIR/nos/tardio-console-t14.log" 2>&1 )
