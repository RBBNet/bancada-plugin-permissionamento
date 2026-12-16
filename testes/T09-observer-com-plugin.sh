#!/usr/bin/env bash
# T-09: entrada de um nó com o plugin como OBSERVER — pelo boot configurado como BOOTNODE, e não por
# static-node (é assim que observers entram na RBB, pelo observer-boot).
#
# Por que importa: na sincronização FULL o nó importa os primeiros blocos com transações (deploy do
# gen01), enviadas quando ainda NÃO havia AccountRules. O permissionamento nativo as aceitava (o
# Ingress responde "permitido" sem Rules). Especificação: conecta e baixa a cadeia inteira.
#
# REGRESSÃO de RBBNet/besu-permissioning-plugin#2 (corrigido na v1.0.0-rc.2 pelo PR #5). Na v1.0.0-rc.1
# o nó conectava pela exceção de bootnode, importava até o bloco anterior à 1ª transação e, ao importar
# o bloco dela, o plugin resolvia AccountRules = 0 no estado do bloco anterior ("Could not resolve
# AccountRules contract address. Rejecting transaction."); o Besu declarava o bloco inválido ("Sender
# ... is not on the Account Allowlist"), desconectava o par por BREACH_OF_PROTOCOL e a sincronização
# parava. Com o PR #5 o plugin consulta o Ingress diretamente, como o nativo; com o PR #11 o bootnode
# (BESU_BOOTNODES) é nó fixo até a 1ª sincronização.

fase "Teste T-09: nó com plugin entrando como observer (bootnode) baixa a cadeia inteira (regressão de #2 — plugin ${PLUGIN_VERSAO})"
ESTADO_ATUAL="E5"
SN="$TRAB/start-network"
SP="$TRAB/scripts-permissionamento"
PORTA_OBS=${PORTA_OBS:-20006}
rbbcli() { em "$SN" executar "rbb-cli $*" ./rbb-cli "$@"; }
LOG_PERM_OBS="$SN/volumes/observador/logs/besu_permissionamento.log"

passo "Localizar na cadeia o primeiro bloco com transações (deploy do gen01)"
PRIMEIRO_TX=""
for b in $(seq $(( ${B_ANTES_GEN01:-0} + 1 )) $(( ${B_ANTES_GEN01:-0} + 60 ))); do   # B_ANTES_GEN01: fase 02
  n=$(rpc "$PORTA_VALIDATOR" eth_getBlockTransactionCountByNumber "[\"$(printf '0x%x' "$b")\"]" | jq -r .result)
  [ "$n" != "0x0" ] && [ -n "$n" ] && [ "$n" != "null" ] && { PRIMEIRO_TX=$b; break; }
done
fato t09.primeiro_bloco_com_transacoes "${PRIMEIRO_TX:-não encontrado}"
[ -n "$PRIMEIRO_TX" ] || abortar "não achei o primeiro bloco com transações"
TX0=$(rpc "$PORTA_VALIDATOR" eth_getBlockByNumber "[\"$(printf '0x%x' "$PRIMEIRO_TX")\",true]" | jq -c '.result.transactions[0] | {hash, from, to}')
fato t09.primeira_transacao "$TX0"
R=$(node "$RAIZ/ferramentas/ingress.js" regras "http://localhost:$PORTA_WRITER" $((PRIMEIRO_TX - 1)))
fato t09.regras_no_bloco_anterior "$R"

passo "Preparar o observador: Besu ${BESU_VERSAO_PLUGIN} + plugin, Bonsai, discovery LIGADO, bootnode = boot"
rbbcli node create observador
K_OBS=$(sed 's/^0x//' "$SN/.env.configs/nodes/observador/key.pub")
K_BOOT=$(sed 's/^0x//' "$SN/.env.configs/nodes/boot/key.pub")
fato no.observador.chave_publica "0x$K_OBS"
rbbcli config set "nodes.observador.ports+=[\"${PORTA_OBS}:8545\"]"
rbbcli config set 'nodes.observador.environment.BESU_DATA_STORAGE_FORMAT="BONSAI"'
rbbcli config set "nodes.observador.environment.BESU_BOOTNODES=\"enode://${K_BOOT}@boot:30303\""
rbbcli config render-templates
cat >> "$SN/docker-compose.override.yml" <<EOF2
  observador:
    image: ${BESU_IMAGEM_PLUGIN}
    command: ${BESU_COMANDO_PLUGIN}
    volumes:
      - ${TRAB}/plugin/besu-plugin-permissioning.jar:/opt/besu/plugins/besu-plugin-permissioning.jar:ro
