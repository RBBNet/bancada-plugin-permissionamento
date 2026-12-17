// Implanta um contrato a partir do bytecode de EXECUÇÃO (runtime) informado, embrulhado num código
// de criação mínimo que só o copia para a conta. Usado para criar "Ingress falsos" que devolvem uma
// saída fixa a qualquer chamada (T-13).
// Uso: node implantar.js <url-rpc> <chave-privada> <runtime-hex>
// Saída: {endereco, hash, bloco, status, runtime, codigo_conferido} ou {erro}
const { ethers } = require('ethers');

(async () => {
  const [rpc, chave, runtimeTxt] = process.argv.slice(2);
  const runtime = runtimeTxt.replace(/^0x/, '').toLowerCase();
  const tamanho = runtime.length / 2;
  if (!/^[0-9a-f]*$/.test(runtime) || tamanho < 1 || tamanho > 255) {
    console.log(JSON.stringify({ erro: 'runtime inválido (hex de 1 a 255 bytes)' })); process.exit(1);
  }
  // PUSH1 <tamanho> DUP1 PUSH1 0x0b PUSH1 0 CODECOPY PUSH1 0 RETURN  (11 bytes) + runtime
  const criacao = '0x60' + tamanho.toString(16).padStart(2, '0') + '80600b6000396000f3' + runtime;
  const provedor = new ethers.JsonRpcProvider(rpc, undefined, { staticNetwork: true });
  const carteira = new ethers.Wallet(chave, provedor);
  try {
    const tx = await carteira.sendTransaction({ data: criacao, gasPrice: 0, gasLimit: 200000, type: 0 });
    const recibo = await tx.wait(1, 60000);
    const codigo = await provedor.getCode(recibo.contractAddress);
    console.log(JSON.stringify({ endereco: recibo.contractAddress, hash: tx.hash, bloco: recibo.blockNumber,
      status: recibo.status, runtime: '0x' + runtime, codigo_conferido: codigo === '0x' + runtime }));
    process.exit(0);
  } catch (e) {
    console.log(JSON.stringify({ erro: e.shortMessage || e.message || String(e) }));
    process.exit(1);
  }
})();
