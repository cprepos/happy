import { describe, expect, it } from 'vitest';
import { createUnconsumedPrompts } from './unconsumedPrompts';
import type { SDKMessage } from '../sdk';

const frame = (message: Record<string, unknown>) => message as unknown as SDKMessage;
const started = (uuid: string) => frame({ type: 'command_lifecycle', command_uuid: uuid, state: 'started' });

describe('createUnconsumedPrompts', () => {
    it('gives back, in order, the prompts no turn took', () => {
        const prompts = createUnconsumedPrompts<string>();
        const first = prompts.handOver('first');
        prompts.handOver('second');
        prompts.handOver('third');
        prompts.observe(started(first));
        expect(prompts.take()).toEqual(['second', 'third']);
        expect(prompts.take()).toEqual([]);
    });

    it('counts a prompt folded into a running turn as taken', () => {
        const prompts = createUnconsumedPrompts<string>();
        const first = prompts.handOver('first');
        const folded = prompts.handOver('folded');
        prompts.handOver('still queued');
        // A typed turn's result lists every prompt it took, folded ones included.
        prompts.observe(frame({ type: 'result', subtype: 'success', user_message_uuid: first, user_message_uuids: [first, folded] }));
        expect(prompts.take()).toEqual(['still queued']);
    });

    it('counts the assistant stamp of a turn as taking its prompt', () => {
        const prompts = createUnconsumedPrompts<string>();
        const first = prompts.handOver('first');
        prompts.handOver('second');
        prompts.observe(frame({ type: 'assistant', parent_tool_use_id: null, user_message_uuid: first }));
        expect(prompts.take()).toEqual(['second']);
    });

    it('ignores queued and cancelled lifecycle frames and subagent stamps', () => {
        const prompts = createUnconsumedPrompts<string>();
        const first = prompts.handOver('first');
        const second = prompts.handOver('second');
        prompts.observe(started(first));
        prompts.observe(frame({ type: 'command_lifecycle', command_uuid: second, state: 'queued' }));
        prompts.observe(frame({ type: 'command_lifecycle', command_uuid: second, state: 'cancelled' }));
        prompts.observe(frame({ type: 'assistant', parent_tool_use_id: 'toolu_task', user_message_uuid: second }));
        expect(prompts.take()).toEqual(['second']);
    });

    it('gives nothing back when the run never reported taking a prompt', () => {
        const prompts = createUnconsumedPrompts<string>();
        prompts.handOver('first');
        prompts.observe(frame({ type: 'result', subtype: 'success' }));
        expect(prompts.take()).toEqual([]);
    });
});
