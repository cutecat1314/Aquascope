import probe from 'libaquascope_probe.so';

@Entry
@Component
struct Index {
  @State abiVersion: number = probe.abiVersion();
  @State capabilities: number = probe.capabilities();

  build() {
    Column({ space: 12 }) {
      Text('Aquascope native probe')
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
      Text(`ABI ${this.abiVersion}`)
        .fontSize(14)
      Text(`capabilities ${this.capabilities}`)
        .fontSize(14)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
  }
}