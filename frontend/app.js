/* Kasungu Health Access - frontend (Leaflet)
 *
 * The browser does NO spatial analysis. Every number and shape comes from the
 * Flask API, which calls PostGIS functions. This file only draws the results.
 */
'use strict';

const API = '/api';
const TYPE_COLORS = {
  'Hospital': '#b91c1c', 'Health Centre': '#1d6fd8', 'Dispensary': '#7c3aed',
  'Clinic': '#d97706', 'Other': '#64748b'
};
const SERVED = '#475569';      // grey village dots
const UNDERSERVED = '#c62828'; // red village dots

// ---------- small helpers ---------------------------------------------------
const $ = (id) => document.getElementById(id);
const fmt = (n) => (n === null || n === undefined) ? '–' : Number(n).toLocaleString('en-GB');
const km = (m) => (m === null || m === undefined) ? '–' : (m / 1000).toFixed(1) + ' km';
const esc = (s) => String(s ?? '').replace(/[&<>"']/g, (c) =>
  ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));

async function getJSON(url, options) {
  const res = await fetch(url, options);
  const data = await res.json().catch(() => ({}));
  if (!res.ok) throw new Error(data.error || `Request failed (${res.status})`);
  return data;
}

function setStatus(el, text, kind) {
  el.textContent = text;
  el.className = 'status' + (kind ? ' ' + kind : '');
}

// ---------- current settings ------------------------------------------------
function distanceM() { return Math.round(parseFloat($('distance').value) * 1000); }
function selectedTypes() {
  return [...document.querySelectorAll('#typeFilter input:checked')].map((i) => i.value);
}
function query(extra = {}) {
  const p = new URLSearchParams({ distance: distanceM(), ...extra });
  const types = selectedTypes();
  if (types.length < 4) p.set('type', types.join(','));
  return p.toString();
}

// ---------- map and basemaps (F1) -------------------------------------------
const map = L.map('map', { preferCanvas: true, zoomControl: true }).setView([-13.0, 33.45], 9);

const basemaps = {
  'Light grey (Esri)': L.tileLayer('https://server.arcgisonline.com/ArcGIS/rest/services/Canvas/World_Light_Gray_Base/MapServer/tile/{z}/{y}/{x}', {
    maxZoom: 16, attribution: 'Tiles &copy; Esri, HERE, Garmin, &copy; OpenStreetMap contributors' }),
  'OpenStreetMap': L.tileLayer('https://tile.openstreetmap.org/{z}/{x}/{y}.png', {
    maxZoom: 19, attribution: '&copy; OpenStreetMap contributors' }),
  'Satellite (Esri)': L.tileLayer('https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}', {
    maxZoom: 19, attribution: 'Imagery &copy; Esri' })
};
basemaps['Light grey (Esri)'].addTo(map);

// Panes control drawing order: buffers under villages under facilities
map.createPane('buffers').style.zIndex = 390;
map.createPane('villages').style.zIndex = 410;
map.createPane('facilities').style.zIndex = 430;

