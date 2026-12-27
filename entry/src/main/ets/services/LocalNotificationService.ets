import { common, wantAgent, WantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { notificationManager } from '@kit.NotificationKit';
import { router } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { HostStore } from '../storage/HostStore';
import { NativeChatRouteParams } from './OrcaModels';

export type LocalNotificationEventKind = 'completed' | 'attention' | 'error' | 'test';

export interface LocalAgentNotificationPayload {
  eventKind: LocalNotificationEventKind;
  dedupeKey: string;
  title: string;
  body: string;
  hostId: string;
  sessionId: string;
  terminalHandle?: string;
  tabId?: string;
  kind?: 'agent-chat' | 'terminal';
  sessionTitle: string;
  agent: string;
  worktreeId: string;
  worktreeSelector: string;
  worktreeName: string;
  worktreePath: string;
  repoName: string;
}

const DEDUPE_WINDOW_MS = 12000;

export class LocalNotificationService {
  private static instance: LocalNotificationService | null = null;
  private abilityContext: common.UIAbilityContext | null = null;
  private isForeground: boolean = true;
  private activeChatSessionId: string = '';
  private nextNotificationId: number = 1001;
  private recentDedupeTimestamps: Map<string, number> = new Map();
  private bgKeepAliveRunning: boolean = false;
  private bgStopTimerId: number = -1;
  private permissionRequestedOnce: boolean = false;

  static getInstance(): LocalNotificationService {
    if (!LocalNotificationService.instance) {
      LocalNotificationService.instance = new LocalNotificationService();
    }
    return LocalNotificationService.instance;
  }

  setAbilityContext(ctx: common.UIAbilityContext): void {
    this.abilityContext = ctx;
  }

  setForegroundState(foreground: boolean): void {
    this.isForeground = foreground;
    if (foreground) {
      this.clearBgStopTimer();
      this.stopBackgroundKeepAlive().catch(() => {});
    }
  }

  isAppForeground(): boolean {
    return this.isForeground;
  }

  setActiveChatSession(sessionId: string): void {
    this.activeChatSessionId = sessionId;
  }

  getActiveChatSession(): string {
    return this.activeChatSessionId;
  }

  isBackgroundKeepAliveActive(): boolean {
    return this.bgKeepAliveRunning;
  }

  private clearBgStopTimer(): void {
    if (this.bgStopTimerId >= 0) {
      clearTimeout(this.bgStopTimerId);
      this.bgStopTimerId = -1;
    }
  }

  async isNotificationPermissionGranted(): Promise<boolean> {
    try {
      return await notificationManager.isNotificationEnabled();
    } catch {
      return false;
    }
  }

  async requestNotificationPermission(forcePrompt: boolean = false): Promise<boolean> {
    try {
      const enabled = await notificationManager.isNotificationEnabled();
      if (enabled) {
        return true;
      }
      if (!forcePrompt && this.permissionRequestedOnce) {
        return false;
      }
      this.permissionRequestedOnce = true;
      if (this.abilityContext) {
        await notificationManager.requestEnableNotification(this.abilityContext);
      } else {
        await notificationManager.requestEnableNotification();
      }
      return await notificationManager.isNotificationEnabled();
    } catch (e) {
      hilog.warn(0xFF00, 'OrcaNotify', 'requestNotificationPermission failed: %{public}s', (e as Error).message);
      return false;
    }
  }

  /**
   * Starts HarmonyOS DATA_TRANSFER continuous background task so the E2EE WebSocket stays alive
   * while an Agent task is running in the background. Automatically stops once all tasks finish.
   */
  async startBackgroundKeepAlive(): Promise<boolean> {
    this.clearBgStopTimer();
    if (this.bgKeepAliveRunning) {
      return true;
    }
    if (!this.abilityContext) {
      return false;
    }
    if (!HostStore.getInstance().getNotificationsEnabled() || !HostStore.getInstance().getBackgroundKeepAliveEnabled()) {
      return false;
    }
    try {
      const wantAgentInfo: wantAgent.WantAgentInfo = {
        wants: [
          {
            bundleName: this.abilityContext.abilityInfo.bundleName,
            abilityName: this.abilityContext.abilityInfo.name
          }
        ],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: 9001,
        wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      };
      const agent: WantAgent = await wantAgent.getWantAgent(wantAgentInfo);
      await backgroundTaskManager.startBackgroundRunning(
        this.abilityContext,
        backgroundTaskManager.BackgroundMode.DATA_TRANSFER,
        agent
      );
      this.bgKeepAliveRunning = true;
      hilog.info(0xFF00, 'OrcaNotify', 'Background keep-alive started (DATA_TRANSFER)');
      return true;
    } catch (e) {
      this.bgKeepAliveRunning = false;
      hilog.warn(0xFF00, 'OrcaNotify', 'startBackgroundKeepAlive failed: %{public}s', (e as Error).message);
      return false;
    }
  }

  async stopBackgroundKeepAlive(): Promise<void> {
    this.clearBgStopTimer();
    if (!this.bgKeepAliveRunning || !this.abilityContext) {
      this.bgKeepAliveRunning = false;
      return;
    }
    try {
      await backgroundTaskManager.stopBackgroundRunning(this.abilityContext);
      hilog.info(0xFF00, 'OrcaNotify', 'Background keep-alive stopped');
    } catch (e) {
      hilog.warn(0xFF00, 'OrcaNotify', 'stopBackgroundKeepAlive failed: %{public}s', (e as Error).message);
    } finally {
      this.bgKeepAliveRunning = false;
    }
  }

  /**
   * Schedules stopping background keep-alive a few seconds after all tasks finish
   * so pending local notification delivery completes cleanly before releasing resources.
   */
  scheduleStopBackgroundKeepAlive(delayMs: number = 4000): void {
    if (!this.bgKeepAliveRunning) {
      return;
    }
    this.clearBgStopTimer();
    this.bgStopTimerId = setTimeout(() => {
      this.bgStopTimerId = -1;
      this.stopBackgroundKeepAlive().catch(() => {});
    }, delayMs);
  }

  private shouldSuppressForForeground(): boolean {
    // Only deliver local push notifications when Orca is in the background.
    return this.isForeground;
  }

  private isDuplicate(dedupeKey: string): boolean {
    if (dedupeKey.length === 0) {
      return false;
    }
    const now = Date.now();
    // Prune stale keys periodically
    if (this.recentDedupeTimestamps.size > 60) {
      const expired: string[] = [];
      this.recentDedupeTimestamps.forEach((ts: number, k: string) => {
        if (now - ts > DEDUPE_WINDOW_MS * 3) {
          expired.push(k);
        }
      });
      for (let i = 0; i < expired.length; i++) {
        this.recentDedupeTimestamps.delete(expired[i]);
      }
    }
    const prev = this.recentDedupeTimestamps.get(dedupeKey) ?? 0;
    if (prev > 0 && now - prev < DEDUPE_WINDOW_MS) {
      return true;
    }
    this.recentDedupeTimestamps.set(dedupeKey, now);
    return false;
  }

  private async buildChatWantAgent(payload: LocalAgentNotificationPayload, reqCode: number): Promise<WantAgent | undefined> {
    if (!this.abilityContext) {
      return undefined;
    }
    try {
      const termHandle = payload.terminalHandle ?? '';
      const hasExplicitSession = payload.sessionId.length > 0 || termHandle.length > 0;
      const params: Record<string, Object> = {
        'orcaNotifyTarget': hasExplicitSession ? 'chat' : 'host',
        'hostId': payload.hostId,
        'kind': payload.kind ?? (payload.sessionId.length === 0 && termHandle.length > 0 ? 'terminal' : 'agent-chat'),
        'sessionId': payload.sessionId,
        'terminalHandle': termHandle,
        'tabId': payload.tabId ?? '',
        'sessionTitle': payload.sessionTitle,
        'agent': payload.agent,
        'worktreeId': payload.worktreeId,
        'worktreeSelector': payload.worktreeSelector,
        'worktreeName': payload.worktreeName,
        'worktreePath': payload.worktreePath,
        'repoName': payload.repoName
      };
      const wantAgentInfo: wantAgent.WantAgentInfo = {
        wants: [
          {
            bundleName: this.abilityContext.abilityInfo.bundleName,
            abilityName: this.abilityContext.abilityInfo.name,
            parameters: params
          }
        ],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: reqCode,
        wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      };
      return await wantAgent.getWantAgent(wantAgentInfo);
    } catch (e) {
      hilog.warn(0xFF00, 'OrcaNotify', 'buildChatWantAgent failed: %{public}s', (e as Error).message);
      return undefined;
    }
  }

  async publishAgentNotification(payload: LocalAgentNotificationPayload): Promise<boolean> {
    if (payload.eventKind !== 'test') {
      if (!HostStore.getInstance().getNotificationsEnabled()) {
        return false;
      }
      if (this.shouldSuppressForForeground()) {
        hilog.info(0xFF00, 'OrcaNotify', 'Suppressed notification while app is in foreground: %{public}s', payload.title);
        return false;
      }
      if (this.isDuplicate(payload.dedupeKey)) {
        return false;
      }
    }

    try {
      const enabled = await notificationManager.isNotificationEnabled();
      if (!enabled) {
        return false;
      }
      const notifId = this.nextNotificationId;
      this.nextNotificationId += 1;

      const agent = await this.buildChatWantAgent(payload, notifId);
      const cleanTitle = payload.title.trim().slice(0, 80) || 'KoraDeck 提醒';
      const cleanBody = payload.body.trim().replace(/\s+/g, ' ').slice(0, 160) || '点击查看最新进展';

      const req: notificationManager.NotificationRequest = {
        id: notifId,
        notificationSlotType: notificationManager.SlotType.SOCIAL_COMMUNICATION,
        tapDismissed: true,
        wantAgent: agent,
        content: {
          notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
          normal: {
            title: cleanTitle,
            text: cleanBody,
            additionalText: payload.eventKind === 'attention' ? '需要确认' : (payload.eventKind === 'error' ? '异常' : '已完成')
          }
        }
      };

      await notificationManager.publish(req);
      hilog.info(0xFF00, 'OrcaNotify', 'Published notification #%{public}d: %{public}s', notifId, cleanTitle);
      return true;
    } catch (e) {
      hilog.warn(0xFF00, 'OrcaNotify', 'publishAgentNotification failed: %{public}s', (e as Error).message);
      return false;
    }
  }

  async sendTestNotification(): Promise<boolean> {
    const granted = await this.requestNotificationPermission(true);
    if (!granted) {
      return false;
    }
    return this.publishAgentNotification({
      eventKind: 'test',
      dedupeKey: `test_${Date.now()}`,
      title: 'KoraDeck 本地通知已开启',
      body: '当 Agent 完成任务或需要你手动确认时，你将第一时间收到此类横幅提醒。',
      hostId: '',
      sessionId: '',
      sessionTitle: '',
      agent: '',
      worktreeId: '',
      worktreeSelector: '',
      worktreeName: '',
      worktreePath: '',
      repoName: ''
    });
  }

  /**
   * Consumes a pending notification click navigation saved by EntryAbility (`AppStorage`)
   * and navigates directly to the target NativeChatPage (skipping if already open on that session).
   */
  consumePendingNotificationNavigation(currentSessionId: string = ''): boolean {
    const raw = AppStorage.get<string>('pendingNotificationChatJson');
    if (!raw || raw.length === 0) {
      return false;
    }
    AppStorage.setOrCreate('pendingNotificationChatJson', '');
    try {
      const parsedObj = JSON.parse(raw) as Record<string, Object>;
      const params: NativeChatRouteParams = (parsedObj && parsedObj['params'] && typeof parsedObj['params'] === 'object')
        ? (parsedObj['params'] as NativeChatRouteParams)
        : (parsedObj as Object as NativeChatRouteParams);
      if (!params || !params.hostId || params.hostId.length === 0) {
        return false;
      }
      if (params.sessionId.length > 0 && params.sessionId === currentSessionId) {
        return true;
      }
      if (params.sessionId.length > 0 || (params.terminalHandle && params.terminalHandle.length > 0)) {
        router.pushUrl({
          url: 'pages/NativeChatPage',
          params
        }).catch(() => {});
        return true;
      }
      AppStorage.setOrCreate('v2PendingHostId', params.hostId);
      router.replaceUrl({
        url: 'pages/NativeChatPage'
      }).catch(() => {});
      return true;
    } catch {
      return false;
    }
  }
}
