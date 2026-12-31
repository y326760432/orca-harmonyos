import { V2HiddenDrawerItem } from '../services/V2WorkspaceHelper';
import { getTheme, ThemePalette } from '../theme/AppTheme';
import { ImmersiveMaterialHelper } from '../theme/ImmersiveMaterialHelper';

@Component
export struct V2HiddenItemsSheet {
  @Prop colorScheme: string = 'dark';
  @Prop navBarHeightVp: number = 24;
  @Prop hostName: string = '';
  @Prop groups: V2HiddenDrawerItem[] = [];
  @Prop sessions: V2HiddenDrawerItem[] = [];
  @Prop kind: 'group' | 'session' = 'group';
  @Prop phase: 'loading' | 'ready' | 'error' = 'loading';
  @Prop notice: string = '';
  @Prop failedId: string = '';
  @Prop saving: boolean = false;
  onSelect: (kind: 'group' | 'session') => void = () => {};
  onRestore: (id: string) => void = () => {};
  onRetry: () => void = () => {};
  onClose: () => void = () => {};

  private theme(): ThemePalette {
    return getTheme(this.colorScheme);
  }

  private itemsFor(kind: 'group' | 'session'): V2HiddenDrawerItem[] {
    return kind === 'group' ? this.groups : this.sessions;
  }

  @Builder
  private tab(label: string, kind: 'group' | 'session') {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 6 }) {
        Text(label)
          .fontSize(14)
          .fontWeight(this.kind === kind ? FontWeight.Medium : FontWeight.Normal)
          .fontColor(this.kind === kind ? this.theme().textPrimary : this.theme().textSecondary)
        if (this.phase === 'ready') {
          Text(this.itemsFor(kind).length.toString())
            .fontSize(12)
            .fontColor(this.theme().textMuted)
        }
      }
    }
    .height(42)
    .layoutWeight(1)
    .border({ width: 1, radius: 14, color: this.kind === kind ? this.theme().glassBorder : Color.Transparent })
    .backgroundColor(this.kind === kind ? this.theme().pageBg : Color.Transparent)
    .accessibilityText(`${label}${this.phase === 'ready' ? ` ${this.itemsFor(kind).length}` : ''}${this.kind === kind ? '，已选中' : ''}`)
    .onClick(() => this.onSelect(kind))
  }

  @Builder
  private row(item: V2HiddenDrawerItem) {
    Row({ space: 9 }) {
      Stack({ alignContent: Alignment.Center }) {
        SymbolGlyph(this.kind === 'group' ? $r('sys.symbol.folder') : $r('sys.symbol.message'))
          .fontSize(17)
          .fontColor([this.theme().textSecondary])
      }
      .width(32)
      .height(32)
      .borderRadius(10)
      .backgroundColor(this.theme().accentSoftBg)

      Column({ space: 3 }) {
        Text(item.title)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.theme().textPrimary)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (item.detail.length > 0) {
          Text(item.detail)
            .fontSize(12)
            .fontColor(this.theme().textMuted)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        if (item.id === this.failedId) {
          Text('保存失败，请重试。')
            .fontSize(12)
            .fontColor(this.theme().dangerSoftText)
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Button(item.id === this.failedId ? '重试' : '取消隐藏', { type: ButtonType.Normal })
        .height(44)
        .padding({ left: 10, right: 10 })
        .fontSize(13)
        .fontColor(this.theme().textPrimary)
        .backgroundColor(this.theme().glassCardBg)
        .border({ width: 1, radius: 15, color: this.theme().divider })
        .enabled(!this.saving)
        .accessibilityText(`${item.id === this.failedId ? '重试取消隐藏' : '取消隐藏'} ${item.title}`)
        .onClick(() => this.onRestore(item.id))
    }
    .width('100%')
    .constraintSize({ minHeight: 62 })
    .padding({ top: 8, bottom: 8 })
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  private body() {
    if (this.phase !== 'ready' || this.itemsFor(this.kind).length === 0) {
      Column({ space: 9 }) {
        if (this.phase === 'loading') {
          LoadingProgress().width(24).height(24).color(this.theme().accent)
          Text('正在读取隐藏记录…').fontSize(14).fontColor(this.theme().textMuted)
        } else if (this.phase === 'error') {
          Text('无法读取本机隐藏记录').fontSize(14).fontColor(this.theme().textSecondary)
          Button('重试')
            .height(44)
            .fontSize(14)
            .fontColor(this.theme().buttonPrimaryText)
            .backgroundColor(this.theme().buttonPrimaryBg)
            .onClick(() => this.onRetry())
        } else {
          SymbolGlyph(this.kind === 'group' ? $r('sys.symbol.folder') : $r('sys.symbol.message'))
            .fontSize(24)
            .fontColor([this.theme().textMuted])
          Text(this.kind === 'group' ? '没有隐藏的分组' : '没有隐藏的会话')
            .fontSize(14)
            .fontColor(this.theme().textMuted)
        }
      }
      .width('100%')
      .layoutWeight(1)
      .justifyContent(FlexAlign.Center)
    } else {
      Scroll() {
        Column() {
          ForEach(this.itemsFor(this.kind), (item: V2HiddenDrawerItem, index: number) => {
            if (index > 0) {
              Divider().color(this.theme().divider).strokeWidth(1)
            }
            this.row(item)
          }, (item: V2HiddenDrawerItem, index: number) => `${item.id}:${item.title}:${item.detail}:${index === 0}`)
        }
        .width('100%')
      }
      .width('100%')
      .layoutWeight(1)
      .align(Alignment.TopStart)
      .scrollBar(BarState.Auto)
    }
  }

  build() {
    Column({ space: 14 }) {
      Column({ space: 4 }) {
        Row({ space: 10 }) {
          Text('已隐藏')
            .fontSize(20)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme().textPrimary)
            .layoutWeight(1)

          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.xmark')).fontSize(14).fontColor([this.theme().textSecondary])
          }
          .width(38)
          .height(38)
          .backgroundColor(Color.Transparent)
          .systemMaterial(ImmersiveMaterialHelper.floatingButton(this.theme().isDark))
          .accessibilityText('关闭')
          .onClick(() => this.onClose())
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        if (this.hostName.length > 0) {
          Text(this.hostName)
            .fontSize(13)
            .fontColor(this.theme().textSecondary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)

      Row({ space: 4 }) {
        this.tab('分组', 'group')
        this.tab('会话', 'session')
      }
      .width('100%')
      .padding(4)
      .borderRadius(14)
      .backgroundColor(this.theme().accentSoftBg)

      this.body()

      if (this.notice.length > 0) {
        Row({ space: 7 }) {
          SymbolGlyph($r('sys.symbol.checkmark')).fontSize(15).fontColor([this.theme().textSecondary])
          Text(this.notice).fontSize(13).fontColor(this.theme().textSecondary).layoutWeight(1)
        }
        .width('100%')
        .padding(9)
        .borderRadius(12)
        .border({ width: 1, color: this.theme().divider })
        .backgroundColor(this.theme().glassCardBg)
      }
    }
    .width('100%')
    .height('100%')
    .padding({ left: 18, right: 18, top: 20, bottom: Math.max(18, this.navBarHeightVp + 10) })
  }
}