const layers = {
  boundary: L.geoJSON(null, { style: { color: '#1f2933', weight: 2.5, fill: false }, interactive: false }),
  tas: L.geoJSON(null, {
    style: { color: '#94a3b8', weight: 1, dashArray: '3 3', fillOpacity: 0 },
    onEachFeature: (f, l) => l.bindTooltip(esc(f.properties.name), { sticky: true })
  }),
  buffers: L.geoJSON(null, {
    pane: 'buffers',
    style: { color: '#1d6fd8', weight: 1, fillColor: '#1d6fd8', fillOpacity: 0.12 },
    interactive: false
  }),
  villages: L.geoJSON(null, {
    pane: 'villages',
    pointToLayer: (f, ll) => L.circleMarker(ll, {
      pane: 'villages', radius: villageRadius(f.properties.population) * 0.7,
      color: SERVED, weight: 0, fillColor: SERVED, fillOpacity: 0.3
    }),
    onEachFeature: (f, l) => l.on('click', () => { clickedVillage = f.properties; })
  }),
  underserved: L.geoJSON(null, {
    pane: 'villages',
    pointToLayer: (f, ll) => L.circleMarker(ll, {
      pane: 'villages', radius: villageRadius(f.properties.population),
      color: '#7f1d1d', weight: 0, fillColor: UNDERSERVED, fillOpacity: 0.7
    }),
    onEachFeature: (f, l) => l.on('click', () => { clickedVillage = f.properties; })
  }),
  facilities: L.geoJSON(null, {
    pane: 'facilities',
    pointToLayer: (f, ll) => {
      const p = f.properties, c = TYPE_COLORS[p.type] || TYPE_COLORS.Other;
      return L.circleMarker(ll, {
        pane: 'facilities', radius: p.type === 'Hospital' ? 9 : 7,
        color: p.in_district ? '#fff' : c, weight: 2,
        fillColor: p.in_district ? c : '#fff', fillOpacity: 1
      });
    },
    onEachFeature: (f, l) => {
      const p = f.properties;
      l.bindPopup(`<h3>${esc(p.name)}</h3>${esc(p.type)} · ${esc(p.ownership)}<br>
        TA: ${esc(p.ta)}${p.in_district ? '' : '<br><em>Just outside Kasungu (still counted, people cross the border)</em>'}`);
      l.on('click', (e) => L.DomEvent.stopPropagation(e));
    }
  }),
  sites: L.layerGroup(),
  reports: L.layerGroup(),
  nearest: L.layerGroup()
};

layers.boundary.addTo(map);
layers.buffers.addTo(map);
layers.villages.addTo(map);
layers.underserved.addTo(map);
layers.facilities.addTo(map);
layers.sites.addTo(map);
layers.reports.addTo(map);
layers.nearest.addTo(map);

// Layer toggle (F4)
L.control.layers(basemaps, {
  'District boundary': layers.boundary,
  'Traditional Authorities': layers.tas,
  'Health facilities': layers.facilities,
  'Catchment buffers': layers.buffers,
  'All settlements (grey)': layers.villages,
  'Underserved settlements (red)': layers.underserved,
  'Suggested new sites': layers.sites,
  'User reports': layers.reports
}, { collapsed: window.innerWidth < 800 }).addTo(map);
L.control.scale({ imperial: false }).addTo(map);

// Legend (F4)
const legend = L.control({ position: 'bottomright' });
legend.onAdd = () => {
  const d = L.DomUtil.create('div', 'legend' + (window.innerWidth < 800 ? ' collapsed' : ''));
  L.DomEvent.disableClickPropagation(d);
  d.addEventListener('click', (e) => { if (e.target.closest('.legend-title')) d.classList.toggle('collapsed'); });
  const fac = Object.entries(TYPE_COLORS).filter(([t]) => t !== 'Other').map(([t, c]) =>
    `<div class="row"><span class="sw" style="background:${c};border:2px solid #fff;box-shadow:0 0 0 1px ${c}"></span>${t}</div>`).join('');
  d.innerHTML = `<strong class="legend-title" title="Show / hide">Legend ▾</strong><div class="legend-body">${fac}
    <div class="row"><span class="sw" style="background:#fff;border:2px solid #1d6fd8"></span>Facility outside Kasungu</div>
    <div class="row"><span class="sw" style="background:${UNDERSERVED}"></span>Underserved settlement</div>
    <div class="row"><span class="sw" style="background:${SERVED};opacity:.6"></span>Served settlement</div>
    <div class="row"><span class="sq" style="background:rgba(29,111,216,.18);border:1px solid #1d6fd8"></span>Catchment buffer</div>
    <div class="row"><span class="sw" style="background:#f59e0b"></span>Suggested new site</div>
    <div class="row"><span class="sq" style="background:#7c3aed;border-radius:2px"></span>User report</div></div>`;
  return d;
};
legend.addTo(map);

function villageRadius(pop) { return Math.max(1.5, Math.min(8, 1 + Math.sqrt(pop || 0) / 16)); }

// ---------- loading the base layers (F1-F3) ----------------------------------
let clickedVillage = null;
let facilitiesData = null;

