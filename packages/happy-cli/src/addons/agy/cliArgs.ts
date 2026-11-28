/**
 * `happy agy --resume <id>`: index.ts's agy branch reads the id here in one
 * line, `agyResumeConversationId(args)`.
 */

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
