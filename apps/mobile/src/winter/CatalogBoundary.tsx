import { Component, type ComponentType, useLayoutEffect, useRef, useState } from 'react';
import { NativeModules, ScrollView, StyleSheet } from 'react-native';

import { ProductSection } from '../catalog/ProductSection';
import { bindNativeCatalog, type NativeCatalogEvents, type NativeCatalogProps } from '../catalog/nativeCatalog';
import { copy } from '../copy';
import { tokens } from '../tokens';

export function useCatalogBinding(props: NativeCatalogProps) {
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

  return {
    refresh: binding.refresh && send(binding.refresh),
    change: send(binding.change),
    favourite: binding.favourite && send(binding.favourite),
    details: binding.details && send(binding.details),
  };
}

function CatalogContent(props: NativeCatalogProps) {
  const binding = useCatalogBinding(props);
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
        onQuantityChange={binding.change}
        favouriteIDs={props.favouriteIDs}
        onFavourite={binding.favourite}
        onDetails={binding.details}
      />
    </ScrollView>
  );
}

// Entry points register their own component. This module does not register or import a campaign.
export function withCatalogBoundary(Content: ComponentType<NativeCatalogProps>) {
  return class CatalogBoundary extends Component<NativeCatalogProps, { failed: boolean }> {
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
      return this.state.failed ? null : <Content {...this.props} />;
    }
  };
}

export const CatalogBoundary = withCatalogBoundary(CatalogContent);

const styles = StyleSheet.create({
  surface: { flex: 1, backgroundColor: tokens.colors.background },
  content: { paddingHorizontal: tokens.space.lg, paddingVertical: tokens.space.md },
});
