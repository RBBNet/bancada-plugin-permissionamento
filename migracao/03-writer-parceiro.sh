#!/usr/bin/env bash
# Fase M3: a pergunta central. O plugin v1.0.0-rc.2 só trata como nós fixos os de static-nodes.json,
# BESU_BOOTNODES e BESU_PERMISSIONS_FIXED_NODES; os boots do genesis.json (roteiro 3.3) não entram na conta.
# Com o discovery LIGADO, um writer de parceiro que só conhece os boots pelo genesis.json consegue
# sincronizar do zero? Nada além do genesis.json aponta para os boots nestes nós (M3-0x confere isso).
#
# O caso é o difícil: o writer só é cadastrado no fim da cadeia, então, em quase todo o histórico que ele
# importa, o contrato recusaria a conexão dele com os boots.

fase "Fase M3: writer de parceiro do zero no Besu ${BESU_VERSAO_PLUGIN} + plugin ${PLUGIN_VERSAO}, boots só no genesis.json"
W=writer01

so_genesis() {  # so_genesis <máquina> — nenhuma outra fonte de boots na configuração efetiva
  local c; c=$(cd "$MAQ/$1" && docker compose config 2>/dev/null)
  echo "static-nodes: $([ -e "$MAQ/$1/volumes/$W/static-nodes.json" ] && echo sim || echo não); BESU_BOOTNODES/FIXED_NODES: $(grep -qE 'BESU_BOOTNODES|BESU_PERMISSIONS_FIXED_NODES' <<<"$c" && echo sim || echo não); boots no genesis: $(jq '.config.discovery.bootnodes | length' "$MAQ/$1/.env.configs/genesis.json")"
}

# acompanhar_sync <máquina> <segundos> <arquivo> — amostra pares e bloco a cada 1 s até ficar em dia por 30 s
acompanhar_sync() {
  local m="$1" t0=$SECONDS em_dia_em="" p b; SYNC_S=""
  printf 'segundo\tpares\tbloco\treferencia\n' > "$3"
  while (( SECONDS - t0 < $2 )); do
    p=$(pares "${PORTA[$m]}"); b=$(bloco_atual "${PORTA[$m]}")
    printf '%s\t%s\t%s\t%s\n' "$((SECONDS - t0))" "$p" "$b" "$(bloco_atual "${PORTA[$REF]}")" >> "$3"
    if [ -z "$em_dia_em" ] && em_dia "$m"; then em_dia_em=$SECONDS; SYNC_S=$((SECONDS - t0)); fi
    [ -n "$em_dia_em" ] && (( SECONDS - em_dia_em >= 30 )) && break
    sleep 1
  done
}

# medir <id> <máquina> <rótulo> — sobe a máquina já preparada, acompanha e registra
medir_do_zero() {
  local id="$1" m="$2" rotulo="$3" L
  subir "$m"
  acompanhar_sync "$m" 300 "$EXEC_DIR/$id-amostras.tsv"
  L=$(log_no "$m"); log_no "$m" > "$EXEC_DIR/$id-console.log"
  fato "$id.sincronizou_em_s" "${SYNC_S:-não sincronizou em 300 s}"
  fato "$id.pares" "$(nomes_pares "$m")"
  fato "$id.nos_fixos_do_plugin" "$(grep -o 'Loaded [0-9]* fixed node(s)' <<<"$L" | tail -1)"
  fato "$id.recusas_do_contrato_no_log" "$(grep -c 'P2P connection DENIED' <<<"$L" || true)"
  fato "$id.desconexoes_por_permissao" "$(grep -c 'not permitted to maintain ongoing connection' <<<"$L" || true)"
  fato "$id.amostras_sem_par_depois_do_primeiro" "$(awk -F'\t' 'NR>1 { if ($2>0) v=1; else if (v) n++ } END { print n+0 }' "$EXEC_DIR/$id-amostras.tsv")"
  fato "$id.liberacoes_por_falta_de_pares" "$(grep -c 'Insufficient Peers: Permitted' "$(arq_log_perm "$m")" || true) (acumulado no log TRACE do nó)"
  verificar "$id-a" "$rotulo: o plugin não conhece nenhum nó fixo (o genesis.json não é lido)" "Loaded 0 fixed node(s)" "$(grep -o 'Loaded [0-9]* fixed node(s)' <<<"$L" | tail -1)"
  verificar_que "$id-b" "$rotulo: sincroniza do zero e acompanha a cadeia" "em dia em até 300 s" \
    "${SYNC_S:-não sincronizou}${SYNC_S:+ s}; bloco $(bloco_atual "${PORTA[$m]}") de $(bloco_atual "${PORTA[$REF]}"); pares: $(nomes_pares "$m")" em_dia "$m"
}

