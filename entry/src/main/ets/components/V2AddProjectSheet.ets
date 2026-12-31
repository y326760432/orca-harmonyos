import { promptAction } from '@kit.ArkUI';
import { OrcaRpcClient } from '../transport/rpc/OrcaRpcClient';
import { OrcaNativeService, ServerDirEntry } from '../services/OrcaNativeService';
import { getTheme, ThemePalette } from '../theme/AppTheme';
import { ImmersiveMaterialHelper } from '../theme/ImmersiveMaterialHelper';

type AddProjectMode = 'existing' | 'create' | 'clone';

interface DirBreadcrumb {
  label: string;
  path: string;
}

@Component
export struct V2AddProjectSheet {
  @Prop colorScheme: string = 'dark';
  @Prop navBarHeightVp: number = 24;
  rpcClient: OrcaRpcClient | null = null;
  onClose: () => void = () => {};
  onProjectAdded: (addedName: string) => void = () => {};

  @State addProjectMode: AddProjectMode = 'existing';
  @State addProjectPath: string = '';
  @State addProjectDisplayName: string = '';
  @State createProjectName: string = '';
  @State createProjectParentPath: string = '';
  @State createProjectKind: 'git' | 'folder' = 'git';
  @State cloneRepoUrl: string = '';
  @State cloneDestination: string = '';
  @State cloneFolderName: string = '';
  @State isSubmitting: boolean = false;

  @State showDirBrowser: boolean = false;
  @State browseCurrentPath: string = '';
  @State browsePathFlavor: string = 'posix';
  @State browseIsGitRepo: boolean = false;
  @State browseEntries: ServerDirEntry[] = [];
  @State browseSearchText: string = '';
  @State isBrowsingDir: boolean = false;
  @State browseError: string = '';

  private theme(): ThemePalette {
    return getTheme(this.colorScheme);
  }

  aboutToAppear(): void {
    this.preloadDefaultProjectParent();
  }

  private showToast(msg: string, duration: number = 2200): void {
    try {
      promptAction.showToast({ message: msg, duration });
    } catch {
      // ignore
    }
  }

  private async preloadDefaultProjectParent(): Promise<void> {
    if (!this.rpcClient) {
      return;
    }
    try {
      const defParent = await OrcaNativeService.getDefaultCreateParent(this.rpcClient);
      if (defParent.length > 0) {
        if (this.createProjectParentPath.length === 0) {
          this.createProjectParentPath = defParent;
        }
        if (this.cloneDestination.length === 0) {
          this.cloneDestination = defParent;
        }
        if (this.addProjectPath.length === 0) {
          this.addProjectPath = defParent;
        }
      }
    } catch {
      // optional hint
    }
  }

  private getCurrentActivePath(): string {
    if (this.addProjectMode === 'create') {
      return this.createProjectParentPath;
    }
    if (this.addProjectMode === 'clone') {
      return this.cloneDestination;
    }
    return this.addProjectPath;
  }

  private applySelectedRemotePath(selectedPath: string): void {
    if (this.addProjectMode === 'create') {
      this.createProjectParentPath = selectedPath;
    } else if (this.addProjectMode === 'clone') {
      this.cloneDestination = selectedPath;
    } else {
      this.addProjectPath = selectedPath;
    }
    this.showDirBrowser = false;
  }

  private isWindowsDriveRoot(p: string): boolean {
    return /^[A-Za-z]:[\\/]?$/.test(p.trim());
  }

  private isWindowsPath(p: string): boolean {
    return this.browsePathFlavor === 'win32' || /^[A-Za-z]:[\\/]/.test(p.trim()) || p.includes('\\');
  }

  private joinRemotePath(basePath: string, childName: string): string {
    if (this.isWindowsDriveRoot(childName)) {
      return childName.endsWith('\\') ? childName : `${childName}\\`;
    }
    const win = this.isWindowsPath(basePath);
    if (win && (basePath === '/' || basePath === '\\' || basePath.length === 0)) {
      return childName;
    }
    const sep = win ? '\\' : '/';
    if (basePath.length === 0) {
      return childName;
    }
    if (basePath.endsWith('/') || basePath.endsWith('\\')) {
      return `${basePath}${childName}`;
    }
    return `${basePath}${sep}${childName}`;
  }

