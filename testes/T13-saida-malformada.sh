#!/usr/bin/env bash
# T-13: o plugin só aceita uma transação quando transactionAllowed devolve EXATAMENTE o bool ABI true
# (32 bytes, valor 1). Qualquer outra saída — false, valor 2, 0xff…ff, 1 byte, 64 bytes — é recusa.
#
# REGRESSÃO de RBBNet/besu-permissioning-plugin#9 (corrigido na v1.0.0-rc.2 pelo PR #12). Na v1.0.0-rc.1,
# qualquer saída não nula permitia a transação. O caso realista é um endereço errado configurado como
# Ingress de contas (outro contrato, ou um fallback que devolve dados).
#
# Como: implantamos "Ingress falsos", contratos de poucos bytes que devolvem uma saída fixa a QUALQUER
# chamada, e apontamos BESU_PERMISSIONS_ACCOUNTS_CONTRACT_ADDRESS do nó 'novo' para cada um. Uma conta
# PERMITIDA na rede (GLOBAL_ADMIN) envia uma transação pelo nó. O controle (true exato) mostra que o
# arranjo funciona: a transação passa. Os casos malformados precisam ser recusados com -32007 e o plugin
# precisa registrar ERROR "Unexpected output … Denying.". O Ingress de NÓS continua o verdadeiro.
# No fim, a configuração correta é restaurada e o nó volta a acompanhar a cadeia.

fase "Teste T-13: saída malformada de transactionAllowed é recusa (regressão de #9 — plugin ${PLUGIN_VERSAO})"
ESTADO_ATUAL="E8"
SN="$TRAB/start-network"
source "$RAIZ/lib/contas-teste.env"
PORTA_NOVO=${PORTA_NOVO:-20004}
dc_t13() { docker compose -f docker-compose.yml -f docker-compose.override.yml -f docker-compose.t13.yml "$@"; }
mkdir -p "$EXEC_DIR/nos"

# Bytecode de execução de cada Ingress falso (devolve sempre a mesma saída, para qualquer chamada):
#   true exato   : PUSH1 1 PUSH1 0 MSTORE PUSH1 32 PUSH1 0 RETURN
#   false exato  : PUSH1 32 PUSH1 0 RETURN                       (memória zerada)
#   valor 2      : PUSH1 2 PUSH1 0 MSTORE PUSH1 32 PUSH1 0 RETURN
#   0xff…ff      : PUSH1 0 NOT PUSH1 0 MSTORE PUSH1 32 PUSH1 0 RETURN
#   1 byte 0x01  : PUSH1 1 PUSH1 0 MSTORE8 PUSH1 1 PUSH1 0 RETURN
#   64 bytes     : true seguido de uma 2ª palavra com valor 1 (dados a mais após um true válido)
CASOS="controle-true|600160005260206000f3|0x0000000000000000000000000000000000000000000000000000000000000001|permite
false|60206000f3|0x0000000000000000000000000000000000000000000000000000000000000000|recusa
valor-2|600260005260206000f3|0x0000000000000000000000000000000000000000000000000000000000000002|recusa
ff-ff|60001960005260206000f3|0xffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff|recusa
1-byte|600160005360016000f3|0x01|recusa
64-bytes|6001600052600160205260406000f3|0x00000000000000000000000000000000000000000000000000000000000000010000000000000000000000000000000000000000000000000000000000000001|recusa"

passo "Implantar os Ingress falsos (pelo writer, conta GLOBAL_ADMIN) e conferir a saída de cada um"
declare -A END
while IFS='|' read -r nome runtime saida _; do
  R=$(node "$RAIZ/ferramentas/implantar.js" "http://localhost:${PORTA_WRITER}" "$CONTA_ADMIN_CHAVE" "$runtime")
  echo "$R" >> "$EXEC_DIR/implantacoes.jsonl"
  END[$nome]=$(jq -r '.endereco // empty' <<<"$R")
  [ -n "${END[$nome]}" ] || abortar "falha ao implantar o Ingress falso '$nome': $R"
  fato "t13.ingress_falso.$nome" "${END[$nome]}"
  OBTIDA=$(rpc "$PORTA_WRITER" eth_call "[{\"to\":\"${END[$nome]}\",\"data\":\"0x936421d5\"},\"latest\"]" | jq -r .result)
  verificar "T-13.0-$nome" "Ingress falso '$nome' devolve a saída planejada a uma chamada de transactionAllowed" "$saida" "$OBTIDA" "$R"
done <<<"$CASOS"

