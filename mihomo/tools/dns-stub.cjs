#!/usr/bin/env node
/**
 * Minimal UDP DNS responder for host gates.
 *
 *   node mihomo/tools/dns-stub.cjs <port> <ipv4>
 *
 * Answers every A query with <ipv4> and every other type with an empty NOERROR
 * reply. verify-module-rules-host.ps1 runs two of them to prove that a module
 * `[DNS]` nameserver-policy entry is really used by the running kernel:
 * `/dns/query` for `module-dns.test` must return the policy stub's address once
 * the module is applied and the baseline stub's address again after the strip.
 */
const dgram = require('node:dgram');

const port = Number(process.argv[2]);
const ip = (process.argv[3] || '127.0.0.1').split('.').map(Number);
if (!port || ip.length !== 4 || ip.some((n) => !Number.isInteger(n) || n < 0 || n > 255)) {
  process.stderr.write('usage: node dns-stub.cjs <port> <ipv4>\n');
  process.exit(2);
}

const socket = dgram.createSocket('udp4');
socket.on('message', (msg, remote) => {
  if (msg.length < 12) return;
  // The single question is the only part echoed back: header + question + optional answer.
  let off = 12;
  while (off < msg.length && msg[off] !== 0) {
    off += 1 + msg[off];
  }
  const qend = off + 5;
  if (qend > msg.length) return;
  const qtype = msg.readUInt16BE(off + 1);
  const question = msg.subarray(12, qend);
  const header = Buffer.alloc(12);
  header.writeUInt16BE(msg.readUInt16BE(0), 0); // id
  header.writeUInt16BE(0x8180, 2);              // QR=1, RD=1, RA=1, NOERROR
  header.writeUInt16BE(1, 4);                   // QDCOUNT
  header.writeUInt16BE(qtype === 1 ? 1 : 0, 6); // ANCOUNT
  const answer = qtype === 1
    ? Buffer.from([0xc0, 0x0c, 0, 1, 0, 1, 0, 0, 0, 60, 0, 4, ip[0], ip[1], ip[2], ip[3]])
    : Buffer.alloc(0);
  socket.send(Buffer.concat([header, question, answer]), remote.port, remote.address);
});
socket.on('error', (err) => {
  process.stderr.write(String(err && err.message ? err.message : err) + '\n');
  process.exit(1);
});
socket.bind(port, '127.0.0.1', () => {
  process.stdout.write(`DNS_STUB_READY port=${port} ip=${ip.join('.')}\n`);
});
