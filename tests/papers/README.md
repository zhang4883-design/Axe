# xToSimV2 Pipeline Acceptance Tests

End-to-end tests that verify the LLM + skill pipeline makes correct decisions.

## Structure

```
papers/
  <testName>/
    test_<testName>.pdf    — source document
    expected.json          — correct decisions + rationale
    assertions.m           — programmatic post-build checks
```

## How to run

1. Start a new Claude Code session
2. Tell it: "Run xToSimV2 on `tests/papers/<testName>/test_<testName>.pdf`"
3. After build completes, run assertions:
   ```matlab
   results = assertions(spec, mdl);
   ```
4. All assertions should pass.

## Test cases

| Test | Paper | What it tests |
|------|-------|---------------|
| `inductionMotor` | Leedy 2013 | Implementation-first rule, validateExtraction compliance, equation form selection |

## Adding new tests

1. Create subdirectory under `papers/`
2. Add the PDF
3. Write `expected.json` with key decisions and common mistakes
4. Write `assertions.m` with programmatic checks
5. Add to the table above
