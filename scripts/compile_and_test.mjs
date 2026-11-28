import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import solc from 'solc';

function compileAevum() {
  const src = readFileSync(new URL('../contracts/AevumInvoicePayroll.sol', import.meta.url), 'utf8');
  const input = {
    language: 'Solidity',
    sources: { 'AevumInvoicePayroll.sol': { content: src } },
    settings: {
      optimizer: { enabled: true, runs: 200 },
      outputSelection: { '*': { '*': ['abi', 'evm.bytecode.object'] } },
    },
  };
  const out = JSON.parse(solc.compile(JSON.stringify(input)));
  const errors = (out.errors || []).filter((e) => e.severity === 'error');
  assert.equal(errors.length, 0, JSON.stringify(errors));
  return out.contracts['AevumInvoicePayroll.sol'].AevumInvoicePayroll;
}

test('compiles AevumInvoicePayroll with zero errors and valid bytecode', () => {
  const c = compileAevum();
  assert.ok(c.evm.bytecode.object.length > 40);
  const fns = c.abi.filter((x) => x.type === 'function').map((x) => x.name);
  for (const expected of ['createInvoice', 'confirmPayee', 'settleInvoice', 'createStream', 'vestedAmount', 'claimStream', 'cancelStream']) {
    assert.ok(fns.includes(expected), `missing ${expected}`);
  }
});
