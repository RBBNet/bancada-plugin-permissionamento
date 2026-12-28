#!/usr/bin/env bash
# Fase M5: procura erros e exceções nos logs completos de todas as máquinas, em todas as etapas.
# O que é previsto, e por quê, está em lib/vasculhar-logs.py. O resto conta como falha.

fase "Fase M5: erros e exceções nos logs"
L=(); for m in $criadas; do L+=("$MAQ/$m/volumes/$(no_de "$m")/logs=$m"); done
vasculhar_logs M5-01 migracao "${L[@]}"
