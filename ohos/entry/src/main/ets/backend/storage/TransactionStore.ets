import fs from '@ohos.file.fs';
import { AtomicFile } from './AtomicFile';

export interface TxEntry {
  targetPath: string;
  content: string;
}

interface JournalEntry {
  target: string;
  staging: string;
  backup: string;
  oldSha256: string;
  newSha256: string;
  replaced: boolean;
  backupDone: boolean;
}

interface Journal {
  version: number;
  txid: string;
  state: string;
  baseVersion: number;
  entries: JournalEntry[];
}

export interface TxReport {
  ok: boolean;
  status: string;
  txid: string;
  appliedVersion: number;
  applied: string[];
  rolledBack: string[];
}

export type HashFunction = (content: string) => string;

export class TransactionStore {
  private readonly root: string;
  private readonly hash: HashFunction;

  constructor(root: string, hash: HashFunction) {
    this.root = root;
    this.hash = hash;
  }

  prepare(txid: string, baseVersion: number, entries: TxEntry[]): TxReport {
    if (!this.safeId(txid) || entries.length === 0) {
      return this.failure('invalid_argument', txid);
    }
    const dir = this.root + '/' + txid;
    if (fs.accessSync(dir)) {
      return this.failure('transaction_exists', txid);
    }
    AtomicFile.ensureDirectory(dir);
    const journalEntries: JournalEntry[] = [];
    for (let index = 0; index < entries.length; index++) {
      const entry = entries[index];
      const staging = dir + '/' + index + '.staged';
      const backup = dir + '/' + index + '.bak';
      const oldSha = fs.accessSync(entry.targetPath) ? this.hash(AtomicFile.read(entry.targetPath) ?? '') : '';
      AtomicFile.writeAtomic(staging, entry.content, false);
      journalEntries.push({
        target: entry.targetPath,
        staging,
        backup,
        oldSha256: oldSha,
        newSha256: this.hash(entry.content),
        replaced: false,
        backupDone: false,
      });
    }
    this.writeJournal(txid, 'prepared', baseVersion, journalEntries);
    return { ok: true, status: 'ok', txid, appliedVersion: 0, applied: [], rolledBack: [] };
  }

  commit(txid: string): TxReport {
    const journal = this.readJournal(txid);
    if (!journal) {
      return this.failure('not_found', txid);
    }
    if (journal.state === 'committed') {
      const report = this.failure('already_committed', txid);
      report.appliedVersion = journal.baseVersion + 1;
      return report;
    }
    journal.state = 'committing';
    this.writeJournal(txid, journal.state, journal.baseVersion, journal.entries);
    const applied: string[] = [];
    for (const entry of journal.entries) {
      if (!entry.backupDone && fs.accessSync(entry.target)) {
        AtomicFile.writeAtomic(entry.backup, AtomicFile.read(entry.target) ?? '', false);
        entry.backupDone = true;
        this.writeJournal(txid, journal.state, journal.baseVersion, journal.entries);
      }
      if (fs.accessSync(entry.target)) {
        fs.unlinkSync(entry.target);
      }
      fs.renameSync(entry.staging, entry.target);
      entry.replaced = true;
      applied.push(entry.target);
      this.writeJournal(txid, journal.state, journal.baseVersion, journal.entries);
    }
    journal.state = 'committed';
    this.writeJournal(txid, journal.state, journal.baseVersion, journal.entries);
    return {
      ok: true,
      status: 'ok',
      txid,
      appliedVersion: journal.baseVersion + 1,
      applied,
      rolledBack: [],
    };
  }

  rollback(txid: string): TxReport {
    const journal = this.readJournal(txid);
    if (!journal) {
      return this.failure('not_found', txid);
    }
    return this.rollbackJournal(txid, journal);
  }

  recover(): TxReport {
    const report: TxReport = {
      ok: true, status: 'ok', txid: '', appliedVersion: 0, applied: [], rolledBack: [],
    };
    if (!fs.accessSync(this.root)) {
      report.ok = false;
      report.status = 'not_found';
      return report;
    }
    for (const name of fs.listFileSync(this.root)) {
      const journal = this.readJournal(name);
      if (!journal) {
        report.ok = false;
        report.status = 'recover_failed';
        continue;
      }
      if (journal.state === 'committed') {
        for (const entry of journal.entries) {
          if (fs.accessSync(entry.staging)) {
            if (fs.accessSync(entry.target)) {
              fs.unlinkSync(entry.target);
            }
            fs.renameSync(entry.staging, entry.target);
            report.applied.push(entry.target);
          }
        }
        fs.rmdirSync(this.root + '/' + name);
      } else {
        const rolled = this.rollbackJournal(name, journal);
        if (!rolled.ok) {
          report.ok = false;
          report.status = 'recover_failed';
        }
        report.rolledBack.push(...rolled.rolledBack);
      }
    }
    return report;
  }

  private rollbackJournal(txid: string, journal: Journal): TxReport {
    const rolledBack: string[] = [];
    let ok = true;
    for (let index = journal.entries.length - 1; index >= 0; index--) {
      const entry = journal.entries[index];
      if (entry.replaced) {
        if (entry.backupDone && fs.accessSync(entry.backup)) {
          AtomicFile.writeAtomic(entry.target, AtomicFile.read(entry.backup) ?? '', false);
        } else if (!entry.oldSha256) {
          if (fs.accessSync(entry.target)) {
            fs.unlinkSync(entry.target);
          }
        } else {
          ok = false;
        }
        rolledBack.push(entry.target);
      }
      if (fs.accessSync(entry.staging)) {
        fs.unlinkSync(entry.staging);
      }
    }
    if (ok) {
      fs.rmdirSync(this.root + '/' + txid);
    }
    return {
      ok,
      status: ok ? 'ok' : 'rollback_failed',
      txid,
      appliedVersion: journal.baseVersion,
      applied: [],
      rolledBack,
    };
  }

  private writeJournal(txid: string, state: string, baseVersion: number,
                       entries: JournalEntry[]): void {
    const journal: Journal = {
      version: 1,
      txid,
      state,
      baseVersion,
      entries,
    };
    AtomicFile.writeAtomic(this.root + '/' + txid + '/journal.json',
      JSON.stringify(journal), false);
  }

  private readJournal(txid: string): Journal | null {
    const path = this.root + '/' + txid + '/journal.json';
    if (!fs.accessSync(path)) {
      return null;
    }
    try {
      const journal = JSON.parse(fs.readTextSync(path)) as Journal;
      if (!journal || typeof journal !== 'object' || !Array.isArray(journal.entries)) {
        return null;
      }
      return journal;
    } catch (error) {
      return null;
    }
  }

  private safeId(value: string): boolean {
    return /^[A-Za-z0-9_-]{1,64}$/.test(value);
  }

  private failure(status: string, txid: string): TxReport {
    return {
      ok: false,
      status,
      txid,
      appliedVersion: 0,
      applied: [],
      rolledBack: [],
    };
  }
}