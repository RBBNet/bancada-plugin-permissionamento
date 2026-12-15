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

passo "Liberar memória: parar o writer (o 'candidato' do T-12 será o único par do novo nó)"
em "$SN" executar "parar writer" docker compose stop writer

passo "Preparar o nó 'tardio': Besu ${BESU_VERSAO_PLUGIN} + plugin, Forest, discovery desligado, static-node só para o 'candidato'"
rbbcli node create tardio
K_TARDIO=$(sed 's/^0x//' "$SN/.env.configs/nodes/tardio/key.pub")
K_CAND=$(sed 's/^0x//' "$SN/.env.configs/nodes/candidato/key.pub")
fato no.tardio.chave_publica "0x$K_TARDIO"
rbbcli config set "nodes.tardio.ports+=[\"${PORTA_TARDIO}:8545\"]"
rbbcli config set nodes.tardio.environment.BESU_DISCOVERY_ENABLED=false
rbbcli config set 'nodes.tardio.environment.BESU_DATA_STORAGE_FORMAT="FOREST"'
printf '[\n"enode://%s@candidato:30303"\n]\n' "$K_CAND" > "$SN/volumes/tardio/static-nodes.json"
rbbcli config render-templates
cat >> "$SN/docker-compose.override.yml" <<EOF2
  tardio:
    image: ${BESU_IMAGEM_PLUGIN}
    volumes:
      - ${TRAB}/plugin/besu-plugin-permissioning.jar:/opt/besu/plugins/besu-plugin-permissioning.jar:ro
EOF2
cp "$SN/docker-compose.override.yml" "$EXEC_DIR/docker-compose.override.yml"
em "$SP" executar "addLocalNode tardio (Writer)" node node-rules-v2.js addLocalNode "0x${K_TARDIO:0:64}" "0x${K_TARDIO:64:64}" Writer tardio
estado E13 "E12 + nó 'tardio' (Besu ${BESU_VERSAO_PLUGIN} com plugin, sincronizando desde o gênesis só pelo 'candidato') cadastrado"
ESTADO_ATUAL="E13"

passo "Prova de que o caso é difícil: no estado anterior ao cadastro do 'candidato', o contrato recusa a conexão tardio → candidato"
B_ANTES_CAND=$(fatov t12.bloco_antes_do_cadastro_candidato)
BV=$(bloco_atual "$PORTA_VALIDATOR")
fato t14.bloco_antes_do_cadastro_candidato "${B_ANTES_CAND:-?}"
fato t14.altura_da_cadeia_ao_subir "$BV"
[ -n "$B_ANTES_CAND" ] || abortar "fato t12.bloco_antes_do_cadastro_candidato ausente (o T-14 depende do T-12)"
R=$(node "$RAIZ/ferramentas/ingress.js" caminhos "http://localhost:$PORTA_VALIDATOR" "$B_ANTES_CAND" "0x$K_TARDIO" "0x$K_CAND")
echo "$R" >> "$EXEC_DIR/caminhos.jsonl"
verificar T-14a "Ingress de nós no bloco $B_ANTES_CAND ($(( B_ANTES_CAND * 100 / BV ))% da cadeia): tardio → candidato" "recusa" "$(jq -r .nativo_no <<<"$R")" "$R"
R=$(node "$RAIZ/ferramentas/ingress.js" caminhos "http://localhost:$PORTA_VALIDATOR" "$BV" "0x$K_TARDIO" "0x$K_CAND")
echo "$R" >> "$EXEC_DIR/caminhos.jsonl"
verificar T-14b "Ingress de nós no bloco atual ($BV): tardio → candidato" "permite" "$(jq -r .nativo_no <<<"$R")" "$R"

