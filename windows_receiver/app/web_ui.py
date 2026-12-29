"""Modern offline mobile-friendly PWA web UI for smartprintpk (served at GET /).

Features:
- Branded smartprintpk dark-glass UI with custom SVG printer icon
- Installable to Android/iPhone Home Screen (/manifest.json + /icon.svg)
- One-tap auto-pairing via QR magic link: http(s)://<host>/?pin=<PIN>[&remote=<url>]
- Full driver-aware print controls:
  * Printer selector (auto-loads real Windows driver capabilities)
  * Paper Size (A4, A5, Letter, 4x6 Photo, etc.)
  * Paper / Media Type (Plain Paper, Glossy Paper, Photographic, Matte, Heavy...)
  * Paper Tray / Source (Auto Select, Rear Feed, Multipurpose, Tray 1...)
  * Print Quality (Draft 150 DPI, Normal 200 DPI, High 300 DPI, Photo up to 600 DPI)
  * Color / Black & White (disabled automatically on mono laser printers)
  * Borderless Edge-to-Edge toggle, Scaling (Fit/Fill/Actual), N-up (1/2/4)
  * Orientation, Copies, Duplex (if driver supports), Page Range
- Live job queue status + cancel button
- Zero external CDNs, zero extra RAM, 100% offline capable
"""

ICON_SVG = """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 128 128">
  <defs><linearGradient id="g" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#1d4ed8"/><stop offset="1" stop-color="#0ea5e9"/></linearGradient></defs>
  <rect width="128" height="128" rx="28" fill="url(#g)"/>
  <rect x="38" y="22" width="52" height="26" rx="5" fill="#fff"/>
  <rect x="21" y="46" width="86" height="41" rx="11" fill="#fff"/>
  <rect x="36" y="73" width="56" height="33" rx="5" fill="#f1f5f9" stroke="#1d4ed8" stroke-width="4"/>
  <line x1="46" y1="84" x2="82" y2="84" stroke="#2563eb" stroke-width="3.5" stroke-linecap="round"/>
  <line x1="46" y1="94" x2="72" y2="94" stroke="#94a3b8" stroke-width="3.5" stroke-linecap="round"/>
  <circle cx="92" cy="60" r="5" fill="#10b981"/>
</svg>"""

WEB_MANIFEST = {
    "name": "smartprintpk",
    "short_name": "smartprintpk",
    "description": "Fast wireless document & high-quality photo printing from any device",
    "start_url": "/",
    "display": "standalone",
    "background_color": "#0b1120",
    "theme_color": "#1d4ed8",
    "icons": [
        {
            "src": "/icon.svg",
            "sizes": "any",
            "type": "image/svg+xml",
            "purpose": "any maskable",
        }
    ],
}

