# Working on agent-flow

## Tests

`bash tests/run.sh` runs every suite. Nothing in them touches the network: `gh`, `glab`, `docker`, and
`curl` are stubs. To run one suite, name it: `bash tests/qa.test.sh`.

## A directory marketplace is live

When the marketplace is a local checkout of this repo, recent Claude Code (seen on 2.1.355) reads the
plugin straight from that folder, so new sessions get whatever is saved there, committed or not. Try
changes out in a separate worktree.

To see which copy is used, run `claude plugin list`: "Read from" names the folder. Without that line,
the plugin runs from a copy in Claude Code's cache. To refresh the copy, bump `version` in
`.claude-plugin/plugin.json` and `marketplace.json`, then run
`claude plugin marketplace update <marketplace>` and `claude plugin update agent-flow@<marketplace>`.

Either way, start a new session afterwards.
