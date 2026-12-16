#!/usr/bin/env bash
# T-08: um nó NOVO ("entrante"), já no Besu ${BESU_VERSAO_PLUGIN} com o plugin, entra na rede.
#   1. Sem cadastro, tenta conectar ao nó "novo" (que também usa o plugin). Especificação: o plugin
#      do "novo" recusa.
#   2. É cadastrado no NodeRulesV2 (E4 → E5). Especificação: conecta e baixa a cadeia inteira
#      (sincronização FULL a partir do gênesis, como no roteiro de adição de nós), sem perder o par.
#
# REGRESSÃO de RBBNet/besu-permissioning-plugin#2 e #8 (corrigidos na v1.0.0-rc.2 pelos PRs #5 e #11).
# Na v1.0.0-rc.1 o plugin do próprio entrante avaliava a conexão de saída no estado do gênesis, onde o
# NodeIngress ainda não aponta para nenhum NodeRules, e recusava a própria conexão — antes e depois do
# cadastro ("Could not resolve NodeRules contract address. Rejecting connection."); o entrante ficava
# no bloco 0. Com o PR #5 o plugin consulta o Ingress diretamente; com o PR #11, até a 1ª sincronização
# ele permite só a saída para os nós fixos (static-nodes.json), sem consultar o contrato, e não derruba
# o par ao reavaliar as conexões em blocos antigos.

fase "Teste T-08: nó entrante com plugin entra na rede (regressão de #2 e #8 — plugin ${PLUGIN_VERSAO})"
ESTADO_ATUAL="E4"
SN="$TRAB/start-network"
SP="$TRAB/scripts-permissionamento"
PORTA_ENTRANTE=${PORTA_ENTRANTE:-20005}
PORTA_METRICAS_ENTRANTE=${PORTA_METRICAS_ENTRANTE:-29546}
rbbcli() { em "$SN" executar "rbb-cli $*" ./rbb-cli "$@"; }
LOG_PERM_NOVO="$SN/volumes/novo/logs/besu_permissionamento.log"
LOG_PERM_ENT="$SN/volumes/entrante/logs/besu_permissionamento.log"
console_ent() { cd "$SN" && docker compose logs entrante 2>/dev/null; }

passo "Preparar o nó entrante: Besu ${BESU_VERSAO_PLUGIN} + plugin, Bonsai, discovery desligado, static-node para o nó 'novo'"
rbbcli node create entrante
K_ENT=$(sed 's/^0x//' "$SN/.env.configs/nodes/entrante/key.pub")
K_NOVO=$(sed 's/^0x//' "$SN/.env.configs/nodes/novo/key.pub")
fato no.entrante.chave_publica "0x$K_ENT"
rbbcli config set "nodes.entrante.ports+=[\"${PORTA_ENTRANTE}:8545\"]"
rbbcli config set nodes.entrante.environment.BESU_DISCOVERY_ENABLED=false
rbbcli config set 'nodes.entrante.environment.BESU_DATA_STORAGE_FORMAT="BONSAI"'
printf '[\n"enode://%s@novo:30303"\n]\n' "$K_NOVO" > "$SN/volumes/entrante/static-nodes.json"
rbbcli config render-templates
cat >> "$SN/docker-compose.override.yml" <<EOF2
  entrante:
    image: ${BESU_IMAGEM_PLUGIN}
    command: ${BESU_COMANDO_PLUGIN}
    volumes:
      - ${TRAB}/plugin/besu-plugin-permissioning.jar:/opt/besu/plugins/besu-plugin-permissioning.jar:ro
    ports:
      - ${PORTA_METRICAS_ENTRANTE}:9545
EOF2
cp "$SN/docker-compose.override.yml" "$EXEC_DIR/docker-compose.override.yml"
em "$SN" executar "configuração efetiva do nó entrante" docker compose config entrante
cp "$EXEC_DIR/comandos/$(printf '%03d' "$N_CMD").log" "$EXEC_DIR/compose-entrante-efetivo.txt"

em "$SP" executar "consultar se o entrante está cadastrado" node node-rules-v2.js isNodeActive "0x${K_ENT:0:64}" "0x${K_ENT:64:64}"
verificar T-08a "entrante NÃO está ativo no NodeRulesV2" "ativo: false" \
  "$(grep -o 'ativo: [a-z]*' "$EXEC_DIR/comandos/$(printf '%03d' "$N_CMD").log" | tail -1)"

