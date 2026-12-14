import { normalizeDeliveryAddress, type DeliveryAddress, type Language } from '@zooget/core';
import { useState } from 'react';
import { Pressable, StyleSheet, Text, TextInput, View } from 'react-native';

import { checkoutCopy } from './checkoutCopy';
import { colors, common } from './theme';

type Props = {
  language: Language;
  address: DeliveryAddress | null;
  locked: boolean;
  locationReady: boolean;
  checking: boolean;
  locationMessage?: string;
  onCheckLocation: () => void;
  onEditAddress: () => void;
  onConfirm: (address: DeliveryAddress) => void;
};

export function DeliveryAddressPanel({ language, address, locked, locationReady, checking, locationMessage, onCheckLocation, onEditAddress, onConfirm }: Props) {
  const t = checkoutCopy[language];
  const [house, setHouse] = useState('');
  const [landmark, setLandmark] = useState('');
  const [invalid, setInvalid] = useState(false);

  function confirm() {
    const next = normalizeDeliveryAddress(house, landmark);
    if (!next) {
      setInvalid(true);
      return;
    }
    onConfirm(next);
    setInvalid(false);
  }

  return <View style={styles.address}>
    <Text accessibilityRole="header" style={common.title}>{t.address}</Text>
    {address && <>
      <Text style={common.body}>{address.addressLine}</Text>
      <Text style={common.muted}>{t.landmarkValue} · {address.landmark}</Text>
    </>}
    {!locked && <>
      <Text accessibilityLiveRegion="polite" style={common.muted}>
        {address ? t.addressSaved : locationMessage ?? (locationReady ? t.verified : t.locationHint)}
      </Text>
      {!address && <Pressable accessibilityRole="button" disabled={checking} onPress={onCheckLocation}
        style={[common.quietButton, styles.action, checking && common.disabled]}>
        <Text style={common.quietButtonText}>{t.checkLocation}</Text>
      </Pressable>}
      {locationReady && !address && <>
        <TextInput accessibilityLabel={t.house} placeholder={t.house} placeholderTextColor={colors.muted}
          autoComplete="street-address" value={house} onChangeText={setHouse} style={common.input} />
        <TextInput accessibilityLabel={t.landmark} placeholder={t.landmark} placeholderTextColor={colors.muted}
          value={landmark} onChangeText={setLandmark} style={common.input} />
        {invalid && <Text accessibilityRole="alert" style={common.error}>{t.invalidAddress}</Text>}
        <Pressable accessibilityRole="button" onPress={confirm} style={[common.quietButton, styles.action]}>
          <Text style={common.quietButtonText}>{t.confirmAddress}</Text>
        </Pressable>
      </>}
      {address && <Pressable accessibilityRole="button" style={[common.quietButton, styles.action]} onPress={() => {
        setHouse(address.addressLine);
        setLandmark(address.landmark);
        onEditAddress();
      }}>
        <Text style={common.quietButtonText}>{t.editAddress}</Text>
      </Pressable>}
    </>}
  </View>;
}

const styles = StyleSheet.create({
  address: { gap: 10, backgroundColor: colors.surface, borderRadius: 16, borderWidth: 1, borderColor: colors.border, padding: 14 },
  action: { alignSelf: 'flex-start' },
});
