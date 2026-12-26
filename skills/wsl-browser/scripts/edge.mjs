import { spawnSync } from 'node:child_process';
import { readFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';

const SCRIPT = fileURLToPath(new URL('./launch-edge.ps1', import.meta.url));
const POWERSHELL = '/mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe';
const MARKER = 'about:blank#wsl-browser-owned';

function validateLabel(label) {
  if (typeof label !== 'string' || !/^[a-z0-9][a-z0-9-]{0,31}$/.test(label)) {
    throw new Error('Invalid Edge profile label');
  }
}

function validEndpoint(endpoint) {
  return Number.isInteger(endpoint.port) && endpoint.port >= 1 && endpoint.port <= 65535 &&
    typeof endpoint.path === 'string' && /^\/devtools\/browser\/[a-fA-F0-9-]+$/.test(endpoint.path) &&
    Number.isInteger(endpoint.pid) && endpoint.pid > 0;
}

function parseEndpoint(output) {
  try {
    const endpoint = JSON.parse(output.trim());
    if (validEndpoint(endpoint)) return endpoint;
  } catch {
    // Keep malformed PowerShell output out of user-facing diagnostics.
  }
  throw new Error('Dedicated Edge startup returned an invalid endpoint');
}

function runPowerShell(script, label, cleanupPid) {
  const command = cleanupPid === undefined ? script : `& {${script}\n} ${cleanupPid}`;
  const encoded = Buffer.from(command, 'utf16le').toString('base64');
  const args = ['-NoProfile', '-NonInteractive', '-EncodedCommand', encoded];
  const result = spawnSync(POWERSHELL, args, {
    encoding: 'utf8',
    timeout: 25000,
    windowsHide: true,
    cwd: '/mnt/c',
    env: { WSLENV: 'WSL_BROWSER_EDGE_LABEL/w', WSL_BROWSER_EDGE_LABEL: label },
  });
  if (result.error || result.status !== 0) throw new Error('Dedicated Edge startup verification failed');
  return cleanupPid === undefined ? parseEndpoint(result.stdout) : undefined;
}

async function closeOwned(browser) {
  let session;
  try {
    session = await browser.newBrowserCDPSession();
    await session.send('Browser.close');
  } catch {
    // Edge can disconnect before acknowledging Browser.close.
  } finally {
    if (session) await session.detach().catch(() => {});
    await browser.close().catch(() => {});
  }
}

export async function openEdge(chromium, label) {
  validateLabel(label);
  const script = await readFile(SCRIPT, 'utf8');
  const endpoint = runPowerShell(script, label);
  let browser;
  try {
    browser = await chromium.connectOverCDP(
      `ws://127.0.0.1:${endpoint.port}${endpoint.path}`,
      { noDefaults: true, timeout: 10000 },
    );
    const context = browser.contexts()[0];
    if (!context) throw new Error('Dedicated Edge context is unavailable');
    let page = context.pages().find((candidate) => candidate.url() === MARKER);
    if (!page) page = await context.newPage();
    return {
      page,
      close: async () => {
        await closeOwned(browser);
      },
    };
  } catch {
    if (browser) await closeOwned(browser);
    else {
      try {
        runPowerShell(script, label, endpoint.pid);
      } catch {
        // Keep cleanup failures out of the connection diagnostic.
      }
    }
    throw new Error('Could not connect to the verified dedicated Edge profile');
  }
}
