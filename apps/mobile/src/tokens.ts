import { brandColors, type Language } from '@zooget/core';
import type { TextStyle } from 'react-native';

export const tokens = {
  colors: {
    background: brandColors.cream,
    surface: brandColors.paper,
    ink: brandColors.navy,
    muted: brandColors.muted,
    accent: brandColors.marigold,
    pale: brandColors.goldWash,
    border: brandColors.line,
    inputBorder: '#8E826E',
    alert: '#8F3827',
  },
  space: { xxs: 2, xs: 4, sm: 8, md: 12, lg: 16, page: 18, xl: 24 },
  radius: { button: 12, media: 14, card: 20 },
  touchTarget: 48,
  typography: {
    label: { fontSize: 13, fontWeight: '700' },
    caption: { fontSize: 13, fontWeight: '500' },
    body: { fontSize: 15, fontWeight: '400' },
    name: { fontSize: 16, fontWeight: '700' },
    action: { fontSize: 15, fontWeight: '800' },
    price: { fontSize: 19, fontWeight: '800', fontVariant: ['tabular-nums'] },
    count: { fontSize: 17, fontWeight: '800', fontVariant: ['tabular-nums'] },
    symbol: { fontSize: 23, fontWeight: '600' },
  } satisfies Record<string, TextStyle>,
  catalog: {
    minCardWidth: { en: 154, ta: 166 } satisfies Record<Language, number>,
    maxColumns: 3,
    singleColumnFontScale: 1.35,
    mediaHeight: 116,
    categoryArtSize: 70,
  },
} as const;

export type DesignTokens = typeof tokens;

// Measure the host, which may be a narrow panel even on a large screen.
export function catalogLayout(width: number, fontScale: number, language: Language) {
  const { catalog, space } = tokens;
  const gap = space.md;
  const minimum = Math.ceil(catalog.minCardWidth[language] * Math.max(1, fontScale));
  const available = Math.floor((width + gap) / (minimum + gap));
  const columns = fontScale >= catalog.singleColumnFontScale ? 1 : Math.max(1, Math.min(catalog.maxColumns, available));
  const cardWidth = columns === 1 ? '100%' as const : Math.floor((width - (columns - 1) * gap) / columns);
  return { columns, cardWidth, gap };
}
