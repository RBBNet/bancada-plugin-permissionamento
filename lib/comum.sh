#!/usr/bin/env bash
# Funções comuns da bancada: registro de passos, verificações (esperado × obtido), espera com
# limite de tempo, chamadas RPC e gravação de evidências.
#
# Toda verificação grava uma linha em $EXEC_DIR/verificacoes.jsonl e todo fato relevante
# (endereço, bloco, hash, versão) grava uma linha em $EXEC_DIR/fatos.jsonl. O relatório final
# é gerado só a partir desses dois arquivos.

set -o pipefail

NO_GITHUB="${GITHUB_ACTIONS:-false}"
FALHAS=${FALHAS:-0}

agora() { date -u '+%Y-%m-%dT%H:%M:%SZ'; }

# ---------------------------------------------------------------- saída
fase() {
  local titulo="$1"
  [ "$NO_GITHUB" = "true" ] && echo "::endgroup::" 2>/dev/null
  echo
  echo "════════════════════════════════════════════════════════════════════"
  echo "  $titulo"
  echo "════════════════════════════════════════════════════════════════════"
  [ "$NO_GITHUB" = "true" ] && echo "::group::$titulo"
  jq -cn --arg t "$(agora)" --arg f "$titulo" '{tipo:"fase", instante:$t, fase:$f}' >> "$EXEC_DIR/fatos.jsonl"
}

passo() { echo; echo "▶ [$(agora)] $*"; }
info()  { echo "  · $*"; }
desvio() {
  # Diferença deliberada em relação ao roteiro oficial da RBB, sempre justificada.
  echo "  ⚠ DESVIO DO ROTEIRO: $*"
  jq -cn --arg t "$(agora)" --arg d "$*" '{tipo:"desvio", instante:$t, descricao:$d}' >> "$EXEC_DIR/fatos.jsonl"
}
abortar() {
  echo "✘ ABORTADO: $*" >&2
  jq -cn --arg t "$(agora)" --arg d "$*" '{tipo:"aborto", instante:$t, motivo:$d}' >> "$EXEC_DIR/fatos.jsonl"
  exit 2
}

# Executa um comando mostrando-o, com a saída completa em $EXEC_DIR/comandos/NNN.log
# e as últimas linhas na tela. Aborta se falhar.
N_CMD=0
executar() {
  local descricao="$1"; shift
  N_CMD=$((N_CMD + 1))
  local arq; arq=$(printf '%s/comandos/%03d.log' "$EXEC_DIR" "$N_CMD")
  mkdir -p "$EXEC_DIR/comandos"
  { echo "# $descricao"; echo "# dir: $PWD"; echo "\$ $*"; echo "# início: $(agora)"; } > "$arq"
  echo "  \$ $*"
  if "$@" >> "$arq" 2>&1; then
    echo "# fim: $(agora) — saída 0" >> "$arq"
    tail -n "${LINHAS_SAIDA:-3}" "$arq" | grep -v '^# ' | sed 's/^/    │ /'
  else
    local rc=$?
    echo "# fim: $(agora) — saída $rc" >> "$arq"
    tail -n 30 "$arq" | sed 's/^/    │ /'
    abortar "$descricao (saída $rc; ver comandos/$(basename "$arq"))"
  fi
}

# ---------------------------------------------------------------- fatos e verificações
# fato <chave> <valor> — registra um dado da execução (endereço, bloco, versão...)
fato() {
  jq -cn --arg t "$(agora)" --arg k "$1" --arg v "$2" '{tipo:"fato", instante:$t, chave:$k, valor:$v}' >> "$EXEC_DIR/fatos.jsonl"
  info "$1 = $2"
}

# verificar <id> <descrição> <esperado> <obtido> [dados-json]
# Compara textos exatamente. Registra e imprime o veredito; não aborta (conta falhas).
verificar() {
  local id="$1" desc="$2" esperado="$3" obtido="$4" dados="${5:-null}"
  local ok=false
  [ "$esperado" = "$obtido" ] && ok=true
  _registrar_verificacao "$id" "$desc" "$esperado" "$obtido" "$ok" "$dados"
}

# verificar_que <id> <descrição> <esperado-legível> <obtido> <comando de teste...>
# Para condições que não são igualdade exata (ex.: "≥ 2"). O comando decide o veredito.
verificar_que() {
  local id="$1" desc="$2" esperado="$3" obtido="$4"; shift 4
  local ok=false
  "$@" && ok=true
  _registrar_verificacao "$id" "$desc" "$esperado" "$obtido" "$ok" null
}

