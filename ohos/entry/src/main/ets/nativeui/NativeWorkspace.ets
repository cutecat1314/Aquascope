import { MihomoDashboard } from '../mihomo/pages/MihomoDashboard';
import { MihomoPolicy } from '../mihomo/pages/MihomoPolicy';
import { MihomoRequests } from '../mihomo/pages/MihomoRequests';
import { MihomoConfigHome } from '../mihomo/pages/MihomoConfigHome';
import { DeepLinkTarget, takeDeepLink } from '../mihomo/data/MihomoDeepLink';
import { NativeRequestDetail } from './NativeRequestDetail';
import { NativeConfigPage } from './NativeConfigPage';
import { NativeToolRunner } from './NativeToolRunner';
import { NativeAdvancedPage } from './NativeAdvancedPage';
import { NativeFeatureHub } from './NativeFeatureHub';
import { NativeCertificatePage } from './NativeCertificatePage';
import { NativeAboutPage } from './NativeAboutPage';
import { NativeHistoryPage } from './NativeHistoryPage';
import { NativePausedPage } from './NativePausedPage';
import { NativeMcpPage } from './NativeMcpPage';
import { NativeReplayPage } from './NativeReplayPage';
import { NativeFavoritesPage } from './NativeFavoritesPage';
import { NativeDocumentPage } from './NativeDocumentPage';
import { NativeRulePage } from './NativeRulePage';
import { NativeXmlPage, NativeTextPage, NativeUnicodePage, NativeCertificateHashPage, NativeJsonTreePage } from './NativeToolPages';
import { NativeRegexpPage, NativeComparePage, NativeAesPage, NativeJavascriptPage, NativeWebSocketPage } from './NativeScriptPages';
import { NativeFormCodec } from './NativeFormCodec';
import { NativeNavigation } from './NativeNavigation';
import { NativeUiStore } from './NativeUiStore';
import { NativeUiTheme } from './NativeUiTheme';

// Loon style bottom tabs: dashboard, policy, requests, config, settings.
const TAB_IDS: string[] = ['capture', 'tools', 'requests', 'config', 'settings'];
const DOCUMENT_FEATURES: string[] = ['network', 'preferences', 'domains', 'apps', 'clientCertificates', 'remote', 'highlight', 'reports'];

interface DeepLinkParams {
  focus: string;
}

@Component
export struct NativeWorkspace {
  @StorageLink('nativeUiScreen') @Watch('syncTab') screen: string = 'capture';
  @StorageLink('nativeUiFeature') @Watch('syncTab') feature: string = 'http';
  // The decorator takes the literal key; EntryAbility writes the same string.
  @StorageLink('mihomoDeepLinkSeq') @Watch('onDeepLink') deepLinkSequence: number = 0;
  @State activeTab: number = 0;
  private push: TransitionEffect = TransitionEffect.asymmetric(
    TransitionEffect.translate({ x: '100%' }).animation({ duration: 260, curve: Curve.EaseOut }),
    TransitionEffect.translate({ x: '100%' }).animation({ duration: 220, curve: Curve.EaseIn }));

  aboutToAppear(): void { this.syncTab(); this.onDeepLink(); }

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
      // getLength() is typed as a string by the router API, so compare numerically.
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
    if (this.screen === 'advanced' && (this.feature === 'settings' || this.feature === 'features')) return 4;
    return 0;
  }
  private syncTab(): void { this.activeTab = this.resolveTab(); }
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

      if (this.screen === 'detail') {
        Row() {
          NativeRequestDetail().width('100%').height('100%').constraintSize({ maxWidth: NativeUiTheme.MAX_WIDTH })
        }.width('100%').height('100%').justifyContent(FlexAlign.Center)
          .backgroundColor($r('app.color.native_background')).transition(this.push)
      } else if (this.screen === 'tool') {
        Row() {
          NativeToolRunner().width('100%').height('100%').constraintSize({ maxWidth: NativeUiTheme.MAX_WIDTH })
        }.width('100%').height('100%').justifyContent(FlexAlign.Center)
          .backgroundColor($r('app.color.native_background')).transition(this.push)
      } else if (this.screen === 'nativeConfig') {
        Row() {
          NativeConfigPage().width('100%').height('100%').constraintSize({ maxWidth: NativeUiTheme.MAX_WIDTH })
        }.width('100%').height('100%').justifyContent(FlexAlign.Center)
          .backgroundColor($r('app.color.native_background')).transition(this.push)
      } else if (this.screen === 'advanced' && this.feature !== 'settings') {
        Row() {
          Column() {
            if (this.feature === 'features') {
              NativeFeatureHub({ view: 'features' }).width('100%').height('100%')
            } else if (this.feature === 'certificates') {
              NativeCertificatePage().width('100%').height('100%')
            } else if (this.feature === 'about') {
              NativeAboutPage().width('100%').height('100%')
            } else if (this.feature === 'history') {
              NativeHistoryPage().width('100%').height('100%')
            } else if (this.feature === 'paused') {
              NativePausedPage().width('100%').height('100%')
            } else if (this.feature === 'mcp') {
              NativeMcpPage().width('100%').height('100%')
            } else if (this.feature === 'replay') {
              NativeReplayPage().width('100%').height('100%')
            } else if (this.feature === 'favorites') {
              NativeFavoritesPage().width('100%').height('100%')
            } else if (this.feature === 'capture' || this.feature === 'records' || this.feature === 'requestActions') {
              MihomoRequests({ secondary: true }).width('100%').height('100%')
            } else if (this.feature === 'http') {
              NativeAdvancedPage().width('100%').height('100%')
            } else if (this.feature === 'qr') {
              NativeAdvancedPage().width('100%').height('100%')
            } else if (this.feature === 'media') {
              NativeAdvancedPage().width('100%').height('100%')
            } else if (this.feature === 'xml') {
              NativeXmlPage().width('100%').height('100%')
            } else if (this.feature === 'text') {
              NativeTextPage().width('100%').height('100%')
            } else if (this.feature === 'unicode') {
              NativeUnicodePage().width('100%').height('100%')
            } else if (this.feature === 'certificateHash') {
              NativeCertificateHashPage().width('100%').height('100%')
            } else if (this.feature === 'jsonTree') {
              NativeJsonTreePage().width('100%').height('100%')
            } else if (this.feature === 'regexp') {
              NativeRegexpPage().width('100%').height('100%')
            } else if (this.feature === 'compare') {
              NativeComparePage().width('100%').height('100%')
            } else if (this.feature === 'aes') {
              NativeAesPage().width('100%').height('100%')
            } else if (this.feature === 'javascript') {
              NativeJavascriptPage().width('100%').height('100%')
            } else if (this.feature === 'websocket') {
              NativeWebSocketPage().width('100%').height('100%')
            } else if (NativeFormCodec.isRule(this.feature)) {
              NativeRulePage({ feature: this.feature }).width('100%').height('100%')
            } else if (DOCUMENT_FEATURES.includes(this.feature)) {
              NativeDocumentPage({ feature: this.feature }).width('100%').height('100%')
            } else {
              NativeAdvancedPage().width('100%').height('100%')
            }
          }.width('100%').height('100%').constraintSize({ maxWidth: NativeUiTheme.MAX_WIDTH })
        }.width('100%').height('100%').justifyContent(FlexAlign.Center)
          .backgroundColor($r('app.color.native_background')).transition(this.push)
      }
    }.width('100%').height('100%')
  }
}
