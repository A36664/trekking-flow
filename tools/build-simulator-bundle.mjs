import { readFileSync, writeFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const rootDir = resolve(here, '..');

const moduleOrder = [
  'engine/src/geo-engine.js',
  'engine/src/gpx.js',
  'engine/src/packet-codec.js',
  'engine/src/identity.js',
  'engine/src/simulator.js',
];

function stripEsmSyntax(src) {
  return src
    .replace(/^\s*import\s+[\s\S]*?\s+from\s+['"][^'"]+['"];\s*$/gm, '')
    .replace(/^\s*export\s+(?=(const|let|var|function|class)\b)/gm, '');
}

const gpxXml = readFileSync(join(rootDir, 'tools/map-builder/tracks/ta-nang-sample.gpx'), 'utf8');
const engineCode = moduleOrder
  .map((rel) => `// --- ${rel} ---\n${stripEsmSyntax(readFileSync(join(rootDir, rel), 'utf8'))}`)
  .join('\n\n');

const htmlPath = join(rootDir, 'simulator/index.html');
const html = readFileSync(htmlPath, 'utf8');

const markerStart = '<!-- ENGINE_BUNDLE_START -->';
const markerEnd = '<!-- ENGINE_BUNDLE_END -->';

const bundleScript = `${markerStart}
<script>
window.__TREKKING_GPX_XML__ = ${JSON.stringify(gpxXml)};
window.__TREKKING_CORE__ = (() => {
${engineCode}
return {
  parseGpx,
  buildTrackMetrics,
  ALERT_CODE,
  createDeviceIdentity,
  createQrJoinPack,
  TrekkingSimulator,
};
})();
</script>
${markerEnd}`;

let updatedHtml;
if (html.includes(markerStart) && html.includes(markerEnd)) {
  const regex = new RegExp(`${markerStart}[\\s\\S]*?${markerEnd}`);
  updatedHtml = html.replace(regex, bundleScript);
} else {
  updatedHtml = html.replace('<script type="module">', `${bundleScript}\n<script>`);
}

// Replace module imports with bundled global when building standalone script
updatedHtml = updatedHtml.replace(
  /import\s+\{[^}]+\}\s+from\s+['"]\.\.\/engine\/src\/[^'"]+['"];\s*/g,
  '',
);
updatedHtml = updatedHtml.replace(
  /const gpxRes = await fetch\([^)]+\);\s*const track = parseGpx\(await gpxRes\.text\(\)\);/,
  `const { parseGpx, ALERT_CODE, createDeviceIdentity, createQrJoinPack, TrekkingSimulator } = window.__TREKKING_CORE__;\nconst track = parseGpx(window.__TREKKING_GPX_XML__);`,
);

writeFileSync(htmlPath, updatedHtml, 'utf8');
console.log(`Built standalone simulator bundle into ${htmlPath}`);
