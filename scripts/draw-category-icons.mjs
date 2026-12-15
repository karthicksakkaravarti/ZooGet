// Regenerate the simulator category masks with Node 24 and the workspace's Next.js installation.
import { mkdir } from 'node:fs/promises';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';

const web = createRequire(new URL('../apps/web/package.json', import.meta.url));
const sharp = createRequire(web.resolve('next/package.json'))('sharp');
const directory = new URL('../apps/mobile/assets/winter-preview/icons/', import.meta.url);
const size = 96;

// All contours use a 24-point canvas. React Native supplies the tint at render time.
const icons = {
  all: `
    <path d="M8 9V6.2a4 4 0 1 1 8 0V9"/>
    <path fill="white" stroke="none" fill-rule="evenodd" d="
      M5.5 6.9h13a2 2 0 0 1 2 1.8l1 10.1a2.7 2.7 0 0 1-2.7 3H5.2a2.7 2.7 0 0 1-2.7-3l1-10.1a2 2 0 0 1 2-1.8Z
      M12 18c-1-.8-4.1-2.9-4.1-5a2.25 2.25 0 0 1 4.1-1.25A2.25 2.25 0 0 1 16.1 13c0 2.1-3.1 4.2-4.1 5Z"/>`,
  produce: `
    <path d="M12 8C4 4.3 1.5 11.3 4.8 18c1.7 3.4 3.5 4.4 5.7 3.5a4 4 0 0 1 3 0c2.2.9 4-.1 5.7-3.5C22.5 11.3 20 4.3 12 8Z"/>
    <path d="M9.5 3.4c1.6 1.2 2.3 2.5 2.5 4.6m.4-1.6c.4-3.2 2.4-4.8 6.4-4.6-.5 3-2.4 4.5-6.4 4.6ZM7 14c-.2-1.2.1-2.4 1.1-3"/>`,
  pantry: `
    <path d="M2.2 10.7h19.6c-.6 5.1-4.5 8.3-9.8 8.3s-9.2-3.2-9.8-8.3ZM4.3 10.6a3 3 0 0 1 2.5-3.8A3.2 3.2 0 0 1 11 4.5a3.5 3.5 0 0 1 5.8 1.6 4.1 4.1 0 0 1 3.1 4.5M9 8l.7-.5m4.1 0 .8.6M8.5 21.4h7"/>`,
  dairy: `
    <path d="M4.6 9.2 8.1 5h8.1l3.2 4.2v11.2a1.3 1.3 0 0 1-1.3 1.3H5.9a1.3 1.3 0 0 1-1.3-1.3ZM8.1 5V2.3h8.1V5M4.6 9.2H13l3.2-4.1M13 9.2v12.5"/>
    <path d="M8.8 12.4c-1 1.3-1.8 2.4-1.8 3.5a1.8 1.8 0 0 0 3.6 0c0-1.1-.8-2.2-1.8-3.5Z" fill="white" stroke="none"/>`,
  snacks: `
    <path d="M13.2 2.4a9.7 9.7 0 1 0 8.4 10.4 4 4 0 0 1-4.1-4.7 4.3 4.3 0 0 1-4.3-5.7Z"/>
    <g fill="white" stroke="none">
      <circle cx="8" cy="8.4" r="1.45"/><circle cx="12.5" cy="12.5" r="1.2"/>
      <circle cx="7.7" cy="15.3" r="1.15"/><circle cx="15.7" cy="16.8" r="1.3"/>
      <circle cx="19.1" cy="4.5" r="1.3"/><circle cx="21.8" cy="8.4" r=".9"/>
    </g>`,
  household: `
    <path d="M7.6 3.2c2.4-1.3 5.1-1.4 9.9-1v3h-2.7l-1.7 3.2H8.9V6.5L7.6 5ZM15 5.3c.4 2.2 1.2 3.2 2.6 4M20.1 3.3l1.7-.7m-1.7 2.9 1.7.8"/>
    <path d="M9 8.4h4.1v2.1c0 2.4 3.3 3 3.3 6.2v3.5a1.5 1.5 0 0 1-1.5 1.5H5.5a1.5 1.5 0 0 1-1.4-1.9l1.5-6c.6-2.4 2.8-2.5 3.4-5.4ZM5.6 14.6h5.8l1.1 3.5H4.7"/>`,
  bakery: `
    <path d="M9.6 4.2c1.6-.6 3.2-.6 4.8 0 1.1.4 1.7 1.5 1.4 2.7L13.9 14a2 2 0 0 1-3.8 0L8.2 6.9c-.3-1.2.3-2.3 1.4-2.7Z"/>
    <path d="M8.2 6.9C5.6 7.4 3.7 9 3.6 11c-.1 1.3 2.4 2.9 6.5 3.3m5.7-7.4c2.6.5 4.5 2.1 4.6 4.1.1 1.3-2.4 2.9-6.5 3.3"/>
    <path d="M4 12c-2.6 2.4-2.2 5.9-1.2 7.5.6.9 1.2.8 1.9.1l4.7-5.2M20 12c2.6 2.4 2.2 5.9 1.2 7.5-.6.9-1.2.8-1.9.1l-4.7-5.2"/>`,
  care: `
    <path d="M8.6 2.1h8.3q1.6 0 2.8 1.6M12 2.1v3.3M9.5 8.5V5.4h5v3.1M5.8 13H18m-12.2 5H18"/>
    <rect x="5.8" y="8.5" width="12.4" height="13.3" rx="3.3"/>`,
  search: '<circle cx="10.3" cy="10.3" r="7.5"/><path d="m15.8 15.8 5.6 5.6"/>',
  heart: '<path d="M12 21.1C9.2 18.9 2.1 14 2.1 8.7a5.5 5.5 0 0 1 9.9-3.3 5.5 5.5 0 0 1 9.9 3.3c0 5.3-7.1 10.2-9.9 12.4Z"/>',
  profile: `
    <g stroke="none" fill="white">
      <circle cx="12" cy="6.8" r="4.8"/>
      <path d="M3 20.1c0-4.2 4.4-6.9 9-6.9s9 2.7 9 6.9a1.7 1.7 0 0 1-1.7 1.7H4.7A1.7 1.7 0 0 1 3 20.1Z"/>
    </g>`,
  location: `
    <path d="M12 22C10.6 20.7 4.2 14.3 4.2 9.8a7.8 7.8 0 1 1 15.6 0c0 4.5-6.4 10.9-7.8 12.2Z"/>
    <circle cx="12" cy="9.7" r="2.8"/>`,
  chevron: '<path d="m9 5.5 6.5 6.5L9 18.5"/>',
  filter: `
    <path d="M2.5 7h3.4m5.2 0h10.4m0 10h-3.4m-5.2 0H2.5"/>
    <circle cx="8.5" cy="7" r="2.6"/><circle cx="15.5" cy="17" r="2.6"/>`,
};

await mkdir(directory, { recursive: true });
for (const [name, paths] of Object.entries(icons)) {
  const svg = `<svg xmlns="http://www.w3.org/2000/svg" width="${size}" height="${size}" viewBox="0 0 24 24"
    fill="none" stroke="white" stroke-width="1.65" stroke-linecap="round" stroke-linejoin="round">${paths}</svg>`;
  await sharp(Buffer.from(svg)).png().toFile(fileURLToPath(new URL(`${name}.png`, directory)));
}
