export type RuntimeState = 'booting' | 'ready' | 'failed' | 'quiescing' | 'disposed';

export class CoreRuntime {
  private state: RuntimeState = 'booting';
  private errorText: string = '';

  ready(): boolean {
    if (this.state !== 'booting') {
      return false;
    }
    this.state = 'ready';
    this.errorText = '';
    return true;
  }

  fail(error: string): boolean {
    if (this.state !== 'booting' && this.state !== 'ready') {
      return false;
    }
    this.state = 'failed';
    this.errorText = error;
    return true;
  }

  beginQuiesce(): boolean {
    if (this.state !== 'ready') {
      return false;
    }
    this.state = 'quiescing';
    return true;
  }

  disposed(): boolean {
    if (this.state !== 'quiescing') {
      return false;
    }
    this.state = 'disposed';
    return true;
  }

  currentState(): RuntimeState {
    return this.state;
  }

  error(): string {
    return this.errorText;
  }

  running(): boolean {
    return this.state === 'ready';
  }

  busy(): boolean {
    return this.state === 'booting' || this.state === 'quiescing';
  }
}