EOF2
cp "$SN/docker-compose.override.yml" "$EXEC_DIR/docker-compose.override.yml"
em "$SN" executar "configuração efetiva do observador" docker compose config observador
cp "$EXEC_DIR/comandos/$(printf '%03d' "$N_CMD").log" "$EXEC_DIR/compose-observador-efetivo.txt"

passo "Cadastrar o observador no NodeRulesV2 ANTES de subir (tipo Observer)"
em "$SP" executar "addLocalNode observador (Observer)" node node-rules-v2.js addLocalNode "0x${K_OBS:0:64}" "0x${K_OBS:64:64}" Observer observador
em "$SP" executar "consultar se o observador está cadastrado" node node-rules-v2.js isNodeActive "0x${K_OBS:0:64}" "0x${K_OBS:64:64}"
verificar T-09a "observador ativo no NodeRulesV2" "ativo: true" \
  "$(grep -o 'ativo: [a-z]*' "$EXEC_DIR/comandos/$(printf '%03d' "$N_CMD").log" | tail -1)"
estado E6 "E5 + 'observador' (Besu ${BESU_VERSAO_PLUGIN} com plugin, entrando pelo boot como bootnode) cadastrado"

passo "Subir o observador e acompanhar por até 5 min"
em "$SN" executar "subir observador" docker compose up -d observador
esperar_ate "RPC do observador" 180 responde "$PORTA_OBS" || abortar "observador não respondeu"
cheguei_bloco() { local b; b=$(bloco_atual "$PORTA_OBS"); [ -n "$b" ] && [ "$b" -ge "$1" ]; }
esperar_ate "observador importar o bloco da 1ª transação ($PRIMEIRO_TX)" 180 cheguei_bloco "$PRIMEIRO_TX" || true
esperar_ate "observador sincronizar (especificação)" 120 acompanha "$PORTA_VALIDATOR" "$PORTA_OBS" || true
BV=$(bloco_atual "$PORTA_VALIDATOR"); BO=$(bloco_atual "$PORTA_OBS")
fato t09.bloco_validator "$BV"
fato t09.bloco_observador "$BO"

info "log de permissionamento do observador (plugin) — decisões e erros (até 10 linhas):"
grep -v Checking "$LOG_PERM_OBS" 2>/dev/null | grep -E "Rejected|Permitted|Could not resolve|fixed node|reached sync|ERROR|denied|DENIED" \
  | head -10 | cut -c1-240 | sed 's/^/    │ /'
mkdir -p "$EXEC_DIR/nos"; ( cd "$SN" && docker compose logs --timestamps observador > "$EXEC_DIR/nos/observador-console-t09.log" 2>&1 )
CONSOLE_OBS=$(cd "$SN" && docker compose logs observador 2>/dev/null)
info "console do observador — plugin, importação e erros (até 12 linhas):"
grep -i -E "fixed node|reached sync|invalid|not authorized|not permitted|bad block|BadBlock|ERROR" <<<"$CONSOLE_OBS" \
  | tail -12 | cut -c1-240 | sed 's/^/    │ /'

ADMIN=$(minusculo "$(jq -r .from <<<"$TX0")")
verificar T-09b "plugin do observador carregou o boot como nó fixo (BESU_BOOTNODES)" "Loaded 1 fixed node(s)" \
  "$(grep -o 'Loaded [0-9]* fixed node(s)' <<<"$CONSOLE_OBS" | tail -1)"
verificar_que T-09c "observador passou do bloco da 1ª transação da cadeia ($PRIMEIRO_TX, deploy do gen01 sem AccountRules) e acompanha o validator" \
  "a ≤ 1 bloco do validator" "validator $BV, observador ${BO:-?}" acompanha "$PORTA_VALIDATOR" "$PORTA_OBS"
verificar T-09d "plugin do observador aceitou a 1ª transação da cadeia: nenhum bloco inválido nem 'Could not resolve' (regressão de ${ISSUE_PLUGIN_NODERULES_GENESIS:-#2})" \
  "0 'Invalid block'; 0 'Could not resolve'" \
  "$(grep -c 'Invalid block' <<<"$CONSOLE_OBS" || true) 'Invalid block'; $(grep -c 'Could not resolve' "$LOG_PERM_OBS" 2>/dev/null || true) 'Could not resolve'"
verificar T-09e "nenhuma desconexão por quebra de protocolo" "0" "$(grep -c 'BREACH_OF_PROTOCOL' <<<"$CONSOLE_OBS" || true)"
verificar T-09f "o recibo da 1ª transação da cadeia ($(jq -r .hash <<<"$TX0" | cut -c1-12)…, remetente $ADMIN) existe no observador" "status 0x1" \
  "status $(rpc "$PORTA_OBS" eth_getTransactionReceipt "[\"$(jq -r .hash <<<"$TX0")\"]" | jq -r '.result.status // "sem recibo"')"
