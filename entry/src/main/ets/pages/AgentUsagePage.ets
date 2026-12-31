import { promptAction, router } from '@kit.ArkUI';
import { CalmLightBackdrop } from '../components/CalmLightBackdrop';
import { SettingsTitleBar, settingsTitleOptions } from '../components/SettingsTitleBar';
import {
  AgentUsageAccount, AgentUsageBalance, AgentUsageGroup, AgentUsageProvider, AgentUsageService, AgentUsageSnapshot,
  AgentUsageWindow
} from '../services/AgentUsageService';
import { HostStore, UsageDisplayMode } from '../storage/HostStore';
import { getTheme, ThemePalette } from '../theme/AppTheme';
import { HostSessionManager } from '../transport/rpc/HostSessionManager';
import { OrcaRpcClient } from '../transport/rpc/OrcaRpcClient';

interface AgentUsageRouteParams {
  hostId: string;
}

@Entry
@Component
struct AgentUsagePage {
  @StorageProp('colorScheme') colorScheme: string = 'dark';
  @StorageProp('statusBarHeightVp') statusBarHeightVp: number = 36;
  @StorageProp('navBarHeightVp') navBarHeightVp: number = 24;
  @State hostName: string = '';
  @State snapshot: AgentUsageSnapshot | undefined = undefined;
  @State loading: boolean = true;
  @State refreshing: boolean = false;
  @State loadError: string = '';
  @State switchingKey: string = '';
  @State failedSwitchKey: string = '';
  @State switchError: string = '';
  @State usageDisplayMode: UsageDisplayMode = 'remaining';
  private hostId: string = '';
  private mounted: boolean = false;
  private reading: boolean = false;
  private navStack: NavPathStack = new NavPathStack();

  private theme(): ThemePalette {
    return getTheme(this.colorScheme);
  }

  aboutToAppear(): void {
    this.mounted = true;
    this.usageDisplayMode = HostStore.getInstance().getUsageDisplayMode();
    const params = router.getParams() as AgentUsageRouteParams | undefined;
    const host = params?.hostId ? HostStore.getInstance().getHostById(params.hostId) : null;
    if (!host) {
      this.loading = false;
      return;
    }
    this.hostId = host.id;
    this.hostName = host.name;
    this.snapshot = AgentUsageService.cached(host.id);
    this.readUsage(false);
  }

  aboutToDisappear(): void {
    this.mounted = false;
  }

  private async connectHost(): Promise<OrcaRpcClient> {
    const manager = HostSessionManager.getInstance();
    const active = manager.getActiveRpc(this.hostId);
    if (active?.getSnapshot().state === 'connected') {
      return active;
    }
    try {
      return (await manager.ensureConnected(this.hostId)).rpc;
    } catch {
      throw new Error('暂时无法连接当前主机，请检查连接后重试');
    }
  }

  private async readUsage(force: boolean): Promise<void> {
    if (!this.hostId || this.reading || this.switchingKey.length > 0) {
      return;
    }
    this.reading = true;
    this.loading = this.snapshot === undefined;
    this.loadError = '';
    try {
      const rpc = await this.connectHost();
      const snapshot = await AgentUsageService.load(rpc, this.hostId, force);
      if (this.mounted) {
        this.snapshot = snapshot;
        this.failedSwitchKey = '';
        this.switchError = '';
      }
    } catch (error) {
      if (this.mounted) {
        this.loadError = (error as Error).message.startsWith('RPC ') ? '读取账号用量超时，请重试' :
          ((error as Error).message || '无法读取账号用量，请重试');
      }
    } finally {
      this.reading = false;
      if (this.mounted) {
        this.loading = false;
        this.refreshing = false;
      }
    }
  }

  private accountKey(provider: AgentUsageProvider, account: AgentUsageAccount): string {
    return `${provider.id}:${account.target.runtime}:${account.target.wslDistro ?? ''}:${account.id ?? 'system'}`;
  }