LINHAS_NOVO_ANTES=$(wc -l < "$LOG_PERM_NOVO" | tr -d ' ')
log_novo_depois() { tail -n +"$((LINHAS_NOVO_ANTES + 1))" "$LOG_PERM_NOVO" 2>/dev/null; }
conta_novo() { log_novo_depois | grep -c "$1" || true; }

passo "Subir o entrante (sem cadastro) e observar por 90 s"
em "$SN" executar "subir entrante" docker compose up -d entrante
esperar_ate "RPC do entrante" 180 responde "$PORTA_ENTRANTE" || abortar "entrante não respondeu"
fato t08.versao_entrante "$(rpc "$PORTA_ENTRANTE" web3_clientVersion | jq -r .result)"
max_pares=0
for i in $(seq 1 18); do p=$(pares "$PORTA_ENTRANTE"); [ -n "$p" ] && [ "$p" -gt "$max_pares" ] && max_pares=$p; sleep 5; done

info "log de permissionamento do nó 'novo' (plugin) sobre o entrante:"
log_novo_depois | grep "enode://$K_ENT" | grep -v Checking | head -3 | cut -c1-240 | sed 's/^/    │ /'
info "log de permissionamento do PRÓPRIO entrante (plugin) — decisões e erros:"
grep -v Checking "$LOG_PERM_ENT" 2>/dev/null | grep -E "Rejected|Permitted|Could not resolve|fixed node|reached sync|ERROR|WARN" | head -6 | cut -c1-240 | sed 's/^/    │ /'
CONSOLE_ENT=$(console_ent)

verificar T-08b "entrante sem nenhum par durante 90 s" "0" "$max_pares"
verificar T-08c "plugin do entrante carregou o 'novo' como nó fixo (static-nodes.json)" "Loaded 1 fixed node(s)" \
  "$(grep -o 'Loaded [0-9]* fixed node(s)' <<<"$CONSOLE_ENT" | tail -1)"
verificar_que T-08d "a recusa vem do plugin do 'novo' (destino), e não do próprio entrante" \
  "≥ 1 'OnChainNodePermissioningProvider: Rejected enode://<entrante>' no 'novo'; 0 'Could not resolve' e 0 recusas da própria saída no entrante" \
  "$(conta_novo "OnChainNodePermissioningProvider: Rejected enode://$K_ENT") no 'novo'; $(grep -c 'Could not resolve' "$LOG_PERM_ENT" 2>/dev/null || true) 'Could not resolve' e $(grep -c "Rejected enode://$K_ENT.*-> enode://$K_NOVO" "$LOG_PERM_ENT" 2>/dev/null || true) recusa(s) da própria saída no entrante" \
  test "$(conta_novo "OnChainNodePermissioningProvider: Rejected enode://$K_ENT")" -ge 1 \
    -a "$(grep -c 'Could not resolve' "$LOG_PERM_ENT" 2>/dev/null || true)" -eq 0 \
    -a "$(grep -c "Rejected enode://$K_ENT.*-> enode://$K_NOVO" "$LOG_PERM_ENT" 2>/dev/null || true)" -eq 0
verificar T-08e "entrante parado no bloco 0 enquanto não cadastrado" "0" "$(bloco_atual "$PORTA_ENTRANTE")"

passo "Cadastrar o entrante no NodeRulesV2"
em "$SP" executar "addLocalNode entrante (Writer)" node node-rules-v2.js addLocalNode "0x${K_ENT:0:64}" "0x${K_ENT:64:64}" Writer entrante
em "$SP" executar "consultar se o entrante está cadastrado" node node-rules-v2.js isNodeActive "0x${K_ENT:0:64}" "0x${K_ENT:64:64}"
verificar T-08f "entrante ativo no NodeRulesV2 após o cadastro" "ativo: true" \
  "$(grep -o 'ativo: [a-z]*' "$EXEC_DIR/comandos/$(printf '%03d' "$N_CMD").log" | tail -1)"
