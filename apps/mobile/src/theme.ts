import { brandColors } from '@zooget/core';
import { StyleSheet } from 'react-native';

export const colors = {
  background: brandColors.cream,
  surface: brandColors.paper,
  ink: brandColors.navy,
  muted: brandColors.muted,
  accent: brandColors.marigold,
  pale: brandColors.goldWash,
  border: brandColors.line,
  inputBorder: '#8E826E',
  alert: '#8F3827',
};

export const common = StyleSheet.create({
  title: { color: colors.ink, fontSize: 23, fontWeight: '800' },
  body: { color: colors.ink, fontSize: 16, lineHeight: 24 },
  muted: { color: colors.muted, fontSize: 14, lineHeight: 21 },
  error: { color: colors.alert, fontSize: 14, lineHeight: 21 },
  input: {
    minHeight: 48,
    paddingHorizontal: 14,
    paddingVertical: 10,
    borderRadius: 12,
    borderWidth: 1,
    borderColor: colors.inputBorder,
    backgroundColor: colors.surface,
    color: colors.ink,
    fontSize: 16,
  },
  button: {
    minHeight: 44,
    justifyContent: 'center',
    alignItems: 'center',
    backgroundColor: colors.accent,
    paddingHorizontal: 14,
    paddingVertical: 8,
    borderRadius: 12,
  },
  buttonText: { color: colors.ink, fontSize: 15, fontWeight: '800', textAlign: 'center' },
  quietButton: { minHeight: 44, justifyContent: 'center', paddingVertical: 8 },
  quietButtonText: { color: colors.ink, fontSize: 15, fontWeight: '700' },
  disabled: { opacity: 0.5 },
  sheetBackground: { flex: 1, backgroundColor: colors.background },
  sheetContent: { gap: 16, padding: 20, paddingBottom: 36, width: '100%', maxWidth: 580, alignSelf: 'center' },
  sheetHeader: { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', gap: 12 },
});
