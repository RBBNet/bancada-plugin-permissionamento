#!/usr/bin/env bash
# Fase M2: cada máquina atualiza o start-network e migra o seu nó com o rbb-cli, uma por vez, com a rede
# produzindo blocos. Os passos de migrar_maquina são o procedimento que o partícipe executaria.

fase "Fase M2: migração para o Besu ${BESU_VERSAO_PLUGIN} + plugin ${PLUGIN_VERSAO}, uma máquina por vez"
ESTADO_ATUAL="M1→M2"

# Segue o roteiro_migracao_besu_plugin.md (RBBNet/rbb). Os números entre parênteses são os passos dele.
desvio "roteiro de migração, passo 3: o start-network novo vem do commit START_NETWORK_NOVO_COMMIT, porque a versão 1.3.0 ainda não foi publicada"

enode_no() { rpc "${PORTA[$1]}" admin_nodeInfo | jq -r '.result.enode | split("?")[0]'; }
# copiar_banco <máquina> — passos 2 (adiantada, com o nó no ar) e 3 (completa, com o nó parado)
copiar_banco() { em "$MAQ/$1" executar "$1: copiar o banco" rsync -a --delete "volumes/$(no_de "$1")/" "../backup-migracao/$1/volume/"; }
# copiar_banco_no_ar <máquina> — o rsync sai com 24 quando um arquivo some durante a cópia; o roteiro diz que é normal
copiar_banco_no_ar() {
  em "$MAQ/$1" executar "$1: adiantar a cópia do banco, com o nó no ar" bash -c "rsync -a --delete 'volumes/$(no_de "$1")/' '../backup-migracao/$1/volume/' || [ \$? = 24 ]"
}
# preparar_migracao <máquina> — passo 2, com o nó no ar: cópia da configuração, estado anterior e pasta do banco
preparar_migracao() {
  local m="$1"
  mkdir -p "$MAQ/backup-migracao/$m"
  em "$MAQ/$m" executar "$m: guardar a configuração atual (passo 2)" cp docker-compose.yml.hbs docker-compose.yml infra.json .env.configs/genesis.json .env.configs/log.xml "../backup-migracao/$m/"
  enode_no "$m" > "$MAQ/backup-migracao/$m/enode-antes.txt"
  bloco_atual "${PORTA[$m]}" > "$MAQ/backup-migracao/$m/bloco-antes.txt"
  em "$MAQ/$m" executar "$m: conferir a pasta do banco (passo 2)" ls -d "volumes/$(no_de "$m")/DATABASE_METADATA.json" "volumes/$(no_de "$m")/database"
  [ "${TIPO[$m]}" = Validator ] && copiar_banco_no_ar "$m"
  return 0
}
# boots_faltando <máquina> — passo 2: chaves dos boots que estão no nodes.json e não no genesis.json do nó
boots_faltando() {
  comm -13 \
    <(jq -r '.config.discovery.bootnodes[]' "$MAQ/$1/.env.configs/genesis.json" | sed 's|^enode://||; s|@.*||' | tr 'A-F' 'a-f' | sort) \
    <(jq -r '.[].nodes[] | select(.nodeType == "boot" and .deploymentStatus == "deployed") | .pubKey | ltrimstr("0x")' "$TRAB/nodes.json" | tr 'A-F' 'a-f' | sort)
}
# impressao_config <máquina> — o que a atualização do start-network não pode mudar
impressao_config() { (cd "$MAQ/$1" && cat infra.json .env.configs/genesis.json .env.configs/nodes/*/key | sha256sum | cut -c1-16); }

# atualizar_start_network <máquina> — passo 3, com o nó parado
atualizar_start_network() {
  local m="$1"
  extrair_start_network novo "$m"
  LINHAS_SAIDA=1 em "$MAQ/$m" executar "$m: baixar o plugin e conferir o SHA-256" ./plugins/baixar-plugin.sh
  LINHAS_SAIDA=1 em "$MAQ/$m" executar "$m: conferir que só há um jar" bash -c '[ "$(ls plugins/*.jar)" = plugins/besu-plugin-permissioning.jar ]'
  definir_imagem "$m"   # sem IMAGE_BESU, vale a versão do template novo
}

# migrar_maquina <máquina>
migrar_maquina() {
  local m="$1" antes b0 desde cfg
  local id="M2-$m"
  passo "Migrar $m (mantendo o banco, $(formato_no "$m"))"
  preparar_migracao "$m"; cfg=$(impressao_config "$m")
  antes=$(nomes_pares "$m"); b0=$(bloco_atual "${PORTA[$REF]}"); [ "$m" = "$REF" ] && REF=b-validator01
  descer "$m"
  copiar_banco "$m"
  atualizar_start_network "$m"
  verificar "$id-g" "atualizar o start-network não muda infra.json, genesis.json nem a chave de $m" "$cfg" "$(impressao_config "$m")"
  desde=$(date -u '+%Y-%m-%dT%H:%M:%SZ')
  subir "$m"
  esperar_ate "$m em dia" 240 em_dia "$m" || true
  # shellcheck disable=SC2086
  esperar_ate "$m com os pares de antes ($antes)" 240 conectado_a "$m" $antes || true
  verificar "$id-i" "$m abriu o banco que já tinha" "1 existente, 0 novo" \
    "$(log_no "$m" | grep -c ' Existing database at /var/lib/besu' || true) existente, $(log_no "$m" | grep -c 'No existing database at' || true) novo"
  verificar "$id-j" "o enode de $m não mudou" "$(cat "$MAQ/backup-migracao/$m/enode-antes.txt")" "$(enode_no "$m")"
  verificar_que "$id-k" "$m não voltou para antes do bloco anotado" "> $(cat "$MAQ/backup-migracao/$m/bloco-antes.txt")" "$(bloco_atual "${PORTA[$m]}")" \
    test "$(bloco_atual "${PORTA[$m]}")" -gt "$(cat "$MAQ/backup-migracao/$m/bloco-antes.txt")"
  verificar "$id-a" "versão do Besu em $m" "besu/v${BESU_VERSAO_PLUGIN}" "$(versao_no "$m")"
  verificar_que "$id-b" "$m em dia com a cadeia" "≤ 1 bloco de diferença" "$(bloco_atual "${PORTA[$m]}") de $(bloco_atual "${PORTA[$REF]}")" em_dia "$m"
  mesma_cadeia "$id-h" "$m e a rede na mesma cadeia" "$m" "$REF"
  # shellcheck disable=SC2086
  verificar_que "$id-c" "$m recuperou os pares que tinha antes" "inclui: $antes" "$(nomes_pares "$m")" conectado_a "$m" $antes
  if [ "${TIPO[$m]}" = ObserverBoot ]; then
    verificar "$id-d" "observer-boot sem o plugin (permissionamento on-chain desligado no infra.json)" "0" "$(log_no "$m" | grep -c 'On-Chain Permissioning Plugin' || true)"
  else
    verificar "$id-d" "plugin registrado e iniciado em $m" "1 registro, 1 início, versão ${PLUGIN_VERSAO#v}" \
      "$(log_no "$m" | grep -c 'Registering On-Chain Permissioning Plugin' || true) registro, $(log_no "$m" | grep -c 'On-Chain Permissioning Plugin started' || true) início, versão $(log_no "$m" | grep -oE 'Besu On-Chain Permissioning Plugin/[^)]+' | cut -d/ -f2 | sort -u)"
  fi
  if [ "${TIPO[$m]}" = Validator ]; then
    b0=$(bloco_atual "${PORTA[$REF]}")
    esperar_ate "$m propor um bloco" 120 propos_depois_de "$(endereco_no "$m")" "$b0" || true
    verificar_que "$id-e" "$m voltou a propor blocos" "> $b0" "$(ultimo_proposto "$(endereco_no "$m")")" propos_depois_de "$(endereco_no "$m")" "$b0"
  fi
  local rlp=0 x; for x in $REDE; do rlp=$((rlp + $(log_no "$x" "$desde" | grep -c RLPException || true))); done
  verificar "$id-f" "nenhum RLPException na rede desde a migração de $m (convivência 25.x × 26.x)" "0" "$rlp"
  fato "m2.$m" "formato $(formato_no "$m"), pares: $(nomes_pares "$m")"
}

# imagem_efetiva <máquina> — a imagem que o Docker Compose usaria com a configuração atual
imagem_efetiva() { (cd "$MAQ/$1" && docker compose config --images 2>/dev/null); }

B_INICIO_M2=$(bloco_atual "${PORTA[$REF]}")

passo "Preparação (roteiro de migração, passo 2): lista de boots e discovery"
jq -n --arg a "0x$(chave_pub a-boot01)" --arg b "0x$(chave_pub b-boot01)" \
  '[$a, $b | {organization: "x", nodes: [{nodeType: "boot", deploymentStatus: "deployed", pubKey: .}]}]' > "$TRAB/nodes.json"
verificar M2-11 "p-writer01: nenhum boot do nodes.json falta no genesis.json" "" "$(boots_faltando p-writer01)"
verificar M2-12 "a-boot01: só aparece a chave do próprio nó" "$(chave_pub a-boot01)" "$(boots_faltando a-boot01)"
verificar M2-13 "p-writer01: discovery não está desligado" "null" "$(jq '.nodes[].environment.BESU_DISCOVERY_ENABLED' "$MAQ/p-writer01/infra.json")"

migrar_maquina a-observer-boot01
R=$(tx_permitida a-observer-boot01)
verificar M2-observer-tx "observer-boot recusa transação até de conta permitida na rede (lista local vazia)" "RECUSADA" "$(jq -r .resultado <<<"$R")" "$R"

migrar_maquina p-writer01
migrar_maquina a-writer01

passo "Escolha da imagem do Besu: nó, depois IMAGE_BESU, depois o padrão do template (a-writer01)"
verificar M2-07 "sem escolha nenhuma, vale o padrão do template" "hyperledger/besu:${BESU_VERSAO_PLUGIN}" "$(imagem_efetiva a-writer01)"
definir_imagem a-writer01 "$BESU_IMAGEM_INICIAL"
verificar M2-08 "IMAGE_BESU prevalece sobre o padrão" "$BESU_IMAGEM_INICIAL" "$(imagem_efetiva a-writer01)"
descer a-writer01
rbbcli a-writer01 config set "nodes[\"writer01\"].image=\"$BESU_IMAGEM_PLUGIN\""
subir a-writer01
verificar M2-09 "a imagem definida no nó com rbb-cli config set prevalece sobre IMAGE_BESU" "$BESU_IMAGEM_PLUGIN" "$(imagem_efetiva a-writer01)"
esperar_ate "a-writer01 em dia" 240 em_dia a-writer01 || true
verificar M2-10 "a-writer01 sobe com a imagem do nó, apesar da IMAGE_BESU antiga" "besu/v${BESU_VERSAO_PLUGIN}" "$(versao_no a-writer01)"
definir_imagem a-writer01
for m in b-boot01 a-boot01 d-validator01 c-validator01 b-validator01 a-validator01; do migrar_maquina "$m"; done

passo "Rede inteira migrada"
estado M2 "9 nós no Besu ${BESU_VERSAO_PLUGIN}; plugin em todos, menos no observer-boot"
ESTADO_ATUAL=M2
verificar M2-01 "todos os nós no Besu ${BESU_VERSAO_PLUGIN}" "9" "$(for m in $REDE; do versao_no "$m"; done | grep -cx "besu/v${BESU_VERSAO_PLUGIN}")"
AT=""; for m in $REDE; do em_dia "$m" || { sleep 3; em_dia "$m"; } || AT="$AT $m"; done
verificar M2-02 "todos os nós em dia" "nenhum atrasado" "${AT:-nenhum atrasado}"
mesma_cadeia M2-14 "rede inteira migrada" $REDE
verificar M2-03 "a migração manteve o formato do banco de cada nó (nós em FOREST)" "a-boot01 a-validator01 a-writer01 b-validator01 c-validator01 p-writer01" \
  "$(for m in $REDE; do [ "$(formato_no "$m")" = FOREST ] && echo "$m"; done | sort | tr '\n' ' ' | sed 's/ $//')"
for m in a-writer01 p-writer01; do
  R=$(tx_permitida $m); verificar "M2-04-$m" "transação de conta permitida, por $m" "MINERADA, status 1" "$(jq -r .resumo <<<"$R")" "$R"
  R=$(tx_estranha $m); verificar "M2-05-$m" "transação de conta não cadastrada, por $m" "RECUSADA: -32007 Sender account not authorized to send transactions" "$(jq -r .resumo <<<"$R")" "$R"
done
B_FIM_M2=$(bloco_atual "${PORTA[$REF]}")
PAUSA=$(node "$RAIZ/ferramentas/intervalos.js" "http://localhost:${PORTA[$REF]}" "$B_INICIO_M2" "$B_FIM_M2")
verificar_que M2-06 "a rede não parou durante a migração (blocos $B_INICIO_M2 a $B_FIM_M2)" "maior intervalo entre blocos ≤ 60 s" "$PAUSA" \
  test "$(jq -r .maior_intervalo_s <<<"$PAUSA")" -le 60
