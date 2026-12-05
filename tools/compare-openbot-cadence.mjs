#!/usr/bin/env node

const usage = `Usage: node tools/compare-openbot-cadence.mjs --mode kgsl|software [--seconds N] [--refresh-hz N] [--port N] [--timeout N]

Attach to an already-running OpenBot Chromium on localhost. Without --refresh-hz, report observed cadence only. rAF cadence is a renderer proxy, not physical presentation.`;

function fail(message) {
  console.error(`${message}\n\n${usage}`);
  process.exit(2);
}

function options(argv) {
  const values = { seconds: 10, port: 9222, timeout: 30 };
  for (let i = 0; i < argv.length; i++) {
    const key = argv[i];
    if (key === '--help') {
      console.log(usage);
      process.exit(0);
    }
    if (!['--mode', '--seconds', '--refresh-hz', '--port', '--timeout'].includes(key) || !argv[i + 1]) fail(`Invalid or missing option: ${key}`);
    const value = argv[++i];
    if (key === '--mode') values.mode = value;
    else values[key === '--refresh-hz' ? 'refreshHz' : key.slice(2)] = Number(value);
  }
  if (!['kgsl', 'software'].includes(values.mode)) fail('--mode must be kgsl or software');
  if (!Number.isInteger(values.seconds) || values.seconds < 1 || values.seconds > 300) fail('--seconds must be an integer from 1 to 300');
  if (!Number.isInteger(values.port) || values.port < 1 || values.port > 65535) fail('--port must be an integer from 1 to 65535');
  if (!Number.isInteger(values.timeout) || values.timeout < 5 || values.timeout > 360) fail('--timeout must be an integer from 5 to 360');
  if (values.timeout <= values.seconds) fail('--timeout must exceed --seconds');
  if (values.refreshHz !== undefined && (!Number.isFinite(values.refreshHz) || values.refreshHz < 1 || values.refreshHz > 1000)) fail('--refresh-hz must be a number from 1 to 1000');
  return values;
}

class CDP {
  constructor(url, timeoutMs) {
    this.ws = new WebSocket(url);
    this.timeoutMs = timeoutMs;
    this.nextId = 0;
    this.pending = new Map();
    this.ready = new Promise((resolve, reject) => {
      const timer = setTimeout(() => reject(new Error('WebSocket connection timed out')), timeoutMs);
      this.ws.addEventListener('open', () => { clearTimeout(timer); resolve(); }, { once: true });
      this.ws.addEventListener('error', () => { clearTimeout(timer); reject(new Error('WebSocket connection failed')); }, { once: true });
    });
    this.ws.addEventListener('message', event => {
      let message;
      try { message = JSON.parse(event.data); } catch { return; }
      const pending = this.pending.get(message.id);
      if (!pending) return;
      this.pending.delete(message.id);
      clearTimeout(pending.timer);
      if (message.error) pending.reject(new Error(message.error.message));
      else pending.resolve(message.result);
    });
    this.ws.addEventListener('close', () => {
      for (const pending of this.pending.values()) {
        clearTimeout(pending.timer);
        pending.reject(new Error('CDP connection closed'));
      }
      this.pending.clear();
    });
  }

  async send(method, params = {}) {
    await this.ready;
    const id = ++this.nextId;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending.delete(id);
        reject(new Error(`CDP command timed out: ${method}`));
      }, this.timeoutMs);
      this.pending.set(id, { resolve, reject, timer });
      this.ws.send(JSON.stringify({ id, method, params }));
    });
  }

  close() {
    this.ws.close();
  }
}

const workload = seconds => `new Promise(resolve => {
  if (document.getElementById('__openbot_cadence_probe__')) throw new Error('An OpenBot cadence probe is already running');
  const root = document.createElement('div');
  root.id = '__openbot_cadence_probe__';
  root.style.cssText = 'position:fixed;left:0;top:0;width:640px;height:360px;overflow:hidden;contain:strict;z-index:2147483647;pointer-events:none';
  const canvas = document.createElement('canvas');
  canvas.width = 640; canvas.height = 360;
  const marker = document.createElement('div');
  marker.style.cssText = 'position:absolute;width:48px;height:48px;background:#e44;will-change:transform';
  root.append(canvas, marker); document.documentElement.append(root);
  const ctx = canvas.getContext('2d');
  if (!ctx) { root.remove(); throw new Error('Canvas 2D context unavailable'); }
  const samples = []; let previous = 0; let raf = 0; let finished = false; let finish;
  const start = performance.now();
  const cleanup = () => {
    if (raf) cancelAnimationFrame(raf);
    raf = window.__openbotCadenceRaf = 0;
    root.remove();
    if (!finished) {
      finished = true;
      finish({ samples, durationMs: performance.now() - start, cancelled: true });
    }
    delete window.__openbotCadenceCleanup;
  };
  window.__openbotCadenceCleanup = cleanup;
  function frame(now) {
    raf = window.__openbotCadenceRaf = 0;
    if (previous) samples.push(now - previous);
    previous = now;
    const phase = (now - start) / 1000;
    ctx.fillStyle = '#18202a'; ctx.fillRect(0, 0, 640, 360);
    for (let i = 0; i < 80; i++) {
      ctx.fillStyle = 'hsl(' + ((i * 17 + phase * 45) % 360) + ' 70% 55%)';
      ctx.fillRect((i * 73 + phase * 90) % 640, (i * 47) % 360, 18, 18);
    }
    marker.style.transform = 'translate(' + ((phase * 120) % 580) + 'px,' + (80 + Math.sin(phase * 3) * 60) + 'px)';
    if (now - start >= ${seconds * 1000}) {
      finished = true; root.remove(); delete window.__openbotCadenceCleanup;
      resolve({ samples, durationMs: now - start, cancelled: false });
    } else raf = window.__openbotCadenceRaf = requestAnimationFrame(frame);
  }
  finish = resolve;
  raf = window.__openbotCadenceRaf = requestAnimationFrame(frame);
})`;

