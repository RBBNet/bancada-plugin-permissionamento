#!/usr/bin/env bash
# Modelo da rede do cenário de migração e funções para operar cada máquina como o partícipe opera a sua:
# uma pasta do start-network por nó ("máquina"), tudo pelo rbb-cli e pelo docker compose.
#
# Redes Docker no lugar das redes reais (faixas sintéticas: 203.0.113.0/24 é a TEST-NET-3 da RFC 5737):
#   externa   203.0.113.0/24  "Internet": endereços externos dos nós
#   org-<x>   10.91.<n>.0/24  rede interna de cada organização; redes diferentes não se enxergam
#
# Máquina = <org>-<nó>: a, b, c, d são partícipes ASSOCIADOS; p, q, r são PARCEIROS.

declare -A IP_EXT IP_INT PORTA TIPO
maquina() { IP_EXT[$1]="$2"; IP_INT[$1]="$3"; PORTA[$1]="$4"; TIPO[$1]="$5"; }   # "-" = sem esse endereço
maquina a-boot01          203.0.113.11 10.91.1.11 21011 Boot
maquina a-validator01     203.0.113.12 10.91.1.12 21012 Validator
maquina a-writer01        -            10.91.1.13 21013 Writer
maquina a-observer-boot01 203.0.113.14 10.91.1.14 21014 ObserverBoot
maquina b-boot01          203.0.113.21 10.91.2.21 21021 Boot
maquina b-validator01     203.0.113.22 10.91.2.22 21022 Validator
maquina c-validator01     203.0.113.32 10.91.3.32 21032 Validator
maquina d-validator01     203.0.113.42 10.91.4.42 21042 Validator
maquina p-writer01        203.0.113.53 -          21053 WriterPartner
maquina q-writer01        203.0.113.63 -          21063 WriterPartner
maquina r-writer01        203.0.113.73 -          21073 WriterPartner

VALIDADORES="a-validator01 b-validator01 c-validator01 d-validator01"
MAQ="$TRAB/maquinas"
p2p() { echo $((PORTA[$1] + 10000)); }          # o template publica no host a porta P2P do nó; aqui, uma por máquina
num_org() { echo $(( $(printf '%d' "'$1") - 96 )); }
criadas=""

no_de()  { echo "${1#*-}"; }                    # a-boot01 → boot01
org_de() { echo "${1%%-*}"; }
chave_pub() { sed 's/^0x//' "$MAQ/$1/.env.configs/nodes/$(no_de "$1")/key.pub"; }
endereco_no() { tr 'A-F' 'a-f' < "$MAQ/$1/.env.configs/nodes/$(no_de "$1")/node.id"; }
enode_ext() { echo "enode://$(chave_pub "$1")@${IP_EXT[$1]}:$(p2p "$1")"; }
enode_int() { echo "enode://$(chave_pub "$1")@${IP_INT[$1]}:$(p2p "$1")"; }
lista_json() { local IFS=$'\n'; printf '%s\n' "$@" | jq -R . | jq -sc 'map(select(. != ""))'; }
rbbcli() { local m="$1"; shift; LINHAS_SAIDA=0 em "$MAQ/$m" executar "$m: rbb-cli $1 $2" ./rbb-cli "$@"; }
dc()     { local m="$1"; shift; em "$MAQ/$m" executar "$m: docker compose $1" docker compose "$@"; }
log_no() { (cd "$MAQ/$1" && docker compose logs --no-log-prefix ${2:+--since "$2"} "$(no_de "$1")" 2>/dev/null); }
# log_tem <máquina> <texto> — lê o log inteiro: com pipefail, "log_no | grep -q" falha quando o grep acha o texto
# cedo e fecha o pipe com o docker compose ainda escrevendo (log grande, nó em laço de reinício)
log_tem() { [ "$(log_no "$1" | grep -c -- "$2")" -gt 0 ]; }
arq_log_perm() { echo "$MAQ/$1/volumes/$(no_de "$1")/logs/besu_permissionamento.log"; }
versao_no() { rpc "${PORTA[$1]}" web3_clientVersion | jq -r .result | cut -d/ -f1-2; }
formato_no() { jq -r '.v2.format // .v1.format // .format // empty' "$MAQ/$1/volumes/$(no_de "$1")/DATABASE_METADATA.json" 2>/dev/null; }

criar_redes() {
  local r
  executar "rede externa" docker network create --subnet 203.0.113.0/24 "${COMPOSE_BASE}-externa"
  for r in a b c d; do
    executar "rede interna da organização $r" docker network create --subnet "10.91.$(num_org $r).0/24" "${COMPOSE_BASE}-org-$r"
  done
}
remover_redes() {
  local r; for r in externa org-a org-b org-c org-d; do docker network rm "${COMPOSE_BASE}-$r" >/dev/null 2>&1; done
  return 0
}

