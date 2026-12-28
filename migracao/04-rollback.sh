#!/usr/bin/env bash
# Fase M4: volta de nós migrados para o Besu 25.5.0 nativo e o esquecimento mais provável da migração.

fase "Fase M4: rollback para o Besu ${BESU_VERSAO_INICIAL} e IMAGE_BESU esquecida"
ESTADO_ATUAL=M4
estado M4 "M3 com nós voltando para o Besu ${BESU_VERSAO_INICIAL}, um por vez"

# Segue o passo 7 do roteiro_migracao_besu_plugin.md (RBBNet/rbb).
voltar_maquina() {  # voltar_maquina <máquina>
  local m="$1" n f; n=$(no_de "$m"); f=$(formato_no "$m")
  passo "Rollback de $m ($(formato_no "$m"))"
  descer "$m"
  em "$MAQ/$m" executar "$m: desfazer o formato de código da 26.x (ainda com a imagem nova)" docker compose run --rm "$n" storage revert-code-format
  extrair_start_network atual "$m"
  [ "${TIPO[$m]}" = ObserverBoot ] && sed_observer_boot "$m"
  definir_imagem "$m" "$BESU_IMAGEM_INICIAL"
  if [ "$f" = FOREST ]; then
    # Em FOREST, revert-code-format não tem o que desfazer e deixa a versão 26.x registrada no banco; a 25.5.0
    # se recusa a abri-lo sem esta opção. A versão do formato FOREST é a mesma (3) nas duas.
    rbbcli "$m" config render-templates; dc "$m" up -d
    esperar_ate "$m se recusar a abrir o banco" 60 bash -c "cd '$MAQ/$m' && docker compose logs 2>/dev/null | grep -q 'is lower than version'" || true
    verificar "M4-$m-c" "banco FOREST: sem BESU_VERSION_COMPATIBILITY_PROTECTION=false, o Besu ${BESU_VERSAO_INICIAL} se recusa a subir" "recusa" \
      "$(log_tem "$m" 'is lower than version' && echo recusa || echo "não recusou")"
    descer "$m"
    rbbcli "$m" config set "nodes[\"$n\"].environment.BESU_VERSION_COMPATIBILITY_PROTECTION=false"
  fi
  subir "$m"
  esperar_ate "$m em dia" 180 em_dia "$m" || true
  verificar "M4-$m-a" "$m de volta ao Besu ${BESU_VERSAO_INICIAL}" "besu/v${BESU_VERSAO_INICIAL}" "$(versao_no "$m")"
  verificar_que "M4-$m-b" "$m em dia, com o mesmo banco" "≤ 1 bloco de diferença" "$(bloco_atual "${PORTA[$m]}") de $(bloco_atual "${PORTA[$REF]}")" em_dia "$m"
  mesma_cadeia "M4-$m-d" "$m e a rede na mesma cadeia" "$m" "$REF"
}
REF=b-validator01
voltar_maquina d-validator01
b0=$(bloco_atual "${PORTA[$REF]}")
esperar_ate "d-validator01 propor um bloco" 120 propos_depois_de "$(endereco_no d-validator01)" "$b0" || true
verificar_que M4-01 "d-validator01 (nativo de novo) propõe blocos numa rede 26.x" "> $b0" "$(ultimo_proposto "$(endereco_no d-validator01)")" propos_depois_de "$(endereco_no d-validator01)" "$b0"
voltar_maquina a-writer01
R=$(tx_permitida a-writer01); verificar M4-02 "transação de conta permitida, pelo writer que voltou ao nativo" "MINERADA, status 1" "$(jq -r .resumo <<<"$R")" "$R"
R=$(tx_estranha a-writer01); verificar M4-03 "transação de conta não cadastrada, pelo writer que voltou ao nativo" "RECUSADA: -32007 Sender account not authorized to send transactions" "$(jq -r .resumo <<<"$R")" "$R"

voltar_maquina a-observer-boot01

