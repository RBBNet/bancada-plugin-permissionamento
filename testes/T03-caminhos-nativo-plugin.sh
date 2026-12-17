#!/usr/bin/env bash
# T-03: compara, em estados históricos da própria cadeia, o que respondem o caminho do
# permissionamento NATIVO do Besu (Ingress.connectionAllowed / transactionAllowed) e o caminho
# que o PLUGIN ${PLUGIN_VERSAO} usa (o mesmo Ingress, consultado diretamente desde a v1.0.0-rc.2,
# aceitando só a resposta exata). Registra também a resposta do caminho da v1.0.0-rc.1
# (Ingress.getContractAddress("rules") + Rules; Rules = 0 → recusa), que causava o defeito #2.
#
# ATENÇÃO: testa a lógica dos contratos via eth_call. NÃO executa um nó com o plugin.
# Consulta o writer, o único nó em Forest, que guarda o estado histórico (os demais usam Bonsai).

fase "Teste T-03: nativo × plugin ${PLUGIN_VERSAO} em blocos anteriores e posteriores às regras (consulta a estados históricos)"
SN="$TRAB/start-network"
V=$(cat "$SN/.env.configs/nodes/validator/key.pub"); B=$(cat "$SN/.env.configs/nodes/boot/key.pub")
fatov() { jq -r --arg k "$1" 'select(.tipo=="fato" and .chave==$k) | .valor' "$EXEC_DIR/fatos.jsonl" | tail -1; }
BN=$(fatov bloco.primeiro_com_regras_nos); BC=$(fatov bloco.primeiro_com_regras_contas)
B_E2=$(bloco_atual "$PORTA_VALIDATOR")
info "NodeIngress com regras a partir do bloco $BN; AccountIngress a partir do bloco $BC"

caso() {  # caso <id> <bloco> <descrição> <esperado: nativo_no/nativo_tx | plugin_no/plugin_tx> <caminho da rc.1, só registrado>
  local R; R=$(node "$RAIZ/ferramentas/ingress.js" caminhos "http://localhost:$PORTA_WRITER" "$2" "$V" "$B")
  echo "$R" >> "$EXEC_DIR/caminhos.jsonl"
  verificar "$1" "bloco $2 — $3 (nativo nó/tx | plugin ${PLUGIN_VERSAO} nó/tx)" "$4" \
    "$(jq -r '"\(.nativo_no)/\(.nativo_tx) | \(.plugin_no)/\(.plugin_tx)"' <<<"$R")" "$R"
  info "caminho da v1.0.0-rc.1 no mesmo bloco (só registro): $(jq -r '"\(.rc1_no)/\(.rc1_tx)"' <<<"$R")"
}
caso T-03a $((BN - 1)) "antes de qualquer regra"           "permite/permite | permite/permite"
if [ "$BC" -gt "$BN" ]; then
  caso T-03b "$BN"     "só NodeRules apontado"             "permite/permite | permite/permite"
fi
caso T-03c "$BC"       "gen01 completo"                    "permite/recusa | permite/recusa"
caso T-03d "$B_E2"     "gen02 (estado E2)"                 "permite/recusa | permite/recusa"