async function loadBaseLayers() {
  const [boundary, tas, villages] = await Promise.all([
    getJSON(`${API}/boundary`), getJSON(`${API}/tas`), getJSON(`${API}/villages`)
  ]);
  layers.boundary.addData(boundary);
  layers.tas.addData(tas);
  layers.villages.addData(villages);
  map.fitBounds(layers.boundary.getBounds(), { padding: [10, 10] });
}

async function loadFacilities() {
  // Map shows only the selected types (F10)
  const types = selectedTypes();
  const q = types.length < 4 ? '?type=' + encodeURIComponent(types.join(',')) : '';
  facilitiesData = types.length ? await getJSON(`${API}/facilities${q}`) : { features: [] };
  layers.facilities.clearLayers().addData(facilitiesData);
  const sel = $('rFacility');
  const keep = sel.value;
  sel.innerHTML = '<option value="">None</option>' + facilitiesData.features
    .map((f) => `<option value="${f.properties.id}">${esc(f.properties.name)}</option>`).join('');
  sel.value = keep;
}

// ---------- the analysis: buffers + underserved + stats (F6-F8) -------------
let runId = 0;
async function runAnalysis() {
  const id = ++runId;
  const status = $('status');
  if (!selectedTypes().length) {
    setStatus(status, 'Select at least one facility type.', 'error');
    return;
  }
  setStatus(status, 'Running PostGIS analysis…');
  const t0 = performance.now();
  try {
    const q = query();
    const [buffers, underserved, stats] = await Promise.all([
      getJSON(`${API}/buffers?${q}${$('dissolve').checked ? '&dissolve=true' : ''}`),
      getJSON(`${API}/underserved?${q}`),
      getJSON(`${API}/stats?${q}`),
      loadFacilities()
    ]);
    if (id !== runId) return; // a newer run started meanwhile
    layers.buffers.clearLayers().addData(buffers);
    layers.underserved.clearLayers().addData(underserved);
    showStats(stats);
    updateDownloads();
    layers.sites.clearLayers(); $('bestSites').innerHTML = '';
    setStatus(status, `Done in ${((performance.now() - t0) / 1000).toFixed(1)} s · ${fmt(underserved.features.length)} underserved settlements`, 'ok');
  } catch (err) {
    if (id === runId) setStatus(status, err.message, 'error');
  }
}

function showStats({ summary: s, by_ta }) {
  $('summaryFor').textContent = `at ${km(s.distance_m)}`;
  $('sFacilities').textContent = fmt(s.facilities_in_district);
  $('sBorder').textContent = `(+${s.facilities_near_border} just outside)`;
  $('sPctServed').textContent = (s.pct_population_served ?? 0) + '%';
  $('sUnderPop').textContent = fmt(s.population_underserved);
  $('sUnderVil').textContent = fmt(s.villages_underserved);
  $('sVilTotal').textContent = `of ${fmt(s.villages_total)}`;
  $('sAvgDist').textContent = km(s.avg_distance_m_weighted);
  $('sArea').textContent = (s.pct_area_covered ?? 0) + '%';
  $('sFarthest').textContent = s.farthest_village
    ? `Farthest settlement: ${s.farthest_village} (${s.farthest_village_ta}), ${km(s.farthest_distance_m)} from the nearest facility. Population total: ${fmt(s.population_total)} (NSO 2023).`
    : '';

  const max = Math.max(1, ...by_ta.map((r) => r.underserved_population));
  $('taTable').querySelector('tbody').innerHTML = by_ta.map((r) => `
    <tr class="clickable" data-ta="${esc(r.ta)}">
      <td>${esc(r.ta)}<div class="bar" style="width:${(100 * r.underserved_population / max).toFixed(0)}%"></div></td>
      <td class="r">${fmt(r.underserved_population)}</td>
      <td class="r">${r.pct_underserved ?? 0}%</td>
    </tr>`).join('');
}

