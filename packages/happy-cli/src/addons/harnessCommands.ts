/**
 * Our harness subcommands and their command-line pieces, kept out of
 * upstream's src/index.ts so merges do not conflict in its command chain.
 *
 * - `happy opencode` (registered in desktopCommands' addon command map).
 * - `happy agy --resume <id>`: index.ts's agy branch reads the id here in one
 *   line, `agyResumeConversationId(args)`.
 * - The usage lines for both, put into index.ts's help text in one line.
 */

import { authAndSetupMachineIfNeeded } from '@/ui/auth';
import { ensureDaemonRunning } from '@/daemon/ensureDaemonRunning';
import { opencodeModePolicy } from '@/addons/opencode/acpPermissionModes';
import { selectOpencodeRoute } from '@/addons/opencode/opencodeRoute';

// In a terminal, `happy opencode` runs the real OpenCode TUI against a
// local `opencode serve` and mirrors that session to the app. Without a
// terminal (daemon spawns, `--happy-starting-mode remote`) it runs that
// same server without the TUI. `--acp` or HAPPY_OPENCODE_MODE=acp picks the
// generic ACP runner (`opencode acp`), passing anything after `--` to it.
// See selectOpencodeRoute for why app sessions do not use ACP.
export async function runOpencodeCommand(args: string[]): Promise<void> {
  const { runAcp } = await import('@/agent/acp');
  const { resolveOpencodeBin, OPENCODE_ACP_ARGS } = await import('@/addons/opencode/constants');

  let startedBy: 'daemon' | 'terminal' | undefined = undefined;
  let verbose = false;
  let resumeSessionId: string | undefined;
  let startingMode: string | undefined;
  let forceAcp = process.env.HAPPY_OPENCODE_MODE === 'acp';
  // Auto mode (no permission prompts, like `opencode --auto`) is the default.
  let permissionPolicy: 'auto' | 'ask' = 'auto';
  let permissionPolicyGiven = false;
  let restart = false;
  let headless = false;
  let happySessionId: string | undefined;
  const passthroughArgs: string[] = [];
  for (let i = 1; i < args.length; i++) {
    if (args[i] === '--') {
      passthroughArgs.push(...args.slice(i + 1));
      break;
    }
    if (args[i] === '--started-by') {
      startedBy = args[++i] as 'daemon' | 'terminal';
    } else if (args[i] === '--happy-starting-mode') {
      startingMode = args[++i];
    } else if (args[i] === '--acp') {
      forceAcp = true;
    } else if (args[i] === '--verbose') {
      verbose = true;
    } else if (args[i] === '--restart') {
      restart = true;
    } else if (args[i] === '--headless') {
      headless = true;
    } else if (args[i] === '--happy-session') {
      happySessionId = args[++i];
      if (!happySessionId) {
        throw new Error('happy opencode --happy-session needs a Happy session id');
      }
    } else if (args[i] === '--ask-permissions') {
      permissionPolicy = 'ask';
      permissionPolicyGiven = true;
    } else if (args[i] === '--yolo' || args[i] === '--dangerously-skip-permissions' || args[i] === '--auto') {
      permissionPolicy = 'auto';
      permissionPolicyGiven = true;
    } else if (args[i] === '--permission-mode') {
      // OpenCode's own vocabulary is `<agent>:<policy>` (opencodeModes.ts),
      // and that is what the app and the daemon send -- `build:auto` is the
      // default mode for the whole harness. This used to accept only the
      // cross-harness words and throw on anything else, which killed the
      // process before it did any work: `resume-happy-session` builds
      // `opencode --resume <id> --permission-mode build:auto`, so every
      // resume of an OpenCode session died here, on the argument rather
      // than on the resume.
      const mode = args[++i];
      if (!mode) {
        throw new Error('happy opencode --permission-mode needs a value');
      }
      const opencodePolicy = opencodeModePolicy(mode);
      if (mode === 'ask' || mode === 'default') {
        permissionPolicy = 'ask';
        permissionPolicyGiven = true;
      } else if (mode === 'auto' || mode === 'yolo' || mode === 'bypassPermissions') {
        permissionPolicy = 'auto';
        permissionPolicyGiven = true;
      } else if (opencodePolicy) {
        permissionPolicy = opencodePolicy;
        permissionPolicyGiven = true;
      } else if (/^[A-Za-z0-9_-]+$/.test(mode)) {
        // A plain agent id (`build`, `plan`) means that agent with the
        // policy the session already runs with, so no policy is forced
        // here. The agent half is applied from the message's own mode
        // (runAcp's onUserMessage), which is also the only place the
        // launch path could act on it -- runAcp takes a policy, not an
        // agent.
      } else {
        throw new Error(`happy opencode --permission-mode got '${mode}'; it takes auto (or yolo, bypassPermissions), ask (or default), an OpenCode agent id such as build, or <agent>:auto / <agent>:ask`);
      }
    } else if (args[i] === '--resume') {
      resumeSessionId = args[++i];
      if (!resumeSessionId) {
        throw new Error('happy opencode --resume needs an OpenCode session id');
      }
    }
  }

  if (restart && !resumeSessionId) {
    throw new Error('happy opencode --restart needs --resume <OpenCode session id>');
  }
  if (happySessionId && !resumeSessionId) {
    throw new Error('happy opencode --happy-session needs --resume <OpenCode session id>');
  }

  const { credentials } = await authAndSetupMachineIfNeeded();
  await ensureDaemonRunning()

  if (restart) {
    const { restartOpencodeSession } = await import('@/addons/opencode/tui/runOpencodeTui');
    await restartOpencodeSession({
      bin: resolveOpencodeBin(),
      opencodeSessionId: resumeSessionId!,
      permissionPolicy: permissionPolicyGiven ? permissionPolicy : undefined,
      happySessionId,
    });
    process.exit(0);
  }

  const route = selectOpencodeRoute({
    forceAcp,
    headless,
    startedBy,
    startingMode,
    isTerminal: process.stdin.isTTY === true && process.stdout.isTTY === true,
    hasPassthroughArgs: passthroughArgs.length > 0,
  });
  if (route !== 'acp') {
    const { runOpencodeTui } = await import('@/addons/opencode/tui/runOpencodeTui');
    await runOpencodeTui({
      credentials,
      startedBy,
      resumeSessionId,
      permissionPolicy,
      headless: route === 'headless',
      happySessionId,
      bin: resolveOpencodeBin(),
    });
    process.exit(0);
  }

  await runAcp({
    credentials,
    startedBy,
    verbose,
    resumeSessionId,
    permissionPolicy,
    agentName: 'opencode',
    command: resolveOpencodeBin(),
    args: [...OPENCODE_ACP_ARGS, ...passthroughArgs],
  });
}

/**
 * The agy conversation id after `--resume`, or undefined without one. Throws
 * when `--resume` has no value, as the rest of the agy flags do.
 */
export function agyResumeConversationId(args: string[]): string | undefined {
  const at = args.lastIndexOf('--resume');
  if (at < 0) {
    return undefined;
  }
  const id = args[at + 1];
  if (!id) {
    throw new Error('happy agy --resume needs an agy conversation id');
  }
  return id;
}

/** Usage lines for our harness subcommands, shown under `happy agy` in `happy --help`. */
export const harnessUsage = [
  '  happy agy --resume <id> Continue an agy conversation',
  '  happy opencode          Start OpenCode (its TUI here, mirrored to the app)',
  '  happy opencode --resume <id> Continue an OpenCode session (same chat in the app),',
  '                            or reattach to a running one',
  '  happy opencode --resume <id> --restart',
  '                          Restart a running session on the installed CLI, keeping',
  '                            its context and chat; runs in the background, and',
  '                            opens its TUI when run in a terminal',
  '  happy opencode --acp    Start OpenCode without the TUI (ACP)',
  '  happy opencode --ask-permissions  Ask before tools run (default: auto-approve,',
  '                            like opencode --auto; also --permission-mode ask|auto)',
].join('\n');