  private parentRemotePath(currentPath: string): string {
    const trimmed = currentPath.trim();
    if (trimmed.length === 0 || trimmed === '/' || trimmed === '\\') {
      return '/';
    }
    const win = this.isWindowsPath(trimmed);
    if (win) {
      if (this.isWindowsDriveRoot(trimmed)) {
        return '/';
      }
      const normalized = (trimmed.endsWith('\\') || trimmed.endsWith('/'))
        ? trimmed.slice(0, trimmed.length - 1)
        : trimmed;
      const sepIdx = Math.max(normalized.lastIndexOf('\\'), normalized.lastIndexOf('/'));
      if (sepIdx < 0) {
        return '/';
      }
      const parent = normalized.slice(0, sepIdx);
      if (/^[A-Za-z]:$/.test(parent)) {
        return `${parent}\\`;
      }
      return parent.length > 0 ? parent : '/';
    }
    if (trimmed.length <= 1) {
      return '/';
    }
    const normalized = trimmed.endsWith('/') ? trimmed.slice(0, trimmed.length - 1) : trimmed;
    const slashIdx = normalized.lastIndexOf('/');
    if (slashIdx <= 0) {
      return '/';
    }
    return normalized.slice(0, slashIdx);
  }

  private canBrowseParent(): boolean {
    if (this.isBrowsingDir || this.browseCurrentPath.length === 0) {
      return false;
    }
    return this.browseCurrentPath !== '/' && this.browseCurrentPath !== '\\';
  }

  private async loadRemoteDir(targetPath: string, allowFallback: boolean = false): Promise<void> {
    if (!this.rpcClient) {
      return;
    }
    this.isBrowsingDir = true;
    this.browseError = '';
    this.browseSearchText = '';
    try {
      const candidates: string[] = [targetPath];
      if (allowFallback && targetPath.trim().length > 0) {
        let cur = targetPath.trim();
        for (let hop = 0; hop < 4; hop++) {
          const parent = this.parentRemotePath(cur);
          if (parent === cur || parent === '/' || candidates.includes(parent)) {
            break;
          }
          candidates.push(parent);
          cur = parent;
        }
        if (!candidates.includes('')) {
          candidates.push('');
        }
      }

      let lastErr = '无法读取目录';
      for (let i = 0; i < candidates.length; i++) {
        try {
          const res = await OrcaNativeService.browseServerDir(this.rpcClient, candidates[i]);
          this.browseCurrentPath = res.resolvedPath;
          this.browsePathFlavor = res.pathFlavor;
          this.browseIsGitRepo = res.isGitRepo;
          this.browseEntries = res.entries;
          this.browseError = '';
          return;
        } catch (e) {
          lastErr = (e as Error).message || '无法读取目录';
          const isMissing =
            lastErr.includes('ENOENT') ||
            lastErr.includes('ENOTDIR') ||
            lastErr.includes('not a directory') ||
            lastErr.includes('no such file');
          if (!allowFallback || !isMissing) {
            break;
          }
        }
      }
      this.browseError = lastErr;
    } finally {
      this.isBrowsingDir = false;
    }
  }

  private openDirBrowser(): void {
    this.browseSearchText = '';
    this.browseError = '';
    this.showDirBrowser = true;
    this.loadRemoteDir(this.getCurrentActivePath().trim(), true);
  }

