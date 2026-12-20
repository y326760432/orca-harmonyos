import { NativeChatRouteParams } from '../services/OrcaModels';
import { OrcaBot, OrcaBotChat, OrcaBotsService } from '../services/OrcaBotsService';
import { V2WorkspaceHelper } from '../services/V2WorkspaceHelper';
import { OrcaRpcClient } from '../transport/rpc/OrcaRpcClient';
import { getTheme, ThemePalette } from '../theme/AppTheme';
import { ImmersiveMaterialHelper } from '../theme/ImmersiveMaterialHelper';

@Component
export struct V2BotsSheet {
  @Prop colorScheme: string = 'dark';
  @Prop navBarHeightVp: number = 24;
  @Prop hostId: string = '';
  @Prop hostName: string = '';
  connectHost: (hostId: string) => Promise<OrcaRpcClient> = () => Promise.reject(new Error('主机未连接'));
  onOpenChat: (params: NativeChatRouteParams) => void = () => {};
  onClose: () => void = () => {};

  @State bots: OrcaBot[] = [];
  @State selectedBot: OrcaBot | null = null;
  @State chats: OrcaBotChat[] = [];
  @State phase: 'loading' | 'ready' | 'offline' | 'error' | 'disabled' = 'loading';
  private loadVersion: number = 0;

  aboutToAppear(): void {
    this.load();
  }

  aboutToDisappear(): void {
    this.loadVersion += 1;
  }

  private theme(): ThemePalette {
    return getTheme(this.colorScheme);
  }

  private async load(): Promise<void> {
    const version = ++this.loadVersion;
    const bot = this.selectedBot;
    const hostId = this.hostId;
    this.phase = 'loading';
    let rpc: OrcaRpcClient | null = null;
    try {
      rpc = await this.connectHost(hostId);
      if (!this.isCurrentLoad(version, hostId)) {
        return;
      }
      if (bot) {
        const chats = await OrcaBotsService.listChats(rpc, bot.id);
        if (this.isCurrentLoad(version, hostId)) {
          this.chats = chats.filter((chat: OrcaBotChat) => chat.sessionId !== bot.homeSessionId);
          this.phase = 'ready';
        }
      } else {
        const catalog = await OrcaBotsService.list(rpc);
        if (this.isCurrentLoad(version, hostId)) {
          this.bots = catalog.bots;
          this.phase = catalog.enabled ? 'ready' : 'disabled';
        }
      }
    } catch {
      if (this.isCurrentLoad(version, hostId)) {
        this.phase = rpc?.getSnapshot().state === 'connected' ? 'error' : 'offline';
      }
    }
  }

  private isCurrentLoad(version: number, hostId: string): boolean {
    return this.loadVersion === version && this.hostId === hostId;
  }

  private selectBot(bot: OrcaBot): void {
    this.selectedBot = bot;
    this.chats = [];
    this.load();
  }

  private backToBots(): void {
    this.selectedBot = null;
    this.chats = [];
    this.load();
  }

  private openHome(bot: OrcaBot): void {
    if (bot.homeSessionId) {
      this.openChat(bot, { sessionId: bot.homeSessionId, title: `${bot.name} · 主会话`, lastActivityAt: 0 });
    }
  }

  private openChat(bot: OrcaBot, chat: OrcaBotChat): void {
    if (this.phase === 'ready' && this.selectedBot?.id === bot.id) {
      this.onOpenChat(OrcaBotsService.chatRoute(this.hostId, bot, chat));
    }
  }

  private agentLabel(agent: string): string {
    return agent ? V2WorkspaceHelper.formatAgentDisplayName(agent) : '';
  }

  private botSubtitle(bot: OrcaBot): string {
    const agent = this.agentLabel(bot.agent);
    if (!bot.paused) {
      return agent;
    }
    return agent ? `${agent} · 已暂停` : '已暂停';
  }

  private formatActivity(timestamp: number): string {
    if (timestamp <= 0) {
      return '';
    }
    const date = new Date(timestamp);
    const now = new Date();
    if (date.toDateString() === now.toDateString()) {
      return `今天 ${String(date.getHours()).padStart(2, '0')}:${String(date.getMinutes()).padStart(2, '0')}`;
    }
    const yesterday = new Date(now.getFullYear(), now.getMonth(), now.getDate() - 1);
    if (date.toDateString() === yesterday.toDateString()) {
      return '昨天';
    }
    const day = `${date.getMonth() + 1}月${date.getDate()}日`;
    return date.getFullYear() === now.getFullYear() ? day : `${date.getFullYear()}年${day}`;
  }

  @Builder
  private circleButton(label: string, icon: Resource, action: () => void) {
    Button({ type: ButtonType.Circle }) {
      SymbolGlyph(icon).fontSize(16).fontColor([this.theme().textSecondary])
    }
    .width(44)
    .height(44)
    .backgroundColor(Color.Transparent)
    .systemMaterial(ImmersiveMaterialHelper.floatingButton(this.theme().isDark))
    .accessibilityText(label)
    .onClick(action)
  }