passo "Volta de c-validator01 pela cópia do banco (passo 7, banco danificado)"
B_COPIA=$(cat "$MAQ/backup-migracao/c-validator01/bloco-antes.txt")
descer c-validator01
em "$MAQ/c-validator01" executar "c-validator01: separar o banco com problema" mv volumes/validator01 ../volume-c-validator01-com-problema
em "$MAQ/c-validator01" executar "c-validator01: recolocar a cópia do banco" cp -a ../backup-migracao/c-validator01/volume volumes/validator01
extrair_start_network atual c-validator01
definir_imagem c-validator01 "$BESU_IMAGEM_INICIAL"
subir c-validator01
esperar_ate "c-validator01 em dia" 240 em_dia c-validator01 || true
verificar M4-09 "c-validator01 de volta ao Besu ${BESU_VERSAO_INICIAL}, com a cópia do banco e sem opção de compatibilidade" "besu/v${BESU_VERSAO_INICIAL}" "$(versao_no c-validator01)"
verificar M4-10 "c-validator01 abriu a cópia, sem criar banco novo" "1 existente, 0 novo" \
  "$(log_no c-validator01 | grep -c ' Existing database at /var/lib/besu' || true) existente, $(log_no c-validator01 | grep -c 'No existing database at' || true) novo"
verificar_que M4-11 "c-validator01 sincronizou os blocos posteriores à cópia (bloco $B_COPIA)" "≤ 1 bloco de diferença" "$(bloco_atual "${PORTA[c-validator01]}") de $(bloco_atual "${PORTA[$REF]}")" em_dia c-validator01
mesma_cadeia M4-12 "c-validator01 e a rede na mesma cadeia" c-validator01 "$REF"
b0=$(bloco_atual "${PORTA[$REF]}")
esperar_ate "c-validator01 propor um bloco" 120 propos_depois_de "$(endereco_no c-validator01)" "$b0" || true
verificar_que M4-13 "c-validator01 voltou a propor blocos" "> $b0" "$(ultimo_proposto "$(endereco_no c-validator01)")" propos_depois_de "$(endereco_no c-validator01)" "$b0"

passo "Migrar a-writer01 de novo, depois da volta à ${BESU_VERSAO_INICIAL} (fim do passo 7)"
descer a-writer01
atualizar_start_network a-writer01
rbbcli a-writer01 config set 'nodes["writer01"].environment.BESU_VERSION_COMPATIBILITY_PROTECTION=true'
subir a-writer01
esperar_ate "a-writer01 em dia" 240 em_dia a-writer01 || true
verificar M4-06 "a-writer01 migrado de novo" "besu/v${BESU_VERSAO_PLUGIN}" "$(versao_no a-writer01)"
R=$(tx_permitida a-writer01); verificar M4-07 "transação de conta permitida, pelo writer migrado de novo" "MINERADA, status 1" "$(jq -r .resumo <<<"$R")" "$R"

passo "IMAGE_BESU=${BESU_VERSAO_INICIAL} esquecida no perfil depois de atualizar o start-network"
apagar_dados q-writer01
definir_imagem q-writer01 "$BESU_IMAGEM_INICIAL"
rbbcli q-writer01 config render-templates
dc q-writer01 up -d
sleep 30
verificar M4-05 "IMAGE_BESU antiga com o start-network novo: o nó não sobe (a 25.5.0 não carrega o plugin)" "RPC não responde; NoClassDefFoundError no log" \
  "RPC $(responde "${PORTA[q-writer01]}" && echo responde || echo "não responde"); $(log_tem q-writer01 NoClassDefFoundError && echo "NoClassDefFoundError no log" || echo "sem a mensagem esperada")"
descer q-writer01

passo "Plugin esquecido (pasta plugins/ sem o jar)"
definir_imagem q-writer01
rm -f "$MAQ/q-writer01/plugins/besu-plugin-permissioning.jar"
dc q-writer01 up -d
sleep 30
verificar M4-04 "sem o jar, o nó não sobe (em vez de subir sem permissionamento)" "RPC não responde; 'requested plugins were not found' no log" \
  "RPC $(responde "${PORTA[q-writer01]}" && echo responde || echo "não responde"); $(log_tem q-writer01 'requested plugins were not found' && echo "'requested plugins were not found' no log" || echo "sem a mensagem esperada")"
descer q-writer01

passo "Conferência final"
for m in $REDE; do esperar_ate "$m em dia" 120 em_dia "$m" || true; done
mesma_cadeia M4-08 "rede no fim do cenário, com nós 25.x e 26.x" $REDE
