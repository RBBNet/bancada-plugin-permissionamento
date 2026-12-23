#!/usr/bin/env bash
# Fase M2: cada máquina atualiza o start-network e migra o seu nó com o rbb-cli, uma por vez, com a rede
# produzindo blocos. Os passos de migrar_maquina são o procedimento que o partícipe executaria.

fase "Fase M2: migração para o Besu ${BESU_VERSAO_PLUGIN} + plugin ${PLUGIN_VERSAO}, uma máquina por vez"
ESTADO_ATUAL="M1→M2"

# atualizar_start_network <máquina> [filtro do config set]... — tudo com o nó parado
atualizar_start_network() {
  local m="$1"; shift
  cp "$MAQ/$m/docker-compose.yml.hbs" "$MAQ/$m/docker-compose.yml.hbs.25.5"   # para o rollback; não termina em .hbs, senão o rbb-cli o renderiza
  extrair_start_network novo "$m"
  mkdir -p "$TRAB/plugin"
  LINHAS_SAIDA=1 em "$MAQ/$m" executar "$m: baixar o plugin e conferir o SHA-256" ./plugins/baixar-plugin.sh
  definir_imagem "$m"   # sem IMAGE_BESU, vale a versão do template novo
  [ $# -gt 0 ] && rbbcli "$m" config set "$@"
  return 0
}

# migrar_maquina <máquina> <manter|zerar> [filtro do config set]...
migrar_maquina() {
  local m="$1" dados="$2" antes b0 desde; shift 2
  local id="M2-$m" destino="$m" n; n=$(no_de "$m")
  passo "Migrar $m ($([ "$dados" = zerar ] && echo "ressincronizando do zero" || echo "mantendo o banco"))"
  antes=$(nomes_pares "$m"); b0=$(bloco_atual "${PORTA[$REF]}"); [ "$m" = "$REF" ] && REF=b-validator01
  descer "$m"
  atualizar_start_network "$m" "$@"
  [ "$dados" = zerar ] && apagar_dados "$m"
  desde=$(date -u '+%Y-%m-%dT%H:%M:%SZ')
  subir "$m"
  esperar_ate "$m em dia" 240 em_dia "$m" || true
  # shellcheck disable=SC2086
  esperar_ate "$m com os pares de antes ($antes)" 240 conectado_a "$m" $antes || true
  verificar "$id-a" "versão do Besu em $m" "besu/v${BESU_VERSAO_PLUGIN}" "$(versao_no "$m")"
  verificar_que "$id-b" "$m em dia com a cadeia" "≤ 1 bloco de diferença" "$(bloco_atual "${PORTA[$m]}") de $(bloco_atual "${PORTA[$REF]}")" em_dia "$m"
  # shellcheck disable=SC2086
  verificar_que "$id-c" "$m recuperou os pares que tinha antes" "inclui: $antes" "$(nomes_pares "$m")" conectado_a "$m" $antes
  if [ "${TIPO[$m]}" = ObserverBoot ]; then
    verificar "$id-d" "observer-boot sem o plugin (permissionamento on-chain desligado no infra.json)" "0" "$(log_no "$m" | grep -c 'On-Chain Permissioning Plugin' || true)"
  else
    verificar "$id-d" "plugin registrado em $m" "1" "$(log_no "$m" | grep -c 'Registering On-Chain Permissioning Plugin' || true)"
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
O=observer-boot01
sed -i.bak '/^    environment: /d' "$MAQ/a-observer-boot01/docker-compose.override.yml"
migrar_maquina a-observer-boot01 manter \
  "nodes[\"$O\"].environment.BESU_PERMISSIONS_ACCOUNTS_CONTRACT_ENABLED=false" \
  "nodes[\"$O\"].environment.BESU_PERMISSIONS_NODES_CONTRACT_ENABLED=false"
R=$(tx_permitida a-observer-boot01)
verificar M2-observer-tx "observer-boot recusa transação até de conta permitida na rede (lista local vazia)" "RECUSADA" "$(jq -r .resultado <<<"$R")" "$R"

migrar_maquina p-writer01 manter
migrar_maquina a-writer01 manter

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
migrar_maquina b-boot01 manter
info "a-boot01 ressincroniza do zero (FOREST → BONSAI) e só conhece os outros boots pelo genesis.json"
migrar_maquina a-boot01 zerar 'nodes["boot01"].environment.BESU_DATA_STORAGE_FORMAT="BONSAI"'
migrar_maquina d-validator01 manter
for m in c-validator01 b-validator01 a-validator01; do
  migrar_maquina "$m" zerar 'nodes["validator01"].environment.BESU_DATA_STORAGE_FORMAT="BONSAI"'
done

passo "Rede inteira migrada"
estado M2 "9 nós no Besu ${BESU_VERSAO_PLUGIN}; plugin em todos, menos no observer-boot"
ESTADO_ATUAL=M2
verificar M2-01 "todos os nós no Besu ${BESU_VERSAO_PLUGIN}" "9" "$(for m in $REDE; do versao_no "$m"; done | grep -cx "besu/v${BESU_VERSAO_PLUGIN}")"
AT=""; for m in $REDE; do em_dia "$m" || { sleep 3; em_dia "$m"; } || AT="$AT $m"; done
verificar M2-02 "todos os nós em dia" "nenhum atrasado" "${AT:-nenhum atrasado}"
verificar M2-03 "formatos: BONSAI em todos, FOREST só nos writers" "a-writer01 p-writer01" \
  "$(for m in $REDE; do [ "$(formato_no "$m")" = FOREST ] && echo "$m"; done | sort | tr '\n' ' ' | sed 's/ $//')"
for m in a-writer01 p-writer01; do
  R=$(tx_permitida $m); verificar "M2-04-$m" "transação de conta permitida, por $m" "MINERADA, status 1" "$(jq -r .resumo <<<"$R")" "$R"
  R=$(tx_estranha $m); verificar "M2-05-$m" "transação de conta não cadastrada, por $m" "RECUSADA: -32007 Sender account not authorized to send transactions" "$(jq -r .resumo <<<"$R")" "$R"
done
B_FIM_M2=$(bloco_atual "${PORTA[$REF]}")
PAUSA=$(node "$RAIZ/ferramentas/intervalos.js" "http://localhost:${PORTA[$REF]}" "$B_INICIO_M2" "$B_FIM_M2")
verificar_que M2-06 "a rede não parou durante a migração (blocos $B_INICIO_M2 a $B_FIM_M2)" "maior intervalo entre blocos ≤ 60 s" "$PAUSA" \
  test "$(jq -r .maior_intervalo_s <<<"$PAUSA")" -le 60
