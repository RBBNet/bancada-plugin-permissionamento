#!/usr/bin/env bash
# Fase M1: monta a rede como a RBB opera hoje — Besu 25.5.0, start-network v1.2.0 e uma pasta do
# start-network por nó — seguindo o roteiro de adição de nós (RBBNet/rbb, roteiro_adicao_nos.md).

fase "Fase M1: rede atual, montada pelo roteiro de adição de nós (Besu ${BESU_VERSAO_INICIAL})"
ESTADO_ATUAL="montagem"
source "$RAIZ/lib/contas-teste.env"
SEM_DISCOVERY='nodes["%s"].environment.BESU_DISCOVERY_ENABLED=false'
formato() { printf 'nodes["%s"].environment.BESU_DATA_STORAGE_FORMAT="%s"' "$1" "$2"; }

desvio "as máquinas são pastas no mesmo host, ligadas por redes Docker que fazem o papel da Internet (203.0.113.0/24) e da rede interna de cada organização (10.91.x.0/24). O docker-compose.override.yml de cada máquina só define essas redes; nenhuma configuração do Besu passa por ele"
desvio "formato de armazenamento definido por nó: FOREST nos nós que imitam os mais antigos, BONSAI em a-observer-boot01, b-boot01 e d-validator01, para a migração cobrir os dois pontos de partida"
desvio "todos os nós são cadastrados pela conta da mesma organização; os contratos só conferem se os dois nós estão ativos, sem olhar a organização"
desvio "log.xml: WARN no console e log TRACE do permissionamento, para as evidências"

passo "Pacotes do start-network: v1.2.0 (atual) e o da migração"
git -C "$TRAB/start-network" archive --format=tar.gz --prefix=start-network/ -o "$TRAB/start-network-atual.tar.gz" HEAD
if [ -n "${START_NETWORK_NOVO_DIR:-}" ]; then   # desenvolvimento: árvore local ainda não publicada
  tar czf "$TRAB/start-network-novo.tar.gz" --exclude .git --exclude '*.jar' -C "$(dirname "$START_NETWORK_NOVO_DIR")" "$(basename "$START_NETWORK_NOVO_DIR")"
  fato repositorio.start-network-novo "ÁRVORE LOCAL (execução não reproduzível a partir do commit)"
else
  clonar "$START_NETWORK_REPO" "$START_NETWORK_NOVO_COMMIT" "$TRAB/start-network-novo"
  git -C "$TRAB/start-network-novo" archive --format=tar.gz --prefix=start-network/ -o "$TRAB/start-network-novo.tar.gz" HEAD
fi
criar_redes

passo "Roteiro 1.2 e 2.5: preparar as máquinas dos quatro associados"
V=validator01; B=boot01; W=writer01; O=observer-boot01
for m in $VALIDADORES; do
  F=FOREST; [ "$m" = d-validator01 ] && F=BONSAI   # um validador já em Bonsai, migrado sem ressincronizar
  preparar_maquina "$m" atual "$(printf "$SEM_DISCOVERY" $V)" "$(formato $V $F)"
done
preparar_maquina a-boot01 atual "$(formato $B FOREST)"
desvio "roteiro 2.5.3: o comando que desliga o discovery do writer cita nodes.validator<sequencial>. Aqui: writer de ASSOCIADO com discovery desligado (nome corrigido); writer de PARCEIRO com discovery LIGADO, porque só conhece os boots pelo genesis.json (3.3)"
preparar_maquina a-writer01 atual "$(printf "$SEM_DISCOVERY" $W)" "$(formato $W FOREST)"

passo "Roteiro de criação, 2.1: gênesis com um só validador, o da organização A"
rbbcli a-validator01 genesis create --validators validator01
cp "$MAQ/a-validator01/.env.configs/genesis.json" "$TRAB/genesis-rede.json"
cp "$TRAB/genesis-rede.json" "$EXEC_DIR/genesis.json"
verificar M1-01 "gênesis da rede sem boots na seção discovery (cada nó acrescenta os seus)" "[]" "$(jq -c .config.discovery.bootnodes "$TRAB/genesis-rede.json")"
for m in $criadas; do cp "$TRAB/genesis-rede.json" "$MAQ/$m/.env.configs/genesis.json"; done