// Click a TA row -> zoom to it
$('taTable').addEventListener('click', (e) => {
  const tr = e.target.closest('tr[data-ta]');
  if (!tr) return;
  layers.tas.eachLayer((l) => {
    if (l.feature.properties.name === tr.dataset.ta) {
      if (!map.hasLayer(layers.tas)) layers.tas.addTo(map);
      map.fitBounds(l.getBounds());
      l.setStyle({ color: '#1d6fd8', weight: 3, dashArray: null });
      setTimeout(() => layers.tas.resetStyle(l), 2500);
    }
  });
});

function updateDownloads() {
  const q = query();
  $('dlCsv').href = `${API}/underserved?${q}&format=csv`;
  $('dlGeo').href = `${API}/underserved?${q}&format=download`;
  $('dlAll').href = `${API}/village-access?${q}`;
}

// ---------- controls ---------------------------------------------------------
let debounce;
function onDistanceChange() {
  $('distanceLabel').textContent = parseFloat($('distance').value).toFixed(1) + ' km';
  document.querySelectorAll('.chip').forEach((c) =>
    c.classList.toggle('active', parseFloat(c.dataset.km) === parseFloat($('distance').value)));
  clearTimeout(debounce);
  debounce = setTimeout(runAnalysis, 350);
}
$('distance').addEventListener('input', onDistanceChange);
document.querySelectorAll('.chip').forEach((c) => c.addEventListener('click', () => {
  $('distance').value = c.dataset.km;
  onDistanceChange();
}));
$('typeFilter').addEventListener('change', runAnalysis);
$('dissolve').addEventListener('change', runAnalysis);

// ---------- click on the map: nearest facility OR place a report ------------
let mode = 'nearest';
let reportMarker = null;

document.querySelectorAll('.tab').forEach((t) => t.addEventListener('click', () => {
  mode = t.dataset.mode;
  document.querySelectorAll('.tab').forEach((x) => x.classList.toggle('active', x === t));
  $('nearestBox').classList.toggle('hidden', mode !== 'nearest');
  $('reportForm').classList.toggle('hidden', mode !== 'report');
  map.getContainer().style.cursor = 'crosshair';
}));
map.getContainer().style.cursor = 'crosshair';

map.on('click', (e) => {
  const village = clickedVillage; clickedVillage = null;
  if (mode === 'nearest') findNearest(e.latlng, village);
  else placeReport(e.latlng);
});

async function findNearest(latlng, village) {
  const types = selectedTypes();
  if (!types.length) return;
  const p = new URLSearchParams({ lat: latlng.lat.toFixed(6), lng: latlng.lng.toFixed(6), k: 3 });
  if (types.length < 4) p.set('type', types.join(','));
  try {
    const data = await getJSON(`${API}/nearest?${p}`);
    const n = data.nearest;
    layers.nearest.clearLayers();
    L.polyline([latlng, [n.lat, n.lng]], { color: '#111', weight: 2, dashArray: '6 6' }).addTo(layers.nearest);
    L.circleMarker(latlng, { radius: 5, color: '#111', fillColor: '#fff', fillOpacity: 1, weight: 2 })
      .addTo(layers.nearest)
      .bindPopup(`${village ? `<h3>${esc(village.name)}</h3>Population ≈ ${fmt(village.population)}<br>` : ''}
        Nearest: <strong>${esc(n.name)}</strong><br>${km(n.distance_m)} straight line (≈ ${n.walk_minutes} min walk)`)
      .openPopup();
    const served = n.distance_m <= distanceM();
    $('nearestResult').innerHTML = `
      <div class="result">
        ${village ? `<div><strong>${esc(village.name)}</strong> · ≈ ${fmt(village.population)} people</div>` : ''}
        <div>Nearest facility: <strong>${esc(n.name)}</strong> (${esc(n.type)})</div>
        <div class="big">${km(n.distance_m)}</div>
        <div>≈ ${n.walk_minutes} minutes walking at 5 km/h ·
          <span style="color:${served ? 'var(--good)' : 'var(--bad)'}">${served ? 'within' : 'outside'} the ${km(distanceM())} catchment</span></div>
        <div class="muted" style="margin-top:4px">Next nearest: ${data.results.slice(1).map((r) => `${esc(r.name)} (${km(r.distance_m)})`).join(', ')}</div>
      </div>`;
  } catch (err) {
    $('nearestResult').innerHTML = `<p class="status error">${esc(err.message)}</p>`;
  }
}

