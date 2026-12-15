import { Component, useLayoutEffect, useRef, useState } from 'react';
import { AppRegistry, NativeModules, ScrollView, StyleSheet } from 'react-native';

import { ProductSection } from './src/catalog/ProductSection';
import { bindNativeCatalog, type NativeCatalogEvents, type NativeCatalogProps } from './src/catalog/nativeCatalog';
import { copy } from './src/copy';
import { tokens } from './src/tokens';

function CatalogContent(props: NativeCatalogProps) {
  const [bridgeFailed, setBridgeFailed] = useState(false);
  const committed = useRef<Pick<NativeCatalogProps, 'surfaceID' | 'revision'> | null>(null);
  const events = NativeModules.ZooGetCatalogEvents as NativeCatalogEvents | undefined;
  const binding = bindNativeCatalog(props, events, () =>
    committed.current?.surfaceID === props.surfaceID && committed.current.revision === props.revision);

  // Signal only after React commits this revision. Quantity changes always wait for new native props.
  useLayoutEffect(() => {
    const { surfaceID, revision } = props;
    if (committed.current?.surfaceID === surfaceID && committed.current.revision === revision) return;
    binding.ready();
    committed.current = { surfaceID, revision };
  }, [binding, props.surfaceID, props.revision]);
  useLayoutEffect(() => () => { committed.current = null; }, []);
  if (bridgeFailed) throw new Error('Catalog update unavailable');

  // React error boundaries do not catch exceptions from press handlers.
  function send<Args extends unknown[]>(action: (...args: Args) => void) {
    return (...args: Args) => {
      try { action(...args); }
      catch { setBridgeFailed(true); }
    };
  }

  return (
    <ScrollView
      testID="embedded-catalog"
      contentInsetAdjustmentBehavior="never"
      keyboardShouldPersistTaps="handled"
      style={styles.surface}
      contentContainerStyle={styles.content}
    >
      <ProductSection
        products={props.products}
        language={props.language}
        quantities={props.quantities}
        locked={props.locked}
        allowSampleArt={props.allowSampleArt}
        emptyMessage={copy[props.language].emptyCatalog}
        onQuantityChange={send(binding.change)}
        favouriteIDs={props.favouriteIDs}
        onFavourite={binding.favourite && send(binding.favourite)}
        onDetails={binding.details && send(binding.details)}
      />
    </ScrollView>
  );
}

class CatalogBoundary extends Component<NativeCatalogProps, { failed: boolean }> {
  state = { failed: false };

  static getDerivedStateFromError() {
    return { failed: true };
  }

  componentDidCatch() {
    try {
      NativeModules.ZooGetCatalogEvents?.failed(this.props.surfaceID);
    } catch {
      // If the bridge itself is missing, leave the native host's readiness timeout in control.
    }
  }

  render() {
    return this.state.failed ? null : <CatalogContent {...this.props} />;
  }
}

const styles = StyleSheet.create({
  surface: { flex: 1, backgroundColor: tokens.colors.background },
  content: { paddingHorizontal: tokens.space.lg, paddingVertical: tokens.space.md },
});

AppRegistry.registerComponent('ZooGetCatalog', () => CatalogBoundary);