passo "Roteiro de criação, 2.2 e 2.3: subir o validador, o boot e o writer da organização A"
static_nodes a-validator01 "$(enode_int a-boot01)"
static_nodes a-writer01 "$(enode_int a-boot01)"
subir_juntos a-validator01 a-boot01 a-writer01
REF=a-validator01
esperar_ate "a rede produzir blocos" 240 avancou 5 || abortar "a rede não produz blocos"
RPC_A="http://localhost:${PORTA[$REF]}"
verificar M1-10 "a rede nasce com um só validador, o da organização A" "[\"$(endereco_no a-validator01)\"]" \
  "$(rpc "${PORTA[$REF]}" qbft_getValidatorsByBlockNumber '["0x0"]' | jq -c .result)"

passo "Permissionamento gen01"
G1="$TRAB/Permissionamento/gen01"
T=0; LISTA=""
for m in $criadas; do
  case "${TIPO[$m]}" in Boot) T=0;; Validator) T=1;; Writer) T=2;; esac
  LISTA="$LISTA${LISTA:+,}enode://$(chave_pub "$m")|$T|0x000000000000|$m|BANCADA"
done
cat > "$G1/.env" <<EOF
NODE_INGRESS_CONTRACT_ADDRESS=0x0000000000000000000000000000000000009999
ACCOUNT_INGRESS_CONTRACT_ADDRESS=0x0000000000000000000000000000000000008888
BESU_NODE_PERM_ACCOUNT=${CONTA_ADMIN_ENDERECO#0x}
BESU_NODE_PERM_KEY=${CONTA_ADMIN_CHAVE#0x}
BESU_NODE_PERM_ENDPOINT=${RPC_A}
CHAIN_ID=648629
INITIAL_ALLOWLISTED_NODES=$LISTA
EOF
fato bloco.antes_gen01 "$(bloco_atual "${PORTA[$REF]}")"
em "$G1" executar "deploy do gen01" npx --yes "yarn@${YARN_VERSAO}" deploy --network besu
SAIDA="$EXEC_DIR/comandos/$(printf '%03d' "$N_CMD").log"
extrai() { grep -o "$1 *= *0x[0-9a-fA-F]\{40\}" "$SAIDA" | head -1 | grep -o '0x[0-9a-fA-F]\{40\}'; }
GEN01_ADMIN=$(extrai "Admin contract deployed with address")
GEN01_ACCOUNT_RULES=$(extrai "Updated AccountIngress contract with Rules address")
[ -n "$GEN01_ADMIN" ] && [ -n "$GEN01_ACCOUNT_RULES" ] || abortar "endereços do gen01 não encontrados"
aponta_para() { [ "$(minusculo "$(node "$RAIZ/ferramentas/ingress.js" regras "$RPC_A" | jq -r ".$1")")" = "$(minusculo "$2")" ]; }
esperar_ate "AccountIngress apontar para o gen01" 60 aponta_para regras_contas "$GEN01_ACCOUNT_RULES" || abortar "gen01 não ficou ativo"

passo "Entrada dos validadores B, C e D, um por vez e por votação (roteiro de adição de nós, 3.2, 10.2 e 13)"
declare -A VIZINHOS; VIZINHOS[a-validator01]="$(enode_int a-boot01)"
atuais="a-validator01"
for m in b-validator01 c-validator01 d-validator01; do
  L=(); for o in $atuais; do L+=("$(enode_ext "$o")"); done
  static_nodes "$m" "${L[@]}"; VIZINHOS[$m]="${L[*]}"
  subir "$m"
  esperar_ate "$m em dia, ligado aos validadores atuais" 180 conectado_a "$m" $atuais || abortar "$m não se ligou a $atuais"
  esperar_ate "$m em dia" 180 em_dia "$m" || abortar "$m não sincronizou"
  for o in $atuais; do
    VIZINHOS[$o]="${VIZINHOS[$o]} $(enode_ext "$m")"
    # shellcheck disable=SC2086
    static_nodes "$o" ${VIZINHOS[$o]}   # 10.2: vale a partir da próxima subida do nó
    info "voto de $o em $m: $(rpc "${PORTA[$o]}" qbft_proposeValidatorVote "[\"$(endereco_no "$m")\",true]" | jq -c '.result // .error')"
  done
  atuais="$atuais $m"; n=$(wc -w <<<"$atuais")
  esperar_ate "$m entrar no conjunto de validadores ($n)" 180 tem_validadores "$n" || abortar "$m não foi aceito como validador"
  fato "m1.validadores.$n" "$atuais, a partir do bloco ~$(bloco_atual "${PORTA[$REF]}")"
done
verificar M1-11 "validadores depois das votações" "$(for m in $VALIDADORES; do endereco_no "$m"; echo; done | sed '/^$/d' | sort | tr '\n' ' ')" \
  "$(rpc "${PORTA[$REF]}" qbft_getValidatorsByBlockNumber '["latest"]' | jq -r '.result[]' | sort | tr '\n' ' ')"
b0=$(bloco_atual "${PORTA[$REF]}"); SEM=""
for m in $VALIDADORES; do esperar_ate "$m propor um bloco" 90 propos_depois_de "$(endereco_no "$m")" "$b0" || SEM="$SEM $m"; done
verificar M1-12 "os 4 validadores propõem blocos" "todos" "${SEM:-todos}"

passo "Permissionamento gen02 e cadastro dos nós"
G2="$TRAB/Permissionamento/gen02"; SP="$TRAB/scripts-permissionamento"
cat > "$G2/.env" <<EOF
CONFIG_PARAMETERS=deploy/parameters-toy.json
ACCOUNT_ADDRESS=${CONTA_ADMIN_ENDERECO#0x}
PRIVATE_KEY=${CONTA_ADMIN_CHAVE#0x}
RPC_URL=${RPC_A}
EOF
jq -n --arg admin "$GEN01_ADMIN" --arg a "$CONTA_ADMIN_ENDERECO" --arg b "$CONTA_HARDHAT0_ENDERECO" --arg c "$CONTA_HARDHAT1_ENDERECO" \
  '{adminAddress:$admin, organizations:[
     {id:0,cnpj:"00000000000001",name:"Org Patrono",orgType:"Patron",canVote:true},
     {id:0,cnpj:"00000000000002",name:"Org Associado",orgType:"Associate",canVote:true},
     {id:0,cnpj:"00000000000003",name:"Org Parceiro",orgType:"Partner",canVote:false}], globalAdmins:[$a,$b,$c]}' > "$G2/deploy/parameters-toy.json"
em "$G2" executar "deploy do gen02" npx hardhat run deploy/deploy-gen02.js --network local_besu
SAIDA="$EXEC_DIR/comandos/$(printf '%03d' "$N_CMD").log"
extrai2() { grep "$1 implantado no endereço" "$SAIDA" | grep -o '0x[0-9a-fA-F]\{40\}' | head -1; }
GEN02_NODE_RULES=$(extrai2 NodeRulesV2Impl); GEN02_ACCOUNT_RULES=$(extrai2 AccountRulesV2Impl)
[ -n "$GEN02_NODE_RULES" ] && [ -n "$GEN02_ACCOUNT_RULES" ] || abortar "endereços do gen02 não encontrados"
cat > "$SP/.env" <<EOF
JSON_RPC_URL=${RPC_A}
ACCOUNT_INGRESS_ADDRESS=0x0000000000000000000000000000000000008888
NODE_INGRESS_ADDRESS=0x0000000000000000000000000000000000009999
ADMIN_ADDRESS=${GEN01_ADMIN}
ORGANIZATION_ADDRESS=$(extrai2 OrganizationImpl)
ACCOUNT_RULES_V2_ADDRESS=${GEN02_ACCOUNT_RULES}
NODE_RULES_V2_ADDRESS=${GEN02_NODE_RULES}
GOVERNANCE_ADDRESS=$(extrai2 Governance)
PRIVATE_KEY=${CONTA_ADMIN_CHAVE}
EOF
for m in $criadas; do cadastrar "$m"; done
em "$SP" executar "reapontar os Ingress para o gen02" node util/repoint-rules.js
esperar_ate "Ingress de nós apontar para o gen02" 60 aponta_para regras_nos "$GEN02_NODE_RULES" || abortar "gen02 não ficou ativo"
fato bloco.gen02_ativo "$(bloco_atual "${PORTA[$REF]}")"

passo "Entrada do segundo boot (organização B): roteiro 2.5.1, 3.1, 8.2 e 10.1"
preparar_maquina b-boot01 atual "$(formato $B BONSAI)"
boots_no_genesis b-boot01 "$(enode_ext a-boot01)"
cadastrar b-boot01
subir b-boot01

passo "Entrada do writer de parceiro P: discovery LIGADO e boots só no genesis.json (roteiro 2.5.3, 3.3, 8.2 e 10.3)"
preparar_maquina p-writer01 atual "$(formato $W FOREST)"
boots_no_genesis p-writer01 "$(enode_ext a-boot01)" "$(enode_ext b-boot01)"
cadastrar p-writer01
subir p-writer01

passo "Roteiro 10.1 e 10.3: os boots acrescentam ao próprio genesis.json o boot novo e o writer de parceiro"
boots_no_genesis a-boot01 "$(enode_ext b-boot01)" "$(enode_ext p-writer01)"
boots_no_genesis b-boot01 "$(enode_ext a-boot01)" "$(enode_ext p-writer01)"
L=(); for o in a-validator01 c-validator01 d-validator01; do L+=("$(enode_ext "$o")"); done
static_nodes b-validator01 "${L[@]}" "$(enode_int b-boot01)"
for m in a-boot01 b-boot01 b-validator01; do descer "$m"; subir "$m"; done

passo "Observer-boot da organização A (roteiro 2.5.4 e 3.4): permissionamento on-chain desligado"
preparar_maquina a-observer-boot01 atual "$(formato $O BONSAI)" \
  "nodes[\"$O\"].environment.BESU_PERMISSIONS_ACCOUNTS_CONTRACT_ENABLED=false" \
  "nodes[\"$O\"].environment.BESU_PERMISSIONS_NODES_CONTRACT_ENABLED=false" \
  "nodes[\"$O\"].environment.BESU_PERMISSIONS_ACCOUNTS_CONFIG_FILE_ENABLED=true" \
  "nodes[\"$O\"].environment.BESU_PERMISSIONS_ACCOUNTS_CONFIG_FILE=\"/var/lib/besu/permissioned-accounts.toml\""
echo 'accounts-allowlist=[]' > "$MAQ/a-observer-boot01/volumes/$O/permissioned-accounts.toml"
static_nodes a-observer-boot01 "$(enode_int a-boot01)"
cadastrar a-observer-boot01
rbbcli a-observer-boot01 config render-templates
ERRO=$(cd "$MAQ/a-observer-boot01" && docker compose config 2>&1 >/dev/null | grep -o 'mapping key "[A-Z_]*" already defined' | head -1)
reproduzir_defeito "start-network v1.2.0: variável do template redefinida no nó sai duplicada no docker-compose.yml" M1-02 \
  "observer-boot montado pelo roteiro 2.5.4: o Docker Compose v2 recusa o docker-compose.yml gerado" \
  'mapping key "BESU_PERMISSIONS_ACCOUNTS_CONTRACT_ENABLED" already defined' "$ERRO"
info "por isso o roteiro do observer-boot (instanciar_observer-boot.md, passo 5) manda apagar as duas linhas do template"
sed_observer_boot a-observer-boot01
subir a-observer-boot01

REDE="$criadas"   # as 9 máquinas da rede; as criadas depois são nós de teste
passo "Conferir a rede atual"
for m in $REDE; do esperar_ate "$m em dia" 180 em_dia "$m" || true; done
esperar_ate "a-boot01 ligado ao outro boot, ao writer de parceiro e aos nós internos" 180 conectado_a a-boot01 b-boot01 p-writer01 a-validator01 a-writer01 a-observer-boot01 || true
esperar_ate "p-writer01 ligado aos dois boots" 180 conectado_a p-writer01 a-boot01 b-boot01 || true
esperar_ate "malha entre os validadores" 120 conectado_a c-validator01 a-validator01 b-validator01 d-validator01 || true
estado M1 "rede atual: 9 nós no Besu ${BESU_VERSAO_INICIAL} nativo, gen02 ativo"
ESTADO_ATUAL=M1
for m in $REDE; do
  fato "m1.$m" "$(versao_no "$m"), $(formato_no "$m"), pares: $(nomes_pares "$m")"
done
verificar M1-03 "todos os nós no Besu ${BESU_VERSAO_INICIAL}" "9" "$(for m in $REDE; do versao_no "$m"; done | grep -cx "besu/v${BESU_VERSAO_INICIAL}")"
AT=""; for m in $REDE; do em_dia "$m" || AT="$AT $m"; done
verificar M1-04 "todos os nós em dia com a cadeia (≤ 1 bloco)" "nenhum atrasado" "${AT:-nenhum atrasado}"
mesma_cadeia M1-13 "rede atual" $REDE
verificar M1-05 "writer de associado só enxerga o boot da própria organização" "a-boot01" "$(nomes_pares a-writer01)"
verificar_que M1-06 "writer de parceiro (nativo, discovery ligado, boots só no genesis.json) sincronizou do zero e está ligado aos dois boots" \
  "inclui a-boot01 e b-boot01; em dia" "pares: $(nomes_pares p-writer01); bloco $(bloco_atual "${PORTA[p-writer01]}") de $(bloco_atual "${PORTA[$REF]}")" \
  bash -c "$(declare -f rpc bloco_atual); [[ '$(nomes_pares p-writer01)' == *a-boot01*b-boot01* ]] && [ $(( $(bloco_atual "${PORTA[$REF]}") - $(bloco_atual "${PORTA[p-writer01]}") )) -le 1 ]"
R=$(tx_permitida p-writer01); verificar M1-07 "transação de conta permitida, pelo writer de parceiro" "MINERADA, status 1" "$(jq -r .resumo <<<"$R")" "$R"
R=$(tx_estranha p-writer01); verificar M1-08 "transação de conta não cadastrada, pelo writer de parceiro" "RECUSADA: -32007 Sender account not authorized to send transactions" "$(jq -r .resumo <<<"$R")" "$R"

passo "Comparação no Besu ${BESU_VERSAO_INICIAL} nativo: writer de parceiro com o discovery DESLIGADO (roteiro 2.5.3 com o nome corrigido)"
preparar_maquina r-writer01 atual "$(formato $W FOREST)" "$(printf "$SEM_DISCOVERY" $W)"
boots_no_genesis r-writer01 "$(enode_ext a-boot01)" "$(enode_ext b-boot01)"
cadastrar r-writer01
subir r-writer01
observar_no r-writer01 60
verificar M1-09 "nativo, discovery desligado, boots só no genesis.json: não encontra par nem sai do bloco 0 em 60 s" "0 pares, bloco 0" "$MAX_PARES pares, bloco $(bloco_atual "${PORTA[r-writer01]}")"
descer r-writer01
