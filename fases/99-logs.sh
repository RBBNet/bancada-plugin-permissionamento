#!/usr/bin/env bash
# Fase 99: compara as cadeias dos nós em execução e procura erros e exceções nos logs completos de todos os nós.
# O que é previsto, e por quê, está em lib/vasculhar-logs.py. O resto conta como falha.

fase "Fase 99: mesma cadeia em todos os nós, erros e exceções nos logs"
SN="$TRAB/start-network"
L=()
for n in $(cd "$SN" && docker compose ps --services --status running); do
  p=$(cd "$SN" && docker compose port "$n" 8545 2>/dev/null | cut -d: -f2); [ -n "$p" ] && L+=("$n=$p")
done
for x in "${L[@]}"; do esperar_ate "${x%%=*} em dia" 120 acompanha "$PORTA_VALIDATOR" "${x#*=}" || true; done
verificar_mesma_cadeia F-01 "nós em execução no fim (${L[*]%%=*})" "${L[@]}"
L=(); for n in $(ls "$SN/volumes"); do [ -d "$SN/volumes/$n/logs" ] && L+=("$SN/volumes/$n/logs=$n"); done
vasculhar_logs F-02 plugin "${L[@]}"