INDEX_HTML = """<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="theme-color" content="#1d4ed8">
<meta name="apple-mobile-web-app-capable" content="yes">
<meta name="apple-mobile-web-app-title" content="smartprintpk">
<link rel="manifest" href="/manifest.json">
<link rel="icon" href="/icon.svg" type="image/svg+xml">
<link rel="apple-touch-icon" href="/icon.svg">
<title>smartprintpk</title>
<style>
  :root{color-scheme:dark;--bg:#0b1120;--card:#131c31;--border:#24324d;--text:#f8fafc;--muted:#94a3b8;--accent:#2563eb;--accent2:#0ea5e9;--ok:#10b981;--warn:#f59e0b;--err:#ef4444}
  *{box-sizing:border-box}
  body{margin:0;padding:16px;font-family:system-ui,-apple-system,Segoe UI,Roboto,sans-serif;background:radial-gradient(circle at top,#172554 0%,var(--bg) 52%);color:var(--text);max-width:560px;min-height:100vh;margin-inline:auto}
  .brand{display:flex;align-items:center;gap:10px}
  .logo{width:38px;height:38px;border-radius:10px}
  h1{font-size:1.35rem;margin:0;letter-spacing:-.02em}
  .sub{color:var(--muted);font-size:.82rem;margin-top:2px}
  .card{background:rgba(19,28,49,.92);border:1px solid var(--border);border-radius:16px;padding:16px;margin-top:12px;box-shadow:0 8px 24px rgba(0,0,0,.22)}
  label{display:block;font-size:.78rem;color:var(--muted);margin:10px 0 4px;font-weight:500}
  input,select,button{width:100%;padding:11px 12px;border-radius:10px;border:1px solid var(--border);background:#0b1120;color:var(--text);font-size:.95rem}
  input[type=file]{padding:9px;border-style:dashed;border-color:#3b82f6}
  input[type=checkbox]{width:auto;transform:scale(1.15);accent-color:var(--accent)}
  .check{display:flex;align-items:center;gap:8px;margin-top:10px;font-size:.88rem;color:var(--text)}
  button{background:linear-gradient(135deg,var(--accent),var(--accent2));border:none;font-weight:700;cursor:pointer;margin-top:14px;padding:13px;border-radius:12px;color:#fff}
  button:disabled{opacity:.55;cursor:not-allowed}
  .btn-ghost{background:#1e293b;border:1px solid var(--border);font-weight:500;padding:7px 11px;width:auto;margin:0;font-size:.8rem;border-radius:9px}
  .btn-link{display:inline-flex;align-items:center;justify-content:center;text-decoration:none;background:linear-gradient(135deg,var(--accent),var(--accent2));color:#fff;font-weight:700;padding:10px 13px;border-radius:11px;font-size:.88rem;flex:1}
  .btn-link.sec{background:#1e293b;border:1px solid var(--border);font-weight:600;flex:0 0 auto}
  .btn-danger{background:var(--err);padding:6px 10px;width:auto;margin:0;font-size:.78rem;border-radius:8px}
  .row{display:flex;gap:10px;align-items:center}
  .row>*{flex:1}
  .between{display:flex;justify-content:space-between;align-items:center;gap:8px}
  .badge{display:inline-block;padding:4px 10px;border-radius:99px;font-size:.74rem;font-weight:600;background:#1e293b;white-space:nowrap}
  .ok{background:rgba(16,185,129,.18);color:var(--ok);border:1px solid rgba(16,185,129,.35)}
  .warn{background:rgba(245,158,11,.18);color:var(--warn);border:1px solid rgba(245,158,11,.35)}
  .err{background:rgba(239,68,68,.18);color:var(--err);border:1px solid rgba(239,68,68,.35)}
  .chips{display:flex;flex-wrap:wrap;gap:6px;margin-top:8px}
  .chip{font-size:.72rem;padding:3px 8px;border-radius:99px;background:#0b1120;border:1px solid var(--border);color:#cbd5e1}
  .msg{font-size:.84rem;margin-top:9px;min-height:1.1em}
  .job{border-top:1px solid var(--border);padding-top:10px;margin-top:10px;font-size:.86rem}
  .job:first-child{border-top:none;padding-top:0;margin-top:0}
  .hidden{display:none}
</style>
</head>
<body>
  <div class="between">
    <div class="brand">
      <img src="/icon.svg" alt="smartprintpk" class="logo">
      <div>
        <h1>smartprintpk</h1>
        <div class="sub" id="serverLine">Connecting to print server...</div>
      </div>
    </div>
    <span class="badge" id="connBadge">...</span>
  </div>

  <div class="card" id="appDlCard">
    <div class="between">
      <div>
        <strong>Get smartprintpk Mobile App</strong>
        <div class="sub">Install the Android app for Photo Studio, Aadhaar &amp; SmartScan</div>
      </div>
      <button class="btn-ghost" onclick="document.getElementById('appDlCard').classList.add('hidden')">Hide</button>
    </div>
    <div class="row" style="margin-top:10px">
      <a class="btn-link" href="https://github.com/Prashant245206/smartprintpk/releases/latest/download/smartprintpk.apk">Download Android App (.apk)</a>
      <a class="btn-link sec" href="https://github.com/Prashant245206/smartprintpk/releases/latest" target="_blank" rel="noopener">All / iOS</a>
    </div>
  </div>

  <div class="card" id="pairCard">
    <strong>Pair This Device</strong>
    <div class="sub">Enter the 6-digit PIN shown on your Windows screen, or scan its QR code.</div>
    <label for="pinInput">6-Digit Pairing PIN</label>
    <input id="pinInput" inputmode="numeric" maxlength="12" placeholder="Enter PIN">
    <label for="devName">Device Name</label>
    <input id="devName" value="Phone Browser">
    <button id="pairBtn" onclick="doPair()">Pair &amp; Connect</button>
    <div class="msg" id="pairMsg"></div>
  </div>

  <div class="card hidden" id="printCard">
    <div class="between">
      <strong>Send Print Job</strong>
      <button class="btn-ghost" onclick="unpairLocal()">Switch PIN</button>
    </div>

    <label for="printerSel">Printer</label>
    <select id="printerSel" onchange="onPrinterChange()"></select>
    <div class="chips" id="capChips"></div>

    <label for="fileInput">Document or Photo (PDF, JPG, PNG)</label>
    <input id="fileInput" type="file" accept=".pdf,.jpg,.jpeg,.png,application/pdf,image/jpeg,image/png">

    <div class="row">
      <div>
        <label for="paper">Paper Size</label>
        <select id="paper"><option>A4</option><option>A5</option><option>Letter</option></select>
      </div>
      <div>
        <label for="copies">Copies</label>
        <input id="copies" type="number" min="1" max="99" value="1">
      </div>
    </div>

    <div class="row">
      <div>
        <label for="mediaType">Paper / Media Type</label>
        <select id="mediaType"><option value="">Driver Default</option></select>
      </div>
      <div>
        <label for="paperSource">Paper Tray / Source</label>
        <select id="paperSource"><option value="">Auto Select</option></select>
      </div>
    </div>

    <div class="row">
      <div>
        <label for="quality">Print Quality</label>
        <select id="quality">
          <option value="draft">Draft (150 DPI)</option>
          <option value="normal" selected>Normal (200 DPI)</option>
          <option value="high">High (300 DPI)</option>
          <option value="photo">Photo (up to 600 DPI)</option>
        </select>
      </div>
      <div>
        <label for="colorMode">Color Mode</label>
        <select id="colorMode"><option value="monochrome">Black &amp; White</option><option value="color">Color</option></select>
      </div>
    </div>

    <div class="row">
      <div>
        <label for="orient">Orientation</label>
        <select id="orient"><option value="portrait">Portrait</option><option value="landscape">Landscape</option></select>
      </div>
      <div>
        <label for="scaling">Scaling</label>
        <select id="scaling"><option value="fit">Fit to Page</option><option value="fill">Fill Page</option><option value="actual">Actual Size</option></select>
      </div>
    </div>

    <div class="row">
      <div>
        <label for="nup">Pages / Sheet</label>
        <select id="nup"><option value="1">1-up</option><option value="2">2-up</option><option value="4">4-up</option></select>
      </div>
      <div>
        <label for="pageRange">Page Range (optional)</label>
        <input id="pageRange" placeholder="e.g. 1-3,5">
      </div>
    </div>

    <div class="row">
      <div id="duplexWrap" class="hidden">
        <label for="duplex">Sides (Duplex)</label>
        <select id="duplex">
          <option value="none">Single-sided</option>
          <option value="long_edge">Two-sided (Long Edge)</option>
          <option value="short_edge">Two-sided (Short Edge)</option>
        </select>
      </div>
      <div>
        <label class="check" style="margin-top:26px">
          <input type="checkbox" id="borderless"> Borderless (edge-to-edge)
        </label>
      </div>
    </div>

    <button id="printBtn" onclick="doPrint()">Print Now</button>
    <div class="msg" id="printMsg"></div>
  </div>

  <div class="card hidden" id="jobsCard">
    <div class="between" style="margin-bottom:6px">
      <strong>Recent Print Jobs</strong>
      <button class="btn-ghost" onclick="loadJobs()">Refresh</button>
    </div>
    <div id="jobsList"><div class="sub">No jobs yet.</div></div>
  </div>

  <div class="sub" id="routeHint" style="text-align:center;margin-top:12px"></div>

<script>
const TOKEN_KEY = 'smartprintpk_token';
const REMOTE_KEY = 'smartprintpk_remote_url';
let token = localStorage.getItem(TOKEN_KEY) || localStorage.getItem('smartprint_web_token') || '';
let remoteUrl = localStorage.getItem(REMOTE_KEY) || '';
let printers = [];

function authHeaders(){ return token ? { 'Authorization': 'Bearer ' + token } : {}; }
function setMsg(id, txt, cls){ const el=document.getElementById(id); el.textContent=txt; el.style.color = cls==='ok'?'var(--ok)':cls==='err'?'var(--err)':'var(--muted)'; }
function escapeHtml(s){ return String(s).replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c])); }

async function loadStatus(){
  try{
    const r = await fetch('/api/status');
    const s = await r.json();
    document.getElementById('serverLine').textContent = s.server_name + ' • ' + (s.selected_printer || 'No printer');
    const b = document.getElementById('connBadge');
    b.textContent = s.printer_connected ? 'Printer Ready' : 'Printer Offline';
    b.className = 'badge ' + (s.printer_connected ? 'ok' : 'warn');
    if(s.remote_url){
      remoteUrl = s.remote_url;
      localStorage.setItem(REMOTE_KEY, remoteUrl);
    }
    const parts = ['API v' + (s.api_version || '2.0')];
    if(s.mdns_host) parts.push(s.mdns_host + ':' + s.port);
    if(s.remote_url) parts.push('Remote: ' + s.tunnel_mode);
    document.getElementById('routeHint').textContent = parts.join(' • ');
  }catch(e){
    const b = document.getElementById('connBadge');
    b.textContent = 'Offline'; b.className = 'badge err';
  }
}

async function doPair(autoPin){
  const pin = (autoPin || document.getElementById('pinInput').value).trim();
  const device_name = document.getElementById('devName').value.trim() || 'Phone Browser';
  if(pin.length < 4){ setMsg('pairMsg','Enter the 6-digit PIN shown on your laptop.','err'); return; }
  setMsg('pairMsg','Pairing...');
  try{
    const r = await fetch('/api/pair',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({pin,device_name,platform:'web'})});
    const d = await r.json();
    if(!r.ok){ setMsg('pairMsg', d.detail || 'Pairing failed','err'); return; }
    token = d.token;
    localStorage.setItem(TOKEN_KEY, token);
    if(d.remote_url){
      remoteUrl = d.remote_url;
      localStorage.setItem(REMOTE_KEY, remoteUrl);
    }
    document.getElementById('pinInput').value = '';
    setMsg('pairMsg','');
    await enterApp();
  }catch(e){ setMsg('pairMsg','Connection failed: '+e,'err'); }
}

function unpairLocal(){
  token = '';
  localStorage.removeItem(TOKEN_KEY);
  document.getElementById('pairCard').classList.remove('hidden');
  document.getElementById('printCard').classList.add('hidden');
  document.getElementById('jobsCard').classList.add('hidden');
}

async function enterApp(){
  const ok = await loadPrinters();
  if(!ok){ unpairLocal(); return; }
  document.getElementById('pairCard').classList.add('hidden');
  document.getElementById('printCard').classList.remove('hidden');
  document.getElementById('jobsCard').classList.remove('hidden');
  await loadJobs();
}

async function loadPrinters(){
  try{
    const r = await fetch('/api/printers',{headers:authHeaders()});
    if(r.status === 401) return false;
    const d = await r.json();
    printers = d.printers || [];
    const sel = document.getElementById('printerSel');
    sel.innerHTML = '';
    for(const p of printers){
      const o = document.createElement('option');
      o.value = p.name;
      o.textContent = p.name + (p.is_connected ? ' (Ready)' : ' (' + p.status_text + ')');
      if(p.name === d.selected_printer) o.selected = true;
      sel.appendChild(o);
    }
    onPrinterChange();
    return true;
  }catch(e){ return false; }
}

function onPrinterChange(){
  const name = document.getElementById('printerSel').value;
  const pr = printers.find(p => p.name === name);
  if(!pr || !pr.capabilities) return;
  const c = pr.capabilities;

  const paper = document.getElementById('paper');
  if(c.paper_sizes && c.paper_sizes.length){
    paper.innerHTML = c.paper_sizes.map(ps => `<option>${escapeHtml(ps.name)}</option>`).join('');
  }

  const media = document.getElementById('mediaType');
  media.innerHTML = '<option value="">Driver Default</option>' +
    (c.media_types || []).map(m => `<option value="${escapeHtml(m.name)}">${escapeHtml(m.name)}</option>`).join('');

  const tray = document.getElementById('paperSource');
  tray.innerHTML = '<option value="">Auto Select</option>' +
    (c.paper_sources || []).map(b => `<option value="${escapeHtml(b.name)}">${escapeHtml(b.name)}</option>`).join('');

  const qSel = document.getElementById('quality');
  const qLabels = { draft: 'Draft (150 DPI)', normal: 'Normal (200 DPI)', high: 'High (300 DPI)', photo: 'Photo (up to 600 DPI)' };
  const qModes = (c.quality_modes && c.quality_modes.length) ? c.quality_modes : ['draft','normal','high'];
  qSel.innerHTML = qModes.map(q => `<option value="${q}" ${q==='normal'?'selected':''}>${qLabels[q]||q}</option>`).join('');

  const color = document.getElementById('colorMode');
  color.disabled = !c.supports_color;
  color.value = c.supports_color ? 'color' : 'monochrome';

  const dupWrap = document.getElementById('duplexWrap');
  if(c.supports_duplex){ dupWrap.classList.remove('hidden'); }
  else { dupWrap.classList.add('hidden'); document.getElementById('duplex').value = 'none'; }

  document.getElementById('copies').max = c.max_copies || 99;

  const chips = [c.supports_color ? 'Color' : 'Mono B&W'];
  if(c.resolutions_dpi && c.resolutions_dpi.length) chips.push('Up to ' + Math.max(...c.resolutions_dpi) + ' DPI');
  if(c.media_types && c.media_types.length) chips.push(c.media_types.length + ' media types');
  if(c.supports_duplex) chips.push('Duplex');
  document.getElementById('capChips').innerHTML = chips.map(t => `<span class="chip">${escapeHtml(t)}</span>`).join('');
}

async function doPrint(){
  const fi = document.getElementById('fileInput');
  if(!fi.files || !fi.files.length){ setMsg('printMsg','Choose a PDF, JPG, or PNG file first.','err'); return; }
  const btn = document.getElementById('printBtn');
  btn.disabled = true;
  setMsg('printMsg','Uploading to smartprintpk...');
  const fd = new FormData();
  fd.append('file', fi.files[0]);
  fd.append('printer_name', document.getElementById('printerSel').value);
  fd.append('copies', document.getElementById('copies').value || '1');
  fd.append('paper_size', document.getElementById('paper').value || 'A4');
  const mt = document.getElementById('mediaType').value;
  if(mt) fd.append('media_type', mt);
  const ps = document.getElementById('paperSource').value;
  if(ps) fd.append('paper_source', ps);
  fd.append('quality', document.getElementById('quality').value);
  fd.append('color_mode', document.getElementById('colorMode').value);
  fd.append('orientation', document.getElementById('orient').value);
  fd.append('scaling', document.getElementById('scaling').value);
  fd.append('pages_per_sheet', document.getElementById('nup').value);
  fd.append('duplex', document.getElementById('duplex').value || 'none');
  fd.append('borderless', document.getElementById('borderless').checked ? 'true' : 'false');
  const pr = document.getElementById('pageRange').value.trim();
  if(pr) fd.append('page_range', pr);
  try{
    const r = await fetch('/api/print',{method:'POST',headers:authHeaders(),body:fd});
    const d = await r.json();
    if(!r.ok){ setMsg('printMsg', d.detail || 'Print failed','err'); return; }
    setMsg('printMsg', 'Queued #' + d.id + ' (' + d.quality + (d.media_type ? ' • ' + d.media_type : '') + ') — sent to Windows!','ok');
    fi.value = '';
    await loadJobs();
  }catch(e){ setMsg('printMsg','Upload failed: '+e,'err'); }
  finally{ btn.disabled = false; }
}

async function cancelJob(id){
  await fetch('/api/jobs/'+id,{method:'DELETE',headers:authHeaders()});
  await loadJobs();
}

async function loadJobs(){
  if(!token) return;
  try{
    const r = await fetch('/api/jobs',{headers:authHeaders()});
    if(!r.ok) return;
    const d = await r.json();
    const list = document.getElementById('jobsList');
    if(!d.jobs || !d.jobs.length){ list.innerHTML = '<div class="sub">No jobs yet.</div>'; return; }
    list.innerHTML = d.jobs.slice(0,12).map(j => {
      const cls = j.status==='completed'?'ok':(j.status==='failed'?'err':'warn');
      const active = ['uploaded','accepted','spooling','submitted_to_spooler','printing'].includes(j.status);
      const extra = [j.copies+'x '+j.paper_size, j.quality, j.media_type, j.render_dpi ? j.render_dpi+' DPI' : ''].filter(Boolean).join(' • ');
      return `<div class="job">
        <div class="between"><strong>${escapeHtml(j.filename)}</strong><span class="badge ${cls}">${j.status.replace(/_/g,' ')}</span></div>
        <div class="sub" style="margin:3px 0 4px">${escapeHtml(j.printer_name)} • ${escapeHtml(extra)}</div>
        <div class="between"><span class="sub" style="margin:0">${escapeHtml(j.status_message||'')}</span>${active?`<button class="btn-danger" onclick="cancelJob('${j.id}')">Cancel</button>`:''}</div>
      </div>`;
    }).join('');
  }catch(e){}
}

(async function boot(){
  const params = new URLSearchParams(window.location.search);
  const urlPin = params.get('pin');
  const urlRemote = params.get('remote');
  if(urlRemote){
    remoteUrl = urlRemote;
    localStorage.setItem(REMOTE_KEY, urlRemote);
  }
  await loadStatus();
  if(urlPin){
    window.history.replaceState({}, document.title, window.location.pathname);
    await doPair(urlPin);
  } else if(token){
    await enterApp();
  }
  setInterval(()=>{ loadStatus(); if(token) loadJobs(); }, 4000);
})();
</script>
</body>
</html>
"""
