import { AppRegistry } from 'react-native';

import { HomeBoundary, type HomeProps } from './src/home/HomeCatalog';
import { CatalogBoundary } from './src/winter/CatalogBoundary';

function ZooGetCatalog(props: HomeProps) {
  const Surface = props.homeLayout == null ? CatalogBoundary : HomeBoundary;
  return <Surface key={props.surfaceID} {...props} />;
}

AppRegistry.registerComponent('ZooGetCatalog', () => ZooGetCatalog);
