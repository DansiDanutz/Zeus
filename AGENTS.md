## Review guidelines

Codex is the primary automated reviewer. Prioritize user-visible regressions,
incorrect success reports, lost data, missing confirmation, and changes that
weaken release checks. For each important finding, give a concrete trigger,
the affected code path, and the smallest test that would catch it.

CodeRabbit provides a second opinion on the initial diff. Evaluate findings
from both reviewers against the code. Combine related fixes and regression
tests in one verified push. After substantive changes, request one fresh
Codex review on the updated PR if it has no current review. Do not push
empty commits to retrigger reviews. Keep the required build-test-eval check.