function percentile(sorted, p) {
  const index = (sorted.length - 1) * p;
  const low = Math.floor(index), high = Math.ceil(index);
  return sorted[low] + (sorted[high] - sorted[low]) * (index - low);
}

let interrupted = false;

async function main() {
  const opts = options(process.argv.slice(2));
  const base = `http://127.0.0.1:${opts.port}`;
  const timeoutMs = opts.timeout * 1000;
  const listResponse = await fetch(`${base}/json/list`, { signal: AbortSignal.timeout(timeoutMs) }).catch(() => null);
  if (!listResponse?.ok) throw new Error(`Cannot read CDP targets at ${base}; is OpenBot running with remote debugging enabled?`);
  const targets = await listResponse.json();
  const pages = targets.filter(t => t.type === 'page' && t.webSocketDebuggerUrl && t.url === 'openbot-app://app/index.html');
  if (pages.length !== 1) throw new Error(`Expected one OpenBot page target; found ${pages.length}${pages.length ? `: ${pages.map(t => `${t.title} (${t.url})`).join(', ')}` : ''}`);

  const versionResponse = await fetch(`${base}/json/version`, { signal: AbortSignal.timeout(timeoutMs) });
  if (!versionResponse.ok) throw new Error(`Cannot read browser CDP endpoint: HTTP ${versionResponse.status}`);
  const version = await versionResponse.json();
  let page, browser;
  const close = async () => {
    if (page) await page.send('Runtime.evaluate', { expression: 'window.__openbotCadenceCleanup?.(); document.getElementById(\'__openbot_cadence_probe__\')?.remove(); cancelAnimationFrame(window.__openbotCadenceRaf); delete window.__openbotCadenceRaf;' }).catch(() => {});
    page?.close();
    browser?.close();
  };
  const onInterrupt = signal => {
    interrupted = true;
    void close().finally(() => { process.exitCode = signal === 'SIGINT' ? 130 : 143; });
  };
  const onSigint = () => onInterrupt('SIGINT');
  const onSigterm = () => onInterrupt('SIGTERM');
  process.once('SIGINT', onSigint);
  process.once('SIGTERM', onSigterm);
  try {
    page = new CDP(pages[0].webSocketDebuggerUrl, timeoutMs);
    browser = new CDP(version.webSocketDebuggerUrl, timeoutMs);
    const gpu = await browser.send('SystemInfo.getInfo');
    const measured = await page.send('Runtime.evaluate', {
      expression: workload(opts.seconds), awaitPromise: true, returnByValue: true, userGesture: true,
    });
    if (measured.exceptionDetails) throw new Error(measured.exceptionDetails.text || 'Animation evaluation failed');
    const result = measured.result.value;
    if (!result || !Array.isArray(result.samples) || !result.samples.length) throw new Error('Animation returned no frame samples');
    if (result.cancelled || result.durationMs < opts.seconds * 1000) throw new Error('Animation ended before the requested duration');
    const sorted = [...result.samples].sort((a, b) => a - b);
    const cadence = {
      p50Ms: percentile(sorted, 0.5), p95Ms: percentile(sorted, 0.95), maxMs: sorted.at(-1),
    };
    let gapsOver1_5xTargetMs;
    if (opts.refreshHz !== undefined) {
      const frameBudgetMs = 1000 / opts.refreshHz;
      gapsOver1_5xTargetMs = result.samples.filter(delta => delta > frameBudgetMs * 1.5).length;
    }
    const glRenderer = gpu.gpu.auxAttributes?.glRenderer || '';
    const observedBackend = /swiftshader|llvmpipe|software raster/i.test(glRenderer) ? 'software' : 'unknown';
    console.log(JSON.stringify({
      mode: opts.mode,
      backend: { requested: opts.mode, observed: observedBackend, mismatch: observedBackend === 'unknown' ? null : observedBackend !== opts.mode },
      target: { title: pages[0].title, url: pages[0].url },
      displayRefreshTarget: opts.refreshHz === undefined ? null : { hz: opts.refreshHz, source: 'user supplied' },
      measurement: { seconds: opts.seconds, elapsedMs: result.durationMs, sampleCount: sorted.length },
      cadence,
      ...(gapsOver1_5xTargetMs === undefined ? {} : {
        gapsOver1_5xTargetMs,
        gapHeuristicNotice: 'Counts rAF intervals over 1.5x the supplied target interval; heuristic, not a missed-presentation count.',
      }),
      workload: 'Synthetic canvas and DOM animation in a visible overlay on OpenBot; not real user interactions.',
      rendererProxyNotice: 'rAF cadence is a renderer proxy, not physical presentation.',
      gpu: { devices: gpu.gpu.devices, featureStatus: gpu.gpu.featureStatus, glRenderer: gpu.gpu.auxAttributes?.glRenderer, glVendor: gpu.gpu.auxAttributes?.glVendor },
      rawFrameIntervalsMs: result.samples,
    }, null, 2));
  } finally {
    process.removeListener('SIGINT', onSigint);
    process.removeListener('SIGTERM', onSigterm);
    if (!interrupted) await close();
  }
}

main().catch(error => {
  if (!interrupted) {
    console.error(`Error: ${error.message}`);
    process.exitCode = 1;
  }
});
