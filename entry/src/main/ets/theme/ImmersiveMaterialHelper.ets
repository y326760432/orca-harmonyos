import { uiMaterial } from '@kit.ArkUI';
import { hdsEffect } from '@kit.UIDesignKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const LOG_DOMAIN = 0xFF00;
const LOG_TAG = 'OrcaMaterial';

/**
 * Unified HarmonyOS 7.0 (API 26) Immersive Light & Glass Material System.
 * - In-scope system containers (`Navigation` title bar, `bindSheet`) use official `uiMaterial.ImmersiveMaterial`.
 * - Page-level floating surfaces (Drawer, Composer, Glass Cards, Icon Pills) use GPU optical `backgroundEffect`
 *   with calibrated specular rim borders, ambient light shadows, and `hdsEffect.pointLight` so the entire app
 *   shares one consistent translucent glass language.
 */
export class ImmersiveMaterialHelper {
  private static loggedOnce: boolean = false;
  private static supportedCache: boolean | null = null;

  static isSupported(): boolean {
    if (ImmersiveMaterialHelper.supportedCache !== null) {
      return ImmersiveMaterialHelper.supportedCache;
    }
    let supported = false;
    try {
      supported = uiMaterial.isImmersiveMaterialSupported();
      if (!ImmersiveMaterialHelper.loggedOnce) {
        ImmersiveMaterialHelper.loggedOnce = true;
        const info = uiMaterial.getMaterialInfo();
        const level = uiMaterial.getGlobalMaterialLevel();
        hilog.info(
          LOG_DOMAIN,
          LOG_TAG,
          'ImmersiveMaterial supported=%{public}s, state=%{public}d, type=%{public}d, level=%{public}d',
          supported ? 'true' : 'false',
          info.state,
          info.type,
          level
        );
      }
    } catch (e) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'ImmersiveMaterial check failed: %{public}s', (e as Error).message);
      supported = false;
    }
    ImmersiveMaterialHelper.supportedCache = supported;
    return supported;
  }

  /**
   * Native `Navigation` title-bar circular glass button or action pill.
   */
  static floatingButton(isDark: boolean): uiMaterial.Material | undefined {
    if (!ImmersiveMaterialHelper.isSupported()) {
      return undefined;
    }
    return new uiMaterial.ImmersiveMaterial({
      style: uiMaterial.ImmersiveStyle.THIN,
      applyShadow: true,
      interactive: true,
      lightEffect: {
        color: isDark ? '#D8E8FF' : Color.White
      }
    });
  }

  /**
   * Native `Navigation` title-bar floating header capsule.
   */
  static floatingCapsule(isDark: boolean): uiMaterial.Material | undefined {
    if (!ImmersiveMaterialHelper.isSupported()) {
      return undefined;
    }
    return new uiMaterial.ImmersiveMaterial({
      style: uiMaterial.ImmersiveStyle.THIN,
      applyShadow: true,
      interactive: true,
      lightEffect: {
        color: isDark ? '#C8E0FF' : Color.White
      }
    });
  }

  /**
   * Native `bindSheet` semi-modal glass material.
   */
  static floatingSheet(isDark: boolean = false): uiMaterial.Material | undefined {
    if (!ImmersiveMaterialHelper.isSupported()) {
      return undefined;
    }
    return new uiMaterial.ImmersiveMaterial({
      style: uiMaterial.ImmersiveStyle.THICK,
      materialColor: isDark ? '#24141B26' : '#32FFFFFF',
      applyShadow: true,
      interactive: false
    });
  }

  /**
   * Drawer surface over the ambient page light.
   */
  static drawerGlassEffect(isDark: boolean): BackgroundEffectOptions {
    return {
      radius: 30,
      saturation: 1.85,
      brightness: isDark ? 1.12 : 1.06,
      color: isDark ? '#EB122038' : '#D9F1F6FF'
    };
  }

  static drawerVeilEffect(isDark: boolean): BackgroundEffectOptions {
    return {
      radius: 1,
      saturation: 0.75,
      brightness: 1,
      color: isDark ? '#9E101723' : '#A8FAFBFE'
    };
  }

  /**
   * Translucent frosted glass backdrop for the floating bottom WorkBuddy Composer & Voice Pill.
   */
  static composerGlassEffect(isDark: boolean): BackgroundEffectOptions {
    return {
      radius: 26,
      saturation: 1.65,
      brightness: isDark ? 1.12 : 1.05,
      color: isDark ? '#9E182944' : '#8FFFFFFF'
    };
  }

  /**
   * Translucent frosted glass backdrop for the top chat title bar when content scrolls behind it.
   */
  static headerBarGlassEffect(isDark: boolean): BackgroundEffectOptions {
    return {
      radius: 24,
      saturation: 1.6,
      brightness: isDark ? 1.08 : 1.04,
      color: isDark ? '#8C0C1526' : '#94F6F9FF'
    };
  }

  /**
   * Subtle frosted glass backdrop for the bottom composer dock so scrolled messages blur cleanly underneath.
   */
  static bottomDockGlassEffect(isDark: boolean): BackgroundEffectOptions {
    return {
      radius: 20,
      saturation: 1.5,
      brightness: isDark ? 1.06 : 1.03,
      color: isDark ? '#660C1526' : '#73F6F9FF'
    };
  }

  /**
   * Translucent frosted glass pill for the model switcher trigger inside the composer.
   */
  static modelPillGlassEffect(isDark: boolean): BackgroundEffectOptions {
    return {
      radius: 16,
      saturation: 1.45,
      brightness: isDark ? 1.1 : 1.04,
      color: isDark ? '#38DCEBFF' : '#85FFFFFF'
    };
  }

  /**
   * Calm luminous glass backdrop for message bubbles, activity pills, dialogs, Settings & Pair cards.
   */
  static cardGlassEffect(isDark: boolean): BackgroundEffectOptions {
    return {
      radius: 26,
      saturation: 1.5,
      brightness: isDark ? 1.08 : 1.04,
      color: isDark ? '#B0161E2C' : '#BFFFFFFF'
    };
  }

  /**
   * Translucent glass backdrop for circular icon buttons outside Navigation title bar (Drawer gear / + / Sheet X).
   */
  static iconGlassEffect(isDark: boolean): BackgroundEffectOptions {
    return {
      radius: 22,
      saturation: 1.6,
      brightness: isDark ? 1.12 : 1.06,
      color: isDark ? '#38A5BADB' : '#80FFFFFF'
    };
  }

  /**
   * Luminous specular glass rim border color.
   */
  static specularBorderColor(isDark: boolean): string {
    return isDark ? '#32CEE8FF' : '#EBFFFFFF';
  }

  /**
   * Soft ambient glass shadow for elevated glass cards & floating controls.
   */
  static glassShadow(isDark: boolean, elevated: boolean = false): ShadowOptions {
    return {
      radius: elevated ? 26 : 16,
      color: isDark ? (elevated ? '#66000000' : '#40000000') : (elevated ? '#1F2B4A73' : '#142B4A73'),
      offsetX: 0,
      offsetY: elevated ? 8 : 4
    };
  }

  /**
   * Subtle HDS point-light border illumination (HarmonyOS 6/7 UIDesignKit).
   */
  static softBorderLight(isDark: boolean): VisualEffect | undefined {
    try {
      return new hdsEffect.HdsEffectBuilder()
        .pointLight({
          sourceType: hdsEffect.PointLightSourceType.SOFT,
          illuminatedType: hdsEffect.PointLightIlluminatedType.DEFAULT_FEATHERING_BORDER,
          options: {
            color: isDark ? '#8AB8FF' : Color.White,
            intensity: isDark ? 6 : 8,
            height: 120
          }
        })
        .buildEffect();
    } catch {
      return undefined;
    }
  }
}
