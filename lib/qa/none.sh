#!/usr/bin/env bash
# The "no QA tool" adapter. There are no review rounds, and nothing is ever approved or merged by
# the flow: every change request goes to a person. That keeps "QA is not the author" without a tool.
_none_why="no QA tool configured (qa.adapter = none): a person reviews and merges"
af_qa_start()     { jq -nc --arg r "$_none_why" '{outcome:"stop", rc:4, reason:$r}'; exit 0; }
af_qa_post_note() { af_die "$_none_why"; }
af_qa_gate()      { jq -nc --arg r "$_none_why" '{decision:"refuse", fails:[{check:"qa", state:"absent", detail:$r}],
                      sha:"", target:"", approved_by:[], merged:false, merge_commit:""}'; exit 1; }
af_qa_cleanup()   { jq -nc '{removed:[], kept:[]}'; }
af_qa_check()     { jq -nc '[{check:"qa", status:"warn", detail:"qa.adapter none: no review rounds; every change request waits for a person"}]'; }
af_qa_prompt_regex() { :; }
