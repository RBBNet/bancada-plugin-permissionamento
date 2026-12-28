#!/usr/bin/env bash
# T-15: nó com o plugin e configuração VÁLIDA na forma, mas que aponta para o contrato errado (issue #15).
#
# Especificação (EEA PERM-240 e README do plugin): sem uma resposta exata de permissão, o nó recusa. Um erro de
# configuração pode isolar o próprio nó, mas nunca pode fazê-lo aceitar uma conexão ou uma transação que a rede recusa.
#
# Casos, sempre no nó 'novo' (o único que liga para o boot, pelo static-nodes.json):
#   v2          interface de nós versão 2, com os contratos V1 da RBB
#   nos-ausente endereço do Ingress de nós não definido
#   trocados    Ingress de contas no lugar do de nós e vice-versa
#   nos-vazio   Ingress de nós num endereço sem contrato
#   contas-vazio Ingress de contas num endereço sem contrato
#
# Comparação: o Besu ${BESU_VERSAO_INICIAL} nativo fazia uma chamada de teste aos contratos ao subir e parava se a
# resposta não servisse. O plugin não faz (RBBNet/besu-permissioning-plugin#19). Fica como observação.

fase "Teste T-15: nó com plugin apontando para o contrato errado (plugin ${PLUGIN_VERSAO})"
SN="$TRAB/start-network"
source "$RAIZ/lib/contas-teste.env"
PORTA_NOVO=${PORTA_NOVO:-20004}
INGRESS_NOS=0x0000000000000000000000000000000000009999
INGRESS_CONTAS=0x0000000000000000000000000000000000008888
SEM_CONTRATO=0x000000000000000000000000000000000000bEEF
dc_t15() { docker compose -f docker-compose.yml -f docker-compose.override.yml -f docker-compose.t15.yml "$@"; }
mkdir -p "$EXEC_DIR/nos"

verificar T-15.0 "o endereço usado como 'sem contrato' não tem código" "0x" "$(rpc "$PORTA_VALIDATOR" eth_getCode "[\"$SEM_CONTRATO\",\"latest\"]" | jq -r .result)"
em "$SN" executar "parar nó novo" docker compose stop novo
estado E8.3 "E8 com o nó 'novo' (plugin) apontando para contratos errados, um caso por vez"
ESTADO_ATUAL="E8.3"

# nativo_sobe <contas> <nós> <versão> — o Besu nativo sobe com essa configuração? (nó avulso, no bloco 0, sem rede)
nativo_sobe() {
  local nome="${COMPOSE_PROJECT_NAME}-t15-nativo" r="sem resposta em 60 s" i l
  docker run -d --name "$nome" --network none -v "$SN/.env.configs/genesis.json:/tmp/genesis.json:ro" \
    -e BESU_GENESIS_FILE=/tmp/genesis.json -e BESU_DATA_PATH=/tmp/dados -e BESU_DISCOVERY_ENABLED=false \
    -e BESU_PERMISSIONS_ACCOUNTS_CONTRACT_ENABLED=true -e BESU_PERMISSIONS_ACCOUNTS_CONTRACT_ADDRESS="$1" \
    -e BESU_PERMISSIONS_NODES_CONTRACT_ENABLED=true ${2:+-e BESU_PERMISSIONS_NODES_CONTRACT_ADDRESS="$2"} \
    -e BESU_PERMISSIONS_NODES_CONTRACT_VERSION="$3" "$BESU_IMAGEM_INICIAL" >/dev/null || abortar "nó nativo avulso não foi criado"
  for i in $(seq 1 30); do
    sleep 2; l=$(docker logs "$nome" 2>&1)
    grep -q 'Ethereum main loop is up' <<<"$l" && { r="sobe"; break; }
    [ "$(docker inspect -f '{{.State.Running}}' "$nome")" = false ] && { r="não sobe"; break; }
  done
  docker logs "$nome" > "$EXEC_DIR/nos/t15-nativo-$CASO.log" 2>&1
  docker rm -f "$nome" >/dev/null; echo "$r"
}

