const assert = require("node:assert/strict");
const test = require("node:test");
const {
  stripHtmlComments,
  extractIssueReferences,
  reduceTimelineEvents,
  readConnection,
} = require("../scripts/pr-governance-core.cjs");

const repository = "example/project";

function reference(number, nameWithOwner = repository) {
  return { repository: { nameWithOwner }, number };
}

for (const [label, body] of [
  ["single-line", "<!-- Closes #101 -->"],
  ["multiline", "<!--\nCloses #101\n-->"],
  ["unterminated", "<!--\nCloses #101"],
]) {
  test(`ignores Issue references inside ${label} HTML comments`, () => {
    assert.deepEqual(extractIssueReferences(body, repository), []);
  });
}

test("preserves references before, between, and after comments", () => {
  const body = "#101 <!-- #201 --> #102 <!--\n#202\n--> #103 <!-- #203";
  assert.deepEqual(extractIssueReferences(body, repository), [
    reference(101), reference(102), reference(103),
  ]);
});

test("removing a comment neither joins tokens nor changes shorthand boundaries", () => {
  const body = "prefix<!-- omitted -->#101 (#102<!-- omitted -->3)";
  assert.deepEqual(extractIssueReferences(body, repository), [reference(102)]);
});

test("leaves literal comment openers in fenced and inline code examples alone", () => {
  const body = ["````html", "<!-- #101", "```", "#102", "````", "`<!--`", "Fixes #103"].join("\n");
  assert.deepEqual(extractIssueReferences(body, repository), [
    reference(101), reference(102), reference(103),
  ]);
});

test("preserves comment text within multiline spans closed by a matching backtick run", () => {
  const lines = ["Example: ``prefix ` <!--", "comment --> suffix``."];
  for (const lineEnding of ["\n", "\r\n", "\r"]) {
    const body = lines.join(lineEnding);
    assert.equal(stripHtmlComments(body), body);
  }
});

test("keeps the visible Issue reference after a multiline code span", () => {
  const body = ["Example: `<!-- literal", "text`.", "", "Fixes #101", "<!-- #202 -->"].join("\n");
  assert.deepEqual(extractIssueReferences(body, repository), [reference(101)]);
});

test("preserves four-space-indented code after a paragraph, heading, or thematic break", () => {
  for (const introduction of ["Example:\n\n", "## Example\n", "Example\n-------\n", "* * *\n"]) {
    const code = "    first line\n\n    <!-- sample text";
    const body = `${introduction}${code}\n\nFixes #101`;
    assert.equal(stripHtmlComments(body), body);
    assert.deepEqual(extractIssueReferences(body, repository), [reference(101)]);
  }
});

test("preserves code indented by a Tab or by spaces followed by a Tab", () => {
  for (const indentation of ["\t", "  \t"]) {
    const body = `Example:\r\n\r\n${indentation}<!-- sample text\r\n\r\nFixes #101`;
    assert.equal(stripHtmlComments(body), body);
    assert.deepEqual(extractIssueReferences(body, repository), [reference(101)]);
  }
});

test("keeps genuine unterminated comments excluded across Markdown block boundaries", () => {
  for (const lines of [
    ["<!-- actual comment"],
    ["", "Paragraph <!-- actual comment"],
    [" \t", "Paragraph <!-- actual comment"],
    ["~~~", "`", "~~~", "Paragraph <!-- actual comment"],
  ]) {
    const body = ["Example: `literal", ...lines, "` Fixes #101"].join("\n");
    assert.deepEqual(extractIssueReferences(body, repository), []);
  }
});

test("does not treat an indented paragraph continuation as a code block", () => {
  for (const indentation of ["    ", "\t"]) {
    const body = `Paragraph text\n${indentation}<!-- actual comment\n\nFixes #101`;
    assert.deepEqual(extractIssueReferences(body, repository), []);
  }
});

test("retains shorthand syntax and ignores standalone Issue URLs", () => {
  const body = "Fixes #101 (elsewhere/project#202) https://github.com/example/project/issues/303 " +
    "[open issue](https://github.com/example/project/issues/304)";
  assert.deepEqual(extractIssueReferences(body, repository), [
    reference(101), reference(202, "elsewhere/project"),
  ]);
});

