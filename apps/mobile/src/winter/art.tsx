import { Image, PixelRatio, View } from 'react-native';

const icons = {
  all: require('../../assets/winter-preview/icons/all.png'),
  produce: require('../../assets/winter-preview/icons/produce.png'),
  pantry: require('../../assets/winter-preview/icons/pantry.png'),
  dairy: require('../../assets/winter-preview/icons/dairy.png'),
  household: require('../../assets/winter-preview/icons/household.png'),
  snacks: require('../../assets/winter-preview/icons/snacks.png'),
  bakery: require('../../assets/winter-preview/icons/bakery.png'),
  care: require('../../assets/winter-preview/icons/care.png'),
  search: require('../../assets/winter-preview/icons/search.png'),
  filter: require('../../assets/winter-preview/icons/filter.png'),
  chevron: require('../../assets/winter-preview/icons/chevron.png'),
};

export function Icon({ name, size = 22, color = '#fff' }: { name: keyof typeof icons; size?: number; color?: string }) {
  return <Image accessible={false} source={icons[name]} style={{ width: size, height: size, tintColor: color }} />;
}

// Source rectangles in the single transparent 1254px grocery atlas.
const bounds = {
  tea: [74, 27, 301, 383], produce: [423, 69, 402, 339], pantry: [832, 21, 373, 396],
  household: [53, 445, 324, 389], snacks: [426, 451, 383, 378], dairy: [841, 440, 389, 394],
  bakery: [12, 876, 409, 358], care: [448, 858, 365, 378], coffee: [866, 869, 329, 369],
} as const;
export type Artwork = keyof typeof bounds;
export function Groceries({ name, width, height }: { name: Artwork; width: number; height: number }) {
  const [x, y, w, h] = bounds[name];
  const scale = Math.min(width / w, height / h);
  const pt = (source: number) => PixelRatio.roundToNearestPixel(source * scale);
  return (
    <View pointerEvents="none" style={{ width: pt(w), height: pt(h), overflow: 'hidden' }}>
      <Image
        accessible={false}
        source={require('../../assets/winter-preview/market.png')}
        style={{ position: 'absolute', left: -pt(x), top: -pt(y), width: pt(1254), height: pt(1254) }}
      />
    </View>
  );
}