passo "Writer de um parceiro novo (Q), já com o start-network da migração"
preparar_maquina q-writer01 novo "nodes[\"$W\"].environment.BESU_DATA_STORAGE_FORMAT=\"FOREST\""
boots_no_genesis q-writer01 "$(enode_ext a-boot01)" "$(enode_ext b-boot01)"
em "$MAQ/q-writer01" executar "q-writer01: baixar o plugin" ./plugins/baixar-plugin.sh
rbbcli q-writer01 config render-templates
verificar M3-01 "q-writer01 só conhece os boots pelo genesis.json" \
  "static-nodes: não; BESU_BOOTNODES/FIXED_NODES: não; boots no genesis: 2" "$(so_genesis q-writer01)"
B_CAD=$(bloco_atual "${PORTA[$REF]}"); cadastrar q-writer01
estado M3 "M2 + writer do parceiro Q cadastrado no bloco ~$B_CAD"
ESTADO_ATUAL=M3
R=$(node "$RAIZ/ferramentas/ingress.js" caminhos "http://localhost:${PORTA[a-writer01]}" "$((B_CAD - 5))" "0x$(chave_pub q-writer01)" "0x$(chave_pub a-boot01)")
verificar M3-02 "caso difícil: no estado do bloco $((B_CAD - 5)), o contrato recusa q-writer01 → a-boot01" "recusa" "$(jq -r .plugin_no <<<"$R")" "$R"
# O cadastro precisa ficar mais de 5 blocos atrás da cabeça (tolerância da trava de sincronização do plugin).
B_CAD=$(bloco_atual "${PORTA[$REF]}")
esperar_ate "10 blocos depois do cadastro" 180 avancou "$((B_CAD + 10))" || abortar "a rede não avançou 10 blocos depois do cadastro"

passo "Discovery LIGADO: 3 sincronizações do zero"
desvio "p-writer01 fica parado nestas 3 rodadas: na RBB o firewall (roteiro 9) não liga writers de parceiros entre si, e aqui a sincronização precisa vir só dos boots"
descer p-writer01
for i in 1 2 3; do
  [ "$i" -gt 1 ] && { descer q-writer01; apagar_dados q-writer01; }
  medir_do_zero "M3-ligado-$i" q-writer01 "discovery ligado, $iª vez"
done
R=$(tx_permitida q-writer01); verificar M3-03 "transação de conta permitida, pelo writer novo" "MINERADA, status 1" "$(jq -r .resumo <<<"$R")" "$R"
descer q-writer01
verificar_que M3-07 "quem abriu a conexão com os boots durante a importação foi a regra do próprio Besu para nó sem pares além dos bootnodes, que lê o genesis.json" \
  "≥ 1 'Insufficient Peers: Permitted' durante a importação de blocos" "$(grep -c 'importBlock.*Insufficient Peers: Permitted' "$(arq_log_perm q-writer01)") linha(s)" \
  grep -q 'importBlock.*Insufficient Peers: Permitted' "$(arq_log_perm q-writer01)"

passo "Caso adverso: um par que não é boot conecta antes da importação do histórico"
info "com um par assim, a regra do Besu deixa de valer e o contrato decide, no estado antigo, também sobre os boots"
subir p-writer01
esperar_ate "p-writer01 em dia" 180 em_dia p-writer01 || true
# O caso só vale se o par conectar durante a importação do histórico, que dura poucos segundos. A prova é o contrato
# recusar um boot durante a importação: com só os boots conectados, a regra do Besu os libera antes de ele decidir.
# O próprio par também pode ser recusado e cair nesse momento, então os pares do fim não servem de prova.
recusas_na_importacao() { tail -n +"$((LINHAS_ANTES + 1))" "$(arq_log_perm q-writer01)" | grep 'importBlock.*Rejected'; }
recusas_de_boot() { recusas_na_importacao | grep -E "$(chave_pub a-boot01)|$(chave_pub b-boot01)"; }
for tentativa in 1 2 3 4 5; do
  [ "$tentativa" -gt 1 ] && descer q-writer01
  apagar_dados q-writer01
  LINHAS_ANTES=$(wc -l < "$(arq_log_perm q-writer01)")
  rbbcli q-writer01 config render-templates; dc q-writer01 up -d
  PEDIDO=falhou; for i in $(seq 1 300); do
    r=$(rpc "${PORTA[q-writer01]}" admin_addPeer "[\"$(enode_ext p-writer01)\"]" | jq -r '.result // empty' 2>/dev/null)
    [ "$r" = true ] && { PEDIDO="aceito com q-writer01 no bloco $(bloco_atual "${PORTA[q-writer01]}")"; break; }; sleep 0.2
  done
  fato "M3-terceiro.admin_addPeer (tentativa $tentativa)" "$PEDIDO"
  esperar_ate "contrato recusar um boot durante a importação" 15 recusas_de_boot && break
