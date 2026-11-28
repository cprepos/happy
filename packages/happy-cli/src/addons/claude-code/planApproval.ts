/**
 * The permission mode a plan approval switches to, kept out of upstream's
 * claude/utils/permissionHandler.ts so upstream merges do not conflict there.
 * permissionHandler calls it in one line:
 *
 *   const newMode = planApprovalMode(response.mode); // addons
 *
 * An approval that names no mode lands on 'auto', not upstream's 'default':
 * saying yes to a plan means "go do it", and 'default' stops for every single
 * tool call, which reads as the approval not having taken. 'auto' lets the
 * agent review its own calls and still stop when it actually wants a person.
 * The app sends the mode explicitly (and falls back to 'default' for a CLI too
 * old to parse 'auto'), so this fallback only covers older app builds that
 * send none. 'auto' sent by the app is honoured too.
 */

export type PlanApprovalMode = 'auto' | 'default' | 'acceptEdits' | 'bypassPermissions';

const PLAN_APPROVAL_MODES: readonly string[] = ['auto', 'default', 'acceptEdits', 'bypassPermissions'];

export function planApprovalMode(mode: string | undefined): PlanApprovalMode {
  return mode && PLAN_APPROVAL_MODES.includes(mode) ? mode as PlanApprovalMode : 'auto';
}
