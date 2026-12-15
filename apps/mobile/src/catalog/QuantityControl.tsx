import { type Language } from '@zooget/core';
import { Pressable, StyleSheet, Text, View } from 'react-native';

import { copy } from '../copy';
import { tokens } from '../tokens';
import { type ChangeQuantity, maxQuantity, quantityActions } from './catalogModel';

export type QuantityControlProps = {
  productId: string;
  productName: string;
  language: Language;
  quantity: number;
  locked: boolean;
  onQuantityChange: ChangeQuantity;
};

export function QuantityControl({
  productId, productName, language, quantity, locked, onQuantityChange,
}: QuantityControlProps) {
  const t = copy[language];
  const { canAdd, canRemove } = quantityActions(quantity, locked);
  const countLabel = t.basketQuantity(productName, quantity);
  const blocked = locked ? t.basketLocked : quantity >= maxQuantity ? t.quantityLimit : undefined;
  const add = () => { if (canAdd) onQuantityChange(productId, 1); };

  if (quantity === 0) {
    return (
      <Pressable
        testID={'add-' + productId}
        accessibilityRole="button"
        accessibilityLanguage={language}
        accessibilityLabel={[t.add, productName].join(' ')}
        accessibilityHint={blocked}
        accessibilityState={{ disabled: !canAdd }}
        disabled={!canAdd}
        onPress={add}
        style={({ pressed }) => [styles.add, pressed && styles.pressed, !canAdd && styles.disabled]}
      >
        <Text style={[styles.addText, !canAdd && styles.muted]}>{t.add}</Text>
      </Pressable>
    );
  }

  return (
    <View style={[styles.stepper, locked && styles.disabled]}>
      <Pressable
        testID={'remove-' + productId}
        accessibilityRole="button"
        accessibilityLanguage={language}
        accessibilityLabel={t.removeOne(productName)}
        accessibilityValue={{ text: String(quantity) }}
        accessibilityHint={locked ? t.basketLocked : undefined}
        accessibilityState={{ disabled: !canRemove }}
        disabled={!canRemove}
        onPress={() => { if (canRemove) onQuantityChange(productId, -1); }}
        style={({ pressed }) => [styles.step, pressed && styles.pressed, !canRemove && styles.disabled]}
      >
        <Text allowFontScaling={false} style={[styles.symbol, !canRemove && styles.muted]}>−</Text>
      </Pressable>
      <Text
        testID={'quantity-' + productId}
        accessibilityLanguage={language}
        accessibilityLiveRegion="polite"
        accessibilityLabel={countLabel}
        style={styles.count}
      >
        {quantity}
      </Text>
      <Pressable
        testID={'add-' + productId}
        accessibilityRole="button"
        accessibilityLanguage={language}
        accessibilityLabel={t.addOne(productName)}
        accessibilityValue={{ text: String(quantity) }}
        accessibilityHint={blocked}
        accessibilityState={{ disabled: !canAdd }}
        disabled={!canAdd}
        onPress={add}
        style={({ pressed }) => [styles.step, pressed && styles.pressed, !canAdd && styles.disabled]}
      >
        <Text allowFontScaling={false} style={[styles.symbol, !canAdd && styles.muted]}>+</Text>
      </Pressable>
    </View>
  );
}

const { colors, radius, space, touchTarget, typography } = tokens;
const styles = StyleSheet.create({
  add: {
    minHeight: touchTarget, alignItems: 'center', justifyContent: 'center', borderRadius: radius.button,
    backgroundColor: colors.accent, paddingHorizontal: space.md, paddingVertical: space.sm,
  },
  addText: { ...typography.action, color: colors.ink, textAlign: 'center' },
  stepper: {
    flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between',
    borderRadius: radius.button, backgroundColor: colors.pale,
  },
  step: {
    minHeight: touchTarget, minWidth: touchTarget, justifyContent: 'center', alignItems: 'center',
    backgroundColor: colors.accent, borderRadius: radius.button,
  },
  symbol: { ...typography.symbol, color: colors.ink },
  count: { ...typography.count, color: colors.ink, textAlign: 'center', flex: 1, paddingVertical: space.xs },
  pressed: { backgroundColor: colors.pale },
  disabled: { backgroundColor: colors.background },
  muted: { color: colors.muted },
});