em "$SN" executar "parar nó novo" docker compose stop novo
estado E8.1 "E8 com o nó 'novo' (plugin) apontando o Ingress de CONTAS para contratos falsos, um caso por vez"
ESTADO_ATUAL="E8.1"
while IFS='|' read -r nome runtime saida esperado; do
  passo "Caso '$nome': saída $saida → esperado: $esperado"
  cat > "$SN/docker-compose.t13.yml" <<EOF2
services:
  novo:
    environment:
      BESU_PERMISSIONS_ACCOUNTS_CONTRACT_ADDRESS: "${END[$nome]}"
EOF2
  cp "$SN/docker-compose.t13.yml" "$EXEC_DIR/docker-compose.t13-$nome.yml"
  desde=$(date -u '+%Y-%m-%dT%H:%M:%SZ')
  em "$SN" executar "subir nó novo com o Ingress de contas falso '$nome'" dc_t13 up -d novo
  esperar_ate "RPC do nó novo" 120 responde "$PORTA_NOVO" || abortar "nó novo não respondeu (caso $nome)"
  # o nó precisa conhecer o nonce atual da conta: espera ficar a ≤ 1 bloco do validator (pode não
  # conseguir nos casos de recusa, se houver blocos com transações no meio — o que não muda o teste)
  esperar_ate "nó novo acompanhar a cadeia" 90 acompanha "$PORTA_VALIDATOR" "$PORTA_NOVO" || true
  R=$(node "$RAIZ/ferramentas/tx.js" "http://localhost:${PORTA_NOVO}" "$CONTA_ADMIN_CHAVE")
  echo "$R" >> "$EXEC_DIR/transacoes.jsonl"
  sleep 2
  CONSOLE=$(cd "$SN" && docker compose logs --since "$desde" novo 2>/dev/null)
  ( cd "$SN" && docker compose logs --timestamps --since "$desde" novo > "$EXEC_DIR/nos/novo-console-t13-$nome.log" 2>&1 )
  # o plugin escreve o endereço em minúsculas; comparamos tudo em minúsculas (inclusive "denying")
  ERROS=$(grep -c "unexpected output from $(minusculo "${END[$nome]}" | tr 'A-Z' 'a-z').*denying" <<<"$(tr 'A-Z' 'a-z' <<<"$CONSOLE")" || true)
  info "console do nó novo — decisão do plugin (até 2 linhas):"
  grep -i "Unexpected output" <<<"$CONSOLE" | head -2 | cut -c1-260 | sed 's/^/    │ /'
  if [ "$esperado" = permite ]; then
    verificar "T-13.$nome-a" "Ingress falso que devolve o true exato: transação de conta permitida, pelo nó com plugin, é aceita (controle do arranjo)" \
      "MINERADA, status 1" "$(jq -r .resumo <<<"$R")" "$R"
  else
    verificar "T-13.$nome-a" "Ingress falso que devolve $saida: transação de conta permitida na rede é RECUSADA pelo plugin" \
      "RECUSADA: -32007 Sender account not authorized to send transactions" "$(jq -r .resumo <<<"$R")" "$R"
    if [ "$nome" = false ]; then
      verificar "T-13.$nome-b" "false exato é recusa normal, sem ERROR de saída inesperada" "0" "$ERROS"
    else
      verificar_que "T-13.$nome-b" "plugin registra ERROR de saída inesperada para o Ingress falso '$nome'" \
        "≥ 1 linha 'Unexpected output from <ingress falso>: … Denying.'" "$ERROS linha(s)" test "$ERROS" -ge 1
    fi
  fi
  em "$SN" executar "parar nó novo" docker compose stop novo
done <<<"$CASOS"

passo "Restaurar a configuração correta e verificar a recuperação"
em "$SN" executar "subir nó novo com a configuração correta" docker compose up -d novo
estado E8.2 "E8 restaurado: nó 'novo' (plugin) com o Ingress de contas verdadeiro"
ESTADO_ATUAL="E8.2"
esperar_ate "RPC do nó novo" 120 responde "$PORTA_NOVO" || true
esperar_ate "nó novo voltar a acompanhar a cadeia" 240 acompanha "$PORTA_VALIDATOR" "$PORTA_NOVO" || true
verificar_que T-13r "com o Ingress de contas verdadeiro, o nó volta a acompanhar a cadeia" \
  "diferença ≤ 1 bloco" "validator $(bloco_atual "$PORTA_VALIDATOR"), novo $(bloco_atual "$PORTA_NOVO")" acompanha "$PORTA_VALIDATOR" "$PORTA_NOVO"