# preparar_maquina <máquina> <versão do start-network: atual|novo> <filtro do config set>...
# Roteiro de adição de nós, 1.2 e 2.5: pasta do start-network, chaves, portas, endereço P2P e ambiente.
preparar_maquina() {
  local m="$1" versao="$2" n addr; shift 2; n=$(no_de "$m")
  mkdir -p "$MAQ/$m"
  extrair_start_network "$versao" "$m"
  rbbcli "$m" node create "$n"
  addr="${IP_EXT[$m]}"; [ "$addr" = "-" ] && addr="${IP_INT[$m]}"
  rbbcli "$m" config set "nodes[\"$n\"].ports+=[\"${PORTA[$m]}:8545\"]" "nodes[\"$n\"].address=\"$addr:$(p2p "$m")\"" "$@"
  {
    echo "services:"; echo "  $n:"; echo "    networks:"
    [ "${IP_EXT[$m]}" != "-" ] && echo "      externa: { ipv4_address: ${IP_EXT[$m]} }"
    [ "${IP_INT[$m]}" != "-" ] && echo "      interna: { ipv4_address: ${IP_INT[$m]} }"
    echo "networks:"
    [ "${IP_EXT[$m]}" != "-" ] && echo "  externa: { external: true, name: ${COMPOSE_BASE}-externa }"
    [ "${IP_INT[$m]}" != "-" ] && echo "  interna: { external: true, name: ${COMPOSE_BASE}-org-$(org_de "$m") }"
  } > "$MAQ/$m/docker-compose.override.yml"
  {
    echo "COMPOSE_PROJECT_NAME=${COMPOSE_BASE}-$m"
    echo "MEMORY_LIMIT_BESU_CONTAINER=${MEMORIA_NO:-1500M}"
  } > "$MAQ/$m/.env"
  [ "$versao" = atual ] && definir_imagem "$m" "$BESU_IMAGEM_INICIAL"
  [ -f "$TRAB/genesis-rede.json" ] && cp "$TRAB/genesis-rede.json" "$MAQ/$m/.env.configs/genesis.json"
  criadas="$criadas $m"
  fato "no.$m.chave_publica" "0x$(chave_pub "$m")"
}

# O roteiro manda exportar IMAGE_BESU (idealmente no perfil do usuário). Aqui ela fica no .env da máquina.
definir_imagem() { sed -i.bak '/^IMAGE_BESU=/d' "$MAQ/$1/.env"; rm -f "$MAQ/$1/.env.bak"; [ -n "${2:-}" ] && echo "IMAGE_BESU=$2" >> "$MAQ/$1/.env"; return 0; }

extrair_start_network() {  # <atual|novo> <máquina> — equivale a "curl …/start-network-<versão>.tar.gz | tar xz"
  local arq="$TRAB/start-network-$1.tar.gz"
  LINHAS_SAIDA=0 executar "$2: extrair o start-network ($1)" tar xzf "$arq" --strip-components=1 -C "$MAQ/$2"
  python3 "$RAIZ/lib/ajustar-log-xml.py" "$MAQ/$2/.env.configs/log.xml" || abortar "log.xml de $2"
}

# sed_observer_boot <máquina> — passo 5 de instanciar_observer-boot.md, só para o start-network v1.2.0
sed_observer_boot() {
  em "$MAQ/$1" executar "$1: tirar do template a linha do permissionamento de contas" sed -i '/BESU_PERMISSIONS_ACCOUNTS_CONTRACT_ENABLED/d' docker-compose.yml.hbs
  em "$MAQ/$1" executar "$1: tirar do template a linha do permissionamento de nós" sed -i '/BESU_PERMISSIONS_NODES_CONTRACT_ENABLED/d' docker-compose.yml.hbs
}

static_nodes()   { local m="$1"; shift; lista_json "$@" > "$MAQ/$m/volumes/$(no_de "$m")/static-nodes.json"; }
boots_no_genesis() {  # boots_no_genesis <máquina> <enode>... — roteiro 3.1, 3.3 e 10: config.discovery.bootnodes
  local m="$1" g; shift; g="$MAQ/$m/.env.configs/genesis.json"
  jq --argjson b "$(lista_json "$@")" '.config.discovery.bootnodes = $b' "$g" > "$g.tmp" && cat "$g.tmp" > "$g" && rm "$g.tmp"
}

subir()  { rbbcli "$1" config render-templates; dc "$1" up -d; esperar_ate "RPC de $1" 180 responde "${PORTA[$1]}" || abortar "$1 não respondeu"; }
subir_juntos() { local m; for m in "$@"; do rbbcli "$m" config render-templates; done; for m in "$@"; do dc "$m" up -d; done
  for m in "$@"; do esperar_ate "RPC de $m" 180 responde "${PORTA[$m]}" || abortar "$m não respondeu"; done; }
