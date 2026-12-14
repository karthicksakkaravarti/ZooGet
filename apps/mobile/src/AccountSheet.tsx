import type { SupabaseClient } from '@supabase/supabase-js';
import type { Language } from '@zooget/core';
import { StatusBar } from 'expo-status-bar';
import { useRef, useState } from 'react';
import {
  Image, KeyboardAvoidingView, Modal, Platform, Pressable, ScrollView, StyleSheet, Text, TextInput, View,
} from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';

import { activeCustomerSession } from './customerAuth';
import { copy } from './copy';
import { colors, common } from './theme';

type Auth = SupabaseClient['auth'];
type SignInError = 'missingCredentials' | 'emailError' | 'invalidCode' | 'invalidPhone' | 'verifyError' | 'sendError';

const signInCopy = {
  en: {
    heading: 'Sign in to ZooGet',
    stagingNote: 'Use your ZooGet staging account.',
    email: 'Email address',
    password: 'Password',
    missingCredentials: 'Enter your staging email and password.',
    emailError: 'Couldn’t sign in. Confirm your staging email and check your password.',
  },
  ta: {
    heading: 'ZooGet-இல் உள்நுழையுங்கள்',
    stagingNote: 'உங்கள் ZooGet சோதனைக் கணக்கைப் பயன்படுத்துங்கள்.',
    email: 'மின்னஞ்சல் முகவரி',
    password: 'கடவுச்சொல்',
    missingCredentials: 'சோதனை மின்னஞ்சலையும் கடவுச்சொல்லையும் உள்ளிடுங்கள்.',
    emailError: 'உள்நுழைய முடியவில்லை. சோதனை மின்னஞ்சலையும் கடவுச்சொல்லையும் சரிபாருங்கள்.',
  },
} as const;

function indianPhoneNumber(value: string) {
  const number = value.replace(/[\s-]/g, '').replace(/^\+91/, '');
  return /^[6-9]\d{9}$/.test(number) ? `+91${number}` : null;
}

export function CustomerSignIn({ auth, language, stagingEmail, onChangeLanguage }: {
  auth: Auth;
  language: Language;
  stagingEmail: boolean;
  onChangeLanguage: (language: Language) => void;
}) {
  const t = copy[language];
  const labels = signInCopy[language];
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [phone, setPhone] = useState('');
  const [requestedPhone, setRequestedPhone] = useState<string | null>(null);
  const [code, setCode] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<SignInError | null>(null);
  const submitting = useRef(false);
  const errors = { ...t, ...labels };

  async function submit() {
    if (submitting.current) return;

    const emailAddress = email.trim();
    const normalizedPhone = indianPhoneNumber(phone);
    if (stagingEmail && (!emailAddress || !password)) return setError('missingCredentials');
    if (!stagingEmail && requestedPhone && !/^\d{6}$/.test(code)) return setError('invalidCode');
    if (!stagingEmail && !requestedPhone && !normalizedPhone) return setError('invalidPhone');

    submitting.current = true;
    setBusy(true);
    setError(null);
    try {
      if (stagingEmail) {
        const result = await auth.signInWithPassword({ email: emailAddress, password });
        if (result.error || !activeCustomerSession(result.data.session, true)) setError('emailError');
      } else if (requestedPhone) {
        const result = await auth.verifyOtp({ phone: requestedPhone, token: code, type: 'sms' });
        if (result.error || !activeCustomerSession(result.data.session, false)) setError('verifyError');
      } else if (normalizedPhone) {
        const result = await auth.signInWithOtp({ phone: normalizedPhone });
        if (result.error) setError('sendError');
        else setRequestedPhone(normalizedPhone);
      }
    } catch {
      setError(stagingEmail ? 'emailError' : requestedPhone ? 'verifyError' : 'sendError');
    } finally {
      if (stagingEmail) setPassword('');
      setBusy(false);
      submitting.current = false;
    }
  }

  function editPhone() {
    setRequestedPhone(null);
    setCode('');
    setError(null);
  }

  return (
    <SafeAreaView style={common.sheetBackground}>
      <StatusBar style="dark" />
      <KeyboardAvoidingView style={styles.keyboard} behavior={Platform.OS === 'ios' ? 'padding' : undefined}>
        <ScrollView contentContainerStyle={common.sheetContent} keyboardShouldPersistTaps="handled">
          <View style={common.sheetHeader}>
            <Image accessibilityLabel="ZooGet" accessible source={require('../assets/zooget-wordmark.png')} style={styles.wordmark} />
            <Pressable accessibilityRole="button" onPress={() => onChangeLanguage(language === 'en' ? 'ta' : 'en')} style={common.quietButton}>
              <Text style={common.quietButtonText}>{language === 'en' ? 'தமிழ்' : 'English'}</Text>
            </Pressable>
          </View>
          <Text accessibilityRole="header" style={common.title}>{labels.heading}</Text>

          {stagingEmail ? (
            <>
              <Text style={common.body}>{labels.stagingNote}</Text>
              <TextInput
                accessibilityLabel={labels.email}
                autoCapitalize="none"
                autoCorrect={false}
                editable={!busy}
                inputMode="email"
                maxLength={254}
                onChangeText={setEmail}
                placeholder={labels.email}
                placeholderTextColor={colors.muted}
                style={common.input}
                value={email}
              />
              <TextInput
                accessibilityLabel={labels.password}
                autoCapitalize="none"
                autoComplete="off"
                autoCorrect={false}
                editable={!busy}
                importantForAutofill="no"
                onChangeText={setPassword}
                onSubmitEditing={submit}
                placeholder={labels.password}
                placeholderTextColor={colors.muted}
                secureTextEntry
                style={common.input}
                textContentType="none"
                value={password}
              />
            </>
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
                onSubmitEditing={submit}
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
              onSubmitEditing={submit}
              placeholder={t.phone}
              placeholderTextColor={colors.muted}
              style={common.input}
              value={phone}
            />
          )}

          {error && <Text accessibilityRole="alert" style={common.error}>{errors[error]}</Text>}
          <Pressable accessibilityRole="button" accessibilityState={{ busy }} disabled={busy} onPress={submit} style={[common.button, busy && common.disabled]}>
            <Text style={common.buttonText}>{busy ? t.pending : stagingEmail ? t.signIn : requestedPhone ? t.verify : t.send}</Text>
          </Pressable>
        </ScrollView>
      </KeyboardAvoidingView>
    </SafeAreaView>
  );
}

