import net from 'net';
import { afterEach, describe, expect, it } from 'vitest';
import { authFromSecurityTypes, probeRfb } from './rfbProbe';

const servers: net.Server[] = [];
afterEach(async () => {
  await Promise.all(servers.splice(0).map((s) => new Promise((r) => s.close(r))));
});

/** A local server that runs `script` on each connection; resolves its port. */
function serve(script: (socket: net.Socket) => void): Promise<number> {
  return new Promise((resolve) => {
    const server = net.createServer((socket) => { socket.on('error', () => {}); script(socket); });
    servers.push(server);
    server.listen(0, '127.0.0.1', () => resolve((server.address() as net.AddressInfo).port));
  });
}

describe('probeRfb', () => {
  it('reads a 3.8 security type list', async () => {
    const port = await serve((s) => {
      s.write('RFB 003.889\n');
      s.once('data', () => s.write(Buffer.from([2, 2, 30])));
    });
    expect(await probeRfb('127.0.0.1', port)).toEqual({ kind: 'rfb', version: '003.889', securityTypes: [2, 30] });
  });

  it('reads a legacy (3.3) single security type', async () => {
    const port = await serve((s) => {
      s.write('RFB 003.003\n');
      s.once('data', (d) => { expect(d.toString()).toBe('RFB 003.003\n'); s.write(Buffer.from([0, 0, 0, 2])); });
    });
    expect(await probeRfb('127.0.0.1', port)).toEqual({ kind: 'rfb', version: '003.003', securityTypes: [2] });
  });

  it('reads a refusal reason', async () => {
    const reason = Buffer.from('Too many security failures');
    const len = Buffer.alloc(4);
    len.writeUInt32BE(reason.length);
    const port = await serve((s) => {
      s.write('RFB 003.008\n');
      s.once('data', () => s.write(Buffer.concat([Buffer.from([0]), len, reason])));
    });
    expect(await probeRfb('127.0.0.1', port)).toEqual({ kind: 'refused', version: '003.008', reason: 'Too many security failures' });
  });

  it('reads a non-RFB greeting as not-rfb', async () => {
    const port = await serve((s) => s.write('SSH-2.0-OpenSSH_9.6\r\n'));
    expect(await probeRfb('127.0.0.1', port)).toEqual({ kind: 'not-rfb' });
  });

  it('reads a silent server as not-rfb within the timeout', async () => {
    const port = await serve(() => {});
    const started = Date.now();
    expect(await probeRfb('127.0.0.1', port, 200)).toEqual({ kind: 'not-rfb' });
    expect(Date.now() - started).toBeLessThan(1_500);
  });

  it('reads a refused connection as closed', async () => {
    const port = await serve(() => {});
    await new Promise((r) => servers.pop()!.close(r));
    expect(await probeRfb('127.0.0.1', port)).toEqual({ kind: 'closed' });
  });
});

describe('authFromSecurityTypes', () => {
  it('prefers VNC password, then none, then ARD; null otherwise', () => {
    expect(authFromSecurityTypes([30, 1, 2])).toBe('vnc');
    expect(authFromSecurityTypes([30, 1])).toBe('none');
    expect(authFromSecurityTypes([30])).toBe('ard');
    expect(authFromSecurityTypes([13, 5])).toBeNull();
    expect(authFromSecurityTypes([])).toBeNull();
  });
});
