/**
 * The local happy-agent's instance id. Upstream's happy-agent writes its
 * health instanceId to `<HAPPY_HOME_DIR>/agent/instance-id`; the iOS app
 * matches paired computers by it. New sessions record it once at creation
 * (a chat's computer never changes), and the machine metadata publishes it.
 *
 * No guessing: a missing, empty or malformed id is left out.
 */

import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { configuration } from '@/configuration';
import type { MachineMetadata } from '@/api/types';

/** Same check as browser-stack/browser/bridge/lib/config.mjs INSTANCE_ID. */
const INSTANCE_ID = /^[a-z][a-z0-9]{23}$/;

export function localAgentInstanceId(happyHomeDir = configuration.happyHomeDir): string | undefined {
    try {
        const id = readFileSync(join(happyHomeDir, 'agent', 'instance-id'), 'utf8').trim();
        return INSTANCE_ID.test(id) ? id : undefined;
    } catch {
        return undefined;
    }
}

/** True when the published machine metadata's agentInstanceId differs from the local one. */
export function agentInstanceChanged(metadata: MachineMetadata | null | undefined): boolean {
    return metadata?.agentInstanceId !== localAgentInstanceId();
}