fato t08.bloco_do_cadastro "$(bloco_atual "$PORTA_VALIDATOR")"
estado E5 "E4 + nó 'entrante' (Besu ${BESU_VERSAO_PLUGIN} com plugin, sincronizando desde o gênesis) cadastrado"

passo "Esperar o entrante conectar (até 3 min) e baixar a cadeia (até 3 min), amostrando os pares a cada 2 s"
t0=$SECONDS; conectou=não; min_pares_pos=""; amostras=0
while (( SECONDS - t0 < 360 )); do
  p=$(pares "$PORTA_ENTRANTE")
  if [ -n "$p" ] && [ "$p" -ge 1 ] && [ "$conectou" = não ]; then conectou=sim; fato t08.segundos_ate_conectar "$((SECONDS - t0))"; fi
  if [ "$conectou" = sim ] && [ -n "$p" ]; then
    amostras=$((amostras + 1)); { [ -z "$min_pares_pos" ] || [ "$p" -lt "$min_pares_pos" ]; } && min_pares_pos=$p
    acompanha "$PORTA_VALIDATOR" "$PORTA_ENTRANTE" && break
  fi
  (( SECONDS - t0 >= 180 )) && [ "$conectou" = não ] && break
  sleep 2
done
fato t08.segundos_ate_sincronizar "$((SECONDS - t0))"
fato t08.amostras_de_pares_durante_a_sincronizacao "$amostras (mínimo: ${min_pares_pos:-?})"
BV=$(bloco_atual "$PORTA_VALIDATOR"); BE=$(bloco_atual "$PORTA_ENTRANTE")
fato t08.bloco_validator "$BV"
fato t08.bloco_entrante "$BE"
esperar_ate "plugin do entrante registrar que sincronizou" 60 bash -c "cd '$SN' && docker compose logs entrante 2>/dev/null | grep -c 'Node reached sync' | grep -q '^[1-9]'" || true
CONSOLE_ENT=$(console_ent)

info "console do entrante — plugin, desconexões e erros (até 10 linhas):"
grep -i -E "fixed node|reached sync|not permitted|invalid|BadBlock|bad block|ERROR" <<<"$CONSOLE_ENT" \
  | tail -10 | cut -c1-240 | sed 's/^/    │ /'
mkdir -p "$EXEC_DIR/nos"; ( cd "$SN" && docker compose logs --timestamps entrante > "$EXEC_DIR/nos/entrante-console-t08.log" 2>&1 )

verificar_que T-08g "após o cadastro, o plugin do 'novo' permite o entrante" \
  "≥ 1 linha 'Permitted enode://<entrante>' no 'novo'" "$(conta_novo "Permitted enode://$K_ENT") linha(s)" \
  test "$(conta_novo "Permitted enode://$K_ENT")" -ge 1
verificar_que T-08h "entrante conectado e com a cadeia inteira (sincronização FULL desde o gênesis)" "a ≤ 1 bloco do validator" \
  "validator $BV, entrante ${BE:-?}" acompanha "$PORTA_VALIDATOR" "$PORTA_ENTRANTE"
verificar_que T-08i "o entrante não perdeu o par durante a sincronização (regressão de ${ISSUE_PLUGIN_SYNC_DERRUBA_PARES:-#8})" \
  "≥ 1 par em todas as amostras após conectar; 0 'not permitted to maintain ongoing connection'" \
  "mínimo ${min_pares_pos:-?} par(es) em $amostras amostra(s); $(grep -c 'not permitted to maintain ongoing connection' <<<"$CONSOLE_ENT" || true) desconexão(ões)" \
  test "${min_pares_pos:-0}" -ge 1 -a "$(grep -c 'not permitted to maintain ongoing connection' <<<"$CONSOLE_ENT" || true)" -eq 0
verificar T-08j "plugin do entrante registrou que sincronizou (a partir daí o NodeRules decide)" "sim" \
  "$(grep -c 'Node reached sync' <<<"$CONSOLE_ENT" | grep -q '^[1-9]' && echo sim || echo não)"
verificar T-08k "nenhum bloco declarado inválido pelo entrante" "0" "$(grep -c -i 'Invalid block' <<<"$CONSOLE_ENT" || true)"

passo "Parar o entrante (libera memória para os próximos testes; logs já guardados e coletados na finalização)"
em "$SN" executar "parar entrante" docker compose stop entrante
