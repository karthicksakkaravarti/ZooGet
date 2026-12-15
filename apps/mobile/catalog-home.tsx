import { AppRegistry } from 'react-native';
import type { StoreDesign } from '@zooget/core/store-design';

import { HomeBoundary, type HomeProps } from './src/home/HomeCatalog';
import { DesignBoundary } from './src/home/DesignCatalog';
import { CatalogBoundary } from './src/winter/CatalogBoundary';

function ZooGetCatalog(props: Omit<HomeProps, 'homeLayout'> & { homeLayout?: HomeProps['homeLayout'] | StoreDesign; homeRevision?: number }) {
  const Surface = props.homeLayout == null ? CatalogBoundary : props.homeLayout.schema === 2 ? DesignBoundary : HomeBoundary;
  return <Surface key={props.surfaceID} {...props} />;
}

AppRegistry.registerComponent('ZooGetCatalog', () => ZooGetCatalog);
