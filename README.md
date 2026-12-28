# Bancada de testes do plugin de permissionamento da RBB

Testes automatizados, reproduzíveis e verificáveis por terceiros do
[`besu-permissioning-plugin`](https://github.com/RBBNet/besu-permissioning-plugin) numa rede
de teste montada no padrão da Rede Blockchain Brasil (RBB).

## Por que esta bancada existe

O Hyperledger Besu removeu o permissionamento on-chain nativo na versão 25.6.0. O plugin
substitui essa funcionalidade. Antes de adotá-lo, precisamos comprovar, **com evidências que
qualquer pessoa possa conferir**, que ele se comporta como o esperado com os contratos de
permissionamento da RBB (gen02), inclusive durante a atualização gradual dos nós de uma rede
em funcionamento.

## Como a comprovação funciona

1. **Tudo é código.** A rede é montada do zero, os contratos são implantados, os nós são
   atualizados e os testes são executados por scripts deste repositório. Nenhum passo manual.
2. **O resultado esperado está escrito no código**, antes da execução. Cada verificação
   imprime o esperado, o obtido e o veredito.
3. **As execuções oficiais rodam no GitHub Actions**, em máquinas do GitHub. O log de cada
   execução, o resumo e os arquivos de evidência (logs dos nós, hashes de transação, blocos)
   ficam publicados na aba *Actions*, vinculados ao commit exato do código.
4. **Qualquer pessoa pode reproduzir** a execução na própria máquina com o mesmo comando.

## Regra de dados: somente dados sintéticos

Este repositório é público. Por isso:

- **Usamos apenas dados sintéticos e descartáveis:** contas de teste de conhecimento público
  (Hardhat e roteiros da RBB) e chaves de nós geradas a cada execução.
- **É proibido incluir qualquer informação da mainnet ou da testnet da RBB:** enodes, IPs,
  portas, contas, arquivos de gênesis reais e listas de nós ou de participantes.
- **É proibido copiar ou referenciar conteúdo de repositórios privados.**
- **Nenhum segredo real.** Se um dia for necessário algum, ele entra como *secret* do
  GitHub Actions, nunca no código.

O histórico do Git é permanente: apagar um arquivo não o remove do histórico. Na dúvida,
não faça o commit. O repositório tem varredura automática de segredos (gitleaks) a cada push.

## Como executar

**Na sua máquina:** requer Docker (com Compose), Node.js 20+, git, jq, curl e python3.

```bash
./executar.sh                  # executa tudo e derruba a rede ao final
MANTER_REDE=1 ./executar.sh    # mantém a rede de pé para inspeção (RPC nas portas 20001–20003)
```

Para desenvolvimento, `TESTES="T11 T12" ./executar.sh` monta a rede e roda só os testes indicados (o filtro aparece no relatório). As execuções oficiais rodam todos.

Cada execução gera `execucoes/<data-hora>/`, com o relatório `resumo.md` e todas as
evidências. O código de saída é 0 se todas as verificações passarem.

**No GitHub:** aba *Actions* → *Bancada* → *Run workflow* (a bancada só roda quando disparada assim; push não a dispara). A página da execução mostra o log
de cada passo e o resumo; as evidências ficam anexadas como artefato.

## O que é executado hoje

| Etapa | O que faz | Estado resultante |
|---|---|---|
| Fase 00 | Registra o ambiente, baixa `start-network`, `Permissionamento` e `scripts-permissionamento` nos commits fixados em `versoes.env`, constrói o `rbb-cli` e instala as dependências | — |
| Fase 01 | Roteiro 1–3: chaves, gênesis (QBFT, Ingress do gen01 sem Rules), configuração e subida do validator (Besu 25.5.0, Forest) | **E0** |
| Fase 02 | Roteiro 4.1–4.4: deploy do gen01, subida do boot e do writer | **E1** |
| Fase 03 | Roteiro 4.5–4.9: deploy do gen02, cadastro dos nós, reapontamento dos Ingress | **E2** |
| T-01, T-02 | Linha de base do permissionamento **nativo**: conta permitida × conta não cadastrada | — |
| T-03 | Nativo × caminho do plugin em estados históricos (antes e depois das regras). Desde a v1.0.0-rc.2 o plugin consulta o Ingress diretamente, como o nativo, e só aceita a resposta exata; o caminho da v1.0.0-rc.1 (Rules resolvido; Rules = 0 → recusa) fica registrado para comparação. Testa a lógica dos contratos via `eth_call`; **não** executa um nó com o plugin | — |
| T-04 | Permissionamento **nativo** de nós: um nó novo, não cadastrado, tenta conectar ao boot e é recusado (evidência: linha `Rejected enode://…` no log TRACE de permissionamento do boot). É cadastrado no NodeRulesV2 e conecta e sincroniza sozinho (linha `Permitted enode://…`) | **E3** |
| T-05 | Migração do nó "novo" para o **Besu 25.12.0 com o plugin** (jar do release fixado em `versoes.env`, SHA-256 conferido), mantendo chave e banco: plugin registrado com os Ingress da RBB, nós fixos carregados do `static-nodes.json`, trava "Node reached sync", reconexão e sincronização. Rede **mista** (1 nó com plugin, 3 nativos) | **E4** |
| T-06, T-07 | Transações enviadas **pelo nó com plugin**: conta permitida → minerada e importada por todos; conta não cadastrada → recusada com **o mesmo código e mensagem do nativo** (T-02). Métricas com os 6 nomes documentados (regressão de [#3](https://github.com/RBBNet/besu-permissioning-plugin/issues/3)) e contadores coerentes com os testes | — |
| T-08 | **Regressão de [#2](https://github.com/RBBNet/besu-permissioning-plugin/issues/2) e [#8](https://github.com/RBBNet/besu-permissioning-plugin/issues/8).** Nó novo ("entrante") no Besu 25.12.0 com o plugin, sincronizando desde o gênesis por static-node. Sem cadastro, quem recusa é o plugin do destino ("novo"); cadastrado, conecta, baixa a cadeia inteira sem perder o par e registra "Node reached sync" | **E5** |
| T-09 | **Regressão de [#2](https://github.com/RBBNet/besu-permissioning-plugin/issues/2).** Nó com o plugin entrando como **observer** (boot como bootnode). Importa o bloco da 1ª transação da cadeia (deploy do gen01, ainda sem AccountRules) e acompanha a rede, sem bloco inválido nem BREACH_OF_PROTOCOL | **E6** |
| T-10 | **Regressão de [#4](https://github.com/RBBNet/besu-permissioning-plugin/issues/4).** Nó com o plugin e configuração errada (Ingress de contas ausente; Ingress de contas incompleto, `0x8888`; versão da interface de nós `3`): o Besu **não sobe** e o plugin diz qual é o problema. Restaurada a configuração, o nó volta a acompanhar a cadeia e a aceitar transações | E7 → E8 |
| T-13 | **Regressão de [#9](https://github.com/RBBNet/besu-permissioning-plugin/issues/9).** "Ingress falsos" (contratos de poucos bytes que devolvem uma saída fixa) configurados como Ingress de contas do nó "novo". Controle: `true` exato → transação aceita. `false`, valor 2, `0xff…ff`, 1 byte e 64 bytes → transação de conta permitida **recusada** e ERROR "Unexpected output … Denying." (exceto `false`, que é recusa normal) | E8.1 → E8.2 |
| T-15 | **Configuração válida que aponta para o contrato errado** ([issue 15](https://github.com/RBBNet/bancada-plugin-permissionamento/issues/15)). No nó "novo": interface de nós versão 2 com os contratos V1; Ingress de nós não definido; Ingress trocados; Ingress de nós ou de contas num endereço sem contrato. O nó pode ficar isolado ou parar, mas nunca aceita conexão ou transação que a rede recusaria. Ficam como observações a comparação da subida com a do Besu 25.5.0 nativo ([#19](https://github.com/RBBNet/besu-permissioning-plugin/issues/19)) e o caso em que o plugin recusa sem deixar mensagem no log | E8.3 → E8.4 |
| T-11 | **Validadores migrando para o plugin, um a um.** A rede passa a 4 validadores (os novos entram nativos, são cadastrados e votados via `qbft_proposeValidatorVote`) e cada um é migrado para o Besu 25.12.0 + plugin mantendo chave e banco. A cada passo (1/4, 2/4, 3/4, 4/4): a rede segue produzindo blocos, o migrado volta a propor blocos, tx permitida enviada a ele é minerada e tx não cadastrada é recusada | E9 → E9.4 |
| T-12 | **Boot com o plugin barrando nós e rede inteira no plugin.** Boot migrado; um nó novo nativo e não cadastrado é recusado pelo **plugin do boot** (`OnChainNodePermissioningProvider: Rejected enode://…`); após o cadastro é permitido e baixa a cadeia. Writer e candidato migrados: todos os nós no 25.12.0 com plugin; tx permitida minerada e importada por todos, tx não cadastrada recusada | E10 → E12 |
| T-14 | **Regressão de [#8](https://github.com/RBBNet/besu-permissioning-plugin/issues/8), pior caso.** Nó novo com o plugin ("tardio") sincroniza a cadeia inteira da execução tendo como único par o "candidato" do T-12, cadastrado perto do fim (a bancada confere que, no estado anterior a esse cadastro, o contrato recusaria a conexão). Não pode perder o par durante a sincronização. Depois de sincronizado, é desativado no NodeRulesV2 e precisa ser desconectado (o contrato volta a decidir) | E13 → E14 |
| Fase 99 | Compara `hash`, `stateRoot` e estado de todos os nós em execução e procura erros e exceções nos logs completos de todos os nós (ver abaixo) | — |

A ordem de execução segue a tabela (o T-13 e o T-15 rodam antes do T-11 porque usam o nó "novo", que o T-11 para).


As execuções com a v1.0.0-rc.1 (até o commit `f2de944`) tinham T-08, T-09 e T-10 como demonstrações permanentes dos defeitos #2 e #4 e o T-07m como observação dos nomes das métricas (#3). Com a v1.0.0-rc.2, que corrige esses defeitos, eles passaram a esperar o comportamento especificado. A marca 🐞 (`reproduzir_defeito` em `lib/comum.sh`) continua disponível para defeitos futuros.

Toda diferença deliberada em relação ao roteiro oficial é impressa na execução como
"DESVIO DO ROTEIRO" e listada no relatório.

## Erros e exceções nos logs

Os dois cenários terminam com uma varredura dos logs completos de todos os nós, em todas as etapas, inclusive os das subidas anteriores de cada contêiner. Conta todo evento `ERROR` ou `FATAL` e todo `WARN` com exceção. O que é previsto está em `lib/vasculhar-logs.py`, com o nó em que é aceito e o motivo. Qualquer outro evento **falha a execução**. Um exemplo completo de cada tipo fica em `erros-nos-logs.md`, nas evidências.

O defeito [besu-eth/besu#12073](https://github.com/besu-eth/besu/issues/12073), que aparece às vezes em validadores na 26.x, é contado à parte, como observação.

## Cenário de migração (`executar-migracao.sh`)

O cenário acima testa o plugin. Este testa o **procedimento de migração** que cada partícipe vai executar, numa rede mais próxima da real: uma pasta do `start-network` por nó, configurada só pelo `rbb-cli` conforme o [roteiro de adição de nós](https://github.com/RBBNet/rbb/blob/master/roteiro_adicao_nos.md), com redes Docker separadas no papel da Internet e da rede interna de cada organização.

```bash
./executar-migracao.sh                  # tudo, e derruba a rede ao final
MANTER_REDE=1 ./executar-migracao.sh    # mantém a rede de pé
ATE=01 ./executar-migracao.sh           # para depois da fase indicada (desenvolvimento)
```

No GitHub: *Actions* → *Bancada* → *Run workflow*, com o cenário `migracao`.

| Organização | Nós |
|---|---|
| A (associado) | `boot01`, `validator01`, `writer01`, `observer-boot01` |
| B (associado) | `boot01`, `validator01` |
| C e D (associados) | `validator01` |
| P (parceiro) | `writer01`, que só conhece os boots pelo `genesis.json` |
| Q e R (parceiros) | `writer01`, nós de teste da fase M3 |

| Fase | O que faz |
|---|---|
| M1 | Rede atual: Besu 25.5.0 nativo e `start-network` v1.2.0. A rede nasce com **um só validador** no `genesis.json`, com o boot e o writer da mesma organização. Os outros 3 validadores entram um por vez, por votação. O segundo boot, o writer de parceiro e o observer-boot entram depois |
| M2 | Cada máquina atualiza o `start-network` (commit `START_NETWORK_NOVO_COMMIT`, ainda sem release) e migra o seu nó para o Besu 26.12.0 com o plugin, uma por vez. Segue o `roteiro_migracao_besu_plugin.md` do repositório `rbb`: todos os nós mantêm o banco e o formato que tinham. Antes, anota o enode e o bloco e copia o banco; depois, confere que o nó abriu o banco que já tinha, com o mesmo enode. Confere também a escolha da imagem: a do nó (`nodes.<no>.image`), depois `IMAGE_BESU`, depois o padrão do template |
| M3 | Writer de parceiro sincronizando do zero com os boots só no `genesis.json`, que o plugin v1.0.0-rc.2 não lê: discovery ligado, caso adverso com um par que não é boot e, como comparação, discovery desligado, com e sem os boots listando o writer |
| M4 | Volta de um validador, de um writer e do observer-boot para o Besu 25.5.0, volta de outro validador pela cópia do banco, nova migração do writer e dois esquecimentos: `IMAGE_BESU` antiga e jar ausente |
| M5 | Varredura dos logs de todas as máquinas |

Depois de cada migração e de cada volta, e no fim, a bancada compara `hash`, `stateRoot` e estado dos nós na mesma altura.

O commit dos roteiros reproduzidos está em `versoes.env` (`ROTEIROS_COMMIT`).

O procedimento de cada máquina está nas funções `migrar_maquina` (`migracao/02-migrar-rede.sh`) e `voltar_maquina` (`migracao/04-rollback.sh`).

Limites: a cadeia tem algumas centenas de blocos e a sincronização leva segundos. O firewall do roteiro (seção 9) não é reproduzido, só o isolamento entre a rede interna de cada organização e as demais.

## Estado

Em construção. Primeira meta: montar automaticamente a rede básica do
[roteiro de rede de teste da RBB](https://github.com/RBBNet/rbb/blob/master/roteiro_criacao_rede_teste.md)
(validator, boot e writer no Besu 25.5.0, com gen01 → gen02) e verificar a linha de base do
permissionamento nativo.

## Licença

[GPL-3.0](LICENSE), a mesma dos repositórios de permissionamento da RBB.
