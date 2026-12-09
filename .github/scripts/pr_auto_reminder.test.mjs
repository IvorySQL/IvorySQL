// Regression tests for the per-thread waiting check in
// .github/workflows/pr_auto_reminder.yml (issue #3665).
// Run: node .github/scripts/pr_auto_reminder.test.mjs
import { readFileSync } from 'node:fs';
import assert from 'node:assert/strict';

const yml = readFileSync(
  new URL('../workflows/pr_auto_reminder.yml', import.meta.url),
  'utf8'
);
const start = yml.indexOf('// [pure-logic:start]');
const end = yml.indexOf('// [pure-logic:end]');
assert.ok(start !== -1 && end > start, 'pure-logic markers not found');
// Strip the workflow's 12-space script indentation.
const code = yml
  .slice(start, end)
  .split('\n')
  .map((l) => l.replace(/^ {12}/, ''))
  .join('\n');
const { findWaitingThread, latestAuthorCommentMs } = new Function(
  `${code}; return { findWaitingThread, latestAuthorCommentMs };`
)();

const DAY = 24 * 60 * 60 * 1000;
const now = Date.UTC(2026, 11, 8);
const ago = (d) => new Date(now - d * DAY).toISOString();
const thread = (comments, isResolved = false) => ({
  isResolved,
  comments: {
    nodes: comments.map(([login, d]) => ({
      author: { login },
      createdAt: ago(d)
    }))
  }
});
const AUTHOR = 'alice';

// Round 1 (#3665 repro): reply to old thread A must not mask newer
// unanswered thread B (20d, threshold 15d).
{
  const threads = [
    thread([['bob', 30], ['alice', 28]]),
    thread([['carol', 20]])
  ];
  const latestAuthor = now - 28 * DAY;
  assert.equal(
    findWaitingThread(threads, AUTHOR, latestAuthor, now, 15),
    now - 20 * DAY
  );
}

// Round 2: author responded after thread B -> not waiting.
{
  const threads = [thread([['bob', 30]]), thread([['carol', 20]])];
  assert.equal(
    findWaitingThread(threads, AUTHOR, now - 10 * DAY, now, 15),
    null
  );
}

// Round 3: author is last commenter in the only thread -> not waiting,
// even if that reply is the author's latest response overall.
{
  const threads = [thread([['bob', 30], ['alice', 29]])];
  assert.equal(
    findWaitingThread(threads, AUTHOR, now - 29 * DAY, now, 15),
    null
  );
}

// Round 4: unanswered but younger than threshold -> not waiting;
// exactly at threshold -> waiting.
{
  const threads = [thread([['bob', 14]])];
  assert.equal(findWaitingThread(threads, AUTHOR, null, now, 15), null);
  const atThreshold = [thread([['bob', 15]])];
  assert.equal(
    findWaitingThread(atThreshold, AUTHOR, null, now, 15),
    now - 15 * DAY
  );
}

// Round 5: oldest qualifying thread wins; resolved and author-only
// threads are ignored; a later non-author follow-up resets that
// thread's clock (author reply before the follow-up does not count).
{
  const threads = [
    thread([['bob', 40]], true), // resolved
    thread([['alice', 39]]), // author-only
    thread([['bob', 35], ['alice', 34], ['bob', 25]]), // follow-up
    thread([['carol', 20]])
  ];
  assert.equal(
    findWaitingThread(threads, AUTHOR, now - 34 * DAY, now, 15),
    now - 25 * DAY
  );
}

// Round 6 (CodeRabbit): a null-user ("ghost") REST review comment
// between two author replies must not throw, and the collector must
// still return the later author reply.
{
  const comments = [
    { user: { login: 'alice' }, created_at: ago(30) },
    { user: null, created_at: ago(20) },
    { user: { login: 'alice' }, created_at: ago(10) }
  ];
  assert.equal(latestAuthorCommentMs(comments, AUTHOR), now - 10 * DAY);
  assert.equal(
    latestAuthorCommentMs([{ user: null, created_at: ago(1) }], AUTHOR),
    null
  );
}

console.log('pr_auto_reminder: all 6 rounds passed');
