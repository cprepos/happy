/**
 * Session messages from the agent to the phone about screens and device
 * secrets. Mirrored by the iOS app's `HappyCore/DeviceSecrets/` types.
 *
 * These messages NEVER carry secret values, in either direction. The agent
 * can only ask: a device secret request holds a hint (shown on the phone as
 * untrusted text) and a target, and gets no reply. The value stays on the
 * phone, between the user's password manager and the viewer.
 */

import { z } from 'zod';

/** The agent asks the user to look at, or take control of, a desktop. */
export const ScreenRequestHumanSchema = z.object({
  type: z.literal('screen-request-human'),
  requestId: z.string(),
  /** Why, in the agent's words; untrusted text on the phone. */
  reason: z.string(),
  machineId: z.string().optional(),
  screenId: z.string().optional(),
});
export type ScreenRequestHuman = z.infer<typeof ScreenRequestHumanSchema>;

export const DeviceSecretTargetSchema = z.discriminatedUnion('kind', [
  z.object({ kind: z.literal('screen'), machineId: z.string(), screenId: z.string() }),
  z.object({ kind: z.literal('browser'), linkId: z.string() }),
]);
export type DeviceSecretTarget = z.infer<typeof DeviceSecretTargetSchema>;

/**
 * The agent asks the user to supply a credential from their own password
 * manager on the phone. Only a hint: never a vault item name, never a value.
 */
export const DeviceSecretRequestSchema = z.object({
  type: z.literal('device-secret-request'),
  requestId: z.string(),
  hint: z.object({
    host: z.string().optional(),
    label: z.string().optional(),
  }),
  target: DeviceSecretTargetSchema,
});
export type DeviceSecretRequest = z.infer<typeof DeviceSecretRequestSchema>;
