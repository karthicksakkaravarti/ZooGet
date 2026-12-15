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
  appearance?: { accent: string; accentInk: string; radius: number; compact: boolean };
};

export function QuantityControl({
  productId, productName, language, quantity, locked, onQuantityChange, appearance,
}: QuantityControlProps) {
  const t = copy[language];
  const { canAdd, canRemove } = quantityActions(quantity, locked);
  const countLabel = t.basketQuantity(productName, quantity);
  const blocked = locked ? t.basketLocked : quantity >= maxQuantity ? t.quantityLimit : undefined;
  const add = () => { if (canAdd) onQuantityChange(productId, 1); };
  const compact = appearance?.compact;
  const tint = appearance && { color: appearance.accentInk };
  const corners = appearance && { borderRadius: Math.min(appearance.radius, 18) };
  const action = appearance && { backgroundColor: appearance.accent, ...corners };
  const feedback = appearance ? styles.pressedThemed : styles.pressed;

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
        style={({ pressed }) => [styles.add, action, compact && styles.compactAdd, pressed && feedback,
          !canAdd && styles.disabled]}
      >
        <Text style={[styles.addText, tint, !canAdd && styles.muted]}>{t.add}</Text>
      </Pressable>
    );
  }

  return (
    <View style={[styles.stepper, corners, compact && styles.compact, locked && styles.disabled]}>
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
        style={({ pressed }) => [styles.step, action, compact && styles.compactStep, pressed && feedback, !canRemove && styles.disabled]}
      >
        <Text allowFontScaling={false} style={[styles.symbol, tint, !canRemove && styles.muted]}>−</Text>
      </Pressable>
      <Text
        testID={'quantity-' + productId}
        accessibilityLanguage={language}
        accessibilityLiveRegion="polite"
        accessibilityLabel={countLabel}
        style={[styles.count, compact && styles.compactCount]}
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
        style={({ pressed }) => [styles.step, action, compact && styles.compactStep, pressed && feedback, !canAdd && styles.disabled]}
      >
        <Text allowFontScaling={false} style={[styles.symbol, tint, !canAdd && styles.muted]}>+</Text>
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
  compactAdd: { paddingHorizontal: 4 },
  compact: { paddingTop: 30, justifyContent: 'space-evenly' },
  compactStep: { minWidth: 44, minHeight: 44 },
  compactCount: { position: 'absolute', top: 0, left: 0, right: 0, paddingVertical: 2 },
  pressed: { backgroundColor: colors.pale },
  pressedThemed: { opacity: 0.84, transform: [{ scale: 0.96 }] },
  disabled: { backgroundColor: colors.background },
  muted: { color: colors.muted },
});
