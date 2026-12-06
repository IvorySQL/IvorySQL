const issueRefRegex =
  /(?:^|[\s(]|\[(?=#\d+\]))(?:(?<repo>[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+))?#(?<number>\d+)\b/g;

function stripHtmlComments(text) {
  const fenceStart = /^ {0,3}(?<fence>`{3,}(?!`)[^`]*|~{3,}[^\r\n]*)$/;
  const blankLine = /^[ \t]*$/;
  const indentedLine = /^(?: {4}| {0,3}\t)/;
  const blockStart = /^ {0,3}(?:<!--|#{1,6}(?=[ \t]|$)|(?:(?:\*[ \t]*){3,}|(?:-[ \t]*){3,}|(?:_[ \t]*){3,})$)/;
  const setextUnderline = /^ {0,3}(?:=+|-+)[ \t]*$/;
  const tokens = /(?<!`)(?<ticks>`+)(?!`)[\s\S]*?(?<!`)\k<ticks>(?!`)|<!--/g;
  const lines = [...text.matchAll(/([^\r\n]*)(?:\r\n|[\r\n]|$)/g)];
  const parts = [];
  let fence;
  let start = 0;

  for (let i = 0; i < lines.length;) {
    const current = lines[i++];
    const [rawLine, line] = current;
    const lineStart = current.index;
    if (start >= lineStart + rawLine.length) continue;

    if (start <= lineStart) {
      const fenceLine = fenceStart.exec(line)?.groups.fence;
      if (fenceLine) {
        const marker = /^(`+|~+)/.exec(fenceLine)[0];
        if (!fence) {
          fence = marker;
        } else if (
          marker[0] === fence[0] &&
          marker.length >= fence.length &&
          blankLine.test(fenceLine.slice(marker.length))
        ) {
          fence = undefined;
        }
        continue;
      }
      if (fence || blankLine.test(line) || indentedLine.test(line)) continue;
    }

    // A code span can cross lines within a paragraph. At the top level,
    // indentation starts a code block only outside an existing paragraph.
    if (!blockStart.test(line)) {
      while (i < lines.length) {
        const next = lines[i][1];
        if (blankLine.test(next) || fenceStart.test(next) || blockStart.test(next)) break;
        i += 1;
        if (setextUnderline.test(next)) break;
      }
    }

    const offset = Math.max(start, lineStart);
    const inline = text.slice(offset, lines[i]?.index);
    tokens.lastIndex = 0;
    for (let match; (match = tokens.exec(inline));) {
      if (match[0] !== "<!--") continue;

      parts.push(text.slice(start, offset + match.index));
      const end = text.indexOf("-->", offset + tokens.lastIndex);
      if (end === -1) return parts.join("");

      // Keep a non-whitespace separator so surrounding text cannot form a new reference.
      parts.push(">");
      start = end + 3;
      tokens.lastIndex = start - offset;
    }
  }

  parts.push(text.slice(start));
  return parts.join("");
}

function extractIssueReferences(text, defaultRepository) {
  return Array.from(stripHtmlComments(text).matchAll(issueRefRegex), ({ groups }) => ({
    repository: { nameWithOwner: groups.repo || defaultRepository },
    number: Number(groups.number),
  }));
}

function reduceTimelineEvents(events, prId, issueId) {
  let latestTime = -Infinity;
  let state = "unlinked";

  for (const event of events) {
    if (!event?.source?.__typename || !event?.subject?.__typename) return "incomplete";
    if (event.source.__typename !== "PullRequest" || event.subject.__typename !== "Issue") continue;
    if (!event.source.id || !event.subject.id) return "incomplete";
    if (event.source.id !== prId || event.subject.id !== issueId) continue;

    const time = Date.parse(event.createdAt);
    if (!Number.isFinite(time)) return "incomplete";
    if (time < latestTime) continue;

    let nextState;
    if (event.__typename === "ConnectedEvent") {
      nextState = "linked";
    } else if (event.__typename === "DisconnectedEvent") {
      nextState = "unlinked";
    } else {
      return "incomplete";
    }

    if (time > latestTime) {
      latestTime = time;
      state = nextState;
    } else if (state !== nextState) {
      // The API does not define a tie-breaker for conflicting event types.
      state = "ambiguous";
    }
  }

  return state;
}

async function readConnection(loadPage, maxPages = 10) {
  const nodes = [];
  const cursors = new Set();
  let cursor = null;

  for (let page = 0; page < maxPages; page++) {
    let connection;
    try {
      connection = await loadPage(cursor);
    } catch {
      return { nodes, error: "the query failed" };
    }

    const info = connection?.pageInfo;
    if (!Array.isArray(connection?.nodes) || typeof info?.hasNextPage !== "boolean") {
      return { nodes, error: "the response was incomplete" };
    }

    nodes.push(...connection.nodes);
    if (!info.hasNextPage) return { nodes, error: null };

    cursor = info.endCursor;
    if (typeof cursor !== "string" || !cursor || cursors.has(cursor)) {
      return { nodes, error: "the cursor was missing or repeated" };
    }
    cursors.add(cursor);
  }

  return { nodes, error: "the page limit was reached" };
}

module.exports = { stripHtmlComments, extractIssueReferences, reduceTimelineEvents, readConnection };
