import { type Language } from '@zooget/core';
import { useEffect, useRef } from 'react';
import { Animated, Pressable, StyleSheet, Text, View } from 'react-native';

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
  compact: boolean;
  reduced: boolean;
};

export function QuantityControl({
  productId, productName, language, quantity, locked, onQuantityChange, compact, reduced,
}: QuantityControlProps) {
  const t = copy[language];
  const { canAdd, canRemove } = quantityActions(quantity, locked);
  const blocked = locked ? t.basketLocked : quantity >= maxQuantity ? t.quantityLimit : undefined;
  const progress = useRef(new Animated.Value(1)).current;
  const previous = useRef(quantity);

  // Animate only a committed host change. A rejected tap never predicts a different count.
  useEffect(() => {
    const changed = quantity !== previous.current;
    previous.current = quantity;
    if (reduced || !changed) {
      progress.setValue(1);
      return;
    }
    progress.setValue(0);
    const spring = Animated.spring(progress, {
      toValue: 1, stiffness: 415, damping: 24, mass: 0.65, useNativeDriver: true,
    });
    spring.start();
    return () => spring.stop();
  }, [quantity, progress, reduced]);

  const feedback = reduced ? undefined : {
    transform: [{ scale: progress.interpolate({ inputRange: [0, 1], outputRange: [0.91, 1] }) }],
  };
  const add = () => { if (canAdd) onQuantityChange(productId, 1); };

  if (quantity === 0) return (
    <Animated.View style={feedback}>
      <Pressable testID={'add-' + productId} accessibilityRole="button" accessibilityLanguage={language}
        accessibilityLabel={[t.add, productName].join(' ')} accessibilityHint={blocked}
        accessibilityState={{ disabled: !canAdd }} disabled={!canAdd} onPress={add}
        style={({ pressed }) => [styles.add, compact && styles.compactAdd, pressed && styles.pressed]}>
        <View style={[styles.outline, !canAdd && styles.disabled]}>
          <Text style={[styles.addText, !canAdd && styles.muted]}>{language === 'en' ? 'ADD' : t.add}</Text>
        </View>
      </Pressable>
    </Animated.View>
  );

  // The visible bar is 36 pt tall. Both touch regions are at least 44 × 44 pt.
  return (
    <Animated.View style={[styles.stepper, compact && styles.wideStepper, feedback]}>
      <View pointerEvents="none" style={[styles.fill, locked && styles.disabled]} />
      <Pressable testID={'remove-' + productId} accessibilityRole="button" accessibilityLanguage={language}
        accessibilityLabel={t.removeOne(productName)} accessibilityValue={{ text: String(quantity) }}
        accessibilityHint={locked ? t.basketLocked : undefined}
        accessibilityState={{ disabled: !canRemove }} disabled={!canRemove}
        onPress={() => { if (canRemove) onQuantityChange(productId, -1); }}
        style={({ pressed }) => [styles.step, pressed && styles.pressed]}>
        <Text allowFontScaling={false} style={[styles.symbol, locked && styles.muted]}>−</Text>
      </Pressable>
      <Animated.Text testID={'quantity-' + productId} accessibilityLanguage={language} accessibilityLiveRegion="polite"
        accessibilityLabel={t.basketQuantity(productName, quantity)}
        style={[styles.count, locked && styles.muted, !reduced && {
          transform: [{ translateY: progress.interpolate({ inputRange: [0, 1], outputRange: [4, 0] }) }],
        }]}>
        {quantity}
      </Animated.Text>
      <Pressable testID={'add-' + productId} accessibilityRole="button" accessibilityLanguage={language}
        accessibilityLabel={t.addOne(productName)} accessibilityValue={{ text: String(quantity) }}
        accessibilityHint={blocked} accessibilityState={{ disabled: !canAdd }} disabled={!canAdd}
        onPress={add} style={({ pressed }) => [styles.step, pressed && styles.pressed]}>
        <Text allowFontScaling={false} style={[styles.symbol, !canAdd && styles.limited, locked && styles.muted]}>+</Text>
      </Pressable>
    </Animated.View>
  );
}

const styles = StyleSheet.create({
  add: { minHeight: 44, minWidth: 73, justifyContent: 'center', paddingVertical: 4 },
  compactAdd: { minWidth: 58 },
  outline: { alignItems: 'center', justifyContent: 'center', backgroundColor: '#FFFFFF',
    borderColor: '#278028', borderWidth: 1.3, borderRadius: 10, minHeight: 36, paddingHorizontal: 6, paddingVertical: 3 },
  addText: { color: '#196B2B', textAlign: 'center', fontSize: 13, fontWeight: '800' },
  stepper: { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', minHeight: 44 },
  wideStepper: { width: '100%' },
  fill: { position: 'absolute', top: 4, bottom: 4, left: 0, right: 0, borderRadius: 10, backgroundColor: '#278028' },
  step: { minWidth: 44, minHeight: 44, justifyContent: 'center', alignItems: 'center' },
  symbol: { fontSize: 19, fontWeight: '700', color: '#FFFFFF' },
  count: { color: '#FFFFFF', textAlign: 'center', fontSize: 13, fontWeight: '800', paddingVertical: 8,
    minWidth: 16, fontVariant: ['tabular-nums'] },
  pressed: { opacity: 0.65 },
  disabled: { backgroundColor: '#F1F3F5', borderColor: '#B9C0CB' },
  limited: { opacity: 0.58 },
  muted: { color: tokens.colors.muted },
});