test("reads bracketed shorthand from a link label and ignores its URL", () => {
  const body = "[#404](https://github.com/example/project/issues/405) [#406] [#407";
  assert.deepEqual(extractIssueReferences(body, repository), [reference(404), reference(406)]);
});

function event(type, second, { prId = "PR_1", issueId = "ISSUE_1" } = {}) {
  return {
    __typename: type,
    createdAt: `2026-01-01T00:00:0${second}Z`,
    source: { __typename: "PullRequest", id: prId },
    subject: { __typename: "Issue", id: issueId },
  };
}

const connected = event("ConnectedEvent", 1);
const disconnected = event("DisconnectedEvent", 2);
const reconnected = event("ConnectedEvent", 3);

for (const [description, events, expected] of [
  ["counts a connection", [connected], "linked"],
  ["removes the link after a disconnection", [disconnected, connected], "unlinked"],
  ["restores the link after a reconnection", [reconnected, connected, disconnected], "linked"],
]) {
  test(description, () => {
    assert.equal(reduceTimelineEvents(events, "PR_1", "ISSUE_1"), expected);
  });
}

test("isolates events by both the PR and Issue node IDs", () => {
  const events = [
    connected,
    event("ConnectedEvent", 1, { issueId: "ISSUE_2" }),
    event("DisconnectedEvent", 2, { issueId: "ISSUE_2" }),
    event("DisconnectedEvent", 3, { prId: "PR_2" }),
  ];
  assert.equal(reduceTimelineEvents(events, "PR_1", "ISSUE_1"), "linked");
  assert.equal(reduceTimelineEvents(events, "PR_1", "ISSUE_2"), "unlinked");
  assert.equal(reduceTimelineEvents(events, "PR_1", "ISSUE_3"), "unlinked");
});

test("reports conflicting latest events with equal timestamps regardless of page order", () => {
  const conflicting = event("DisconnectedEvent", 1);
  for (const events of [[connected, conflicting], [conflicting, connected]]) {
    assert.equal(reduceTimelineEvents(events, "PR_1", "ISSUE_1"), "ambiguous");
  }
  assert.equal(reduceTimelineEvents([reconnected, connected, conflicting], "PR_1", "ISSUE_1"), "linked");
  assert.equal(reduceTimelineEvents([connected, connected], "PR_1", "ISSUE_1"), "linked");
});

test("reports events without a usable timestamp or response node", () => {
  for (const invalid of [{ ...disconnected, createdAt: null }, null]) {
    assert.equal(reduceTimelineEvents([connected, invalid], "PR_1", "ISSUE_1"), "incomplete");
  }
});

function page(nodes, endCursor = null) {
  return { nodes, pageInfo: { hasNextPage: endCursor !== null, endCursor } };
}

test("reads every timeline page before reducing the link state", async () => {
  const pages = new Map([
    [null, page([connected], "page-2")],
    ["page-2", page([disconnected])],
  ]);
  const { nodes, error } = await readConnection(cursor => pages.get(cursor));
  assert.equal(error, null);
  assert.deepEqual(nodes, [connected, disconnected]);
  assert.equal(reduceTimelineEvents(nodes, "PR_1", "ISSUE_1"), "unlinked");
});

test("reports a failed GraphQL page while retaining the successfully read prefix", async () => {
  const result = await readConnection(cursor => {
    if (cursor === null) return page([connected], "page-2");
    throw new Error("query failed");
  });
  assert.deepEqual(result, { nodes: [connected], error: "the query failed" });
});

test("reports incomplete GraphQL data instead of treating it as a completed scan", async () => {
  for (const incomplete of [null, { nodes: [] }, { nodes: null, pageInfo: { hasNextPage: false } }]) {
    const result = await readConnection(cursor =>
      cursor === null ? page([connected], "page-2") : incomplete
    );
    assert.deepEqual(result, { nodes: [connected], error: "the response was incomplete" });
  }
});

test("reports repeated cursors and the page limit", async () => {
  const loadPage = () => page([], "next");
  assert.equal((await readConnection(loadPage)).error, "the cursor was missing or repeated");
  assert.equal((await readConnection(loadPage, 1)).error, "the page limit was reached");
});
