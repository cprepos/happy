/** What a harness of ours registers in src/addons/harnesses/registry.ts. */
export type HarnessAddon = {
  name: string;
  /** Its `happy <name>` subcommand, when upstream has none. */
  command?: (args: string[]) => Promise<void>;
  /** Further `happy <subcommand>`s it adds, under names of their own. */
  commands?: Array<[string, (args: string[]) => Promise<void>]>;
  /** Whether it is installed on this machine (CLIAvailability). */
  detect?: () => boolean;
  /** The absolute ACP binary, when the bare name may not be on a daemon's PATH. */
  acpCommand?: () => string;
  /** Its lines in `happy --help`, shown under `happy agy`. */
  usage?: string[];
};
