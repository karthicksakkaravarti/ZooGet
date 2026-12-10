import type { SupabaseClient } from '@supabase/supabase-js';
import type { Language } from '@zooget/core';
import { useState } from 'react';
import { Modal, Pressable, ScrollView, Text, TextInput, View } from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';

import { copy } from './copy';
import { colors, common } from './theme';

type Props = {
  auth: SupabaseClient['auth'];
  language: Language;
  signedPhone: string | null;
  onClose: () => void;
};

function indianPhoneNumber(value: string) {
  const number = value.replace(/[\s-]/g, '').replace(/^\+91/, '');
  return /^[6-9]\d{9}$/.test(number) ? `+91${number}` : null;
}

export function AccountSheet({ auth, language, signedPhone, onClose }: Props) {
  const t = copy[language];
  const [phone, setPhone] = useState('');
  const [requestedPhone, setRequestedPhone] = useState<string | null>(null);
  const [code, setCode] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<
    'invalidPhone' | 'invalidCode' | 'sendError' | 'verifyError' | 'signOutError' | null
  >(null);

  async function sendCode() {
    if (busy) return;

    const normalizedPhone = indianPhoneNumber(phone);
    if (!normalizedPhone) {
      setError('invalidPhone');
      return;
    }

    setBusy(true);
    setError(null);
    try {
      const result = await auth.signInWithOtp({ phone: normalizedPhone });
      if (result.error) throw result.error;
      setRequestedPhone(normalizedPhone);
    } catch {
      setError('sendError');
    } finally {
      setBusy(false);
    }
  }

  async function verifyCode() {
    if (busy || !requestedPhone) return;
    if (!/^\d{6}$/.test(code)) {
      setError('invalidCode');
      return;
    }

    setBusy(true);
    setError(null);
    let verified = false;
    try {
      const result = await auth.verifyOtp({ phone: requestedPhone, token: code, type: 'sms' });
      if (result.error || !result.data.session) throw new Error('Verification failed');
      verified = true;
    } catch {
      setError('verifyError');
    } finally {
      setBusy(false);
    }
    if (verified) onClose();
  }

  async function signOut() {
    if (busy) return;

    setBusy(true);
    setError(null);
    let signedOut = false;
    try {
      const result = await auth.signOut({ scope: 'local' });
      if (result.error) throw result.error;
      signedOut = true;
    } catch {
      setError('signOutError');
    } finally {
      setBusy(false);
    }
    if (signedOut) onClose();
  }

  function editPhone() {
    setRequestedPhone(null);
    setCode('');
    setError(null);
  }

  function closeIfIdle() {
    if (!busy) onClose();
  }

  const action = signedPhone ? signOut : requestedPhone ? verifyCode : sendCode;
  const actionText = signedPhone ? t.signOut : requestedPhone ? t.verify : t.send;

  return (
    <Modal animationType="slide" presentationStyle="pageSheet" onRequestClose={closeIfIdle}>
      <SafeAreaView style={common.sheetBackground}>
        <ScrollView contentContainerStyle={common.sheetContent} keyboardShouldPersistTaps="handled">
          <View style={common.sheetHeader}>
            <Text accessibilityRole="header" style={common.title}>{signedPhone ? t.account : t.signIn}</Text>
            <Pressable accessibilityRole="button" disabled={busy} onPress={onClose} style={common.quietButton}>
              <Text style={common.quietButtonText}>{t.close}</Text>
            </Pressable>
          </View>

          {signedPhone ? (
            <Text style={common.body}>{signedPhone}</Text>
          ) : requestedPhone ? (
            <>
              <Text style={common.body}>{t.sms} {requestedPhone}.</Text>
              <TextInput
                accessibilityLabel={t.otp}
                autoComplete="sms-otp"
                editable={!busy}
                inputMode="numeric"
                maxLength={6}
                onChangeText={setCode}
                onSubmitEditing={verifyCode}
                placeholder={t.otp}
                placeholderTextColor={colors.muted}
                style={common.input}
                textContentType="oneTimeCode"
                value={code}
              />
              <Pressable accessibilityRole="button" disabled={busy} onPress={editPhone} style={common.quietButton}>
                <Text style={common.quietButtonText}>{t.editNumber}</Text>
              </Pressable>
            </>
          ) : (
            <TextInput
              accessibilityLabel={t.phone}
              autoComplete="tel"
              editable={!busy}
              inputMode="tel"
              maxLength={20}
              onChangeText={setPhone}
              onSubmitEditing={sendCode}
              placeholder={t.phone}
              placeholderTextColor={colors.muted}
              style={common.input}
              value={phone}
            />
          )}

          {error && <Text accessibilityRole="alert" style={common.error}>{t[error]}</Text>}
          <Pressable
            accessibilityRole="button"
            accessibilityState={{ busy }}
            disabled={busy}
            onPress={action}
            style={[common.button, busy && common.disabled]}
          >
            <Text style={common.buttonText}>{busy ? t.pending : actionText}</Text>
          </Pressable>
        </ScrollView>
      </SafeAreaView>
    </Modal>
  );
}
