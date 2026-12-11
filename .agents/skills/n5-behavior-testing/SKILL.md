---
name: n5-behavior-testing
description: Test behavior using the existing XCTest suite.
---
Test observable parsing, persistence, recovery, error and safety contracts. Prefer deterministic fixtures and pure logic; never test source spelling as behavior. Do not query real routers or paid services in CI. Add the smallest test that catches the regression and report unrun hardware or visual checks.