// ---------- reports (F9) -----------------------------------------------------
function placeReport(latlng) {
  if (reportMarker) reportMarker.setLatLng(latlng);
  else {
    reportMarker = L.marker(latlng, { draggable: true }).addTo(map);
    reportMarker.on('dragend', () => onReportMoved(reportMarker.getLatLng()));
  }
  onReportMoved(latlng);
}

async function onReportMoved(latlng) {
  $('rCoords').textContent = `Location: ${latlng.lat.toFixed(5)}, ${latlng.lng.toFixed(5)}`;
  // For a facility problem, pre-select the nearest facility for convenience
  if ($('rType').value === 'facility_problem') {
    try {
      const n = (await getJSON(`${API}/nearest?lat=${latlng.lat}&lng=${latlng.lng}`)).nearest;
      $('rFacility').value = String(n.facility_id);
    } catch (_) { /* outside the area: the API will explain on submit */ }
  }
  updateImpact();
}

async function updateImpact() {
  const box = $('impactBox');
  if (!reportMarker || $('rType').value !== 'suggested_facility') { box.classList.add('hidden'); return; }
  const ll = reportMarker.getLatLng();
  try {
    const r = await getJSON(`${API}/impact?${query({ lat: ll.lat, lng: ll.lng })}`);
    box.innerHTML = `A facility here would bring <strong>${fmt(r.population_gained)}</strong> currently underserved people
      (${fmt(r.villages_gained)} settlements) within ${km(r.distance_m)}.`;
    box.classList.remove('hidden');
  } catch (err) { box.classList.add('hidden'); }
}
$('rType').addEventListener('change', updateImpact);

$('reportForm').addEventListener('submit', async (e) => {
  e.preventDefault();
  const st = $('rStatus');
  if (!reportMarker) return setStatus(st, 'Click the map first to set the location.', 'error');
  const desc = $('rDesc').value.trim();
  if (desc.length < 3) return setStatus(st, 'Please write a short description.', 'error');
  const ll = reportMarker.getLatLng();
  $('rSubmit').disabled = true;
  try {
    const r = await getJSON(`${API}/reports`, {
      method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        lat: ll.lat, lng: ll.lng, report_type: $('rType').value,
        facility_id: $('rFacility').value || null, description: desc, reporter: $('rName').value.trim()
      })
    });
    setStatus(st, `Saved as report #${r.report.id} in the reports table.`, 'ok');
    $('rDesc').value = '';
    map.removeLayer(reportMarker); reportMarker = null;
    $('rCoords').textContent = 'Location: not set. Click the map.';
    $('impactBox').classList.add('hidden');
    loadReports();
  } catch (err) {
    setStatus(st, err.message, 'error');
  } finally {
    $('rSubmit').disabled = false;
  }
});

const REPORT_LABELS = {
  suggested_facility: 'Suggested facility', facility_problem: 'Facility problem',
  data_error: 'Data error', other: 'Other'
};

async function loadReports() {
  const data = await getJSON(`${API}/reports`);
  layers.reports.clearLayers();
  $('reportCount').textContent = `(${data.features.length})`;
  $('reportList').innerHTML = data.features.length ? '' : '<li class="muted">No reports yet.</li>';
  data.features.forEach((f) => {
    const p = f.properties;
    const [lng, lat] = f.geometry.coordinates;
    const m = L.marker([lat, lng], {
      icon: L.divIcon({ className: 'report-icon', html: 'R', iconSize: [20, 20] })
    }).bindPopup(`<h3>Report #${p.id}</h3><span class="tag">${REPORT_LABELS[p.report_type]}</span><br>
      ${esc(p.description)}<br>${p.facility_name ? 'Facility: ' + esc(p.facility_name) + '<br>' : ''}
      <span class="muted">${esc(p.reporter || 'Anonymous')} · ${esc(p.created_at)}</span>`);
    layers.reports.addLayer(m);
    const li = document.createElement('li');
    li.innerHTML = `<span class="tag">${REPORT_LABELS[p.report_type]}</span> #${p.id} · ${esc(p.created_at)}<br>${esc(p.description)}`;
    li.addEventListener('click', () => { map.setView([lat, lng], 12); m.openPopup(); });
    $('reportList').appendChild(li);
  });
}

