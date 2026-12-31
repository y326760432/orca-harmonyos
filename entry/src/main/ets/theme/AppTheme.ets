import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';

export type AppColorScheme = 'dark' | 'light';

export interface ThemePalette {
  isDark: boolean;
  pageBg: string;
  headerBg: string;
  cardBg: string;
  subCardBg: string;
  inputBg: string;
  buttonSecondaryBg: string;
  buttonPrimaryBg: string;
  buttonPrimaryText: string;
  border: string;
  divider: string;
  textPrimary: string;
  textSecondary: string;
  textMuted: string;
  accent: string;
  accentSoftBg: string;
  accentSoftText: string;
  purpleSoftBg: string;
  purpleSoftText: string;
  greenSoftBg: string;
  greenSoftText: string;
  dangerSoftBg: string;
  dangerSoftText: string;
  warningInk: string;
  warningCardBg: string;
  warningCardBorder: string;
  questionCardBg: string;
  questionCardBorder: string;
  questionOptionBg: string;
  questionOptionBorder: string;
  userBubbleBg: string;
  userBubbleText: string;
  userBubbleSubText: string;
  userFileChipBg: string;
  assistantBubbleBg: string;
  assistantBubbleBorder: string;
  reasoningBg: string;
  codeBlockBg: string;
  codeHeaderBg: string;
  codeGutterBg: string;
  codeGutterText: string;
  codeMarkBg: string;
  codeText: string;
  synKeyword: string;
  synDecorator: string;
  synType: string;
  synFunc: string;
  synString: string;
  synNumber: string;
  synComment: string;
  synTag: string;
  synAttr: string;
  synPunct: string;
  inlineCodeBg: string;
  inlineCodeText: string;
  quoteBg: string;
  quoteText: string;
  tableHeaderBg: string;
  sheetBg: string;
  sheetTileBg: string;
  scrimBg: string;
  consoleBg: string;
  consoleText: string;
  statusBarContentColor: string;
  // HarmonyOS Calm Light / Glassmorphism (沉静光感) tokens
  glassIconBg: string;
  glassIconBorder: string;
  glassSurfaceBg: string;
  glassCardBg: string;
  glassBorder: string;
  ambientGlowTop: string;
  ambientGlowMid: string;
}

const DARK_PALETTE: ThemePalette = {
  isDark: true,
  pageBg: '#0C1526',
  headerBg: '#121D31',
  cardBg: '#1B2A42',
  subCardBg: '#233452',
  inputBg: '#24314B',
  buttonSecondaryBg: '#233653',
  buttonPrimaryBg: '#F3F4F6',
  buttonPrimaryText: '#151619',
  border: '#374766',
  divider: '#269EBCFF',
  textPrimary: '#F4F8FF',
  textSecondary: '#D7E5FA',
  textMuted: '#AEBFD9',
  accent: '#F3F4F6',
  accentSoftBg: '#1CF3F4F6',
  accentSoftText: '#F3F4F6',
  purpleSoftBg: '#231A38',
  purpleSoftText: '#D2A8FF',
  greenSoftBg: '#122B1B',
  greenSoftText: '#3FB950',
  dangerSoftBg: '#2A1518',
  dangerSoftText: '#F85149',
  warningInk: '#E3B341',
  warningCardBg: '#211B11',
  warningCardBorder: '#5A4318',
  questionCardBg: '#131E2E',
  questionCardBorder: '#284060',
  questionOptionBg: '#1B2638',
  questionOptionBorder: '#2F4668',
  userBubbleBg: '#35383F',
  userBubbleText: '#FFFFFF',
  userBubbleSubText: '#C5C8D0',
  userFileChipBg: '#4B4E54',
  assistantBubbleBg: '#152239',
  assistantBubbleBorder: '#2B3442',
  reasoningBg: '#12171F',
  codeBlockBg: '#0B0F14',
  codeHeaderBg: '#161C24',
  codeGutterBg: '#10151D',
  codeGutterText: '#5C6776',
  codeMarkBg: '#291F6FEB',
  codeText: '#E6EDF3',
  synKeyword: '#FF7B72',
  synDecorator: '#D2A8FF',
  synType: '#FFA657',
  synFunc: '#D2A8FF',
  synString: '#A5D6FF',
  synNumber: '#79C0FF',
  synComment: '#7D8590',
  synTag: '#7EE787',
  synAttr: '#79C0FF',
  synPunct: '#8B949E',
  inlineCodeBg: '#1F2D42',
  inlineCodeText: '#79C0FF',
  quoteBg: '#121822',
  quoteText: '#9BA7B4',
  tableHeaderBg: '#1A222E',
  sheetBg: '#F2122038',
  sheetTileBg: '#2B2D31',
  scrimBg: '#99000000',
  consoleBg: '#090C10',
  consoleText: '#D0D7DE',
  statusBarContentColor: '#F0F6FC',
  glassIconBg: '#AF182944',
  glassIconBorder: '#32CEE8FF',
  glassSurfaceBg: '#C3182944',
  glassCardBg: '#AF182944',
  glassBorder: '#32CEE8FF',
  ambientGlowTop: '#134173',
  ambientGlowMid: '#302F66'
};

