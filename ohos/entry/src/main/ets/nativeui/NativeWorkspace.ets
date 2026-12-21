import { MihomoDashboard } from '../mihomo/pages/MihomoDashboard';
import { MihomoPolicy } from '../mihomo/pages/MihomoPolicy';
import { MihomoRequests } from '../mihomo/pages/MihomoRequests';
import { MihomoConfigHome } from '../mihomo/pages/MihomoConfigHome';
import { MihomoHistoryPage } from '../mihomo/pages/MihomoHistoryPage';
import { MihomoFavoritesPage } from '../mihomo/pages/MihomoFavoritesPage';
import { MihomoAppFilter } from '../mihomo/pages/MihomoAppFilter';
import { MihomoMcpGuide } from '../mihomo/pages/MihomoMcpGuide';
import { DeepLinkTarget, takeDeepLink } from '../mihomo/data/MihomoDeepLink';
import { NativeFeatureHub } from './NativeFeatureHub';
import { NativeAboutPage } from './NativeAboutPage';
import { NativeNavigation } from './NativeNavigation';
import { NativeUiStore } from './NativeUiStore';
import { NativeUiTheme } from './NativeUiTheme';

// Loon style bottom tabs: dashboard, policy, requests, config, settings.
const TAB_IDS: string[] = ['capture', 'tools', 'requests', 'config', 'settings'];

interface DeepLinkParams {
  focus: string;
}

@Component
export struct NativeWorkspace {
  @StorageLink('nativeUiScreen') @Watch('syncTab') screen: string = 'capture';
  @StorageLink('nativeUiFeature') @Watch('syncTab') feature: string = 'settings';
  // The decorator takes the literal key; EntryAbility writes the same string.
  @StorageLink('mihomoDeepLinkSeq') @Watch('onDeepLink') deepLinkSequence: number = 0;
  @State activeTab: number = 0;
  private push: TransitionEffect = TransitionEffect.asymmetric(
    TransitionEffect.translate({ x: '100%' }).animation({ duration: 260, curve: Curve.EaseOut }),
    TransitionEffect.translate({ x: '100%' }).animation({ duration: 220, curve: Curve.EaseIn }));

  aboutToAppear(): void {
    this.syncTab();
    this.onDeepLink();
  }

  /**
   * Applies the queued `aquascope://` link. A refused link is shown as a
   * toast and dropped; a tab link first returns to the root page so the tab
   * is actually visible; a page link pushes the router page.
   */
  private onDeepLink(): void {
    const target: DeepLinkTarget | null = takeDeepLink();
    if (target === null) {
      return;
    }
    if (!target.ok) {
      try {
        this.getUIContext().getPromptAction().showToast({ message: target.reason, duration: 2000 });
      } catch (_) {
        // A link that arrives before the window is ready is simply dropped.
      }
      return;
    }
    const router = this.getUIContext().getRouter();
    if (target.kind === 'tab') {
      if (Number(router.getLength()) > 1) {
        router.back({ url: 'pages/Index' });
      }
      NativeUiStore.switchTab(target.tab);
      return;
    }
    if (target.focus.length > 0) {
      const params: DeepLinkParams = { focus: target.focus };
      router.pushUrl({ url: target.page, params: params }).catch(() => {});
    } else {
      router.pushUrl({ url: target.page }).catch(() => {});
    }
  }

  private resolveTab(): number {
    if (this.screen === 'tools') return 1;
    if (this.screen === 'requests') return 2;
    if (this.screen === 'config') return 3;
    if (this.screen === 'advanced' && this.feature === 'settings') return 4;
    return 0;
  }

  private syncTab(): void {
    this.activeTab = this.resolveTab();
  }

  private onTab(index: number): void {
    if (index < 0 || index >= TAB_IDS.length || this.resolveTab() === index) return;
    NativeUiStore.switchTab(TAB_IDS[index]);
  }

  build() {
    Stack() {
      // Wide screens keep the phone column centered instead of stretching every row.
      Row() {
        Column() {
          Tabs({ barPosition: BarPosition.End, index: this.activeTab }) {
            TabContent() { MihomoDashboard() }
            TabContent() { MihomoPolicy() }
            TabContent() { MihomoRequests() }
            TabContent() { MihomoConfigHome() }
            TabContent() { NativeFeatureHub({ view: 'settings' }) }
          }
          .barHeight(0)
          .layoutWeight(1)
          .onChange((index: number) => this.onTab(index))
          NativeNavigation({ selected: TAB_IDS[this.activeTab] })
        }.width('100%').height('100%').constraintSize({ maxWidth: NativeUiTheme.MAX_WIDTH })
      }.width('100%').height('100%').justifyContent(FlexAlign.Center)
        .backgroundColor($r('app.color.native_background'))

      if (this.screen === 'advanced' && this.feature !== 'settings') {
        Row() {
          Column() {
            if (this.feature === 'about') {
              NativeAboutPage().width('100%').height('100%')
            } else if (this.feature === 'history') {
              MihomoHistoryPage().width('100%').height('100%')
            } else if (this.feature === 'favorites') {
              MihomoFavoritesPage().width('100%').height('100%')
            } else if (this.feature === 'appFilter') {
              MihomoAppFilter().width('100%').height('100%')
            } else if (this.feature === 'mcpGuide') {
              MihomoMcpGuide().width('100%').height('100%')
            } else {
              NativeFeatureHub({ view: 'settings' }).width('100%').height('100%')
            }
          }.width('100%').height('100%').constraintSize({ maxWidth: NativeUiTheme.MAX_WIDTH })
        }.width('100%').height('100%').justifyContent(FlexAlign.Center)
          .backgroundColor($r('app.color.native_background')).transition(this.push)
      }
    }.width('100%').height('100%').backgroundColor($r('app.color.native_background'))
  }
}
