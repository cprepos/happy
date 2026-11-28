/**
 * A read-only look at a VNC server: connect, read its RFB version, answer
 * with ours and read the security types it offers, then hang up before any
 * authentication. Shared by the macOS and Linux screen providers.
 *
 * Never throws and always settles within the timeout (500 ms by default).
 */

import net from 'net';
import type { ScreenAuth } from './types';

export const RFB_SECURITY_NONE = 1;
export const RFB_SECURITY_VNC = 2;
export const RFB_SECURITY_ARD = 30;

export type RfbProbeResult =
  /** Nothing accepted the connection (refused, unreachable or timed out). */
  | { kind: 'closed' }
  /** Something accepted the connection but did not complete the RFB greeting. */
  | { kind: 'not-rfb' }
  /** The server sent a reason instead of security types (e.g. too many failures). */
  | { kind: 'refused'; version: string; reason: string }
  | { kind: 'rfb'; version: string; securityTypes: number[] };

const VERSION_RE = /^RFB (\d{3})\.(\d{3})\n$/;

export function probeRfb(host: string, port: number, timeoutMs = 500): Promise<RfbProbeResult> {
  return new Promise((resolve) => {
    let settled = false;
    let connected = false;
    let buffer = Buffer.alloc(0);
    let version: string | null = null;
    /** Servers before 3.7 send one u32 security type instead of a list. */
    let legacy = false;

    const socket = new net.Socket();
    const finish = (result: RfbProbeResult) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      socket.removeAllListeners('data');
      socket.destroy();
      resolve(result);
    };
    const timer = setTimeout(() => finish(connected ? { kind: 'not-rfb' } : { kind: 'closed' }), timeoutMs);
    timer.unref?.();

    socket.on('error', () => finish(connected ? { kind: 'not-rfb' } : { kind: 'closed' }));
    socket.on('close', () => finish(connected ? { kind: 'not-rfb' } : { kind: 'closed' }));
    socket.on('connect', () => { connected = true; });
    socket.on('data', (chunk: Buffer) => {
      buffer = Buffer.concat([buffer, chunk]);
      if (buffer.length > 4096) return finish({ kind: 'not-rfb' });

      if (version === null) {
        if (buffer.length < 12) return;
        const match = VERSION_RE.exec(buffer.subarray(0, 12).toString('latin1'));
        if (!match) return finish({ kind: 'not-rfb' });
        version = `${match[1]}.${match[2]}`;
        const major = Number(match[1]);
        const minor = Number(match[2]);
        legacy = major < 3 || (major === 3 && minor < 7);
        buffer = buffer.subarray(12);
        // 3.889 (macOS) and anything above 3.8 speaks 3.8 to a 3.8 client.
        socket.write(legacy ? 'RFB 003.003\n' : 'RFB 003.008\n');
      }

      if (legacy) {
        if (buffer.length < 4) return;
        const type = buffer.readUInt32BE(0);
        if (type !== 0) return finish({ kind: 'rfb', version, securityTypes: [type] });
        return readReason(buffer.subarray(4));
      }

      if (buffer.length < 1) return;
      const count = buffer[0];
      if (count === 0) return readReason(buffer.subarray(1));
      if (buffer.length < 1 + count) return;
      finish({ kind: 'rfb', version, securityTypes: [...buffer.subarray(1, 1 + count)] });
    });

    const readReason = (rest: Buffer) => {
      if (rest.length < 4) return;
      const length = rest.readUInt32BE(0);
      if (rest.length < 4 + length && rest.length < 4 + 256) return;
      const reason = rest.subarray(4, 4 + Math.min(length, 256)).toString('utf8');
      finish({ kind: 'refused', version: version ?? '', reason });
    };

    socket.connect({ host, port });
  });
}

/**
 * What the phone's viewer needs to open this server, or null when it offers
 * nothing the viewer speaks. VNC password wins when offered.
 */
export function authFromSecurityTypes(types: readonly number[]): ScreenAuth | null {
  if (types.includes(RFB_SECURITY_VNC)) return 'vnc';
  if (types.includes(RFB_SECURITY_NONE)) return 'none';
  if (types.includes(RFB_SECURITY_ARD)) return 'ard';
  return null;
}
