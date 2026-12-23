#!/usr/bin/env bash
# Cenário de migração: monta a rede como a RBB opera hoje (Besu 25.5.0, start-network v1.2.0, uma pasta do
# start-network por nó) e a migra com o rbb-cli e o start-network novo para o Besu 26.12.0 + plugin, um nó
# por vez, com a rede produzindo blocos. Depois testa a entrada e a ressincronização do writer de parceiro.
# O cenário principal (regressão do plugin) continua em executar.sh.
#
# Uso: ./executar-migracao.sh
#   MANTER_REDE=1            mantém a rede de pé ao final (RPC nas portas 210xx de migracao/rede.sh)
#   ATE=01                   para depois da fase indicada (desenvolvimento)
#   START_NETWORK_NOVO_DIR=… usa uma árvore local do start-network novo (desenvolvimento)
#
# Código de saída: 0 = todas as verificações passaram; 1 = alguma falhou; 2 = execução abortada.

set -u
RAIZ="$(cd "$(dirname "$0")" && pwd)"
source "$RAIZ/versoes.env"
source "$RAIZ/lib/comum.sh"

EXEC_ID="$(date -u '+%Y%m%d-%H%M%S')-migracao"
EXEC_DIR="$RAIZ/execucoes/$EXEC_ID"
TRAB="$EXEC_DIR/trabalho"
mkdir -p "$TRAB"
: > "$EXEC_DIR/fatos.jsonl"; : > "$EXEC_DIR/verificacoes.jsonl"

COMPOSE_BASE="migracao-$(tr -dc '0-9' <<<"$EXEC_ID")"
source "$RAIZ/migracao/rede.sh"
PORTA_VALIDATOR=${PORTA[a-validator01]}   # referência usada por estado()

finalizar() {
  local rc=$? m
  if [ "$rc" -ne 2 ] && [ "${CONCLUIDA:-0}" != 1 ]; then
    jq -cn --arg t "$(agora)" --arg d "execução interrompida antes do fim (código de saída $rc)" \
      '{tipo:"aborto", instante:$t, motivo:$d}' >> "$EXEC_DIR/fatos.jsonl"
    rc=2
  fi
  [ "$NO_GITHUB" = "true" ] && echo "::endgroup::"
  echo; echo "── Finalização ────────────────────────────────────────────────────"
  mkdir -p "$EXEC_DIR/nos"
  for m in $criadas; do
    (cd "$MAQ/$m" && docker compose logs --timestamps > "$EXEC_DIR/nos/$m-console.log" 2>&1)
    cp "$(arq_log_perm "$m")" "$EXEC_DIR/nos/$m-permissionamento.log" 2>/dev/null
    mkdir -p "$EXEC_DIR/nos/$m-config"
    cp "$MAQ/$m"/{infra.json,docker-compose.yml,docker-compose.override.yml} "$MAQ/$m/.env.configs/genesis.json" "$EXEC_DIR/nos/$m-config/" 2>/dev/null
  done
  echo "  · logs e configuração dos nós guardados em execucoes/$EXEC_ID/nos/"
  if [ "${MANTER_REDE:-0}" = "1" ]; then
    echo "  · MANTER_REDE=1: rede mantida de pé (pastas em execucoes/$EXEC_ID/trabalho/maquinas)"
  else
    for m in $criadas; do (cd "$MAQ/$m" && docker compose down -v >/dev/null 2>&1); done
    remover_redes
    rm -rf "$TRAB" 2>/dev/null && echo "  · rede derrubada e pasta de trabalho removida (evidências preservadas)"
  fi
  bash "$RAIZ/lib/relatorio.sh" "$EXEC_DIR" > "$EXEC_DIR/resumo.md"
  [ -n "${GITHUB_STEP_SUMMARY:-}" ] && cat "$EXEC_DIR/resumo.md" >> "$GITHUB_STEP_SUMMARY"
  local total ok
  total=$(jq -s '[.[] | select(.observacao != true)] | length' "$EXEC_DIR/verificacoes.jsonl")
  ok=$(jq -s '[.[] | select(.observacao != true and .ok)] | length' "$EXEC_DIR/verificacoes.jsonl")
  local obs; obs=$(jq -s '[.[] | select(.observacao == true)] | length' "$EXEC_DIR/verificacoes.jsonl")
  echo
  echo "════════════════════════════════════════════════════════════════════"
  if [ "$rc" -eq 2 ]; then
    echo "  EXECUÇÃO ABORTADA — $ok de $total verificações passaram antes da interrupção"
  elif [ "$ok" = "$total" ]; then
    echo "  RESULTADO: todas as $total verificações passaram"
  else
    echo "  RESULTADO: $((total - ok)) de $total verificações FALHARAM"; rc=1
  fi
  [ "$obs" -gt 0 ] && echo "  + $obs observação(ões) sobre componentes testados (ver relatório; não contam como falha)"
  echo "  relatório: execucoes/$EXEC_ID/resumo.md"
  echo "════════════════════════════════════════════════════════════════════"
  exit "$rc"
}
trap finalizar EXIT

echo "Bancada do plugin de permissionamento da RBB — cenário de migração, execução $EXEC_ID"
for f in fases/00-preparar.sh migracao/[0-9]*.sh; do
  source "$RAIZ/$f"
  case "$f" in migracao/"${ATE:-nenhuma}"*) fato execucao.filtro_de_testes "até a fase $ATE"; break;; esac
done
CONCLUIDA=1
