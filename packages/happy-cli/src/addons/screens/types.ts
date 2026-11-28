/**
 * Shared shape of a desktop the phone can view over VNC: one endpoint per
 * display. Published in machine metadata (`MachineMetadata.screens`, one
 * `// addons` line in src/api/types.ts) and mirrored by the iOS app's
 * `HappyCore/Screens/Screen.swift`. ("desktop" already means Claude Desktop
 * in this CLI, hence "screens".)
 */

import { z } from 'zod';

export const ScreenAuthSchema = z.enum(['vnc', 'ard', 'none']);
export type ScreenAuth = z.infer<typeof ScreenAuthSchema>;

export const ScreenSchema = z.object({
  /** Stable per machine, e.g. `display-1`. */
  id: z.string(),
  /** What the user sees in the display switcher. */
  name: z.string(),
  /** 1-based display number, in the order the OS reports them. */
  index: z.number().int(),
  /** The OS's main display; the viewer opens this one first. */
  primary: z.boolean(),
  /** The VNC server's address as the happy-agent workspace proxy reaches it. */
  host: z.string(),
  port: z.number().int().min(1).max(65535),
  /** RFB security the server offers: VNC password (type 2), Apple ARD (type 30), or none. */
  auth: ScreenAuthSchema,
  width: z.number().int().positive().optional(),
  height: z.number().int().positive().optional(),
});
export type Screen = z.infer<typeof ScreenSchema>;

/** One way an OS exposes its displays over VNC. One per supported platform. */
export interface ScreenProvider {
  readonly id: string;
  /** Read-only: never changes the machine's sharing settings. */
  detect(): Promise<Screen[]>;
}
