/** Fake filesystem for the browser preview. Paths and contents are illustrative only. */

export const HOME = "/Users/neo";
export const PROJECT = `${HOME}/Projects/neodex`;
export const EMPTY_DIR = `${HOME}/Projects/scratch`;

export interface FakeEntry { name: string; dir?: boolean; link?: boolean; size?: number; ageMin?: number }

const now = Date.now();
const MIN = 60_000;

const README = `# neoDEX

A fullscreen sci-fi terminal and system monitor for macOS, in the spirit of **eDEX-UI**.

## Features

- **System panel:** clock, CPU graphs, memory grid, top processes
- **Network panel:** state, IPv4, ping, public IP, traffic graph
- **Claude usage:** session and weekly limits with reset times
- **Filesystem panel:** follows the shell's directory; click a folder to \`cd\`

## Development

\`\`\`bash
npm install
npm run tauri dev
\`\`\`

| Theme | Accent |
|---|---|
| Tron | cyan |
| Amber | orange |

> Drag an entry from the file panel onto the terminal to type its path.

See [the original eDEX-UI](https://github.com/GitSquared/edex-ui).
`;

const FORMAT_TS = `/** Human-readable byte counts and durations. */
const UNITS = ["B", "KB", "MB", "GB", "TB"];

export function bytes(n: number): string {
  let i = 0;
  while (n >= 1024 && i < UNITS.length - 1) {
    n /= 1024;
    i++;
  }
  return \`\${n.toFixed(i ? 1 : 0)} \${UNITS[i]}\`;
}

export const rate = (n: number) => bytes(n) + "/s";

// Uptime as "3d 4h" or "12m".
export function duration(secs: number): string {
  const d = Math.floor(secs / 86400), h = Math.floor((secs % 86400) / 3600), m = Math.floor((secs % 3600) / 60);
  return d ? \`\${d}d \${h}h\` : h ? \`\${h}h \${m}m\` : \`\${m}m\`;
}
`;

const LOGO_SVG = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 120"><rect width="120" height="120" rx="24" fill="#05080c"/><path d="M30 86V34l60 52V34" fill="none" stroke="#3ee6ff" stroke-width="8" stroke-linecap="round" stroke-linejoin="round"/></svg>`;

export const TEXT_FILES: Record<string, string> = {
  [`${PROJECT}/README.md`]: README,
  [`${PROJECT}/src/lib/format.ts`]: FORMAT_TS,
  [`${PROJECT}/logo.svg`]: LOGO_SVG,
  [`${PROJECT}/.gitignore`]: "node_modules\ndist\nsrc-tauri/target\n",
};

export const DIRS: Record<string, FakeEntry[]> = {
  [HOME]: [
    { name: ".zshrc", size: 1840, ageMin: 9000 }, { name: ".config", dir: true, ageMin: 3000 },
    { name: "Desktop", dir: true, ageMin: 60 }, { name: "Documents", dir: true, ageMin: 400 },
    { name: "Downloads", dir: true, ageMin: 30 }, { name: "Projects", dir: true, ageMin: 5 },
  ],
  [`${HOME}/Projects`]: [
    { name: "neodex", dir: true, ageMin: 2 }, { name: "scratch", dir: true, ageMin: 900 },
    { name: "dotfiles", dir: true, link: true, ageMin: 20000 },
  ],
  [EMPTY_DIR]: [],
  [PROJECT]: [
    { name: ".git", dir: true, ageMin: 2 }, { name: ".gitignore", size: 44, ageMin: 8000 },
    { name: "bin", dir: true, ageMin: 7000 }, { name: "dist", dir: true, ageMin: 50 },
    { name: "mockup", dir: true, ageMin: 9000 }, { name: "node_modules", dir: true, ageMin: 600 },
    { name: "src", dir: true, ageMin: 3 }, { name: "src-tauri", dir: true, ageMin: 15 },
    { name: "index.html", size: 312, ageMin: 9000 }, { name: "logo.svg", size: 230, ageMin: 4000 },
    { name: "package-lock.json", size: 98_311, ageMin: 600 }, { name: "package.json", size: 1_204, ageMin: 600 },
    { name: "PLAN.md", size: 4_870, ageMin: 120 }, { name: "README.md", size: 712, ageMin: 45 },
    { name: "tsconfig.json", size: 260, ageMin: 9000 }, { name: "vite.config.ts", size: 352, ageMin: 9000 },
  ],
  [`${PROJECT}/src`]: [
    { name: "lib", dir: true, ageMin: 3 }, { name: "preview", dir: true, ageMin: 1 },
    { name: "app.css", size: 2_310, ageMin: 300 }, { name: "App.svelte", size: 4_102, ageMin: 3 },
    { name: "main.ts", size: 140, ageMin: 9000 }, { name: "vite-env.d.ts", size: 72, ageMin: 9000 },
  ],
  [`${PROJECT}/src/lib`]: [
    { name: "ApprovalPopup.svelte", size: 3_900, ageMin: 3 }, { name: "ClaudePanel.svelte", size: 3_020, ageMin: 3 },
    { name: "FileViewer.svelte", size: 8_150, ageMin: 3 }, { name: "FilesPanel.svelte", size: 7_420, ageMin: 3 },
    { name: "format.ts", size: 690, ageMin: 2000 }, { name: "state.svelte.ts", size: 3_380, ageMin: 3 },
    { name: "Terminal.svelte", size: 4_610, ageMin: 3 }, { name: "themes.ts", size: 4_330, ageMin: 800 },
  ],
};

export function entriesOf(path: string) {
  const list = DIRS[path] ?? [];
  return list.map((e) => ({
    name: e.name,
    path: `${path === "/" ? "" : path}/${e.name}`,
    isDir: !!e.dir,
    isSymlink: !!e.link,
    hidden: e.name.startsWith("."),
    size: e.dir ? 96 : (e.size ?? TEXT_FILES[`${path}/${e.name}`]?.length ?? 0),
    modified: now - (e.ageMin ?? 60) * MIN,
  }));
}