const LIGHT_PALETTE: ThemePalette = {
  isDark: false,
  pageBg: '#F6F9FF',
  headerBg: '#FFFFFF',
  cardBg: '#FFFFFF',
  subCardBg: '#F7F9FC',
  inputBg: '#B8FFFFFF',
  buttonSecondaryBg: '#E4E7EC',
  buttonPrimaryBg: '#18191C',
  buttonPrimaryText: '#FFFFFF',
  border: '#CDDBF0',
  divider: '#32819AC6',
  textPrimary: '#12203A',
  textSecondary: '#334866',
  textMuted: '#566982',
  accent: '#18191C',
  accentSoftBg: '#1217181C',
  accentSoftText: '#18191C',
  purpleSoftBg: '#F3ECFF',
  purpleSoftText: '#7C3AED',
  greenSoftBg: '#E6F6EC',
  greenSoftText: '#1A7F37',
  dangerSoftBg: '#FDECEC',
  dangerSoftText: '#CF222E',
  warningInk: '#D97706',
  warningCardBg: '#FFF8E6',
  warningCardBorder: '#E5B85C',
  questionCardBg: '#EFF6FF',
  questionCardBorder: '#BFDBFE',
  questionOptionBg: '#FFFFFF',
  questionOptionBorder: '#93C5FD',
  userBubbleBg: '#202125',
  userBubbleText: '#FFFFFF',
  userBubbleSubText: '#C5C8D0',
  userFileChipBg: '#393A3E',
  assistantBubbleBg: '#FFFFFF',
  assistantBubbleBorder: '#E2E8F0',
  reasoningBg: '#F1F4F9',
  codeBlockBg: '#F8FAFC',
  codeHeaderBg: '#EAEEF3',
  codeGutterBg: '#F1F5F9',
  codeGutterText: '#8C959F',
  codeMarkBg: '#1A0969DA',
  codeText: '#1F2328',
  synKeyword: '#CF222E',
  synDecorator: '#8250DF',
  synType: '#953800',
  synFunc: '#8250DF',
  synString: '#0A3069',
  synNumber: '#0550AE',
  synComment: '#6E7781',
  synTag: '#116329',
  synAttr: '#0550AE',
  synPunct: '#57606A',
  inlineCodeBg: '#E6EEF8',
  inlineCodeText: '#0969DA',
  quoteBg: '#F1F5FB',
  quoteText: '#4B5563',
  tableHeaderBg: '#EEF2F6',
  sheetBg: '#F0F1F6FF',
  sheetTileBg: '#F2F4F8',
  scrimBg: '#66000000',
  consoleBg: '#11161E',
  consoleText: '#E6EDF3',
  statusBarContentColor: '#111827',
  glassIconBg: '#91FFFFFF',
  glassIconBorder: '#EEFFFFFF',
  glassSurfaceBg: '#BFFFFFFF',
  glassCardBg: '#91FFFFFF',
  glassBorder: '#EEFFFFFF',
  ambientGlowTop: '#BADDFF',
  ambientGlowMid: '#D6D2FF'
};

export function getTheme(scheme: string): ThemePalette {
  return scheme === 'light' ? LIGHT_PALETTE : DARK_PALETTE;
}

export function applyWindowSystemBars(win: window.Window, scheme: string): void {
  const palette = getTheme(scheme);
  try {
    win.setWindowBackgroundColor(palette.pageBg);
  } catch {
    // ignore
  }
  win.setWindowSystemBarProperties({
    statusBarColor: '#00000000',
    statusBarContentColor: palette.statusBarContentColor,
    navigationBarColor: '#00000000',
    navigationBarContentColor: palette.statusBarContentColor
  }).catch(() => {});
}

export function applyWindowThemeForContext(context: common.Context, scheme: string): void {
  const normalized = scheme === 'light' ? 'light' : 'dark';
  AppStorage.setOrCreate('colorScheme', normalized);
  try {
    context.getApplicationContext().setColorMode(
      normalized === 'light'
        ? ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT
        : ConfigurationConstant.ColorMode.COLOR_MODE_DARK
    );
  } catch {
    // ignore
  }
  window.getLastWindow(context)
    .then((win: window.Window) => {
      applyWindowSystemBars(win, scheme);
    })
    .catch(() => {});
}