  private async switchAccount(provider: AgentUsageProvider, account: AgentUsageAccount): Promise<void> {
    if (this.reading || this.refreshing || this.switchingKey.length > 0 || this.loadError.length > 0 || account.current) {
      return;
    }
    const key = this.accountKey(provider, account);
    this.switchingKey = key;
    this.failedSwitchKey = '';
    this.switchError = '';
    let switchAccepted = false;
    try {
      const rpc = await this.connectHost();
      if (!this.mounted) {
        return;
      }
      await AgentUsageService.select(rpc, provider, account);
      switchAccepted = true;
      const confirmed = await AgentUsageService.load(rpc, this.hostId, false);
      if (!this.mounted) {
        return;
      }
      this.snapshot = confirmed;
      const selectedProvider = confirmed.providers.find((item: AgentUsageProvider) => item.id === provider.id);
      const selected = selectedProvider?.accounts.find((item: AgentUsageAccount) => item.current &&
        this.accountKey(provider, item) === key);
      if (!selected) {
        this.loadError = '主机尚未确认当前账号，请下拉刷新后再试';
        return;
      }
      try {
        promptAction.showToast({ message: '账号已切换', duration: 1800 });
      } catch {
        // The current badge already reflects the confirmed switch.
      }
      if (selected.groups.length === 0 && selected.balances.length === 0) {
        await this.refreshSelectedUsage(rpc, provider.id);
      }
    } catch (error) {
      if (this.mounted) {
        if (switchAccepted || (error as Error).message.startsWith('RPC ')) {
          this.loadError = '暂时无法确认当前账号，请下拉刷新后再试';
        } else {
          this.failedSwitchKey = key;
          this.switchError = (error as Error).message || '账号切换失败，请重试';
        }
      }
    } finally {
      if (this.mounted) {
        this.switchingKey = '';
      }
    }
  }

  private async refreshSelectedUsage(rpc: OrcaRpcClient, providerId: string): Promise<void> {
    try {
      const fresh = await AgentUsageService.load(rpc, this.hostId, false, providerId);
      if (this.mounted) {
        this.snapshot = fresh;
      }
    } catch {
      // Retain the confirmed account and any data from the last snapshot.
    }
  }

  private formatTime(timestamp: number, fullDate: boolean = false): string {
    const date = new Date(timestamp);
    const month = date.getMonth() + 1;
    const day = date.getDate();
    const hour = `${date.getHours()}`.padStart(2, '0');
    const minute = `${date.getMinutes()}`.padStart(2, '0');
    const dateLabel = fullDate
      ? `${date.getFullYear()}-${String(month).padStart(2, '0')}-${String(day).padStart(2, '0')}`
      : `${month}/${day}`;
    return `${dateLabel} ${hour}:${minute}`;
  }

  private providerIcon(id: string): Resource | undefined {
    switch (id) {
      case 'codex': return $r('app.media.ic_agent_codex');
      case 'claude': return $r('app.media.ic_agent_claude');
      case 'antigravity': return $r('app.media.ic_agent_antigravity');
      case 'deepseek': return $r('app.media.ic_agent_dsh');
      case 'copilot': return $r('app.media.ic_agent_copilot');
      case 'gemini': return $r('app.media.ic_agent_gemini');
      case 'kimi': return $r('app.media.ic_agent_kimi');
      case 'grok': return $r('app.media.ic_agent_grok');
      case 'cursor': return $r('app.media.ic_agent_cursor');
      default: return undefined;
    }
  }

  private setUsageDisplayMode(mode: UsageDisplayMode): void {
    if (this.usageDisplayMode === mode) {
      return;
    }
    this.usageDisplayMode = mode;
    HostStore.getInstance().setUsageDisplayMode(mode).catch(() => {
      // Keep the updated display mode in memory if persisting fails.
    });
  }

  private clampedUsed(window: AgentUsageWindow): number {
    return Math.min(100, Math.max(0, window.usedPercent));
  }

  private windowDisplayValue(window: AgentUsageWindow): number {
    const used = this.clampedUsed(window);
    return this.usageDisplayMode === 'remaining' ? Math.max(0, 100 - used) : used;
  }

  private formatPercent(value: number): string {
    const clamped = Math.min(100, Math.max(0, value));
    const rounded = Math.round(clamped * 10) / 10;
    return Number.isInteger(rounded) ? `${rounded}` : rounded.toFixed(1);
  }

  private windowDisplayLabel(window: AgentUsageWindow): string {
    const prefix = this.usageDisplayMode === 'remaining' ? '剩余' : '已用';
    return `${prefix} ${this.formatPercent(this.windowDisplayValue(window))}%`;
  }

  private usageBarColor(usedPercent: number): string {
    if (usedPercent >= 80) {
      return this.theme().dangerSoftText;
    }
    if (usedPercent >= 50) {
      return this.theme().warningInk;
    }
    return this.theme().greenSoftText;
  }

  @Builder
  private buildHeader() {
    SettingsTitleBar({ title: '账号与用量' })
  }

  @Builder
  private buildUsageModeOption(mode: UsageDisplayMode, label: string) {
    Button(label, { type: ButtonType.Normal })
      .constraintSize({ minWidth: 48 })
      .height(26)
      .padding({ left: 10, right: 10 })
      .fontSize(12)
      .fontWeight(this.usageDisplayMode === mode ? FontWeight.Medium : FontWeight.Normal)
      .fontColor(this.usageDisplayMode === mode ? this.theme().buttonPrimaryText : this.theme().textMuted)
      .backgroundColor(this.usageDisplayMode === mode ? this.theme().accent : Color.Transparent)
      .borderRadius(13)
      .accessibilityText(`显示${label}额度${this.usageDisplayMode === mode ? '，已选中' : ''}`)
      .onClick(() => this.setUsageDisplayMode(mode))
  }

