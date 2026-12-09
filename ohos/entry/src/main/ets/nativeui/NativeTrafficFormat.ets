export class NativeTrafficFormat {
  static time(value: string): string {
    // Native snapshots use epoch milliseconds; retain legacy formatted values.
    if (!/^\d{10}$|^\d{13}$/.test(value)) return value;
    const date: Date = new Date(Number(value) * (value.length === 10 ? 1000 : 1));
    if (!Number.isFinite(date.getTime())) return value;
    return [date.getHours(), date.getMinutes(), date.getSeconds()]
      .map((part: number) => String(part).padStart(2, '0')).join(':');
  }
}
