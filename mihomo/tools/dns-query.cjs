#!/usr/bin/env node
/**
 * Minimal UDP DNS client for the host gates.
 *
 * The kernel's controller endpoint `GET /dns/query` calls
 * `resolver.DefaultResolver.ExchangeContext` directly, which bypasses the DNS
 * listener's middleware chain — including `withHosts`. A `hosts:` mapping can
 * therefore only be observed through a real UDP query against `dns.listen`
 * (the chain `mihomo/dns/middleware.go` installs there starts with hosts).
 *
 *   node mihomo/tools/dns-query.cjs --port 15356 --name probe.module.test [--type A]
 *
 * Prints one JSON object on stdout:
 *   { ok, error, name, addresses: [...], rcode }
 * Exit code 0 when a response with answers arrived, 1 otherwise.
 */
const dgram = require('node:dgram');

function parseArgs(argv) {
  const args = { port: 0, name: '', type: 'A', timeout: 3000 };
  for (let i = 0; i < argv.length; i++) {
    const flag = argv[i];
    if (flag === '--port') {
      args.port = Number(argv[++i]);
    } else if (flag === '--name') {
      args.name = argv[++i];
    } else if (flag === '--type') {
      args.type = (argv[++i] || 'A').toUpperCase();
    } else if (flag === '--timeout') {
      args.timeout = Number(argv[++i]);
    } else {
      throw new Error(`unknown argument ${flag}`);
    }
  }
  if (!args.port || !args.name) {
    throw new Error('--port and --name are required');
  }
  return args;
}

const TYPES = { A: 1, AAAA: 28, CNAME: 5 };

function encodeName(name) {
  const labels = name.replace(/\.$/, '').split('.');
  const parts = [];
  for (const label of labels) {
    const bytes = Buffer.from(label, 'utf8');
    parts.push(Buffer.from([bytes.length]), bytes);
  }
  parts.push(Buffer.from([0]));
  return Buffer.concat(parts);
}

function buildQuery(id, name, qtype) {
  const header = Buffer.alloc(12);
  header.writeUInt16BE(id, 0);
  header.writeUInt16BE(0x0100, 2); // RD
  header.writeUInt16BE(1, 4); // QDCOUNT
  const question = Buffer.concat([encodeName(name), Buffer.from([0, qtype, 0, 1])]);
  return Buffer.concat([header, question]);
}

/** Reads a (possibly compressed) DNS name; returns [name, nextOffset]. */
function readName(buf, offset) {
  const labels = [];
  let cursor = offset;
  let jumped = false;
  let next = offset;
  for (let guard = 0; guard < 64; guard++) {
    if (cursor >= buf.length) {
      break;
    }
    const len = buf[cursor];
    if (len === 0) {
      cursor += 1;
      if (!jumped) {
        next = cursor;
      }
      break;
    }
    if ((len & 0xc0) === 0xc0) {
      const pointer = ((len & 0x3f) << 8) | buf[cursor + 1];
      if (!jumped) {
        next = cursor + 2;
      }
      cursor = pointer;
      jumped = true;
      continue;
    }
    labels.push(buf.toString('utf8', cursor + 1, cursor + 1 + len));
    cursor += 1 + len;
    if (!jumped) {
      next = cursor;
    }
  }
  return [labels.join('.'), next];
}

function parseResponse(buf) {
  const rcode = buf.readUInt16BE(2) & 0x0f;
  const qdcount = buf.readUInt16BE(4);
  const ancount = buf.readUInt16BE(6);
  let offset = 12;
  for (let i = 0; i < qdcount; i++) {
    [, offset] = readName(buf, offset);
    offset += 4;
  }
  const addresses = [];
  for (let i = 0; i < ancount; i++) {
    let name;
    [name, offset] = readName(buf, offset);
    if (offset + 10 > buf.length) {
      break;
    }
    const type = buf.readUInt16BE(offset);
    const rdlength = buf.readUInt16BE(offset + 8);
    const rdata = offset + 10;
    if (type === 1 && rdlength === 4) {
      addresses.push(Array.from(buf.subarray(rdata, rdata + 4)).join('.'));
    } else if (type === 28 && rdlength === 16) {
      const groups = [];
      for (let g = 0; g < 8; g++) {
        groups.push(buf.readUInt16BE(rdata + g * 2).toString(16));
      }
      addresses.push(groups.join(':'));
    } else if (type === 5) {
      const [target] = readName(buf, rdata);
      addresses.push(target);
    }
    offset = rdata + rdlength;
  }
  return { rcode, addresses };
}

function main() {
  const args = parseArgs(process.argv.slice(2));
  const qtype = TYPES[args.type];
  if (!qtype) {
    throw new Error(`unsupported --type ${args.type}`);
  }
  return new Promise((resolve) => {
    const socket = dgram.createSocket('udp4');
    const id = Math.floor(Math.random() * 65535);
    const timer = setTimeout(() => {
      socket.close();
      process.stdout.write(JSON.stringify({ ok: false, error: 'timeout', name: args.name, addresses: [] }) + '\n');
      resolve(1);
    }, args.timeout);
    socket.on('message', (msg) => {
      clearTimeout(timer);
      socket.close();
      const parsed = parseResponse(msg);
      const ok = parsed.rcode === 0 && parsed.addresses.length > 0;
      process.stdout.write(JSON.stringify({
        ok: ok,
        error: ok ? '' : `rcode ${parsed.rcode}`,
        name: args.name,
        addresses: parsed.addresses,
        rcode: parsed.rcode
      }) + '\n');
      resolve(ok ? 0 : 1);
    });
    socket.on('error', (err) => {
      clearTimeout(timer);
      socket.close();
      process.stdout.write(JSON.stringify({ ok: false, error: String(err && err.message ? err.message : err), name: args.name, addresses: [] }) + '\n');
      resolve(1);
    });
    socket.bind(0, '127.0.0.1', () => {
      socket.send(buildQuery(id, args.name, qtype), args.port, '127.0.0.1');
    });
  });
}

main().then((code) => process.exit(code)).catch((err) => {
  process.stdout.write(JSON.stringify({ ok: false, error: String(err && err.message ? err.message : err), name: '', addresses: [] }) + '\n');
  process.exit(1);
});
