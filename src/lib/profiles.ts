// `[[profiles]]` in config.toml: a theme and tab colour for panes where you ssh to a matching
// host, or work in a matching folder. The first matching profile wins; host matches beat
// folder matches, so `ssh prod-db` from ~/work still looks like production.

export interface Profile { name?: string | null; host?: string | null; dir?: string | null; theme?: string | null; tabColor?: string | null }

/** `*` matches anything (slashes included), `?` one character; the whole text must match. */
export function glob(pattern: string, text: string): boolean {
  const re = pattern.replace(/[.+^${}()|[\]\\]/g, "\\$&").replace(/\*/g, ".*").replace(/\?/g, ".");
  return new RegExp(`^${re}$`, "i").test(text);
}

/** The host an `ssh …` command line connects to, or null. Options that take a value are
 *  skipped; the first other word is the destination (user@host or ssh://user@host:port). */
export function sshHost(argv: string[] | null | undefined): string | null {
  if (!argv?.length || !/(^|\/)ssh$/.test(argv[0])) return null;
  const withValue = new Set("BbcDEeFIiJLlmOopQRSWw".split(""));
  for (let i = 1; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--") { i++; return argv[i] ? hostOf(argv[i]) : null; }
    if (a.startsWith("-")) {
      // -p 22 takes the next word; -p22 and flag clusters like -vA don't.
      const last = a[a.length - 1];
      if (a.length === 2 && withValue.has(last)) i++;
      continue;
    }
    return hostOf(a);
  }
  return null;
}

function hostOf(dest: string): string {
  const d = dest.replace(/^ssh:\/\//, "");
  const host = d.slice(d.lastIndexOf("@") + 1);
  const v6 = /^\[(.*)\](:\d+)?$/.exec(host);
  return v6 ? v6[1] : host.replace(/:\d+$/, "");
}

export function matchProfile(profiles: Profile[], where: { cwd: string; host: string | null; home: string }): Profile | null {
  const pretty = where.home && where.cwd.startsWith(where.home) ? "~" + where.cwd.slice(where.home.length) : where.cwd;
  if (where.host) {
    const byHost = profiles.find((p) => p.host && glob(p.host, where.host!));
    if (byHost) return byHost;
  }
  return profiles.find((p) => p.dir && (glob(p.dir, pretty) || glob(p.dir, where.cwd))) ?? null;
}
