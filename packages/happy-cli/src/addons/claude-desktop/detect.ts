/**
 * Desktop app detection for machine metadata (cliAvailability['claude-desktop'])
 * and `happy desktop status`, kept out of upstream's utils/detectCLI.ts so
 * merges do not conflict there. detectCLI.ts reports it in one call:
 * `'claude-desktop': detectClaudeDesktop()`.
 */

import { execSync } from 'child_process';
import os from 'os';
import { existsSync, readFileSync } from 'fs';
import { join } from 'path';

/** Plugin id of Happy's Claude desktop plugin (`<plugin>@<marketplace>`). */
export const HAPPY_DESKTOP_PLUGIN_ID = 'happy@happy';

/** Path of Claude.app in /Applications or ~/Applications, or null when it is not installed. */
export function findClaudeDesktopApp(): string | null {
  const candidates = ['/Applications/Claude.app', join(os.homedir(), 'Applications', 'Claude.app')];
  return candidates.find((candidate) => existsSync(candidate)) ?? null;
}

/** Whether the Claude desktop app's main process (named `Claude`) is running. */
export function isClaudeDesktopRunning(): boolean {
  try {
    execSync('pgrep -x Claude', { stdio: 'ignore' });
    return true;
  } catch {
    return false;
  }
}

/**
 * Whether Claude Code lists `pluginId` in its installed_plugins.json, under
 * CLAUDE_CONFIG_DIR when set, else ~/.claude. A missing or unreadable file
 * means nothing is installed.
 */
export function isClaudePluginInstalled(pluginId: string): boolean {
  const configDir = process.env.CLAUDE_CONFIG_DIR || join(os.homedir(), '.claude');
  try {
    const installed = JSON.parse(readFileSync(join(configDir, 'plugins', 'installed_plugins.json'), 'utf8')) as {
      plugins?: Record<string, unknown>;
    };
    const entries = installed.plugins?.[pluginId];
    return Array.isArray(entries) && entries.length > 0;
  } catch {
    return false;
  }
}

/**
 * The desktop app as a harness ("Claude Desktop is installed and running,
 * with Happy's plugin installed"): macOS only, Claude.app installed, its process
 * running, and Happy's plugin listed in installed_plugins.json.
 */
export function detectClaudeDesktop(): boolean {
  return os.platform() === 'darwin'
    && findClaudeDesktopApp() !== null
    && isClaudeDesktopRunning()
    && isClaudePluginInstalled(HAPPY_DESKTOP_PLUGIN_ID);
}
