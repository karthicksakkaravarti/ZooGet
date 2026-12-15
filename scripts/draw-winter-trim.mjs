// Scalable trim for the simulator campaign. Products, copy and tap targets remain independent.
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';

const web = createRequire(new URL('../apps/web/package.json', import.meta.url));
const sharp = createRequire(web.resolve('next/package.json'))('sharp');
const out = new URL('../apps/mobile/assets/winter-preview/', import.meta.url);
async function render(name, h, markup) {
  const svg = `<svg xmlns="http://www.w3.org/2000/svg" width="1206" height="${h*3}" viewBox="0 0 402 ${h}">${markup}</svg>`;
  await sharp(Buffer.from(svg)).png().toFile(fileURLToPath(new URL(name + '.png', out)));
}
const seq = (n, fn) => Array.from({length:n},(_,i) => fn(i)).join('');
const stitch = 'stroke="#acdfff" stroke-width="1.15" stroke-linecap="round" stroke-dasharray="3.1 4.6" fill="none" opacity=".62"';
const wave = 'M-3 26 Q33 4 81 20 C144 44 171 -11 233 10 S317 28 353 20 Q379 13 406 22';
function star(x,y,r,c) {
  return `<g transform="translate(${x} ${y}) rotate(12) scale(${r/8})" stroke="${c}" stroke-width="1.45" stroke-linecap="round">
    ${seq(4,i=>`<path d="M0 -8V8" transform="rotate(${i*45})"/>`)}</g>`;
}
const loops = (x,r) => `<g transform="translate(${x},23) rotate(${r})">
  ${seq(4,i=>`<rect x="${-16+i*8}" y="${-10+(i===0||i===3?2:0)}" rx="4.75" width="9.5" height="${i===0||i===3?17:20}" fill="url(#knit)" />`)}
  </g>`;
await render('wave',88,`
  <defs>
    <linearGradient id="blue" x2="0" y2="1"><stop stop-color="#1264b9"/><stop offset="1" stop-color="#064992"/></linearGradient>
    <linearGradient id="knit"><stop stop-color="#dd8621"/><stop offset=".35" stop-color="#ffc54b"/><stop offset=".8" stop-color="#ffae2d"/><stop offset="1" stop-color="#ef9325"/></linearGradient>
  </defs>
  <rect width="402" height="88" fill="#3985d3" />
  <path d="${wave}V89H-3Z" transform="translate(0,-3)" fill="#287bc8"/>
  <path d="${wave}V89H-3Z" fill="url(#blue)"/>
  <path d="${wave}" transform="translate(0,5)" ${stitch}/>
  ${loops(107,10)}${loops(299,-9)}
  ${star(29,39,6,'#ffda77')}${star(62,52,9,'#fff1ce')}${star(21,71,4,'#85c6ff')}
  ${star(338,59,9,'#ffdc8b')}${star(377,39,6,'#fff1ce')}${star(363,74,4,'#85c6ff')}
  ${[[44,62],[75,38],[14,52],[352,46],[383,68],[319,74],[71,74]].map(([x,y])=>`<circle cx="${x}" cy="${y}" r="1.3" fill="#c0edff"/>`).join('')}
`);
const bottom = 'M-2 14 C43 9 98 21 139 19 S246 5 300 11 S370 22 404 18';
await render('fringe',38,`
  <defs><linearGradient id="tassel"><stop stop-color="#1966a8"/><stop offset=".35" stop-color="#09467a"/><stop offset=".65" stop-color="#2077b1"/><stop offset="1" stop-color="#043869"/></linearGradient></defs>
  <path d="${bottom} V-1H-2Z" fill="#064992"/>
  <path d="${bottom}" transform="translate(0,-4)" ${stitch}/>
  ${[13,13,14,16,18,19,19,18,16,14,12,11,10,11,13,15,17,19,19].map((y,i)=>`<g transform="translate(${10+i*21.2},${y-1}) rotate(${Math.sin(i*.7)*9})">
    <path d="M0 0v5" stroke="#124a77" stroke-width="1.5" />
    <path d="M0 4Q4 4 5.8 14Q0 17 -5.8 14 Q-4 4 0 4" fill="url(#tassel)"/>
    <path d="M-2.5 6H2.5" stroke="#81caff" stroke-width="1" stroke-linecap="round"/>
    <circle cy="3.1" r="1.95" fill="#19609c"/>
    </g>`).join('')}
`);
