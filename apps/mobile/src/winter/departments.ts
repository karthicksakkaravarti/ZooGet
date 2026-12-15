import type { CatalogProduct } from '@zooget/core';

// The expanded aisles and special offers are local merchandising examples for the simulator.
export const departments = {
  all: { en: 'All', ta: 'அனைத்தும்' },
  produce: { en: 'Fresh', ta: 'காய்கறி' },
  dairy: { en: 'Dairy', ta: 'பால்' },
  snacks: { en: 'Snacks', ta: 'தின்பண்டம்' },
  pantry: { en: 'Staples', ta: 'மளிகை' },
  household: { en: 'Home', ta: 'வீடு' },
  bakery: { en: 'Bakery', ta: 'பேக்கரி' },
  care: { en: 'Beauty', ta: 'பராமரிப்பு' },
};
export type Department = keyof typeof departments;
export const tabs = Object.keys(departments) as Department[];
export type Selection = Department | 'drinks';
export const names = {
  ...departments,
  produce: { en: 'Fruits & Veg', ta: 'பழம் & காய்கறி' },
  pantry: { en: 'Rice & Dals', ta: 'அரிசி & பருப்பு' },
  snacks: { en: 'Snacks & Treats', ta: 'தின்பண்டங்கள்' },
  household: { en: 'Home Care', ta: 'வீட்டுப் பொருட்கள்' },
  dairy: { en: 'Dairy & Butter', ta: 'பால் பொருட்கள்' },
  bakery: { en: 'Fresh Bakery', ta: 'பேக்கரி' },
  care: { en: 'Personal Care', ta: 'பராமரிப்பு' },
  drinks: { en: 'Tea & Coffee', ta: 'தேநீர் & காபி' },
};
export const saleTiles = ['produce', 'pantry', 'snacks', 'household'] as const;
export const frequent = ['bakery', 'care', 'drinks', 'dairy', 'produce', 'pantry'] as const;
const sections: Record<string, Selection> = {
  chips: 'snacks', cookies: 'snacks', milk: 'dairy', butter: 'dairy',
  coffee: 'drinks', tea: 'drinks', bread: 'bakery', croissant: 'bakery', shampoo: 'care', handwash: 'care',
};
export function aisle(product: CatalogProduct): Selection {
  return sections[product.slug ?? product.id] ?? product.category;
}
export function saving(product: CatalogProduct) {
  const mrp = product.printedMrpPaise ?? 0;
  return mrp > product.pricePaise ? Math.floor(((mrp - product.pricePaise) * 100) / mrp) : 0;
}
