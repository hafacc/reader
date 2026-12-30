/** What one open tab tells the others it stored, for them to read. */
export type TabNews =
  /** Feeds, view settings or removals changed. */
  | { kind: "lists" }
  /** These entries were added or marked. */
  | { kind: "entries"; ids: string[] }
  /** The person is signing out: send what waits for the account now. */
  | { kind: "send" }
  /** What is stored is being cleared or replaced: stop at once and open again. */
  | { kind: "reopen" };

const CHANNEL = "h-reader:tabs";
const EXTENSION_LOCK = "h-reader:extension";

/**
 * Tells the other open tabs what this one stored, and hears from them. It
 * only keeps what they show in step: each tab reads the database again
 * before anything that could undo another's work, so news missed loses
 * nothing.
 */
export class Tabs {
  private readonly channel: BroadcastChannel;

  constructor(onNews: (news: TabNews) => void) {
    this.channel = new BroadcastChannel(CHANNEL);
    this.channel.onmessage = ({ data }: MessageEvent<TabNews>): void =>
      onNews(data);
  }

  /** Tell the other tabs. */
  tell(news: TabNews): void {
    this.channel.postMessage(news);
  }

  /** Stop telling and hearing. */
  close(): void {
    this.channel.close();
  }
}

/**
 * Run a task while no other tab runs one under the same `lock`, by default the
 * one for talking to the extension. The browser lets go of the turn when a tab
 * closes, and does not freeze one that has it.
 */
export async function inTurn<Result>(
  task: () => Promise<Result>,
  lock = EXTENSION_LOCK,
): Promise<Result> {
  // missing in a page not served over https
  const locks: LockManager | null | undefined = navigator.locks;
  return locks ? await locks.request(lock, task) : await task();
}