  private getBrowseBreadcrumbs(): DirBreadcrumb[] {
    const out: DirBreadcrumb[] = [];
    const cur = this.browseCurrentPath.trim();
    if (this.browsePathFlavor === 'win32') {
      out.push({ label: '此电脑', path: '/' });
      if (cur.length === 0 || cur === '/' || cur === '\\') {
        return out;
      }
      const normalized = cur.replace(/\//g, '\\');
      const m = /^([A-Za-z]:)\\?(.*)$/.exec(normalized);
      if (m) {
        const driveRoot = `${m[1]}\\`;
        out.push({ label: driveRoot, path: driveRoot });
        const rest = m[2];
        if (rest.length > 0) {
          const parts = rest.split('\\');
          let acc = driveRoot;
          for (let i = 0; i < parts.length; i++) {
            const seg = parts[i].trim();
            if (seg.length === 0) {
              continue;
            }
            acc = acc.endsWith('\\') ? `${acc}${seg}` : `${acc}\\${seg}`;
            out.push({ label: seg, path: acc });
          }
        }
      } else {
        out.push({ label: cur, path: cur });
      }
      return out;
    }

    out.push({ label: '/', path: '/' });
    if (cur.length === 0 || cur === '/') {
      return out;
    }
    const parts = cur.split('/');
    let acc = '';
    for (let i = 0; i < parts.length; i++) {
      const seg = parts[i].trim();
      if (seg.length === 0) {
        continue;
      }
      acc = `${acc}/${seg}`;
      out.push({ label: seg, path: acc });
    }
    return out;
  }

  private getFilteredEntries(): ServerDirEntry[] {
    const q = this.browseSearchText.trim().toLowerCase();
    if (q.length === 0) {
      return this.browseEntries;
    }
    return this.browseEntries.filter((e: ServerDirEntry) => e.name.toLowerCase().includes(q));
  }

  private async handleSubmit(): Promise<void> {
    if (!this.rpcClient || this.isSubmitting) {
      return;
    }
    this.isSubmitting = true;
    try {
      let addedName = '';
      if (this.addProjectMode === 'existing') {
        const res = await OrcaNativeService.addExistingProject(
          this.rpcClient,
          this.addProjectPath,
          this.addProjectDisplayName
        );
        addedName = res.name;
      } else if (this.addProjectMode === 'create') {
        const res = await OrcaNativeService.createNewProject(
          this.rpcClient,
          this.createProjectParentPath,
          this.createProjectName,
          this.createProjectKind
        );
        addedName = res.name;
      } else {
        const res = await OrcaNativeService.cloneGitProject(
          this.rpcClient,
          this.cloneRepoUrl,
          this.cloneDestination,
          this.cloneFolderName
        );
        addedName = res.name;
      }
      this.showToast(`已添加分组：${addedName}`);
      this.onProjectAdded(addedName);
    } catch (e) {
      this.showToast(`添加失败：${(e as Error).message}`, 2800);
    } finally {
      this.isSubmitting = false;
    }
  }

  private submitLabel(): string {
    if (this.addProjectMode === 'create') {
      return this.isSubmitting ? '正在创建...' : '创建并添加';
    }
    if (this.addProjectMode === 'clone') {
      return this.isSubmitting ? '正在克隆...' : '克隆并添加';
    }
    return this.isSubmitting ? '正在添加...' : '添加到分组';
  }

  @Builder
  private buildModeTab(mode: AddProjectMode, label: string) {
    Text(label)
      .fontSize(13)
      .fontWeight(this.addProjectMode === mode ? FontWeight.Medium : FontWeight.Normal)
      .fontColor(this.addProjectMode === mode ? this.theme().accentSoftText : this.theme().textSecondary)
      .backgroundColor(this.addProjectMode === mode ? this.theme().accentSoftBg : this.theme().subCardBg)
      .borderRadius(10)
      .border({
        width: 1,
        color: this.addProjectMode === mode ? this.theme().accent : this.theme().glassBorder
      })
      .padding({ left: 12, right: 12, top: 7, bottom: 7 })
      .layoutWeight(1)
      .textAlign(TextAlign.Center)
      .onClick(() => {
        this.addProjectMode = mode;
      })
  }

  build() {
    Column() {
      if (this.showDirBrowser) {
        Column({ space: 12 }) {
          Row({ space: 10 }) {
            Button() {
              Row({ space: 4 }) {
                SymbolGlyph($r('sys.symbol.chevron_left'))
                  .fontSize(15)
                  .fontColor([this.theme().textSecondary])
                Text('返回')
                  .fontSize(13)
                  .fontColor(this.theme().textSecondary)
              }
            }
            .height(30)
            .padding({ left: 8, right: 10 })
            .backgroundColor(Color.Transparent)
            .backgroundEffect(ImmersiveMaterialHelper.iconGlassEffect(this.theme().isDark))
            .borderRadius(15)
            .border({ width: 1, color: ImmersiveMaterialHelper.specularBorderColor(this.theme().isDark) })
            .onClick(() => {
              this.showDirBrowser = false;
            })

            Text('浏览主机目录')
              .fontSize(16)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.theme().textPrimary)
              .layoutWeight(1)

            Button({ type: ButtonType.Circle }) {
              SymbolGlyph($r('sys.symbol.xmark'))
                .fontSize(14)
                .fontColor([this.theme().textSecondary])
            }
            .width(32)
            .height(32)
            .backgroundColor(Color.Transparent)
            .backgroundEffect(ImmersiveMaterialHelper.iconGlassEffect(this.theme().isDark))
            .border({ width: 1, color: ImmersiveMaterialHelper.specularBorderColor(this.theme().isDark) })
            .visualEffect(ImmersiveMaterialHelper.softBorderLight(this.theme().isDark))
            .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.92 })
            .onClick(() => {
              this.onClose();
            })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          // Breadcrumbs
          Scroll() {
            Row({ space: 6 }) {
              ForEach(this.getBrowseBreadcrumbs(), (crumb: DirBreadcrumb, idx: number) => {
                Row({ space: 4 }) {
                  if (idx > 0) {
                    Text('/')
                      .fontSize(12)
                      .fontColor(this.theme().textMuted)
                  }
                  Text(crumb.label)
                    .fontSize(12)
                    .fontColor(this.theme().accentSoftText)
                    .padding({ left: 6, right: 6, top: 3, bottom: 3 })
                    .backgroundColor(this.theme().subCardBg)
                    .borderRadius(6)
                    .onClick(() => {
                      this.loadRemoteDir(crumb.path);
                    })
                }
              }, (crumb: DirBreadcrumb) => crumb.path)
            }
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
          .width('100%')

          Row({ space: 8 }) {
            TextInput({ placeholder: '筛选子目录...', text: this.browseSearchText })
              .placeholderColor(this.theme().textMuted)
              .fontColor(this.theme().textPrimary)
              .fontSize(13)
              .backgroundColor(this.theme().inputBg)
              .borderRadius(10)
              .border({ width: 1, color: this.theme().glassBorder })
              .height(36)
              .layoutWeight(1)
              .padding({ left: 12, right: 12 })
              .onChange((val: string) => {
                this.browseSearchText = val;
              })

            Button('上一级')
              .fontSize(12)
              .fontColor(this.theme().textSecondary)
              .backgroundColor(this.theme().buttonSecondaryBg)
              .borderRadius(10)
              .height(36)
              .padding({ left: 10, right: 10 })
              .enabled(this.canBrowseParent())
              .onClick(() => {
                this.loadRemoteDir(this.parentRemotePath(this.browseCurrentPath));
              })
          }
          .width('100%')

          if (this.isBrowsingDir) {
            Row({ space: 8 }) {
              LoadingProgress().width(18).height(18).color(this.theme().accent)
              Text('正在读取主机目录...').fontSize(13).fontColor(this.theme().textMuted)
            }
            .width('100%')
            .height(210)
            .justifyContent(FlexAlign.Center)
          } else if (this.browseError.length > 0) {
            Column({ space: 10 }) {
              Text(this.browseError)
                .fontSize(13)
                .fontColor(this.theme().dangerSoftText)
                .textAlign(TextAlign.Center)
              Button('重试')
                .fontSize(13)
                .height(34)
                .borderRadius(10)
                .fontColor(this.theme().accentSoftText)
                .backgroundColor(this.theme().accentSoftBg)
                .onClick(() => {
                  this.loadRemoteDir(this.browseCurrentPath, true);
                })
            }
            .width('100%')
            .height(210)
            .justifyContent(FlexAlign.Center)
          } else {
            List({ space: 6 }) {
              ForEach(this.getFilteredEntries(), (entry: ServerDirEntry) => {
                ListItem() {
                  Row({ space: 10 }) {
                    SymbolGlyph($r('sys.symbol.folder'))
                      .fontSize(16)
                      .fontColor([entry.isGitRepo ? this.theme().accentSoftText : this.theme().textSecondary])
                    Text(entry.name)
                      .fontSize(14)
                      .fontColor(this.theme().textPrimary)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .layoutWeight(1)
                    if (entry.isGitRepo) {
                      Text('Git')
                        .fontSize(10)
                        .fontColor(this.theme().greenSoftText)
                        .backgroundColor(this.theme().greenSoftBg)
                        .borderRadius(5)
                        .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                    }
                    SymbolGlyph($r('sys.symbol.chevron_right'))
                      .fontSize(13)
                      .fontColor([this.theme().textMuted])
                  }
                  .width('100%')
                  .padding({ left: 12, right: 12, top: 10, bottom: 10 })
                  .backgroundColor(this.theme().subCardBg)
                  .borderRadius(10)
                  .onClick(() => {
                    this.loadRemoteDir(this.joinRemotePath(this.browseCurrentPath, entry.name));
                  })
                }
              }, (entry: ServerDirEntry) => `${entry.name}_${entry.isGitRepo}`)
            }
            .width('100%')
            .height(230)
          }

          Button(`选择当前目录${this.browseIsGitRepo ? ' (Git 仓库)' : ''}`)
            .width('100%')
            .height(42)
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.theme().buttonPrimaryText)
            .backgroundColor(this.theme().buttonPrimaryBg)
            .borderRadius(12)
            .enabled(this.browseCurrentPath.length > 0 && !this.isBrowsingDir)
            .onClick(() => {
              this.applySelectedRemotePath(this.browseCurrentPath);
            })
        }
        .width('100%')
        .padding({ left: 18, right: 18, top: 20, bottom: Math.max(24, this.navBarHeightVp + 12) })
      } else {
        Column({ space: 14 }) {
          Row({ space: 10 }) {
            Text('添加关联主机目录的分组')
              .fontSize(17)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.theme().textPrimary)
              .layoutWeight(1)

            Button({ type: ButtonType.Circle }) {
              SymbolGlyph($r('sys.symbol.xmark'))
                .fontSize(14)
                .fontColor([this.theme().textSecondary])
            }
            .width(32)
            .height(32)
            .backgroundColor(Color.Transparent)
            .backgroundEffect(ImmersiveMaterialHelper.iconGlassEffect(this.theme().isDark))
            .border({ width: 1, color: ImmersiveMaterialHelper.specularBorderColor(this.theme().isDark) })
            .visualEffect(ImmersiveMaterialHelper.softBorderLight(this.theme().isDark))
            .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.92 })
            .enabled(!this.isSubmitting)
            .onClick(() => {
              this.onClose();
            })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          Row({ space: 8 }) {
            this.buildModeTab('existing', '已有目录')
            this.buildModeTab('create', '新建项目')
            this.buildModeTab('clone', '克隆仓库')
          }
          .width('100%')

          if (this.addProjectMode === 'existing') {
            Column({ space: 8 }) {
              Text('主机目录路径')
                .fontSize(12)
                .fontColor(this.theme().textMuted)
              Row({ space: 8 }) {
                TextInput({ placeholder: '例如 /Users/name/project 或 D:\\code', text: this.addProjectPath })
                  .placeholderColor(this.theme().textMuted)
                  .fontColor(this.theme().textPrimary)
                  .fontSize(14)
                  .backgroundColor(this.theme().inputBg)
                  .borderRadius(12)
                  .border({ width: 1, color: this.theme().glassBorder })
                  .height(42)
                  .layoutWeight(1)
                  .padding({ left: 12, right: 12 })
                  .onChange((val: string) => {
                    this.addProjectPath = val;
                  })

                Button('浏览')
                  .fontSize(13)
                  .fontColor(this.theme().accentSoftText)
                  .backgroundColor(this.theme().accentSoftBg)
                  .borderRadius(12)
                  .height(42)
                  .padding({ left: 14, right: 14 })
                  .onClick(() => {
                    this.openDirBrowser();
                  })
              }
              .width('100%')

              Text('分组显示名称（可选）')
                .fontSize(12)
                .fontColor(this.theme().textMuted)
                .margin({ top: 4 })
              TextInput({ placeholder: '留空默认使用目录名', text: this.addProjectDisplayName })
                .placeholderColor(this.theme().textMuted)
                .fontColor(this.theme().textPrimary)
                .fontSize(14)
                .backgroundColor(this.theme().inputBg)
                .borderRadius(12)
                .border({ width: 1, color: this.theme().glassBorder })
                .height(42)
                .width('100%')
                .padding({ left: 12, right: 12 })
                .onChange((val: string) => {
                  this.addProjectDisplayName = val;
                })
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
          } else if (this.addProjectMode === 'create') {
            Column({ space: 8 }) {
              Text('新项目名称')
                .fontSize(12)
                .fontColor(this.theme().textMuted)
              TextInput({ placeholder: '输入项目目录名', text: this.createProjectName })
                .placeholderColor(this.theme().textMuted)
                .fontColor(this.theme().textPrimary)
                .fontSize(14)
                .backgroundColor(this.theme().inputBg)
                .borderRadius(12)
                .border({ width: 1, color: this.theme().glassBorder })
                .height(42)
                .width('100%')
                .padding({ left: 12, right: 12 })
                .onChange((val: string) => {
                  this.createProjectName = val;
                })

              Text('上级目录')
                .fontSize(12)
                .fontColor(this.theme().textMuted)
                .margin({ top: 4 })
              Row({ space: 8 }) {
                TextInput({ placeholder: '选择主机上的上级目录', text: this.createProjectParentPath })
                  .placeholderColor(this.theme().textMuted)
                  .fontColor(this.theme().textPrimary)
                  .fontSize(14)
                  .backgroundColor(this.theme().inputBg)
                  .borderRadius(12)
                  .border({ width: 1, color: this.theme().glassBorder })
                  .height(42)
                  .layoutWeight(1)
                  .padding({ left: 12, right: 12 })
                  .onChange((val: string) => {
                    this.createProjectParentPath = val;
                  })

                Button('浏览')
                  .fontSize(13)
                  .fontColor(this.theme().accentSoftText)
                  .backgroundColor(this.theme().accentSoftBg)
                  .borderRadius(12)
                  .height(42)
                  .padding({ left: 14, right: 14 })
                  .onClick(() => {
                    this.openDirBrowser();
                  })
              }
              .width('100%')

              Row({ space: 10 }) {
                Button('初始化 Git 仓库')
                  .fontSize(12)
                  .height(34)
                  .layoutWeight(1)
                  .borderRadius(10)
                  .fontColor(this.createProjectKind === 'git' ? this.theme().accentSoftText : this.theme().textSecondary)
                  .backgroundColor(this.createProjectKind === 'git' ? this.theme().accentSoftBg : this.theme().subCardBg)
                  .onClick(() => {
                    this.createProjectKind = 'git';
                  })
                Button('普通目录')
                  .fontSize(12)
                  .height(34)
                  .layoutWeight(1)
                  .borderRadius(10)
                  .fontColor(this.createProjectKind === 'folder' ? this.theme().accentSoftText : this.theme().textSecondary)
                  .backgroundColor(this.createProjectKind === 'folder' ? this.theme().accentSoftBg : this.theme().subCardBg)
                  .onClick(() => {
                    this.createProjectKind = 'folder';
                  })
              }
              .width('100%')
              .margin({ top: 4 })
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
          } else {
            Column({ space: 8 }) {
              Text('Git 仓库地址')
                .fontSize(12)
                .fontColor(this.theme().textMuted)
              TextInput({ placeholder: 'https://github.com/org/repo.git', text: this.cloneRepoUrl })
                .placeholderColor(this.theme().textMuted)
                .fontColor(this.theme().textPrimary)
                .fontSize(14)
                .backgroundColor(this.theme().inputBg)
                .borderRadius(12)
                .border({ width: 1, color: this.theme().glassBorder })
                .height(42)
                .width('100%')
                .padding({ left: 12, right: 12 })
                .onChange((val: string) => {
                  this.cloneRepoUrl = val;
                })

              Text('目标目录')
                .fontSize(12)
                .fontColor(this.theme().textMuted)
                .margin({ top: 4 })
              Row({ space: 8 }) {
                TextInput({ placeholder: '选择克隆存放目录', text: this.cloneDestination })
                  .placeholderColor(this.theme().textMuted)
                  .fontColor(this.theme().textPrimary)
                  .fontSize(14)
                  .backgroundColor(this.theme().inputBg)
                  .borderRadius(12)
                  .border({ width: 1, color: this.theme().glassBorder })
                  .height(42)
                  .layoutWeight(1)
                  .padding({ left: 12, right: 12 })
                  .onChange((val: string) => {
                    this.cloneDestination = val;
                  })

                Button('浏览')
                  .fontSize(13)
                  .fontColor(this.theme().accentSoftText)
                  .backgroundColor(this.theme().accentSoftBg)
                  .borderRadius(12)
                  .height(42)
                  .padding({ left: 14, right: 14 })
                  .onClick(() => {
                    this.openDirBrowser();
                  })
              }
              .width('100%')

              Text('目录名（可选）')
                .fontSize(12)
                .fontColor(this.theme().textMuted)
                .margin({ top: 4 })
              TextInput({ placeholder: '留空默认使用仓库名', text: this.cloneFolderName })
                .placeholderColor(this.theme().textMuted)
                .fontColor(this.theme().textPrimary)
                .fontSize(14)
                .backgroundColor(this.theme().inputBg)
                .borderRadius(12)
                .border({ width: 1, color: this.theme().glassBorder })
                .height(42)
                .width('100%')
                .padding({ left: 12, right: 12 })
                .onChange((val: string) => {
                  this.cloneFolderName = val;
                })
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
          }

          Button(this.submitLabel())
            .width('100%')
            .height(44)
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.theme().buttonPrimaryText)
            .backgroundColor(this.theme().buttonPrimaryBg)
            .borderRadius(14)
            .enabled(!this.isSubmitting)
            .onClick(() => {
              this.handleSubmit();
            })
        }
        .width('100%')
        .padding({ left: 18, right: 18, top: 20, bottom: Math.max(24, this.navBarHeightVp + 12) })
      }
    }
    .width('100%')
  }
}
