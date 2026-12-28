"""Procura erros e exceções nos logs completos dos nós (besu_bancada.log e os arquivos já rotacionados).

Uso: python3 vasculhar-logs.py <plugin|migracao> <relatorio.md> <pasta de logs>=<nó>...

Conta todo evento ERROR ou FATAL e todo WARN que traga uma exceção. Cada um precisa casar com uma linha de
PREVISTOS, que diz em que nó ele é aceito e por quê. O que sobra é inesperado. DEBUG fica de fora: ali o Besu
registra exceções normais da conversa entre pares.
Imprime um JSON com o resultado e grava o relatório com um exemplo completo de cada tipo.
"""
import collections, glob, gzip, json, os, re, sys

BESU_12073 = "defeito aberto do Besu, besu-eth/besu#12073: corrida entre a rodada do QBFT e a importação do mesmo bloco"
# (cenário, nó, texto do evento, motivo)
PREVISTOS = [
    ("*", r".*", r"Unable to get total difficulty from blockchain for mined block", BESU_12073),
    ("migracao", r"a-writer01", r"Besu version 25\.5\.0 is lower than version 26\.12\.0",
     "M4: a 25.5.0 se recusa a abrir o banco FOREST já usado pela 26.12.0, antes do ajuste do roteiro (passo 7)"),
    ("migracao", r"q-writer01", r"PermissioningPlugin Unable to get public no-arg constructor[\s\S]*NoClassDefFoundError",
     "M4: IMAGE_BESU=25.5.0 esquecida, a versão antiga não carrega o plugin"),
    ("plugin", r"novo", r"invalid configuration — BESU_PERMISSIONS_(ACCOUNTS_CONTRACT_ADDRESS is mandatory and is not set"
     r"|ACCOUNTS_CONTRACT_ADDRESS=0x8888 is not a full|NODES_CONTRACT_VERSION=3 is invalid)",
     "T-10: configuração errada de propósito, o plugin impede a subida"),
    ("plugin", r"novo", r"Unexpected output from 0x(?!0{30})[0-9a-f]{40}: 0x[0-9a-f]+\. Denying",
     "T-13: Ingress de contas falso, com saída malformada"),
    ("plugin", r"novo", r"call to 0x0{36}9999 failed\. Denying", "T-15 (trocados): Ingress de nós no lugar do de contas"),
    ("plugin", r"novo", r"Unexpected response from Node Ingress: 0x\. Denying", "T-15 (nos-vazio): Ingress de nós num endereço sem contrato"),
    ("plugin", r"novo", r"Unexpected output from 0x0{36}beef: 0x\. Denying", "T-15 (contas-vazio): Ingress de contas num endereço sem contrato"),
    ("plugin", r"novo", r"Chain download failed[\s\S]*InvalidBlockException: Failed to import block: Invalid block",
     "T-15 (contas-vazio): o nó recusa o primeiro bloco com transação"),
]
# Em nós BONSAI, o Besu executa as transações do bloco antes da hora, em paralelo (threads besu-block-cpu-N), e interrompe
# a execução que ficou para trás. A consulta do plugin é interrompida junto e ele registra uma recusa que não vale: um
# resultado inválido dessa execução nunca é usado (docs/block-processing/optimistic-parallel-processing.md do Besu 26.12.0) e
# a transação é avaliada de novo na execução normal do bloco. Só é aceito logo depois da interrupção, na mesma thread.
INTERROMPIDA = "consulta do plugin interrompida junto com a execução paralela do Besu, sem efeito no bloco"
PARALELA = re.compile(r"\[besu-block-cpu-\d+\] PermissioningPlugin - PermissioningPlugin: call to 0x[0-9a-f]{40} failed\. Denying")

EVENTO = re.compile(r"^\d{4}-\d\d-\d\dT[\d:.]+\S* +(FATAL|ERROR|WARN|INFO|DEBUG|TRACE) +(.*)")
THREAD = re.compile(r"\[([^\]]+)\]")
EXCECAO = re.compile(r"\b[\w.$]*(?:Exception|Error)\b(?=:|$|\s*\n)", re.M)


def eventos(pasta):
    """Devolve (nível, texto completo) de cada evento, juntando as linhas da pilha."""
    arquivos = glob.glob(f"{pasta}/bancada/*") + glob.glob(f"{pasta}/besu_bancada.log")
    for arq in sorted(arquivos):
        abrir = gzip.open if arq.endswith(".gz") else open
        nivel, linhas = None, []
        with abrir(arq, "rt", errors="replace") as f:
            for linha in f:
                m = EVENTO.match(linha)
                if m:
                    if nivel:
                        yield nivel, "".join(linhas)
                    nivel, linhas = m.group(1), [linha]
                elif len(linhas) < 200:
                    linhas.append(linha)
        if nivel:
            yield nivel, "".join(linhas)


def tipo(texto):
    """Texto do evento sem o que varia (hora, endereços, números), para agrupar os iguais."""
    primeira, *resto = texto.split("\n")
    t = primeira.split(" - ", 1)[-1]
    excecao = next((l for l in resto if EXCECAO.search(l) and not l.lstrip().startswith("at ")), "")
    return re.sub(r"0x[0-9a-fA-F]+|\b[0-9a-f]{16,}\b|\d+", "#", f"{t} | {excecao}")[:300]


def main():
    cenario, relatorio, *pastas = sys.argv[1:]
    previstos, inesperados = {}, {}
    vazios, total, n_12073 = [], 0, 0
    for item in pastas:
        pasta, no = item.rsplit("=", 1)
        lidos, anterior = 0, {}   # anterior: último evento de cada thread
        for nivel, texto in eventos(pasta):
            lidos += 1
            thread = m.group(1) if (m := THREAD.search(texto)) else ""
            antes, anterior[thread] = anterior.get(thread, ""), texto
            if not (nivel in ("ERROR", "FATAL") or (nivel == "WARN" and EXCECAO.search(texto))):
                continue
            motivo = next((mot for c, n, t, mot in PREVISTOS
                           if c in ("*", cenario) and re.fullmatch(n, no) and re.search(t, texto)), None)
            if PARALELA.search(texto) and "Interrupted while processing the transaction" in antes:
                motivo = INTERROMPIDA
            n_12073 += motivo == BESU_12073
            grupo, chave = (previstos, motivo) if motivo else (inesperados, tipo(texto))
            g = grupo.setdefault(chave, {"vezes": 0, "nos": collections.Counter(), "exemplo": texto, "motivo": motivo})
            g["vezes"] += 1
            g["nos"][no] += 1
        total += lidos
        if not lidos:
            vazios.append(no)
    with open(relatorio, "w") as f:
        for titulo, grupo in (("Inesperados", inesperados), ("Previstos", previstos)):
            f.write(f"# {titulo}\n\n")
            for g in sorted(grupo.values(), key=lambda g: -g["vezes"]):
                f.write(f"## {g['motivo'] or 'Sem explicação'}\n\n{g['vezes']}x: {dict(g['nos'])}\n\n```\n{g['exemplo'].rstrip()}\n```\n\n")

    def resumo(grupo):
        return [{"vezes": g["vezes"], "nos": " ".join(g["nos"]), "motivo": g["motivo"], "exemplo": g["exemplo"].split("\n")[0][:300]}
                for g in grupo.values()]
    print(json.dumps({"linhas_lidas": total, "vazios": vazios, "besu_12073": n_12073,
                      "previstos": resumo(previstos), "inesperados": resumo(inesperados)}, ensure_ascii=False))


if __name__ == "__main__":
    main()