passo "Subir o 'tardio' e acompanhar a sincronização (até 10 min), amostrando os pares a cada 2 s"
em "$SN" executar "subir tardio" docker compose up -d tardio
esperar_ate "RPC do tardio" 180 responde "$PORTA_TARDIO" || abortar "tardio não respondeu"
t0=$SECONDS; conectou=não; min_pares=""; amostras=0; zeros=0
while (( SECONDS - t0 < 600 )); do
  p=$(pares "$PORTA_TARDIO")
  if [ -n "$p" ] && [ "$p" -ge 1 ] && [ "$conectou" = não ]; then conectou=sim; fato t14.segundos_ate_conectar "$((SECONDS - t0))"; fi
  if [ "$conectou" = sim ] && [ -n "$p" ]; then
    amostras=$((amostras + 1)); [ "$p" -eq 0 ] && zeros=$((zeros + 1))
    { [ -z "$min_pares" ] || [ "$p" -lt "$min_pares" ]; } && min_pares=$p
    acompanha "$PORTA_VALIDATOR" "$PORTA_TARDIO" && break
  fi
  (( SECONDS - t0 >= 180 )) && [ "$conectou" = não ] && break
  sleep 2
done
fato t14.segundos_ate_sincronizar "$((SECONDS - t0))"
fato t14.amostras_de_pares "$amostras amostra(s), mínimo ${min_pares:-?}, $zeros com 0 par"
esperar_ate "plugin do tardio registrar que sincronizou" 60 bash -c "cd '$SN' && docker compose logs tardio 2>/dev/null | grep -c 'Node reached sync' | grep -q '^[1-9]'" || true
BV=$(bloco_atual "$PORTA_VALIDATOR"); BT=$(bloco_atual "$PORTA_TARDIO")
fato t14.bloco_validator "$BV"; fato t14.bloco_tardio "$BT"
CONSOLE=$(cd "$SN" && docker compose logs tardio 2>/dev/null)
( cd "$SN" && docker compose logs --timestamps tardio > "$EXEC_DIR/nos/tardio-console-t14.log" 2>&1 )
info "console do tardio — plugin, desconexões e erros (até 10 linhas):"
grep -i -E "fixed node|reached sync|not permitted|invalid|BadBlock|DENIED|ERROR" <<<"$CONSOLE" | tail -10 | cut -c1-240 | sed 's/^/    │ /'
LINHA_SYNC=$(grep -m1 'Node reached sync' <<<"$CONSOLE" | cut -c1-200)

verificar T-14c "plugin do tardio carregou o 'candidato' como nó fixo" "Loaded 1 fixed node(s)" "$(grep -o 'Loaded [0-9]* fixed node(s)' <<<"$CONSOLE" | tail -1)"
verificar_que T-14d "tardio baixou a cadeia inteira só pelo 'candidato'" "a ≤ 1 bloco do validator" "validator $BV, tardio ${BT:-?}" \
  acompanha "$PORTA_VALIDATOR" "$PORTA_TARDIO"
verificar_que T-14e "o tardio não perdeu o par durante a sincronização (regressão de ${ISSUE_PLUGIN_SYNC_DERRUBA_PARES:-#8})" \
  "≥ 1 par em todas as amostras após conectar; 0 'not permitted to maintain ongoing connection'; 0 'DENIED'" \
  "mínimo ${min_pares:-?} em $amostras amostra(s); $(grep -c 'not permitted to maintain ongoing connection' <<<"$CONSOLE" || true) desconexão(ões); $(grep -c 'DENIED' <<<"$CONSOLE" || true) DENIED" \
  test "${min_pares:-0}" -ge 1 -a "$(grep -c 'not permitted to maintain ongoing connection' <<<"$CONSOLE" || true)" -eq 0 -a "$(grep -c 'DENIED' <<<"$CONSOLE" || true)" -eq 0
verificar_que T-14f "plugin do tardio registrou que sincronizou (a partir daí o NodeRules decide)" "≥ 1 linha 'Node reached sync'" \
  "${LINHA_SYNC:-nenhuma}" test -n "$LINHA_SYNC"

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
