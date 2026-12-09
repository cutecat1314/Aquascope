export class NativeFormSpec {
  id: string; title: ResourceStr; kind: string; choices: string[];
  path: string[] = []; schema: string = ''; level: number = 0; index: number = -1;
  fallback: string = ''; minimum: number = 0; maximum: number = 2147483647;
  constructor(id: string, title: ResourceStr, kind: string = 'text', choices: string[] = []) {
    this.id = id; this.title = title; this.kind = kind; this.choices = choices;
  }
}
