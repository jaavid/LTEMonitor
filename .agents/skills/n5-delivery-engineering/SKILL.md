---
name: n5-delivery-engineering
description: Use the existing ARM64-only CI and release workflow.
---
Use swift test and one macOS runner. Do not add a build matrix, extra runners or CI artifacts. PRs run tests; release packaging follows merge and version bump. Keep the version explicit and preserve previous releases. Verify actual CI and release status before claiming success.
