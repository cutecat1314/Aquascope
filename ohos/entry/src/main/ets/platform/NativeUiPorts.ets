export interface NativeCaptureParameters {
  proxyHost: string;
  proxyPort: number;
  allowApps: string[];
  disallowApps: string[];
  proxyPassDomains: string[];
}
export interface NativeUiPorts {
  startCapture(params: NativeCaptureParameters): Promise<boolean>;
  stopCapture(): Promise<boolean>;
  running(): boolean;
  copyText(text: string): Promise<boolean>;
  saveImage(bytes: Uint8Array): Promise<boolean>;
  exportFile(method: string, payload: string): Promise<string | null>;
  /** Selected-record zip export with progress and cooperative cancel. */
  exportZip?(recordIds: string[], progress: (ratio: number) => void,
             cancelled: () => boolean): Promise<string | null>;
  certificateFile?(payload: string): Promise<string | null>;
  configurationFile?(payload: string): Promise<string | null>;
  openUrl?(url: string): Promise<boolean>;
  /** MCP server lifecycle changes; used to scope background-task holds. */
  onMcpRunningChanged?(running: boolean): void;
  historyFile?(payload: string): Promise<string | null>;
  mediaFile?(payload: string): Promise<string | null>;
}
export class NativePlatformCommand {
  id: number = 0;
  enabled: boolean = false;
}
export class NativePlatformReceipt {
  id: number = 0;
  running: boolean = false;
  error: string = '';
}
export class NativeCaptureConfig {
  vpn: NativeCaptureParameters = { proxyHost: '127.0.0.1', proxyPort: 9099,
    allowApps: [], disallowApps: [], proxyPassDomains: [] };
}