# descer <máquina> — guarda antes o console: o "down" apaga o contêiner e, com ele, o log
descer() { guardar_console "$1"; dc "$1" down; }
N_CONSOLE=0
guardar_console() {
  N_CONSOLE=$((N_CONSOLE + 1)); mkdir -p "$EXEC_DIR/nos/$1-consoles"
  (cd "$MAQ/$1" && docker compose logs --no-color --timestamps > "$EXEC_DIR/nos/$1-consoles/$(printf '%03d' "$N_CONSOLE")-${ESTADO_ATUAL//[^A-Za-z0-9]/_}.log" 2>&1)
  return 0
}

# apagar_dados <máquina> — apaga só o banco do Besu; preserva static-nodes.json, listas locais e logs
apagar_dados() {
  local v; v="$MAQ/$1/volumes/$(no_de "$1")"
  executar "$1: apagar o banco para ressincronizar do zero" rm -rf "$v/database" "$v/caches" "$v/DATABASE_METADATA.json" "$v/VERSION_METADATA.json" "$v/fastsync" "$v/besu.networks" "$v/besu.ports"
}

cadastrar() {  # cadastrar <máquina> — roteiro 8.2
  local K; K=$(chave_pub "$1")
  em "$TRAB/scripts-permissionamento" executar "addLocalNode $1 (${TIPO[$1]})" node node-rules-v2.js addLocalNode "0x${K:0:64}" "0x${K:64:64}" "${TIPO[$1]}" "$1"
}

# ids_pares <máquina> → nomes das máquinas conectadas, em ordem; chave desconhecida aparece como "?"
nomes_pares() {
  local id m saida=""
  for id in $(rpc "${PORTA[$1]}" admin_peers | jq -r '.result[]?.enode' | grep -oE '[0-9a-f]{128}'); do
    local achou="?"
    for m in $criadas; do [ "$(chave_pub "$m")" = "$id" ] && achou="$m"; done
    saida="$saida$achou "
  done
  tr ' ' '\n' <<<"$saida" | sed '/^$/d' | sort | tr '\n' ' ' | sed 's/ $//'
}
# pares_por_sentido <máquina> → "N de entrada, N de saída" (entrada = foi o outro nó que abriu a conexão)
pares_por_sentido() { rpc "${PORTA[$1]}" admin_peers | jq -r '[.result[]?.network.inbound] | "\(map(select(.)) | length) de entrada, \(map(select(. | not)) | length) de saída"'; }
conectado_a() { local alvo; for alvo in "${@:2}"; do grep -qw -- "$alvo" <<<"$(nomes_pares "$1")" || return 1; done; }

RPC_REFERENCIA() { echo "${PORTA[$REF]}"; }
em_dia() { acompanha "$(RPC_REFERENCIA)" "${PORTA[$1]}"; }
avancou() { local b; b=$(bloco_atual "$(RPC_REFERENCIA)"); [ -n "$b" ] && [ "$b" -ge "$1" ]; }
n_validadores() { rpc "$(RPC_REFERENCIA)" qbft_getValidatorsByBlockNumber "[\"${1:-latest}\"]" | jq -r '.result | length'; }
tem_validadores() { [ "$(n_validadores)" = "$1" ]; }
mesma_cadeia() {  # mesma_cadeia <id> <descrição> <máquina>...
  local id="$1" desc="$2" m L=(); shift 2
  for m in "$@"; do L+=("$m=${PORTA[$m]}"); done
  verificar_mesma_cadeia "$id" "$desc" "${L[@]}"
}
ultimo_proposto() { rpc "$(RPC_REFERENCIA)" qbft_getSignerMetrics | jq -r --arg a "$1" '[.result[] | select(.address==$a) | .lastProposedBlockNumber][0] // "0x0"' | xargs printf '%d\n'; }
propos_depois_de() { [ "$(ultimo_proposto "$1")" -gt "$2" ]; }

tx_permitida() { local R; R=$(node "$RAIZ/ferramentas/tx.js" "http://localhost:${PORTA[$1]}" "$CONTA_ADMIN_CHAVE"); echo "$R" >> "$EXEC_DIR/transacoes.jsonl"; echo "$R"; }
tx_estranha()  { local R; R=$(node "$RAIZ/ferramentas/tx.js" "http://localhost:${PORTA[$1]}" aleatoria); echo "$R" >> "$EXEC_DIR/transacoes.jsonl"; echo "$R"; }

# observar_no <máquina> <segundos> — acompanha pares e bloco; MAX_PARES = maior número de pares visto
observar_no() {
  local fim=$((SECONDS + $2)) p; MAX_PARES=0
  while (( SECONDS < fim )); do p=$(pares "${PORTA[$1]}"); [ -n "$p" ] && [ "$p" -gt "$MAX_PARES" ] && MAX_PARES=$p; sleep 2; done
}