// ---------- best new sites ---------------------------------------------------
$('bestSitesBtn').addEventListener('click', async () => {
  const btn = $('bestSitesBtn');
  btn.disabled = true; btn.textContent = 'Searching…';
  try {
    const data = await getJSON(`${API}/best-sites?${query({ n: 5 })}`);
    layers.sites.clearLayers();
    let total = 0;
    $('bestSites').innerHTML = data.sites.map((s) => {
      total += s.population_covered;
      L.circle([s.lat, s.lng], { radius: data.distance_m, color: '#f59e0b', weight: 2, fillOpacity: 0.08, dashArray: '5 5', interactive: false })
        .addTo(layers.sites);
      L.marker([s.lat, s.lng], { icon: L.divIcon({ className: 'site-icon', html: s.pick, iconSize: [24, 24] }) })
        .bindPopup(`<h3>Suggested site ${s.pick}</h3>${esc(s.name)} (${esc(s.ta)})<br>
          Would serve <strong>${fmt(s.population_covered)}</strong> underserved people`)
        .addTo(layers.sites);
      return `<li data-lat="${s.lat}" data-lng="${s.lng}"><strong>${esc(s.name)}</strong> (${esc(s.ta)})<br>
        +${fmt(s.population_covered)} people · ${fmt(s.villages_covered)} settlements</li>`;
    }).join('') + (data.sites.length ? `<p class="note">Together: <strong>${fmt(total)}</strong> more people within ${km(data.distance_m)}.</p>` : '<p class="note">Nobody is underserved at this distance.</p>');
    if (data.sites.length) map.fitBounds(L.featureGroup(layers.sites.getLayers()).getBounds(), { padding: [30, 30] });
  } catch (err) {
    $('bestSites').innerHTML = `<p class="status error">${esc(err.message)}</p>`;
  } finally {
    btn.disabled = false; btn.textContent = 'Find 5 best new sites';
  }
});
$('bestSites').addEventListener('click', (e) => {
  const li = e.target.closest('li[data-lat]');
  if (li) map.setView([+li.dataset.lat, +li.dataset.lng], 11);
});

// ---------- shareable links --------------------------------------------------
// e.g.  /?d=8&types=Hospital&sites=1&near=-13.2,33.5
// d = distance in km, types = comma list, sites=1 runs the site search,
// near=lat,lng runs the nearest-facility search at that point.
function applyUrlParams() {
  const u = new URLSearchParams(location.search);
  if (u.has('d')) {
    $('distance').value = Math.min(20, Math.max(1, parseFloat(u.get('d')) || 5));
    onDistanceChange(); clearTimeout(debounce);
  }
  if (u.has('types')) {
    const wanted = u.get('types').split(',');
    document.querySelectorAll('#typeFilter input').forEach((i) => { i.checked = wanted.includes(i.value); });
  }
  if (u.get('dissolve') === '1') $('dissolve').checked = true;
  if (u.get('embed') === '1') {               // map only (used for the slide picture)
    document.body.classList.add('embed');
    map.invalidateSize();
  }
  return u;
}

// ---------- start ------------------------------------------------------------
(async function init() {
  const u = applyUrlParams();
  try {
    await loadBaseLayers();
    await Promise.all([runAnalysis(), loadReports()]);
    if (u.get('sites') === '1') $('bestSitesBtn').click();
    if (u.has('near')) {
      const [lat, lng] = u.get('near').split(',').map(Number);
      if (Number.isFinite(lat) && Number.isFinite(lng)) findNearest(L.latLng(lat, lng), null);
    }
  } catch (err) {
    setStatus($('status'), 'Could not reach the API: ' + err.message, 'error');
  }
})();
