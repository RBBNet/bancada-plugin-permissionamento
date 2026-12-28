// Maior intervalo entre blocos consecutivos num trecho da cadeia (para ver se a rede parou).
// Uso: node intervalos.js <url-rpc> <de> <ate>   →  {blocos, maior_intervalo_s, no_bloco, acima_de_10s}
const { ethers } = require('ethers');
(async () => {
  const [rpc, de, ate] = process.argv.slice(2);
  const p = new ethers.JsonRpcProvider(rpc, undefined, { staticNetwork: true });
  let anterior = null, maior = 0, onde = null, acima = 0;
  for (let b = Number(de); b <= Number(ate); b++) {
    const t = Number((await p.send('eth_getBlockByNumber', [ethers.toQuantity(b), false])).timestamp);
    if (anterior !== null) {
      const d = t - anterior;
      if (d > 10) acima++;
      if (d > maior) { maior = d; onde = b; }
    }
    anterior = t;
  }
  console.log(JSON.stringify({ blocos: ate - de + 1, maior_intervalo_s: maior, no_bloco: onde, acima_de_10s: acima }));
  process.exit(0);
})().catch((e) => { console.error(e.message || e); process.exit(1); });