_registrar_verificacao() {
  local id="$1" desc="$2" esperado="$3" obtido="$4" ok="$5" dados="$6"
  echo "  ┌ [$id] $desc"
  echo "  │ esperado: $esperado"
  echo "  │ obtido:   $obtido"
  # Dados brutos: a saída exata da ferramenta que fez o teste (ex.: remetente, hash, bloco)
  [ "$dados" != "null" ] && echo "  │ dados brutos: $dados"
  if [ -n "${DEFEITO:-}" ]; then
    if [ "$ok" = true ]; then echo "  └ 🐞 DEFEITO REPRODUZIDO ($DEFEITO)"
    else echo "  └ ✘ FALHOU: o defeito NÃO se reproduziu — o comportamento mudou ($DEFEITO)"; FALHAS=$((FALHAS + 1)); fi
  elif [ "${OBSERVACAO:-0}" = 1 ]; then
    echo "  └ 🔎 OBSERVAÇÃO ($([ "$ok" = true ] && echo "confere com a documentação" || echo "NÃO confere com a documentação")) — não conta como falha da execução"
  elif [ "$ok" = true ]; then echo "  └ ✔ OK"; else echo "  └ ✘ FALHOU"; FALHAS=$((FALHAS + 1)); fi
  jq -cn --arg t "$(agora)" --arg id "$id" --arg d "$desc" --arg e "$esperado" --arg o "$obtido" \
    --argjson ok "$ok" --argjson dados "$dados" --arg estado "${ESTADO_ATUAL:-}" --argjson obs "$([ "${OBSERVACAO:-0}" = 1 ] && echo true || echo false)" --arg defeito "${DEFEITO:-}" \
    '{instante:$t, id:$id, descricao:$d, estado:$estado, esperado:$e, obtido:$o, ok:$ok, observacao:$obs, defeito:$defeito, dados:$dados}' \
    >> "$EXEC_DIR/verificacoes.jsonl"
  [ "$NO_GITHUB" = "true" ] && [ "$ok" != true ] && [ "${OBSERVACAO:-0}" != 1 ] && echo "::error title=$id::$desc — esperado: $esperado; obtido: $obtido"
  [ "$NO_GITHUB" = "true" ] && [ "$ok" != true ] && [ "${OBSERVACAO:-0}" = 1 ] && echo "::warning title=$id (observação)::$desc — documentação: $esperado; obtido: $obtido"
  return 0
}

# estado <id> <descrição> — marca a transição da rede para um novo estado (E0, E1, ...)
estado() {
  ESTADO_ATUAL="$1"
  local bloco; bloco=$(bloco_atual "${RPC_REF:-$PORTA_VALIDATOR}")
  echo; echo "  ◆ ESTADO $1 a partir do bloco $bloco: $2"
  jq -cn --arg t "$(agora)" --arg e "$1" --arg d "$2" --argjson b "${bloco:-null}" \
    '{tipo:"estado", instante:$t, estado:$e, descricao:$d, bloco:$b}' >> "$EXEC_DIR/fatos.jsonl"
}

# ---------------------------------------------------------------- rede
rpc() {  # rpc <porta> <método> [params-json]
  curl -s -m 10 -X POST -H 'content-type: application/json' \
    --data "{\"jsonrpc\":\"2.0\",\"method\":\"$2\",\"params\":${3:-[]},\"id\":1}" "localhost:$1"
}
bloco_atual() { local r; r=$(rpc "$1" eth_blockNumber | jq -r '.result // empty' 2>/dev/null); [ -n "$r" ] && echo $((r)); }
pares()       { local r; r=$(rpc "$1" net_peerCount   | jq -r '.result // empty' 2>/dev/null); [ -n "$r" ] && echo $((r)); }

# esperar_ate <descrição> <segundos> <comando...> — repete o comando até dar certo ou estourar o prazo
esperar_ate() {
  local desc="$1" limite="$2"; shift 2
  local inicio=$SECONDS
  while ! "$@" >/dev/null 2>&1; do
    if (( SECONDS - inicio >= limite )); then
      info "prazo de ${limite}s esgotado esperando: $desc"
      return 1
    fi
    sleep 2
  done
  info "ok em $((SECONDS - inicio))s: $desc"
}

# em <diretório> <comando...> — executa no diretório SEM subshell (para que abortar/contadores valham)
em() {
  local d="$1"; shift
  pushd "$d" >/dev/null || abortar "diretório inexistente: $d"
  "$@"
  local rc=$?
  popd >/dev/null
  return $rc
}