export type AccountDeletionAction = {
  kind: 'staging' | 'pilot';
  open: () => Promise<boolean>;
};

export function AccountSheet({ auth, language, signedInAs, onClose, accountDeletion }: {
  auth: Auth;
  language: Language;
  signedInAs: string;
  onClose: () => void;
  accountDeletion?: AccountDeletionAction;
}) {
  const t = copy[language];
  const [busy, setBusy] = useState<'signOut' | 'delete' | null>(null);
  const [error, setError] = useState<string | null>(null);
  const submitting = useRef(false);
  const deletion = accountDeletion?.kind === 'pilot' ? t.pilotAccountDeletion : t.accountDeletion;

  async function signOut() {
    if (submitting.current) return;
    submitting.current = true;
    setBusy('signOut');
    setError(null);
    try {
      const result = await auth.signOut({ scope: 'local' });
      if (result.error) setError(t.signOutError);
      else onClose();
    } catch {
      setError(t.signOutError);
    } finally {
      setBusy(null);
      submitting.current = false;
    }
  }

  async function deleteAccount() {
    if (!accountDeletion || submitting.current) return;
    submitting.current = true;
    setBusy('delete');
    setError(null);
    try {
      if (!await accountDeletion.open()) setError(t.accountDeletion.pageError);
    } catch {
      setError(t.accountDeletion.pageError);
    } finally {
      setBusy(null);
      submitting.current = false;
    }
  }

  return (
    <Modal animationType="slide" presentationStyle="pageSheet" onRequestClose={() => { if (!busy) onClose(); }}>
      <SafeAreaView style={common.sheetBackground}>
        <ScrollView contentContainerStyle={common.sheetContent}>
          <View style={common.sheetHeader}>
            <Text accessibilityRole="header" style={common.title}>{t.account}</Text>
            <Pressable accessibilityRole="button" disabled={Boolean(busy)} onPress={onClose} style={common.quietButton}>
              <Text style={common.quietButtonText}>{t.close}</Text>
            </Pressable>
          </View>
          <Text style={common.body}>{signedInAs}</Text>
          {error && <Text accessibilityRole="alert" style={common.error}>{error}</Text>}
          <Pressable accessibilityRole="button" accessibilityState={{ busy: busy === 'signOut' }} disabled={Boolean(busy)} onPress={signOut}
            style={[common.button, Boolean(busy) && common.disabled]}>
            <Text style={common.buttonText}>{busy === 'signOut' ? t.pending : t.signOut}</Text>
          </Pressable>
          {accountDeletion && (
            <>
              <Pressable testID="open-account-deletion" accessibilityRole="button" accessibilityLabel={deletion.action}
                accessibilityState={{ busy: busy === 'delete' }} disabled={Boolean(busy)} onPress={deleteAccount}
                style={[common.button, { backgroundColor: colors.pale }, Boolean(busy) && common.disabled]}>
                <Text style={common.buttonText}>{busy === 'delete' ? t.pending : deletion.action}</Text>
              </Pressable>
              <Text style={common.muted}>{deletion.instructions}</Text>
            </>
          )}
        </ScrollView>
      </SafeAreaView>
    </Modal>
  );
}

const styles = StyleSheet.create({
  keyboard: { flex: 1 },
  wordmark: { height: 34, width: 130, resizeMode: 'contain' },
});
