import { abilityAccessCtrl, bundleManager, common, Permissions } from '@kit.AbilityKit';
import { speechRecognizer } from '@kit.CoreSpeechKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

export interface VoiceRecognitionCallbacks {
  onStart?: () => void;
  onPartialResult?: (text: string) => void;
  onComplete?: (finalText: string) => void;
  onError?: (message: string) => void;
}

const MICROPHONE_PERMISSION: Permissions = 'ohos.permission.MICROPHONE';

/**
 * Thin wrapper around HarmonyOS built-in Core Speech Kit (`@kit.CoreSpeechKit`).
 * Uses `recognitionMode: 0` so the Huawei system speech recognizer captures microphone audio
 * and converts speech to text directly on-device without custom audio/ASR pipelines.
 */
export class VoiceInputService {
  private static instance: VoiceInputService | null = null;
  private engine: speechRecognizer.SpeechRecognitionEngine | null = null;
  private activeSessionId: string = '';
  private isListening: boolean = false;
  private latestTranscript: string = '';
  private cancelled: boolean = false;
  private callbacks: VoiceRecognitionCallbacks | null = null;
  private finishFallbackTimer: number = -1;

  static getInstance(): VoiceInputService {
    if (!VoiceInputService.instance) {
      VoiceInputService.instance = new VoiceInputService();
    }
    return VoiceInputService.instance;
  }

  private clearFinishFallbackTimer(): void {
    if (this.finishFallbackTimer >= 0) {
      clearTimeout(this.finishFallbackTimer);
      this.finishFallbackTimer = -1;
    }
  }