# Condições reavaliadas a cada tentativa (para usar com esperar_ate)
tem_pares()   { local n; n=$(pares "$1"); [ -n "$n" ] && [ "$n" -ge "$2" ]; }
responde()    { [ -n "$(bloco_atual "$1")" ]; }
tem_recibo()  { [ -n "$(rpc "$1" eth_getTransactionReceipt "[\"$2\"]" | jq -r '.result.status // empty' 2>/dev/null)" ]; }
# acompanha <porta-ref> <porta>... — cada porta está a no máximo 1 bloco da referência, para trás ou para a frente (e > 0)
acompanha() {
  local ref; ref=$(bloco_atual "$1"); shift
  [ -n "$ref" ] || return 1
  local p b d
  for p in "$@"; do
    b=$(bloco_atual "$p"); [ -n "$b" ] && [ "$b" -gt 0 ] || return 1
    d=$((ref - b)); [ "${d#-}" -le 1 ] || return 1
  done
}
# impressao_cadeia <porta> <altura> — hash e stateRoot do bloco e o nonce da conta de testes lido do estado local do
# nó nessa altura. O nonce exige que o nó tenha o estado de fato, e não só o cabeçalho.
impressao_cadeia() {
  local h; h=$(printf '0x%x' "$2")
  echo "$(rpc "$1" eth_getBlockByNumber "[\"$h\", false]" | jq -r '.result | if . then "\(.hash) \(.stateRoot)" else "sem-bloco" end' 2>/dev/null) $(rpc "$1" eth_getTransactionCount "[\"$CONTA_ADMIN_ENDERECO\", \"$h\"]" | jq -r '.result // "sem-estado"' 2>/dev/null)"
}
# verificar_mesma_cadeia <id> <descrição> <nome=porta>... — mesmo bloco, na mesma altura, em todos os nós.
# A altura é 2 blocos abaixo do nó mais atrasado. Altura igual sozinha não provaria que a cadeia é a mesma.
verificar_mesma_cadeia() {
  local id="$1" desc="$2" par b min="" ref="" i dif="" altura; shift 2
  for par in "$@"; do
    b=$(bloco_atual "${par#*=}"); [ -n "$b" ] || { dif="$dif ${par%%=*} (sem resposta)"; continue; }
    if [ -z "$min" ] || [ "$b" -lt "$min" ]; then min=$b; fi
  done
  altura=$(( ${min:-2} > 2 ? ${min:-2} - 2 : 0 ))
  for par in "$@"; do
    i=$(impressao_cadeia "${par#*=}" "$altura")
    case "$i" in *sem-*|"") dif="$dif ${par%%=*} ($i)"; continue;; esac
    [ -z "$ref" ] && ref="$i"
    [ "$i" = "$ref" ] || dif="$dif ${par%%=*} ($i)"
  done
  [ "$altura" -gt 0 ] || dif="$dif altura-zero"
  verificar "$id" "$desc: hash, stateRoot e estado iguais em $# nós" "iguais" "${dif:-iguais}" \
    "$(jq -cn --argjson n "$altura" --arg i "$ref" '($i | split(" ")) as $p | {bloco:$n, hash:$p[0], stateRoot:$p[1], nonce_conta_teste:$p[2]}')"
}

# vasculhar_logs <id> <cenário> <pasta de logs>=<nó>... — erros e exceções dos logs completos (todas as subidas do nó)
vasculhar_logs() {
  local id="$1" cenario="$2" R n; shift 2
  R=$(python3 "$RAIZ/lib/vasculhar-logs.py" "$cenario" "$EXEC_DIR/erros-nos-logs.md" "$@") || abortar "falha ao vasculhar os logs"
  n=$(jq -r .linhas_lidas <<<"$R"); fato logs.linhas_lidas "$n"
  jq -r '.previstos[] | "    │ previsto, \(.vezes)x em \(.nos): \(.motivo)"' <<<"$R"
  jq -r '.inesperados[] | "    │ INESPERADO, \(.vezes)x em \(.nos): \(.exemplo)"' <<<"$R"
  verificar "$id-a" "erros e exceções sem explicação nos logs de todos os nós, em todas as etapas" "0" "$(jq -r '.inesperados | length' <<<"$R")" \
    "$(jq -c '{linhas_lidas, tipos_previstos: (.previstos | length)}' <<<"$R")"
  verificar "$id-b" "os logs de todos os nós foram lidos" "nenhum vazio" "$(jq -r '.vazios | if length == 0 then "nenhum vazio" else join(" ") end' <<<"$R")"
  observar "$id-c" "defeito conhecido do Besu 26 no consenso (besu-eth/besu#12073) não apareceu" "0" "$(jq -r .besu_12073 <<<"$R")"
}
minusculo() { echo "$1" | tr 'A-F' 'a-f'; }

# observar <id> <descrição> <esperado-segundo-a-documentação> <obtido> [dados-json]
# Registra um comportamento comparado com a documentação do componente, SEM contar como falha
# da execução (usado para achados sobre o plugin, que não são defeitos da bancada).
observar() { OBSERVACAO=1 verificar "$@"; }

# reproduzir_defeito <referência> <id> <descrição> <comportamento-defeituoso-esperado> <obtido> [dados]
# Demonstração permanente de um defeito conhecido de um componente testado (ex.: plugin numa versão
# específica). O "esperado" é o comportamento DEFEITUOSO: ✔ (🐞) enquanto o defeito se reproduz;
# ✘ se deixar de se reproduzir (o comportamento mudou e o teste precisa ser revisto).
reproduzir_defeito() { local ref="$1"; shift; DEFEITO="$ref" verificar "$@"; }
reproduzir_defeito_que() { local ref="$1"; shift; DEFEITO="$ref" verificar_que "$@"; }
