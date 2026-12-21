import { NativeBrandWave } from './NativeBrandWave';
import { NativeMotionTween } from './NativeMotionTween';
import { NativeUiTheme } from './NativeUiTheme';

/** Side of the connect tile in vp. */
const PULSE_SIZE: number = 96;
/** The same 24 % corner radius the app icon and the launch tile use. */
const PULSE_RADIUS: number = PULSE_SIZE * 0.24;

/** Error shake from the design document: 0.28 s, twice, ±4 vp. */
export function pulseShakeAt(progress: number): number {
  const cycle: number = (progress * 2) % 1;
  if (cycle < 0.25) {
    return 0 - 4 * (cycle / 0.25);
  }
  if (cycle < 0.75) {
    return -4 + 8 * ((cycle - 0.25) / 0.5);
  }
  return 4 * (1 - (cycle - 0.75) / 0.25);
}

/**
 * Home connect control: a compact brand tile that replaces the classic power
 * button. It is a simplified, smaller rewrite of the design document's 152 px
 * disc: the halo rings and the speed-driven glow are gone and a soft shadow
 * stands in for them; the state table and the brand wave stay.
 *
 * A tap connects or disconnects. The tile follows the documented state table:
 * light grey-blue while idle, the brand gradient while connecting and
 * connected, blue-purple while reconnecting, orange on an error, and back to
 * grey when the tunnel is being closed. The line itself lives in
 * {@link NativeBrandWave}.
 */
@Component
export struct NativeAquaPulse {
  @StorageLink('nativeReduceMotion') reduceMotion: boolean = false;
  @Prop @Watch('onPhaseChange') phase: string = 'idle';
  @Prop amplitude: number = 1;
  @Prop active: boolean = true;
  @Prop label: string = '';
  onToggle: () => void = () => {};
  @State private pressed: boolean = false;
  @State private shakeX: number = 0;
  private shakeTween: NativeMotionTween = new NativeMotionTween();

  aboutToDisappear(): void {
    this.shakeTween.dispose();
  }

  onPhaseChange(): void {
    if (this.phase === 'error') {
      this.shake();
    }
  }

  /** Error shake: the whole button moves ±4 vp for 0.28 s, twice. */
  private shake(): void {
    if (this.reduceMotion) {
      this.shakeX = 0;
      return;
    }
    this.shakeTween.start(this.getUIContext(), NativeUiTheme.MOTION_SHAKE,
      (progress: number) => { this.shakeX = pulseShakeAt(progress); }, false, () => { this.shakeX = 0; });
  }

  private stateDuration(): number {
    return NativeUiTheme.duration(this.reduceMotion, NativeUiTheme.MOTION_CONNECT);
  }

  private pressDuration(): number {
    return NativeUiTheme.duration(this.reduceMotion, NativeUiTheme.MOTION_PRESS_PULSE);
  }

  /** Brand gradient: connecting, connected, transferring, standby, disconnecting. */
  private brandOpacity(): number {
    return this.phase === 'connecting' || this.phase === 'connected' || this.phase === 'transfer' ||
      this.phase === 'standby' || this.phase === 'disconnecting' ? 1 : 0;
  }

  private reconnectOpacity(): number {
    return this.phase === 'reconnecting' ? 1 : 0;
  }

  private errorOpacity(): number {
    return this.phase === 'error' ? 1 : 0;
  }

  build() {
    // Two wrappers so the shake follows the state timing (300 ms) while the
    // press follows its own (150 ms); one component can only carry one animation.
    Stack({ alignContent: Alignment.Center }) {
      Stack({ alignContent: Alignment.Center }) {
        // The idle tile and the three state tiles are plain rounded containers:
        // Circle.fill is only declared from API 26 on in this SDK, and the floor
        // stays at API 20. Each state tile carries the same soft shadow in its
        // own hue, so the shadow fades with the tile.
        Stack()
          .width(PULSE_SIZE)
          .height(PULSE_SIZE)
          .borderRadius(PULSE_RADIUS)
          .backgroundColor($r('app.color.native_pulse_idle'))
        Stack()
          .width(PULSE_SIZE)
          .height(PULSE_SIZE)
          .borderRadius(PULSE_RADIUS)
          .linearGradient({ angle: 135, colors: [['#60CDFB', 0], ['#29A5FC', 0.48], ['#007BFF', 1]] })
          .shadow({ radius: 14, offsetY: 4, color: '#33007BFF' })
          .opacity(this.brandOpacity())
          .animation({ duration: this.stateDuration(), curve: Curve.EaseInOut })
        Stack()
          .width(PULSE_SIZE)
          .height(PULSE_SIZE)
          .borderRadius(PULSE_RADIUS)
          .linearGradient({ angle: 125, colors: [['#2BAEFF', 0], ['#8052FE', 1]] })
          .shadow({ radius: 14, offsetY: 4, color: '#332BAEFF' })
          .opacity(this.reconnectOpacity())
          .animation({ duration: this.stateDuration(), curve: Curve.EaseInOut })
        Stack()
          .width(PULSE_SIZE)
          .height(PULSE_SIZE)
          .borderRadius(PULSE_RADIUS)
          .linearGradient({ angle: 125, colors: [['#FFC463', 0], ['#FF712C', 1]] })
          .shadow({ radius: 14, offsetY: 4, color: '#33FF712C' })
          .opacity(this.errorOpacity())
          .animation({ duration: this.stateDuration(), curve: Curve.EaseInOut })
        NativeBrandWave({ phase: this.phase, amplitude: this.amplitude, glyphSize: PULSE_SIZE, tint: '#FFFFFFFF' })
      }
      .width(PULSE_SIZE)
      .height(PULSE_SIZE)
      .scale({ x: this.pressed ? 0.94 : 1, y: this.pressed ? 0.94 : 1 })
      .animation({ duration: this.pressDuration(), curve: Curve.EaseOut })
    }
    .width(PULSE_SIZE)
    .height(PULSE_SIZE)
    .translate({ x: this.shakeX })
    .animation({ duration: this.stateDuration(), curve: Curve.EaseInOut })
    .accessibilityText(this.label)
    .accessibilityLevel('yes')
    .onTouch((event: TouchEvent) => {
      if (event.type === TouchType.Down) {
        this.pressed = !this.reduceMotion;
      } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        this.pressed = false;
      }
    })
    .onClick(() => {
      if (this.active) {
        this.onToggle();
      }
    })
  }
}