done
medir_do_zero M3-terceiro q-writer01 "par que não é boot já conectado"
fato M3-terceiro.recusas_na_importacao "$(recusas_na_importacao | wc -l), das quais $(recusas_de_boot | wc -l) de boot"
verificar_que M3-terceiro-c "o caso adverso aconteceu: com o par conectado, a regra do Besu deixou de valer e o contrato recusou um boot durante a importação" \
  "≥ 1 recusa de boot durante a importação" "$(recusas_de_boot | wc -l) na tentativa $tentativa" test "$(recusas_de_boot | wc -l)" -ge 1
descer q-writer01

passo "Discovery LIGADO: o writer de parceiro que já estava na rede ressincroniza do zero"
verificar M3-04 "p-writer01 só conhece os boots pelo genesis.json" \
  "static-nodes: não; BESU_BOOTNODES/FIXED_NODES: não; boots no genesis: 2" "$(so_genesis p-writer01)"
descer p-writer01; apagar_dados p-writer01
medir_do_zero M3-ressinc p-writer01 "ressincronização do parceiro P"

passo "Comparação: discovery DESLIGADO, boots só no genesis.json (r-writer01, o mesmo nó da fase M1)"
apagar_dados r-writer01
atualizar_start_network r-writer01
subir r-writer01
observar_no r-writer01 90
verificar M3-05 "plugin, discovery desligado: não encontra par nem sai do bloco 0 em 90 s (igual ao nativo, M1-09)" "0 pares, bloco 0" \
  "$MAX_PARES pares, bloco $(bloco_atual "${PORTA[r-writer01]}")"

passo "Remédio para quem está com o discovery desligado: boots também no static-nodes.json"
descer r-writer01
static_nodes r-writer01 "$(enode_ext a-boot01)" "$(enode_ext b-boot01)"
subir r-writer01
esperar_ate "r-writer01 em dia" 240 em_dia r-writer01 || true
verificar_que M3-06 "discovery desligado + boots no static-nodes.json: sincroniza" "≤ 1 bloco de diferença" \
  "$(bloco_atual "${PORTA[r-writer01]}") de $(bloco_atual "${PORTA[$REF]}")" em_dia r-writer01
descer r-writer01

passo "Discovery DESLIGADO também no writer que os boots já listam no próprio genesis.json (p-writer01, roteiro 10.3)"
info "o writer não procura ninguém; só entra na rede se um boot ligar para ele"
descer p-writer01; apagar_dados p-writer01
rbbcli p-writer01 config set "nodes[\"$W\"].environment.BESU_DISCOVERY_ENABLED=false"
subir p-writer01
observar_no p-writer01 90
# Depende do que os boots ainda têm em memória, por isso é observação e não verificação.
observar M3-08 "boots que falaram há pouco com o writer (com o discovery dele ligado) ainda ligam para ele" "2 de entrada, 0 de saída" "$(pares_por_sentido p-writer01)"
fato M3-08.bloco "$(bloco_atual "${PORTA[p-writer01]}") de $(bloco_atual "${PORTA[$REF]}")"

passo "O mesmo writer, com os boots reiniciados enquanto ele estava fora"
descer p-writer01; apagar_dados p-writer01
for m in a-boot01 b-boot01; do descer "$m"; subir "$m"; esperar_ate "$m em dia" 180 em_dia "$m" || true; done
subir p-writer01
observar_no p-writer01 90
verificar M3-10 "boots reiniciados: listar o writer no genesis.json dos boots não basta; não encontra par nem sai do bloco 0 em 90 s" "0 pares, bloco 0" \
  "$MAX_PARES pares, bloco $(bloco_atual "${PORTA[p-writer01]}")"
rbbcli p-writer01 config set "nodes[\"$W\"].environment.BESU_DISCOVERY_ENABLED=true"
descer p-writer01; subir p-writer01
esperar_ate "p-writer01 em dia" 240 em_dia p-writer01 || true
verificar_que M3-09 "religado o discovery, o mesmo nó sincroniza" "≤ 1 bloco de diferença" "$(bloco_atual "${PORTA[p-writer01]}") de $(bloco_atual "${PORTA[$REF]}")" em_dia p-writer01
