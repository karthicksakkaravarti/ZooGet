import { AppRegistry, View } from 'react-native';

import type { NativeCatalogProps } from './src/catalog/nativeCatalog';
import { CatalogBoundary } from './src/winter/CatalogBoundary';
import { WinterPreview } from './src/winter/WinterPreview';

type InternalCatalogProps = NativeCatalogProps & { winterPreview?: boolean };

function InternalCatalog({ winterPreview, ...snapshot }: InternalCatalogProps) {
  const Catalog = winterPreview === true ? WinterPreview : CatalogBoundary;
  return (
    <View nativeID="ZooGetInternalCatalog" style={{ flex: 1 }}>
      <Catalog key={snapshot.surfaceID} {...snapshot} />
    </View>
  );
}

AppRegistry.registerComponent('ZooGetCatalog', () => InternalCatalog);