  async ensureMicrophonePermission(context: common.UIAbilityContext): Promise<boolean> {
    try {
      const atManager = abilityAccessCtrl.createAtManager();
      const bundleInfo = await bundleManager.getBundleInfoForSelf(bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
      const tokenId = bundleInfo.appInfo.accessTokenId;
      const grantStatus = atManager.checkAccessTokenSync(tokenId, MICROPHONE_PERMISSION);
      if (grantStatus === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED) {
        return true;
      }
      const reqResult = await atManager.requestPermissionsFromUser(context, [MICROPHONE_PERMISSION]);
      return reqResult.authResults.length > 0 && reqResult.authResults[0] === 0;
    } catch (e) {
      hilog.warn(0xFF00, 'OrcaVoice', 'Microphone permission check failed: %{public}s', (e as Error).message);
      return false;
    }
  }

  private async ensureEngine(): Promise<speechRecognizer.SpeechRecognitionEngine> {
    if (this.engine !== null) {
      return this.engine;
    }
    const initParams: speechRecognizer.CreateEngineParams = {
      language: 'zh-CN',
      online: 1,
      extraParams: {
        'locate': 'CN',
        'recognizerMode': 'short'
      } as Record<string, Object>
    };
    const created = await speechRecognizer.createEngine(initParams);
    this.engine = created;
    return created;
  }

  async startListening(context: common.UIAbilityContext, callbacks: VoiceRecognitionCallbacks): Promise<boolean> {
    const granted = await this.ensureMicrophonePermission(context);
    if (!granted) {
      if (callbacks.onError) {
        callbacks.onError('未获得麦克风权限，请在系统设置中允许 KoraDeck 使用麦克风');
      }
      return false;
    }

    // Abort any leftover active session before starting a new one
    if (this.isListening && this.engine !== null && this.activeSessionId.length > 0) {
      try {
        this.engine.cancel(this.activeSessionId);
      } catch {
        // ignore
      }
    }
    this.clearFinishFallbackTimer();

    try {
      const eng = await this.ensureEngine();
      const sid = `orca_voice_${Date.now()}`;
      this.activeSessionId = sid;
      this.latestTranscript = '';
      this.cancelled = false;
      this.callbacks = callbacks;
      this.isListening = true;

      const listener: speechRecognizer.RecognitionListener = {
        onStart: (sessionId: string, _eventMessage: string) => {
          if (sessionId !== this.activeSessionId) {
            return;
          }
          if (this.callbacks && this.callbacks.onStart) {
            this.callbacks.onStart();
          }
        },
        onEvent: (_sessionId: string, _eventCode: number, _eventMessage: string) => {},
        onResult: (sessionId: string, result: speechRecognizer.SpeechRecognitionResult) => {
          if (sessionId !== this.activeSessionId || this.cancelled) {
            return;
          }
          const text = (result.result || '').trim();
          if (text.length > 0) {
            this.latestTranscript = text;
            if (this.callbacks && this.callbacks.onPartialResult) {
              this.callbacks.onPartialResult(text);
            }
          }
        },
        onComplete: (sessionId: string, _eventMessage: string) => {
          if (sessionId !== this.activeSessionId) {
            return;
          }
          this.clearFinishFallbackTimer();
          this.isListening = false;
          const finalText = this.latestTranscript.trim();
          const cb = this.callbacks;
          const wasCancelled = this.cancelled;
          this.callbacks = null;
          this.activeSessionId = '';
          if (!wasCancelled && cb && cb.onComplete) {
            cb.onComplete(finalText);
          }
        },
        onError: (sessionId: string, errorCode: number, errorMessage: string) => {
          if (sessionId !== this.activeSessionId) {
            return;
          }
          this.clearFinishFallbackTimer();
          this.isListening = false;
          const cb = this.callbacks;
          const wasCancelled = this.cancelled;
          const fallbackText = this.latestTranscript.trim();
          this.callbacks = null;
          this.activeSessionId = '';
          hilog.warn(0xFF00, 'OrcaVoice', 'CoreSpeechKit error %{public}d: %{public}s', errorCode, errorMessage);
          if (wasCancelled) {
            return;
          }
          // If we already captured partial speech before timeout/VAD end, deliver it cleanly
          if (fallbackText.length > 0 && cb && cb.onComplete) {
            cb.onComplete(fallbackText);
            return;
          }
          if (cb && cb.onError) {
            const friendly = errorMessage && errorMessage.length > 0
              ? `系统语音识别失败：${errorMessage}`
              : `系统语音识别失败（错误码 ${errorCode}）`;
            cb.onError(friendly);
          }
        }
      };

      eng.setListener(listener);

      const audioInfo: speechRecognizer.AudioInfo = {
        audioType: 'pcm',
        sampleRate: 16000,
        soundChannel: 1,
        sampleBit: 16
      };
      const startParams: speechRecognizer.StartParams = {
        sessionId: sid,
        audioInfo,
        extraParams: {
          'recognitionMode': 0,
          'vadBegin': 3000,
          'vadEnd': 3000,
          'maxAudioDuration': 60000
        } as Record<string, Object>
      };

      eng.startListening(startParams);
      return true;
    } catch (e) {
      const err = e as BusinessError;
      this.isListening = false;
      this.activeSessionId = '';
      this.callbacks = null;
      // Reset engine on fatal init/state errors so next attempt creates a fresh instance
      this.releaseEngineQuietly();
      hilog.error(0xFF00, 'OrcaVoice', 'startListening failed: %{public}s', err.message ?? String(e));
      if (callbacks.onError) {
        callbacks.onError(`无法启动华为系统语音识别：${err.message ?? '设备暂不支持'}`);
      }
      return false;
    }
  }

  finishListening(): void {
    if (!this.isListening || this.activeSessionId.length === 0) {
      return;
    }
    const sid = this.activeSessionId;
    if (this.engine !== null) {
      try {
        this.engine.finish(sid);
      } catch (e) {
        hilog.warn(0xFF00, 'OrcaVoice', 'finish() failed: %{public}s', (e as Error).message);
      }
    }
    // Safety fallback in case CoreSpeechKit doesn't fire onComplete promptly after quick release
    this.clearFinishFallbackTimer();
    this.finishFallbackTimer = setTimeout(() => {
      this.finishFallbackTimer = -1;
      if (this.activeSessionId === sid && this.isListening) {
        this.isListening = false;
        const finalText = this.latestTranscript.trim();
        const cb = this.callbacks;
        const wasCancelled = this.cancelled;
        this.callbacks = null;
        this.activeSessionId = '';
        if (!wasCancelled && cb && cb.onComplete) {
          cb.onComplete(finalText);
        }
      }
    }, 1200);
  }

  cancelListening(): void {
    this.cancelled = true;
    this.clearFinishFallbackTimer();
    if (this.engine !== null && this.activeSessionId.length > 0) {
      try {
        this.engine.cancel(this.activeSessionId);
      } catch {
        // ignore
      }
    }
    this.isListening = false;
    this.activeSessionId = '';
    this.latestTranscript = '';
    this.callbacks = null;
  }

  shutdown(): void {
    this.cancelListening();
    this.releaseEngineQuietly();
  }

  private releaseEngineQuietly(): void {
    if (this.engine !== null) {
      try {
        this.engine.shutdown();
      } catch {
        // ignore
      }
      this.engine = null;
    }
  }
}