  @Builder
  private row(title: string, subtitle: string, initial: string, home: boolean, action: () => void) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 10 }) {
        if (initial || home) {
          Stack({ alignContent: Alignment.Center }) {
            if (home) {
              SymbolGlyph($r('sys.symbol.robot')).fontSize(17).fontColor([this.theme().textSecondary])
            } else {
              Text(initial).fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.theme().textSecondary)
            }
          }
          .width(34)
          .height(34)
          .borderRadius(11)
          .backgroundColor(this.theme().accentSoftBg)
        }
        Column({ space: 3 }) {
          Text(title)
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.theme().textPrimary)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (subtitle) {
            Text(subtitle).fontSize(13).fontColor(this.theme().textMuted)
          }
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([this.theme().textMuted])
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .constraintSize({ minHeight: 59 })
    .padding({ left: 12, right: 12, top: 8, bottom: 8 })
    .backgroundColor(Color.Transparent)
    .borderRadius(12)
    .accessibilityText(subtitle ? `${title}，${subtitle}` : title)
    .onClick(action)
  }

  @Builder
  private botList() {
    Column() {
      ForEach(this.bots, (bot: OrcaBot, index: number) => {
        if (index > 0) {
          Divider().color(this.theme().divider)
        }
        this.row(bot.name, this.botSubtitle(bot),
          Array.from(bot.name)[0], false, () => this.selectBot(bot))
      }, (bot: OrcaBot, index: number) =>
        `${bot.id}:${bot.name}:${bot.agent}:${bot.paused}:${bot.homeSessionId}:${bot.homeAgent}:${bot.folderWorkspaceId}:${index === 0}`)
    }
    .width('100%')
    .borderRadius(18)
    .border({ width: 1, color: this.theme().glassBorder })
    .backgroundColor(this.theme().glassCardBg)
  }

  @Builder
  private botChats(bot: OrcaBot) {
    Column({ space: 12 }) {
      Column() {
        if (bot.homeSessionId) {
          this.row('主会话', this.agentLabel(bot.homeAgent || bot.agent), '', true, () => this.openHome(bot))
        } else {
          Text('此 Bot 尚无主会话，请在电脑端打开后刷新。')
            .fontSize(13).fontColor(this.theme().textMuted).padding(12)
        }
      }
      .width('100%')
      .borderRadius(18)
      .alignItems(HorizontalAlign.Start)
      .border({ width: 1, color: this.theme().glassBorder })
      .backgroundColor(this.theme().glassCardBg)

      Text('历史会话').fontSize(13).fontWeight(FontWeight.Medium).fontColor(this.theme().textMuted)
        .padding({ left: 4 })
      if (this.chats.length === 0) {
        Text('暂无历史会话').fontSize(13).fontColor(this.theme().textMuted).padding({ left: 12, top: 4, bottom: 12 })
      } else {
        Column() {
          ForEach(this.chats, (chat: OrcaBotChat, index: number) => {
            if (index > 0) {
              Divider().color(this.theme().divider)
            }
            this.row(chat.title, this.formatActivity(chat.lastActivityAt), '', false, () => this.openChat(bot, chat))
          }, (chat: OrcaBotChat, index: number) => `${bot.id}:${chat.sessionId}:${chat.title}:${chat.lastActivityAt}:${index === 0}`)
        }
        .width('100%')
        .borderRadius(18)
        .border({ width: 1, color: this.theme().glassBorder })
        .backgroundColor(this.theme().glassCardBg)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  private stateBody() {
    Column({ space: 9 }) {
      if (this.phase === 'loading') {
        LoadingProgress().width(22).height(22).color(this.theme().accent)
        Text(this.selectedBot ? '正在读取 Bot 会话…' : '正在读取 Bots…').fontSize(14).fontColor(this.theme().textMuted)
      } else {
        if (this.phase === 'ready' || this.phase === 'disabled') {
          SymbolGlyph($r('sys.symbol.robot')).fontSize(22).fontColor([this.theme().textMuted])
        }
        Text(this.stateTitle()).fontSize(15).fontWeight(FontWeight.Medium).fontColor(this.theme().textPrimary)
        if (this.phase === 'ready' || this.phase === 'disabled') {
          Text(this.phase === 'disabled' ? '在电脑端 Orca 的设置中启用 Bots 后刷新。' : '在电脑端 Orca 创建 Bot 后刷新。')
            .fontSize(13).fontColor(this.theme().textMuted).textAlign(TextAlign.Center)
        }
        Button(this.phase === 'ready' || this.phase === 'disabled' ? '刷新' : '重试')
          .height(44).fontSize(14).fontColor(this.theme().textPrimary)
          .backgroundColor(this.theme().glassCardBg).borderRadius(14)
          .border({ width: 1, color: this.theme().glassBorder }).onClick(() => this.load())
      }
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
    .padding({ left: 8, right: 8, bottom: 12 })
  }

  private stateTitle(): string {
    switch (this.phase) {
      case 'offline': return '主机离线，暂时无法连接';
      case 'error': return this.selectedBot ? '无法读取 Bot 会话' : '无法读取 Bots';
      case 'disabled': return '主机尚未启用 Bots';
      default: return '暂无 Bot';
    }
  }

  build() {
    Column({ space: 14 }) {
      Row({ space: 8 }) {
        if (this.selectedBot) {
          this.circleButton('返回 Bots', $r('sys.symbol.chevron_left'), () => this.backToBots())
        }
        Column({ space: 3 }) {
          Text(this.selectedBot?.name || 'Bots')
            .fontSize(20).fontWeight(FontWeight.Bold).fontColor(this.theme().textPrimary)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.hostName).fontSize(13).fontColor(this.theme().textMuted).maxLines(1)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        this.circleButton('关闭', $r('sys.symbol.xmark'), this.onClose)
      }
      .width('100%')
      if (this.phase !== 'ready' || (!this.selectedBot && this.bots.length === 0)) {
        this.stateBody()
      } else {
        Scroll() {
          if (this.selectedBot) {
            this.botChats(this.selectedBot)
          } else {
            this.botList()
          }
        }
        .width('100%')
        .layoutWeight(1)
        .align(Alignment.TopStart)
        .scrollBar(BarState.Auto)
      }
    }
    .width('100%')
    .height('100%')
    .padding({ left: 18, right: 18, top: 16, bottom: Math.max(18, this.navBarHeightVp + 10) })
  }
}