  @Builder
  private buildUsageModeSwitch() {
    Row({ space: 2 }) {
      this.buildUsageModeOption('remaining', '剩余')
      this.buildUsageModeOption('used', '已用')
    }
    .padding(3)
    .borderRadius(16)
    .backgroundColor(this.theme().glassCardBg)
    .border({ width: 1, color: this.theme().glassBorder })
  }

  @Builder
  private buildWindow(window: AgentUsageWindow) {
    Column({ space: 4 }) {
      Row({ space: 8 }) {
        Text(window.label)
          .fontSize(12)
          .fontColor(this.theme().textSecondary)
          .layoutWeight(1)
        Text(this.windowDisplayLabel(window))
          .fontSize(12)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.clampedUsed(window) >= 80 ? this.theme().dangerSoftText : this.theme().textPrimary)
      }
      .width('100%')
      Progress({ value: this.windowDisplayValue(window), total: 100, type: ProgressType.Linear })
        .width('100%')
        .style({ strokeWidth: 6 })
        .color(this.usageBarColor(this.clampedUsed(window)))
        .backgroundColor(this.theme().buttonSecondaryBg)
        .accessibilityText(`${window.label}${this.windowDisplayLabel(window)}`)
      if (window.resetsAt > 0) {
        Text(`重置于 ${this.formatTime(window.resetsAt)}`)
          .fontSize(11)
          .fontColor(this.theme().textMuted)
      }
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }

  @Builder
  private buildAccount(provider: AgentUsageProvider, account: AgentUsageAccount, index: number) {
    Column({ space: 8 }) {
      Row({ space: 6 }) {
        Text(account.label)
          .layoutWeight(1)
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.theme().textPrimary)
          .wordBreak(WordBreak.BREAK_WORD)
        if (account.plan) {
          Text(account.plan).fontSize(11).fontColor(this.theme().textMuted)
        }
        if (account.current) {
          Text('当前').fontSize(11).fontColor(this.theme().accentSoftText)
        } else if (provider.switchScope && provider.accounts.length > 1 && account.selectable) {
          Button(this.switchingKey === this.accountKey(provider, account) ? '切换中' :
            this.failedSwitchKey === this.accountKey(provider, account) ? '重试' : '切换')
            .height(34)
            .padding({ left: 10, right: 10 })
            .fontSize(12)
            .borderRadius(9)
            .backgroundColor(this.theme().accentSoftBg)
            .fontColor(this.theme().accentSoftText)
            .accessibilityText(`切换 ${account.label}`)
            .enabled(!this.refreshing && !this.switchingKey && !this.loadError)
            .onClick(() => this.switchAccount(provider, account))
        }
      }
      .width('100%')
      if (this.failedSwitchKey === this.accountKey(provider, account)) {
        Text(this.switchError).fontSize(12).fontColor(this.theme().dangerSoftText)
      }
      if (account.message) {
        Text(account.message).fontSize(12).fontColor(this.theme().textMuted)
      }
      ForEach(account.groups, (group: AgentUsageGroup) => {
        Column({ space: 8 }) {
          if (group.label) {
            Text(group.label).fontSize(12).fontWeight(FontWeight.Medium).fontColor(this.theme().textSecondary)
          }
          ForEach(group.windows, (window: AgentUsageWindow) => this.buildWindow(window))
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      })
      ForEach(account.balances, (balance: AgentUsageBalance) => {
        Row({ space: 8 }) {
          Text('可用余额').layoutWeight(1).fontSize(12).fontColor(this.theme().textSecondary)
          Text(`${balance.currency} ${balance.amount.toFixed(2)}`)
            .fontSize(18)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme().textPrimary)
        }
        .width('100%')
      })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 14, right: 14, top: index === 0 ? 0 : 10, bottom: 13 })
    .border({ width: { top: index === 0 ? 0 : 1 }, color: this.theme().divider })
  }

  @Builder
  private buildProvider(provider: AgentUsageProvider) {
    Column() {
      Row({ space: 8 }) {
        if (this.providerIcon(provider.id)) {
          Image(this.providerIcon(provider.id))
            .width(21)
            .height(21)
            .objectFit(ImageFit.Contain)
            .fillColor(provider.id === 'codex' ? this.theme().textPrimary : undefined)
        }
        Text(provider.name).layoutWeight(1).fontSize(16).fontWeight(FontWeight.Bold).fontColor(this.theme().textPrimary)
        if (provider.switchScope && provider.accounts.length > 1) {
          Text(provider.switchScope).fontSize(11).fontColor(this.theme().textMuted)
        }
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 13, bottom: 10 })
      ForEach(provider.accounts, (account: AgentUsageAccount, index: number) => this.buildAccount(provider, account, index),
        (account: AgentUsageAccount) => `${this.accountKey(provider, account)}:${account.current}:${account.message}`)
    }
    .width('100%')
    .backgroundColor(this.theme().glassCardBg)
    .border({ width: 1, color: this.theme().glassBorder })
    .borderRadius(16)
    .clip(true)
  }

  @Builder
  private buildEmptyState(title: string, detail: string, retry: boolean = false) {
    Column({ space: 8 }) {
      Image(retry ? $r('app.media.horca_pair') : $r('app.media.horca_orca'))
        .width(108).height(72).objectFit(ImageFit.Contain).margin({ bottom: 12 }).accessibilityLevel('no')
      Text(title).fontSize(17).fontWeight(FontWeight.Medium).fontColor(this.theme().textPrimary)
      Text(detail).fontSize(14).textAlign(TextAlign.Center).fontColor(this.theme().textMuted)
      if (retry) {
        Button('重试')
          .fontSize(13)
          .backgroundColor(this.theme().buttonPrimaryBg)
          .fontColor(this.theme().buttonPrimaryText)
          .onClick(() => this.readUsage(true))
      }
    }
    .width('100%')
    .padding({ top: 44, bottom: 44, left: 18, right: 18 })
    .backgroundColor(this.theme().glassCardBg)
    .border({ width: 1, color: this.theme().glassBorder })
    .borderRadius(16)
  }

  @Builder
  private buildUsage() {
    Column({ space: 12 }) {
      if (this.hostName) {
        Row({ space: 10 }) {
          Text(this.hostName)
            .layoutWeight(1)
            .fontSize(14)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme().textPrimary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.snapshot && this.snapshot.providers.length > 0) {
            this.buildUsageModeSwitch()
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }

      if (!this.hostId && !this.loading) {
        this.buildEmptyState('暂无已连接主机', '配对主机后可查看 Agent 账号用量。')
      } else if (this.loading && !this.snapshot) {
        Row({ space: 8 }) {
          LoadingProgress().width(20).height(20).color(this.theme().accent)
          Text('正在读取账号用量…').fontSize(13).fontColor(this.theme().textMuted)
        }
        .padding(16)
        .width('100%')
        .justifyContent(FlexAlign.Center)
      } else if (this.loadError && !this.snapshot) {
        this.buildEmptyState('无法读取账号用量', this.loadError, true)
      } else if (this.snapshot) {
        if (this.loadError) {
          Text(`${this.loadError}。显示上次读取的数据。`)
            .fontSize(12)
            .fontColor(this.theme().textSecondary)
            .width('100%')
            .padding(10)
            .borderRadius(9)
            .backgroundColor(this.theme().warningCardBg)
        }
        if (this.snapshot.providers.length === 0) {
          this.buildEmptyState('暂无已配置的 Agent 账号', '在主机的桌面端设置中添加账号后，可在此查看用量。')
        } else {
          ForEach(this.snapshot.providers, (provider: AgentUsageProvider) => this.buildProvider(provider),
            (provider: AgentUsageProvider) => `${provider.id}:${this.snapshot?.capturedAt}:${this.usageDisplayMode}`)
          Text(`更新于 ${this.formatTime(this.snapshot.capturedAt, true)}`)
            .width('100%')
            .textAlign(TextAlign.Center)
            .fontSize(12)
            .fontColor(this.theme().textMuted)
        }
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 4, bottom: this.navBarHeightVp + 16 })
  }

  build() {
    Stack() {
      CalmLightBackdrop({ colorScheme: this.colorScheme, waveStrength: 0.5 })
      Navigation(this.navStack) {
        Refresh({ refreshing: $$this.refreshing }) {
          Scroll() {
            this.buildUsage()
          }
          .width('100%')
          .height('100%')
          .align(Alignment.Top)
          .scrollBar(BarState.Auto)
        }
        .height('100%')
        .width('100%')
        .pullToRefresh(this.hostName.length > 0 && !this.loading && !this.switchingKey)
        .onRefreshing(() => this.readUsage(true))
      }
      .mode(NavigationMode.Stack)
      .titleMode(NavigationTitleMode.Mini)
      .hideBackButton(true)
      .title(
        { builder: this.buildHeader(), height: this.statusBarHeightVp + 66 },
        settingsTitleOptions(this.theme().isDark)
      )
      .height('100%')
      .width('100%')
      .backgroundColor(Color.Transparent)
    }
    .height('100%')
    .width('100%')
    .backgroundColor(this.theme().pageBg)
  }
}