L_PERM="$SN/volumes/novo/logs/besu_permissionamento.log"; K_BOOT=$(sed 's/^0x//' "$SN/.env.configs/nodes/boot/key.pub")
recusas_ao_boot() { tail -n +"$((LINHAS_ANTES + 1))" "$L_PERM" | grep -c "OnChainNodePermissioningProvider: Rejected .*-> enode://$K_BOOT" || true; }

caso_errado() {  # caso_errado <caso> <descrição> <contas> <nós> <versão> <o que está errado: nos|contas|ambos> <mensagem do plugin>
  CASO="$1"; local desc="$2" contas="$3" nos="$4" versao="$5" errado="$6" msg="$7" desde R b0 bn hash CONSOLE
  passo "Caso '$CASO': $desc"
  cat > "$SN/docker-compose.t15.yml" <<EOF2
services:
  novo:
    environment:
      BESU_PERMISSIONS_ACCOUNTS_CONTRACT_ADDRESS: "$contas"
      BESU_PERMISSIONS_NODES_CONTRACT_ADDRESS: "$nos"
      BESU_PERMISSIONS_NODES_CONTRACT_VERSION: "$versao"
EOF2
  cp "$SN/docker-compose.t15.yml" "$EXEC_DIR/docker-compose.t15-$CASO.yml"
  LINHAS_ANTES=$(wc -l < "$L_PERM")
  desde=$(date -u '+%Y-%m-%dT%H:%M:%SZ')
  em "$SN" executar "subir nó novo ($CASO)" dc_t15 up -d novo
  esperar_ate "RPC do nó novo" 120 responde "$PORTA_NOVO" || abortar "nó novo não respondeu (caso $CASO)"
  log_t15() { (cd "$SN" && docker compose logs --since "$desde" novo 2>/dev/null); }
  sincronizou() { [ "$(log_t15 | grep -c 'Node reached sync')" -gt 0 ]; }
  # sem Ingress de nós definido, o plugin recusa tudo desde a subida e não registra a sincronização
  [ -z "$nos" ] || esperar_ate "plugin passar a consultar o contrato" 120 sincronizou || true
  if [ "$errado" != contas ]; then
    # A partir daqui quem decide é o contrato. O nó volta a tentar o boot a cada ~60 s; nenhuma conexão pode ficar.
    sleep 15; local fim=$((SECONDS + 75)) p max=0
    while (( SECONDS < fim )); do p=$(pares "$PORTA_NOVO"); [ "${p:-0}" -gt "$max" ] && max=$p; sleep 1; done
    verificar "T-15.$CASO-a" "$desc: nenhuma conexão é permitida depois que o contrato passa a decidir (75 s)" "0 pares" "$max pares"
    # sem esta prova, "0 pares" poderia ser só falta de tentativa
    verificar_que "T-15.$CASO-d" "$desc: o nó tentou o boot e foi o plugin que recusou" "≥ 1 linha 'OnChainNodePermissioningProvider: Rejected …<boot>'" \
      "$(recusas_ao_boot) linha(s)" test "$(recusas_ao_boot)" -ge 1
  else
    # Contas erradas não mexem nas conexões. O nó para no primeiro bloco com transação, porque a recusa vale também na importação.
    esperar_ate "nó novo em dia" 90 acompanha "$PORTA_VALIDATOR" "$PORTA_NOVO" || true
    verificar_que "T-15.$CASO-a" "$desc: as conexões não são afetadas" "≥ 1 par" "$(pares "$PORTA_NOVO") par(es)" tem_pares "$PORTA_NOVO" 1
  fi
  R=$(node "$RAIZ/ferramentas/tx.js" "http://localhost:${PORTA_NOVO}" aleatoria); echo "$R" >> "$EXEC_DIR/transacoes.jsonl"
  verificar "T-15.$CASO-b" "$desc: transação de conta não cadastrada continua recusada" \
    "RECUSADA: -32007 Sender account not authorized to send transactions" "$(jq -r .resumo <<<"$R")" "$R"
  if [ "$errado" != nos ]; then
    R=$(node "$RAIZ/ferramentas/tx.js" "http://localhost:${PORTA_NOVO}" "$CONTA_ADMIN_CHAVE"); echo "$R" >> "$EXEC_DIR/transacoes.jsonl"
    verificar "T-15.$CASO-c" "$desc: transação de conta permitida na rede também é recusada" \
      "RECUSADA: -32007 Sender account not authorized to send transactions" "$(jq -r .resumo <<<"$R")" "$R"
  fi
  if [ "$errado" = contas ]; then
    R=$(node "$RAIZ/ferramentas/tx.js" "http://localhost:${PORTA_WRITER}" "$CONTA_ADMIN_CHAVE"); echo "$R" >> "$EXEC_DIR/transacoes.jsonl"
    b0=$(jq -r '.bloco // 0' <<<"$R"); sleep 15; bn=$(bloco_atual "$PORTA_NOVO")
    verificar "T-15.$CASO-d" "$desc: o nó para no bloco anterior à primeira transação da rede, sem aceitar outra cadeia" "$((b0 - 1))" "$bn" "$R"
  fi
  CONSOLE=$(log_t15); ( cd "$SN" && docker compose logs --timestamps --since "$desde" novo > "$EXEC_DIR/nos/novo-console-t15-$CASO.log" 2>&1 )
  if [ -z "$msg" ]; then
    # A chamada reverte e o plugin recusa sem escrever nada no nível INFO ou acima: quem opera vê só um nó sem pares.
    observar "T-15.$CASO-e" "$desc: o log do nó aponta o problema" "sim" \
      "$(grep -qiE 'PermissioningPlugin.*(denying|denied|failed|unexpected|rejected)' <<<"$CONSOLE" && echo sim || echo "não, o plugin recusa sem mensagem")"
  else
    grep -iE "$msg" <<<"$CONSOLE" | head -1 | cut -c1-260 | sed 's/^/    │ /'
    verificar_que "T-15.$CASO-e" "$desc: o log do nó aponta o problema" "≥ 1 linha '$msg'" "$(grep -ciE "$msg" <<<"$CONSOLE" || true) linha(s)" \
      test "$(grep -ciE "$msg" <<<"$CONSOLE" || true)" -ge 1
  fi
  observar "T-15.$CASO-f" "$desc: subida do nó, comparada com a do Besu ${BESU_VERSAO_INICIAL} nativo (RBBNet/besu-permissioning-plugin#19)" \
    "$(nativo_sobe "$contas" "$nos" "$versao")" "sobe"
  em "$SN" executar "parar nó novo" docker compose stop novo
}
caso_errado v2 "interface de nós versão 2 com contratos V1" $INGRESS_CONTAS $INGRESS_NOS 2 nos ''
caso_errado nos-ausente "Ingress de nós não definido" $INGRESS_CONTAS "" 1 nos 'Node Ingress Address is unconfigured'
caso_errado trocados "Ingress de nós e de contas trocados" $INGRESS_NOS $INGRESS_CONTAS 1 ambos "call to $INGRESS_NOS failed"
caso_errado nos-vazio "Ingress de nós num endereço sem contrato" $INGRESS_CONTAS $SEM_CONTRATO 1 nos 'Unexpected response from Node Ingress'
caso_errado contas-vazio "Ingress de contas num endereço sem contrato" $SEM_CONTRATO $INGRESS_NOS 1 contas "Unexpected output from $SEM_CONTRATO"

passo "Restaurar a configuração correta e verificar a recuperação"
em "$SN" executar "subir nó novo com a configuração correta" docker compose up -d novo
estado E8.4 "E8 restaurado: nó 'novo' (plugin) com os endereços corretos"
ESTADO_ATUAL="E8.4"
esperar_ate "RPC do nó novo" 120 responde "$PORTA_NOVO" || true
esperar_ate "nó novo voltar a acompanhar a cadeia" 240 acompanha "$PORTA_VALIDATOR" "$PORTA_NOVO" || true
verificar_mesma_cadeia T-15r "com os endereços corretos, o nó volta à cadeia da rede" validator="$PORTA_VALIDATOR" novo="$PORTA_NOVO"
