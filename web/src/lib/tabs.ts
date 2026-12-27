/** What one open tab tells the others it stored, for them to read. */
export type TabNews =
  /** Feeds, view settings or removals changed. */
  | { kind: "lists" }
  /** These entries were added or marked. */
  | { kind: "entries"; ids: string[] };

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
 * Run a task with the extension while no other tab does. The browser lets go
 * of the turn when a tab closes, and does not freeze one that has it.
 */
export async function inTurn<Result>(
  task: () => Promise<Result>,
): Promise<Result> {
  // missing in a page not served over https
  const locks: LockManager | null | undefined = navigator.locks;
  return locks ? await locks.request(EXTENSION_LOCK, task) : await task();
}
