#!/usr/bin/env bash
# T-10: nó com o plugin e configuração ERRADA.
#
# Especificação: diante de configuração obrigatória ausente ou inválida, o nó se recusa a subir, com
# erro claro que lista o problema — e não opera de forma degradada.
#
# REGRESSÃO de RBBNet/besu-permissioning-plugin#4 (corrigido na v1.0.0-rc.2 pelo PR #7). Na v1.0.0-rc.1,
# sem o endereço do Ingress de contas o Besu subia normalmente (só WARN/ERROR no log), recusava transações
# até de conta permitida e declarava inválido um bloco válido com transação, parando de acompanhar a cadeia.
#
# Casos: (1) endereço do Ingress de contas ausente (variável vazia); (2) endereço do Ingress de contas
# inválido (incompleto, "0x8888", que o parser do Besu completaria com zeros à esquerda); (3) versão da
# interface de nós inválida ("3"). Em todos, o nó não pode responder RPC. No fim, a configuração correta
# é restaurada e verificamos que o nó volta a acompanhar a cadeia.

fase "Teste T-10: nó com plugin e configuração errada não sobe (regressão de #4 — plugin ${PLUGIN_VERSAO})"
ESTADO_ATUAL="E6"
SN="$TRAB/start-network"
source "$RAIZ/lib/contas-teste.env"
PORTA_NOVO=${PORTA_NOVO:-20004}
dc_t10() { docker compose -f docker-compose.yml -f docker-compose.override.yml -f docker-compose.t10.yml "$@"; }

passo "Liberar memória: parar o observador do T-09"
em "$SN" executar "parar observador" docker compose stop observador
em "$SN" executar "parar nó novo" docker compose stop novo

caso_config() {  # caso_config <id> <descrição> <variável> <valor> <trecho esperado da mensagem de erro>
  local id="$1" desc="$2" var="$3" val="$4" msg="$5"
  passo "$id: $desc ($var=\"$val\")"
  cat > "$SN/docker-compose.t10.yml" <<EOF2
services:
  novo:
    environment:
      $var: "$val"
EOF2
  cp "$SN/docker-compose.t10.yml" "$EXEC_DIR/docker-compose.t10-$id.yml"
  sed 's/^/    │ /' "$SN/docker-compose.t10.yml"
  local desde; desde=$(date -u '+%Y-%m-%dT%H:%M:%SZ')
  em "$SN" executar "subir nó novo com a configuração errada ($id)" dc_t10 up -d novo
  local sobe=não
  esperar_ate "RPC do nó novo (não deveria responder)" 75 responde "$PORTA_NOVO" && sobe=sim
  local cid; cid=$(cd "$SN" && dc_t10 ps -a -q novo)
  local estado_c reinicios
  estado_c=$(docker inspect -f '{{.State.Status}}' "$cid" 2>/dev/null)
  reinicios=$(docker inspect -f '{{.RestartCount}}' "$cid" 2>/dev/null)
  local CONSOLE; CONSOLE=$(cd "$SN" && docker compose logs --since "$desde" novo 2>/dev/null)
  info "console do nó novo — mensagem do plugin e encerramento (até 4 linhas):"
  grep -E "invalid configuration|Unable to start|PluginLoad|plugin|Exception" <<<"$CONSOLE" | grep -v '^\s*at ' | head -4 | cut -c1-260 | sed 's/^/    │ /'
  ( cd "$SN" && docker compose logs --timestamps --since "$desde" novo > "$EXEC_DIR/nos/novo-console-t10-$id.log" 2>&1 )
  verificar "$id-a" "$desc: o nó NÃO sobe (RPC não responde em 75 s)" "não" "$sobe" \
    "{\"estado_do_conteiner\":\"$estado_c\",\"reinicios\":\"$reinicios\"}"
  verificar_que "$id-b" "$desc: o plugin aborta a subida com mensagem clara" \
    "≥ 1 linha 'On-Chain Permissioning Plugin: invalid configuration — … $msg'" \
    "$(grep -c "invalid configuration — .*$msg" <<<"$CONSOLE" || true) linha(s); contêiner $estado_c, $reinicios reinício(s)" \
    test "$(grep -c "invalid configuration — .*$msg" <<<"$CONSOLE" || true)" -ge 1
  em "$SN" executar "parar nó novo" docker compose stop novo
}
mkdir -p "$EXEC_DIR/nos"
estado E7 "E6 com o nó 'novo' (plugin) parado, testando configurações erradas"
caso_config T-10.1 "Ingress de contas ausente" BESU_PERMISSIONS_ACCOUNTS_CONTRACT_ADDRESS "" \
  "BESU_PERMISSIONS_ACCOUNTS_CONTRACT_ADDRESS is mandatory and is not set"
caso_config T-10.2 "Ingress de contas incompleto" BESU_PERMISSIONS_ACCOUNTS_CONTRACT_ADDRESS "0x8888" \
  "BESU_PERMISSIONS_ACCOUNTS_CONTRACT_ADDRESS=0x8888 is not a full 0x-prefixed address"
caso_config T-10.3 "versão da interface de nós inválida" BESU_PERMISSIONS_NODES_CONTRACT_VERSION "3" \
  "BESU_PERMISSIONS_NODES_CONTRACT_VERSION=3 is invalid (expected 1 or 2)"

passo "Restaurar a configuração correta e verificar a recuperação"
em "$SN" executar "subir nó novo com a configuração correta" docker compose up -d novo
estado E8 "E6 restaurado: nó 'novo' (plugin) de volta à configuração correta"
ESTADO_ATUAL="E8"
esperar_ate "RPC do nó novo" 120 responde "$PORTA_NOVO" || true
t0=$SECONDS
esperar_ate "nó novo voltar a acompanhar a cadeia" 240 acompanha "$PORTA_VALIDATOR" "$PORTA_NOVO" || true
fato t10.segundos_ate_recuperar "$((SECONDS - t0))"
BN=$(bloco_atual "$PORTA_NOVO"); BV=$(bloco_atual "$PORTA_VALIDATOR")
verificar_que T-10g "com a configuração correta, o nó sobe e volta a acompanhar a cadeia" \
  "diferença ≤ 1 bloco" "validator $BV, novo ${BN:-?}" acompanha "$PORTA_VALIDATOR" "$PORTA_NOVO"
R=$(node "$RAIZ/ferramentas/tx.js" "http://localhost:${PORTA_NOVO}" "$CONTA_ADMIN_CHAVE")
echo "$R" >> "$EXEC_DIR/transacoes.jsonl"
verificar T-10h "transação de conta permitida enviada ao nó restaurado" "MINERADA, status 1" "$(jq -r .resumo <<<"$R")" "$R"
